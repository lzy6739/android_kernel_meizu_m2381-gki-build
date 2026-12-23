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

if [ "${1:-}" != --cleanup ]; then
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
exec /system/bin/sh "$payload/loader.sh"
