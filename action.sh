#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

echo "== Private SDK Blocker (Mount) =="
if [ -f "$MODDIR/status.sh" ]; then
    sh "$MODDIR/status.sh"
fi
echo
echo "apply   : sh $MODDIR/apply.sh"
echo "restore : sh $MODDIR/restore.sh"
echo "verify  : sh $MODDIR/verify.sh <包名>"
echo "scan    : sh $MODDIR/scan.sh"
