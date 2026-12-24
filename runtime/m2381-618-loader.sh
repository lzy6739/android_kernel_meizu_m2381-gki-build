#!/system/bin/sh
# M2381 AK3 payload dispatcher
export PATH=/system/bin:/vendor/bin

kver=$(uname -r)
case "$kver" in
    6.18.*) ;;
    *) exit 0 ;;
esac

diag_log=/data/adb/m2381-loader-last.log
boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)
mode=$(getprop ro.boot.m2381_kernel)
payload_id=$(getprop ro.boot.m2381_payload)

diag() {
    printf "%s\n" "$1" >> "$diag_log" 2>/dev/null || true
}

relabel_dir_nosym() {
    ctx="$1"
    dir="$2"
    [ -d "$dir" ] || return 0
    chcon "$ctx" "$dir" 2>/dev/null || true
    find "$dir" -maxdepth 3 ! -type l -exec chcon "$ctx" {} + 2>/dev/null || true
}

guard_pmic_glink_parents() {
    glink=/sys/devices/platform/soc/soc:qcom,pmic_glink
    chg="$glink/pmic_glink.m2391-charger.0"
    ucsi="$glink/pmic_glink.ucsi.0"
    # Mandatory parent-dir guard: keep auxiliary bus/container dirs as sysfs:s0.
    for p in "$glink" "$chg" "$chg/power_supply" "$ucsi" "$ucsi/power_supply"; do
        [ -d "$p" ] && chcon u:object_r:sysfs:s0 "$p" 2>/dev/null || true
    done
}

fix_pmic_glink_charger() {
    glink=/sys/devices/platform/soc/soc:qcom,pmic_glink
    chg="$glink/pmic_glink.m2391-charger.0"
    waited=0
    while [ "$waited" -lt 20 ]; do
        if [ -e "$chg/power_supply/battery/capacity" ]; then
            break
        fi
        sleep 0.1
        waited=$((waited + 1))
    done

    relabel_dir_nosym u:object_r:vendor_sysfs_battery_supply:s0 "$chg/power_supply/battery"
    relabel_dir_nosym u:object_r:vendor_sysfs_usb_supply:s0 "$chg/power_supply/usb"
    relabel_dir_nosym u:object_r:vendor_sysfs_usb_supply:s0 "$chg/power_supply/wireless"
    for w in "$chg"/wakeup* "$chg/power_supply"/*/wakeup*; do
        [ -d "$w" ] && relabel_dir_nosym u:object_r:sysfs_wakeup:s0 "$w"
    done
    guard_pmic_glink_parents

    bat_ctx=$(ls -ldZ "$chg/power_supply/battery" 2>/dev/null | awk '{print $5}')
    par_ctx=$(ls -ldZ "$chg/power_supply" 2>/dev/null | awk '{print $5}')
    diag "pmic_glink_charger: waited=${waited} battery=${bat_ctx:-missing} parent=${par_ctx:-missing}"
}

fix_pmic_glink_ucsi() {
    glink=/sys/devices/platform/soc/soc:qcom,pmic_glink
    chg="$glink/pmic_glink.m2391-charger.0"
    ucsi="$glink/pmic_glink.ucsi.0"
    step=0.1
    max_tries=150
    if sleep 0.05 2>/dev/null; then
        step=0.05
        max_tries=300
    fi
    waited=0
    while [ "$waited" -lt "$max_tries" ]; do
        has_psy=0
        for d in "$ucsi/power_supply"/ucsi-source-psy-*; do
            [ -d "$d" ] && has_psy=1
        done
        if [ -e "$ucsi/typec/port0/data_role" ] && [ "$has_psy" -eq 1 ]; then
            break
        fi
        sleep "$step"
        waited=$((waited + 1))
    done

    # Re-apply charger guard in case any node appeared late.
    relabel_dir_nosym u:object_r:vendor_sysfs_battery_supply:s0 "$chg/power_supply/battery"
    relabel_dir_nosym u:object_r:vendor_sysfs_usb_supply:s0 "$chg/power_supply/usb"
    relabel_dir_nosym u:object_r:vendor_sysfs_usb_supply:s0 "$chg/power_supply/wireless"
    for w in "$chg"/wakeup* "$chg/power_supply"/*/wakeup*; do
        [ -d "$w" ] && relabel_dir_nosym u:object_r:sysfs_wakeup:s0 "$w"
    done

    psy_ctx=""
    for d in "$ucsi/power_supply"/ucsi-source-psy-*; do
        if [ -d "$d" ]; then
            relabel_dir_nosym u:object_r:vendor_sysfs_usb_supply:s0 "$d"
            psy_ctx=$(ls -ldZ "$d" 2>/dev/null | awk '{print $5}')
        fi
    done
    relabel_dir_nosym u:object_r:vendor_sysfs_usb_c:s0 "$ucsi/typec"
    [ -e "$ucsi/typec/port0/data_role" ] && chcon u:object_r:data_role_sysfs:s0 "$ucsi/typec/port0/data_role" 2>/dev/null || true
    [ -e "$ucsi/mz_ucsi/swap_dfp_allow" ] && chcon u:object_r:swap_dfp_allow_sysfs:s0 "$ucsi/mz_ucsi/swap_dfp_allow" 2>/dev/null || true
    for w in "$ucsi"/wakeup* "$ucsi/power_supply"/*/wakeup*; do
        [ -d "$w" ] && relabel_dir_nosym u:object_r:sysfs_wakeup:s0 "$w"
    done
    guard_pmic_glink_parents

    typec_ctx=$(ls -ldZ "$ucsi/typec" 2>/dev/null | awk '{print $5}')
    role_ctx=$(ls -ldZ "$ucsi/typec/port0/data_role" 2>/dev/null | awk '{print $5}')
    par_ctx=$(ls -ldZ "$ucsi/power_supply" 2>/dev/null | awk '{print $5}')
    diag "pmic_glink_ucsi: waited=${waited}x${step}s typec=${typec_ctx:-missing} data_role=${role_ctx:-missing} psy=${psy_ctx:-missing} parent=${par_ctx:-missing}"
}

if [ "${1:-}" = --fix-pmic-glink ]; then
    fix_pmic_glink_ucsi
    exit 0
fi

if [ "${1:-}" != --cleanup ] && [ "${1:-}" != --fix-pmic-glink ]; then
    {
        printf "=== m2381-loader %s ===\n" "$(date 2>/dev/null || echo unknown)"
        printf "boot_id=%s\n" "$boot_id"
        printf "uname=%s\n" "$kver"
        printf "ro.boot.m2381_kernel=%s\n" "$mode"
        printf "ro.boot.m2381_payload=%s\n" "$payload_id"
    } > "$diag_log" 2>/dev/null || true
fi

reject_payload() {
    diag "reject: $1"
    printf "m2381-loader: %s: %s\n" "$kver" "$1" >&2
    log -t m2381-loader "$kver: $1" 2>/dev/null || true
    exit 1
}

case "$mode" in
    lts|gki) ;;
    "")
        [ "${1:-}" = --cleanup ] && exit 0
        legacy=/data/adb/.m2381-legacy-loader.sh
        if [ -f "$legacy" ]; then
            diag "dispatch: legacy $legacy"
            exec /system/bin/sh "$legacy"
        fi
        diag "skip: ro.boot.m2381_kernel is empty"
        exit 0
        ;;
    *) reject_payload "missing or invalid boot kernel type ($mode)" ;;
esac

case "$payload_id" in
    ""|*[!0-9a-f]*) reject_payload "missing or invalid boot payload ID" ;;
esac
[ "${#payload_id}" -eq 64 ] || reject_payload "invalid boot payload ID length (${#payload_id})"

payload=/data/adb/m2381_kernel_6.18$mode
cd "$payload" || reject_payload "payload $payload_id is missing ($payload)"
manifest=$(sha256sum < SHA256SUMS) || reject_payload "cannot hash payload manifest"
[ "${manifest%% *}" = "$payload_id" ] || reject_payload "payload manifest mismatch (got ${manifest%% *})"
case "$(cat kernel.release 2>/dev/null)" in
    6.18.*) ;;
    *) reject_payload "payload kernel release mismatch" ;;
esac

if [ "${1:-}" = --cleanup ]; then
    [ "$(getprop sys.boot_completed)" = 1 ] || exit 0
    [ -n "$boot_id" ] || exit 1
    [ "$(cat .loaded-boot-id 2>/dev/null)" = "$boot_id" ] || exit 0
    # Retain the other current mode, and retire the pre-migration names once.
    rm -rf /data/adb/m2381_lts_payloads \
        /data/adb/m2381_gki61832 /data/adb/m2381_gki61832.* \
        /data/adb/m2381_gki61865 /data/adb/m2381_gki61865.* || exit 1
    rm -f /data/adb/.m2381-legacy-loader.sh \
        /data/adb/post-fs-data.d/00-m2381-618-loader.sh \
        /data/adb/boot-completed.d/00-m2381-payload-cleanup.sh \
        /data/adb/boot-completed.d/00-m2381-loglevel.sh
    diag "cleanup: ok (boot_id=$boot_id)"
    exit 0
fi

if [ -n "$boot_id" ] && [ "$(cat .loaded-boot-id 2>/dev/null)" = "$boot_id" ]; then
    diag "skip: already loaded for boot_id=$boot_id"
    printf "m2381-loader: already loaded for boot_id=%s\n" "$boot_id"
    exit 0
fi

sha256sum -c SHA256SUMS >/dev/null || reject_payload "payload file verification failed"
diag "dispatch: $payload/loader.sh"
printf "m2381-loader: launching %s/loader.sh (%s)\n" "$payload" "$mode"
/system/bin/sh "$payload/loader.sh"
rc=$?
fix_pmic_glink_charger
exit "$rc"
