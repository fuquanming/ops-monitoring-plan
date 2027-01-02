# shellcheck shell=bash
# =============================================================================
# M3-3-B 批测试夹具：docker / docker compose 桩（状态文件驱动，记录全部实参）
#
# 为什么必须有桩：B 批的两条出口证据都要看"命令实参"，而不是看"最终有没有删掉"——
#   R-117 判的是 `docker network rm` 的实参是 64 位 Engine ID 还是名字；
#   T-07/T-08 判的是"同名新网络/新容器出现时适配器怎么答"。
# 真机上这两个窗口都无法稳定重现（要在 inspect 与 rm 之间插进程），只能用桩精确摆时序。
#
# 布局（全部在 $STUB_STATE 下）：
#   docker_calls.log              每次调用一行：`<子命令路径> <实参...>`（空格分隔，实参不含空格）
#   networks/<name>               网络 ID（64 位 hex，一行）
#   net_labels/<name>             标签，每行 `<key>=<value>`
#   images/<key>                  镜像 Id（`sha256:<64hex>`）
#   repodigests/<key>             RepoDigests，每行一个
#   race_net/<name>               存在时：下一次 `network inspect` **回答旧 ID 后**把网络换成新 ID
#   compose_version               版本行（默认 `Docker Compose version v2.24.0`）
#   compose_v1                    存在时 `docker compose version` 输出 v1 形态（测硬门槛）
#   compose_ps                    `compose ps --all --format json` 的原始输出（只有真实字段）
#   ps_fail / config_fail / fail_up / fail_down / docker_info_fail / fail_pull
#                                 对应命令失败（模拟 daemon 不可达 / 配置错 / 拉取失败）
#   containers                    每行 `<cid>\t<name>\t<state>\t<svc>\t<project>\t<owner>\t<gen>\t<root>\t<health>`，
#                                 供 `docker ps --filter label=com.docker.compose.project=...` 按
#                                 `--format` 模板渲染（`.Label "k"` 由这里取值，缺标签渲染成空）
#   pull_id / pull_digest         `pull` 成功后写入镜像的 Id / RepoDigest
#   new_net_id / next_net_seq     `network create` 分配的 ID（不指定则按序号派生）
#
# 桩**不实现**任何真实 Docker 语义：它只回答"这个名字/ID 现在对应什么"，以及把实参记下来。
# 真实 daemon 行为归 Linux 实机（§9.4 `[待实机验证]`）。
# =============================================================================

DOCKER_STUB_DIR=""

# 64 位小写 hex：<种子> 的稳定派生（测试里用来造"同一条网络"的 ID）
# 为什么不用 sha256sum：MSYS 上每个子进程约 0.3s，本夹具要派生上百个 ID，纯 bash 派生
# 把整个用例组从 ~50s 压到数秒；这里只需要"稳定且形如 64 hex"，不需要密码学强度。
docker_stub_hex() {
    local seed="${1:-seed}" out="" i=0 c="" h=2166136261
    for (( i = 0; i < ${#seed}; i++ )); do
        printf -v c '%d' "'${seed:i:1}"
        h=$(( ( (h ^ c) * 16777619 ) & 0xffffffff ))
    done
    for i in 0 1 2 3 4 5 6 7; do
        h=$(( ( h * 16777619 + i * 2654435761 ) & 0xffffffff ))
        printf -v c '%08x' "$h"
        out="$out$c"
    done
    printf '%s\n' "$out"
}

# 文件名安全的 ref → key（`/`、`:`、`@` 统一换成 `_`）
docker_stub_key() {
    printf '%s' "${1:-}" | tr '/:@' '___'
}

# 建桩目录并写出 docker 桩；之后把 $DOCKER_STUB_DIR 放到 PATH 最前面
install_docker_stubs() {
    local bin="${1:-}"
    if [[ -z "$bin" ]]; then
        printf '[失败] install_docker_stubs 缺少桩目录参数\n' >&2
        return 1
    fi
    if [[ -z "${STUB_STATE:-}" ]]; then
        printf '[失败] install_docker_stubs 需要先设置 STUB_STATE\n' >&2
        return 1
    fi
    mkdir -p "$bin" "$STUB_STATE/networks" "$STUB_STATE/net_labels" \
        "$STUB_STATE/images" "$STUB_STATE/repodigests" "$STUB_STATE/race_net" || return 1
    DOCKER_STUB_DIR="$bin"

    cat > "$bin/docker" <<'DOCKER_STUB'
#!/usr/bin/env bash
# 测试专用 docker 桩（由 tests/lib/docker-stubs.sh 生成）：只回答状态文件里的事实，并记录实参
state="${STUB_STATE:-/tmp/phase2-stub-state}"
mkdir -p "$state" 2>/dev/null || true
printf '%s\n' "$*" >> "$state/docker_calls.log"

# 取最后一个非 `--` 实参（`inspect` / `create` / `rm` / `pull` 的目标对象）
last_arg() {
    local i a
    for (( i = $#; i >= 1; i-- )); do
        a="${!i}"
        [[ "$a" == "--" ]] && continue
        printf '%s' "$a"
        return 0
    done
    return 1
}
# 取 `--format` 的下一个实参
fmt_arg() {
    local i
    for (( i = 1; i <= $#; i++ )); do
        if [[ "${!i}" == "--format" ]]; then
            i=$(( i + 1 ))
            printf '%s' "${!i}"
            return 0
        fi
    done
    return 1
}
# 按制表符切分并**保留空字段**（真实 `docker ps --format` 在标签缺失时输出空字符串，
# 用 `IFS=$'\t' read` 会把连续 tab 合并、让后面的列整排左移 —— 夹具自己不能犯这个错，
# 否则"空标签"用例测的是夹具的 bug 而不是被测代码的）
split_tabs() {
    local rest="${1:-}"
    TFIELDS=()
    while [[ "$rest" == *$'\t'* ]]; do
        TFIELDS+=("${rest%%$'\t'*}")
        rest="${rest#*$'\t'}"
    done
    TFIELDS+=("$rest")
}
hexid() {
    # 纯 bash 派生 64 位 hex（不 fork）：桩每次调用都要算 ID，子进程会成为计时噪音
    local seed="${1:-x}" out="" i c h=2166136261
    for (( i = 0; i < ${#seed}; i++ )); do
        printf -v c '%d' "'${seed:i:1}"
        h=$(( ( (h ^ c) * 16777619 ) & 0xffffffff ))
    done
    for i in 0 1 2 3 4 5 6 7; do
        h=$(( ( h * 16777619 + i * 2654435761 ) & 0xffffffff ))
        printf -v c '%08x' "$h"
        out="$out$c"
    done
    printf '%s' "$out"
}

cmd1="${1:-}"
case "$cmd1" in
  info)
    if [[ -f "$state/docker_info_fail" ]]; then
        echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2
        exit 1
    fi
    echo "Server Version: 24.0.0"
    exit 0 ;;
  network)
    sub="${2:-}"
    case "$sub" in
      inspect)
        name="$(last_arg "$@")"
        fmt="$(fmt_arg "$@" || true)"
        if [[ -f "$state/daemon_fail" ]]; then
            echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2
            exit 1
        fi
        [[ -f "$state/networks/$name" ]] || { echo "Error: No such network: $name" >&2; exit 1; }
        id="$(cat -- "$state/networks/$name")"
        case "$fmt" in
          *'.Id'*)
            printf '%s\n' "$id"
            # R-117 注入点：**回答之后**再换网络（等价于"inspect 通过后、rm 之前"）
            if [[ -f "$state/race_net/$name" ]]; then
                newid="$(cat -- "$state/race_net/$name")"
                rm -f -- "$state/race_net/$name"
                printf '%s\n' "$newid" > "$state/networks/$name"
            fi
            ;;
          *'index .Labels'*)
            # 模拟"stderr 合并后诊断行排在值前面"：审计 B-R4 的回归开关
            [[ -f "$state/label_noise" ]] && echo "WARNING: Error loading config file: /root/.docker/config.json: permission denied"
            key="${fmt#*\"}"; key="${key%%\"*}"
            val="$(grep -F -- "$key=" "$state/net_labels/$name" 2>/dev/null | head -n 1)"
            if [[ -n "$val" ]]; then printf '%s\n' "${val#*=}"; else printf '<no value>\n'; fi
            ;;
          *) printf '%s\n' "$id" ;;
        esac
        exit 0 ;;
      ls)
        want=""
        for a in "$@"; do case "$a" in label=io.monitoring.session=*) want="${a#label=io.monitoring.session=}" ;; esac; done
        for f in "$state"/networks/*; do
            [[ -f "$f" ]] || continue
            n="${f##*/}"
            if [[ -n "$want" ]]; then
                grep -Fxq -- "io.monitoring.session=$want" "$state/net_labels/$n" 2>/dev/null || continue
            fi
            printf '%s %s\n' "$(cat -- "$f")" "$n"
        done
        exit 0 ;;
      create)
        name="$(last_arg "$@")"
        if [[ -f "$state/networks/$name" ]]; then
            echo "Error response from daemon: network with name $name already exists" >&2
            exit 1
        fi
        seq=1
        [[ -f "$state/next_net_seq" ]] && seq="$(cat -- "$state/next_net_seq")"
        printf '%s' "$(( seq + 1 ))" > "$state/next_net_seq"
        if [[ -f "$state/new_net_id" ]]; then id="$(cat -- "$state/new_net_id")"; else id="$(hexid "net:$name:$seq")"; fi
        printf '%s\n' "$id" > "$state/networks/$name"
        : > "$state/net_labels/$name"
        prev=""
        for a in "$@"; do
            if [[ "$prev" == "--label" ]]; then printf '%s\n' "$a" >> "$state/net_labels/$name"; fi
            prev="$a"
        done
        printf '%s\n' "$id"
        exit 0 ;;
      rm)
        arg="$(last_arg "$@")"
        hit=""
        for f in "$state"/networks/*; do
            [[ -f "$f" ]] || continue
            if [[ "$(cat -- "$f")" == "$arg" ]]; then hit="$f"; break; fi
        done
        if [[ -n "$hit" ]]; then rm -f -- "$hit"; exit 0; fi
        if [[ -f "$state/networks/$arg" ]]; then rm -f -- "$state/networks/$arg"; exit 0; fi
        echo "Error response from daemon: network $arg not found" >&2
        exit 1 ;;
      *) exit 0 ;;
    esac ;;
  image)
    sub="${2:-}"
    if [[ "$sub" == "inspect" ]]; then
        ref="$(last_arg "$@")"
        fmt="$(fmt_arg "$@" || true)"
        k="$(printf '%s' "$ref" | tr '/:@' '___')"
        if [[ -f "$state/daemon_fail" ]]; then
            echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2
            exit 1
        fi
        [[ -f "$state/images/$k" ]] || { echo "Error: No such image: $ref" >&2; exit 1; }
        case "$fmt" in
          *RepoDigests*)
            # 一次性的 RepoDigests 读失败：用于验证"首次 inspect 失败 → 重拉 → 复核成功"不被
            # 上一次的失败码污染（坑：rc 跨调用复用会把成功判成失败）
            if [[ -f "$state/repodigest_fail" ]]; then
                rm -f -- "$state/repodigest_fail"
                echo "Error response from daemon: transient read failure" >&2
                exit 1
            fi
            cat -- "$state/repodigests/$k" 2>/dev/null || true ;;
          *) cat -- "$state/images/$k" ;;
        esac
        exit 0
    fi
    exit 0 ;;
  pull)
    ref="$(last_arg "$@")"
    if [[ -f "$state/fail_pull" ]]; then
        echo "Error response from daemon: pull access denied for $ref" >&2
        exit 1
    fi
    k="$(printf '%s' "$ref" | tr '/:@' '___')"
    id="sha256:$(hexid "img:$ref")"
    [[ -f "$state/pull_id" ]] && id="$(cat -- "$state/pull_id")"
    printf '%s\n' "$id" > "$state/images/$k"
    dig=""
    [[ -f "$state/pull_digest" ]] && dig="$(cat -- "$state/pull_digest")"
    if [[ -z "$dig" ]]; then
        case "$ref" in
          *@sha256:*) dig="$ref" ;;
          *) dig="${ref%:*}@sha256:$(hexid "dig:$ref")" ;;
        esac
    fi
    [[ "$dig" == *"@"* ]] || dig="${ref%@*}@$dig"
    printf '%s\n' "$dig" > "$state/repodigests/$k"
    printf '%s\n' "$ref"
    exit 0 ;;
  ps)
    want=""
    fmt=""
    for a in "$@"; do case "$a" in label=com.docker.compose.project=*) want="${a#label=com.docker.compose.project=}" ;; esac; done
    fmt="$(fmt_arg "$@" || true)"
    if [[ -f "$state/ps_fail" ]]; then
        echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2
        exit 1
    fi
    [[ -f "$state/containers" ]] || exit 0
    # 往 stdout 打一行诊断文本（模拟 docker 把 WARNING 混进标准输出）：探测必须判"无法判定"
    [[ -f "$state/ps_noise" ]] && echo "WARNING: Error loading config file: /root/.docker/config.json"
    # 每行：cid\tname\tstate\tsvc\tproject\towner\tgen\troot\thealth
    while IFS= read -r ctline; do
        [[ -n "${ctline//[[:space:]]/}" ]] || continue
        split_tabs "$ctline"
        cid="${TFIELDS[0]}" cname="${TFIELDS[1]}" cstate="${TFIELDS[2]}" csvc="${TFIELDS[3]}"
        cproj="${TFIELDS[4]}" cowner="${TFIELDS[5]}" cgen="${TFIELDS[6]}"
        croot="${TFIELDS[7]}" chealth="${TFIELDS[8]}"
        [[ -n "$cid" ]] || continue
        [[ -n "$want" && "$cproj" != "$want" ]] && continue
        if [[ -z "$fmt" ]]; then
            printf '%s %s %s %s\n' "$cid" "$cname" "$cstate" "$csvc"
            continue
        fi
        # 按 `--format` 模板替换占位符（等价于真实 `docker ps --format`）：
        # `.Label "k"` 允许任意组合，输出结构由被测代码的模板决定，桩不预设列序。
        status="$cstate"
        case "$cstate:$chealth" in
            running:healthy)   status="Up 2 minutes (healthy)" ;;
            running:starting)  status="Up 3 seconds (health: starting)" ;;
            running:unhealthy) status="Up 2 minutes (unhealthy)" ;;
            running:*)         status="Up 2 minutes" ;;
            exited:*)          status="Exited (0) 2 minutes ago" ;;
            *)                 status="$cstate" ;;
        esac
        out="$fmt"
        out="${out//'{{.ID}}'/$cid}"
        out="${out//'{{.Names}}'/$cname}"
        out="${out//'{{.State}}'/$cstate}"
        out="${out//'{{.Status}}'/$status}"
        for pair in "com.docker.compose.project=$cproj" "com.docker.compose.service=$csvc" \
                    "io.monitoring.owner=$cowner" "io.monitoring.generation=$cgen" \
                    "io.monitoring.root=$croot"; do
            k="${pair%%=*}"
            v="${pair#*=}"
            out="${out//"{{.Label \"$k\"}}"/$v}"
        done
        printf '%b\n' "$out"
    done < "$state/containers"
    exit 0 ;;
  compose)
    shift
    # 剥掉 `-p <P>` / `-f <F>`（桩不校验，但记录里留着，供断言"必须显式带 -p"）
    sub=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
          -p|-f) shift 2 ;;
          -p*) shift ;;
          -f*) shift ;;
          -*) shift ;;
          *) sub="$1"; shift; break ;;
        esac
    done
    case "$sub" in
      version)
        if [[ -f "$state/compose_v1" ]]; then
            echo "docker-compose version 1.29.2, build unknown"
        elif [[ -f "$state/compose_version" ]]; then
            cat -- "$state/compose_version"
        else
            echo "Docker Compose version v2.24.0"
        fi
        exit 0 ;;
      config)
        [[ -f "$state/config_fail" ]] && { echo "yaml: line 3: did not find expected key" >&2; exit 1; }
        exit 0 ;;
      up)
        [[ -f "$state/fail_up" ]] && { echo "Error response from daemon: simulated up failure" >&2; exit 1; }
        exit 0 ;;
      down)
        [[ -f "$state/fail_down" ]] && { echo "Error response from daemon: simulated down failure" >&2; exit 1; }
        exit 0 ;;
      ps)
        [[ -f "$state/ps_fail" ]] && { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
        [[ -f "$state/compose_ps" ]] || exit 0
        cat -- "$state/compose_ps"
        exit 0 ;;
      *) exit 0 ;;
    esac ;;
  *) exit 0 ;;
esac
DOCKER_STUB
    chmod +x "$bin/docker" 2>/dev/null || true
    case ":$PATH:" in
        *":$bin:"*) : ;;
        *) PATH="$bin:$PATH"; export PATH ;;
    esac
    return 0
}

# 清空所有桩状态（每条用例开始前调用），但保留桩目录
docker_stub_reset() {
    [[ -n "${STUB_STATE:-}" ]] || return 1
    mkdir -p "$STUB_STATE" || return 1
    rm -rf -- "$STUB_STATE/networks" "$STUB_STATE/net_labels" "$STUB_STATE/images" \
        "$STUB_STATE/repodigests" "$STUB_STATE/race_net"
    mkdir -p "$STUB_STATE/networks" "$STUB_STATE/net_labels" \
        "$STUB_STATE/images" "$STUB_STATE/repodigests" "$STUB_STATE/race_net" || return 1
    : > "$STUB_STATE/docker_calls.log"
    rm -f -- "$STUB_STATE/compose_version" "$STUB_STATE/compose_v1" "$STUB_STATE/compose_ps" \
        "$STUB_STATE/ps_fail" "$STUB_STATE/config_fail" "$STUB_STATE/fail_up" \
        "$STUB_STATE/fail_down" "$STUB_STATE/docker_info_fail" "$STUB_STATE/fail_pull" \
        "$STUB_STATE/containers" "$STUB_STATE/pull_id" "$STUB_STATE/pull_digest" \
        "$STUB_STATE/new_net_id" "$STUB_STATE/next_net_seq" "$STUB_STATE/daemon_fail" \
        "$STUB_STATE/repodigest_fail" "$STUB_STATE/label_noise" "$STUB_STATE/ps_noise"
    return 0
}

# 造一张网络：<name> <id> [<label>...]（label 形如 k=v）
docker_stub_add_network() {
    local name="${1:-}" id="${2:-}"
    shift 2 || return 1
    printf '%s\n' "$id" > "$STUB_STATE/networks/$name" || return 1
    : > "$STUB_STATE/net_labels/$name"
    local l
    for l in "$@"; do printf '%s\n' "$l" >> "$STUB_STATE/net_labels/$name"; done
    return 0
}

# 造一个本地镜像：<ref> <sha256:id> [repoDigest...]
# repoDigest 允许只写 `sha256:...`：真实 `RepoDigests` 一定是 `repo@sha256:...` 形态，
# 桩按 ref 的仓库部分补齐前缀，免得夹具写出真实 Docker 不存在的裸 digest 行。
docker_stub_add_image() {
    local ref="${1:-}" id="${2:-}" k=""
    shift 2 || return 1
    k="$(docker_stub_key "$ref")"
    printf '%s\n' "$id" > "$STUB_STATE/images/$k" || return 1
    : > "$STUB_STATE/repodigests/$k"
    local d
    for d in "$@"; do
        [[ "$d" == *"@"* ]] || d="${ref%@*}@$d"
        printf '%s\n' "$d" >> "$STUB_STATE/repodigests/$k"
    done
    return 0
}

# 造 `docker compose ps --all --format json` 的一行：<service> <name> <state> <health> [id]
# **只写真实字段**（审计 2027-01-02 `B-R1`）：官方输出是
# `ID/Name/Command/Project/Service/State/Health/ExitCode/Publishers`，
# 没有以 `io.monitoring.*` 为键的字段；桩若补一个，测试就只是在验自己的想象。
docker_stub_ps_add() {
    local svc="${1:-}" name="${2:-}" state="${3:-}" health="${4:-healthy}" cid="${5:-}"
    [[ -n "$cid" ]] || cid="$(docker_stub_hex "cid:$name")"
    printf '{"Command":"x","Health":"%s","ID":"%s","Name":"%s","Project":"%s","Service":"%s","State":"%s"}\n' \
        "$health" "$cid" "$name" "phase2-monitor-stack" "$svc" "$state" >> "$STUB_STATE/compose_ps"
    return 0
}

# 造一个 `docker ps -a` 可见的容器（供项目归属探测）：
#   <service> <name> <state> <health> <owner> <generation> <root> [id] [project]
# 空串 = 该标签不存在（桩按真实行为输出空值，探测应当据此判 FOREIGN）
docker_stub_ct_add() {
    local svc="${1:-}" name="${2:-}" state="${3:-running}" health="${4:-healthy}"
    local owner="${5:-}" gen="${6:-phase2}" root="${7:-}" cid="${8:-}"
    local proj="${9:-${COMPOSE_PROJECT:-phase2-monitor-stack}}"
    [[ -n "$cid" ]] || cid="$(docker_stub_hex "ct:$name")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$cid" "$name" "$state" "$svc" "$proj" "$owner" "$gen" "$root" "$health" >> "$STUB_STATE/containers"
    return 0
}

# 桩收到的全部实参（一行一次调用）
docker_stub_calls() { cat -- "$STUB_STATE/docker_calls.log" 2>/dev/null || true; }

# 是否存在某条调用，实参完全匹配（$1 为要匹配的整行，字面匹配）
docker_stub_called() {
    grep -Fxq -- "$1" "$STUB_STATE/docker_calls.log" 2>/dev/null
}
