# 魅族 20（M381Q / m2381）通用 Linux 6.18.70 LTS 演进路线图

## 1. 目标与分层边界

目标是打造一颗干净、标准、通用的魅族 20（`M381Q` / `m2381` / SM8550）Linux `6.18.70` LTS 内核底座：内核本体不焊死 KSU（`CONFIG_KSU=n`），驱动装载不依赖 `/data/adb` 与 `u:r:ksu:s0`，回归 Android 标准分区形态（`boot` + `dtbo` + `vendor_boot` + `vendor_dlkm` + 干净 `init_boot`）。

全系统严格分为两层：
- **通用魅族 20 6.18 内核与驱动层**（`kernel-618/`：`ack-618-lts`、`gki-build`、`vendor_dlkm`、通用 `vendor` 6.18 兼容策略）：零 ColorOS 专有逻辑、零 KSU 硬依赖。
- **ColorOS 17 R12 ROM 适配层**（`integration-r12/`：`my_*` 挂载、`port.vibfix`、`romport-*` 服务等）：只在 ROM 侧消费通用 6.18 产物，不反向污染通用内核。

## 2. 三仓库分支拓扑

| 仓库 | 定位 | 保留稳态基线（不动） | 开发分支 |
|---|---|---|---|
| `ack-618-lts` | 魅族 20 通用 6.18 内核源码 | `cos17-r12` @ `fc9d26384`（Tag `cos17-r12-6.18.70-v1`） | `generic-6.18` @ `5b8682c5aaea`（默认 `CONFIG_KSU=n`） |
| `gki-build` | 通用 6.18 打包、SELinux 补丁、离线门禁与文档真源 | `cos17-r12` @ `976d14e01`（Tag `cos17-r12-6.18.70-v1`） | `generic-6.18`（当前） |
| `integration-r12` | ColorOS 17 R12 ROM 适配与构建（私有） | `main` @ `ee9e269`（Tag `r12-v21`） | `k618-integration`（当前，收官后合回 `main`） |

## 3. 已实证里程碑与基线清单

- **阶段 1（Part 1–5，已收官）**：`6.18.70-4k-gfc9d2638476c`，`Enforcing`，20/20 B 档 GKI 安全加固 `=y`，内置 BakaSU `v1.0.0`，`CONFIG_VIRTUALIZATION=n`；固化干净原厂 `init_boot-cos17-stock.img`（`2,039,808` B，SHA-256 `685e1d04...`）。离线成品 `kernel-618/out/meizu20-ak3-lts-6.18.70-4k-gfc9d2638476c-cos17-r12-v1.zip`（SHA-256 `59bac072...`），带原厂 `AVB0/AVBf` 的 `boot_a-6.18-avb.img`（SHA-256 `7b70a7e2...`）。
- **Part A（已完成并冷重启验收）**：
  - 原厂 5.15 `vendor_dlkm_a.img`（`30,117,888` B，SHA-256 `f9751222...`）已冷备至 `kernel-618/live-backup-v21/`，`SHA256SUMS` 6/6 校验通过；
  - 新增 `sepolicy/vendor-k618-pmic-glink.cil`（13 条双内核共存 `genfscon` 规则），经真机 `/system/bin/secilc` 合并试编通过（`SECILC_RC=0`），合入 `vendor_a.img`（SHA-256 `861464f0...`）；
  - 停用两处运行时 `pmic_glink` `chcon` 后冷重启实证：15/15 节点标签由内核创建瞬间自动贴好（5 个父目录保持 `u:object_r:sysfs:s0`），`dmesg` 与 `logcat` 中 `hal_health_default` = `0` AVC、`romport_charger` = `0` AVC，`dumpsys battery` 开机正常，`fastmod` `197/197` OK，`0 CFI`/`0 UBSAN`/`0 BUG:`。
- **Part B0/B1/B2（已完成并冷重启验收）**：完成 `gki-build` (`generic-6.18`) 与 `integration-r12` (`k618-integration`) 分支隔离；`pack-vendor-dlkm.py` 打包 197 `.ko`（省略空 `modules.blocklist`）入 `vendor_dlkm_a.img`（`82a68d98...`），原厂 `vendor.modprobe` `0.949s` 加载 `197/197`；移除 `vendor_boot` 中 `androidboot.init_rc=` 恢复原生 6.18 `fastbootd`；合入 `vendor-k618-{netlink-xperm,runtime}.cil` 修复双卡 5G IMS/短信与蓝牙 `/dev/ttyHS0 -> /dev/ttyMZH0`、`pcie_aspm` `[powersupersave]`、`panic_on_walt_bug=1162141240`；清空 `/data/adb/m2381_*` 与 `/metadata/m2381-gki61832`。
- **Part C（已完成并真机冷重启验收，2026-12-24）**：
  - `ack-618-lts` `generic-6.18` @ `5b8682c5aaea`（显式 `# CONFIG_KSU is not set`，保留 20/20 B 档加固、`nlmsg_readpriv`/`nlmsg_getneigh` 与 `# CONFIG_VIRTUALIZATION is not set`）。
  - `gki-build` `generic-6.18` @ `9f2da6f`：新增 `lts_enable_ksu`（默认 `false`）与 `package_format: partitions`（跳过 NDK/AK3 工具），新增 `scripts/{pack-partitions.sh,verify_partitions.py,wrap-boot-avb.py}`（`verify_partitions.py` 支持 `lz4` CLI 或 `liblz4.so.1` 回退）。
  - GitHub Actions Run `51547876415` 产出 `meizu20-partitions-lts-6.18.70-4k-g5b8682c5aaea-noksu.zip`（SHA-256 `f85d0b393bc05eb0b9fba3b10985b85647dd2590171fe2efb42c1766eb62c72d`），离线 5 道门禁全部通过（95 + 197 `.ko` 0 重叠、`vermagic` 100% 匹配）。
  - 本地封装：`kernel-618/out/part-images-618-noksu/` 下 `boot_a-6.18-noksu-avb.img`（`100,663,296` B，保留原厂 `AVB0@46891008`/`AVBf@100663232`，SHA-256 `0572147f...`）、`images/vendor_boot.img`（`e55315d3...`，原生无 `androidboot.init_rc=`）、`vendor_dlkm_a.img`（`18,989,056` B，197 `.ko`，UUID `811cca74-963d-52a8-98b1-e83f148eb56e`，SHA-256 `84952b8d...`）。
  - 实机 `381QYGE5223UQ`（`_a`）验收：刷入 `boot_a` + `vendor_boot_a` 后直进新内核原生 `fastbootd`（`is-userspace: yes`，26.5s），刷入 `vendor_dlkm_a` 后冷重启 **41s** 进系统；`uname -a` 为 `6.18.70-4k-g5b8682c5aaea`、`Enforcing`、`/proc/config.gz` 确认 `# CONFIG_KSU is not set` 且 6 项 B 档关键配置 `=y`、`# CONFIG_VIRTUALIZATION is not set`、`which su` = `NO_SU`、`/proc/modules` = `292`（95+197，`ksu_in_modules=0`）、`/dev/ttyHS0 -> /dev/ttyMZH0`（`0660 bluetooth:net_bt hci_attach_dev:s0`）、`CFI/UBSAN/BUG: = 0`、6 个重点域 `avc = 0`；电量 `95%` 充电正常、蓝牙 `State: ON` 且 `STATE_CONNECTED`、Wi-Fi 已连 `OpenWrt`（5765MHz）、双卡（电信+移动）`NR_SA IN_SERVICE [VOICE,SMS,VIDEO]/[DATA,MMS]` 且 `rmnet_data0`–`3` UP、NFC `mState=on`（`nqnfc_2_0_hal_service` / `time_daemon` 均为 `running`）、5 摄可用、马达反馈正常。

## 4. 已实证关键技术发现

1. **原厂 `vendor_modprobe.sh` 原生兼容 `vendor_dlkm`**：魅族 20 `/vendor/bin/vendor_modprobe.sh` 在 `on early-init` 以 `u:r:vendor_modprobe:s0` 读取 `/vendor_dlkm/lib/modules/modules.load` 与 `depmod` 索引并行加载全部 `.ko`，并设置 `vendor.all.modules.ready=1`。按标准格式打入 `vendor_dlkm_a.img` 后，Flyme 与 ColorOS 均可一字不改直接加载 6.18 驱动，不再需要第三方 `fastmod`。
2. **`loader.sh` 审计结果**：`runtime/loader.sh` 第 36–129 行绝大部分节点权限（`cnss/fs_ready`、`mz_rpmb_ctl`、`lirc0`、`aw8697_haptic`、`ndt`、`cs_press`、`meizu/motor/*`、`timed_output/vibrator/enable`、`primitive_duration`）已被 `/vendor/etc/init/hw/init.target.rc` 与 `/vendor/etc/ueventd.rc` 原生覆盖。模块迁入 `vendor_dlkm` 于 `on early-init` 加载后（早于 `on post-fs-data` / `on boot`），真正需评估保留的 6.18 特有项仅剩：
   - `/sys/module/pcie_aspm/parameters/policy`（`powersupersave`）
   - `/proc/sys/walt/panic_on_walt_bug`（`1162141240`）
   - `/sys/class/tty/ttyMZH0/dev` → `mknod /dev/ttyHS0`
   - 验证 `/dev/nq-nci` 与 `/dev/rtc0` 早加载后是否不再需要重启服务
3. **6.18 `fastbootd` 失效根因与恢复策略**：上游 `vendor_boot` 精简掉了原厂 264 个恢复/刷机模块，且在 `vendor_cmdline` 注入 `androidboot.init_rc=/metadata/m2381-gki61832/init.m2381-gki.rc`，导致 `adb reboot fastboot` 进入 `fastbootd` 时卡在 MEIZU 标志。当前刷写逻辑分区可先临时刷入 `live-backup-v21/` 的 5.15 四分区进入原厂 `fastbootd` 作为跳板；Part B1 将验证去掉 `androidboot.init_rc` 劫持后 `fastbootd` 恢复情况。

## 5. 后续分步计划与验收门禁

- **Part B1（单变量验证 `vendor_dlkm_a` + 原厂 `vendor.modprobe` + `fastbootd`）**
  - 按标准格式构建 6.18 `vendor_dlkm_a.img`（197 个 `.ko` + `modules.load` + `modules.dep`/`alias`/`softdep`），过 EROFS 元数据与跨块符号链接校验；
  - 去除 `vendor_boot` 中 `androidboot.init_rc=/metadata/...` 劫持，通过 5.15 `fastbootd` 跳板刷入 `vendor_dlkm_a.img` 与新版 `vendor_boot`；
  - 门禁：原厂 `vendor.modprobe` 加载 197/197 模块、`vendor.all.modules.ready=1`、无新增关键 AVC，并实测 `adb reboot fastboot` 是否恢复正常进入 `fastbootd`。
- **Part B2（极简 6.18 收尾项 + 彻底清除 `/data/adb/m2381_*` 与 `/metadata/m2381-gki61832`）**
  - 仅按 B1 实测结果保留必须的 6.18 特有项（零 `u:r:ksu:s0`，最小权限并经 `secilc` 校验）；
  - 清除手机端 `/data/adb/m2381_*` 与 `/metadata/m2381-gki61832`，冷重启验收全硬件正常（电量、相机、NFC、震动、Wi-Fi、流量、蓝牙、指纹/人脸）。
- **Part C（纯净 `CONFIG_KSU=n` 通用 6.18.70 内核实机验收）— 已完成（2026-12-24）**
  - 已在 `ack-618-lts` `generic-6.18`（`5b8682c5aaea`）与 `gki-build` `generic-6.18`（`9f2da6f`）完成无 KSU 构建、标准分区产物封装、离线 5 道门禁及实机冷重启验收；待用户确认日常 Root 形态（无 Root / 内置 GKI BakaSU / LKM `init_boot`）与是否进入 Part D。
- **Part D（合入 `integration-r12` `main`、统一门禁与归档）**
  - 将 `k618-integration` 的验证成果合入 `integration-r12` `main`，纳入 `manifest.json`、`build_rom.py`、`tests/verify_all.py` 与 `tools/device_audit.py`，更新文档与项目记忆。

## 6. 3 分钟无损回退手册（回到 `5.15.119 + v21`）

`kernel-618/live-backup-v21/` 保存完整 6 项冷备（`boot_a.img`、`init_boot_a.img`、`vendor_boot_a.img`、`dtbo_a.img`、`vendor_dlkm_a.img`、`ksud`）且严禁删除。回退步骤（不丢 `userdata`）：

1. 进入 Bootloader（`fastboot`），先回刷 5.15 四个启动分区：
   ```bash
   cd ~/Documents/Code/M381Q\ Root/kernel-618/live-backup-v21
   fastboot -s 381QYGE5223UQ flash dtbo_a dtbo_a.img
   fastboot -s 381QYGE5223UQ flash init_boot_a init_boot_a.img
   fastboot -s 381QYGE5223UQ flash vendor_boot_a vendor_boot_a.img
   fastboot -s 381QYGE5223UQ flash boot_a boot_a.img
   ```
2. 若 Part B1 后已刷入 6.18 `vendor_dlkm_a`，继续进入原厂 5.15 `fastbootd` 回刷逻辑分区：
   ```bash
   fastboot -s 381QYGE5223UQ reboot fastboot
   fastboot -s 381QYGE5223UQ flash vendor_dlkm_a vendor_dlkm_a.img
   fastboot -s 381QYGE5223UQ flash vendor_a ~/Documents/Code/M381Q\ Root/integration-r12/v21/vendor_a.img
   fastboot -s 381QYGE5223UQ reboot
   ```
   （若仅需保留当前兼容双内核的 `vendor_a`，可跳过 `vendor_a` 回刷；`vendor-k618-pmic-glink.cil` 与 5.15 规则完全共存。）
