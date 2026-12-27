[Unit]
Description=Redis Exporter (phase1)
After=network-online.target
Wants=network-online.target

[Service]
User=@@SERVICE_USER@@
Group=@@SERVICE_GROUP@@
Type=simple
EnvironmentFile=@@ENV_FILE@@
ExecStart=@@EXPORTER_BIN@@ --redis.addr=redis://@@REDIS_ADDR@@:@@REDIS_PORT@@ --web.listen-address=@@LISTEN_ADDR@@:@@LISTEN_PORT@@
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
