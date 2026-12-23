#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

echo "# 候选目录（默认 enabled=0，不会生效；确认后把 0 改为 1，并用 apply.sh 应用）"
for appdir in "$PSB_USER_DATA"/*; do
    [ -d "$appdir" ] || continue
    [ -L "$appdir" ] && continue
    pkg=${appdir##*/}
    psb_validate_pkg "$pkg" || continue

    for d in "$appdir"/*; do
        [ -d "$d" ] || continue
        [ -L "$d" ] && continue
        name=${d##*/}
        case "$name" in
            app_webview|app_webview_*)
                continue
                ;;
            app_x5webview|app_tbs|app_tbs_common|app_x5|app_x5core|app_tbs_*)
                echo "$pkg|0|empty|$name"
                ;;
            app_uc*|app_u4*|app_ucmsdk*|app_tachyon*|app_bytedance*|app_tencent*|app_qqbrowser*)
                echo "$pkg|0|empty|$name"
                ;;
        esac
    done

    if [ -d "$appdir/files" ] && [ ! -L "$appdir/files" ]; then
        for d in "$appdir/files"/*; do
            [ -d "$d" ] || continue
            [ -L "$d" ] && continue
            name=${d##*/}
            case "$name" in
                x5*|tbs*|ucweb*|u4*|tachyon*)
                    echo "$pkg|0|empty|files/$name"
                    ;;
            esac
        done
    fi
done
