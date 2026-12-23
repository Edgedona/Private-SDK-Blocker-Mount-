#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"
psb_restore_main "$@"
