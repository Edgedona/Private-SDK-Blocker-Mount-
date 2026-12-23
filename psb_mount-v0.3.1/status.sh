#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

echo "module dir : $MODDIR"
echo "data root  : $PSB_DATA_ROOT"
echo "config     : $PSB_CONFIG"
if [ ! -f "$PSB_CONFIG" ]; then
    echo "配置尚未初始化（安装后首次启动 post-fs-data 会创建）。"
    exit 1
fi

mkdir -p "$PSB_DATA_ROOT/state" 2>/dev/null
TMP="$PSB_DATA_ROOT/state/.status.$$"
psb_parse_enabled_config "$PSB_CONFIG" "$TMP" 2>/dev/null || : > "$TMP"
NS_LIST=$(psb_list_ns_pids)
NS_COUNT=0
for pid in $NS_LIST; do
    NS_COUNT=$((NS_COUNT + 1))
done
echo "命名空间   : $NS_COUNT 个（$(printf '%s' "$NS_LIST" | tr '\n' ' ')）"
echo "启用目标   : $(wc -l < "$TMP" 2>/dev/null | tr -d ' ')"
while IFS='|' read -r pkg mode rel; do
    [ -n "$pkg" ] || continue
    target="$PSB_USER_DATA/$pkg/$rel"
    mounted=0
    for pid in $NS_LIST; do
        if psb_ns_is_mounted "$pid" "$target" 2>/dev/null; then
            mounted=$((mounted + 1))
        fi
    done
    printf '  %-28s %-30s mode=%-5s mounted=%s/%s\n' "$pkg" "$rel" "$mode" "$mounted" "$NS_COUNT"
done < "$TMP"
rm -f "$TMP"
if [ -f "$PSB_STATE" ]; then
    echo "状态记录   : $(wc -l < "$PSB_STATE" 2>/dev/null | tr -d ' ') 条"
else
    echo "状态记录   : 无"
fi
if [ -f "$PSB_LOG" ]; then
    echo "最近日志   :"
    tail -n 5 "$PSB_LOG" 2>/dev/null
fi
