# Phase 1 抽取来源完整性

来源：当前上传的 `phase1.zip`（只读打开，未修改）。

四个公共库按契约要求逐字节复制：

| phase1 来源 | phase2 目标 | SHA-256 | 字节一致 |
|---|---|---|---|
| `phase1/deploy/common/paths.sh` | `lib/paths.sh` | 4446f502cdf2a0b041319186cd4dca6c96a6279c59dc2c926c34d8657bbf0da6 | PASS |
| `phase1/deploy/common/lib.sh` | `lib/lib.sh` | 6fc7c433886781277075e888dd702bf0eb2019f398fc5c3b828775d1b36ebcfb | PASS |
| `phase1/deploy/common/manifest.sh` | `lib/manifest.sh` | f15c1c1816b46bf612d706dcf82a510a6fe9703b2dd313ba5567ed349e62cd81 | PASS |
| `phase1/deploy/common/evidence.sh` | `lib/evidence.sh` | 4be868a5c7688817ab4e79b961ff62026413970abdead83e91cf0a6c7c523c34 | PASS |

`phase1.zip` 当前 SHA-256：`3eef898e959982df2dbfeefb87bd60e80992d6b54e99ebea07ab847aa541ecd1`

说明：该值记录当前上传压缩包的校验值；本轮未对压缩包执行写入操作。
