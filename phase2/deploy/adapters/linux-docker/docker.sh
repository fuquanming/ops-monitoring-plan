# shellcheck shell=bash
# =============================================================================
# Linux 适配层：Docker Engine（网络 / 镜像）+ 三态探测钩子（M3-3-B 批）
# 契约：M3-3-实施设计.md §5.3（函数面）、§4.3（身份与三态）、§4.4（镜像 digest）
# 证据：R-117（按 ID 删网络）、T-07、T-08、三态 MATCH/FOREIGN/UNREACHABLE
#
# 约定（逐条有设计条款对应，改任一条都要同步 §5.3）：
#   1. 不 die、不 exit、不打印进度文案；诊断走 stderr，stdout 只放值（沿用 M2-1 §2.1）。
#   2. **所有外部命令的唯一出口是 `ledger_run_ext`**（它同时关 fd 8/9，R-102/R-58）：
#      本文件除 `_docker_ext` 外不出现裸 `docker` 调用，静态断言 D-13 守着这一条。
#   3. 查询类只有三种结果：0 有值 / 1 对象明确不存在 / 2 无法判定（daemon 不可达、
#      命令缺失、输出不合格式）。**"无法判定"不得折叠成"不存在"**（P1-08 / §4.3）。
#   4. 存在性只认 `inspect` 的成功输出与固定形状（网络 64 位 hex、镜像 `sha256:<64hex>`）；
#      错误分类只认 CLI 的"不存在"文案，其余一律 2——宁可判"无法判定"，不猜"没有"。
#   5. `docker_res_remove_network` **按 Engine ID 删**，不按名字删（R-117）：按名字删时，
#      校验与 `rm` 之间同名新网络会被误删；按 ID 删时目标不存在就失败，不会误伤。
#      删除前必须重新 `inspect` 名字，把 ID 与 `io.monitoring.session` 都比一遍，
#      不一致即返回 **3**（身份不符拒绝）且不做任何删除。
#   6. 镜像不做"创建-登记"（§4.4）：`ensure_image` 只保证"声明的 digest 在本地"，
#      digest 不符**必须重拉**，不得沿用同名镜像；`DELETE` 恒为 keep，本文件不提供 rmi。
# =============================================================================

DOCKER_LAST_OUT=""          # `_docker_capture` 的输出（含 stderr 合并），仅供本文件内使用
DOCKER_ABSENT_RE='No such (network|image|container|object)'
# 镜像 ref 形状：`<registry-host>[:port]/<path>@sha256:<64hex>`
#   审计 `B37-04`：原来只允许 `[A-Za-z0-9._/-]`，把带端口的私有仓库
#   （`registry.example.com:5000/team/image@sha256:...`）当成非法输入整条拒掉。
#   冒号只在**第一段**（registry host）合法，路径段不许带冒号——既覆盖端口，
#   又不让 `repo:tag` 之后的路径段混进怪东西；首字符仍禁 `-`（参数注入面）。
DOCKER_IMAGE_REF_RE='^[A-Za-z0-9][A-Za-z0-9._:-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)*@sha256:[0-9a-f]{64}$'

# 外部命令唯一出口：ledger_run_ext 缺失时返回 70（调用方一律当失败处理，不会误解成"不存在"）
_docker_ext() {
    if ! declare -F ledger_run_ext >/dev/null 2>&1; then
        printf '_docker_ext：缺少 ledger_run_ext（未载入 deploy/lib/ledger.sh）\n' >&2
        return 70
    fi
    ledger_run_ext "$@"
}

# 运行并把 stdout+stderr 收进 DOCKER_LAST_OUT（合并是为了在失败时读到 CLI 的错误文案）
_docker_capture() {
    local out="" rc=0
    out="$(_docker_ext "$@" 2>&1)" || rc=$?
    DOCKER_LAST_OUT="$out"
    return "$rc"
}

_docker_avail() { command -v docker >/dev/null 2>&1; }

# 错误文案是否明确表示"对象不存在"：是 → 0；否则 → 1（调用方据此判 2）
_docker_absent() {
    [[ "${1:-}" =~ $DOCKER_ABSENT_RE ]]
}

# 探测身份：0 + stdout 身份（网络=64 位 hex / 镜像=sha256:<64hex>）；1 不存在；2 无法判定
# 入参形状先自证：`--` 之外的任何"-"开头都会被 docker 当成选项（参数注入面），
# 所以不合规的名字**一步都不递给 docker**，直接判"无法判定"。
_docker_probe() {
    local t="${1:-}" n="${2:-}" rc=0 line="" id=""
    [[ -n "$n" ]] || return 2
    case "$t" in
        network) [[ "$n" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]] || return 2 ;;
        image)   [[ "$n" =~ $DOCKER_IMAGE_REF_RE ]] || return 2 ;;
        *) return 2 ;;
    esac
    _docker_avail || return 2
    case "$t" in
        network) _docker_capture docker network inspect --format '{{.Id}}' -- "$n" ;;
        image)   _docker_capture docker image inspect --format '{{.Id}}' -- "$n" ;;
    esac || rc=$?
    (( rc == 0 )) || { _docker_absent "$DOCKER_LAST_OUT" && return 1; return 2; }
    # 逐行取**第一个形状吻合**的值，而不是"第一行"：stderr 合并进来后，daemon 的
    # WARNING 可能排在值前面，取首行会把"有值"误判成"无法判定"（宁可漏判，不许错判方向）。
    while IFS= read -r line; do
        line="${line%$'\r'}"
        line="${line//[[:space:]]/}"
        [[ -n "$line" ]] || continue
        case "$t" in
            network) [[ "$line" =~ ^[0-9a-f]{64}$ ]] || continue ;;
            image)   [[ "$line" =~ ^sha256:[0-9a-f]{64}$ ]] || continue ;;
        esac
        id="$line"
        break
    done <<< "$DOCKER_LAST_OUT"
    [[ -n "$id" ]] || return 2
    printf '%s\n' "$id"
    return 0
}

# 读取网络标签原值：0 + stdout 值；1 无此标签；2 无法判定（含网络不存在——那种情况
# 必须先由 `docker_res_exists` 判掉，本函数不把"网络没了"说成"标签没有"）
# 取值的纪律与 `_docker_probe` 一致（审计 `B-R4`）：**不取首行**，取第一个形状吻合的行。
# stderr 合并后 `WARNING: ...` / `Cannot connect ...` 会排在值前面，取首行会把
# "有标签"误判成"无标签"（方向错在 fail-closed 之外：会让一次正常删除被拒成身份不符）。
DOCKER_LABEL_VALUE_RE='^[A-Za-z0-9][A-Za-z0-9._:@-]{0,127}$'
_docker_network_label() {
    local n="${1:-}" k="${2:-}" rc=0 line="" val=""
    [[ -n "$n" ]] || return 2
    [[ "$k" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || return 2
    _docker_avail || return 2
    _docker_capture docker network inspect --format "{{index .Labels \"$k\"}}" -- "$n" || rc=$?
    (( rc == 0 )) || return 2
    while IFS= read -r line; do
        line="${line%$'\r'}"
        [[ -n "${line//[[:space:]]/}" ]] || continue
        # 含空白的行一定是诊断文本（标签值里没有空格：session/owner/generation/root 都是
        # 无空格的标识符），不剥空白再比——剥了反而让 "WARNING: ... /root/.x" 这类行漏过
        [[ "$line" == *[[:space:]]* ]] && continue
        [[ "$line" == "<no value>" ]] && continue        # 明确"没有该标签"
        [[ "$line" =~ $DOCKER_LABEL_VALUE_RE ]] || continue
        val="$line"
        break
    done <<< "$DOCKER_LAST_OUT"
    [[ -n "$val" ]] || return 1
    printf '%s\n' "$val"
    return 0
}

# ---------------------------------------------------------------------------
# §5.3 函数面
# ---------------------------------------------------------------------------

docker_available() { _docker_avail; }

# 0 可用 / 1 daemon 不可用（含命令缺失）
docker_daemon_ok() {
    _docker_avail || return 1
    _docker_capture docker info >/dev/null
}

# <network|image> <name>：0 存在 / 1 不存在 / 2 探测失败
docker_res_exists() {
    local t="${1:-}" n="${2:-}"
    _docker_probe "$t" "$n" >/dev/null
}

# <network|image> <name>：0 + stdout 身份 / 1 / 2
docker_res_identity() {
    local t="${1:-}" n="${2:-}"
    _docker_probe "$t" "$n"
}

# <name> <key>：0 + stdout 值 / 1 无此标签 / 2 失败
docker_res_network_label() {
    _docker_network_label "${1:-}" "${2:-}"
}

# IPv4 点分四段：每段必须是 0-255 的十进制数（不许前导 0 之外的怪形状由 docker 兜底）
_docker_ipv4_ok() {
    local ip="${1:-}" a b c d
    [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    a="${BASH_REMATCH[1]}" b="${BASH_REMATCH[2]}" c="${BASH_REMATCH[3]}" d="${BASH_REMATCH[4]}"
    (( 10#$a <= 255 && 10#$b <= 255 && 10#$c <= 255 && 10#$d <= 255 ))
}

# CIDR：地址合规 + 前缀 0-32（审计 `B-R5`：只判"像不像 CIDR"会放过
# `999.999.999.999/99` 这种纯形状通过、数值越界的值，白让 docker 去拒）
_docker_cidr_ok() {
    local cidr="${1:-}" ip="" pf=""
    [[ "$cidr" == */* ]] || return 1
    ip="${cidr%/*}"
    pf="${cidr#*/}"
    [[ "$pf" =~ ^[0-9]{1,2}$ ]] || return 1
    (( 10#$pf <= 32 )) || return 1
    _docker_ipv4_ok "$ip"
}

# <name> <subnet> <gw> <label...>：0 成功 / 1 失败
# 标签与创建是**同一条命令**（§4.3：不留"先建后打标"的窗口）
docker_res_create_network() {
    local name="${1:-}" subnet="${2:-}" gw="${3:-}" rc=0 l=""
    shift 3 2>/dev/null || true
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]] || { printf 'docker_res_create_network：网络名不合规：%s\n' "$name" >&2; return 1; }
    [[ -n "$subnet" && -n "$gw" ]] || { printf 'docker_res_create_network：subnet/gateway 不能为空\n' >&2; return 1; }
    # 形状与**数值范围**自证：不合规的值不递给 docker（选项注入面 + "写错网段"是难回滚的
    # 破坏性错误）。subnet/gateway 是否互相包含由 docker 判，判不过就是创建失败 → rc=1。
    _docker_cidr_ok "$subnet" || { printf 'docker_res_create_network：subnet 不是合法 CIDR 或数值越界：%s\n' "$subnet" >&2; return 1; }
    _docker_ipv4_ok "$gw" || { printf 'docker_res_create_network：gateway 不是合法 IPv4 或数值越界：%s\n' "$gw" >&2; return 1; }
    [[ $# -ge 1 ]] || { printf 'docker_res_create_network：至少需要一个 --label\n' >&2; return 1; }
    local -a largs=()
    for l in "$@"; do
        [[ "$l" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}=.*$ ]] || { printf 'docker_res_create_network：标签形状不合规：%s\n' "$l" >&2; return 1; }
        largs+=(--label "$l")
    done
    _docker_capture docker network create --driver bridge --subnet "$subnet" --gateway "$gw" \
        "${largs[@]}" -- "$name" || rc=$?
    (( rc == 0 )) || { printf 'docker_res_create_network：创建失败：%s\n' "$DOCKER_LAST_OUT" >&2; return 1; }
    return 0
}

# <name> <expected_id> <expected_session>：0 已删 / 1 未删成 / 3 身份不符（拒绝，不删）
# R-117：删除动作必须用 expected_id；名字只用来**复核**，不能直接拿去删
docker_res_remove_network() {
    local name="${1:-}" want="${2:-}" sess_want="${3:-}" rc=0 id="" sess=""
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] || { printf 'docker_res_remove_network：期望 ID 不是 64 位 hex，拒绝按其删除\n' >&2; return 3; }
    [[ -n "$sess_want" ]] || { printf 'docker_res_remove_network：缺期望 session，无法证明归属\n' >&2; return 3; }
    _docker_avail || { printf 'docker_res_remove_network：无 docker 命令\n' >&2; return 1; }

    # ① 按名字重新取身份：不存在 = 没有可删对象（**不按 ID 盲删**，那会越过"身份要证明"）
    #    区分 probe 的两种非零（审计 `B-R8`）：1 = 名字下确实没有对象；2 = 判不了（daemon
    #    不可达 / 输出不合形状）。返回码不变（都算"未删成" = 1），但诊断必须能分开——
    #    把"探不到"写成"没有"，会让值班的人以为已经删干净。
    id="$(_docker_probe network "$name")" || rc=$?
    if (( rc != 0 )); then
        if (( rc == 1 )); then
            printf 'docker_res_remove_network：同名网络已不存在（无可删对象）\n' >&2
        else
            printf 'docker_res_remove_network：无法判定同名网络状态（probe rc=%s，疑似 daemon 不可达或输出不合形状），未删除\n' "$rc" >&2
        fi
        return 1
    fi
    # ② 名字还在，但已经不是"账本里那一个" → 3，一步都不动（T-07 / R-117 的核心）
    [[ "$id" == "$want" ]] || { printf 'docker_res_remove_network：同名网络的 ID 已变（%s != %s），拒绝删除\n' "$id" "$want" >&2; return 3; }
    sess="$(_docker_network_label "$name" io.monitoring.session)" || {
        printf 'docker_res_remove_network：取不到 io.monitoring.session，无法证明归属\n' >&2
        return 3
    }
    [[ "$sess" == "$sess_want" ]] || { printf 'docker_res_remove_network：session 不符（%s != %s），拒绝删除\n' "$sess" "$sess_want" >&2; return 3; }
    # ③ 身份三项吻合，才按 Engine ID 删（此时即使同名新网络出现也不会误伤）
    rc=0      # 与 `ensure_image` 同一条纪律：外部调用前把失败码归零，不让上游的码混进来
    _docker_capture docker network rm -- "$want" || rc=$?
    (( rc == 0 )) || { printf 'docker_res_remove_network：rm 失败：%s\n' "$DOCKER_LAST_OUT" >&2; return 1; }
    return 0
}

# RepoDigests 里是否存在**digest 精确等于** `want` 的条目：读 DOCKER_LAST_OUT 的每一行
# 审计 `B-R6`：原来用 `grep -Fq <want>` 做子串命中，"包含该 digest 的别的东西"也会算成功；
# 这里改为逐行拆 `@` 后**整段相等**，并要求 repo 段形状合规（排除 `<none>` 之类的噪音行）。
#
# 身份契约（审计 `B37-03`，**已明确**）：镜像身份 = **内容 digest**，仓库名不参与比较。
#   理由：`sha256:` 是内容寻址的哈希，digest 相等即内容逐字节相等；仓库名只是"在哪买的"，
#   同一个 digest 从镜像站/私有仓库拉下来仍是同一份镜像。`ref` 的仓库段已由
#   `docker_res_ensure_image` 用 `docker image inspect -- <ref>` 证明"本地能按这个 ref 解析到"，
#   两条合起来就是"声明的 ref 能解析到、且内容就是声明的 digest"。
#   若将来要求"必须是同一个仓库地址"（例如防同名镜像替换），必须同时改本函数、§4.4 与本条注释，
#   不能让代码里悄悄多一条判据。
_docker_repodigest_has() {
    local want="${1:-}" line="" repo="" d=""
    while IFS= read -r line; do
        line="${line%$'\r'}"
        line="${line//[[:space:]]/}"
        [[ -n "$line" && "$line" == *"@"* ]] || continue
        repo="${line%@*}"
        d="${line##*@}"
        [[ "$repo" =~ ^[A-Za-z0-9][A-Za-z0-9._/:-]*$ ]] || continue
        [[ "$d" == "$want" ]] && return 0
    done <<< "$DOCKER_LAST_OUT"
    return 1
}

# <ref@sha256:...> <expected_digest>：0 本地已有该 digest（或拉取成功）/ 1 失败
# digest 不符必须重拉，不得沿用同名镜像（§4.4）；本函数永不做删除
docker_res_ensure_image() {
    local ref="${1:-}" want="${2:-}" rc=0 digs="" id="" ref_dig=""
    [[ "$ref" =~ $DOCKER_IMAGE_REF_RE ]] || { printf 'docker_res_ensure_image：ref 必须带 @sha256:，收到：%s\n' "$ref" >&2; return 1; }
    [[ "$want" =~ ^sha256:[0-9a-f]{64}$ ]] || { printf 'docker_res_ensure_image：期望 digest 形状不合规：%s\n' "$want" >&2; return 1; }
    # 两个身份参数必须互证（审计 `B-R6`）：`ref` 里写的 digest 与 `want` 不一致时，
    # "拉谁"和"验谁"就是两回事，任何一支单看都能过——直接拒，不猜调用方想用哪个。
    ref_dig="${ref#*@}"
    [[ "$ref_dig" == "$want" ]] || {
        printf 'docker_res_ensure_image：ref 的 digest（%s）与期望 digest（%s）不一致，拒绝执行\n' "$ref_dig" "$want" >&2
        return 1
    }
    _docker_avail || { printf 'docker_res_ensure_image：无 docker 命令\n' >&2; return 1; }

    if id="$(_docker_probe image "$ref")"; then
        _docker_capture docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' -- "$ref" || rc=$?
        digs="$DOCKER_LAST_OUT"
        if (( rc == 0 )) && _docker_repodigest_has "$want"; then
            return 0
        fi
    fi
    # 本地没有 / digest 不符 → 按声明 ref 重拉（ref 本身带 digest，拉到的一定是声明的那一份）
    # rc 必须在每次外部调用**之前**归零：上一段 inspect 的失败码留在这里，会把
    # "重拉成功"判成"重拉失败"（审计 S-35 ⑤，本地用例 D-17 复现）。
    rc=0
    _docker_capture docker pull -- "$ref" || rc=$?
    (( rc == 0 )) || { printf 'docker_res_ensure_image：拉取失败：%s\n' "$DOCKER_LAST_OUT" >&2; return 1; }
    rc=0
    _docker_capture docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' -- "$ref" || rc=$?
    (( rc == 0 )) || { printf 'docker_res_ensure_image：拉取后 inspect 失败：%s\n' "$DOCKER_LAST_OUT" >&2; return 1; }
    _docker_repodigest_has "$want" || {
        printf 'docker_res_ensure_image：拉取后 RepoDigests 无 %s（不接受子串命中）\n' "$want" >&2
        return 1
    }
    return 0
}

# ---------------------------------------------------------------------------
# 三态探测钩子（§5.1 / §4.3）：0 EXISTS_MATCH / 1 EXISTS_FOREIGN / 2 UNREACHABLE
#
# **已知缺口 A-12，本实现按 fail-closed 处理**：契约三态里没有"对象不存在"这一档，
# 所以"名字下什么都没有"与"探测不到"都返回 2（UNREACHABLE），由 `ledger_recover`
# 落 ERROR 转人工；**绝不**返回 0（那是"确认存在且是我方的"）——把不存在说成 MATCH
# 会让 PREPARING 直接跳 ACTIVE，等于凭空认领一个没有的对象。
#
# 归属判据只认稳定身份（session / owner / 项目名），**不看容器 ID**（T-08 / §4.3）：
# 容器重建后 ID 必变，用 ID 判归属会让 daemon 重启后的第一次 verify 就误报漂移。
# ---------------------------------------------------------------------------
ledger_probe_resource() { # <type> <name> <identity> <session>
    local t="${1:-}" n="${2:-}" ident="${3:--}" sess="${4:--}" id="" s=""
    case "$t" in
        docker-network)
            _docker_avail || return 2
            id="$(_docker_probe network "$n")" || return 2
            [[ "$sess" != "-" && -n "$sess" ]] || return 2      # 没有 session 就没有归属判据，不猜
            # 名字 + 标签都不足以证明"是账本里那一个"：§4.3 要求 IDENTITY 与 Engine 实测 ID
            # 相等才是充分条件（标签可以被复制到同宿主机另一张网络）。账本没记 ID 就证明不了。
            [[ "$ident" =~ ^[0-9a-f]{64}$ ]] || return 2
            s="$(_docker_network_label "$n" io.monitoring.session)" || return 2
            [[ "$s" == "$sess" ]] || return 1
            [[ "$id" == "$ident" ]] || return 1
            return 0 ;;
        docker-image)
            _docker_avail || return 2
            id="$(_docker_probe image "$n")" || return 2
            # 镜像的 NAME 是 `repo@sha256:<digest>`：本地存在即"内容就是声明的那一份"，
            # IDENTITY 只是记账冗余，缺省不削弱判据（§4.4 镜像无标签能力，身份锁在 digest 上）。
            [[ "$ident" == "-" || -z "$ident" || "$id" == "$ident" ]] || return 1
            return 0 ;;
        compose-project)
            declare -F compose_probe_project >/dev/null 2>&1 || return 2
            compose_probe_project "$n" "$ident" "$sess" ;;
        dir|file)
            # 文件系统那三类不属于本适配器；由 filesystem 适配器提供同名能力后接管，
            # 现在缺能力就返回 UNREACHABLE（不猜"存在"或"不存在"）
            declare -F filesystem_probe_resource >/dev/null 2>&1 || return 2
            filesystem_probe_resource "$t" "$n" "$ident" "$sess" ;;
        *) return 2 ;;
    esac
}
