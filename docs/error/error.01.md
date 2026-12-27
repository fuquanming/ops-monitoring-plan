--- 8/11 安装 SERVER3 本机 9443 指标网关 ---
  现在安装 SERVER3 9443 指标网关（只绑 172.31.240.1）？ [Y/n]: y
[2026-12-21 20:00:34] 已安装并生效：/usr/local/openresty/nginx/conf/conf.d/monitoring-9443.conf（server3，监听 172.31.240.1:9443）
[2026-12-21 20:00:35] 已添加并记录监控专用 ufw 规则：allow from 172.31.240.0/24 to any port 9443 proto tcp（未修改 ufw 默认策略/开关；卸载只删除本记录文件中的规则）

--- 9/11 安装 node_exporter（只监听 127.0.0.1:9100） ---
  现在安装/校正 node_exporter？ [Y/n]: y
==============================================================
 被采集端安装
 本机   : SERVER3 / 192.168.1.3
 监听   : 127.0.0.1:9100（阶段一：仅本机回环，由本机 OpenResty 代理）
 架构   : amd64   node_exporter: v1.8.2
 模式   : 实际执行
==============================================================

--- 1/5 环境检查 ---
[ OK ] 基础系统工具齐全（curl/tar/sha256sum/systemctl/ip/ss）
[ OK ] 本机 IP 192.168.1.3

--- 2/5 安装 node_exporter ---
[ OK ] SHA256 校验通过：6809dd0b3ec45fd6e992c19071d6b5253aed3ead7bf0686885a51d85c6643c66
[ OK ] 已安装 v1.8.2

--- 3/5 systemd 服务（绑定 127.0.0.1:9100）---
Created symlink /etc/systemd/system/multi-user.target.wants/node_exporter.service → /etc/systemd/system/node_exporter.service.
[ OK ] node_exporter 运行中

--- 4/5 防火墙（阶段一：127.0.0.1:9100 只本机监听，不修改原系统防火墙功能）---
[SKIP] 未找到旧规则清单 /etc/monitoring-agent-ufw.conf，无需清理

--- 5/5 自测 ---
[ OK ] 本机自测通过（200）

 下一步到 SERVER3 验证（需本机 OpenResty 9443 与 mTLS 已部署）：
   经 OpenResty: https://<本机IP>:9443/metrics/node（Prometheus 带客户端证书抓取）
   然后在 Prometheus 的 /targets 页面确认 host 为 SERVER3 的节点是 UP

[ OK ] 完成

--- 10/11 安装证书到期定时任务 ---
  [成功] 已写入 /etc/cron.d/monitoring-cert-expiry
立即执行一次证书到期指标脚本……
[2026-12-21 20:00:52] 已写入证书到期指标：/var/lib/node_exporter/textfile/tls_cert_expiry.prom（host=server3）
  [成功] 证书到期指标已生成：/var/lib/node_exporter/textfile/tls_cert_expiry.prom

--- 11/11 本机自检 ---
开始 SERVER3 本机自检……
  [成功] node_exporter 本机 9100 正常（200）
  [成功] 管理入口 9091 正常（未登录返回 401）
  [成功] openresty -t 通过
  [成功] 监控容器全部运行中（6/6）
  [成功] admin API 与 lifecycle 均已关闭
  [成功] dingtalk/config.yml 属主/权限正确（0:65534 440）
  [成功] 监控目录属主/权限正确（0:0 755）
  [成功] dingtalk 目录属主/权限正确（0:0 755）
  [成功] 监控自身 4 个组件全部 UP
  [说明] 三台主机 node 指标当前 UP：0/3（如果 SERVER1/SERVER2 还没装，这是正常的；都装完后重新运行本脚本复查）
  [未通过] 本机 9443 mTLS 返回 403（预期 200）

[失败] SERVER3 本机自检未通过，请按上面提示处理后重新运行 sudo bash install.sh。