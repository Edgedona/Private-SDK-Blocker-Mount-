#!/system/bin/sh
MODPATH="${MODPATH:-$PWD}"
DATA=/data/adb/psb_mount

ui_print() {
    echo "$1"
}

chmod 0755 "$MODPATH"/*.sh 2>/dev/null
mkdir -p "$DATA/state" "$DATA/logs" "$DATA/empty" 2>/dev/null
chmod 0700 "$DATA" 2>/dev/null
if [ ! -f "$DATA/config.conf" ] && [ -f "$MODPATH/config.example.conf" ]; then
    cp "$MODPATH/config.example.conf" "$DATA/config.conf" 2>/dev/null
    chmod 0600 "$DATA/config.conf" 2>/dev/null
fi
ui_print "psb_mount files installed"
