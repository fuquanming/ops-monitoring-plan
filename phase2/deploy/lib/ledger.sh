# shellcheck shell=bash
# =============================================================================
# 所有权账本（M3-3-A / ledger 层）
# 契约：docs/temp/M3/M3-3-实施设计.md §4（位置 / 行格式 / 状态机 / 锁 / 原子写 / 恢复）
#
# 四条铁律：
#   1) ledger.v1 是"谁拥有这个资源、能不能删"的唯一权威；txn/*.txn 只回答
#      "这个对象是不是本事务写的"，不参与任何归属或删除判定。
#   2) 一切变更函数（put / set_state / drop / txn_* / recover）必须在 ledger_lock
#      持锁后调用（LEDGER_HELD=1），否则 rc=5。没有锁就没有"读-改-写"的原子性。
#   3) 写入一律"同目录临时文件 + 重新解析校验 + mv"，禁止原地 sed / 追加改单行。
#   4) 失败一律 fail-closed（rc=5），不修复、不猜测、不降级。
#
# 承诺边界：只承诺"进程崩溃一致性"（rename 语义），不承诺"掉电持久性"（§4.6）。
# 依赖：P1_STATE（paths.sh）；audit_log（lib.sh，缺失时静默降级）。
# 本文件不调用 docker / docker compose / curl（R-58 静态半边），外部命令一律经 ledger_run_ext。
# 载入即 umask 077：这是 §4.7「临时文件 | 库载入即 umask 077」与 §4.6「临时文件 umask 077 + mktemp」
# 的明文要求（S-28 A-6 一度删除，S-29 依契约恢复）。副作用是"本进程后续新建文件更严"，
# 属契约已选择的保守方向；调用方若要生成 644 资源文件，须自己显式 chmod，不得依赖本库放宽。
# =============================================================================
umask 077

LEDGER_HELD="${LEDGER_HELD:-0}"
LEDGER_DIR_ID="${LEDGER_DIR_ID:-}"
LEDGER_ST_ID="${LEDGER_ST_ID:-}"
# 写盘结果歧义标记（S-30 / S-04）：`mv` 已执行、但写后目录身份复核失败时置 1。
# 调用方看到 rc=5 且本标记为 1，必须 `ledger_load` 重读，不得假定"没写"。
LEDGER_WRITE_AMBIGUOUS="${LEDGER_WRITE_AMBIGUOUS:-0}"
LEDGER_ROWS=()

# ---------------------------------------------------------------------------
# 内部：路径 / 审计 / 时间
# ---------------------------------------------------------------------------
_ledger_paths() {
    LEDGER_ST="${P1_STATE:?ledger.sh 需要先 source deploy/lib/paths.sh}"
    LEDGER_DIR="$LEDGER_ST/ownership"
    LEDGER_FILE="$LEDGER_DIR/ledger.v1"
    LEDGER_LOCK="$LEDGER_DIR/ledger.lock"
    LEDGER_TXN_DIR="$LEDGER_DIR/txn"
}

_ledger_audit() { # <action> [result]：安全拒绝必须落审计（dry-run 也记）
    if declare -F audit_log >/dev/null 2>&1; then
        audit_log "ledger $1" "${2:-1}" 1 || true
    fi
    return 0
}

_ledger_now()       { date -u +%Y%m%dT%H%M%SZ 2>/dev/null || printf '19700101T000000Z'; }
_ledger_now_lower() { date -u +%Y%m%dt%H%M%Sz 2>/dev/null || printf '19700101t000000z'; }

_ledger_require_lock() {
    [[ "${LEDGER_HELD:-0}" == "1" ]] && return 0
    _ledger_audit "lock-required"
    return 5
}

# 目录身份（§4.7：持锁后记录 dev:ino，写盘"前后"各复核一次）
# 必须同时钉住 $P1_STATE 与 ownership/ 两者：只钉 ownership 时，把整个 $P1_STATE 换掉
# 仍可让写入落到另一个目录（S-29 / A-03：LEDGER_ST_ID 曾只赋值、从不参与判定）。
# **身份变量为空 = 没有可用的判据 = 必须失败**：曾经写成 `[[ -n "$ID" ]] || return 0`，
# 于是"锁期间 stat 采集失败"会让后面每次复核都自动通过——fail-open（S-30 / S-01、S-06）。
_ledger_dir_ok() {
    [[ -n "${LEDGER_DIR_ID:-}" ]] || return 1
    [[ -n "${LEDGER_ST_ID:-}" ]]  || return 1
    [[ "$(stat -c '%d:%i' "$LEDGER_DIR" 2>/dev/null)" == "$LEDGER_DIR_ID" ]] || return 1
    [[ "$(stat -c '%d:%i' "${LEDGER_ST:-}" 2>/dev/null)" == "$LEDGER_ST_ID" ]]
}

# 父目录链（§4.7 父目录安全）：从 <dir> 的**父目录**逐级上溯到 /，
# 任一级"组/他人可写（022）且无 sticky（1000）"即判不安全——这种目录允许他方
# rename/替换下一级，于是"$P1_STATE 自身 700"并不能证明整条路径安全（S-30 / S-02）。
# 口径必须写死，避免"看着像安全就放行"：`775`、`777` 都算不安全（组写同样是"非属主可写"），
# 只有 `1777` 这类**带 sticky 的**共享目录放行——sticky 把删除/改名权限收回到条目属主。
# 这会给部署带来一条硬约束（父目录链不得组写），已在 §4.7 写明；放宽只能由设计改，不能在这里放过。
# 上溯 64 级即失败（防环）；判不安全的目录记在 _LEDGER_BAD_ANCESTOR，供测试/排障读取。
# **属主也要判**（S-31 / S-01）：只判模式位挡不住"/home/attacker 755 归 attacker 所有"这种
# 场景——属主对自己拥有的目录有改名/替换子项的权限，755 并不妨碍他。规则：
#   root 运行 → 每一级祖先必须 root 所有；非 root 运行 → 必须 root 或**当前 EUID** 所有。
# 其他属主一律拒绝（要放行只能由部署契约显式列出，不能默认信任）；sticky 目录同样要过这一关。
_ledger_ancestors_ok() { # <dir> → 0 安全 / 1 不安全或无法判定
    local p mode uid self n=0 trust
    self="${EUID:-$(id -u)}"
    if [[ "$self" == "0" ]]; then trust='0'; else trust="0|$self"; fi
    p="$(dirname -- "$1" 2>/dev/null)" || return 1
    [[ -n "$p" ]] || return 1
    while :; do
        uid="$(stat -c '%u' "$p" 2>/dev/null)" || return 1
        [[ "$uid" =~ ^[0-9]+$ ]] || return 1
        if ! [[ "$uid" =~ ^($trust)$ ]]; then
            _LEDGER_BAD_ANCESTOR="$p"
            return 1
        fi
        mode="$(stat -c '%a' "$p" 2>/dev/null)" || return 1
        [[ "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
        if (( (8#$mode & 8#022) != 0 )) && (( (8#$mode & 8#1000) == 0 )); then
            _LEDGER_BAD_ANCESTOR="$p"
            return 1
        fi
        [[ "$p" == "/" ]] && return 0
        p="$(dirname -- "$p" 2>/dev/null)" || return 1
        n=$((n + 1))
        (( n <= 64 )) || return 1
    done
}

# ---------------------------------------------------------------------------
# 校验器（只判不修）
# ---------------------------------------------------------------------------
ledger_attr_ok() { # <path> <want_mode>：属主按运行身份判（EUID=0 → 0:0）
    local want_ug
    [[ -e "$1" ]] || return 1
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then want_ug="0:0"; else want_ug="$(id -u):$(id -g)"; fi
    [[ "$(stat -c '%u:%g' "$1" 2>/dev/null)" == "$want_ug" ]] || return 1
    [[ "$(stat -c '%a' "$1" 2>/dev/null)" == "$2" ]]
}

ledger_fd_is_path() { # <fd> <path> [expected_dev:ino]：三方对齐才算"锁住的正是校验过的那个对象"
    local fd="$1" p="$2" want="${3:--}" fd_id path_id
    [[ -L "$p" ]] && return 1
    path_id="$(stat -Lc '%d:%i' "$p" 2>/dev/null)" || return 1
    if [[ -e "/proc/self/fd/$fd" ]]; then
        fd_id="$(stat -Lc '%d:%i' "/proc/self/fd/$fd" 2>/dev/null)" || return 1
    else
        # MSYS 无 /proc/self/fd：fd 这条腿降级为"视为与路径同一"，真身只能 Linux 实机验（R-113）
        fd_id="$path_id"
    fi
    [[ "$fd_id" == "$path_id" ]] || return 1
    [[ "$want" == "-" || "$want" == "$path_id" ]]
}

ledger_txn_file_ok() { # <file>：名字合规 + 普通文件、非链接、600、属主按运行身份
    local base
    base="$(basename -- "$1" 2>/dev/null)"
    [[ "$base" =~ ^txn-[a-z0-9-]{8,40}\.txn$ ]] || return 1
    [[ -f "$1" && ! -L "$1" ]] || return 1
    ledger_attr_ok "$1" 600
}

_ledger_txn_head_id() { # <file> → stdout：现场文件里 TXN_FILE 的 id（读不到就是空）
    local line1=""
    IFS= read -r line1 < "$1" 2>/dev/null || true
    line1="${line1#TXN_FILE|}"
    printf '%s' "${line1%%|*}"
}

# 现场文件的"可删性"判据统一在这一个地方（S-32 自审追加）：
# 只有同时证明 ① 目录身份未变（`_ledger_dir_ok`，路径没有指向别人）、② 属性合规
# （`ledger_txn_file_ok`）、③ 文件内 TXN_FILE 的 id == 本次事务 id（"这份文件是我写的"），
# 才允许 `rm`。任一条拿不到 → **不删**，只审计。`rm` 失败同样不得静默。
# 返回码区分"没收干净"和"本来就不是我们的"（S-34 自审，实机 L-13 暴露）：
#   0 = 已删（或本来就没有）；1 = **该删但没删成**（目录身份不符 / `rm` 失败）→ 调用方计入待处理；
#   2 = **证明不了是本事务现场**（属性不符、悬空链接、内容 id 不符）→ 只审计，**不计待处理**。
# 两者混成 1 会让"一个永久无法归因的残留"把 `recover` 永久钉在 rc=1，等于另一种残留永久化。
_ledger_txn_cleanup() { # <file> <txn_id> <rm-tag> <keep-tag>；0 已删 / 1 待恢复 / 2 不是本事务现场
    local f="$1" id="$2" rmtag="$3" keeptag="$4"
    # 存在性必须用 `-e || -L`：`-e` 对**悬空符号链接**为假，会把"目录项还在、但不是正常文件"
    # 误报成"本来就没有"，于是异常现场被静默略过（S-34 / 修订05 P2-02）。
    # 用 `-L` 认出来之后，链接交给下面的 `ledger_txn_file_ok`（要求 `-f && ! -L`）拒绝并审计，
    # 绝不会顺着链接删目标。
    [[ -e "$f" || -L "$f" ]] || return 0
    # 目录身份不符：本应能证明，但环境被换过 → 算"没收干净"，交调用方计入待处理
    if ! _ledger_dir_ok; then _ledger_audit "$keeptag"; return 1; fi
    if ledger_txn_file_ok "$f" && [[ "$(_ledger_txn_head_id "$f")" == "$id" ]]; then
        rm -f -- "$f" && return 0
        _ledger_audit "$rmtag"
        return 1
    fi
    _ledger_audit "$keeptag"
    return 2
}

# ---------------------------------------------------------------------------
# 字段校验（§4.2）
# ---------------------------------------------------------------------------
_ledger_clean() { # 无 |、无控制字符、无 ..
    [[ "$1" != *"|"* && "$1" != *[[:cntrl:]]* && "$1" != *".."* ]]
}

_ledger_ok_res_id()  { [[ "$1" =~ ^[a-z][a-z0-9_]{1,31}$ ]]; }
_ledger_ok_owner()   { [[ "$1" =~ ^[a-z][a-z0-9_-]{0,31}$ ]]; }
_ledger_ok_state()   { [[ "$1" =~ ^(PREPARING|CREATED|ACTIVE|DELETING|ERROR)$ ]]; }
_ledger_ok_delete()  { [[ "$1" =~ ^(exact|keep|manual)$ ]]; }
_ledger_ok_type()    { [[ "$1" =~ ^(dir|file|docker-network|docker-image|compose-project)$ ]]; }
_ledger_ok_txn_id()  { [[ "$1" =~ ^[a-z0-9][a-z0-9-]{7,39}$ ]]; }
_ledger_ok_session() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{3,63}$ ]]; }
_ledger_ok_ts()      { [[ "$1" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]; }

_ledger_name_ok() { # <type> <name>
    local t="$1" n="$2"
    _ledger_clean "$n" || return 1
    [[ -n "$n" ]] || return 1
    case "$t" in
        dir|file)                       [[ "$n" == /* && "$n" != *"//"* ]] ;;
        docker-image)                   [[ "$n" == *"@sha256:"* ]] ;;
        docker-network|compose-project) [[ "$n" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]] ;;
        *) return 1 ;;
    esac
}

_ledger_delete_ok() { # <type> <delete>
    case "$1:$2" in
        docker-image:keep)                return 0 ;;
        docker-image:*)                   return 1 ;;
        compose-project:exact)            return 0 ;;
        compose-project:*)                return 1 ;;
        *:exact|*:keep|*:manual)          return 0 ;;
        *) return 1 ;;
    esac
}

_ledger_refs_ok() { # <refs> <owner>：逗号分隔模块 ID，必须含 owner，禁止空段
    local refs="$1" owner="$2" m seen=0
    local -a parts
    _ledger_clean "$refs" || return 1
    [[ -n "$refs" && "$refs" != ,* && "$refs" != *, && "$refs" != *,,* ]] || return 1
    # 必须走 IFS 拆分，不能写 for m in ${refs//,/ }：后者会做路径名展开，
    # 于是 REFS 里一个 '*' 的判定结果取决于调用时 CWD 有什么文件（S-28 / A-1 反例）。
    IFS=',' read -r -a parts <<< "$refs"
    for m in "${parts[@]}"; do
        _ledger_ok_owner "$m" || return 1
        [[ "$m" == "$owner" ]] && seen=1
    done
    [[ $seen -eq 1 ]]
}

_ledger_transition_ok() { # <from> <to>（§4.3；同值视为幂等）
    [[ "$1" == "$2" ]] && return 0
    case "$1:$2" in
        PREPARING:CREATED|PREPARING:ACTIVE|PREPARING:DELETING|PREPARING:ERROR) return 0 ;;
        CREATED:ACTIVE|CREATED:DELETING|CREATED:ERROR) return 0 ;;
        ACTIVE:DELETING|ACTIVE:ERROR) return 0 ;;
        DELETING:ERROR) return 0 ;;
        ERROR:ACTIVE|ERROR:DELETING) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# 解析与校验（内部）：成功即把 _L_* 与 LEDGER_ROWS 换成该文件的内容
# ---------------------------------------------------------------------------
_ledger_reset_arrays() {
    _L_VER=0
    _L_N_RES=0; _L_N_REF=0; _L_N_TXN=0
    _L_RES_ID=(); _L_TYPE=(); _L_NAME=(); _L_OWNER=(); _L_REFS=()
    _L_STATE=(); _L_DELETE=(); _L_IDENT=(); _L_SESSION=(); _L_TXN=()
    _L_REF_RES=(); _L_REF_MOD=(); _L_REF_KIND=(); _L_REF_STATE=()
    _L_TXN_ID=(); _L_TXN_OP=(); _L_TXN_RES=(); _L_TXN_STATE=(); _L_TXN_START=(); _L_TXN_UPD=()
    LEDGER_ROWS=()
}

_ledger_parse() { # <file>：0 合法 / 1 不合法（不打印理由，审计名由调用方定）
    local f="$1" line n i j found ok have_owner
    local -a fld
    _ledger_reset_arrays
    [[ -f "$f" && ! -L "$f" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ -z "$line" ]] && continue
        [[ "$line" == '#'* ]] && continue
        IFS='|' read -r -a fld <<< "$line"
        case "${fld[0]:-}" in
            LEDGER_VERSION)
                [[ ${#fld[@]} -eq 2 && "${fld[1]}" == "1" ]] || return 1
                _L_VER=$((_L_VER + 1))
                [[ $_L_VER -eq 1 ]] || return 1                      # 头必须唯一
                ;;
            RESOURCE)
                [[ ${#fld[@]} -eq 11 ]] || return 1
                _ledger_ok_res_id "${fld[1]}" || return 1
                _ledger_ok_type   "${fld[2]}" || return 1
                _ledger_name_ok   "${fld[2]}" "${fld[3]}" || return 1
                _ledger_ok_owner  "${fld[4]}" || return 1
                _ledger_refs_ok   "${fld[5]}" "${fld[4]}" || return 1
                _ledger_ok_state  "${fld[6]}" || return 1
                _ledger_ok_delete "${fld[7]}" || return 1
                _ledger_delete_ok "${fld[2]}" "${fld[7]}" || return 1
                _ledger_clean     "${fld[8]}" || return 1
                _ledger_ok_session "${fld[9]}" || return 1
                _ledger_ok_txn_id "${fld[10]}" || return 1
                n=$_L_N_RES
                _L_RES_ID[$n]="${fld[1]}"; _L_TYPE[$n]="${fld[2]}";  _L_NAME[$n]="${fld[3]}"
                _L_OWNER[$n]="${fld[4]}";  _L_REFS[$n]="${fld[5]}";  _L_STATE[$n]="${fld[6]}"
                _L_DELETE[$n]="${fld[7]}"; _L_IDENT[$n]="${fld[8]}"; _L_SESSION[$n]="${fld[9]}"
                _L_TXN[$n]="${fld[10]}"
                LEDGER_ROWS[$n]="$line"
                _L_N_RES=$((n + 1))
                ;;
            REF)
                [[ ${#fld[@]} -eq 5 ]] || return 1
                _ledger_ok_res_id "${fld[1]}" || return 1
                _ledger_ok_owner  "${fld[2]}" || return 1
                [[ "${fld[3]}" =~ ^(owner|consumer)$ ]] || return 1
                [[ "${fld[4]}" =~ ^(active|released)$ ]] || return 1
                n=$_L_N_REF
                _L_REF_RES[$n]="${fld[1]}"; _L_REF_MOD[$n]="${fld[2]}"
                _L_REF_KIND[$n]="${fld[3]}"; _L_REF_STATE[$n]="${fld[4]}"
                _L_N_REF=$((n + 1))
                ;;
            TXN)
                [[ ${#fld[@]} -eq 7 ]] || return 1
                _ledger_ok_txn_id "${fld[1]}" || return 1
                [[ "${fld[2]}" =~ ^(install|uninstall|adopt)$ ]] || return 1
                _ledger_ok_res_id "${fld[3]}" || return 1
                [[ "${fld[4]}" =~ ^(open|done|aborted)$ ]] || return 1
                _ledger_ok_ts "${fld[5]}" || return 1
                _ledger_ok_ts "${fld[6]}" || return 1
                n=$_L_N_TXN
                _L_TXN_ID[$n]="${fld[1]}"; _L_TXN_OP[$n]="${fld[2]}"; _L_TXN_RES[$n]="${fld[3]}"
                _L_TXN_STATE[$n]="${fld[4]}"; _L_TXN_START[$n]="${fld[5]}"; _L_TXN_UPD[$n]="${fld[6]}"
                _L_N_TXN=$((n + 1))
                ;;
            *) return 1 ;;
        esac
    done < "$f"
    [[ $_L_VER -eq 1 ]] || return 1

    # 唯一性：RES_ID / TXN_ID
    for ((i = 0; i < _L_N_RES; i++)); do
        for ((j = i + 1; j < _L_N_RES; j++)); do
            [[ "${_L_RES_ID[$i]}" != "${_L_RES_ID[$j]}" ]] || return 1
        done
    done
    for ((i = 0; i < _L_N_TXN; i++)); do
        for ((j = i + 1; j < _L_N_TXN; j++)); do
            [[ "${_L_TXN_ID[$i]}" != "${_L_TXN_ID[$j]}" ]] || return 1
        done
    done

    # 交叉：RESOURCE.TXN_ID 必须对应到 TXN；每条 RESOURCE 至少一条 active owner REF
    for ((i = 0; i < _L_N_RES; i++)); do
        found=0
        for ((j = 0; j < _L_N_TXN; j++)); do
            [[ "${_L_TXN_ID[$j]}" == "${_L_TXN[$i]}" ]] && { found=1; break; }
        done
        [[ $found -eq 1 ]] || return 1
        have_owner=0
        for ((j = 0; j < _L_N_REF; j++)); do
            [[ "${_L_REF_RES[$j]}" == "${_L_RES_ID[$i]}" ]] || continue
            [[ "${_L_REF_KIND[$j]}" == "owner" && "${_L_REF_STATE[$j]}" == "active" ]] && have_owner=1
        done
        [[ $have_owner -eq 1 ]] || return 1
    done
    # 交叉：REF 不得悬空
    for ((j = 0; j < _L_N_REF; j++)); do
        ok=0
        for ((i = 0; i < _L_N_RES; i++)); do
            [[ "${_L_RES_ID[$i]}" == "${_L_REF_RES[$j]}" ]] && { ok=1; break; }
        done
        [[ $ok -eq 1 ]] || return 1
    done
    _ledger_refs_match || return 1
    return 0
}

_ledger_refs_match() { # RESOURCE.REFS 集合 == 该 RES_ID 的 REF_MODULE 集合
    local i j want got
    for ((i = 0; i < _L_N_RES; i++)); do
        want="$(printf '%s\n' "${_L_REFS[$i]}" | tr ',' '\n' | LC_ALL=C sort -u | tr '\n' ' ')"
        got=""
        for ((j = 0; j < _L_N_REF; j++)); do
            [[ "${_L_REF_RES[$j]}" == "${_L_RES_ID[$i]}" ]] && got+="${_L_REF_MOD[$j]}"$'\n'
        done
        got="$(printf '%s' "$got" | LC_ALL=C sort -u | tr '\n' ' ')"
        [[ "$want" == "$got" ]] || return 1
    done
    return 0
}

# ---------------------------------------------------------------------------
# 序列化 / 原子写
# ---------------------------------------------------------------------------
_ledger_serialize() {
    local i
    printf '%s\n' '# monitoring ownership ledger v1（只由 deploy/lib/ledger.sh 写）'
    printf 'LEDGER_VERSION|1\n'
    for ((i = 0; i < _L_N_RES; i++)); do
        printf 'RESOURCE|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
            "${_L_RES_ID[$i]}" "${_L_TYPE[$i]}" "${_L_NAME[$i]}" "${_L_OWNER[$i]}" \
            "${_L_REFS[$i]}" "${_L_STATE[$i]}" "${_L_DELETE[$i]}" "${_L_IDENT[$i]}" \
            "${_L_SESSION[$i]}" "${_L_TXN[$i]}"
    done
    for ((i = 0; i < _L_N_REF; i++)); do
        printf 'REF|%s|%s|%s|%s\n' \
            "${_L_REF_RES[$i]}" "${_L_REF_MOD[$i]}" "${_L_REF_KIND[$i]}" "${_L_REF_STATE[$i]}"
    done
    for ((i = 0; i < _L_N_TXN; i++)); do
        printf 'TXN|%s|%s|%s|%s|%s|%s\n' \
            "${_L_TXN_ID[$i]}" "${_L_TXN_OP[$i]}" "${_L_TXN_RES[$i]}" \
            "${_L_TXN_STATE[$i]}" "${_L_TXN_START[$i]}" "${_L_TXN_UPD[$i]}"
    done
}

_ledger_write() { # 0 / 5：同目录临时文件 → 重新解析校验 → mv（禁止原地改）
    local tmp
    LEDGER_WRITE_AMBIGUOUS=0
    _ledger_dir_ok || { _ledger_audit "dir-swapped"; return 5; }
    tmp="$(mktemp "$LEDGER_DIR/.ledger.XXXXXX" 2>/dev/null)" || { _ledger_audit "tmp-create"; return 5; }
    if ! { _ledger_serialize > "$tmp"; } 2>/dev/null; then
        rm -f -- "$tmp"; _ledger_audit "tmp-write"; return 5
    fi
    if ! chmod 600 "$tmp" 2>/dev/null; then
        rm -f -- "$tmp"; _ledger_audit "tmp-mode"; return 5
    fi
    # 临时账本也必须"属主 + 模式"实测通过：mktemp 通常已是 600，但契约要求显式复核（S-29 / A-07）
    if ! ledger_attr_ok "$tmp" 600; then
        rm -f -- "$tmp"; _ledger_audit "tmp-attr"; return 5
    fi
    if ! _ledger_parse "$tmp"; then
        rm -f -- "$tmp"; _ledger_audit "tmp-invalid"; return 5
    fi
    if ! _ledger_dir_ok; then
        rm -f -- "$tmp"; _ledger_audit "dir-swapped"; return 5
    fi
    if ! mv -f -- "$tmp" "$LEDGER_FILE" 2>/dev/null; then
        rm -f -- "$tmp"; _ledger_audit "ledger-replace"; return 5
    fi
    # §4.7「写盘前后核对目录 inode」：替换后必须再核一次，否则"检查在 mv 之前"等于只护住前半个窗口（S-29 / A-08）
    if ! _ledger_dir_ok; then
        # 结果歧义（S-30 / S-04）：`mv` 已经执行过，账本**可能**已经落到新路径，
        # 也可能落进了被换掉的旧目录。这里既不能说"成功"也不能断言"没写"，只能：
        # ① 返回 5；② 置 LEDGER_WRITE_AMBIGUOUS=1；③ 由调用方 ledger_load 重读判定真实落点。
        LEDGER_WRITE_AMBIGUOUS=1
        _ledger_audit "dir-swapped-after"
        return 5
    fi
    return 0
}

_ledger_discard() { # 写失败后把内存状态拉回磁盘真相
    # 写盘结果歧义（`mv` 已执行、写后身份复核失败）时**禁止按路径重读**：
    # 那个路径可能已经是别人换上去的账本，读进来等于把外部内容当成本进程的状态（S-31 / S-12）。
    # 此时只清空内存，并把"必须先重新取锁 + 复核目录身份再 ledger_load"交给调用方。
    if [[ "${LEDGER_WRITE_AMBIGUOUS:-0}" == "1" ]]; then
        _ledger_audit "discard-ambiguous"
        _ledger_reset_arrays
        return 0
    fi
    if [[ -f "$LEDGER_FILE" && ! -L "$LEDGER_FILE" ]]; then
        _ledger_parse "$LEDGER_FILE" >/dev/null 2>&1 || _ledger_reset_arrays
    else
        _ledger_reset_arrays
    fi
    return 0
}

_ledger_find_res() { # <res_id> → 打印下标，0/1
    local i
    for ((i = 0; i < _L_N_RES; i++)); do
        [[ "${_L_RES_ID[$i]}" == "$1" ]] && { printf '%s\n' "$i"; return 0; }
    done
    return 1
}

_ledger_find_txn() { # <txn_id> → 打印下标，0/1
    local i
    for ((i = 0; i < _L_N_TXN; i++)); do
        [[ "${_L_TXN_ID[$i]}" == "$1" ]] && { printf '%s\n' "$i"; return 0; }
    done
    return 1
}

_ledger_has_ref() { # <res_id> <module> <kind>
    local j
    for ((j = 0; j < _L_N_REF; j++)); do
        [[ "${_L_REF_RES[$j]}" == "$1" && "${_L_REF_MOD[$j]}" == "$2" && "${_L_REF_KIND[$j]}" == "$3" ]] && return 0
    done
    return 1
}

_ledger_add_ref() { # <res_id> <module> <kind>：已存在则跳过
    local n
    _ledger_has_ref "$1" "$2" "$3" && return 0
    n=$_L_N_REF
    _L_REF_RES[$n]="$1"; _L_REF_MOD[$n]="$2"; _L_REF_KIND[$n]="$3"; _L_REF_STATE[$n]="active"
    _L_N_REF=$((n + 1))
}

_ledger_drop_refs() { # <res_id>：删掉该资源的全部 REF 行并压实数组
    # 用途：ledger_put 覆盖已有资源时先清旧 REF。REFS 允许缩小，
    # 但残留的旧 REF 会让"REFS 集合 == REF 集合"的自查失败 → 合法写入被 tmp-invalid 拒死（S-28 / A-2）。
    local k r=0
    local -a nres=() nmod=() nkind=() nstate=()
    for ((k = 0; k < _L_N_REF; k++)); do
        [[ "${_L_REF_RES[$k]}" == "$1" ]] && continue
        nres[r]="${_L_REF_RES[$k]}"; nmod[r]="${_L_REF_MOD[$k]}"
        nkind[r]="${_L_REF_KIND[$k]}"; nstate[r]="${_L_REF_STATE[$k]}"
        r=$((r + 1))
    done
    _L_REF_RES=(${nres[@]+"${nres[@]}"});   _L_REF_MOD=(${nmod[@]+"${nmod[@]}"})
    _L_REF_KIND=(${nkind[@]+"${nkind[@]}"}); _L_REF_STATE=(${nstate[@]+"${nstate[@]}"})
    _L_N_REF=$r
    return 0
}

# ---------------------------------------------------------------------------
# 读：load / get / probe_readonly
# ---------------------------------------------------------------------------
ledger_load() { # 0 通过（不存在＝空账本）/ 5 不可用
    _ledger_paths
    if [[ -L "$LEDGER_DIR" ]]; then _ledger_audit "dir-unsafe"; return 5; fi
    if [[ -e "$LEDGER_DIR" && ! -d "$LEDGER_DIR" ]]; then _ledger_audit "dir-unsafe"; return 5; fi
    if [[ -e "$LEDGER_FILE" || -L "$LEDGER_FILE" ]]; then
        [[ -f "$LEDGER_FILE" && ! -L "$LEDGER_FILE" ]] || { _ledger_audit "ledger-unsafe"; return 5; }
        ledger_attr_ok "$LEDGER_FILE" 600 || { _ledger_audit "ledger-attr"; return 5; }
        _ledger_parse "$LEDGER_FILE" || { _ledger_audit "ledger-corrupt"; return 5; }
    else
        _ledger_reset_arrays
    fi
    return 0
}

ledger_get() { # <res_id> → 0 存在（填 LEDGER_F[]）/ 1 不存在 / 5 不可用
    local i
    LEDGER_F=()
    ledger_load || return 5
    i="$(_ledger_find_res "$1")" || return 1
    LEDGER_F=(
        "${_L_RES_ID[$i]}" "${_L_TYPE[$i]}" "${_L_NAME[$i]}" "${_L_OWNER[$i]}" "${_L_REFS[$i]}"
        "${_L_STATE[$i]}" "${_L_DELETE[$i]}" "${_L_IDENT[$i]}" "${_L_SESSION[$i]}" "${_L_TXN[$i]}"
    )
    return 0
}

ledger_probe_readonly() { # 0 可读 / 1 不存在 / 5 不安全：不建目录、不建锁、不写任何文件
    _ledger_paths
    [[ -e "$LEDGER_ST" || -L "$LEDGER_ST" ]] || return 1
    [[ -d "$LEDGER_ST" && ! -L "$LEDGER_ST" ]] || { _ledger_audit "state-unsafe"; return 5; }
    [[ -e "$LEDGER_DIR" || -L "$LEDGER_DIR" ]] || return 1
    [[ -d "$LEDGER_DIR" && ! -L "$LEDGER_DIR" ]] || { _ledger_audit "dir-unsafe"; return 5; }
    [[ -e "$LEDGER_FILE" || -L "$LEDGER_FILE" ]] || return 1
    [[ -f "$LEDGER_FILE" && ! -L "$LEDGER_FILE" ]] || { _ledger_audit "ledger-unsafe"; return 5; }
    ledger_attr_ok "$LEDGER_FILE" 600 || { _ledger_audit "ledger-attr"; return 5; }
    _ledger_parse "$LEDGER_FILE" || { _ledger_audit "ledger-corrupt"; return 5; }
    return 0
}

# ---------------------------------------------------------------------------
# 锁（§4.5）：先验证已存在路径 → 逐级创建并逐级复验 → 才碰锁文件
# ---------------------------------------------------------------------------
ledger_lock() {
    _ledger_paths
    local want_u want_g pre_id
    local st="$LEDGER_ST" own="$LEDGER_DIR" lock="$LEDGER_LOCK"

    command -v flock >/dev/null 2>&1 || { _ledger_audit "lock-unavailable"; return 5; }

    # ① 已存在的路径先验证，绝不先创建（顺序即安全性）
    [[ -e "$st" ]] || { _ledger_audit "state-missing"; return 5; }
    [[ -d "$st" && ! -L "$st" ]] || { _ledger_audit "state-unsafe"; return 5; }
    # 父目录链必须在**建任何子目录之前**过：先建再拒等于承认"我已经在一个可被他方替换的路径上写过东西"
    if ! _ledger_ancestors_ok "$st"; then
        _LEDGER_BAD_ANCESTOR="${_LEDGER_BAD_ANCESTOR:-unknown}"
        _ledger_audit "ancestor-unsafe"
        return 5
    fi
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then want_u=0 want_g=0; else want_u="$(id -u)" want_g="$(id -g)"; fi
    [[ "$(stat -c '%u:%g' "$st" 2>/dev/null)" == "$want_u:$want_g" ]] || { _ledger_audit "state-owner"; return 5; }
    # chmod 成功 ≠ 模式已合规：必须重新 stat 复核（S-29 / A-06）。禁止"改完就当过了"。
    if [[ "$(stat -c '%a' "$st" 2>/dev/null)" != 700 ]]; then
        chmod 700 "$st" 2>/dev/null || { _ledger_audit "state-mode"; return 5; }
        [[ "$(stat -c '%a' "$st" 2>/dev/null)" == 700 ]] || { _ledger_audit "state-mode-unverified"; return 5; }
    fi

    # ② 父目录全部通过后才允许建子目录，每建一级复验一级
    if [[ ! -e "$own" ]]; then mkdir -m 700 -- "$own" 2>/dev/null || { _ledger_audit "own-create"; return 5; }; fi
    [[ -d "$own" && ! -L "$own" ]] || { _ledger_audit "own-unsafe"; return 5; }
    [[ "$(stat -c '%u:%g' "$own" 2>/dev/null)" == "$want_u:$want_g" ]] || { _ledger_audit "own-owner"; return 5; }
    if [[ "$(stat -c '%a' "$own" 2>/dev/null)" != 700 ]]; then
        chmod 700 "$own" 2>/dev/null || { _ledger_audit "own-mode"; return 5; }
        [[ "$(stat -c '%a' "$own" 2>/dev/null)" == 700 ]] || { _ledger_audit "own-mode-unverified"; return 5; }
    fi
    if [[ ! -e "$LEDGER_TXN_DIR" ]]; then
        mkdir -m 700 -- "$LEDGER_TXN_DIR" 2>/dev/null || { _ledger_audit "txn-create"; return 5; }
    fi
    [[ -d "$LEDGER_TXN_DIR" && ! -L "$LEDGER_TXN_DIR" ]] || { _ledger_audit "txn-unsafe"; return 5; }
    ledger_attr_ok "$LEDGER_TXN_DIR" 700 || { _ledger_audit "txn-attr"; return 5; }

    # ③ 锁文件：原子创建 → 钉住"已校验对象"的身份 → 打开 → 三方对齐
    if [[ ! -e "$lock" ]]; then
        ( set -C; umask 077; : > "$lock" ) 2>/dev/null
    fi
    [[ -e "$lock" ]] || { _ledger_audit "lock-create"; return 5; }
    [[ -f "$lock" && ! -L "$lock" ]] || { _ledger_audit "lock-unsafe"; return 5; }
    ledger_attr_ok "$lock" 600 || { _ledger_audit "lock-attr"; return 5; }
    pre_id="$(stat -Lc '%d:%i' "$lock" 2>/dev/null)" || { _ledger_audit "lock-id"; return 5; }
    exec 8>>"$lock" || { _ledger_audit "lock-open"; return 5; }
    if ! ledger_fd_is_path 8 "$lock" "$pre_id"; then
        exec 8>&- || true
        _ledger_audit "lock-swapped"
        return 5
    fi
    if ! flock -n 8; then
        exec 8>&- || true                      # 竞争失败必须显式关 fd（LEDGER_HELD 未置 1，无人兜底）；不得挂重定向：exec 无命令会改掉本进程 stderr
        _ledger_audit "failed-lock"
        return 1
    fi
    LEDGER_HELD=1
    # 身份采集必须"取到且格式合法"：取不到就没有判据，此时绝不能进入"后面复核一律通过"的旧行为。
    # 任一条失败都要立刻交还锁，不许留下 LEDGER_HELD=1 的半持锁状态（S-30 / S-01、S-06）。
    local own_id st_id
    own_id="$(stat -c '%d:%i' "$own" 2>/dev/null)" || { ledger_unlock; _ledger_audit "dir-id"; return 5; }
    st_id="$(stat -c '%d:%i' "$st" 2>/dev/null)"   || { ledger_unlock; _ledger_audit "state-id"; return 5; }
    [[ "$own_id" =~ ^[0-9]+:[0-9]+$ ]] || { ledger_unlock; _ledger_audit "dir-id-format"; return 5; }
    [[ "$st_id"  =~ ^[0-9]+:[0-9]+$ ]] || { ledger_unlock; _ledger_audit "state-id-format"; return 5; }
    LEDGER_DIR_ID="$own_id"
    LEDGER_ST_ID="$st_id"

    if [[ -e "$LEDGER_FILE" || -L "$LEDGER_FILE" ]]; then
        if [[ ! -f "$LEDGER_FILE" || -L "$LEDGER_FILE" ]]; then
            ledger_unlock; _ledger_audit "ledger-unsafe"; return 5
        fi
        if ! ledger_attr_ok "$LEDGER_FILE" 600; then
            ledger_unlock; _ledger_audit "ledger-attr"; return 5
        fi
    fi
    return 0
}

ledger_unlock() {
    if [[ "${LEDGER_HELD:-0}" == "1" ]]; then
        exec 8>&- || true
        LEDGER_HELD=0
    fi
    # 身份快照只属于"这一次持锁"：释放后必须清空，否则下一次持锁前若有代码误走
    # `_ledger_dir_ok`，会拿上一次的 dev:ino 去比一个可能已经换掉的目录（S-30 / S-05）。
    LEDGER_DIR_ID=""
    LEDGER_ST_ID=""
    # 歧义标记同样是"本次持锁"的状态：留着会让下一次不相关的写失败走"不回读"分支
    LEDGER_WRITE_AMBIGUOUS=0
    return 0
}

ledger_run_ext() { "$@" 8>&- 9>&-; }

# ---------------------------------------------------------------------------
# 事务：begin / end / scan
# ---------------------------------------------------------------------------
ledger_txn_begin() { # <op> <res_id> → stdout <txn_id>；0 / 5
    _ledger_require_lock || return 5
    local op="$1" res="$2" id f n ambiguous=0
    [[ "$op" =~ ^(install|uninstall|adopt)$ ]] || { _ledger_audit "txn-op"; return 5; }
    _ledger_ok_res_id "$res" || { _ledger_audit "txn-res"; return 5; }
    ledger_load || return 5
    _ledger_paths

    id="txn-$(_ledger_now_lower)-$$"
    n=0
    while _ledger_find_txn "$id" >/dev/null 2>&1 || [[ -e "$LEDGER_TXN_DIR/$id.txn" ]]; do
        n=$((n + 1))
        (( n < 100 )) || { _ledger_audit "txn-id"; return 5; }
        id="txn-$(_ledger_now_lower)-$$-$n"
        _ledger_ok_txn_id "$id" || { _ledger_audit "txn-id"; return 5; }
    done

    # 先落现场文件，再落账本：反过来会留下"账本有意图、现场缺失"的窗口。
    # 必须"创建即 600"：umask 只在这个子 shell 内生效（不外泄成全局副作用），
    # 因为事后 chmod 不可靠——MSYS/Windows 上 chmod 改不了既有文件的读位（S-28 / A-6）。
    # `set -C`（noclobber）让创建带 O_EXCL 语义：同名文件已存在就失败，绝不截断、不跟链接写穿
    # （否则"先检查不存在、再 `>` 创建"之间的窗口会把别人的文件清空，S-32 自审追加）。
    f="$LEDGER_TXN_DIR/$id.txn"
    if ! { ( set -C; umask 077; printf 'TXN_FILE|%s|%s|%s|open|%s\n' "$id" "$op" "$res" "$(_ledger_now)" > "$f" ); } 2>/dev/null; then
        _ledger_audit "txn-file"
        _ledger_txn_cleanup "$f" "$id" "txn-cleanup-rm" "txn-cleanup-skip"
        return 5
    fi
    if ! chmod 600 "$f" 2>/dev/null || ! ledger_txn_file_ok "$f"; then
        _ledger_audit "txn-file-attr"
        _ledger_txn_cleanup "$f" "$id" "txn-cleanup-rm" "txn-cleanup-skip"
        return 5
    fi

    n=$_L_N_TXN
    _L_TXN_ID[$n]="$id"; _L_TXN_OP[$n]="$op"; _L_TXN_RES[$n]="$res"
    _L_TXN_STATE[$n]="open"; _L_TXN_START[$n]="$(_ledger_now)"; _L_TXN_UPD[$n]="${_L_TXN_START[$n]}"
    _L_N_TXN=$((n + 1))
    if ! _ledger_write; then
        # 先记下歧义结论再 discard：discard 在歧义时只清内存、不回读（S-31 / S-12）
        ambiguous="${LEDGER_WRITE_AMBIGUOUS:-0}"
        _ledger_discard
        if [[ "$ambiguous" == "1" ]]; then
            # 写盘结果不可确认 ⇒ "事务目录/现场文件是不是我写的那份"同样不可确认。
            # 此时**禁止按路径删除**：路径可能已被换掉，删下去删的是别人的文件（S-32 / P1-B）。
            _ledger_audit "txn-ambiguous-keep"
            return 5
        fi
        # 非歧义失败：删除前必须重新证明"目录身份一致 + 现场就是本事务这一份"，否则保留待恢复
        _ledger_txn_cleanup "$f" "$id" "txn-cleanup-rm" "txn-cleanup-skip"
        return 5
    fi
    printf '%s\n' "$id"
    return 0
}

ledger_txn_end() { # <txn_id> <done|aborted>；0 / 1 / 5
    _ledger_require_lock || return 5
    local id="$1" how="$2" i f
    [[ "$how" =~ ^(done|aborted)$ ]] || return 5
    ledger_load || return 5
    i="$(_ledger_find_txn "$id")" || { _ledger_audit "txn-missing"; return 1; }
    [[ "${_L_TXN_STATE[$i]}" == "open" ]] || { _ledger_audit "txn-not-open"; return 1; }
    _L_TXN_STATE[$i]="$how"
    _L_TXN_UPD[$i]="$(_ledger_now)"
    if ! _ledger_write; then _ledger_discard; return 5; fi
    _ledger_paths
    f="$LEDGER_TXN_DIR/$id.txn"
    local left=0
    if [[ "$how" == "done" ]]; then
        # 成功收尾：现场文件已无信息价值，可以删——但"能删"必须是证明出来的，不是"路径上有东西"：
        # 目录身份 + 属性 + 文件内 id 三者同时成立才动手（`_ledger_txn_cleanup`，S-32 自审追加）。
        # 删不掉/证明不了都不能报 0（S-31 / S-11）：这个 txn_id 已经写进账本，recover 的孤儿清理
        # 只删"账本里没有的现场"，所以残留不会被后续任何一轮自动收走——必须让调用方看见。
        _ledger_txn_cleanup "$f" "$id" "txn-file-rm" "txn-file-unsafe" || left=1
    else
        _ledger_audit "txn-aborted"        # 失败现场保留，供人工与 verify 取证
    fi
    [[ $left -eq 1 ]] && return 1
    return 0
}

ledger_txn_scan() { # stdout：<id>\t<op>\t<res>\t<started>；只列 open，无时间窗
    _ledger_require_lock || return 5
    local i
    ledger_load || return 5
    for ((i = 0; i < _L_N_TXN; i++)); do
        [[ "${_L_TXN_STATE[$i]}" == "open" ]] || continue
        printf '%s\t%s\t%s\t%s\n' "${_L_TXN_ID[$i]}" "${_L_TXN_OP[$i]}" "${_L_TXN_RES[$i]}" "${_L_TXN_START[$i]}"
    done
    return 0
}

# ---------------------------------------------------------------------------
# 写：put / set_state / drop / ref_add / ref_remove
# ---------------------------------------------------------------------------
ledger_put() { # <res_id> <type> <name> <owner> <refs> <state> <delete> <identity> <session> <txn_id>
    _ledger_require_lock || return 5
    local res="$1" type="$2" name="$3" owner="$4" refs="$5" state="$6" del="$7" ident="$8" sess="$9" txn="${10}"
    local i t m
    ledger_load || return 5

    _ledger_ok_res_id "$res"       || { _ledger_audit "put-res"; return 5; }
    _ledger_ok_type "$type"        || { _ledger_audit "put-type"; return 5; }
    _ledger_name_ok "$type" "$name" || { _ledger_audit "put-name"; return 5; }
    _ledger_ok_owner "$owner"      || { _ledger_audit "put-owner"; return 5; }
    _ledger_refs_ok "$refs" "$owner" || { _ledger_audit "put-refs"; return 5; }
    _ledger_ok_state "$state"      || { _ledger_audit "put-state"; return 5; }
    _ledger_ok_delete "$del"       || { _ledger_audit "put-delete"; return 5; }
    _ledger_delete_ok "$type" "$del" || { _ledger_audit "put-delete-combo"; return 5; }
    _ledger_clean "$ident"         || { _ledger_audit "put-identity"; return 5; }
    _ledger_ok_session "$sess"     || { _ledger_audit "put-session"; return 5; }
    _ledger_ok_txn_id "$txn"       || { _ledger_audit "put-txn"; return 5; }

    # 前置条件：TXN 已存在且 open（唯一允许的调用序 txn_begin → put → 动作 → set_state）
    t="$(_ledger_find_txn "$txn")" || { _ledger_audit "put-txn-missing"; return 5; }
    [[ "${_L_TXN_STATE[$t]}" == "open" ]] || { _ledger_audit "put-txn-closed"; return 5; }

    if i="$(_ledger_find_res "$res")"; then
        _ledger_transition_ok "${_L_STATE[$i]}" "$state" || { _ledger_audit "put-transition"; return 5; }
        _ledger_drop_refs "$res"     # 覆盖已有资源：REFS 允许缩小，旧 REF 行必须先清（S-28 / A-2）
    else
        i=$_L_N_RES
        _L_N_RES=$((i + 1))
    fi
    _L_RES_ID[$i]="$res"; _L_TYPE[$i]="$type";  _L_NAME[$i]="$name";   _L_OWNER[$i]="$owner"
    _L_REFS[$i]="$refs";  _L_STATE[$i]="$state"; _L_DELETE[$i]="$del"; _L_IDENT[$i]="$ident"
    _L_SESSION[$i]="$sess"; _L_TXN[$i]="$txn"

    # 引用账：owner 一条必写；REFS 里其他模块补 consumer（保持 REFS 与 REF 行一致）
    # 同 _ledger_refs_ok：必须 IFS 拆分，不能靠未加引号的 ${refs//,/ }（会做路径名展开）
    _ledger_add_ref "$res" "$owner" owner
    local -a refmods
    IFS=',' read -r -a refmods <<< "$refs"
    for m in "${refmods[@]}"; do
        [[ "$m" == "$owner" ]] || _ledger_add_ref "$res" "$m" consumer
    done

    if ! _ledger_write; then _ledger_discard; return 5; fi
    return 0
}

ledger_set_state() { # <res_id> <state> [identity]；0 / 1 / 5
    _ledger_require_lock || return 5
    local res="$1" state="$2" ident="${3:-}" i
    # 参数合法性先于"资源是否存在"：非法入参一律 5，不许被 rc=1（不存在）掩盖（S-28 / A-5）
    _ledger_ok_state "$state" || { _ledger_audit "state-invalid"; return 5; }
    if [[ -n "$ident" ]]; then
        _ledger_clean "$ident" || { _ledger_audit "state-identity"; return 5; }
    fi
    ledger_load || return 5
    i="$(_ledger_find_res "$res")" || { _ledger_audit "state-missing-res"; return 1; }
    _ledger_transition_ok "${_L_STATE[$i]}" "$state" || { _ledger_audit "state-transition"; return 1; }
    if [[ -n "$ident" ]]; then
        _L_IDENT[$i]="$ident"
    fi
    _L_STATE[$i]="$state"
    if ! _ledger_write; then _ledger_discard; return 5; fi
    return 0
}

_ledger_remove_row() { # <res_id> <row_index>：调用方已持锁、load 且完成授权判定
    local res="$1" i="$2" j k n=0
    local -a a1=() a2=() a3=() a4=() a5=() a6=() a7=() a8=() a9=() a10=()
    for ((k = 0; k < _L_N_RES; k++)); do
        [[ $k -eq $i ]] && continue
        a1[$n]="${_L_RES_ID[$k]}"; a2[$n]="${_L_TYPE[$k]}";  a3[$n]="${_L_NAME[$k]}"
        a4[$n]="${_L_OWNER[$k]}";  a5[$n]="${_L_REFS[$k]}";  a6[$n]="${_L_STATE[$k]}"
        a7[$n]="${_L_DELETE[$k]}"; a8[$n]="${_L_IDENT[$k]}"; a9[$n]="${_L_SESSION[$k]}"
        a10[$n]="${_L_TXN[$k]}"
        n=$((n + 1))
    done
    _L_RES_ID=("${a1[@]}"); _L_TYPE=("${a2[@]}"); _L_NAME=("${a3[@]}"); _L_OWNER=("${a4[@]}")
    _L_REFS=("${a5[@]}"); _L_STATE=("${a6[@]}"); _L_DELETE=("${a7[@]}"); _L_IDENT=("${a8[@]}")
    _L_SESSION=("${a9[@]}"); _L_TXN=("${a10[@]}")
    _L_N_RES=$n
    LEDGER_ROWS=()
    for ((k = 0; k < n; k++)); do
        LEDGER_ROWS[$k]="RESOURCE|${_L_RES_ID[$k]}|${_L_TYPE[$k]}|${_L_NAME[$k]}|${_L_OWNER[$k]}|${_L_REFS[$k]}|${_L_STATE[$k]}|${_L_DELETE[$k]}|${_L_IDENT[$k]}|${_L_SESSION[$k]}|${_L_TXN[$k]}"
    done

    local -a b1=() b2=() b3=() b4=()
    n=0
    for ((j = 0; j < _L_N_REF; j++)); do
        [[ "${_L_REF_RES[$j]}" == "$res" ]] && continue
        b1[$n]="${_L_REF_RES[$j]}"; b2[$n]="${_L_REF_MOD[$j]}"
        b3[$n]="${_L_REF_KIND[$j]}"; b4[$n]="${_L_REF_STATE[$j]}"
        n=$((n + 1))
    done
    _L_REF_RES=("${b1[@]}"); _L_REF_MOD=("${b2[@]}"); _L_REF_KIND=("${b3[@]}"); _L_REF_STATE=("${b4[@]}")
    _L_N_REF=$n

    if ! _ledger_write; then _ledger_discard; return 5; fi
    return 0
}

ledger_drop() { # <res_id>；只在 PREPARING/ERROR 上允许（人工风险处置）
    _ledger_require_lock || return 5
    local res="$1" i
    ledger_load || return 5
    i="$(_ledger_find_res "$res")" || { _ledger_audit "drop-missing"; return 1; }
    case "${_L_STATE[$i]}" in
        PREPARING|ERROR) : ;;
        *) _ledger_audit "drop-refused"; return 1 ;;
    esac
    _ledger_remove_row "$res" "$i"
}

ledger_drop_deleted() { # <res_id> <expected_type> <expected_name> <expected_identity> <expected_session>；只接受已确认删除的 DELETING
    _ledger_require_lock || return 5
    [[ $# -eq 5 ]] || { _ledger_audit "drop-deleted-args"; return 5; }
    local res="$1" expected_type="$2" expected_name="$3"
    local expected_identity="$4" expected_session="$5" i
    [[ -n "$res" && -n "$expected_type" && -n "$expected_name" ]] || {
        _ledger_audit "drop-deleted-args"; return 5;
    }
    [[ -n "$expected_identity" && "$expected_identity" != "-" \
        && -n "$expected_session" && "$expected_session" != "-" ]] || {
        _ledger_audit "drop-deleted-snapshot-missing"; return 5;
    }
    ledger_load || return 5
    i="$(_ledger_find_res "$res")" || { _ledger_audit "drop-deleted-missing"; return 1; }
    [[ "${_L_STATE[$i]}" == "DELETING" ]] || {
        _ledger_audit "drop-deleted-state"; return 1;
    }
    if [[ "${_L_TYPE[$i]}" != "$expected_type" \
        || "${_L_NAME[$i]}" != "$expected_name" \
        || "${_L_IDENT[$i]}" != "$expected_identity" \
        || "${_L_SESSION[$i]}" != "$expected_session" ]]; then
        _ledger_audit "drop-deleted-snapshot"; return 1
    fi
    if _ledger_remove_row "$res" "$i"; then
        _ledger_audit "drop-deleted" 0
        return 0
    fi
    return 5
}

ledger_ref_add()    { _ledger_ref_mut add    "$1" "$2"; }
ledger_ref_remove() { _ledger_ref_mut remove "$1" "$2"; }

_ledger_ref_mut() { # <add|remove> <res_id> <module>
    _ledger_require_lock || return 5
    local how="$1" res="$2" mod="$3" i k n out m
    ledger_load || return 5
    i="$(_ledger_find_res "$res")" || { _ledger_audit "ref-missing-res"; return 1; }
    _ledger_ok_owner "$mod" || { _ledger_audit "ref-module"; return 5; }

    if [[ "$how" == "add" ]]; then
        case ",${_L_REFS[$i]}," in
            *",$mod,"*) return 0 ;;
        esac
        _L_REFS[$i]="${_L_REFS[$i]},$mod"
        _ledger_add_ref "$res" "$mod" consumer
    else
        [[ "$mod" == "${_L_OWNER[$i]}" ]] && { _ledger_audit "ref-owner"; return 1; }
        out=""
        local -a rparts
        IFS=',' read -r -a rparts <<< "${_L_REFS[$i]}"    # 不用未加引号的 ${...//,/ }：会做路径名展开（S-28 / A-1 同源）
        for m in "${rparts[@]}"; do
            [[ "$m" == "$mod" ]] && continue
            out="${out:+$out,}$m"
        done
        [[ -n "$out" ]] || { _ledger_audit "ref-last"; return 1; }
        _L_REFS[$i]="$out"
        local -a c1=() c2=() c3=() c4=()
        n=0
        for ((k = 0; k < _L_N_REF; k++)); do
            [[ "${_L_REF_RES[$k]}" == "$res" && "${_L_REF_MOD[$k]}" == "$mod" ]] && continue
            c1[$n]="${_L_REF_RES[$k]}"; c2[$n]="${_L_REF_MOD[$k]}"
            c3[$n]="${_L_REF_KIND[$k]}"; c4[$n]="${_L_REF_STATE[$k]}"
            n=$((n + 1))
        done
        _L_REF_RES=("${c1[@]}"); _L_REF_MOD=("${c2[@]}"); _L_REF_KIND=("${c3[@]}"); _L_REF_STATE=("${c4[@]}")
        _L_N_REF=$n
    fi
    if ! _ledger_write; then _ledger_discard; return 5; fi
    return 0
}

ledger_foreign_refs() { # <res_id> <owner> → 0 有他方引用（逐行打印）/ 1 无
    local res="$1" owner="$2" i m out=""
    local -a rparts
    ledger_load || return 1
    i="$(_ledger_find_res "$res")" || return 1
    IFS=',' read -r -a rparts <<< "${_L_REFS[$i]}"        # 同 A-1：不用未加引号的逗号拆分
    for m in "${rparts[@]}"; do
        [[ "$m" == "$owner" ]] || out+="${m}"$'\n'
    done
    [[ -n "$out" ]] || return 1
    printf '%s' "$out"
    return 0
}

# ---------------------------------------------------------------------------
# 恢复（§4.3）：处理 open 事务与无主现场；资源探测交给钩子，缺钩子即 rc=5
#   钩子 ledger_probe_resource <type> <name> <identity> <session>
#         → 0 EXISTS_MATCH / 1 EXISTS_FOREIGN / 2 UNREACHABLE
#   A 批（本文件）不产生 rc=3：没有任何删除动作，回滚不完整只能由 C 批的 rx_* 报告
# ---------------------------------------------------------------------------
ledger_recover() { # <owner> → 0 / 1 有 ERROR 或待重试 DELETING 行 / 5 不可用
    _ledger_require_lock || return 5
    local owner="$1" i id idx f base errs=0 dels=0 tid pend txn_rc=0
    ledger_load || return 5
    _ledger_paths

    # 删除/重命名全都发生在 $P1_STATE 与 ownership/ 之内：动手之前先确认"还是持锁时那一个目录"。
    # 拿不到判据就不许往下走（fail-closed）——否则下面的 rm 可能落在别人换上的目录里（S-32 自审追加）。
    if ! _ledger_dir_ok; then _ledger_audit "dir-swapped"; return 5; fi

    # ① 无主现场：必须"文件内 TXN_FILE 的 id == 文件名"才删，不凭像不像（§4.3）
    if [[ -d "$LEDGER_TXN_DIR" ]]; then
        for f in "$LEDGER_TXN_DIR"/*.txn; do
            # `-e || -L`：悬空链接也是"现场里有东西"，必须审出来，不许 continue 掉（S-34 / P2-02）。
            # 链接会在下一行 `ledger_txn_file_ok` 处被拒（要求 -f 且非链接），只审计不动手。
            [[ -e "$f" || -L "$f" ]] || continue
            if ! ledger_txn_file_ok "$f"; then _ledger_audit "txn-file-unsafe"; continue; fi
            base="$(basename -- "$f")"; id="${base%.txn}"
            if idx="$(_ledger_find_txn "$id")"; then
                # 账本里已有该事务：open → 交第 ② 段；done → 这是"收尾时删不掉"留下的残留，
                # 可以安全清掉（内容已无价值，账本才是权威），否则它会永久占位——因为孤儿清理只认"账本里没有的 id"
                # （S-31 / S-11）。aborted 的现场**不动**：§4.3 要求保留给人工取证。
                # 仍要内容自证："名字叫这个 id"不足为凭（S-32 自审追加）。
                if [[ "${_L_TXN_STATE[$idx]}" == "done" ]]; then
                    _ledger_txn_cleanup "$f" "$id" "txn-orphan-rm" "txn-orphan-mismatch"; txn_rc=$?
                    case "$txn_rc" in
                        0) _ledger_audit "txn-stale-done" ;;
                        1) dels=$((dels + 1)) ;;   # 该删没删成：待处理
                        *) : ;;                    # 2：证明不了这份现场是本事务的，审计已落，不计待处理
                    esac
                fi
                continue
            fi
            # 孤儿现场（账本里没有这个 id）的删除同样只走 `_ledger_txn_cleanup`（S-34 / P2-01）：
            # 入口那一次 `_ledger_dir_ok` 到现在已经隔了整个循环，删除前必须重新证明
            # ① 目录身份没变、② 属性合规、③ 文件内 TXN_FILE 的 id == 文件名。
            # `1`（该删没删成）计入"待处理"；`2`（证明不了归属，如内容 id 不符）只留审计——
            # 它本来就不是我们的东西，把它算成待处理会让 `recover` 永远返回 1（S-34 自审）。
            _ledger_txn_cleanup "$f" "$id" "txn-orphan-rm" "txn-orphan-mismatch"; txn_rc=$?
            case "$txn_rc" in
                0) _ledger_audit "txn-orphan" ;;
                1) dels=$((dels + 1)) ;;
                *) : ;;
            esac
        done
    fi

    # ② 逐个 open 事务：名下无待决资源 → 直接收尾；有 PREPARING/CREATED → 必须探测，缺钩子不得猜；
    #    有 DELETING → 只报告、不收尾（删除重试属 C 批，见 §4.3 表下注）
    local -a open_ids=()
    for ((i = 0; i < _L_N_TXN; i++)); do
        [[ "${_L_TXN_STATE[$i]}" == "open" ]] && open_ids+=("${_L_TXN_ID[$i]}")
    done
    local need_probe want_del
    for tid in ${open_ids[@]+"${open_ids[@]}"}; do
        pend=0; need_probe=0; want_del=0
        for ((i = 0; i < _L_N_RES; i++)); do
            [[ "${_L_TXN[$i]}" == "$tid" ]] || continue
            case "${_L_STATE[$i]}" in
                # DELETING 只许"保持原状 + 报告"：推进 ACTIVE 等于宣称待删对象仍归本事务所有（S-29 / A-04）
                DELETING)                pend=1; want_del=1 ;;
                PREPARING|CREATED)       pend=1; need_probe=1 ;;
            esac
        done
        if [[ $pend -eq 0 ]]; then
            # 收尾返回码必须区分（S-32 / P1-A）：`1` 只是"残留待处理"，
            # `5` 是"账本不可用/写盘失败"——把它降级成 1 等于把安全边界失败说成可继续恢复。
            ledger_txn_end "$tid" done >/dev/null; txn_rc=$?
            case "$txn_rc" in
                0) : ;;
                1) dels=$((dels + 1)) ;;
                *) _ledger_audit "txn-end-fatal"; return 5 ;;
            esac
            continue
        fi
        # 探测只为 PREPARING/CREATED 服务；只含 DELETING 的事务不需要钩子，也不许因缺钩子挡住报告
        if [[ $need_probe -eq 1 ]]; then
            if ! declare -F ledger_probe_resource >/dev/null 2>&1; then
                _ledger_audit "probe-unavailable"
                return 5
            fi
            for ((i = 0; i < _L_N_RES; i++)); do
                [[ "${_L_TXN[$i]}" == "$tid" ]] || continue
                case "${_L_STATE[$i]}" in
                    PREPARING|CREATED) : ;;
                    *) continue ;;
                esac
                # 钩子三态签名（§5.1）：0 EXISTS_MATCH / 1 EXISTS_FOREIGN / 2 UNREACHABLE
                ledger_probe_resource "${_L_TYPE[$i]}" "${_L_NAME[$i]}" "${_L_IDENT[$i]}" "${_L_SESSION[$i]}"
                case $? in
                    0) _L_STATE[$i]="ACTIVE" ;;
                    1) _L_STATE[$i]="ERROR"; _ledger_audit "foreign-resource" ;;
                    2) _L_STATE[$i]="ERROR"; _ledger_audit "unreachable" ;;
                    *) _L_STATE[$i]="ERROR"; _ledger_audit "probe-rc-invalid" ;;   # 契约外返回值按不可达处理，不猜
                esac
            done
            if ! _ledger_write; then _ledger_discard; return 5; fi
        fi
        # 有 DELETING 就**不收尾**：事务保持 open，等 C 批 rx_* 重试删除，达 3 次仍失败才转 ERROR（§4.3）
        if [[ $want_del -eq 1 ]]; then
            _ledger_audit "deleting-pending"
            continue
        fi
        ledger_txn_end "$tid" done >/dev/null; txn_rc=$?
        case "$txn_rc" in
            0) : ;;
            1) dels=$((dels + 1)) ;;
            *) _ledger_audit "txn-end-fatal"; return 5 ;;
        esac
    done

    # ③ ERROR 行汇总（不自动推进，交人工）+ 待 C 批重试的 DELETING 行（同样不推进）
    #    注意：`dels` 不在这一行清零——第 ① 段删除孤儿现场失败也要计入"待处理"
    errs=0
    for ((i = 0; i < _L_N_RES; i++)); do
        [[ "${_L_OWNER[$i]}" == "$owner" ]] || continue
        case "${_L_STATE[$i]}" in
            ERROR)    printf 'ERROR\t%s\t%s\t%s\n' "${_L_RES_ID[$i]}" "${_L_TYPE[$i]}" "${_L_NAME[$i]}"
                      errs=$((errs + 1)) ;;
            DELETING) printf 'DELETING\t%s\t%s\t%s\n' "${_L_RES_ID[$i]}" "${_L_TYPE[$i]}" "${_L_NAME[$i]}"
                      dels=$((dels + 1)) ;;
        esac
    done
    [[ $errs -gt 0 || $dels -gt 0 ]] && return 1
    return 0
}
