#!/system/bin/sh
# Safe wrapper for testing sched_ext (scx) on M381Q (SM8550, Android mksh/POSIX sh).
# Automatically switches cpufreq governors to schedutil while scx runs and restores
# the original governors (normally walt) on EXIT/INT/TERM/HUP.

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
POLICIES="policy0 policy3 policy7"
CPUFREQ_BASE="/sys/devices/system/cpu/cpufreq"
SCX_STATE="/sys/kernel/sched_ext/state"
ORIG_P0=""
ORIG_P3=""
ORIG_P7=""
CHILD_PID=""
RESTORE_NEEDED=0

show_status() {
    if [ -r "$SCX_STATE" ]; then
        echo "sched_ext.state=$(cat "$SCX_STATE")"
    else
        echo "sched_ext.state=MISSING"
    fi
    if [ -r /sys/kernel/sched_ext/nr_rejected ]; then
        echo "sched_ext.nr_rejected=$(cat /sys/kernel/sched_ext/nr_rejected)"
    fi
    for p in $POLICIES; do
        gov_file="$CPUFREQ_BASE/$p/scaling_governor"
        cur_file="$CPUFREQ_BASE/$p/scaling_cur_freq"
        if [ -r "$gov_file" ]; then
            gov="$(cat "$gov_file")"
            cur="$(cat "$cur_file" 2>/dev/null || echo unknown)"
            echo "$p: governor=$gov cur_freq=${cur}kHz"
        else
            echo "$p: MISSING"
        fi
    done
}

set_gov() {
    policy="$1"
    gov="$2"
    gov_file="$CPUFREQ_BASE/$policy/scaling_governor"
    if [ -w "$gov_file" ] && [ -n "$gov" ]; then
        echo "$gov" > "$gov_file" || echo "WARN: failed to set $policy governor to $gov" >&2
    fi
}

restore_walt_default() {
    for p in $POLICIES; do
        set_gov "$p" "walt"
    done
    show_status
}

on_signal() {
    trap - INT TERM HUP
    if [ -n "$CHILD_PID" ]; then
        kill -INT "$CHILD_PID" 2>/dev/null || true
        wait "$CHILD_PID" 2>/dev/null || true
        CHILD_PID=""
    fi
    exit 130
}

cleanup() {
    rc=$?
    trap - EXIT INT TERM HUP
    if [ -n "$CHILD_PID" ]; then
        kill -INT "$CHILD_PID" 2>/dev/null || true
        j=0
        while [ "$j" -lt 30 ]; do
            kill -0 "$CHILD_PID" 2>/dev/null || break
            sleep 0.1 2>/dev/null || sleep 1
            j=$((j + 1))
        done
        if kill -0 "$CHILD_PID" 2>/dev/null; then
            kill -KILL "$CHILD_PID" 2>/dev/null || true
        fi
        wait "$CHILD_PID" 2>/dev/null || true
        CHILD_PID=""
    fi
    if [ "$RESTORE_NEEDED" -eq 1 ]; then
        echo "[scx-run] Waiting for sched_ext to return to disabled..."
        i=0
        while [ "$i" -lt 50 ]; do
            if [ -r "$SCX_STATE" ] && [ "$(cat "$SCX_STATE")" = "disabled" ]; then
                break
            fi
            sleep 0.1 2>/dev/null || sleep 1
            i=$((i + 1))
        done
        echo "[scx-run] Restoring original cpufreq governors..."
        [ -n "$ORIG_P0" ] && set_gov "policy0" "$ORIG_P0"
        [ -n "$ORIG_P3" ] && set_gov "policy3" "$ORIG_P3"
        [ -n "$ORIG_P7" ] && set_gov "policy7" "$ORIG_P7"
        RESTORE_NEEDED=0
        show_status
    fi
    exit "$rc"
}

if [ "$#" -lt 1 ]; then
    echo "Usage: $0 <scx_lavd|scx_cosmos|scx_flash|status|restore> [args...]" >&2
    exit 2
fi

CMD="$1"
shift

case "$CMD" in
    status)
        show_status
        exit 0
        ;;
    restore)
        restore_walt_default
        exit 0
        ;;
    scx_lavd|scx_cosmos|scx_flash)
        BIN="$SCRIPT_DIR/$CMD"
        ;;
    *)
        echo "ERROR: unsupported command '$CMD'" >&2
        exit 2
        ;;
esac

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: root privileges required" >&2
    exit 1
fi

if [ ! -r /sys/kernel/btf/vmlinux ]; then
    echo "ERROR: /sys/kernel/btf/vmlinux is missing" >&2
    exit 1
fi

if [ ! -r "$SCX_STATE" ]; then
    echo "ERROR: $SCX_STATE is missing (CONFIG_SCHED_CLASS_EXT not active)" >&2
    exit 1
fi

CUR_STATE="$(cat "$SCX_STATE")"
if [ "$CUR_STATE" != "disabled" ]; then
    echo "ERROR: sched_ext is already '$CUR_STATE'; stop the active scheduler first" >&2
    exit 1
fi

if [ ! -x "$BIN" ]; then
    echo "ERROR: binary not executable: $BIN" >&2
    exit 1
fi

ORIG_P0="$(cat "$CPUFREQ_BASE/policy0/scaling_governor")"
ORIG_P3="$(cat "$CPUFREQ_BASE/policy3/scaling_governor")"
ORIG_P7="$(cat "$CPUFREQ_BASE/policy7/scaling_governor")"

echo "[scx-run] Baseline:"
show_status

trap cleanup EXIT
trap on_signal INT TERM HUP
RESTORE_NEEDED=1

echo "[scx-run] Switching cpufreq governors to schedutil..."
for p in $POLICIES; do
    set_gov "$p" "schedutil"
done

echo "[scx-run] Starting $BIN $*"
rc=0
"$BIN" "$@" &
CHILD_PID=$!
wait "$CHILD_PID" || rc=$?
CHILD_PID=""
exit "$rc"
