# android_kernel_meizu_m2381-gki-build

Build orchestration and fast parallel module loader for **Meizu 20 (M2381 / SM8550)**. GitHub Actions builds separate **ACK 6.18 LTS** and **official Google GKI** AnyKernel3 packages. The LTS kernel and all its modules are built from source. Userspace tools are built with Android NDK r30.

## Repository Layout

- `build.py`: Builds [`android_kernel_meizu_m2381-modules`](https://github.com/meizu20-m2381/android_kernel_meizu_m2381-modules) against ACK 6.18. The `fetch-gki` subcommand downloads the official GKI Image, build metadata, and signed modules from the same build.
- `gki-drivers/`: Pinned stock bugfix-only Qualcomm/Meizu device drivers, WALT, and private headers for official Google GKI builds.
- `standalone/`: Source for out-of-tree bridge modules (`dwc3`, `ufs`, `geni`, `drm_dp`, `soc_usb`, `ice`, `tmecom`, `panel_regulator`, `eusb2`, `host`).
- `fastmod/`: Native ARM64 8-thread DAG `finit_module()` loader (~710 ms for 219 modules vs ~3.8 s serial `insmod`).
- `runtime/`: Init-driven boot-time module loader and post-boot scripts (`m2381-618-loader.sh`, `m2381-payload-cleanup.sh`, `m2381-loglevel.sh`, `loader.sh`).
- `configs/modules.load`: Ordered list of 219 runtime modules.
- `prebuilt/`: Upstream GKI/LTS binaries and Flyme `12.7.0.0A` stock `init_boot` prefix (see [`prebuilt/README.md`](prebuilt/README.md) for SHA-256 and reproduction).
- `templates/`: `fstab.qcom.cos17.append` ColorOS first-stage mount/overlay rules appended to `prebuilt/vendor_boot-base.tar.xz` at pack time.

## Quick Start

Run the **ACK 6.18 LTS AK3 Package** or **Google GKI AK3 Package** workflow in GitHub Actions. To build out-of-tree modules against a local ACK 6.18 build directory, run:

   ```sh
   python3 -B build.py build-modules \
     --kernel-src /path/to/ack-6.18 \
     --kernel-out /path/to/out-gki \
     --modules-src /path/to/android_kernel_meizu_m2381-modules \
     --extra-symvers /path/to/intree-Module.symvers \
     --stage /path/to/stage \
     --clang-bin /path/to/clang/bin
   ```

## Official Google GKI images

The Google GKI workflow targets Android 17 6.18 KMI 6 and defaults to Google build `17263527` (ACK `e017c5a74dea`, Linux 6.18.39). The official Image and its 16 signed modules are copied byte for byte. BakaSU and the device modules are built from source with the official ACK revision, configuration, and toolchain recorded for that Image. The build takes Meizu device sources from `gki-drivers/` in this repository and links against the Google and device exports included in the ZIP. Both workflows compare the Kiwi and cfg80211 structure layouts and check packaged dependencies, symbol CRCs, and ZIP payload integrity before upload.

Runtime module loading, legacy cleanup, and console loglevel adjustment are triggered directly by Android `init` via `/metadata/m2381-gki61832/init.m2381-gki.rc` (in BakaSU's `u:r:ksu:s0` domain). The boot path no longer depends on `/data/adb/ksud`, `post-fs-data.d`, or `boot-completed.d`, while the AK3 installer continues to bundle and replace `/data/adb/ksud` (with backup and rollback on failure) so userspace `ksud` stays aligned with the kernel's BakaSU UAPI. Note: LTS mode has BakaSU built into `boot.img`; Google GKI mode still requires keeping the matching patched `init_boot` (with `kernelsu.ko`) so `u:r:ksu:s0` is injected before second-stage `init` starts `m2381.runtime_loader`.

For manual LKM packaging, `scripts/pack-ak3.sh --mode gki` takes `--signed-dir` from the selected Google GKI build and `--ksuinit` and `--kernelsu-ko` from the current BakaSU build. `scripts/pack-init-boot.sh` uses those inputs with `prebuilt/init_boot-stock.img` to assemble the patched v4 image during packaging.

Install either AK3 ZIP from a fully booted, rooted Android system with `/data` checkpointing enabled. LTS uses `/data/adb/m2381_kernel_6.18lts` and Google GKI uses `/data/adb/m2381_kernel_6.18gki`. The installer verifies the incoming payload and replaces only the directory for that mode after writing the images.

The boot image sets `ro.boot.m2381_kernel` and `ro.boot.m2381_payload`. `init.m2381-gki.rc` runs `/data/adb/m2381-618-loader.sh` synchronously immediately after `post-fs-data` in `on load-bpf-programs` (`exec_start m2381.runtime_loader`, after `installkey /data` and before `zygote-start`/`boot`), which selects the payload directory, verifies the manifest ID, kernel release, and file hashes, and dispatches `loader.sh` (guarded against re-entry by `.loaded-boot-id`). Check `/data/adb/m2381-loader-last.log`, `load.log` in the payload directory, or `dmesg | grep -E 'm2381-(gki|loader)'`. To roll back to a different payload, reinstall its complete matching ZIP or restore its matching runtime payload and scripts along with the partition backups.

## Upstream Sources

- Qualcomm/Meizu 6.18 bridge drivers (`standalone/{dwc3,ufs,geni,drm_dp,soc_usb,ice,tmecom,panel_regulator,eusb2,host}`): https://github.com/baizhi958216/android_kernel_meizu_m2391
- GKI device drivers & WALT (`gki-drivers/`): pinned stock bugfix-only baseline from `android_kernel_meizu_m2381-ack-6.18-lts` (`b374bce72`)
- Out-of-tree modules: https://github.com/meizu20-m2381/android_kernel_meizu_m2381-modules
- ACK 6.18-lts kernel: https://github.com/meizu20-m2381/android_kernel_meizu_m2381-ack-6.18-lts
