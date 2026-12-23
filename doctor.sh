#!/system/bin/sh
case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"

echo "== 路径 =="
echo "MODDIR       : $MODDIR"
echo "PSB_DATA_ROOT: $PSB_DATA_ROOT"
echo "PSB_USER_DATA: $PSB_USER_DATA"
echo "config       : $PSB_CONFIG"
echo "state        : $PSB_STATE"
echo "log          : $PSB_LOG"

echo "== 命令 =="
for c in nsenter mount umount am cmd chcon getenforce realpath pidof getprop awk grep; do
    printf '%-12s' "$c"
    command -v "$c" 2>/dev/null || echo "--"
done

echo "== SELinux =="
if command -v getenforce >/dev/null 2>&1; then
    getenforce 2>/dev/null
else
    echo "getenforce 不存在"
fi

echo "== zygote/usap 命名空间 =="
for pid in $(psb_list_ns_pids); do
    comm=$(cat "$PSB_PROC/$pid/comm" 2>/dev/null)
    cmd=$(tr '\0' ' ' < "$PSB_PROC/$pid/cmdline" 2>/dev/null)
    ns=$(psb_readlink "$PSB_PROC/$pid/ns/mnt")
    echo "pid=$pid comm=$comm cmd=$cmd ns=$ns"
done

echo "== 状态文件 =="
if [ -f "$PSB_STATE" ]; then
    echo "$(wc -l < "$PSB_STATE" 2>/dev/null | tr -d ' ') 条"
else
    echo "不存在"
fi

echo "== 最近日志 =="
tail -n 15 "$PSB_LOG" 2>/dev/null || true

echo "== 最近的 SELinux 拒绝（如有） =="
dmesg 2>/dev/null | grep -i 'avc:.*denied' | tail -n 10 || true
