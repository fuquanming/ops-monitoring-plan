# `M2-1-T` 执行步骤（可复现）

用途：在 Linux 实机上复现 `M2-1-T` 的验收记录（`M2-1` 文档 §8.9 的闭合证据）。整套测试不需要 python/node/perl/java，不需要 `systemctl`/`curl`/`docker`，也不需要 root（本次记录是在 `root` 下跑的，普通用户同样可行）。

## 0. 需要带走的文件

只有两个目录：`phase1/` 与 `phase2/`（合计 159 个文件，压缩后约 1.2 MB）。不需要 `.git`、不需要 `*.zip`、不需要 `phase2/docs/temp/`。

## 1. Windows 侧打包（Git Bash）

```bash
cd /c/code/work/et-advancedment/output/ops-monitoring-plan
tar -czf ~/m2-master.tar.gz --exclude='.tmp' --exclude='.tar-test.*' --exclude='.test-tmp.*' phase1 phase2
ls -lh ~/m2-master.tar.gz          # 约 1.2M
```

上传（`<user>@<host>` 换成目标机）：

```bash
scp ~/m2-master.tar.gz <user>@<host>:/tmp/
```

## 2. Linux 侧解包（位置有硬约束）

`phase2/deploy/lib/lib.sh:234-246` 的 `normalize_root` 拒绝顶层目录为 `bin/sbin/etc/usr/lib/lib64/boot/dev/proc/sys/run/tmp/var/home/root`，而测试把 `--root` 指向 `<tests>/.tmp/...`。**解包位置踩到这些顶层目录会导致大批断言失败**（统一报 `--root 非法或危险：空`）。

- 可用：`/opt`、`/srv`、`/data`、`/mnt`
- 不可用：`/tmp`、`/root`、`/home`、`/var`

本次记录即解包在 `/data`（`/data/phase1`、`/data/phase2`）。

```bash
sudo mkdir -p /data
sudo chown "$(id -un)":"$(id -gn)" /data
tar -xzf /tmp/m2-master.tar.gz -C /data
cd /data && ls                     # phase1 phase2
sha256sum phase2/tests/test-signals.sh
# 期望 cad58221bb890d1543ef777214e8252bb72aed844dd775f9060e08f803d69ee0（218 行）
```

## 3. 环境预检

```bash
. /etc/os-release; echo "$PRETTY_NAME"; uname -r; bash --version | head -1; tar --version | head -1
for c in awk sed grep find sort tr cut head wc stat sha256sum install mktemp ps kill sleep tee; do command -v "$c" >/dev/null || echo "缺少：$c"; done
```

要求：`bash >= 4.2`（脚本用了 `printf '%(%s)T'`）、GNU tar。预检若打印「缺少：xxx」应先补齐。

## 4. 正式执行（三条命令，逐条留日志）

```bash
cd /data
bash phase2/tests/run-tests.sh 2>&1 | tee ~/m2-run-tests.log
bash phase2/tests/test-signals.sh 2>&1 | tee ~/m2-signals.log
bash phase2/tests/baseline-phase1/run-regression.sh 2>&1 | tee ~/m2-regression.log
```

## 5. 通过判据

| 命令 | 判据 |
|---|---|
| `run-tests.sh` | 末行 `全部测试组通过：7/7`；逐组 `platform-safety 23/0`、`online-install 9/0`、`manifest 23/0`、`tar-safety 11/0（SKIP=0）`、`signals 15/0`、`exporter-framework 30/0`、`rollback-failures 10/0` |
| `test-signals.sh` | `signals：PASS=15 FAIL=0`；三行 `送达证据存在、目标一致（method=proc-status，target=...）` |
| `run-regression.sh` | `回归测试全部通过：4/4`；断言合计 `35 + 12 + 28 + 7 = 82` |

注意：MSYS 上 `manifest 22`、`tar-safety 10 SKIP=1`（建不了符号链接）；Linux 上两处 SKIP 应转 PASS，故 `manifest` 为 23、`tar-safety` 为 11。

## 6. 异常排查

| 现象 | 原因与处置 |
|---|---|
| 大批 `--root 非法或危险：空` | 解包位置踩了 `normalize_root` 黑名单，换到 `/opt`、`/srv`、`/data`、`/mnt` 下重跑 |
| `INT` 用例 `rc=0` 且四条红 | 该机 `set -m` 未解除 `SIGINT` 忽略；保留 `~/m2-signals.log` 反馈，改测试侧而不是产品脚本 |
| 仍出现 `SKIP` | 该机无法创建符号链接，需另找环境补跑 |
| `缺少：xxx` | 该机缺基础命令，先安装再跑 |

## 7. 本次实机结果（2026-12-27，Ubuntu 22.04.3 LTS）

- 主机/环境：`root@dell-PowerEdge-T350:/data`，`6.8.0-52-generic`，`bash 5.1.16(1)-release`，`tar (GNU tar) 1.34`
- `run-tests.sh`：`7/7` 全部通过（`manifest 23/0`、`tar-safety 11/0 SKIP=0`，与预判一致）
- `test-signals.sh`：`15/15`；`TERM`/`INT`/`HUP` 的 `method` 均为 `proc-status`，`target` 为 `309336`/`309536`/`309681`，三者 `rc=1`
- `run-regression.sh`：`4/4` 用例、`82` 条断言全 PASS
- 原始输出：`m2-run-tests.log`、`m2-signals.log`、`m2-regression.log`、`test-M2-1-T-测试结果.md`（同目录）
- 结论回写：`phase2/docs/2026.12.27.M2-1.md` §8.9；门禁 ⑥ 已满足，但**不等于 `M2-2` 授权**
