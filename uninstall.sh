#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

if psb_restore_main; then
    rm -rf "$PSB_DATA_ROOT" 2>/dev/null
else
    psb_log "restore 失败，保留 $PSB_DATA_ROOT 供排查；重启后挂载会自然消失"
fi
