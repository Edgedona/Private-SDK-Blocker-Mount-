#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

pkg="${1:-}"
if [ -z "$pkg" ]; then
    echo "用法: sh verify.sh <包名>"
    exit 2
fi

PRIVATE_RE='lib(x5|tbs|xweb|xwalk|kernelu4|u4webview|ucwebview|ucmobile|ttwebview|ttwebengine|mtwebview|d6webviewchromium|bytedancewebview|kweb)[^ /]*\.so'
SYSTEM_RE='libwebviewchromium[^ /]*\.so|TrichromeLibrary|com\.google\.android\.trichrome|com\.android\.webview|com\.google\.android\.webview'

echo "包名: $pkg"
found_cfg=0
if [ -f "$PSB_CONFIG" ]; then
    mkdir -p "$PSB_DATA_ROOT/state" 2>/dev/null
    TMP="$PSB_DATA_ROOT/state/.verify.$$"
    psb_parse_enabled_config "$PSB_CONFIG" "$TMP" 2>/dev/null || : > "$TMP"
    NS_LIST=$(psb_list_ns_pids)
    NS_COUNT=0
    for pid in $NS_LIST; do NS_COUNT=$((NS_COUNT + 1)); done
    while IFS='|' read -r cpkg mode rel; do
        [ "$cpkg" = "$pkg" ] || continue
        found_cfg=1
        target="$PSB_USER_DATA/$pkg/$rel"
        mounted=0
        for pid in $NS_LIST; do
            if psb_ns_is_mounted "$pid" "$target" 2>/dev/null; then mounted=$((mounted + 1)); fi
        done
        printf '  挂载 %-30s mode=%-5s %s/%s\n' "$rel" "$mode" "$mounted" "$NS_COUNT"
    done < "$TMP"
    rm -f "$TMP"
fi
if [ "$found_cfg" = 0 ]; then
    echo "  配置中没有该包的启用项目。"
    echo "结论: 无法验证挂载"
    exit 2
fi

pids=""
if command -v pidof >/dev/null 2>&1; then
    pids=$(pidof "$pkg" 2>/dev/null)
fi
if [ -z "$pids" ]; then
    for d in /proc/[0-9]*; do
        [ -r "$d/cmdline" ] || continue
        cmd=$(tr '\0' '\n' < "$d/cmdline" 2>/dev/null | head -n 1)
        case "$cmd" in
            "$pkg"|"$pkg":*) pids="$pids ${d##*/}" ;;
        esac
    done
fi
if [ -z "$pids" ]; then
    echo "进程状态: 未运行（启动应用后再运行 verify.sh 才能看到 maps）"
    echo "结论: 未运行，无法验证"
    exit 2
fi

private_hits=""
system_hits=""
for pid in $pids; do
    [ -r "/proc/$pid/maps" ] || continue
    ph=$(grep -Eoi "$PRIVATE_RE" "/proc/$pid/maps" 2>/dev/null | sort -u | head -n 5)
    sh=$(grep -Eoi "$SYSTEM_RE" "/proc/$pid/maps" 2>/dev/null | sort -u | head -n 5)
    [ -n "$ph" ] && private_hits="$private_hits$ph
"
    [ -n "$sh" ] && system_hits="$system_hits$sh
"
done
echo "进程 PID : $pids"
if [ -n "$private_hits" ]; then
    echo "私有内核 : 仍命中"
    printf '%s' "$private_hits" | sort -u | sed 's/^/  - /'
else
    echo "私有内核 : 未命中"
fi
if [ -n "$system_hits" ]; then
    echo "系统 WebView: 命中"
    printf '%s' "$system_hits" | sort -u | sed 's/^/  - /'
else
    echo "系统 WebView: 未命中（可能尚未初始化或未回落）"
fi
if [ -z "$private_hits" ] && [ -n "$system_hits" ]; then
    echo "结论: 已回落到系统 WebView（从 maps 看）"
    exit 0
elif [ -n "$private_hits" ]; then
    echo "结论: 私有内核仍在加载，检查挂载是否进入该应用的命名空间"
    exit 1
else
    echo "结论: 证据不足；请先打开应用内使用 WebView 的页面后重试"
    exit 2
fi
