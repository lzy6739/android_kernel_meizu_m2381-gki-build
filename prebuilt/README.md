# Prebuilt Inputs Provenance

Every binary kept in `prebuilt/` comes either from the open-source upstream kernel build repository (`meizu20-m2381/android_kernel_meizu_m2381-gki-build`) or directly from the device's stock Flyme `12.7.0.0A` firmware dump. No third-party port package binaries are stored here.

| File | Size (bytes) | SHA-256 | Source / Reproduction |
| --- | ---: | --- | --- |
| `dtb-lts.dtb` | 518881 | `47fb8986e6c23a356315d2c489b4b33ab4bc1268ca19228272ded745f3876820` | Upstream `meizu20-m2381/android_kernel_meizu_m2381-gki-build` commit `7564f2b68d2e8656b1ce2a156df36073c7d209ac` (`prebuilt: dtb-lts: declare 3 xHCI interrupters on dwc3@a600000`, 2026-12-09). |
| `dtbo.img` | 3661824 | `7f1a292fb6cc37f5e14d24ccad089a1883c32c7f625c84f53fe06bf95ed03044` | Upstream `meizu20-m2381/android_kernel_meizu_m2381-gki-build` commit `69ae0d3240e74d9ea5166208d9d2565f88781dd9` (`ci: build and validate LTS and Google GKI AK3 packages`, 2026-12-04). |
| `init_boot-stock.img` | 2297856 | `6e21972602954485a9b9b2327122c6c66b394094a91f0d247c34138e982df2d9` | Upstream `meizu20-m2381/android_kernel_meizu_m2381-gki-build` commit `69ae0d3240e74d9ea5166208d9d2565f88781dd9` (2026-12-04), used for upstream Flyme/GKI baseline packaging. |
| `vendor_boot-base.tar.xz` | 58468 | `f399085f689adb399bcb7d07ecbef7d2a2cf20e933f4588213480841c0c3fbe9` | Upstream `meizu20-m2381/android_kernel_meizu_m2381-gki-build` commit `4ad7580339acb38c16623c0bc999fad97a0c40ba` (`prebuilt: vendor_boot-base: declare 3 xHCI interrupters in GKI dtb`, 2026-12-09). At pack time, `scripts/pack-ak3.sh` and `scripts/pack-partitions.sh` append `templates/fstab.qcom.cos17.append` to `rd/first_stage_ramdisk/fstab.qcom` idempotently (replacing the previously duplicated `vendor_boot-cos17-base.tar.xz`). |
| `init_boot-cos17-stock.img` | 2039808 | `685e1d04c961ef9d27419fa4b2c9f7c21dca91f91f4251e60008f2d37da86cbf` | Pure `boot_img_hdr_v4` prefix (4096 B header + 497×4096 B ramdisk = 498 blocks) extracted from stock Meizu 20 Flyme `12.7.0.0A` `init_boot_a.img` (8 MiB), stripping trailing AVB metadata and zero padding. Contains no `force_debuggable` or `userdebug_plat_sepolicy.cil`. |

## Reproducing `init_boot-cos17-stock.img`

```sh
dd if=<flyme-12.7.0.0A-dump>/init_boot_a.img of=prebuilt/init_boot-cos17-stock.img bs=4096 count=498
sha256sum prebuilt/init_boot-cos17-stock.img
```

Expected SHA-256: `685e1d04c961ef9d27419fa4b2c9f7c21dca91f91f4251e60008f2d37da86cbf`.
