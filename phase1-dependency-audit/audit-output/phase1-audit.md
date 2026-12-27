# phase1 代码资产与依赖关系审计报告

> 自动生成。只读静态分析，不执行 phase1 项目脚本。

## 1. 资产概览

- 文件总数：96
- Shell 文件：35
- Shell 总行数：6035
- 函数定义数（词法识别）：126
- Bash 语法检查：PASS 35 / FAIL 0 / SKIPPED 0

### 文件扩展名

| 扩展名 | 数量 |
|---|---:|
| `.conf` | 1 |
| `.example` | 5 |
| `.json` | 8 |
| `.md` | 14 |
| `.mmd` | 5 |
| `.png` | 10 |
| `.sh` | 35 |
| `.tpl` | 10 |
| `.yml` | 8 |

## 2. 静态 source 依赖

| 调用文件 | 行号 | 引用目标 | 解析结果 |
|---|---:|---|---|
| `deploy/certs/init-ca.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/certs/init-ca.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/certs/issue-client.sh` | 6 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/certs/issue-client.sh` | 7 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/certs/issue-server.sh` | 6 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/certs/issue-server.sh` | 7 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/clean.sh` | 10 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/clean.sh` | 11 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/clean.sh` | 12 | `$SCRIPT_DIR/../common/evidence.sh` | `deploy/common/evidence.sh` |
| `deploy/install/clean.sh` | 28 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-agent.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-agent.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-agent.sh` | 7 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-agent.sh` | 8 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/install/install-certs.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-certs.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-certs.sh` | 7 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-certs.sh` | 8 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/install/install-exporter.sh` | 17 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-exporter.sh` | 18 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-exporter.sh` | 19 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-exporter.sh` | 20 | `$SCRIPT_DIR/../common/evidence.sh` | `deploy/common/evidence.sh` |
| `deploy/install/install-exporter.sh` | 42 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-exporter.sh` | 43 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-exporter.sh` | 44 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-gateway.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-gateway.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-gateway.sh` | 7 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-gateway.sh` | 8 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/install/install-monitor-stack.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-monitor-stack.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-monitor-stack.sh` | 7 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-monitor-stack.sh` | 8 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/install/install-probe.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-probe.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-probe.sh` | 7 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-probe.sh` | 8 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/install/install-ui.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/install/install-ui.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/install/install-ui.sh` | 7 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/install/install-ui.sh` | 8 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/ops/backup.sh` | 5 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/ops/backup.sh` | 6 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/ops/backup.sh` | 7 | `$SCRIPT_DIR/../common/evidence.sh` | `deploy/common/evidence.sh` |
| `deploy/ops/backup.sh` | 17 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/ops/verify.sh` | 9 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/ops/verify.sh` | 10 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/ops/verify.sh` | 11 | `$SCRIPT_DIR/../common/evidence.sh` | `deploy/common/evidence.sh` |
| `deploy/ops/verify.sh` | 24 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/render/render-config.sh` | 13 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/render/render-config.sh` | 14 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/render/render-config.sh` | 15 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/render/render-config.sh` | 16 | `$SCRIPT_DIR/../common/evidence.sh` | `deploy/common/evidence.sh` |
| `deploy/render/render-config.sh` | 34 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/render/render-config.sh` | 44 | `$SCRIPT_DIR/../common/load-config.sh` | `deploy/common/load-config.sh` |
| `deploy/uninstall/uninstall-core.sh` | 11 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `deploy/uninstall/uninstall-core.sh` | 12 | `$SCRIPT_DIR/../common/lib.sh` | `deploy/common/lib.sh` |
| `deploy/uninstall/uninstall-core.sh` | 13 | `$SCRIPT_DIR/../common/manifest.sh` | `deploy/common/manifest.sh` |
| `deploy/uninstall/uninstall-core.sh` | 14 | `$SCRIPT_DIR/../common/evidence.sh` | `deploy/common/evidence.sh` |
| `deploy/uninstall/uninstall-core.sh` | 33 | `$SCRIPT_DIR/../common/paths.sh` | `deploy/common/paths.sh` |
| `install.sh` | 21 | `$SCRIPT_DIR/deploy/common/paths.sh` | `deploy/common/paths.sh` |
| `install.sh` | 22 | `$SCRIPT_DIR/deploy/common/lib.sh` | `deploy/common/lib.sh` |
| `install.sh` | 23 | `$SCRIPT_DIR/deploy/common/manifest.sh` | `deploy/common/manifest.sh` |
| `install.sh` | 24 | `$SCRIPT_DIR/deploy/common/evidence.sh` | `deploy/common/evidence.sh` |
| `install.sh` | 49 | `$SCRIPT_DIR/deploy/common/paths.sh` | `deploy/common/paths.sh` |
| `install.sh` | 67 | `$SCRIPT_DIR/deploy/common/load-config.sh` | `deploy/common/load-config.sh` |
| `install.sh` | 162 | `$SCRIPT_DIR/deploy/common/load-config.sh` | `deploy/common/load-config.sh` |
| `monitoring-ctl.sh` | 33 | `$SCRIPT_DIR/deploy/common/paths.sh` | `deploy/common/paths.sh` |
| `monitoring-ctl.sh` | 34 | `$SCRIPT_DIR/deploy/common/lib.sh` | `deploy/common/lib.sh` |
| `monitoring-ctl.sh` | 35 | `$SCRIPT_DIR/deploy/common/manifest.sh` | `deploy/common/manifest.sh` |
| `monitoring-ctl.sh` | 36 | `$SCRIPT_DIR/deploy/common/evidence.sh` | `deploy/common/evidence.sh` |
| `monitoring-ctl.sh` | 52 | `$SCRIPT_DIR/deploy/common/paths.sh` | `deploy/common/paths.sh` |
| `monitoring-ctl.sh` | 53 | `$SCRIPT_DIR/deploy/common/load-config.sh` | `deploy/common/load-config.sh` |

### 未解析引用（动态路径或目标不存在）

| 调用文件 | 行号 | 引用目标 |
|---|---:|---|
| `deploy/install/install-exporter.sh` | 57 | `$MODULE_DIR/module.conf` |
| `deploy/install/install-exporter.sh` | 60 | `$MODULE_DIR/install.sh` |
| `deploy/install/install-exporter.sh` | 61 | `$MODULE_DIR/verify.sh` |
| `deploy/install/install-exporter.sh` | 62 | `$MODULE_DIR/uninstall.sh` |
| `deploy/install/install-exporter.sh` | 65 | `$cf` |
| `deploy/install/install-exporter.sh` | 90 | `$mf` |
| `deploy/render/render-config.sh` | 505 | `$cid:/etc/prometheus` |

## 3. 需要人工复核的风险线索

### eval

- `jvm-batch-add.sh`：行 285

### 副作用命令出现次数

| 命令 | 次数 |
|---|---:|
| `chmod` | 85 |
| `chown` | 2 |
| `cp` | 59 |
| `docker` | 95 |
| `groupadd` | 2 |
| `install` | 47 |
| `iptables` | 20 |
| `ln` | 15 |
| `mkdir` | 44 |
| `mv` | 18 |
| `rm` | 95 |
| `systemctl` | 84 |
| `ufw` | 55 |
| `useradd` | 2 |

## 4. 各脚本资产明细

### `deploy/certs/cert-expiry-textfile.sh`

- 行数：44；字节：1982；函数定义：0
- 函数：未识别
- 全局变量候选：EXTRA_DIRS, HOST_LABEL, base, dirs, end, ep, real, seen, tmp
- eval 行：无
- 静态 source：无

### `deploy/certs/init-ca.sh`

- 行数：27；字节：1128；函数定义：0
- 函数：未识别
- 全局变量候选：CN, SCRIPT_DIR
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh

### `deploy/certs/issue-client.sh`

- 行数：36；字节：1728；函数定义：0
- 函数：未识别
- 全局变量候选：NAME, SCRIPT_DIR, T, basicConstraints, extendedKeyUsage, keyUsage
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh

### `deploy/certs/issue-server.sh`

- 行数：41；字节：2095；函数定义：0
- 函数：未识别
- 全局变量候选：NAME, SAN_CNF, SCRIPT_DIR, T, basicConstraints, extendedKeyUsage, keyUsage, subjectAltName
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh

### `deploy/common/evidence.sh`

- 行数：28；字节：1463；函数定义：4
- 函数：evidence_add, evidence_ok, evidence_fail, evidence_add_file
- 全局变量候选：未识别
- eval 行：无
- 静态 source：无

### `deploy/common/lib.sh`

- 行数：255；字节：10515；函数定义：32
- 函数：say, title, step, plan, info, ok, warn, skip, _log_write, log_info, log_warn, log_ok, die, confirm, need_cmd, need_root, read_env_val, validate_ipv4, validate_cidr, p1_lock, audit_log, run_ev, p1_init_files, replace_literal, render_tpl, backup_file, detect_conf_dir, detect_worker_group, reload_openresty, normalize_root, validate_root, validate_port
- 全局变量候选：IFS, P1_DRY_RUN, P1_EVIDENCE_FILE, P1_HOST_NAME, P1_LOG_FILE, P1_ROLE, P1_YES, ans, content, rest, top, u
- eval 行：无
- 静态 source：无

### `deploy/common/load-config.sh`

- 行数：82；字节：7724；函数定义：1
- 函数：cfg_get
- 全局变量候选：CERT_WARN_DAYS, DOCKER_GW_IP, DOCKER_NETWORK_NAME, DOCKER_NETWORK_SUBNET, MONITOR_BASE_URL, MONITOR_HOST, MONITOR_HTTPS_PORT, MONITOR_UI_PORT, NODE_EXPORTER_PORT, OPENRESTY_CONF_DIR, P1_ENV_SRC, PROBE_HOST, PROMETHEUS_CLIENT_CN, SERVER1_IP, UI_PROXY_HOST, _legacy_s1, _mon_count
- eval 行：无
- 静态 source：无

### `deploy/common/manifest.sh`

- 行数：53；字节：2609；函数定义：6
- 函数：manifest_init, manifest_add, manifest_has, manifest_entries, manifest_entries_extra, manifest_remove
- 全局变量候选：tmp
- eval 行：无
- 静态 source：无

### `deploy/common/paths.sh`

- 行数：53；字节：2571；函数定义：0
- 函数：未识别
- 全局变量候选：P1_ALERTMANAGER_DIR, P1_AUDIT_LOG, P1_BACKUPS, P1_BLACKBOX_DIR, P1_BLACKBOX_TLS, P1_CA, P1_CA_OUT, P1_COMPOSE_DIR, P1_COMPOSE_FILE, P1_CREATED_STATE, P1_CRON_DIR, P1_CRON_SYSTEM_DIR, P1_DATA, P1_ENV_DIR, P1_ENV_FILE, P1_ETC, P1_GRAFANA_DIR, P1_INV_DIR, P1_LIBEXEC, P1_LOGS, P1_MANIFEST, P1_NAT_STATE, P1_OPENRESTY_CONF_DIR_ALT, P1_OPENRESTY_CONF_DIR_DEFAULT, P1_OR_DIR, P1_PKG_CERTS, P1_PKG_DIR, P1_PKG_INVENTORY, P1_PKG_MONITOR, P1_PKG_TEMPLATES, P1_PROM_DIR, P1_PROM_TARGETS, P1_PROM_TLS, P1_ROOT, P1_ROUTES_DIR, P1_RUN, P1_RUNTIME, P1_SECRETS, P1_STATE, P1_SYSTEMD_DIR, P1_SYSTEMD_UNIT_DIR, P1_TEXTFILE, P1_TLS, P1_UFW_STATE, P1_VERSION_FILE
- eval 行：无
- 静态 source：无

### `deploy/install/clean.sh`

- 行数：105；字节：5753；函数定义：2
- 函数：need_val, del
- 全局变量候选：P1_PACKAGE_DIR, P1_ROOT, REMOVE_PKG, SCRIPT_DIR, _root_pre, bk_entries, bundles, deleted, log_files
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/evidence.sh, $SCRIPT_DIR/../common/paths.sh

### `deploy/install/exporters/common/artifact.sh`

- 行数：47；字节：3600；函数定义：1
- 函数：exporter_install_binary
- 全局变量候选：EXPORTER_BIN_SHA, EXPORTER_TMP_DIR, found, got, tmp, url
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/common/backup.sh`

- 行数：73；字节：5390；函数定义：2
- 函数：exporter_backup_init, exporter_rollback
- 全局变量候选：ANCHOR_TYPE, BIN_EXISTED, BK_EXPORTER, SYMLINK_EXISTED
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/common/preflight.sh`

- 行数：75；字节：4866；函数定义：2
- 函数：exporter_preflight, exporter_ensure_user_group
- 全局变量候选：GROUP_CREATED, USER_CREATED, USER_EXISTED, arch
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/common/security.sh`

- 行数：50；字节：3622；函数定义：1
- 函数：exporter_security_audit
- 全局变量候选：anchor, bad, code, listens, mode, owner, unit
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/common/systemd.sh`

- 行数：18；字节：1151；函数定义：1
- 函数：exporter_install_systemd
- 全局变量候选：未识别
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/redis/install.sh`

- 行数：66；字节：2766；函数定义：4
- 函数：module_prompts, module_write_config, module_render_config, module_render_unit
- 全局变量候选：IFS, REDIS_ADDR, REDIS_PASSWORD, REDIS_PASSWORD_ESC, REDIS_PORT, SECRETS_DIR_CREATED, choice, esc, pass, port
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/redis/uninstall.sh`

- 行数：6；字节：248；函数定义：1
- 函数：module_uninstall_extra
- 全局变量候选：未识别
- eval 行：无
- 静态 source：无

### `deploy/install/exporters/redis/verify.sh`

- 行数：28；字节：1507；函数定义：2
- 函数：module_verify_extra, module_security_extra
- 全局变量候选：body, val
- eval 行：无
- 静态 source：无

### `deploy/install/install-agent.sh`

- 行数：99；字节：6960；函数定义：0
- 函数：未识别
- 全局变量候选：DL, HOST_NAME, SCRIPT_DIR, VER, arch, code, cron, extra, got, group_pre, sums, unit, url, want
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/load-config.sh

### `deploy/install/install-certs.sh`

- 行数：136；字节：9186；函数定义：0
- 函数：未识别
- 全局变量候选：BUNDLE_DIR, IFS, ROLE_ARG, SCRIPT_DIR, T, bundle, mode, monitor_name, out, owner, psubj, row, san, san_args, san_desc, san_re, subj
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/load-config.sh

### `deploy/install/install-exporter.sh`

- 行数：271；字节：14639；函数定义：9
- 函数：usage, load_module, rollback_on_exit, cmd_list, cmd_install, cmd_verify, uninstall_rollback_on_exit, cmd_uninstall, remove_manifest_path
- 全局变量候选：ACTION, BK_EXPORTER, BK_UNINSTALL, EXPORTERS_DIR, INSTALL_IN_PROGRESS, MODULE_DIR, P1_ACTION, P1_ROOT, SCRIPT_DIR, UNINSTALL_IN_PROGRESS, UNINSTALL_SERVICE_WAS_ACTIVE, UNINSTALL_SYMLINK_TARGET, _root_pre, bku, code, st
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/evidence.sh, $SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $MODULE_DIR/module.conf, $MODULE_DIR/install.sh, $MODULE_DIR/verify.sh, $MODULE_DIR/uninstall.sh, $cf, $mf

### `deploy/install/install-gateway.sh`

- 行数：137；字节：9273；函数定义：2
- 函数：assert_gw, rollback
- 全局变量候选：After, BIND_IP, BK, Description, ExecStart, ExecStartPre, ExecStop, IFS, LINK_BK, PORT, ROLE_ARG, RemainAfterExit, SCRIPT_DIR, Type, WantedBy, Wants, code, conf_dir, ipt, link, ok_ready, row, target, tmp, unit
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/load-config.sh

### `deploy/install/install-monitor-stack.sh`

- 行数：170；字节：13962；函数定义：1
- 函数：sync_minimal_tls_dir
- 全局变量候选：DOCKER_GW_IP, DOCKER_NETWORK_NAME, DOCKER_NETWORK_SUBNET, MONITOR_BASE_URL, SCRIPT_DIR, bb_cert_after, bb_cert_before, bb_cert_changed, bb_cfg_after, bb_cfg_before, bb_cfg_changed, bb_was_running, compose_images, dk_dir, expected, flags, gp, gw, net_existed, ps_out, running, sub, tmp, unexpected, w1
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/load-config.sh

### `deploy/install/install-probe.sh`

- 行数：46；字节：2688；函数定义：0
- 函数：未识别
- 全局变量候选：HOST_NAME, SCRIPT_DIR, cfg, cron, w
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/load-config.sh

### `deploy/install/install-ui.sh`

- 行数：95；字节：6397；函数定义：1
- 函数：rollback_ui
- 全局变量候选：BK, SCRIPT_DIR, UI_LINK_OLD, code, conf_dir, hash, ht, link, pass, target, tmp, user, wg
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/load-config.sh

### `deploy/ops/backup.sh`

- 行数：29；字节：1517；函数定义：0
- 函数：未识别
- 全局变量候选：P1_ROOT, SCRIPT_DIR, items, out, ts
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/evidence.sh, $SCRIPT_DIR/../common/paths.sh

### `deploy/ops/verify.sh`

- 行数：483；字节：32321；函数定义：6
- 函数：envv, chk, chk_file, chk_mode, chk_link, chk_min_tls_dir
- 全局变量候选：DOCKER_GW_IP, DOCKER_NETWORK_SUBNET, FAIL, MONITOR_HTTPS_PORT, MONITOR_UI_PORT, NODE_EXPORTER_PORT, OPENRESTY_CONF_DIR, P1_DRY_RUN, P1_EVIDENCE_FILE, P1_PACKAGE_DIR, P1_ROOT, PASS, PROBE_HOST, ROLE_HINT, SCRIPT_DIR, SERVER1_IP, SERVER2_IP, SERVER3_IP, UI_PROXY_HOST, _hosts_file, _root_pre, am_links, badjson, bind_ip, bm, bn, code, compact_rules, conf_dir, declared_rule_files, down_health, down_hosts, down_jvm, down_mw, down_mwh, expected, expected_group_cnt, expected_groups, expected_hosts, expected_node, extra, first, flags, hn, jvm_apps, jvm_cnt, last, line, loaded_group_cnt, local_ips, missing_declared, missing_groups, missing_rule_files, mw_cnt, mw_h_rows_sorted, mw_h_t_names, mw_health_cnt, mw_health_rows, mw_rows, mw_rows_sorted, mw_t_names, pm, qout, rule_files_expected, rules_api, running, ssout, up_health, up_jvm, up_mw, up_mwh, up_node
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/evidence.sh, $SCRIPT_DIR/../common/paths.sh

### `deploy/probe/probe-monitoring.sh`

- 行数：94；字节：5451；函数定义：2
- 函数：warn, hex_fmt
- 全局变量候选：CA_FILE, CFG, MODE, ROOT, SERVER3_IP, TD, UI_PORT, b, body, code, fail, finalhex, http_code, innerhex, ipadhex, keyhex, msg_esc, secret, sign, sign_b64, ts, url, webhook
- eval 行：无
- 静态 source：无

### `deploy/render/render-config.sh`

- 行数：770；字节：47645；函数定义：10
- 函数：need_val, else, END, is_valid_rule_basename, restore_routes, restore_prom, prom_rules_api_ok, wait_prom_api_only, wait_prom_reload, wait_prom_reload_log
- 全局变量候选：APPLY, BK_P, BK_R, INV_DIR, LOCAL_HOST, P1_DRY_RUN, P1_ENV_SRC, P1_PACKAGE_DIR, P1_ROOT, PKG_RULES_DIR, ROUTE_HOST, RULES_STATE_FILE, SCRIPT_DIR, T, _root_pre, _vh, _vr, api, b, bn, can_host_promtool, changed_notes, compact, curh, expected_groups, expected_names, healthpath, line, local_ips, main_changed, n_routes, new_logs, old_before, oldh, pkg_rules, prom_out, reload_ok, rule_names, rules_block, rules_changed, rules_dir_existed, stmp, tmpf, uh, unmanaged_desc, unmanaged_rules, validated
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/evidence.sh, $SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/load-config.sh, $cid:/etc/prometheus

### `deploy/uninstall/uninstall-core.sh`

- 行数：533；字节：29681；函数定义：8
- 函数：need_val, cleanup_tmp, is_allowed_user_group, is_allowed_systemd_unit, PLAN_ONLY, RM, is_preserved_path, is_kept_dir_path
- 全局变量候选：IFS, KEEP_DATA, NAT_UNVERIFIED, P1_ACTION, P1_EVIDENCE_FILE, P1_LOG_FILE, P1_MANIFEST, P1_PACKAGE_DIR, P1_ROLE, P1_ROOT, PRESERVED_RULE_FILES, PRESERVED_RULE_HASHES, ROLE_GUESS, RULES_STATE_READ, SCRIPT_DIR, SYSTEMD_FAIL, TMP_MANIFEST, TMP_RULES_STATE, UFW_SKIPPED, UNINSTALL_DONE, _now, _pf, _ph, _root_pre, bn, has_docker_entries, managed_rule_names, manifest_has_root, nat_specs, net, out, removed, residual, s, sg, sn, su, ufw_rules
- eval 行：无
- 静态 source：$SCRIPT_DIR/../common/paths.sh, $SCRIPT_DIR/../common/lib.sh, $SCRIPT_DIR/../common/manifest.sh, $SCRIPT_DIR/../common/evidence.sh, $SCRIPT_DIR/../common/paths.sh

### `install.sh`

- 行数：244；字节：17566；函数定义：1
- 函数：need_val
- 全局变量候选：P1_ACTION, P1_ENV_SRC, P1_PACKAGE_DIR, P1_ROLE, P1_ROOT, P1_SKIP_TARGET_UP, ROLE_ARG, SCRIPT_DIR, _root_pre, clean_extra, do_ufw, hport, local_ips, old_found, src, ufw_rules
- eval 行：无
- 静态 source：$SCRIPT_DIR/deploy/common/paths.sh, $SCRIPT_DIR/deploy/common/lib.sh, $SCRIPT_DIR/deploy/common/manifest.sh, $SCRIPT_DIR/deploy/common/evidence.sh, $SCRIPT_DIR/deploy/common/paths.sh, $SCRIPT_DIR/deploy/common/load-config.sh, $SCRIPT_DIR/deploy/common/load-config.sh

### `jvm-batch-add.sh`

- 行数：295；字节：15505；函数定义：10
- 函数：die, say, ok, warn, usage, resolve_vars, validate_ipv4, validate_port, parse_spring_yml, END
- 全局变量候选：CTL, DEFAULT_CTL, HOSTS_TSV, IFS, SCRIPT_DIR, YML_DIR, cmd, def, hrow, k, key, labels, line, name, ok_cnt, path, port, pos, ref, rest, route, uphost, v, val
- eval 行：285
- 静态 source：无

### `monitoring-ctl.sh`

- 行数：1508；字节：112827；函数定义：17
- 函数：usage, need_installed, local_host_name, monitor_host_name, init_ctx, apply_tsv, tsv_upsert, sync_legacy_env_ip, tsv_set_field, tsv_disable_services_for_host, tsv_disable_line, jvm_add_apply_fail, mw_add_apply_fail, item_rollback_restore, offline_rollback_restore, merge_rollback_restore, view_rollback_restore
- 全局变量候选：ARGS, CMD, IFS, ITEM_ROLLBACK_OK, MERGE_ROLLBACK_OK, OFFLINE_ROLLBACK_OK, P1_ACTION, P1_HOST_NAME, P1_PACKAGE_DIR, P1_ROLE, P1_ROOT, SCRIPT_DIR, _root_pre, a, age, alog, bk, cert_san, cnt, code, comp, default_port, default_uphost, desired_ufw, dry_args, ebin, eport, es_re, etype, ever, existing, expected_row, expected_sans, exporter_install_requested, exporter_installed, extmp, hcount, hname, host, host_apply_rc, host_names, hport, i, iline, inst, installed_role, ips, item_apply_rc, item_lines, item_rollback_needed, itype, jc, job, jvm_n, jvm_rows, labels, last_line, lh, lh_pre, line, matches, mc, merge_apply_rc, merge_rollback_needed, merge_tmp, mf, mfile_tmp, mport, mtype, mw_n, mw_rows, newline, newsan, offline_rollback_needed, ok, out, outdir, prow, rc_args, real_tmp, recorded_ufw, req_host, row, row_now, san_default, sc, sel_idx, selfrow, svc_ip_warn, svc_n, svc_rows, svc_state, tags, target, tmp, tmp_ufw, tmpf, tmpinv, trow, ts_epoch, ts_norm, ts_str, uih, val, vcount, vf, vfile, vh, vhost, view_rollback_needed, viewtmp, vmeta_host, vowner, vrow, vrow_new, vtmp, want
- eval 行：无
- 静态 source：$SCRIPT_DIR/deploy/common/paths.sh, $SCRIPT_DIR/deploy/common/lib.sh, $SCRIPT_DIR/deploy/common/manifest.sh, $SCRIPT_DIR/deploy/common/evidence.sh, $SCRIPT_DIR/deploy/common/paths.sh, $SCRIPT_DIR/deploy/common/load-config.sh

### `pack.sh`

- 行数：25；字节：1392；函数定义：0
- 函数：未识别
- 全局变量候选：OUT, SCRIPT_DIR
- eval 行：无
- 静态 source：无

### `uninstall.sh`

- 行数：13；字节：879；函数定义：0
- 函数：未识别
- 全局变量候选：SCRIPT_DIR
- eval 行：无
- 静态 source：无

## 5. 分析限制

- 这是基于正则和逐行扫描的静态线索，不是完整 Bash AST；复杂引号、Here-doc、命令替换和多行语法可能影响识别。
- 函数调用次数是词法命中数，不代表真实运行次数或完整调用图。
- 全局变量候选是赋值名称集合，不能可靠区分所有函数局部作用域、动态变量和间接引用。
- 文件写入识别主要覆盖重定向；通过 cp/mv/install/脚本函数等方式写文件需结合副作用清单人工确认。
- bash -n 只检查语法，不证明脚本运行正确，也不证明生产验收通过。

## 6. 结果解释

本报告用于建立源码结构基线和确定人工审计优先级。PASS 仅表示 Bash 语法检查通过；不代表安装、升级、卸载、回滚或运行行为通过。
生产行为验证必须在隔离测试环境执行，并保留输入、输出、版本和验收证据。
