#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

psb_init_dirs 2>/dev/null
if psb_wait_boot && psb_wait_unlock; then
    psb_apply_main
    exit $?
fi
psb_log "等待开机或 user 0 解密超时，跳过自动应用"
exit 1
