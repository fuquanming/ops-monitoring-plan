# shellcheck shell=bash
# =============================================================================
# Linux 适配层：Docker Compose（栈生命周期）+ compose-project 三态探测钩子（M3-3-B 批）
# 契约：M3-3-实施设计.md §5.3（函数面与 COMPOSE_PROJECT）、§4.3（部分启动规则、稳定身份）
#
# 约定（改任一条都要同步 §5.3）：
#   1. 不 die、不 exit、不打印进度文案；诊断走 stderr，stdout 只放值（沿用 M2-1 §2.1）。
#   2. **所有外部命令的唯一出口是 `ledger_run_ext`**（同时关 fd 8/9，R-102/R-58）：
#      本文件除 `_compose_ext` 不出现裸 `docker compose` 调用。
#   3. 每条 compose 子命令都必须**显式**带 `-p "$COMPOSE_PROJECT"`，且工作目录切到
#      `$P1_COMPOSE_DIR`：`-p` 决定删除范围（D-8），`cd` 决定相对 bind mount 的基准。
#      少任一个都会让"删本项目"变成"删别人的容器"或"挂错目录"。
#   4. **版本硬门槛**：`docker compose version` 必须匹配 `^Docker Compose version v2\.`；
#      v1 的 `docker-compose` 与任何非 v2 输出一律 rc=1（`compose-v1-rejected`），不做兼容层。
#      理由：v1 的 `ps --format` 与 `down --remove-orphans` 语义不同，兼容层会把"确认删除范围"
#      变成"猜删除范围"（§5.3 / 外部 `-修订04` P2-12）。
#   4b. **两个视图，不许混用**：生命周期视图（`compose_ps` / `compose_wait_healthy`）用
#      `docker compose ps --format json`，只读真实存在的字段（`Service/Name/State/Health`）；
#      **归属判定**用 `docker ps -a --filter label=com.docker.compose.project=<P>
#      --format '{{.Label "io.monitoring.*"}}'`（§4.3 表已给定这条探测命令）。
#      原因（2027-01-02 审计 `B-R1`）：`docker compose ps --format json` 的字段集是
#      `ID/Name/Command/Project/Service/State/Health/ExitCode/Publishers`（部分版本多一个
#      `Labels` 逗号串），**从来没有**以自定义标签名为键的字段；从那里读
#      `io.monitoring.generation` 永远读不到，真实环境会把正常项目判成 `FOREIGN`。
#   5. 查询类只有三种结果：0 有值 / 1 明确为空 / 2 无法判定。**"探不到"不得折叠成"空"**：
#      把 daemon 不可达说成"没有容器"，等于允许上层删账本行、跳过回滚（§4.3 三态纪律）。
#   6. 本文件**不删镜像、不删卷**：`compose_down` 只用 `--remove-orphans`，不加 `-v`/`--rmi`。
#      数据保留（`DATA_KEEP=1`）与镜像 `keep` 是 §4.2/§4.4 的裁决，不由适配器推翻。
# =============================================================================

COMPOSE_LAST_OUT=""                    # `_compose_capture`/`_compose_run` 的输出（stderr 已合并）
COMPOSE_PROJECT_BUILTIN="phase2-monitor-stack"   # D-8：第一版唯一允许值，不可覆盖
COMPOSE_MIN_RE='^Docker Compose version v2\.'    # §5.3 硬门槛

# 外部命令唯一出口：缺 ledger_run_ext 时返回 70（调用方一律当失败，不会误解成"没有"）
_compose_ext() {
    if ! declare -F ledger_run_ext >/dev/null 2>&1; then
        printf '_compose_ext：缺少 ledger_run_ext（未载入 deploy/lib/ledger.sh）\n' >&2
        return 70
    fi
    ledger_run_ext "$@"
}

# 运行并合并 stdout+stderr（失败时错误文案要能读到，v1/v2 的报错都在 stderr）
_compose_capture() {
    local out="" rc=0
    out="$(_compose_ext "$@" 2>&1)" || rc=$?
    COMPOSE_LAST_OUT="$out"
    return "$rc"
}

_compose_avail() { command -v docker >/dev/null 2>&1; }

# D-8：COMPOSE_PROJECT 参与 `compose down --remove-orphans` 的选靶，写错即误删他人容器。
# 未设置 → 用内置常量（唯一允许值，等价于"取默认"）；已设置但不等于内置常量 → rc=5。
compose_project_ok() {
    local p="${COMPOSE_PROJECT:-}"
    [[ -z "$p" ]] && return 0
    [[ "$p" == "$COMPOSE_PROJECT_BUILTIN" ]] && return 0
    printf 'compose_project_ok：COMPOSE_PROJECT=%s 与内置常量 %s 不符（D-8 禁止覆盖）\n' \
        "$p" "$COMPOSE_PROJECT_BUILTIN" >&2
    return 5
}

# 实际用于 -p 的项目名（已由 compose_project_ok 判合规）
_compose_p() { printf '%s\n' "${COMPOSE_PROJECT:-$COMPOSE_PROJECT_BUILTIN}"; }

_compose_dir_ready() { [[ -n "${P1_COMPOSE_DIR:-}" && -d "${P1_COMPOSE_DIR:-}" ]]; }

# 在 $P1_COMPOSE_DIR 下执行一条 compose 子命令：0 成功 / 1 失败 / 5 项目名被覆盖
# 为什么 `cd` 必须包在命令替换里：相对 bind mount 以 CWD 为基准，`cd` 又不能让调用方的
# 工作目录跟着变；命令替换本身就是一个子 shell，`cd` 与 compose 都在里面，输出照样收得回来。
_compose_run() {
    local rc=0 out=""
    compose_project_ok || return 5
    _compose_dir_ready || { printf '_compose_run：compose 目录不存在：%s\n' "${P1_COMPOSE_DIR:-（未设置）}" >&2; return 1; }
    out="$( cd -- "$P1_COMPOSE_DIR" && _compose_ext docker compose -p "$(_compose_p)" -f "$P1_COMPOSE_FILE" "$@" 2>&1 )" || rc=$?
    COMPOSE_LAST_OUT="$out"
    return "$rc"
}

# ---------------------------------------------------------------------------
# §5.3 函数面
# ---------------------------------------------------------------------------

# 0 命令存在且版本合规 / 1 否（`compose_ok` 不探 daemon：daemon 由每次实际调用暴露）
# 审计 `B37-05`：不再只看合并输出的**首行**——`WARNING: ...` 排在版本行前面时，首行匹配
# 必然失败，合法的 v2 会被误判成 `compose-v1-rejected`。改为"逐行找第一个吻合行"，
# 找不到才拒，拒的时候把最后一行非空文本放进诊断（便于区分 v1 与其它错误）。
compose_version_ok() {
    local rc=0 out="" line="" last="" hit=0
    _compose_avail || { printf 'compose-v1-rejected：缺少 docker 命令\n' >&2; return 1; }
    _compose_capture docker compose version || rc=$?
    out="$COMPOSE_LAST_OUT"
    while IFS= read -r line; do
        line="${line%$'\r'}"
        [[ -n "${line//[[:space:]]/}" ]] || continue
        last="$line"
        if [[ "$line" =~ $COMPOSE_MIN_RE ]]; then hit=1; break; fi
    done <<< "$out"
    if (( rc != 0 )); then
        printf 'compose-v1-rejected：docker compose version 执行失败（rc=%s）：%s\n' "$rc" "$last" >&2
        return 1
    fi
    (( hit == 1 )) || {
        printf 'compose-v1-rejected：版本输出不合门槛（需 ^Docker Compose version v2\\.）：%s\n' "$last" >&2
        return 1
    }
    return 0
}

compose_ok() {
    _compose_avail || return 1
    compose_version_ok
}

# 0 配置可解析 / 1 失败（文件不存在、被覆盖的项目名、config -q 报错）
compose_config_check() {
    local rc=0
    [[ -n "${P1_COMPOSE_FILE:-}" ]] || { printf 'compose_config_check：P1_COMPOSE_FILE 未设置\n' >&2; return 1; }
    [[ -f "$P1_COMPOSE_FILE" && ! -L "$P1_COMPOSE_FILE" ]] || {
        printf 'compose_config_check：compose 文件不存在或不是普通文件：%s\n' "$P1_COMPOSE_FILE" >&2
        return 1
    }
    _compose_run config -q || rc=$?
    (( rc == 0 )) || { printf 'compose_config_check：config -q 失败（rc=%s）：%s\n' "$rc" "$COMPOSE_LAST_OUT" >&2; return 1; }
    return 0
}

# 0 成功 / 1 失败 / 5 项目名被覆盖
# 不带 --remove-orphans：安装路径下的"孤儿"按 §4.3 是外来容器，只能报 ERROR 交人工，不能顺手删。
compose_up() {
    _compose_run up -d --no-build
}

# 0 成功 / 1 失败 / 5 项目名被覆盖
# --remove-orphans 只在卸载路径用（§7.2 第 5 步）；不带 -v/--rmi：数据与镜像保留。
compose_down() {
    _compose_run down --remove-orphans
}

# ---------------------------------------------------------------------------
# 生命周期视图（§5.3：`ps --format json` 逐行解析 Name/Service/State/Health）
# 内部产物是 5 列 TSV：service、name、state、health、容器 ID。
# 兼容两种输出形态：v2 新版本每行一个 JSON 对象；较早版本是一个 JSON 数组。
#
# 这一层**不读任何自定义标签**（`io.monitoring.*` 不是 compose ps 的字段，见头部 4b）。
# 反注入：只解析**扁平字符串字段**，且只接受**形状合规**的值（服务名/容器名白名单字符、
# State/Health 枚举），让"注入一个值"也必须注成一个合法值。
# 审计 `S-44`：原实现在这里**整段拒绝含 `\"` 的输出**，理由是"字符串内部可能有伪字段
# `\"Service\":\"x\"`"。真机取证（Compose v2.33.1）证明这条拦的不是攻击，而是**正常输出**：
# `"Command":"\"/docker-entrypoint.…\""` 几乎每个官方镜像都带引号，于是 `compose_ps` 恒判 2、
# 健康等待永远超时 —— 又一个"真实形态必踩"。改为**按 JSON 语义数转义**（`\` 吃掉下一个字符），
# 字符串边界仍然算得准，伪字段也仍然命中不了：`\"Service\":\"x\"` 里 `"Service"` 后面跟的是
# `\` 而不是 `:`，`_compose_json_count` 的"键名后必须紧跟冒号"这一条就把它排除了。
# ---------------------------------------------------------------------------

COMPOSE_STATE_RE='^(running|exited|created|restarting|paused|dead|removing)$'
COMPOSE_HEALTH_RE='^(healthy|unhealthy|starting|health: starting|)$'
COMPOSE_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
COMPOSE_ID_RE='^[0-9a-f]{12,64}$'
# 标签值形状（无空白：`<no value>`/诊断文本一律落空 → 由调用方判"缺标签"）
COMPOSE_LABEL_RE='^[A-Za-z0-9][A-Za-z0-9._:@-]{0,127}$'

# 稳定身份五个字段的**唯一**规则：`compose_stable_identity`（生成）与
# `_compose_ident_fields`（解析）必须用同一组常量。审计 `S38-02`：解析侧原先复用宽形状的
# `COMPOSE_LABEL_RE`（多允许 `:`/`@`、长度 128），而生成侧只允许 `[A-Za-z0-9._-]` ——
# "解析器接受生成器产不出的身份"本身不合理，且当时注释还写着"字符集保持一致"（不成立）。
COMPOSE_ID_P_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$'
COMPOSE_ID_O_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
COMPOSE_ID_G_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$'
COMPOSE_ID_R_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
COMPOSE_ID_S_RE='^[A-Za-z0-9][A-Za-z0-9._,.-]*$'

# 按制表符切分并**保留空字段**（审计 `B37-08`：`IFS=$'\t' read` 里 tab 属 IFS 空白类，
# 连续 tab 会被合并、空字段直接消失；`{{.Label}}` 缺失时整行左移，owner 空值会顶到
# root 的位置，判据从此看错列）。这里用参数展开自己切，空字段原样保留。
# 输出：COMPOSE_FIELDS[]（下标 0 起）+ COMPOSE_NF（列数）
_compose_fields() { # <line>
    local rest="${1:-}"
    COMPOSE_FIELDS=()
    while [[ "$rest" == *$'\t'* ]]; do
        COMPOSE_FIELDS+=("${rest%%$'\t'*}")
        rest="${rest#*$'\t'}"
    done
    COMPOSE_FIELDS+=("$rest")
    COMPOSE_NF="${#COMPOSE_FIELDS[@]}"
}

# 一行里的花括号是否平衡：括号数不等或字符串被截断，说明这行不是完整的对象
# （数组形态被切断、或一行里塞了半截）。审计 `B37-07`：先剥掉全部 JSON 字符串再数括号，
# 字符串里的 `}`（如 `"Command":"echo }"`）不是结构，直接数字符会把它误判成坏行；
# 剥完还剩引号，才是"有个字符串被切断了"。
# 审计 `S-44`：改为按 JSON 语义逐字符走（`\` 转义下一个字符）。原来的正则 `\"[^\"]*\"`
# 在遇到 `\"/docker-entrypoint.…\"` 这种**值里带引号**的真实输出时会错配，把正常行判成坏行。
_compose_braces_balanced() { # <line>
    local s="${1:-}" ch="" n=${#1} i=0 in_str=0 esc=0 nopen=0 nclose=0
    for (( i = 0; i < n; i++ )); do
        ch="${s:i:1}"
        if (( esc )); then esc=0; continue; fi
        if (( in_str )); then
            case "$ch" in
                '\') esc=1 ;;
                '"') in_str=0 ;;
            esac
            continue
        fi
        case "$ch" in
            '"') in_str=1 ;;
            '{') nopen=$(( nopen + 1 )) ;;
            '}') nclose=$(( nclose + 1 )) ;;
        esac
    done
    (( in_str == 0 )) || return 1        # 字符串没闭合 = 这行被截断
    (( nopen == nclose && nopen > 0 ))
}

# 从一行 JSON 里取字符串字段值（compose ps 的 JSON 是扁平的，值为字符串）
_compose_json_str() {
    local line="$1" key="$2"
    if [[ "$line" =~ \"$key\":\"([^\"]*)\" ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

# 某个键在一行里出现几次（审计 `S38-01`③）：扁平正则只取**第一个**匹配，一行里出现两次
# 说明这行不是一个对象（两个对象挤在一行、或同键写了两遍），继续"取第一个"就是猜。
# 审计 `S39-01`：JSON 允许键与冒号之间有空白（`"State" : "exited"`）。原来只匹配紧邻写法，
# 于是"紧凑写 running + 带空白写 exited"只数到 1 次，第二个 State 被放过、值又取到 running ——
# 正好是"异常状态被读成健康"的 fail-open 方向。这里改为"键名之后允许空白再跟冒号"。
# 反过来，"键名出现在**值**里"（`"Name":"State"`）后面不会有冒号，不会被误计。
_compose_json_count() { # <line> <key>
    local s="${1:-}" k="\"${2:-}\"" n=0 rest=""
    while [[ "$s" == *"$k"* ]]; do
        s="${s#*"$k"}"
        rest="${s#"${s%%[![:space:]]*}"}"     # 跳过键名后的空白
        [[ "$rest" == :* ]] && n=$(( n + 1 ))
    done
    printf '%s' "$n"
}

# 把 JSON 数组正文（已剥掉外层 `[ ]`）按**顶层对象**切开，每行输出一个对象。
# 审计 `S39-02`：原来用 `raw="${raw//\},\{/...}"` 全局替换，Publishers 这种**嵌套对象数组**
# 里也有 `},{`（一个服务发布两个端口就会出现），一刀切下去会把一个正常对象劈成两半 →
# `compose_ps` 恒判 2 → 真实环境下 `compose_wait_healthy` 永远等不到 healthy。
# 这里按字符走一遍，跟踪"是否在字符串内"与括号深度，只在一层深度回到 0 时切分；
# 对象内部的换行折成空格（我们只取扁平字段）。
# 前置条件：无（审计 `S-44` 起值里允许出现转义引号，字符串状态按 JSON 语义跟着 `\` 走）。
#
# 审计 `S40-R01`…`S40-R04`（S-41）：**"能切出对象"不等于"输入合法"**。上一版只在深度归零时
# 输出，对象之间的任何字符（垃圾文本、缺失的逗号、尾随逗号、非对象元素）都被静默丢掉，
# 括号也只记总深度、不记类型，于是 `{"Publishers":[}` 这种 `[` 被 `}` 关闭的坏结构也能过关。
# 对三态纪律来说这就是 fail-open 一侧：结构错误的输出被当成"合法容器列表"，
# `compose_wait_healthy` 可以据此对一份不完整/自相矛盾的列表下结论。这里改成严格状态机：
#   · 顶层（深度 0）只允许：空白、对象起始 `{`、元素分隔逗号 `,`；其余一律失败。
#   · 逗号必须成对出现：已输出对象之后才能见 `,`（缺逗号 → 失败），`,` 之后必须还有对象
#     （尾随逗号 → 失败），开头就是 `,` 也失败。
#   · 括号按**类型**配平：用栈记 `{`/`[`，`}` 只许关 `{`、`]` 只许关 `[`。
#   · 字符串内的一切字符（含括号/逗号）都不参与结构判断；`\` 按 JSON 语义转义下一个字符
#     （`S-44`：真机 `"Command":"\"/docker-entrypoint.…\""` 就是这么出现的）。
# 任何一条不满足都返回 1，由 `_compose_ps_tsv` 统一转成 2（判不了），绝不当成"没有容器"。
_compose_split_array() { # <text>
    local s="${1:-}" ch="" buf="" stack="" n=${#1} i=0
    local in_str=0 esc=0 depth=0 count=0 expect=obj   # expect: obj=该见对象 / comma=该见逗号
    for (( i = 0; i < n; i++ )); do
        ch="${s:i:1}"
        if (( in_str )); then
            buf+="$ch"
            if (( esc )); then esc=0
            elif [[ "$ch" == '\' ]]; then esc=1
            elif [[ "$ch" == '"' ]]; then in_str=0
            fi
            continue
        fi
        if (( depth == 0 )); then
            case "$ch" in
                ' '|$'\t'|$'\n'|$'\r') continue ;;
                '{')  [[ "$expect" == obj ]] || return 1
                      buf="{"; stack="{"; depth=1 ;;
                ',')  [[ "$expect" == comma ]] || return 1; expect=obj ;;
                *)    return 1                      # 对象外的垃圾 / 非对象元素（含顶层 `[`）
            esac
            continue
        fi
        case "$ch" in
            '"')      in_str=1; buf+="$ch" ;;
            '{'|'[')  stack+="$ch"; depth=$(( depth + 1 )); buf+="$ch" ;;
            '}'|']')
                if [[ "$ch" == '}' ]]; then [[ "${stack: -1}" == '{' ]] || return 1
                else                        [[ "${stack: -1}" == '[' ]] || return 1
                fi
                stack="${stack%?}"
                depth=$(( depth - 1 ))
                buf+="$ch"
                if (( depth == 0 )); then
                    printf '%s\n' "${buf//$'\n'/ }"
                    buf=""
                    count=$(( count + 1 ))
                    expect=comma
                fi
                ;;
            *)        buf+="$ch" ;;
        esac
    done
    (( in_str == 0 )) || return 1        # 字符串没闭合 = 输出被截断
    (( depth == 0 ))  || return 1        # 括号没配平（含类型错配留下的栈）
    (( count > 0 ))   || return 1        # 一个对象都没切出来 = 这输入不是容器数组
    [[ "$expect" == comma ]] || return 1   # 以逗号收尾（尾随逗号）= 结构不合法
    return 0
}

# 0 + 5 列 TSV / 1 明确无容器 / 2 无法判定（含项目名被覆盖、字段不合形状）
# 三态纪律（审计 `S38-01` ①）：**"命令成功但输出看不懂" ≠ "没有容器"**。
#   输出为空（含 `[]`/`[ ]`）→ 1（明确无容器）；
#   有内容、但一个 JSON 对象都没解析出来（比如只有 `WARNING` / 别的诊断文本）→ **2**；
#   原来最后一行是 `|| return 1`，于是"只打到 stdout 的一句告警"会被说成"栈是空的"，
#   上层据此可以跳过恢复/把空栈当正常——方向错在 fail-open 一侧。
_compose_ps_tsv() {
    local rc=0 raw="" body="" objs="" line="" svc="" name="" state="" health="" cid="" emit=0 k=""
    _compose_run ps --all --format json || rc=$?
    (( rc == 0 )) || return 2
    raw="$COMPOSE_LAST_OUT"
    [[ -n "${raw//[[:space:]]/}" ]] || return 1
    # 审计 `S-44`：这里原来"整段出现 `\"` 就判 2"。真机（Compose v2.33.1）取证后删掉 ——
    # `"Command":"\"/docker-entrypoint.…\""` 是**正常输出**，照原样拒绝等于真实环境恒判 2。
    # 改由 `_compose_braces_balanced` / `_compose_split_array` 按 JSON 语义处理转义。
    # 两种输出形态（`S-39` 报告 `S39-02`）：
    #   逐行对象（v2 主流）：**原样逐行处理，绝不做 `},{` 替换**——一个对象里 Publishers 有两个
    #     端口就会带 `},{`，替换会把它劈成两半，真实环境 `compose_ps` 恒判 2、健康等待永远超时。
    #   数组形态（较早版本）：才需要按顶层对象切分，交给 `_compose_split_array`（深度感知）。
    raw="${raw#"${raw%%[![:space:]]*}"}"
    if [[ "$raw" == \[* ]]; then
        body="${raw#\[}"
        body="${body%"${body##*[![:space:]]}"}"
        # 以 `[` 开头却不以 `]` 收尾 = 输出被截断（后面可能还有对象没打出来）→ 判不了
        [[ "$body" == *\] ]] || return 2
        body="${body%\]}"
        [[ -n "${body//[[:space:]]/}" ]] || return 1     # `[]` / `[ ]` = 空数组 = 明确无容器
        objs="$(_compose_split_array "$body")" || return 2
        [[ -n "${objs//[[:space:]]/}" ]] || return 2
    else
        objs="$raw"
    fi
    while IFS= read -r line; do
        [[ -n "${line//[[:space:]]/}" ]] || continue
        # 审计 `B37-06`：stderr 合并进来后 `WARNING: ...` 也在这里。**只有以 `{` 开头的行**
        # 才是 JSON 对象，其余一律跳过——把它当"解析失败"会让一个正常项目因为一句告警
        # 判成 UNREACHABLE，而把它当对象又会让"判不了"变成"外来"。
        line="${line#"${line%%[![:space:]]*}"}"
        [[ "$line" == '{'* ]] || continue
        # 审计 `S38-01` ②：以 `{` 开头就**声称**是对象。右裁空白后不以 `}` 收尾，说明这行
        # 被截断或后面还跟着别的东西（尾随垃圾），一律判"判不了"，不拿前半段当对象。
        line="${line%"${line##*[![:space:]]}"}"
        [[ "$line" == *'}' ]] || return 2
        # 审计 `S-44`：删掉"含 `\"` 即判 2"（真机正常输出就带 `\"`），转义交给括号平衡与字段计数
        # 审计 `B37-07`：括号不平衡说明这一行不是完整的对象（被切断的半截图）
        _compose_braces_balanced "$line" || return 2
        # 审计 `S38-01` ③：同一键出现两次（两个对象挤成一行、或同键写两遍）也是"不是对象"
        for k in Service Name Names State Health ID; do
            (( $(_compose_json_count "$line" "$k") <= 1 )) || return 2
        done
        (( $(_compose_json_count "$line" "State") == 1 )) || return 2   # State 是必填项，且只能一个
        emit=$((emit + 1))
        svc="$(_compose_json_str "$line" Service || true)"
        name="$(_compose_json_str "$line" Name || true)"
        [[ -n "$name" ]] || name="$(_compose_json_str "$line" Names || true)"
        state="$(_compose_json_str "$line" State || true)"
        health="$(_compose_json_str "$line" Health || true)"
        cid="$(_compose_json_str "$line" ID || true)"
        [[ -n "$svc$name" ]] || return 2                 # 行里有对象但取不到服务/容器名 → 不猜
        [[ -z "$svc" || "$svc" =~ $COMPOSE_NAME_RE ]] || return 2
        [[ -z "$name" || "$name" =~ $COMPOSE_NAME_RE ]] || return 2
        [[ "$state" =~ $COMPOSE_STATE_RE ]] || return 2   # 未知状态（含空）= 无法判定
        [[ "$health" =~ $COMPOSE_HEALTH_RE ]] || return 2
        [[ -z "$cid" || "$cid" =~ $COMPOSE_ID_RE ]] || return 2
        printf '%s\t%s\t%s\t%s\t%s\n' "$svc" "$name" "$state" "$health" "$cid"
    done <<< "$objs"
    (( emit > 0 )) || return 2      # 有输出但一个对象都没有 = 判不了（不是"没有容器"）
    return 0
}

# 0 + 每行 `<Service>\t<Name>\t<State>\t<Health>` / 1 无容器 / 2 无法判定
compose_ps() {
    local rc=0 lines="" line=""
    lines="$(_compose_ps_tsv)" || rc=$?
    (( rc == 0 )) || return "$rc"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        _compose_fields "$line"
        (( COMPOSE_NF == 5 )) || return 2      # 列数不对 = 格式变了，判"无法判定"
        [[ -n "${COMPOSE_FIELDS[0]}${COMPOSE_FIELDS[1]}" ]] || continue
        printf '%s\t%s\t%s\t%s\n' "${COMPOSE_FIELDS[0]}" "${COMPOSE_FIELDS[1]}" \
            "${COMPOSE_FIELDS[2]}" "${COMPOSE_FIELDS[3]}"
    done <<< "$lines"
    return 0
}

# ---------------------------------------------------------------------------
# 归属视图（§4.3 表：compose-project 的探测命令）
# `docker ps -a --filter label=com.docker.compose.project=<P> --format ...`
# 输出 7 列 TSV：cid、name、state、service、owner、generation、root
# 0 有行 / 1 明确无容器 / 2 无法判定
# ---------------------------------------------------------------------------
_compose_project_labels_tsv() {
    local p="" rc=0 out="" line="" cid=""
    compose_project_ok || return 2
    p="$(_compose_p)"
    [[ "$p" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]] || return 2
    _compose_avail || return 2
    out="$(_compose_ext docker ps -a --filter "label=com.docker.compose.project=$p" \
        --format '{{.ID}}\t{{.Names}}\t{{.State}}\t{{.Label "com.docker.compose.service"}}\t{{.Label "io.monitoring.owner"}}\t{{.Label "io.monitoring.generation"}}\t{{.Label "io.monitoring.root"}}' 2>&1)" || rc=$?
    COMPOSE_LAST_OUT="$out"
    (( rc == 0 )) || return 2
    [[ -n "${out//[[:space:]]/}" ]] || return 1
    while IFS= read -r line; do
        line="${line%$'\r'}"
        [[ -n "${line//[[:space:]]/}" ]] || continue
        # 自审（S-37 ②）：每行必须是 7 列且首列是容器 ID。没有这一条时，daemon 打到 stdout
        # 的诊断行会被当成"一个服务名为空的容器"，把"判不了"（2）错判成"外来"（1）——
        # 两者都转人工，但把噪音说成"他方资源"会误导处置方向。
        # 审计 `B37-08`：列数用保留空字段的切分来数，`IFS=$'\t' read` 会把连续 tab 合并，
        # 缺标签行的列数看起来"正常"但内容已经左移。
        _compose_fields "$line"
        (( COMPOSE_NF == 7 )) || return 2
        cid="${COMPOSE_FIELDS[0]}"
        [[ "$cid" =~ $COMPOSE_ID_RE ]] || return 2
        # 逐列形状自证（空值合法：表示该标签不存在，由 `compose_probe_project` 判 FOREIGN）
        [[ -z "${COMPOSE_FIELDS[1]}" || "${COMPOSE_FIELDS[1]}" =~ $COMPOSE_NAME_RE ]] || return 2
        [[ -z "${COMPOSE_FIELDS[2]}" || "${COMPOSE_FIELDS[2]}" =~ $COMPOSE_STATE_RE ]] || return 2
        [[ -z "${COMPOSE_FIELDS[3]}" || "${COMPOSE_FIELDS[3]}" =~ $COMPOSE_NAME_RE ]] || return 2
        [[ -z "${COMPOSE_FIELDS[4]}" || "${COMPOSE_FIELDS[4]}" =~ $COMPOSE_LABEL_RE ]] || return 2
        [[ -z "${COMPOSE_FIELDS[5]}" || "${COMPOSE_FIELDS[5]}" =~ $COMPOSE_LABEL_RE ]] || return 2
        [[ -z "${COMPOSE_FIELDS[6]}" || "${COMPOSE_FIELDS[6]}" =~ $COMPOSE_LABEL_RE ]] || return 2
        printf '%s\n' "$line"
    done <<< "$out"
    return 0
}

# 0 + 本项目全部容器 `<id> <name> <state> <service>`（空格分隔）/ 1 明确为空 / 2 无法判定
compose_containers_by_project() {
    local rc=0 lines="" line=""
    lines="$(_compose_project_labels_tsv)" || rc=$?
    (( rc == 0 )) || return "$rc"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        _compose_fields "$line"
        (( COMPOSE_NF == 7 )) || return 2
        printf '%s %s %s %s\n' "${COMPOSE_FIELDS[0]}" "${COMPOSE_FIELDS[1]}" \
            "${COMPOSE_FIELDS[2]}" "${COMPOSE_FIELDS[3]}"
    done <<< "$lines"
    return 0
}

# ---------------------------------------------------------------------------
# 稳定身份摘要（§4.3 表 `IDENTITY` 列，**唯一生成入口**）
#   compose-project 的 `IDENTITY` = `project=<P>;owner=<O>;generation=<G>;root=<R>;services=a,b,c`
# 上层（C/E 批）登记 `stack_project` 时必须调本函数生成，不得自己拼串——
# 摘要的字段名、顺序、分隔符一旦两边各写一套，探测就会把自家项目判成 FOREIGN。
# 容器 ID 不在摘要里（T-08：重建即变的实例快照不落权威账本）。
# ---------------------------------------------------------------------------
compose_stable_identity() { # <project> <owner> <generation> <root> [services...]
    local p="${1:-}" o="${2:-}" g="${3:-}" r="${4:-}" svcs="" s=""
    shift 4 2>/dev/null || true
    for s in "$@"; do svcs="${svcs:+$svcs,}$s"; done
    [[ -n "$p" && -n "$o" && -n "$g" && -n "$r" && -n "$svcs" ]] || return 1
    [[ "$p" =~ $COMPOSE_ID_P_RE ]] || return 1
    [[ "$o" =~ $COMPOSE_ID_O_RE ]] || return 1
    [[ "$g" =~ $COMPOSE_ID_G_RE ]] || return 1
    [[ "$r" =~ $COMPOSE_ID_R_RE ]] || return 1
    [[ "$svcs" =~ $COMPOSE_ID_S_RE ]] || return 1
    printf 'project=%s;owner=%s;generation=%s;root=%s;services=%s\n' "$p" "$o" "$g" "$r" "$svcs"
}

# 解析摘要：0 + 5 行（project/owner/generation/root/services）；2 摘要不可信（缺字段、
# 未知字段、重复键、空值、字段形状不合）。**格式坏 ≠ 外来资源**：格式坏只能判"无法判定"。
#
# 审计 `B37-01`：原来用 `local IFS=';'` + `for part in $ident`。未引用的展开在分词之后
# **还会做 pathname expansion** —— 账本被篡改成 `owner=*` 时，当前工作目录里的文件名会
# 变成身份字段（`owner=evil`，于是 owner 判成 evil）。这里改用 `read -r -a`：只按 IFS 切分，
# 不做通配展开；再逐字段核对形状，宁可判"判不了"也不让环境参与身份判定。
_compose_ident_fields() {
    local ident="${1:-}" part="" k="" v="" p="" o="" g="" r="" s="" n=0
    local -A seen=()
    local -a parts=()
    [[ -n "$ident" && "$ident" != "-" ]] || return 2
    IFS=';' read -r -a parts <<< "$ident"
    for part in "${parts[@]}"; do
        [[ "$part" == *=* ]] || return 2
        k="${part%%=*}"
        v="${part#*=}"
        [[ -n "$k" && -n "$v" ]] || return 2
        case "$k" in
            project)    p="$v" ;;
            owner)      o="$v" ;;
            generation) g="$v" ;;
            root)       r="$v" ;;
            services)   s="$v" ;;
            *) return 2 ;;
        esac
        [[ -n "${seen[$k]:-}" ]] && return 2      # 重复键 = 摘要不可信
        seen["$k"]=1
        n=$(( n + 1 ))
    done
    (( n == 5 )) || return 2
    # 形状自证：**逐字段用生成侧那组常量**（`COMPOSE_ID_*_RE`，审计 `S38-02`）。
    # 不合形状的摘要说明账本内容被改坏，任何"比对失败"都不代表资源是外来的。
    [[ "$p" =~ $COMPOSE_ID_P_RE ]] || return 2
    [[ "$o" =~ $COMPOSE_ID_O_RE ]] || return 2
    [[ "$g" =~ $COMPOSE_ID_G_RE ]] || return 2
    [[ "$r" =~ $COMPOSE_ID_R_RE ]] || return 2
    [[ "$s" =~ $COMPOSE_ID_S_RE ]] || return 2
    printf '%s\n%s\n%s\n%s\n%s\n' "$p" "$o" "$g" "$r" "$s"
    return 0
}

# 服务集合是否相等（顺序无关）：<空格分隔> <逗号分隔>
# 审计 `B37-02`：原来两边都用未引用的 `for w in $a` 展开 —— 服务名里出现 `*`（账本被改坏、
# 或调用方传进通配符）时会命中当前目录的文件名。改为数组 + 逐项相等比较，与 CWD 无关。
_compose_svc_in() { # <值> <候选...>
    local w="${1:-}" x=""
    shift
    for x in "$@"; do [[ "$x" == "$w" ]] && return 0; done
    return 1
}

_compose_services_ok() { # <空格分隔> <逗号分隔>
    local a="${1:-}" b="${2:-}" w=""
    local -a la=() lb=()
    [[ -n "${a//[[:space:]]/}" && -n "${b//[[:space:],]/}" ]] || return 1
    IFS=' ' read -r -a la <<< "${a//,/ }"
    IFS=',' read -r -a lb <<< "$b"
    (( ${#la[@]} > 0 && ${#la[@]} == ${#lb[@]} )) || return 1
    for w in "${la[@]}"; do _compose_svc_in "$w" "${lb[@]}" || return 1; done
    for w in "${lb[@]}"; do _compose_svc_in "$w" "${la[@]}" || return 1; done
    return 0
}

# 0 全部服务 healthy / 1 超时或参数不合法（并在 stderr 输出各服务最后一态）
# 数量契约（审计 B-R7）：容器数必须**恰好**等于 <n> 且逐一 healthy。
# 只比 `healthy >= n` 会让"多跑了一个容器"被当成正常（多余容器恰恰是半套/残留的信号）。
compose_wait_healthy() { # <n> <timeout_seconds>
    local n="${1:-}" tmo="${2:-}" last_rc=0 lines="" healthy=0 cnt=0 row=""
    local deadline=0
    if [[ ! "$n" =~ ^[0-9]+$ ]] || (( n < 1 )); then
        printf 'compose_wait_healthy：服务数必须是正整数：%s\n' "$n" >&2
        return 1
    fi
    if [[ ! "$tmo" =~ ^[0-9]+$ ]] || (( tmo < 1 )); then
        printf 'compose_wait_healthy：超时必须是正整数：%s\n' "$tmo" >&2
        return 1
    fi
    deadline=$(( SECONDS + tmo ))
    while :; do
        healthy=0
        cnt=0
        if lines="$(_compose_ps_tsv)"; then
            last_rc=0
            # 审计 `B37-08`：`IFS=$'\t' read` 会把连续 tab 当空白合并，health 为空（无健康检查
            # 的服务）时列会左移。这里统一用 `_compose_fields` 保空字段切分，列数不对判"没看好"。
            while IFS= read -r row; do
                [[ -n "$row" ]] || continue
                _compose_fields "$row"
                (( COMPOSE_NF == 5 )) || break
                cnt=$(( cnt + 1 ))
                [[ "${COMPOSE_FIELDS[2]}" == "running" && "${COMPOSE_FIELDS[3]}" == "healthy" ]] \
                    && healthy=$(( healthy + 1 ))
            done <<< "$lines"
            (( cnt == n && healthy == n )) && return 0
        else
            last_rc=$?
        fi
        (( SECONDS >= deadline )) && break
        sleep 2
    done
    printf 'compose_wait_healthy：%ss 内未达成 %s 个 healthy（最后观测 容器=%s healthy=%s）\n' \
        "$tmo" "$n" "$cnt" "$healthy" >&2
    if [[ -n "$lines" ]]; then
        while IFS= read -r row; do
            [[ -n "$row" ]] || continue
            _compose_fields "$row"
            (( COMPOSE_NF == 5 )) || continue
            printf '  服务=%s 容器=%s 状态=%s 健康=%s\n' "${COMPOSE_FIELDS[0]:-?}" \
                "${COMPOSE_FIELDS[1]:-?}" "${COMPOSE_FIELDS[2]:-?}" "${COMPOSE_FIELDS[3]:-?}" >&2
        done <<< "$lines"
    else
        printf '  观测失败：compose ps 不可用（rc=%s）\n' "$last_rc" >&2
    fi
    return 1
}

# ---------------------------------------------------------------------------
# compose-project 三态探测钩子（§4.3 部分启动规则；由 docker.sh 的 ledger_probe_resource 转调）
#   0 EXISTS_MATCH：账本稳定身份摘要的五个字段与容器标签逐项相等，且服务集合/数量/running 全对
#   1 EXISTS_FOREIGN：project/owner/generation/root 任一不符、外来服务、缺服务、重复容器、
#                     非 running（半套或混入 → 不可接管）
#   2 UNREACHABLE：daemon 不可达、`docker ps` 输出不可用、**容器全无**（A-12：不存在也归此档）、
#                  **账本没记稳定身份摘要**（证明不了"是我方那份部署"，不猜）
#
# 为什么"容器全无"不返 0：返回 0 会让 PREPARING 直接跳 ACTIVE，等于凭空认领一个没有的对象；
# 契约三态里没有"不存在"这一档（A-12 / §5.1），本实现按 fail-closed 一律 2，交 `ledger_recover`
# 落 ERROR 转人工。
#
# 身份判定（审计 2027-01-02 `B-R2`，此前的实现只比 generation，owner/root 完全没查）：
#   §4.3 表把 compose-project 的稳定身份定义为
#   `com.docker.compose.project` + `io.monitoring.owner` + `io.monitoring.generation`
#   + `io.monitoring.root` + `STACK_SERVICES` 服务名集合，账本 `IDENTITY` 存的就是这五项拼成的
#   摘要（格式见 `compose_stable_identity`）。本函数把摘要**逐字段**与实测标签比对：
#   少一项、键重复、未知键、格式坏 → 2（摘要不可信，不是"外来"）；字段值不符 → 1。
#   **`IDENTITY` 为 `-`/空 → 2**：与 `docker-network` 同一条纪律（"没记住身份就证明不了归属"），
#   绝不因为"标签看起来齐全"就返 0（标签可被复制到同宿主机的另一套部署上）。
#
# `<session>` 为什么不参与：§4.3 表给的 compose-project 稳定身份里**没有** session 标签
#   （session 是网络创建时的事务归属标记，见 `io.monitoring.session` 那条）。这里不是"忽略参数"，
#   而是契约上不存在该判据；若将来给容器也打 session，必须同时改 §4.3 表与账本摘要格式。
#
# **容器 ID 一律不参与判定**（T-08）：daemon 重启或外部重建后 ID 必变，用 ID 判归属会让
#   第一次 verify 就误报漂移；ID 只随 `compose_ps`/`compose_containers_by_project` 输出供诊断。
# ---------------------------------------------------------------------------
compose_probe_project() { # <project_name> <identity> <session>
    local name="${1:-}" ident="${2:--}" sess="${3:--}" rc=0
    local svc_list="${STACK_SERVICES:-}" rows="" row="" seen=" " want=""
    local cid="" c_name="" c_state="" c_svc="" c_owner="" c_gen="" c_root=""
    local want_p="" want_o="" want_g="" want_r="" want_svcs="" fields=""
    local cnt=0 expect_cnt=0
    local -a svcs=()
    : "$sess"                    # 见上方说明：契约上 compose-project 无 session 判据
    compose_project_ok || return 2
    _compose_avail || return 2
    [[ -n "$name" ]] || return 2
    # 身份判定优先于名称判定：项目名不是本平台那个 → 他方资源，一步都不动
    [[ "$name" == "$(_compose_p)" ]] || return 1
    # 没有服务清单就无法"逐服务比对"（§4.3 禁止按"有没有容器"判），不猜
    [[ -n "${svc_list// /}" ]] || return 2
    # 账本没记稳定身份摘要 → 证明不了"是我方那份部署" → 不认领（fail-closed）
    fields="$(_compose_ident_fields "$ident")" || return 2
    { read -r want_p; read -r want_o; read -r want_g; read -r want_r; read -r want_svcs; } <<< "$fields"
    [[ "$want_p" == "$(_compose_p)" ]] || return 1
    # 自审（S-37 ③）：代际**必须**是本平台的 `phase2`。若只做"摘要与标签两边相等"，
    # 一份 `generation=stage1` 的账本加一批 `stage1` 容器也会被判 MATCH——那正是 D-8
    # 要防的"另一个代际共用同一项目名"。
    [[ "$want_g" == "phase2" ]] || return 1
    _compose_services_ok "$svc_list" "$want_svcs" || return 1
    # 审计 `B37-02`：服务清单改用数组遍历（原 `for want in $svc_list` 会被通配展开）
    IFS=' ' read -r -a svcs <<< "$svc_list"
    rows="$(_compose_project_labels_tsv)" || rc=$?
    (( rc == 0 )) || return 2      # 无容器 / 探测失败：都归 UNREACHABLE（A-12）
    # 审计 `B37-08`：归属视图的列为空（缺标签）时，`IFS=$'\t' read` 会把后面的列左移，
    # 于是 owner 空值被读成 generation。这里同样用保空字段的切分，列数必须正好 7 列。
    while IFS= read -r row; do
        [[ -n "$row" ]] || continue
        _compose_fields "$row"
        (( COMPOSE_NF == 7 )) || return 2
        cid="${COMPOSE_FIELDS[0]}"
        c_name="${COMPOSE_FIELDS[1]}"
        c_state="${COMPOSE_FIELDS[2]}"
        c_svc="${COMPOSE_FIELDS[3]}"
        c_owner="${COMPOSE_FIELDS[4]}"
        c_gen="${COMPOSE_FIELDS[5]}"
        c_root="${COMPOSE_FIELDS[6]}"
        [[ -n "$cid" ]] || continue
        cnt=$(( cnt + 1 ))
        [[ -n "$c_svc" && "$c_svc" != "<no value>" ]] || return 1     # 取不到服务标签 = 证明不了归属
        _compose_svc_in "$c_svc" "${svcs[@]}" || return 1              # 外来服务混进本项目名
        [[ "$seen" != *" $c_svc "* ]] || return 1                      # 同服务两个容器 = 被扩过/有残留
        seen="$seen$c_svc "
        [[ "$c_state" == "running" ]] || return 1                      # exited/restarting = 半套
        [[ -n "$c_owner" && "$c_owner" != "<no value>" ]] || return 1  # 缺 owner 标签 = 不是我方
        [[ "$c_owner" == "$want_o" ]] || return 1                       # owner 不符 = 他方部署
        [[ -n "$c_gen" && "$c_gen" != "<no value>" ]] || return 1
        [[ "$c_gen" == "$want_g" ]] || return 1                         # 代际不符
        [[ -n "$c_root" && "$c_root" != "<no value>" ]] || return 1
        [[ "$c_root" == "$want_r" ]] || return 1                        # 部署根哈希不符（另一套部署）
    done <<< "$rows"
    for want in "${svcs[@]}"; do
        expect_cnt=$(( expect_cnt + 1 ))
        [[ "$seen" == *" $want "* ]] || return 1          # 缺任一服务 = 半套，不可接管
    done
    (( cnt == expect_cnt )) || return 1                   # 容器数与服务数不等（有重复/多余）
    return 0
}
