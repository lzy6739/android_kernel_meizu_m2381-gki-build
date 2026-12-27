# 魅族 20（M381Q / m2381）通用 Linux 6.18.70 LTS 演进路线图

## 1. 目标与分层边界

目标是打造一颗干净、标准、通用的魅族 20（`M381Q` / `m2381` / SM8550）Linux `6.18.70` LTS 内核底座：内核本体不焊死 KSU（`CONFIG_KSU=n`），驱动装载不依赖 `/data/adb` 与 `u:r:ksu:s0`，回归 Android 标准分区形态（`boot` + `dtbo` + `vendor_boot` + `vendor_dlkm` + 干净 `init_boot`）。

全系统严格分为两层：
- **通用魅族 20 6.18 内核与驱动层**（`kernel-6.18/`：`ack-618-lts`、`gki-build`、`vendor_dlkm`、通用 `vendor` 6.18 兼容策略）：零 ColorOS 专有逻辑、零 KSU 硬依赖。
- **ColorOS 17 R12 ROM 适配层**（`rom-coloros17/`：`my_*` 挂载、`port.vibfix`、`romport-*` 服务等）：只在 ROM 侧消费通用 6.18 产物，不反向污染通用内核。

## 2. 三仓库分支拓扑

| 仓库 | 定位 | 保留稳态基线（不动） | 开发分支 |
|---|---|---|---|
| `ack-618-lts` | 魅族 20 通用 6.18 内核源码 | `cos17-r12` @ `fc9d26384`（Tag `cos17-r12-6.18.70-v1`） | `generic-6.18` @ `5b8682c5aaea`（默认 `CONFIG_KSU=n`） |
| `gki-build` | 通用 6.18 打包、SELinux 补丁、离线门禁与文档真源 | `cos17-r12` @ `976d14e01`（Tag `cos17-r12-6.18.70-v1`） | `generic-6.18`（当前） |
| `rom-coloros17` | ColorOS 17 ROM 适配与构建（私有，`lzy6739/m381q-coloros17`） | `main` @ `ee9e269`（Tag `r12-v21`） | `k618-integration`（当前，收官后合回 `main`） |

## 3. 已实证里程碑与基线清单

- **阶段 1（Part 1–5，已收官）**：`6.18.70-4k-gfc9d2638476c`，`Enforcing`，20/20 B 档 GKI 安全加固 `=y`，内置 BakaSU `v1.0.0`，`CONFIG_VIRTUALIZATION=n`；固化干净原厂 `init_boot-cos17-stock.img`（`2,039,808` B，SHA-256 `685e1d04...`）。离线成品 `kernel-6.18/out/meizu20-ak3-lts-6.18.70-4k-gfc9d2638476c-cos17-r12-v1.zip`（SHA-256 `59bac072...`），带原厂 `AVB0/AVBf` 的 `boot_a-6.18-avb.img`（SHA-256 `7b70a7e2...`）。
- **Part A（已完成并冷重启验收）**：
  - 原厂 5.15 `vendor_dlkm_a.img`（`30,117,888` B，SHA-256 `f9751222...`）已冷备至 `kernel-6.18/live-backup-v21/`，`SHA256SUMS` 6/6 校验通过；
  - 新增 `sepolicy/vendor-k618-pmic-glink.cil`（13 条双内核共存 `genfscon` 规则），经真机 `/system/bin/secilc` 合并试编通过（`SECILC_RC=0`），合入 `vendor_a.img`（SHA-256 `861464f0...`）；
  - 停用两处运行时 `pmic_glink` `chcon` 后冷重启实证：15/15 节点标签由内核创建瞬间自动贴好（5 个父目录保持 `u:object_r:sysfs:s0`），`dmesg` 与 `logcat` 中 `hal_health_default` = `0` AVC、`romport_charger` = `0` AVC，`dumpsys battery` 开机正常，`fastmod` `197/197` OK，`0 CFI`/`0 UBSAN`/`0 BUG:`。
- **Part A+（`netlink_xperm` 修复，已实机验证）**：
  - 根因：Android 17 `plat_sepolicy.cil` 开启 `(policycap netlink_xperm)`，在 5.15 下不生效，换上 6.18 后拦截 Android 13 原厂 `vendor_netmgrd` / `vendor_dlsc`，导致无 `rmnet_data*` 网卡、双卡 IMS 未注册、电信收不到短信。
  - 修复：新增 `sepolicy/vendor-k618-netlink-xperm.cil` 合入 `vendor_a.img`（`gki-build` @ `4dcff96` / `rom-coloros17` @ `d679694`）；冷重启实证 `rmnet_data0`–`3` 全部 `UP`、双卡 `NR_SA` `IN_SERVICE` + `isImsRegistered=true`，`vendor_netmgrd` / `vendor_dlsc` `nlmsg` 清零，收发短信恢复。
- **Part B0（已完成）**：建立 `gki-build` (`generic-6.18`) 与 `rom-coloros17` (`k618-integration`) 分支隔离，资产归位至 `gki-build/{sepolicy,scripts,docs}`。
- **Part B1（已完成并冷重启验收）**：
  - 新增通用 `scripts/pack-vendor-dlkm.py`（`gki-build` @ `ff0d5b0`），构建 6.18 `vendor_dlkm_a.img`（`18,993,152` B，SHA-256 `82a68d98...`，209 条目，含 197 个 `.ko` 与 `depmod` 索引，省略空 `modules.blocklist` 避开原厂 `vendor_modprobe.sh` `grep` 退出卡死）。
  - 去掉 `vendor_boot` 中的 `androidboot.init_rc=/metadata/m2381-gki61832/init.m2381-gki.rc`，原厂 `/vendor/bin/vendor_modprobe.sh`（`u:r:vendor_modprobe:s0`）仅 `0.949s` 独立加载 `197/197` 个模块（`qca_cld3_kiwi_v2.ko` 对应内核模块名 `kiwi_v2`），`vendor.all.modules.ready=1`，`vendor_modprobe` `0` AVC；`nqnfc_2_0_hal_service` 与 `time_daemon` 原生 `running` 无需重启，**6.18 原生 `fastbootd` 完全恢复**（`is-userspace: yes`）。
- **Part B2（已完成并冷重启验收）**：
  - 新增 `sepolicy/vendor-k618-runtime.cil`（`hal_bluetooth_default` `hci_attach_dev_33_0` `lnk_file`、`vendor_k618_pcie_aspm_sysfs` 窄类型、`vendor_init_33_0` `proc_33_0` `open/getattr`），并在 `vendor-k618-netlink-xperm.cil` 追加 `hal_tetheroffload_default` `allowx`；三份 CIL 真机 `secilc` `RC=0`。
  - 在 `vendor` 原生配置文件合入零脚本 6.18 兼容项：`vendor_file_contexts` 与 `ueventd.rc` 补 `/dev/ttyMZH0`，`init.qcom.rc` 补 `symlink /dev/ttyMZH0 /dev/ttyHS0`、`write /sys/module/pcie_aspm/parameters/policy powersupersave`、`write /proc/sys/walt/panic_on_walt_bug 1162141240`；刷入 `vendor_a.img`（SHA-256 `c3f0515a90e3dc49b6594f65246ba02700b00f3018b4fe8bb358de70e7ff5acc`）并清空手机端 `/data/adb/m2381_*` 与 `/metadata/m2381-gki61832`（`ALL_LEGACY_GONE`）。
  - 冷重启（`30s` 开机，零 KSU 驱动加载器依赖）：`197/197` 加载、蓝牙开机自启 `State: ON`（`bt hci_attach_dev avc: 0`）、`pcie_aspm: [powersupersave]`、`panic_on_walt_bug: 1162141240`、`CFI/UBSAN/BUG: = 0`。
- **Part C（已完成并真机冷重启验收，2026-12-24）**：
  - `ack-618-lts` `generic-6.18` @ `5b8682c5aaea`（显式 `# CONFIG_KSU is not set`，保留 20/20 B 档加固、`nlmsg_readpriv`/`nlmsg_getneigh` 与 `# CONFIG_VIRTUALIZATION is not set`）。
  - `gki-build` `generic-6.18` @ `9f2da6f`：新增 `lts_enable_ksu`（默认 `false`）与 `package_format: partitions`（跳过 NDK/AK3 工具），新增 `scripts/{pack-partitions.sh,verify_partitions.py,wrap-boot-avb.py}`（`verify_partitions.py` 支持 `lz4` CLI 或 `liblz4.so.1` 回退）。
  - GitHub Actions Run `51547876415` 产出 `meizu20-partitions-lts-6.18.70-4k-g5b8682c5aaea-noksu.zip`（SHA-256 `f85d0b393bc05eb0b9fba3b10985b85647dd2590171fe2efb42c1766eb62c72d`），离线 5 道门禁全部通过（95 + 197 `.ko` 0 重叠、`vermagic` 100% 匹配）。
  - 本地封装：`kernel-6.18/out/part-images-618-noksu/` 下 `boot_a-6.18-noksu-avb.img`（`100,663,296` B，保留原厂 `AVB0@46891008`/`AVBf@100663232`，SHA-256 `0572147f...`）、`images/vendor_boot.img`（`e55315d3...`，原生无 `androidboot.init_rc=`）、`vendor_dlkm_a.img`（`18,989,056` B，197 `.ko`，UUID `811cca74-963d-52a8-98b1-e83f148eb56e`，SHA-256 `84952b8d...`）。
  - 实机 `381QYGE5223UQ`（`_a`）验收：刷入 `boot_a` + `vendor_boot_a` 后直进新内核原生 `fastbootd`（`is-userspace: yes`，26.5s），刷入 `vendor_dlkm_a` 后冷重启 **41s** 进系统；`uname -a` 为 `6.18.70-4k-g5b8682c5aaea`、`Enforcing`、`/proc/config.gz` 确认 `# CONFIG_KSU is not set` 且 6 项 B 档关键配置 `=y`、`# CONFIG_VIRTUALIZATION is not set`、`which su` = `NO_SU`、`/proc/modules` = `292`（95+197，`ksu_in_modules=0`）、`/dev/ttyHS0 -> /dev/ttyMZH0`（`0660 bluetooth:net_bt hci_attach_dev:s0`）、`CFI/UBSAN/BUG: = 0`、6 个重点域 `avc = 0`；电量 `95%` 充电正常、蓝牙 `State: ON` 且 `STATE_CONNECTED`、Wi-Fi 已连 `OpenWrt`（5765MHz）、双卡（电信+移动）`NR_SA IN_SERVICE [VOICE,SMS,VIDEO]/[DATA,MMS]` 且 `rmnet_data0`–`3` UP、NFC `mState=on`（`nqnfc_2_0_hal_service` / `time_daemon` 均为 `running`）、5 摄可用、马达反馈正常。
- **Part C+（LKM 侧挂 Root 体系与独立快编流水线，2026-12-24）**：
  - **独立快编原理**：`m2381_lts.config` 未开启 `CONFIG_MODVERSIONS`，且缺少 `vmlinux` 时 `Makefile.modfinal` 会跳过模块 BTF；因此只需执行 `modules_prepare` + `security/selinux/avc.o`（官方 `tiann/KernelSU` 另需 `headers_install` 以编入 `preinit/runner.elf`），即可在 **2–3 分钟** 内编出与 `6.18.70-4k-g5b8682c5aaea` 精确匹配 `vermagic` 的 `kernelsu.ko`，无需重跑约 70 分钟的整包 LTS 内核编译（注：此前整包编译 Run `51565206382` 在第 17 步满负载运行 `52m30s` 后因 GitHub 托管 runner 虚拟机失联被平台中止）。
  - **BakaSU LKM（实机验收通过）**：`.github/scripts/build-lts-bakasu-lkm.sh` + `target: lts-lkm`（`gki-build` @ `94384b3`，CI Run `51574822114`，`3m4s`）；产物 `kernel-6.18/out/bakasu-lkm-618/`（`init_boot-lkm.img` `2,572,288 B` SHA-256 `05292380...`、`kernelsu.ko` `453,528 B` `46598b46...`、`ksud 1.0.0 uapi 7` `9a7d4429...`、`ksuinit` `c8174814...`）；5 道离线门禁全过；经原生 6.18 `fastbootd` 单刷 `init_boot_a`，冷重启 `36s` 进系统：`Enforcing`、`proc_modules=293`（`kernelsu` Live）、`su` 与 `adb_root`（feature `Value: 1`）均可用、零 `CFI/UBSAN/BUG:/Oops`。
  - **官方 `tiann/KernelSU v3.3.2` LKM（离线验收通过，未刷机留存）**：`.github/scripts/build-lts-kernelsu-lkm.sh` + `target: lts-ksu-lkm`（`gki-build` @ `0a2b094`，CI Run `51582517431`，`2m18s`，`v3.3.2 @ fdd2012b...`）；产物 `kernel-6.18/out/kernelsu-lkm-618/`（`init_boot-ksu-lkm.img` `2,551,808 B` SHA-256 `71d739a1...`、`kernelsu.ko` `399,840 B` `7cc567a0...`、`KSU_VERSION=32767` 含 `preinit/runner.elf`、`ksud` `6f8bea8e...`、`ksuinit` `3136bb33...`）；5 道离线门禁全过，配对官方 `KernelSU_v3.3.2` 管理器（`me.weishu.kernelsu`）。
  - **无损三向切换**：仅通过 `fastbootd` 单刷 `init_boot_a` 即可在「无 Root 原厂 `prebuilt/init_boot-cos17-stock.img`」↔「BakaSU LKM `bakasu-lkm-618/init_boot-lkm.img`」↔「官方 KernelSU LKM `kernelsu-lkm-618/init_boot-ksu-lkm.img`」间切换，无需改动 `boot_a`/`vendor_boot_a`/`vendor_dlkm_a`。
- **OPPO HANS 墓碑独立 LKM（D6，2026-12-25，ColorOS 可选外部模块，不进通用 197 模块基线）**：
  - 源码位于 `standalone/oplus_hans/`（源自 `OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_sm8850` 分支 `oneplus/sm8850_b_16.0.0_oneplus_15` 的 `vendor/oplus/kernel/hans/`，已按 Linux 6.18.70 适配 `binder_procs` 判空、`android_oem_data1` 置空、`is_belong_cpugrp()`、`genl_family` 与 `copy_from_user_nofault`）。
  - 新增 `.github/scripts/build-lts-hans-lkm.sh` 与独立快编 `target: lts-hans-lkm`（CI Run `51745856081`，`2m10s`）；产出 `kernel-6.18/out/hans-lkm-618/oplus_hans.ko`（`40,888 B`，SHA-256 `6f48a4657c6ad05109e7ac7cf5b575a8e5e85def26ea3fb27e37cd80d6e3706e`，48/48 未定义导入符号经真机 `/proc/kallsyms` 实证零缺失）。
  - `scripts/pack-vendor-dlkm.py` 新增可选 `--extra-ko` 参数（含 `vermagic` 校验），打包产出 `vendor_dlkm_a-hans.img`（`19,005,440 B`，SHA-256 `41867649c21fdc3ad006f5562604e5951342c89f6489ddf279e2737c1ba9c596`，198 `.ko`，UUID `811cca74-963d-52a8-98b1-e83f148eb56e`）。
  - 实机 `381QYGE5223UQ` 验收：`early-init`（`2.003s`）由原厂 `vendor.modprobe` 自动加载、`proc_modules=294`、`0 CFI/UBSAN/BUG/Oops`、`0 hans/vendor_modprobe AVC`；运行 `3h19m` 推送长连接（`heytap.mcs`/`gms`/微信/QQ）与 TCP 来包唤醒闭环稳定。原无 HANS 版 `84952b8d...` 仍留存于 `kernel-6.18/out/part-images-618-noksu/vendor_dlkm_a.img` 供随时回退。

## 4. 已实证关键技术发现

1. **原厂 `vendor_modprobe.sh` 原生兼容 `vendor_dlkm`**：魅族 20 `/vendor/bin/vendor_modprobe.sh` 在 `on early-init` 以 `u:r:vendor_modprobe:s0` 读取 `/vendor_dlkm/lib/modules/modules.load` 与 `depmod` 索引并行加载全部 `.ko`，并设置 `vendor.all.modules.ready=1`。按标准格式打入 `vendor_dlkm_a.img` 后，Flyme 与 ColorOS 均可一字不改直接加载 6.18 驱动，不再需要第三方 `fastmod`。
2. **`loader.sh` 审计结果**：`runtime/loader.sh` 第 36–129 行绝大部分节点权限（`cnss/fs_ready`、`mz_rpmb_ctl`、`lirc0`、`aw8697_haptic`、`ndt`、`cs_press`、`meizu/motor/*`、`timed_output/vibrator/enable`、`primitive_duration`）已被 `/vendor/etc/init/hw/init.target.rc` 与 `/vendor/etc/ueventd.rc` 原生覆盖。模块迁入 `vendor_dlkm` 于 `on early-init` 加载后（早于 `on post-fs-data` / `on boot`），真正需评估保留的 6.18 特有项仅剩：
   - `/sys/module/pcie_aspm/parameters/policy`（`powersupersave`）
   - `/proc/sys/walt/panic_on_walt_bug`（`1162141240`）
   - `/sys/class/tty/ttyMZH0/dev` → `mknod /dev/ttyHS0`
   - 验证 `/dev/nq-nci` 与 `/dev/rtc0` 早加载后是否不再需要重启服务
3. **6.18 `fastbootd` 失效根因与已恢复状态**：此前上游 `vendor_boot` 精简掉了原厂 264 个恢复/刷机模块，且在 `vendor_cmdline` 注入 `androidboot.init_rc=/metadata/m2381-gki61832/init.m2381-gki.rc`，导致 `adb reboot fastboot` 卡在 MEIZU 标志。已在 Part B1/C 中移除 `androidboot.init_rc=` 并恢复原生 6.18 `fastbootd`（`is-userspace: yes`），后续刷写逻辑分区与 `init_boot_a` 均不再需要 5.15 跳板。
4. **已知非阻塞尾项**：
   - `hal_tetheroffload_default`（`ipacm`）在 `nl-msgtype=18/22` 仍记录少量拒绝（`allowx` 已写入 `vendor_sepolicy.cil` 第 11234 行，待 Part D 排查是否为 `nlmsg_readpriv` / `xperm` 细节），不影响短信/通话/Wi-Fi/5G/蓝牙。
   - `oplus_dump_netcfg`（ColorOS 专有诊断进程）仍记录少量 `nlmsg` 拒绝，属非阻塞诊断项，留待 Part D 按需评估。
5. **暂缓观察的 6.18.70 偶发问题与复现抓证清单（2026-12-24）**：
   - **① `adb reboot bootloader` 偶发未进 ABL fastboot、直进 Android**：`19:30:49` 与 `19:47:35` 两次均在 13–14s 内直接枚举 `2a45:0c01`（Android ADB）而未出现 `18d1:d00d`，但 `ro.boot.bootreason` 仍记为 `bootloader`；随后 `20:01~20:03` 连续 `3/3` 次在 7–8s 内正常进入原生 ABL fastboot（`is-userspace: no`、`current-slot: a`）。已观察到 `/dev/block/by-name/misc` 偏移 0 持续残留 `bootonce-bootloader`、`spmi_sdam1/cells/restart@48,1` 开机后读数为 `0x00`、`/sys/fs/pstore/` 为空、`soc:mz_rstinfo` 无 6.18 驱动，且 6.18 `qcom-reboot-reason.ko` 缺少 5.15 魅族 `mz_reasons` 扩展表与 `panic_notifier_list`（根因未证实）。下次复现时抢在 `oplusHmbirdBpfManager` 刷满 `dmesg` 前采集 `/sys/fs/pstore/`、`dmesg | grep -iE 'pon|reboot|sdam|psci|restart|nvmem'`、`misc` 前 128B、`spmi_sdam1/cells/restart@48,1`、`rstinfo` 偏移 `8192` 与宿主机 `journalctl -k`，并补做 `adb reboot` 与 `adb reboot fastboot -> fastboot reboot bootloader` 对照；刷机兜底入口为 `adb -s 381QYGE5223UQ reboot fastboot`。
   - **② 息屏双击音量键进相机偶发 D-state 内核死锁**：切到 `6.18.70` 后发生过一次，强制重启后未再复现。重启前（纯 `mksh` 内建命令）捕获 `loadavg=75.30`、`84` 个 D 状态线程、`0` 个 R 状态自旋线程、`PSI_IO full avg10=98.61`、`dm-16` 81 在途 I/O 而 `sda` 为 0，多子系统同步停摆且 2s 内关键 IRQ 均 0 增长（代码路径疑汇聚于 `icc_set_bw()` → `bcm-voter.c` → `rpmh-rsc.c`，未抓栈前不作为定论）。下次复现时**先不要重启**，直接通过 root shell（`su`/`adb_root`）用纯内建命令导出所有 D 状态线程的 `/proc/<pid>/task/<tid>/stack` 并执行 `echo w > /proc/sysrq-trigger` + 读取 `dmesg`。

## 5. 后续分步计划与验收门禁

- **Part B1（单变量验证 `vendor_dlkm_a` + 原厂 `vendor.modprobe` + `fastbootd`）— 已完成**
- **Part B2（极简 6.18 收尾项 + 清除 `/data/adb/m2381_*` 与 `/metadata/m2381-gki61832`）— 已完成**
- **Part C（纯净 `CONFIG_KSU=n` 通用 6.18.70 内核实机验收）— 已完成（2026-12-24）**
  - 已在 `ack-618-lts` `generic-6.18`（`5b8682c5aaea`）与 `gki-build` `generic-6.18`（`9f2da6f`）完成无 KSU 构建、标准分区产物封装、离线 5 道门禁及实机冷重启验收。
- **Part C+（LKM 侧挂 Root 流水线：BakaSU + 官方 KernelSU v3.3.2）— 已完成（2026-12-24）**
  - 已落地 `target: lts-lkm`（BakaSU LKM，实机验收通过）与 `target: lts-ksu-lkm`（官方 `tiann/KernelSU v3.3.2` LKM，离线验收通过、未刷机留存）。
- **Part D（边界收口与分支合并，已完成 2026-12-28）**
  - ColorOS 专有 `vendor` SELinux 策略（`oiface_33_0` K3 与 `vendor-k618-d8-gameopt.cil`）已迁出至 `rom-coloros17/c86/{polish/vendor_coloros_oiface.cil,gameopt/vendor_d8_gameopt.cil}`，`gki-build/sepolicy/` 恢复为纯魅族 20 通用 6.18 硬件策略。
  - `standalone/oplus_hans/` 与 `standalone/oplus_gameopt/` 作为 ColorOS 可选外部 LKM 保留在此共用 CI 交叉编译，不进入通用 197 模块基线。
  - `gki-build` 的 `generic-6.18` 已合并至 `main` 并清理远端重复分支 `origin/generic-618`；`rom-coloros17` 已完成单次声明式 C.86 收敛并合并晋升 `main`（R12 保留 Tag `r12-v21`）。非阻塞 `hal_tetheroffload_default` / `oplus_dump_netcfg` `nlmsg` 尾项留作日常观察。详细手册见 `rom-coloros17/docs/`。

## 6. 3 分钟无损回退手册（回到 `5.15.119 + v21`）

`kernel-6.18/live-backup-v21/` 保存完整 6 项冷备（`boot_a.img`、`init_boot_a.img`、`vendor_boot_a.img`、`dtbo_a.img`、`vendor_dlkm_a.img`、`ksud`）且严禁删除。回退步骤（不丢 `userdata`）：

1. 进入 Bootloader（`fastboot`），先回刷 5.15 四个启动分区：
   ```bash
   cd ~/Documents/Code/M381Q\ Root/kernel-6.18/live-backup-v21
   fastboot -s 381QYGE5223UQ flash dtbo_a dtbo_a.img
   fastboot -s 381QYGE5223UQ flash init_boot_a init_boot_a.img
   fastboot -s 381QYGE5223UQ flash vendor_boot_a vendor_boot_a.img
   fastboot -s 381QYGE5223UQ flash boot_a boot_a.img
   ```
2. 若 Part B1 后已刷入 6.18 `vendor_dlkm_a`，继续进入原厂 5.15 `fastbootd` 回刷逻辑分区：
   ```bash
   fastboot -s 381QYGE5223UQ reboot fastboot
   fastboot -s 381QYGE5223UQ flash vendor_dlkm_a vendor_dlkm_a.img
   fastboot -s 381QYGE5223UQ flash vendor_a ~/Documents/Code/M381Q\ Root/rom-coloros17/v21/vendor_a.img
   fastboot -s 381QYGE5223UQ reboot
   ```
   （若仅需保留当前兼容双内核的 `vendor_a`，可跳过 `vendor_a` 回刷；`vendor-k618-pmic-glink.cil` 与 5.15 规则完全共存。）
