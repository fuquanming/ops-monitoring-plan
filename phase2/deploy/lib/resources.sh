# shellcheck shell=bash
# =============================================================================
# 资源声明解析与校验（M2-2）：resources.conf 的读取、占位符展开与逐行校验
#
# 用途：把 <module_dir>/resources.conf 解析成「7 字段、已展开」的行，并逐行做
#       语法、组合、作用域校验；本文件只解析与校验，不创建、不登记、不删除资源。
# 函数面（设计 §9.1 冻结，共 2 个）：
#   resources_load <module_dir> <module_id>
#       0=通过 1=语法与字段 2=占位符 3=AFTER 引用或成环 4=记录校验 5=文件缺失/形态不可用
#       结果：RES_COUNT、RES_IDS[]（保序）、RES_ROWS[]（展开后的 7 字段，仍用 | 分隔）
#       失败文案写 stderr 并置 RES_ERROR（RES_MISSING / RES_EMPTY，仅 rc=5 时非空）
#   resources_expand <text>
#       0=stdout 为展开值；1=展开失败，分类见 RES_EXPAND_CODE（1 结构、2 占位符/注入）
#       为什么返回码只有 0/1：返回面在 §9.1 冻结；两类失败对调用方是不同退出码，
#       所以分类放在 RES_EXPAND_CODE 里，由 resources_load 转成 1 或 2。
# 文件级状态：RES_ALLOW_UNITS/RES_ALLOW_USERS/RES_ALLOW_GROUPS、RES_ALLOW_LOADED
#
# 依赖：调用方必须先加载 lib/{paths,lib,allowlist}.sh 与
#       modules/exporter-framework/lib/manifest-validation.sh：
#       单条记录判定用 manifest_validate_record，读环境变量用 read_env_val。
#       本文件不加载任何其它文件——它只做解析，装配点由入口脚本负责（设计 §12.5 S3a）。
# 作用域：本文件只写 RES_ALLOW_*，绝不写 Manifest 侧放行集（P1-03，静态扫描 S4）。
# =============================================================================

declare -A RES_ALLOW_UNITS=()
declare -A RES_ALLOW_USERS=()
declare -A RES_ALLOW_GROUPS=()
RES_ALLOW_LOADED=0

RES_ERROR=""
RES_COUNT=0
RES_IDS=()
RES_ROWS=()

# 展开失败的分类：1=结构/语法（调用方回 1）；2=占位符或注入（调用方回 2）
RES_EXPAND_CODE=0
RES_EXPAND_WHY=""
# 最近一次展开成功的值。为什么不只用 stdout：调用方若写 x="$(resources_expand ...)"，
# 命令替换会在子 shell 里执行，RES_EXPAND_CODE/RES_EXPAND_WHY 就传不回来；
# 所以展开值同时放进 RES_EXPANDED，调用方在本 shell 直接调用后从这里取。
RES_EXPANDED=""

# paths.sh 实际定义的 45 个 P1_* 常量名：占位符只允许引用这些名字。
# 与 paths.sh 逐名相等由测试断言（D-13 / R-26），不得手工增删而不改那两条断言。
RES_P1_ALLOWED=(
    P1_ROOT P1_RUNTIME P1_LIBEXEC P1_ETC P1_ENV_DIR P1_ENV_FILE P1_INV_DIR
    P1_OR_DIR P1_ROUTES_DIR P1_SYSTEMD_DIR P1_CRON_DIR P1_COMPOSE_DIR
    P1_COMPOSE_FILE P1_PROM_DIR P1_PROM_TARGETS P1_PROM_TLS P1_ALERTMANAGER_DIR
    P1_BLACKBOX_DIR P1_BLACKBOX_TLS P1_GRAFANA_DIR P1_TLS P1_SECRETS P1_STATE
    P1_TEXTFILE P1_LOGS P1_BACKUPS P1_DATA P1_RUN P1_CA P1_CA_OUT P1_MANIFEST
    P1_UFW_STATE P1_NAT_STATE P1_CREATED_STATE P1_VERSION_FILE P1_AUDIT_LOG
    P1_PKG_DIR P1_PKG_INVENTORY P1_PKG_TEMPLATES P1_PKG_MONITOR P1_PKG_CERTS
    P1_SYSTEMD_UNIT_DIR P1_CRON_SYSTEM_DIR P1_OPENRESTY_CONF_DIR_DEFAULT
    P1_OPENRESTY_CONF_DIR_ALT
)

# P1_ROOT 的直接子目录（存变量名，比较时用 ${!名字} 取展开值）。
# 这些目录由平台创建：模块声明它们只能是 shared+keep（沿用），不能创建或独占。
RES_ROOT_CHILDREN=(
    P1_RUNTIME P1_LIBEXEC P1_ETC P1_TLS P1_SECRETS P1_STATE P1_TEXTFILE
    P1_LOGS P1_BACKUPS P1_DATA P1_RUN P1_CA
)

# 结构字符：会让路径在 glob、正则、manifest 的 type|path|extra 拼接层面产生歧义。
# 不含 $ { } —— 展开前它们是占位符语法，展开后另行判定。
_RES_META_CHARS=('*' '?' '[' ']' '%' '\' '^' '+' '(' ')')

# 统一的失败文案：资源声明第 <N> 行非法：<字段>=<值>（<原因>）：<文件>
_res_row_fail() {
    printf '[失败] 资源声明第 %s 行非法：%s=%s（%s）：%s\n' "$1" "$2" "$3" "$4" "$5" >&2
}

# 读 module.conf 的单个键：只做行匹配，不执行文件内容（SERVICE_* 是数据）。
# 返回 0=取到 1=键缺失 2=文件不可读；故意不复用 registry.sh 的读取函数，
# 这样本文件可以单独被测试加载，不引入额外依赖。
_res_conf_get() {
    local f="$1" k="$2" raw="" v=""
    if [[ ! -f "$f" || ! -r "$f" ]]; then
        return 2
    fi
    if raw="$(grep -E "^[[:space:]]*${k}=" "$f" 2>/dev/null | tail -1)"; then :; else raw=""; fi
    if [[ -z "$raw" ]]; then
        return 1
    fi
    v="${raw#*=}"
    v="${v%%[[:space:]]#*}"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    v="${v%$'\r'}"
    v="${v%\"}"
    v="${v#\"}"
    printf '%s' "$v"
    return 0
}

_res_p1_allowed() {
    local name="$1" item
    for item in "${RES_P1_ALLOWED[@]}"; do
        if [[ "$item" == "$name" ]]; then
            return 0
        fi
    done
    return 1
}

# 是否是 allowlist.sh 里的内置名字（内置名不归任何模块所有）
_res_is_builtin() {
    local type="$1" name="$2" item
    local -a pool=()
    case "$type" in
        systemd-unit) pool=(${ALLOW_SYSTEMD_UNITS[@]+"${ALLOW_SYSTEMD_UNITS[@]}"}) ;;
        user)         pool=(${ALLOW_USERS[@]+"${ALLOW_USERS[@]}"}) ;;
        group)        pool=(${ALLOW_GROUPS[@]+"${ALLOW_GROUPS[@]}"}) ;;
        *)            return 1 ;;
    esac
    for item in ${pool[@]+"${pool[@]}"}; do
        if [[ "$item" == "$name" ]]; then
            return 0
        fi
    done
    return 1
}

# 是否是 P1_ROOT 的直接子目录
_res_is_root_child() {
    local target="$1" item
    for item in "${RES_ROOT_CHILDREN[@]}"; do
        if [[ "$target" == "${!item}" ]]; then
            return 0
        fi
    done
    return 1
}

# 构建本模块自身的资源放行集：内置名单 ∪ 本模块 module.conf 的 SERVICE_*
#   为什么只认「自身」：这里是自述一致性，不是归属仲裁。模块声明别人的服务名
#   必须落到 rc=4，否则等于让模块自行扩大授权（归属问题留给 M2-6）。
_res_allowlists_build() {
    local module_dir="$1" mf="$1/module.conf"
    local name="" user="" grp="" rc1=0 rc2=0 rc3=0 n=""

    RES_ALLOW_LOADED=0
    RES_ALLOW_UNITS=()
    RES_ALLOW_USERS=()
    RES_ALLOW_GROUPS=()

    if ! declare -F allowlist_has >/dev/null 2>&1; then
        printf '[失败] 内置放行集未加载（缺少 lib/allowlist.sh），无法构建资源放行集\n' >&2
        return 4
    fi

    # module.conf 不可读时放行集退化为「内置名单 + 空」：本模块声明自身名字的行
    # 会落到 4 档，仍然 fail-closed，因此不新增返回码（§9.1 冻结 6）。
    if name="$(_res_conf_get "$mf" SERVICE_NAME)"; then rc1=0; else rc1=$?; fi
    if user="$(_res_conf_get "$mf" SERVICE_USER)"; then rc2=0; else rc2=$?; fi
    if grp="$(_res_conf_get "$mf" SERVICE_GROUP)"; then rc3=0; else rc3=$?; fi

    if [[ "$rc1" -eq 0 && "$name" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]; then
        RES_ALLOW_UNITS["$name.service"]=1
    elif [[ "$rc1" -eq 0 ]]; then
        warn "module.conf 的 SERVICE_NAME 不是合法名字，已跳过：<$name>"
    fi
    if [[ "$rc2" -eq 0 && "$user" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]; then
        RES_ALLOW_USERS["$user"]=1
    elif [[ "$rc2" -eq 0 ]]; then
        warn "module.conf 的 SERVICE_USER 不是合法名字，已跳过：<$user>"
    fi
    if [[ "$rc3" -eq 0 && "$grp" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]; then
        RES_ALLOW_GROUPS["$grp"]=1
    elif [[ "$rc3" -eq 0 ]]; then
        warn "module.conf 的 SERVICE_GROUP 不是合法名字，已跳过：<$grp>"
    fi

    for n in ${ALLOW_SYSTEMD_UNITS[@]+"${ALLOW_SYSTEMD_UNITS[@]}"}; do
        RES_ALLOW_UNITS["$n"]=1
    done
    for n in ${ALLOW_USERS[@]+"${ALLOW_USERS[@]}"}; do
        RES_ALLOW_USERS["$n"]=1
    done
    for n in ${ALLOW_GROUPS[@]+"${ALLOW_GROUPS[@]}"}; do
        RES_ALLOW_GROUPS["$n"]=1
    done

    RES_ALLOW_LOADED=1
    return 0
}

# 展开 $P1_XXX 与 ${INV:KEY}；其它 $ 形态一律拒绝（防止把数据当命令执行）
resources_expand() {
    local text="$1" out="" ch="" name="" inner="" key="" val="" i=0 n=0 len=0
    len=${#text}
    RES_EXPAND_CODE=0
    RES_EXPAND_WHY=""
    RES_EXPANDED=""

    while (( i < len )); do
        ch="${text:i:1}"
        if [[ "$ch" != '$' ]]; then
            out+="$ch"
            i=$((i + 1))
            continue
        fi
        n=$((i + 1))
        if [[ "${text:n:3}" == "P1_" ]]; then
            name="P1_"
            n=$((n + 3))
            while (( n < len )) && [[ "${text:n:1}" == [A-Za-z0-9_] ]]; do
                name+="${text:n:1}"
                n=$((n + 1))
            done
            if ! _res_p1_allowed "$name"; then
                RES_EXPAND_CODE=2
                RES_EXPAND_WHY="常量名不在允许清单：\$$name"
                return 1
            fi
            out+="${!name}"
            i=$n
            continue
        fi
        n=$((i + 1))
        if [[ "${text:n:1}" == '{' ]]; then
            inner=""
            n=$((i + 2))
            while (( n < len )) && [[ "${text:n:1}" != '}' ]]; do
                inner+="${text:n:1}"
                n=$((n + 1))
            done
            if (( n >= len )) || [[ "${inner:0:4}" != "INV:" ]]; then
                RES_EXPAND_CODE=2
                RES_EXPAND_WHY="无法识别的花括号占位符：\${${inner}}"
                return 1
            fi
            key="${inner:4}"
            if [[ ! "$key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
                RES_EXPAND_CODE=2
                RES_EXPAND_WHY="环境变量键名非法：$key（只允许大写字母、数字与下划线）"
                return 1
            fi
            if ! declare -F read_env_val >/dev/null 2>&1; then
                RES_EXPAND_CODE=2
                RES_EXPAND_WHY="读取环境变量的函数未加载（缺少 lib/lib.sh）"
                return 1
            fi
            if val="$(read_env_val "$key" 2>/dev/null)"; then :; else val=""; fi
            if [[ -z "$val" ]]; then
                RES_EXPAND_CODE=2
                RES_EXPAND_WHY="环境变量为空或不存在：$key"
                return 1
            fi
            out+="$val"
            i=$((n + 1))
            continue
        fi
        RES_EXPAND_CODE=2
        RES_EXPAND_WHY="字段里出现无法识别的 \$ 形态（只接受 \$P1_XXX 与 \${INV:KEY}）"
        return 1
    done
    RES_EXPANDED="$out"
    printf '%s' "$out"
    return 0
}

# 结构字符检查（一律 rc=1）：phase=raw 查原文字段，phase=full 查展开后的值
_res_path_syntax() {
    local v="$1" label="$2" phase="$3" ch
    _RES_SYNTAX_WHY=""
    if [[ "$v" == *[$'\001'-$'\037'$'\177']* ]]; then
        _RES_SYNTAX_WHY="$label 含控制字符"
        return 1
    fi
    if [[ "$v" == *'|'* ]]; then
        _RES_SYNTAX_WHY="$label 含竖线（会破坏 7 字段结构）"
        return 1
    fi
    if [[ "$v" == *'..'* ]]; then
        _RES_SYNTAX_WHY="$label 含 .."
        return 1
    fi
    if [[ "$v" == *'//'* ]]; then
        _RES_SYNTAX_WHY="$label 含 //"
        return 1
    fi
    if [[ "$v" == *'.' ]]; then
        _RES_SYNTAX_WHY="$label 以点号结尾"
        return 1
    fi
    for ch in "${_RES_META_CHARS[@]}"; do
        if [[ "$v" == *"$ch"* ]]; then
            _RES_SYNTAX_WHY="$label 含非法字符：$ch"
            return 1
        fi
    done
    if [[ "$phase" != "raw" ]]; then
        for ch in '$' '{' '}'; do
            if [[ "$v" == *"$ch"* ]]; then
                _RES_SYNTAX_WHY="$label 展开后仍含非法字符：$ch"
                return 1
            fi
        done
    fi
    return 0
}

# 命令执行形态检查（一律 rc=2）：反引号、;、&&、$(
_res_has_injection() {
    local v="$1"
    if [[ "$v" == *'`'* || "$v" == *';'* || "$v" == *'&&'* || "$v" == *'$('* ]]; then
        return 0
    fi
    return 1
}

# OWNERSHIP/DELETE 枚举与组合矩阵（§9.2.1），以及内置名的组合限制
_res_check_enum() {
    local n="$1" conf="$2" type="$3" target="$4" own="$5" del="$6"
    case "$own" in
        create|ensure|adopt|shared) ;;
        *) _res_row_fail "$n" "OWNERSHIP" "$own" "只接受 create|ensure|adopt|shared" "$conf"; return 1 ;;
    esac
    case "$del" in
        exact|keep|manual) ;;
        *) _res_row_fail "$n" "DELETE" "$del" "只接受 exact|keep|manual" "$conf"; return 1 ;;
    esac
    case "$own" in
        create)
            [[ "$del" == "exact" || "$del" == "manual" ]] \
                || { _res_row_fail "$n" "OWNERSHIP|DELETE" "$own|$del" "create 只能配 exact|manual" "$conf"; return 1; } ;;
        ensure)
            [[ "$del" == "exact" || "$del" == "keep" ]] \
                || { _res_row_fail "$n" "OWNERSHIP|DELETE" "$own|$del" "ensure 只能配 exact|keep" "$conf"; return 1; } ;;
        adopt)
            [[ "$del" == "exact" ]] \
                || { _res_row_fail "$n" "OWNERSHIP|DELETE" "$own|$del" "adopt 只能配 exact" "$conf"; return 1; } ;;
        shared)
            [[ "$del" == "keep" ]] \
                || { _res_row_fail "$n" "OWNERSHIP|DELETE" "$own|$del" "shared 只能配 keep" "$conf"; return 1; } ;;
    esac
    if _res_is_builtin "$type" "$target"; then
        if [[ "$own" != "shared" || "$del" != "keep" ]]; then
            _res_row_fail "$n" "OWNERSHIP|DELETE" "$own|$del" "内置名字 $target 只能以 shared|keep 声明" "$conf"
            return 1
        fi
    fi
    return 0
}

# 第一遍：逐行做语法、字段、组合、展开与记录校验；成功时填 RES_IDS/RES_ROWS
_res_scan_file() {
    local conf="$1" line="" n=0 cnt=0 rc=0
    local ID TYPE TARGET EXTRA OWN DELETE AFTER pipes="" x_target="" x_extra="" m_extra=""
    local item=""
    local -A seen=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        if [[ "$line" =~ ^[[:space:]]*(#|$) ]]; then
            continue
        fi
        if [[ "$line" == *[$'\001'-$'\037'$'\177']* ]]; then
            _res_row_fail "$n" "整行" "$line" "含控制字符（含 CRLF 的 CR）" "$conf"
            rc=1
            break
        fi
        pipes="${line//[^|]/}"
        if [[ ${#pipes} -ne 6 ]]; then
            _res_row_fail "$n" "字段数" "${#pipes}" "必须用 6 个竖线分隔出 7 个字段" "$conf"
            rc=1
            break
        fi
        IFS='|' read -r ID TYPE TARGET EXTRA OWN DELETE AFTER <<< "$line"
        if [[ -z "$ID" || -z "$TYPE" || -z "$TARGET" || -z "$EXTRA" || -z "$OWN" || -z "$DELETE" || -z "$AFTER" ]]; then
            _res_row_fail "$n" "空字段" "$line" "7 个字段都必须有值（EXTRA/AFTER 用 - 表示无）" "$conf"
            rc=1
            break
        fi
        if [[ ! "$ID" =~ ^[a-z][a-z0-9_]{1,31}$ ]]; then
            _res_row_fail "$n" "RES_ID" "$ID" "必须匹配 ^[a-z][a-z0-9_]{1,31}$" "$conf"
            rc=1
            break
        fi
        if [[ -n "${seen[$ID]+x}" ]]; then
            _res_row_fail "$n" "RES_ID" "$ID" "在文件内重复" "$conf"
            rc=1
            break
        fi
        seen["$ID"]=1
        case "$TYPE" in
            file|dir|symlink|systemd-unit|user|group) ;;
            # M3-3 Docker 声明复用下方 manifest_validate_record 的既有字段校验。
            docker-image|docker-network) ;;
            *)
                _res_row_fail "$n" "TYPE" "$TYPE" "本阶段只解析 file|dir|symlink|systemd-unit|user|group|docker-image|docker-network" "$conf"
                rc=1
                break
                ;;
        esac
        if ! _res_check_enum "$n" "$conf" "$TYPE" "$TARGET" "$OWN" "$DELETE"; then
            rc=1
            break
        fi
        # 结构类先判（1），注入类后判（2）：同一字段两类都命中时按 1 报（§9.3 冻结）
        if ! _res_path_syntax "$TARGET" "TARGET" raw; then
            _res_row_fail "$n" "TARGET" "$TARGET" "$_RES_SYNTAX_WHY" "$conf"
            rc=1
            break
        fi
        if ! _res_path_syntax "$EXTRA" "EXTRA" raw; then
            _res_row_fail "$n" "EXTRA" "$EXTRA" "$_RES_SYNTAX_WHY" "$conf"
            rc=1
            break
        fi
        if _res_has_injection "$TARGET" || _res_has_injection "$EXTRA"; then
            _res_row_fail "$n" "TARGET|EXTRA" "$TARGET|$EXTRA" "含命令执行形态（反引号、分号、双与号、命令替换）" "$conf"
            rc=2
            break
        fi
        if resources_expand "$TARGET" >/dev/null; then
            x_target="$RES_EXPANDED"
        else
            _res_row_fail "$n" "TARGET" "$TARGET" "$RES_EXPAND_WHY" "$conf"
            rc="${RES_EXPAND_CODE:-1}"
            break
        fi
        if resources_expand "$EXTRA" >/dev/null; then
            x_extra="$RES_EXPANDED"
        else
            _res_row_fail "$n" "EXTRA" "$EXTRA" "$RES_EXPAND_WHY" "$conf"
            rc="${RES_EXPAND_CODE:-1}"
            break
        fi
        # 展开结果必须重跑一次结构检查：${INV:KEY} 来自环境变量，值里可以带 | 或 ..
        if ! _res_path_syntax "$x_target" "TARGET" full; then
            _res_row_fail "$n" "TARGET" "$x_target" "$_RES_SYNTAX_WHY" "$conf"
            rc=1
            break
        fi
        if ! _res_path_syntax "$x_extra" "EXTRA" full; then
            _res_row_fail "$n" "EXTRA" "$x_extra" "$_RES_SYNTAX_WHY" "$conf"
            rc=1
            break
        fi
        if [[ "$TYPE" == "dir" ]]; then
            if [[ "$x_target" == "$P1_ROOT" ]]; then
                _res_row_fail "$n" "TARGET" "$x_target" "根目录记录由安装主流程登记，模块不得声明" "$conf"
                rc=1
                break
            fi
            if _res_is_root_child "$x_target" && [[ "$OWN" != "shared" || "$DELETE" != "keep" ]]; then
                _res_row_fail "$n" "TARGET" "$x_target" "根目录直接子目录只能以 shared|keep 声明" "$conf"
                rc=1
                break
            fi
        fi
        # 单行形态是 A14 判据的机械前提：不得拆行、不得改成 return
        m_extra="$x_extra"
        if [[ "$m_extra" == "-" ]]; then
            m_extra=""
        fi
        if manifest_validate_record "$TYPE" "$x_target" "$m_extra"; then :; else rc=4; break; fi
        RES_IDS[cnt]="$ID"
        RES_ROWS[cnt]="$ID|$TYPE|$x_target|$x_extra|$OWN|$DELETE|$AFTER"
        cnt=$((cnt + 1))
    done < "$conf"

    if [[ "$rc" -ne 0 ]]; then
        RES_COUNT=0
        return "$rc"
    fi
    RES_COUNT=$cnt
    if [[ "$RES_COUNT" -eq 0 ]]; then
        RES_ERROR="RES_EMPTY"
        printf '[失败] 资源声明为 0 条：%s\n' "$conf" >&2
        printf '[修复] 确认文件未被截断（每行 7 个字段，注释行以 # 开头）：%s\n' "$conf" >&2
        return 5
    fi
    return 0
}

# 第二遍之一：symlink 形状（要看到全表才知道 EXTRA 有没有对应的 file 记录）
_res_check_symlink_shape() {
    local conf="$1" i=0 row="" ID TYPE TARGET EXTRA OWN DELETE AFTER
    local -A file_targets=()

    for ((i = 0; i < RES_COUNT; i++)); do
        IFS='|' read -r ID TYPE TARGET EXTRA OWN DELETE AFTER <<< "${RES_ROWS[i]}"
        if [[ "$TYPE" == "file" ]]; then
            file_targets["$TARGET"]=1
        fi
    done
    for ((i = 0; i < RES_COUNT; i++)); do
        IFS='|' read -r ID TYPE TARGET EXTRA OWN DELETE AFTER <<< "${RES_ROWS[i]}"
        if [[ "$TYPE" != "symlink" ]]; then
            continue
        fi
        if [[ "$(dirname "$TARGET")" != "$P1_SYSTEMD_UNIT_DIR" ]]; then
            _res_row_fail "$((i + 1))" "TARGET" "$TARGET" "符号链接的父目录必须是 $P1_SYSTEMD_UNIT_DIR" "$conf"
            return 1
        fi
        if [[ -z "${file_targets[$EXTRA]+x}" ]]; then
            _res_row_fail "$((i + 1))" "EXTRA" "$EXTRA" "符号链接目标必须是本文件里某条 file 记录的 TARGET" "$conf"
            return 1
        fi
    done
    return 0
}

# 第二遍之二：AFTER 引用（- / 已定义 RES_ID / @模块名）与成环
_res_check_after() {
    local conf="$1" i=0 row="" ID TYPE TARGET EXTRA OWN DELETE AFTER cur="" hops=0
    local -A after_of=()

    for ((i = 0; i < RES_COUNT; i++)); do
        IFS='|' read -r ID TYPE TARGET EXTRA OWN DELETE AFTER <<< "${RES_ROWS[i]}"
        after_of["$ID"]="$AFTER"
    done
    for ((i = 0; i < RES_COUNT; i++)); do
        IFS='|' read -r ID TYPE TARGET EXTRA OWN DELETE AFTER <<< "${RES_ROWS[i]}"
        if [[ "$AFTER" == "-" ]]; then
            continue
        fi
        if [[ "$AFTER" == @* ]]; then
            if [[ ! "$AFTER" =~ ^@[a-z][a-z0-9_-]{1,31}$ ]]; then
                _res_row_fail "$((i + 1))" "AFTER" "$AFTER" "跨模块引用必须匹配 ^@[a-z][a-z0-9_-]{1,31}$" "$conf"
                return 3
            fi
            continue
        fi
        if [[ -z "${after_of[$AFTER]+x}" ]]; then
            _res_row_fail "$((i + 1))" "AFTER" "$AFTER" "引用的 RES_ID 在本文件内不存在" "$conf"
            return 3
        fi
    done
    # 成环：沿 AFTER 走，超过行数即为环（本地引用才可能成环，@模块 已在上一步跳过）
    for ((i = 0; i < RES_COUNT; i++)); do
        IFS='|' read -r ID TYPE TARGET EXTRA OWN DELETE AFTER <<< "${RES_ROWS[i]}"
        cur="$ID"
        hops=0
        while [[ -n "${after_of[$cur]+x}" && "${after_of[$cur]}" != "-" ]]; do
            cur="${after_of[$cur]}"
            if [[ "$cur" == @* ]]; then
                break
            fi
            hops=$((hops + 1))
            if (( hops > RES_COUNT )); then
                _res_row_fail "$((i + 1))" "AFTER" "$AFTER" "引用成环" "$conf"
                return 3
            fi
        done
    done
    return 0
}

# resources_load <module_dir> <module_id>
#   返回 0=通过 1=语法与字段 2=占位符 3=AFTER 4=记录校验 5=文件缺失/形态不可用
resources_load() {
    local module_dir="${1:-}" module_id="${2:-}" conf="" root_real="" rc=0
    local mv_scope_saved="${MV_SCOPE-}" mv_nofs_saved="${MV_NOFS-0}" mv_root_saved="${MV_ROOT_REAL-}"

    RES_ERROR=""
    RES_COUNT=0
    RES_IDS=()
    RES_ROWS=()
    RES_EXPAND_CODE=0
    RES_EXPAND_WHY=""

    if [[ -z "$module_dir" || -z "$module_id" ]]; then
        printf '[失败] resources_load 参数缺失：module_dir=<%s> module_id=<%s>\n' "$module_dir" "$module_id" >&2
        return 1
    fi
    conf="$module_dir/resources.conf"

    # 形态判定先于一切：uninstall 的致命门只看 rc==5。若把空文件或符号链接当成
    # 「0 条声明」，把文件截断或换成链接就能让「未声明资源」通过拒绝卸载的检查。
    if [[ ! -f "$conf" || -L "$conf" || ! -r "$conf" ]]; then
        RES_ERROR="RES_MISSING"
        printf '[失败] 资源声明缺失或形态不可用（缺失/非普通文件/符号链接/不可读）：%s\n' "$conf" >&2
        printf '[修复] 恢复为实体普通文件（不得是符号链接）后重试：%s\n' "$conf" >&2
        return 5
    fi
    if ! declare -F "manifest_validate_record" >/dev/null 2>&1; then
        printf '[失败] 记录校验器未加载（缺少 manifest-validation.sh），无法校验资源声明\n' >&2
        return 4
    fi
    if ! _res_allowlists_build "$module_dir"; then
        return 4
    fi
    # 预检模式：全新安装时 P1_ROOT 可能还不存在，所以用 realpath -m 而不是 -e
    if root_real="$(realpath -m "${P1_ROOT-}" 2>/dev/null)"; then :; else root_real=""; fi
    if [[ -z "$root_real" ]]; then
        printf '[失败] 无法解析安装根目录（P1_ROOT=<%s>），资源声明无法校验\n' "${P1_ROOT-}" >&2
        return 4
    fi

    MV_SCOPE="resource"
    MV_NOFS=1
    MV_ROOT_REAL="$root_real"
    if _res_scan_file "$conf"; then
        rc=0
    else
        rc=$?
    fi
    if [[ "$rc" -eq 0 ]]; then
        if ! _res_check_symlink_shape "$conf"; then
            rc=1
        fi
        if [[ "$rc" -eq 0 ]]; then
            if ! _res_check_after "$conf"; then
                rc=3
            fi
        fi
    fi
    # 无论成败都恢复调用前的三个值，恢复后直接返回原码，不得被清理逻辑覆盖
    MV_SCOPE="$mv_scope_saved"
    MV_NOFS="$mv_nofs_saved"
    MV_ROOT_REAL="$mv_root_saved"
    return "$rc"
}
