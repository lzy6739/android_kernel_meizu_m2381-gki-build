#!/usr/bin/env bash
# Package clean standard Meizu 20 (M2381) Linux 6.18 partition images + vendor_dlkm module tarball.
# Zero KSU / zero fastmod / zero loader.sh / zero AnyKernel3 / zero androidboot.init_rc hijack.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

KERNEL_IMAGE=""
KERNEL_RELEASE=""
INTREE_STAGE=""
OUTTREE_STAGE=""
OUT_ZIP=""
WORK_DIR=""
ENABLE_ETE=false
KSU_LABEL="noksu"

usage() {
  cat <<USAGE
Usage: $0 \
  --kernel-image <path/to/Image> \
  --kernel-release <release-string> \
  --intree-stage <dir-with-intree-ko> \
  --outtree-stage <dir-with-outtree-ko> \
  --out-zip <output.zip> \
  [--work-dir <tmp-work-dir>] \
  [--enable-ete] \
  [--ksu-label noksu|ksu]
USAGE
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --kernel-image)   KERNEL_IMAGE="$2"; shift 2 ;;
    --kernel-release) KERNEL_RELEASE="$2"; shift 2 ;;
    --intree-stage)   INTREE_STAGE="$2"; shift 2 ;;
    --outtree-stage)  OUTTREE_STAGE="$2"; shift 2 ;;
    --out-zip)        OUT_ZIP="$2"; shift 2 ;;
    --work-dir)       WORK_DIR="$2"; shift 2 ;;
    --enable-ete)     ENABLE_ETE=true; shift ;;
    --ksu-label)      KSU_LABEL="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; usage ;;
  esac
done

for v in KERNEL_IMAGE KERNEL_RELEASE INTREE_STAGE OUTTREE_STAGE OUT_ZIP; do
  if [ -z "${!v}" ]; then
    echo "Missing required argument for $v" >&2
    usage
  fi
done

case "$KSU_LABEL" in
  noksu|ksu) ;;
  *) echo "Invalid --ksu-label: $KSU_LABEL (expected noksu or ksu)" >&2; exit 1 ;;
esac

if [ -z "$WORK_DIR" ]; then
  WORK_DIR="$(mktemp -d /tmp/m2381-part.XXXXXX)"
  trap 'rm -rf "$WORK_DIR"' EXIT
else
  rm -rf "$WORK_DIR"
  mkdir -p "$WORK_DIR"
fi

echo "==> [1/5] Indexing freshly built .ko modules (mode=lts, ksu=$KSU_LABEL)"
declare -A MODULE_PATH=() MODULE_SOURCE=()

index_modules() {
  local dir="$1" source="$2" file name
  shift 2
  [ -d "$dir" ] || return 0
  find "$dir" "$@" -type f -name '*.ko' -print0 > "$WORK_DIR/module-paths"
  while IFS= read -r -d '' file; do
    name=${file##*/}
    if [[ -n "${MODULE_PATH[$name]+set}" ]]; then
      case "${MODULE_SOURCE[$name]}:$source:$name" in
        intree:outtree:hci_uart.ko|intree:outtree:btsdio.ko|intree:outtree:btbcm.ko|\
        intree:outtree:btqca.ko|intree:outtree:coresight.ko|intree:outtree:bluetooth.ko|\
        intree:outtree:rfcomm.ko|intree:outtree:hidp.ko|intree:outtree:rfkill.ko)
          echo "    $name: selecting out-of-tree module over in-tree copy"
          ;;
        *)
          printf 'ERROR: multiple providers for %s: %s and %s\n' "$name" "${MODULE_PATH[$name]}" "$file" >&2
          return 1
          ;;
      esac
    fi
    MODULE_PATH[$name]="$file"
    MODULE_SOURCE[$name]="$source"
  done < "$WORK_DIR/module-paths"
}

index_modules "$INTREE_STAGE" intree
index_modules "$OUTTREE_STAGE" outtree
rm -f "$WORK_DIR/module-paths"
echo "    indexed .ko count: ${#MODULE_PATH[@]}"

# Built-in (=y in m2381_lts.config) modules skipped in lts mode
SKIP_LTS_BUILTIN="cmd-db.ko qcom_rpmh.ko bwmon.ko dcvs_fp.ko memlat.ko msm_lmh_dcvs.ko msm_performance.ko qcom-cpufreq-hw.ko qcom-dcvs.ko qcom-pmu-lib.ko qcom_llcc_pmu.ko qcom_lpm.ko sched-walt.ko thermal_pause.ko zram.ko zsmalloc.ko qcom-scm.ko qcom_scm.ko arm_smmu.ko sync_fence.ko tmecom-intf.ko tmecom_intf.ko qcom_ice.ko i2c-qcom-geni.ko spi-geni-qcom.ko"
# Superseded module names in old manifests
SKIP_SUPERSEDED="qcom-rpmh-regulator.ko qcom-spmi-adc5.ko qcom_eud.ko qcom_glink_rpm.ko"

is_skipped_mod() {
  local name="$1"
  case " $SKIP_SUPERSEDED $SKIP_LTS_BUILTIN " in
    *" $name "*) return 0 ;;
  esac
  return 1
}

stage_ko_and_filter_list() {
  local target_dir="$1"
  local src_list="$2"
  local dst_list="$3"
  local placed=0
  local skipped=0
  local missing=0
  : > "$dst_list"
  while IFS= read -r line || [ -n "$line" ]; do
    local s="${line%%#*}"
    s="$(echo "$s" | tr -d '[:space:]')"
    [ -n "$s" ] || continue
    local bname="${s##*/}"
    if [[ -n "${MODULE_PATH[$bname]+set}" ]]; then
      cp -f -- "${MODULE_PATH[$bname]}" "$target_dir/$bname"
      echo "$s" >> "$dst_list"
      placed=$((placed + 1))
    elif is_skipped_mod "$bname"; then
      skipped=$((skipped + 1))
    else
      echo "ERROR: missing freshly built module: $bname (required by $src_list)" >&2
      missing=$((missing + 1))
    fi
  done < "$src_list"
  [ "$missing" -eq 0 ] || exit 1
  echo "$placed (skipped: $skipped)"
}

echo "==> [2/5] Staging clean vendor_dlkm modules (no fastmod/loader.sh/ksud)"
PL_DIR="$WORK_DIR/payload-stage"
mkdir -p "$PL_DIR"
PL_RES=$(stage_ko_and_filter_list "$PL_DIR" "$REPO_ROOT/configs/modules.load" "$PL_DIR/modules.load")
echo "    vendor_dlkm modules staged: $PL_RES"
if [ "$ENABLE_ETE" = "true" ]; then
  for bname in coresight-funnel.ko coresight-replicator.ko coresight-etm4x.ko; do
    if [[ -z "${MODULE_PATH[$bname]+set}" ]]; then
      echo "ERROR: missing freshly built ETE module: $bname" >&2
      exit 1
    fi
    [ ! -e "$PL_DIR/$bname" ] ||
      { echo "ERROR: ETE module $bname already staged via modules.load" >&2; exit 1; }
    cp -f -- "${MODULE_PATH[$bname]}" "$PL_DIR/$bname"
    echo "    ETE module staged for on-demand insmod: $bname"
  done
  if [[ -n "${MODULE_PATH[coresight-trbe.ko]+set}" ]]; then
    [ ! -e "$PL_DIR/coresight-trbe.ko" ] ||
      { echo "ERROR: ETE module coresight-trbe.ko already staged via modules.load" >&2; exit 1; }
    cp -f -- "${MODULE_PATH[coresight-trbe.ko]}" "$PL_DIR/coresight-trbe.ko"
    echo "    ETE module staged for on-demand insmod: coresight-trbe.ko"
  else
    echo "    coresight-trbe.ko not built; skipping optional TRBE module"
  fi
fi
(
  cd "$PL_DIR"
  printf '%s\n' "$KERNEL_RELEASE" > kernel.release
  sha256sum kernel.release modules.load *.ko > SHA256SUMS
)

echo "==> [3/5] Building clean boot.img (header v4, no payload hash)"
BOOT_CMDLINE="loglevel=7 audit_backlog_limit=2000 log_buf_len=2M firmware_class.path=/vendor/firmware,/vendor/firmware_mnt/image sysctl.kernel.firmware_config.force_sysfs_fallback=1 deferred_probe_timeout=24 qcom_scm.download_mode=mini sched_proxy_exec=0 rcutree.enable_rcu_lazy=1 androidboot.m2381_kernel=lts"
PKG_DIR="$WORK_DIR/pkg"
mkdir -p "$PKG_DIR/images"
mkbootimg \
  --header_version 4 \
  --os_version 13.0.0 \
  --os_patch_level 2023-10 \
  --kernel "$KERNEL_IMAGE" \
  --cmdline "$BOOT_CMDLINE" \
  --output "$PKG_DIR/images/boot.img"

echo "==> [4/5] Building clean vendor_boot.img (no androidboot.init_rc hijack)"
VB_DIR="$WORK_DIR/vb"
mkdir -p "$VB_DIR"
tar -C "$VB_DIR" -xJf "$REPO_ROOT/prebuilt/vendor_boot-base.tar.xz"
FSTAB_FILE="$VB_DIR/rd/first_stage_ramdisk/fstab.qcom"
FSTAB_APPEND="$REPO_ROOT/templates/fstab.qcom.cos17.append"
[ -f "$FSTAB_FILE" ] || { echo "ERROR: missing vendor_boot fstab: $FSTAB_FILE" >&2; exit 1; }
[ -s "$FSTAB_APPEND" ] || { echo "ERROR: missing ColorOS fstab template: $FSTAB_APPEND" >&2; exit 1; }
if ! grep -q '^my_product[[:space:]]' "$FSTAB_FILE"; then
  cat "$FSTAB_APPEND" >> "$FSTAB_FILE"
fi
PREBUILT_MODULE=$(find "$VB_DIR/rd" \( -name '*.ko' -o -name '*.ko.*' \) -print -quit)
if [ -n "$PREBUILT_MODULE" ]; then
  echo "ERROR: vendor_boot template contains a prebuilt module: $PREBUILT_MODULE" >&2
  exit 1
fi
cp -f "$VB_DIR/rd/lib/modules/modules.load" "$VB_DIR/modules.load.orig"
VB_RES=$(stage_ko_and_filter_list "$VB_DIR/rd/lib/modules" "$VB_DIR/modules.load.orig" "$VB_DIR/rd/lib/modules/modules.load")
cp -f "$VB_DIR/rd/lib/modules/modules.load" "$VB_DIR/rd/lib/modules/modules.load.recovery"
rm -f "$VB_DIR/modules.load.orig"
echo "    vendor_boot first-stage modules staged: $VB_RES"

INDEX_ROOT="$WORK_DIR/module-index"
INDEX_DIR="$INDEX_ROOT/lib/modules/$KERNEL_RELEASE"
mkdir -p "$INDEX_DIR"
cp "$VB_DIR/rd/lib/modules/"*.ko "$INDEX_DIR/"
touch "$INDEX_DIR/modules.order" "$INDEX_DIR/modules.builtin" "$INDEX_DIR/modules.builtin.modinfo"
depmod -b "$INDEX_ROOT" "$KERNEL_RELEASE"
sed -E 's@([^[:space:]]+\.ko)@/lib/modules/\1@g' "$INDEX_DIR/modules.dep" > "$VB_DIR/rd/lib/modules/modules.dep"
cp "$INDEX_DIR"/modules.{alias,softdep} "$VB_DIR/rd/lib/modules/"

(
  cd "$VB_DIR/rd"
  find . | LC_ALL=C sort | cpio -o -H newc --quiet | lz4 -l -9 -c > "$VB_DIR/vendor_ramdisk00"
)
VENDOR_CMDLINE="video=vfb:640x400,bpp=32,memsize=3072000 qcom_geni_serial.con_enabled=0 nosoftlockup page_poison=1 sysrq_always_enabled bootconfig buildvariant=user printk.devkmsg=on android_arch_task_struct_size=512"
VB_DTB_SRC="$REPO_ROOT/prebuilt/dtb-lts.dtb"
[ -s "$VB_DTB_SRC" ] || { echo "ERROR: missing LTS DTB: $VB_DTB_SRC" >&2; exit 1; }
VB_DTB="$VB_DIR/vendor_boot.dtb"
cp -f "$VB_DTB_SRC" "$VB_DTB"
if [ "$ENABLE_ETE" = "true" ]; then
  bash "$SCRIPT_DIR/patch-vb-dtb.sh" --enable-ete "$VB_DTB"
  DTB_PATCH_NOTE=", ETE routing enabled"
else
  bash "$SCRIPT_DIR/patch-vb-dtb.sh" "$VB_DTB"
  DTB_PATCH_NOTE=""
fi
echo "    vendor_boot DTB (lts): $VB_DTB_SRC (patched -> $VB_DTB$DTB_PATCH_NOTE)"
mkbootimg \
  --header_version 4 \
  --pagesize 0x00001000 \
  --kernel_offset 0x00008000 \
  --ramdisk_offset 0x01000000 \
  --tags_offset 0x00000100 \
  --dtb_offset 0x01f00000 \
  --dtb "$VB_DTB" \
  --vendor_bootconfig "$VB_DIR/bootconfig" \
  --vendor_cmdline "$VENDOR_CMDLINE" \
  --ramdisk_type 1 \
  --ramdisk_name "" \
  --vendor_ramdisk_fragment "$VB_DIR/vendor_ramdisk00" \
  --vendor_boot "$PKG_DIR/images/vendor_boot.img"

echo "==> [5/5] Assembling clean partitions zip: $OUT_ZIP"
install -m 0644 "$REPO_ROOT/prebuilt/dtbo.img" "$PKG_DIR/images/dtbo.img"
install -m 0644 "$REPO_ROOT/prebuilt/init_boot-cos17-stock.img" "$PKG_DIR/images/init_boot.img"

(
  cd "$PL_DIR"
  tar --owner=0 --group=0 --numeric-owner -cf "$PKG_DIR/modules-dlkm.tar" ./*
)
printf '%s\n' "$KERNEL_RELEASE" > "$PKG_DIR/kernel.release"
(
  cd "$PKG_DIR"
  sha256sum \
    images/boot.img \
    images/vendor_boot.img \
    images/dtbo.img \
    images/init_boot.img \
    modules-dlkm.tar \
    kernel.release > SHA256SUMS
)

mkdir -p "$(dirname "$OUT_ZIP")"
rm -f "$OUT_ZIP"
(
  cd "$PKG_DIR"
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP"
sha256sum "$OUT_ZIP"
