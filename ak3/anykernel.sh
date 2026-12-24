### AnyKernel3 Multi-Partition Install Script for Meizu 20 (M2381)

properties() { '
kernel.string=Meizu 20 @RELEASE@ (@KERNEL_NAME@)
do.devicecheck=0
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=meizu20
device.name2=m2381
device.name3=
device.name4=
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties

### AnyKernel install
BLOCK=/dev/block/by-name/boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

. tools/ak3-core.sh;

# ak3-core resolves $BLOCK with the slot behind a local scope; resolve the suffix here
# so every partition path below is explicit.
if [ -z "$SLOT" ]; then
  SLOT=$(getprop ro.boot.slot_suffix 2>/dev/null);
  if [ -z "$SLOT" ]; then
    slot_raw=$(getprop ro.boot.slot 2>/dev/null);
    [ -n "$slot_raw" ] && SLOT="_$slot_raw";
  fi;
fi;
case "$SLOT" in
  _a|_b) ;;
  *) abort "cannot determine active slot" ;;
esac;

[ "$(getprop ro.boot.serialno)" = "381QYGE5223UQ" ] || abort "serial mismatch (expected 381QYGE5223UQ)";
[ "$(getprop ro.boot.bootdevice)" = "1d84000.ufshc" ] || abort "unexpected bootdevice";

BACKUP_DIR=/sdcard/m2381-ak3-backup-$(date +%Y%m%d-%H%M%S);
RELEASE=@RELEASE@;
PAYLOAD_ID=@PAYLOAD_ID@;

m2381_backup() {
  local part="$1" blk="/dev/block/by-name/$1$SLOT";
  dd if="$blk" of="$BACKUP_DIR/$part$SLOT.img" bs=1048576 2>/dev/null ||
    abort "backup $part$SLOT failed";
  ui_print "  backup  $part$SLOT -> $BACKUP_DIR/$part$SLOT.img";
}

m2381_be64_dec() {
  local hex;
  hex=$(od -An -tx1 -j "$2" -N 8 "$1" 2>/dev/null | tr -d " \n");
  [ "${#hex}" = 16 ] || return 1;
  printf "%d\n" "0x$hex";
}

m2381_be64_esc() {
  local h i=0 out="";
  h=$(printf "%016x" "$1");
  while [ "$i" -lt 16 ]; do
    out="${out}\\x$(echo "$h" | cut -c$((i+1))-$((i+2)))";
    i=$((i+2));
  done;
  printf "%s" "$out";
}

m2381_write_boot() {
  local img="$1" blk="/dev/block/by-name/boot$SLOT" src="$AKHOME/images/$1";
  local img_sz part_sz ftr_off vb_off vb_sz tgt_off vb_save ftr_save magic esc;
  [ -f "$src" ] || abort "missing images/$img in package";
  [ -b "$blk" ] || abort "boot$SLOT block device not found";
  img_sz=$(wc -c < "$src") || abort "stat images/$img failed";
  part_sz=$(blockdev --getsize64 "$blk" 2>/dev/null || echo 0);
  vb_save="";
  ftr_save="";
  if [ "$part_sz" -ge 1048576 ]; then
    ftr_off=$((part_sz - 64));
    ftr_save="$WORK/boot.avbf";
    dd if="$blk" of="$ftr_save" bs=64 skip=$((ftr_off / 64)) count=1 2>/dev/null || true;
    magic=$(od -An -tx1 -j 0 -N 4 "$ftr_save" 2>/dev/null | tr -d " \n");
    if [ "$magic" = "41564266" ]; then
      vb_off=$(m2381_be64_dec "$ftr_save" 20) || vb_off=0;
      vb_sz=$(m2381_be64_dec "$ftr_save" 28) || vb_sz=0;
      if [ "$vb_off" -ge 4096 ] && [ "$vb_sz" -ge 256 ] && [ $((vb_off + vb_sz)) -le "$ftr_off" ]; then
        vb_save="$WORK/boot.avb0";
        dd if="$blk" of="$vb_save" bs=1 skip="$vb_off" count="$vb_sz" 2>/dev/null || vb_save="";
        if [ -n "$vb_save" ]; then
          magic=$(od -An -tx1 -j 0 -N 4 "$vb_save" 2>/dev/null | tr -d " \n");
          [ "$magic" = "41564230" ] || vb_save="";
        fi;
      fi;
    fi;
  fi;
  dd if="$src" of="$blk" bs=1048576 || abort "write boot$SLOT failed";
  if [ -n "$vb_save" ]; then
    tgt_off="$vb_off";
    if [ "$img_sz" -gt "$tgt_off" ]; then
      tgt_off=$(((img_sz + 4095) / 4096 * 4096));
      [ "$tgt_off" -lt 46891008 ] && [ $((46891008 + vb_sz)) -le "$ftr_off" ] && tgt_off=46891008;
      [ $((tgt_off + vb_sz)) -le "$ftr_off" ] || abort "boot$SLOT image too large to keep AVB0";
      esc=$(m2381_be64_esc "$tgt_off");
      printf "%b" "$esc" | dd of="$ftr_save" bs=1 seek=12 conv=notrunc 2>/dev/null || abort "update AVBf orig_size failed";
      printf "%b" "$esc" | dd of="$ftr_save" bs=1 seek=20 conv=notrunc 2>/dev/null || abort "update AVBf vbmeta_off failed";
      ui_print "  relocated AVB0: $vb_off -> $tgt_off";
    fi;
    dd if="$vb_save" of="$blk" bs=1 seek="$tgt_off" conv=notrunc 2>/dev/null || abort "restore AVB0 failed";
    dd if="$ftr_save" of="$blk" bs=64 seek=$((ftr_off / 64)) count=1 conv=notrunc 2>/dev/null || abort "restore AVBf failed";
    sync || abort "sync boot$SLOT failed";
    dd if="$blk" of="$WORK/chk.avb0" bs=1 skip="$tgt_off" count=4 2>/dev/null || abort "verify AVB0 read failed";
    dd if="$blk" of="$WORK/chk.avbf" bs=64 skip=$((ftr_off / 64)) count=1 2>/dev/null || abort "verify AVBf read failed";
    [ "$(od -An -tx1 -j 0 -N 4 "$WORK/chk.avb0" 2>/dev/null | tr -d " \n")" = "41564230" ] || abort "AVB0 verify failed on boot$SLOT";
    [ "$(od -An -tx1 -j 0 -N 4 "$WORK/chk.avbf" 2>/dev/null | tr -d " \n")" = "41564266" ] || abort "AVBf verify failed on boot$SLOT";
    ui_print "  preserved AVB0 ($vb_sz B @ $tgt_off) + AVBf";
  else
    sync || abort "sync boot$SLOT failed";
    ui_print "  WARNING: no valid AVB0/AVBf found on boot$SLOT before write";
  fi;
  ui_print "  flashed images/$img -> $blk";
}

m2381_write() {
  local img="$1" part="$2" blk="/dev/block/by-name/$2$SLOT";
  [ -f "$AKHOME/images/$img" ] || abort "missing images/$img in package";
  [ -b "$blk" ] || abort "$part$SLOT block device not found";
  dd if="$AKHOME/images/$img" of="$blk" bs=1048576 || abort "write $part$SLOT failed";
  sync || abort "sync $part$SLOT failed";
  ui_print "  flashed images/$img -> $blk";
}

ui_print " ";
ui_print "=== Meizu 20 @KERNEL_NAME@ installer ===";
ui_print "target release: $RELEASE";
ui_print "current kernel: $(uname -r)";
ui_print "slot: $SLOT";
ui_print " ";

ui_print "=== [1/7] stage runtime modules into /data ===";
[ "$(getprop sys.boot_completed)" = 1 ] && [ -d /data/adb ] ||
  abort "wait for a rooted Android system to finish booting before installing";
awk '$2 == "/data" && $4 !~ /(^|,)checkpoint=disable([,:]|$)/ { ready = 1 } END { exit !ready }' /proc/mounts ||
  abort "/data is unavailable or checkpointing is disabled";

exec 9>/data/adb/.m2381-ak3.lock || abort "cannot open install lock";
flock -n 9 || abort "another Meizu 20 AK3 install is in progress";

PAYLOAD=/data/adb/m2381_kernel_6.18@MODE@;
WORK=$(mktemp -d /data/adb/.m2381-payload.XXXXXX) || abort "cannot create payload staging directory";
PAYLOAD_STAGE=$WORK/new;
mkdir "$PAYLOAD_STAGE" || abort "cannot create $PAYLOAD_STAGE";
tar -xf "$AKHOME/payload/data-modules.tar" -C "$PAYLOAD_STAGE" || abort "extract data-modules.tar failed";
chmod 0755 "$PAYLOAD_STAGE/loader.sh" "$PAYLOAD_STAGE/fastmod" || abort "set payload permissions failed";

m2381_verify_payload() (
  cd "$1" && manifest=$(sha256sum < SHA256SUMS) &&
    [ "${manifest%% *}" = "$PAYLOAD_ID" ] &&
    [ "$(cat kernel.release)" = "$RELEASE" ] &&
    sha256sum -c SHA256SUMS >/dev/null;
)
m2381_verify_payload "$PAYLOAD_STAGE" || abort "payload verification failed";
for file in ksud init.m2381-gki.rc m2381-618-loader.sh m2381-payload-cleanup.sh m2381-loglevel.sh; do
  [ -s "$AKHOME/payload/$file" ] || abort "missing payload/$file";
done;
ui_print "  verified $(wc -l < "$PAYLOAD_STAGE/modules.load") runtime modules";
ui_print " ";
ui_print "=== [2/7] verify and back up current partitions ===";
for part in boot init_boot vendor_boot dtbo; do
  [ -s "$AKHOME/images/$part.img" ] || abort "missing images/$part.img in package";
  [ -b "/dev/block/by-name/$part$SLOT" ] || abort "$part$SLOT block device not found";
done;
mkdir -p "$BACKUP_DIR" || abort "cannot create $BACKUP_DIR";
for part in boot init_boot vendor_boot dtbo; do
  m2381_backup "$part";
done;
sync || abort "sync partition backups failed";
ui_print "  rollback: fastboot flash boot$SLOT $BACKUP_DIR/boot$SLOT.img (etc.)";

ui_print " ";
ui_print "=== [3/7] prepare ksud and init-driven runtime scripts ===";
KSUD=/data/adb/ksud;
KSUD_BAK="$BACKUP_DIR/ksud";
KSUD_HAD_ORIG=0;
KSUD_REPLACED=0;
INSTALL_OK=0;

# Any failure from the ksud replacement until the final sync must put the
# original ksud back. The backup lives beside the partition image backups in
# $BACKUP_DIR; restoring stages it back on /data/adb so mv stays on one
# filesystem.
m2381_restore_ksud() {
  restore_dir=$(mktemp -d /data/adb/.ksud-restore.XXXXXX) || return 1;
  if cp -a "$KSUD_BAK" "$restore_dir/ksud" &&
    mv -f "$restore_dir/ksud" "$KSUD"; then
    chcon u:object_r:ksu_file:s0 "$KSUD" 2>/dev/null || true;
    rm -rf "$restore_dir";
    return 0;
  fi;
  rm -rf "$restore_dir";
  return 1;
}

m2381_on_exit() {
  rc=$?;
  if [ "$INSTALL_OK" = 1 ] || [ "$KSUD_REPLACED" != 1 ]; then
    exit "$rc";
  fi;
  if [ "$KSUD_HAD_ORIG" = 1 ]; then
    if m2381_restore_ksud; then
      sync;
      ui_print "  restored original $KSUD from $KSUD_BAK";
    else
      ui_print "  WARNING: could not restore $KSUD from $KSUD_BAK";
    fi;
  else
    rm -f "$KSUD";
    sync;
    ui_print "  removed $KSUD (no original to restore)";
  fi;
  exit "$rc";
}
trap m2381_on_exit EXIT;

# Always replace: no --version/uapi comparison and no keep-existing path.
rm -f "$KSUD_BAK" || abort "remove stale ksud backup failed";
if [ -f "$KSUD" ] || [ -L "$KSUD" ]; then
  cp -a "$KSUD" "$KSUD_BAK" || abort "backup ksud failed";
  sync || abort "sync ksud backup failed";
  KSUD_HAD_ORIG=1;
  ui_print "  backed up $KSUD -> $KSUD_BAK";
else
  ui_print "  no existing $KSUD to back up";
fi;
cp "$AKHOME/payload/ksud" "$WORK/ksud" &&
  chmod 0755 "$WORK/ksud" || abort "stage ksud failed";
chcon u:object_r:ksu_file:s0 "$WORK/ksud" 2>/dev/null || true;
mv -f "$WORK/ksud" "$KSUD" || abort "install ksud failed";
KSUD_REPLACED=1;
[ -f "$KSUD" ] && [ ! -L "$KSUD" ] && [ -x "$KSUD" ] ||
  abort "installed ksud is not a regular executable";
BUNDLED_SHA=$(sha256sum < "$AKHOME/payload/ksud") || abort "hash bundled ksud failed";
INSTALLED_SHA=$(sha256sum < "$KSUD") || abort "hash installed ksud failed";
[ "${BUNDLED_SHA%% *}" = "${INSTALLED_SHA%% *}" ] || abort "installed ksud sha256 mismatch";
ui_print "  installed bundled ksud (sha256 ${INSTALLED_SHA%% *})";

ui_print " ";
LOADER=/data/adb/m2381-618-loader.sh;
CLEANUP=/data/adb/m2381-payload-cleanup.sh;
LOGLEVEL=/data/adb/m2381-loglevel.sh;

for prev in "$LOADER" "$CLEANUP" "$LOGLEVEL"   /data/adb/post-fs-data.d/00-m2381-618-loader.sh   /data/adb/boot-completed.d/00-m2381-payload-cleanup.sh   /data/adb/boot-completed.d/00-m2381-loglevel.sh; do
  if [ -f "$prev" ]; then
    cp -p "$prev" "$BACKUP_DIR/" || abort "backup of previous hook $prev failed";
  fi;
done;
LEGACY_HOOK=/data/adb/post-fs-data.d/00-m2381-618-loader.sh;
if [ -f "$LEGACY_HOOK" ] && [ ! -f /data/adb/.m2381-legacy-loader.sh ] &&
  ! grep -Fxq '# M2381 AK3 payload dispatcher' "$LEGACY_HOOK"; then
  cp -p "$LEGACY_HOOK" /data/adb/.m2381-legacy-loader.sh || abort "preserve legacy loader failed";
fi;

LOADER_STAGE=$(mktemp /data/adb/.m2381-loader.XXXXXX) || abort "cannot stage loader";
cp -f "$AKHOME/payload/m2381-618-loader.sh" "$LOADER_STAGE" &&
  chmod 0755 "$LOADER_STAGE" || abort "stage loader failed";
CLEANUP_STAGE=$(mktemp /data/adb/.m2381-cleanup.XXXXXX) || abort "cannot stage cleanup script";
cp -f "$AKHOME/payload/m2381-payload-cleanup.sh" "$CLEANUP_STAGE" &&
  chmod 0755 "$CLEANUP_STAGE" || abort "stage cleanup script failed";
LOGLEVEL_STAGE=$(mktemp /data/adb/.m2381-loglevel.XXXXXX) || abort "cannot stage loglevel script";
cp -f "$AKHOME/payload/m2381-loglevel.sh" "$LOGLEVEL_STAGE" &&
  chmod 0755 "$LOGLEVEL_STAGE" || abort "stage loglevel script failed";
ui_print "  staged $LOADER, $CLEANUP, $LOGLEVEL";

ui_print " ";
ui_print "=== [4/7] install first-stage init rc into /metadata ===";
if [ ! -d /metadata ]; then
  ui_print "  /metadata not mounted, trying to mount";
  mount /metadata 2>/dev/null;
fi;
[ -d /metadata ] || abort "/metadata unavailable";
mkdir -p /metadata/m2381-gki61832 || abort "cannot create /metadata/m2381-gki61832";
cp -f "$AKHOME/payload/init.m2381-gki.rc" /metadata/m2381-gki61832/ || abort "copy init rc failed";
chmod 0644 /metadata/m2381-gki61832/init.m2381-gki.rc || abort "set init rc permissions failed";
sync || abort "sync staged payload, hook and init rc failed";
ui_print "  /metadata/m2381-gki61832/init.m2381-gki.rc";

ui_print " ";
ui_print "=== [5/7] flash dtbo$SLOT (6.18 overlay table) ===";
m2381_write dtbo.img dtbo;

ui_print " ";
ui_print "=== [6/7] flash init_boot$SLOT ===";
m2381_write init_boot.img init_boot;

ui_print " ";
ui_print "=== [7/7] flash vendor_boot$SLOT + boot$SLOT ===";
m2381_write vendor_boot.img vendor_boot;
m2381_write_boot boot.img;

# Retain the installed payload until all four images have been written.
if [ -e "$PAYLOAD" ] || [ -L "$PAYLOAD" ]; then
  mv -T "$PAYLOAD" "$WORK/previous" || abort "cannot move previous payload aside";
fi;
if ! mv -T "$PAYLOAD_STAGE" "$PAYLOAD"; then
  [ ! -e "$WORK/previous" ] || mv -T "$WORK/previous" "$PAYLOAD";
  abort "activate payload failed";
fi;
mv -f "$LOADER_STAGE" "$LOADER" || abort "activate loader failed";
mv -f "$CLEANUP_STAGE" "$CLEANUP" || abort "activate cleanup script failed";
mv -f "$LOGLEVEL_STAGE" "$LOGLEVEL" || abort "activate loglevel script failed";
rm -f /data/adb/post-fs-data.d/00-m2381-*   /data/adb/boot-completed.d/00-m2381-* || true;
rm -rf "$WORK" || abort "remove temporary payload files failed";
sync || abort "sync active payload and runtime scripts failed";
INSTALL_OK=1;
trap - EXIT;
ui_print "  active payload: $PAYLOAD";


ui_print " ";
ui_print "=== install complete ===";
ui_print "  kernel : @RELEASE@ (@KERNEL_NAME@)";
ui_print "  backup : $BACKUP_DIR (partitions, hooks and ksud)";
ui_print "  boot   : init-driven via /metadata/m2381-gki61832/init.m2381-gki.rc (no ksud dependency)";
ui_print "  reboot to apply. verify with:";
ui_print "    adb shell uname -r";
ui_print "    adb shell su -c 'cat /data/adb/m2381-loader-last.log'";
ui_print "    adb shell su -c 'tail $PAYLOAD/load.log'";
ui_print "    adb shell su -c 'dmesg | grep -E \"m2381-(gki|loader)\"'";
ui_print " ";

