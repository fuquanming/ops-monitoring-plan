# =============================================================================
# prometheus-webhook-dingtalk 配置模板（v2.1.0）
# =============================================================================
# install.sh 会用 .env 里的值替换下方 url / secret 字段中的占位符，生成 config.yml（权限 440，属主 root:65534）
# （占位符只出现在字段值里；注释里不写占位符，避免被替换后把凭据留在注释中）
#
# 为什么不用 --ding.profile 命令行参数：
#   命令行参数会出现在 `ps -ef` 和 `docker inspect` 的 Cmd 里，
#   等于把含 access_token 与 secret 的 webhook URL 明文暴露给同机所有用户。
#
# 关于 v2.1.0 的配置格式（已核对上游源码）：
#   1. 加签密钥必须写在独立的 secret 字段；v2.1.0 的 notifier 只读取 target.Secret，
#      不会从 URL 的 query 参数里识别 secret（URL 里只放 access_token）。
#   2. 内置模板名是 default.title / default.content（或 legacy.* / ding.link.*）；
#      v2.1.0 没有旧版 dingtalk.* 模板名，写错会在发送告警时模板报错。
# =============================================================================
targets:
  # 普通告警（P1/P2）
  default:
    url: "@@DEFAULT@@"
    # 加签密钥（SEC 开头）；不启用加签时为空
    secret: "@@DEFAULT_SECRET@@"
    # 使用内置默认模板（已脱敏：只渲染告警标签/摘要，不含 SQL/堆栈）
    message:
      title: '{{ template "default.title" . }}'
      text: '{{ template "default.content" . }}'

  # P0（可单独指向另一个机器人，便于后续接电话/短信网关）
  p0:
    url: "@@P0@@"
    secret: "@@P0_SECRET@@"
    message:
      title: '{{ template "default.title" . }}'
      text: '{{ template "default.content" . }}'
