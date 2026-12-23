#!/system/bin/sh
export PATH=/system/bin:/vendor/bin
case "$(uname -r)" in
    6.18.*) ;;
    *) exit 0 ;;
esac
[ -w /proc/sys/kernel/printk ] && echo 4 > /proc/sys/kernel/printk 2>/dev/null || true
