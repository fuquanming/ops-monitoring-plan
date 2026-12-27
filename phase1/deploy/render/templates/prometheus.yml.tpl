# =============================================================================
# Prometheus 配置（由 phase1/deploy/render/render-config.sh 从 inventory 生成）
# 动态抓取名单：/etc/prometheus/targets/*.json（file_sd：改名单无需重启，30 秒自动生效）
# =============================================================================
global:
  scrape_interval: 15s
  evaluation_interval: 15s
  external_labels:
    monitor: phase1

rule_files:
  - /etc/prometheus/alerts.yml
@@RULES_FILES@@

# 告警发送目标：Prometheus 计算的告警必须发给 Alertmanager，再由 Alertmanager 路由到钉钉 webhook
alerting:
  alertmanagers:
    - static_configs:
        - targets: ['alertmanager:9093']

scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ['localhost:9090']
  - job_name: alertmanager
    static_configs:
      - targets: ['alertmanager:9093']
  - job_name: grafana
    static_configs:
      - targets: ['grafana:3000']
  - job_name: cadvisor
    static_configs:
      - targets: ['cadvisor:8080']
  - job_name: blackbox
    static_configs:
      - targets: ['blackbox:9115']

  # 主机指标：经各主机 9443 mTLS 网关（/metrics/node）
  - job_name: node
    scheme: https
    metrics_path: /metrics/node
    tls_config:
      ca_file: /etc/prometheus-tls/ca.crt
      cert_file: /etc/prometheus-tls/prometheus.crt
      key_file: /etc/prometheus-tls/prometheus.key
    file_sd_configs:
      - files: ['/etc/prometheus/targets/node.json']
        refresh_interval: 30s

  # JVM 应用：目标地址 主机:9443，路径由 file_sd 的 __metrics_path__ 指定（/metrics/jvm/<app>）
  - job_name: jvm
    scheme: https
    tls_config:
      ca_file: /etc/prometheus-tls/ca.crt
      cert_file: /etc/prometheus-tls/prometheus.crt
      key_file: /etc/prometheus-tls/prometheus.key
    file_sd_configs:
      - files: ['/etc/prometheus/targets/jvm.json']
        refresh_interval: 30s

  # 中间件：同上，路径由 __metrics_path__ 指定（/metrics/mw/<组件>）
  - job_name: middleware
    scheme: https
    tls_config:
      ca_file: /etc/prometheus-tls/ca.crt
      cert_file: /etc/prometheus-tls/prometheus.crt
      key_file: /etc/prometheus-tls/prometheus.key
    file_sd_configs:
      - files: ['/etc/prometheus/targets/middleware.json']
        refresh_interval: 30s

  # 中间件健康探测：Prometheus → blackbox /probe（mTLS）→ 各主机 9443 /health/mw/<name>
  - job_name: middleware-health
    metrics_path: /probe
    params:
      module: [http_2xx_mtls]
    file_sd_configs:
      - files: ['/etc/prometheus/targets/middleware-health.json']
        refresh_interval: 30s
    relabel_configs:
      - source_labels: [__address__]
        target_label: __param_target
      - source_labels: [__param_target]
        target_label: instance
      - target_label: __address__
        replacement: blackbox:9115

  # JVM 健康检查：Prometheus → blackbox /probe（mTLS）→ 各主机 9443 /health/jvm/<app>
  - job_name: jvm-health
    metrics_path: /probe
    params:
      module: [http_2xx_mtls]
    file_sd_configs:
      - files: ['/etc/prometheus/targets/jvm-health.json']
        refresh_interval: 30s
    relabel_configs:
      - source_labels: [__address__]
        target_label: __param_target
      - source_labels: [__param_target]
        target_label: instance
      - target_label: __address__
        replacement: blackbox:9115
