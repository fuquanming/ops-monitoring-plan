#!/usr/bin/env bash
# =============================================================================
# 监控栈备份（T-03 实体化）
# =============================================================================
# 为什么不用 Prometheus 的 tsdb/snapshot API：
#   该接口属于 admin API，而 MVP-SEC #1 要求 admin API 关闭（Prometheus 默认 false，compose 不传开启参数）。
#   为备份把删库接口打开，是"用更大的风险换方便"，不可接受。
#
# 所以 TSDB 用「停 prometheus（约 10 秒）→ rsync → 启动」做严格一致备份。
#   - 停 10 秒不影响业务（Prometheus 只是采集器，且告警评估也在它里面，
#     停了不会自己告警；外部探活是 6 分钟阈值，10 秒无感）
#   - 不停直接 rsync 正在写的 TSDB 会拿到不一致的 WAL/head，恢复时可能损坏
#
# 用法（SERVER3，root）：
#   bash backup.sh                       # 只备份配置（默认，约 1 秒）
#   bash backup.sh --with-tsdb           # 连 TSDB 一起（停 prometheus 约 10 秒）
#   bash backup.sh --remote root@192.168.1.1:/opt/monitoring-backup
#   bash backup.sh --dry-run             # 只打印计划
#
# 脚本会做 5 件事：
#   1. 把配置打成 conf-YYYY-MM-DD.tar.gz（600）
#   2. 可选：停 prometheus → rsync TSDB → 启动（trap 保证异常也会拉起）
#   3. 可选：同步到另一台机器（强烈建议，见下方"同盘备份"说明）
#   4. 按保留天数清理旧备份
#   5. 打印摘要
# =============================================================================
set -euo pipefail

MONITOR_DIR="${MONITOR_DIR:-/opt/monitoring}"
BACKUP_DIR="${BACKUP_DIR:-/opt/monitoring-backup}"
KEEP_DAYS="${KEEP_DAYS:-30}"
WITH_TSDB=0
DRY_RUN=0
REMOTE=""

c_ok()   { printf '\033[32m[ OK ]\033[0m %s\n' "$*"; }
c_skip() { printf '\033[36m[SKIP]\033[0m %s\n' "$*"; }
c_warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
c_plan() { printf '\033[35m[PLAN]\033[0m %s\n' "$*"; }
c_err()  { printf '\033[31m[ERR ]\033[0m %s\n' "$*" >&2; }
die()    { c_err "$*"; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)   DRY_RUN=1; shift ;;
    --with-tsdb) WITH_TSDB=1; shift ;;
    --remote)    REMOTE="${2:-}"; shift 2 ;;
    --keep-days) KEEP_DAYS="${2:-}"; shift 2 ;;
    -h|--help)   awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1（-h 看帮助）" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "需要 root（sudo bash backup.sh）"

TODAY="$(date +%F)"
CONF_FILE="$BACKUP_DIR/conf-${TODAY}.tar.gz"

# ---------------------------------------------------------------------------
# 0. 前置检查
# ---------------------------------------------------------------------------
[[ -d "$MONITOR_DIR" ]] || die "监控目录不存在：$MONITOR_DIR"
command -v docker >/dev/null 2>&1 || die "未安装 docker：请由运维/用户先安装 Docker Engine；本脚本不会自动安装软件。"

if [[ $DRY_RUN -eq 0 ]]; then
  mkdir -p "$BACKUP_DIR"
  chmod 700 "$BACKUP_DIR"     # 备份含凭据，目录必须仅 root 可进
fi

# 并发锁：防止上次备份未结束时 cron 又起一份
if command -v flock >/dev/null 2>&1 && [[ $DRY_RUN -eq 0 ]]; then
  LOCK_FILE="${LOCK_FILE:-/var/lock/monitoring-backup.lock}"
  exec 9>"$LOCK_FILE"
  if ! flock -n 9; then
    c_warn "已有备份进程在运行，本次跳过"
    exit 0
  fi
fi

echo "=============================================================="
echo " 监控栈备份   $TODAY"
echo " 源目录 : $MONITOR_DIR"
echo " 备份到 : $BACKUP_DIR"
echo " TSDB   : $( [[ $WITH_TSDB -eq 1 ]] && echo '包含（会停 prometheus 约 10 秒）' || echo '不包含（仅配置）' )"
echo " 保留   : ${KEEP_DAYS} 天"
echo " 远端   : ${REMOTE:-未配置（⚠️ 备份与源数据同盘，盘坏即全丢）}"
echo "=============================================================="

# ---------------------------------------------------------------------------
# 1. 配置备份
# ---------------------------------------------------------------------------
echo
echo "--- 1/4 配置备份 ---"

# 只打包存在项，避免 tar 因缺文件整体失败
ITEMS=(
  docker-compose.yml
  .env
  .env.example
  prometheus
  alertmanager
  blackbox
  nginx
  dingtalk
  secrets
  grafana
  tls
)
PRESENT=()
for i in "${ITEMS[@]}"; do
  [[ -e "$MONITOR_DIR/$i" ]] && PRESENT+=("$i")
done
[[ ${#PRESENT[@]} -gt 0 ]] || die "监控目录下没有可备份的内容，检查 $MONITOR_DIR"

if [[ $DRY_RUN -eq 1 ]]; then
  c_plan "tar czf $CONF_FILE -C $MONITOR_DIR ${PRESENT[*]}"
else
  # umask 077：tar 内文件权限不受影响，但新建文件默认 600
  ( umask 077; tar czf "$CONF_FILE" -C "$MONITOR_DIR" "${PRESENT[@]}" )
  chmod 600 "$CONF_FILE"
  # 校验归档可读：否则"生成了但解不开"要等恢复时才发现
  tar tzf "$CONF_FILE" >/dev/null 2>&1 || die "备份包校验失败（tar 无法读取）：$CONF_FILE"
  SIZE="$(du -h "$CONF_FILE" | cut -f1)"
  c_ok "已生成 $CONF_FILE（$SIZE，600，已校验可读）"
  # 备份包内含 .env / config.yml / .htpasswd / secrets，等于是凭据副本
  c_warn "备份包内含凭据（.env / dingtalk/config.yml / .htpasswd / secrets），禁止外传"
fi

# ---------------------------------------------------------------------------
# 2. TSDB（可选）
# ---------------------------------------------------------------------------
echo
echo "--- 2/4 TSDB ---"

if [[ $WITH_TSDB -eq 0 ]]; then
  c_skip "未指定 --with-tsdb，跳过（TSDB 体积大且可重建，配置才不可重建）"
else
  TSDB_SRC="$MONITOR_DIR/data/prometheus"
  TSDB_DST="$BACKUP_DIR/tsdb/prometheus"

  if [[ ! -d "$TSDB_SRC" ]]; then
    c_skip "TSDB 目录不存在：$TSDB_SRC"
  elif [[ $DRY_RUN -eq 1 ]]; then
    c_plan "docker compose stop prometheus"
    c_plan "rsync -a --delete $TSDB_SRC/ $TSDB_DST/"
    c_plan "docker compose start prometheus"
  else
    mkdir -p "$TSDB_DST"

    # trap：无论 rsync 成功与否，都要把 prometheus 拉起来
    trap 'cd "$MONITOR_DIR" && docker compose start prometheus >/dev/null 2>&1 || true' EXIT

    cd "$MONITOR_DIR"
    c_warn "停止 prometheus（约 10 秒，期间采集暂停）"
    docker compose stop prometheus >/dev/null
    sleep 3

    if command -v rsync >/dev/null 2>&1; then
      rsync -a --delete "$TSDB_SRC/" "$TSDB_DST/"
    else
      c_warn "未安装 rsync，改用 cp -a（较慢）"
      rm -rf "$TSDB_DST"
      mkdir -p "$TSDB_DST"
      cp -a "$TSDB_SRC/." "$TSDB_DST/"
    fi

    docker compose start prometheus >/dev/null
    trap - EXIT

    # 等 Prometheus 就绪再继续
    for _ in $(seq 1 30); do
      curl --noproxy '*' -sf http://127.0.0.1:9090/-/ready >/dev/null 2>&1 && break
      sleep 1
    done
    c_ok "TSDB 已备份并恢复采集"
  fi
fi

# ---------------------------------------------------------------------------
# 3. 同步到另一台（可选但强烈建议）
# ---------------------------------------------------------------------------
echo
echo "--- 3/4 异地/异机副本 ---"

if [[ -z "$REMOTE" ]]; then
  c_warn "未指定 --remote。当前备份与源数据在同一块盘（A-26 单一 LVM 分区），"
  c_warn "盘坏 = 源数据与备份一起丢。强烈建议加 --remote root@192.168.1.1:/opt/monitoring-backup"
elif [[ $DRY_RUN -eq 1 ]]; then
  c_plan "rsync -a $BACKUP_DIR/ $REMOTE/"
else
  if command -v rsync >/dev/null 2>&1; then
    # 远端目录不存在时 rsync 不会自动创建最顶层目录 → 首次使用会失败
    REMOTE_HOST="${REMOTE%%:*}"
    REMOTE_PATH="${REMOTE#*:}"
    # 加 ConnectTimeout：否则 ssh 卡住时 cron 会一直挂着
    SSH_CMD="ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new"
    $SSH_CMD "$REMOTE_HOST" "mkdir -p '$REMOTE_PATH'" 2>/dev/null || true

    # --delete：让远端与本地一致（本地已有保留策略，远端不清理会一直增长）
    if rsync -a --delete -e "$SSH_CMD" "$BACKUP_DIR/" "$REMOTE/"; then
      c_ok "已同步到 $REMOTE"
    else
      c_err "同步失败：检查 SSH 免密与远端目录权限"
      exit 1
    fi
  else
    c_err "未安装 rsync，无法同步到远端"
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# 4. 清理过期
# ---------------------------------------------------------------------------
echo
echo "--- 4/4 清理超过 ${KEEP_DAYS} 天的备份 ---"

if [[ $DRY_RUN -eq 1 ]]; then
  c_plan "find $BACKUP_DIR -maxdepth 1 -name 'conf-*.tar.gz' -mtime +${KEEP_DAYS} -delete"
else
  REMOVED="$(find "$BACKUP_DIR" -maxdepth 1 -name 'conf-*.tar.gz' -mtime +"$KEEP_DAYS" -print -delete | wc -l)"
  if [[ "$REMOVED" -gt 0 ]]; then
    c_ok "已删除 $REMOVED 个过期备份"
  else
    c_skip "无过期备份"
  fi
fi

echo
echo "=============================================================="
if [[ $DRY_RUN -eq 1 ]]; then
  echo " 干跑结束，未做任何改动"
else
  echo " 备份完成：$CONF_FILE"
  echo " 恢复方式见 docs/06-安全检测变更备份恢复.md（按备份包人工恢复后启动）"
fi
echo "=============================================================="
