#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

psb_init_dirs 2>/dev/null
chmod 0700 "$PSB_DATA_ROOT" 2>/dev/null
if [ ! -f "$PSB_CONFIG" ] && [ -f "$MODDIR/config.example.conf" ]; then
    cp "$MODDIR/config.example.conf" "$PSB_CONFIG" 2>/dev/null
    psb_chmod 0600 "$PSB_CONFIG"
fi
rm -rf "$PSB_DATA_ROOT/state/.lock" "$PSB_DATA_ROOT"/state/tmp.* "$PSB_DATA_ROOT"/state/tmp_restore.* 2>/dev/null
exit 0
