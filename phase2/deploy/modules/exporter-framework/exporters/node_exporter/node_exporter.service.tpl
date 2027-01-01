# managed-by=phase2-exporter-node_exporter
[Unit]
Description=Node Exporter
After=network-online.target
Wants=network-online.target

[Service]
User=@@SERVICE_USER@@
Group=@@SERVICE_GROUP@@
SupplementaryGroups=
Type=simple
EnvironmentFile=@@ENV_FILE@@
ExecStart=@@EXPORTER_BIN@@ --web.listen-address=@@LISTEN_ADDR@@:@@LISTEN_PORT@@ --collector.textfile.directory=@@TEXTFILE_DIR@@
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
