# 魅族 20（M381Q / m2381）通用 Linux 6.18.70 LTS 演进路线图

## 1. 目标与分层边界

目标是打造一颗干净、标准、通用的魅族 20（`M381Q` / `m2381` / SM8550）Linux `6.18.70` LTS 内核底座：内核本体不焊死 KSU（`CONFIG_KSU=n`），驱动装载不依赖 `/data/adb` 与 `u:r:ksu:s0`，回归 Android 标准分区形态（`boot` + `dtbo` + `vendor_boot` + `vendor_dlkm` + 干净 `init_boot`）。

全系统严格分为两层：
- **通用魅族 20 6.18 内核与驱动层**（`kernel-618/`：`ack-618-lts`、`gki-build`、`vendor_dlkm`、通用 `vendor` 6.18 兼容策略）：零 ColorOS 专有逻辑、零 KSU 硬依赖。
- **ColorOS 17 R12 ROM 适配层**（`integration-r12/`：`my_*` 挂载、`port.vibfix`、`romport-*` 服务等）：只在 ROM 侧消费通用 6.18 产物，不反向污染通用内核。

## 2. 三仓库分支拓扑

| 仓库 | 定位 | 保留稳态基线（不动） | 开发分支 |
|---|---|---|---|
| `ack-618-lts` | 魅族 20 通用 6.18 内核源码 | `cos17-r12` @ `fc9d26384`（Tag `cos17-r12-6.18.70-v1`） | `generic-618`（Part C 启用，承载 `CONFIG_KSU=n` 纯净配置） |
| `gki-build` | 通用 6.18 打包、SELinux 补丁、离线门禁与文档真源 | `cos17-r12` @ `976d14e01`（Tag `cos17-r12-6.18.70-v1`） | `generic-618`（当前） |
| `integration-r12` | ColorOS 17 R12 ROM 适配与构建（私有） | `main` @ `ee9e269`（Tag `r12-v21`） | `k618-integration`（当前，收官后合回 `main`） |

## 3. 已实证里程碑与基线清单

- **阶段 1（Part 1–5，已收官）**：`6.18.70-4k-gfc9d2638476c`，`Enforcing`，20/20 B 档 GKI 安全加固 `=y`，内置 BakaSU `v1.0.0`，`CONFIG_VIRTUALIZATION=n`；固化干净原厂 `init_boot-cos17-stock.img`（`2,039,808` B，SHA-256 `685e1d04...`）。离线成品 `kernel-618/out/meizu20-ak3-lts-6.18.70-4k-gfc9d2638476c-cos17-r12-v1.zip`（SHA-256 `59bac072...`），带原厂 `AVB0/AVBf` 的 `boot_a-6.18-avb.img`（SHA-256 `7b70a7e2...`）。
- **Part A（已完成并冷重启验收）**：
  - 原厂 5.15 `vendor_dlkm_a.img`（`30,117,888` B，SHA-256 `f9751222...`）已冷备至 `kernel-618/live-backup-v21/`，`SHA256SUMS` 6/6 校验通过；
  - 新增 `sepolicy/vendor-k618-pmic-glink.cil`（13 条双内核共存 `genfscon` 规则），经真机 `secilc` 试编通过（`SECILC_RC=0`），零运行时 `chcon` 下 15/15 节点标签准确、`hal_health_default` 与 `romport_charger` 双 `0` AVC。
- **Part A+（`netlink_xperm` 修复，已实机验证）**：
  - 根因：Android 17 `plat_sepolicy.cil` 开启 `(policycap netlink_xperm)`，在 5.15 下不生效，换上 6.18 后拦截 Android 13 原厂 `vendor_netmgrd` / `vendor_dlsc`，导致无 `rmnet_data*` 网卡、双卡 IMS 未注册、电信收不到短信。
  - 修复：新增 `sepolicy/vendor-k618-netlink-xperm.cil` 合入 `vendor_a.img`（已推 `gki-build` @ `4dcff96` / `integration-r12` @ `d679694`）；冷重启实证 `rmnet_data0`–`3` 全部 `UP`、双卡 `NR_SA` `IN_SERVICE` + `isImsRegistered=true`，`vendor_netmgrd` / `vendor_dlsc` `nlmsg` 清零，用户已确认收发短信恢复。
- **Part B0（已完成）**：建立 `gki-build` (`generic-618`) 与 `integration-r12` (`k618-integration`) 分支隔离，资产归位至 `gki-build/{sepolicy,scripts,docs}`。
- **Part B1（已完成并冷重启验收）**：
  - 新增通用 `scripts/pack-vendor-dlkm.py`（已推 `gki-build` @ `ff0d5b0`），构建 6.18 `vendor_dlkm_a.img`（`18,993,152` B，SHA-256 `82a68d98...`，209 条目，含 197 个 `.ko` 与 `depmod` 索引，省略空 `modules.blocklist` 避开原厂 `vendor_modprobe.sh` `grep` 退出卡死）。
  - 去掉 `vendor_boot` 中的 `androidboot.init_rc=/metadata/m2381-gki61832/init.m2381-gki.rc`，生成 `vendor_boot-no-initrc.img`。
  - 原厂 `/vendor/bin/vendor_modprobe.sh`（`u:r:vendor_modprobe:s0`）仅 `0.949s` 独立加载 **`197/197`** 个模块（`qca_cld3_kiwi_v2.ko` 对应内核模块名 `kiwi_v2`），`vendor.all.modules.ready=1`，`vendor_modprobe` `0` AVC；`nqnfc_2_0_hal_service` 与 `time_daemon` 原生 `running` 无需重启。
  - **6.18 原生 `fastbootd` 已完全恢复**（`is-userspace: yes`，后续刷逻辑分区不再需要 5.15 跳板）。
- **Part B2（已完成并冷重启验收）**：
  - 新增 `sepolicy/vendor-k618-runtime.cil`（`hal_bluetooth_default` `hci_attach_dev_33_0` `lnk_file`、`vendor_k618_pcie_aspm_sysfs` 窄类型、`vendor_init_33_0` `proc_33_0` `open/getattr`），并在 `vendor-k618-netlink-xperm.cil` 追加 `hal_tetheroffload_default` `allowx`；三份 CIL 真机 `secilc` `RC=0`。
  - 在 `vendor` 原生配置文件合入零脚本 6.18 兼容项：`vendor_file_contexts` 与 `ueventd.rc` 补 `/dev/ttyMZH0`，`init.qcom.rc` 补 `symlink /dev/ttyMZH0 /dev/ttyHS0`、`write /sys/module/pcie_aspm/parameters/policy powersupersave`、`write /proc/sys/walt/panic_on_walt_bug 1162141240`；构建并直接通过 6.18 原生 `fastbootd` 刷入 `vendor_a.img`（SHA-256 `c3f0515a90e3dc49b6594f65246ba02700b00f3018b4fe8bb358de70e7ff5acc`）。
  - 彻底清除手机端 `/data/adb/m2381_*` 与 `/metadata/m2381-gki61832`（`ALL_LEGACY_GONE`）。
  - 冷重启（`30s` 开机，零 KSU 驱动加载器依赖）：`MODULES_LOADED=197/197`、`/dev/ttyHS0 -> /dev/ttyMZH0`（`0660 bluetooth:net_bt hci_attach_dev:s0`）、蓝牙开机自启 `State: ON`（`bt hci_attach_dev avc: 0`）、`pcie_aspm: [powersupersave]`、`panic_on_walt_bug: 1162141240`、`vendor_modprobe`/`hal_health_default`/`romport_charger`/`vendor_netmgrd` 均 `0` AVC、`CFI`/`UBSAN`/`BUG:` 均 `0`、电量/Wi-Fi/双卡 5G IMS/`port.vibfix`/7 个 Root 模块/`zygisk_maps=0` 全部正常。

## 4. 已知非阻塞尾项

- `hal_tetheroffload_default`（`ipacm`）在 `nl-msgtype=18/22` 仍记录少量拒绝（`allowx` 已写入 `vendor_sepolicy.cil` 第 11234 行，待 Part D 排查是否为 `nlmsg_readpriv` / `xperm` 细节），不影响短信/通话/Wi-Fi/5G/蓝牙。
- `oplus_dump_netcfg`（ColorOS 专有诊断进程）仍记录少量 `nlmsg` 拒绝，属非阻塞诊断项，留待 Part D 按需评估。

## 5. 后续阶段

- **Part C（纯净 `CONFIG_KSU=n` 通用 6.18.70 内核实机验收）**
  - 在 `ack-618-lts` 切出 `generic-6.18` 分支，增加 `CONFIG_KSU=n` 配置片段（并在 `gki-build` 支持无 KSU 打包）经 GitHub Actions 构建；
  - 上机实测**零 KSU** 条件下的完整冷启动、`fastbootd` 与全硬件可用性；
  - 完成后用户即可通过更换 `boot.img` / `init_boot.img` 在「无 Root 纯净 6.18」「GKI 内置 KSU」「匹配 KMI 的 LKM 模式」之间自由切换。
- **Part D（合入 `integration-r12` `main`、统一门禁与归档）**
  - 将 `k618-integration` 合入 `integration-r12` `main`，纳入 `manifest.json`、`build_rom.py`、`tests/verify_all.py` 与 `tools/device_audit.py`，更新文档与项目记忆。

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
2. 进入原厂 5.15 `fastbootd` 回刷逻辑分区：
   ```bash
   fastboot -s 381QYGE5223UQ reboot fastboot
   fastboot -s 381QYGE5223UQ flash vendor_dlkm_a vendor_dlkm_a.img
   fastboot -s 381QYGE5223UQ flash vendor_a ~/Documents/Code/M381Q\ Root/integration-r12/v21/vendor_a.img
   fastboot -s 381QYGE5223UQ reboot
   ```
   （当前 `vendor_a` 兼容 5.15/6.18 双内核，亦可按需保留或回刷原 `v21/vendor_a.img`。）
