#!/system/bin/sh
# Private SDK Blocker (Mount) - shared library.
# POSIX sh / Android mksh compatible (no bash arrays or [[ ]]).

: "${PSB_DATA_ROOT:=/data/adb/psb_mount}"
: "${PSB_USER_DATA:=/data/user/0}"
: "${PSB_PROC:=/proc}"
: "${PSB_CONFIG:=$PSB_DATA_ROOT/config.conf}"
: "${PSB_LOG:=$PSB_DATA_ROOT/logs/apply.log}"
: "${PSB_STATE:=$PSB_DATA_ROOT/state/targets.tsv}"
: "${PSB_DRY_RUN:=0}"
: "${PSB_ECHO:=1}"
: "${PSB_TEST_MODE:=0}"

psb_log() {
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
    [ -n "$ts" ] || ts=-
    [ -d "${PSB_LOG%/*}" ] || mkdir -p "${PSB_LOG%/*}" 2>/dev/null
    printf '%s %s\n' "$ts" "$*" >> "$PSB_LOG" 2>/dev/null
    if [ "$PSB_ECHO" = 1 ]; then
        printf '%s\n' "$*"
    fi
    return 0
}

psb_err() {
    psb_log "ERROR: $*"
    printf 'ERROR: %s\n' "$*" >&2
    return 0
}

psb_rotate_log() {
    local size
    [ -f "$PSB_LOG" ] || return 0
    size=$(wc -c < "$PSB_LOG" 2>/dev/null | tr -d ' ')
    case "$size" in
        ''|*[!0-9]*) return 0 ;;
    esac
    if [ "$size" -gt 262144 ]; then
        mv "$PSB_LOG" "$PSB_LOG.1" 2>/dev/null
        : > "$PSB_LOG"
    fi
    return 0
}

psb_init_dirs() {
    mkdir -p "$PSB_DATA_ROOT/state" "$PSB_DATA_ROOT/logs" "$PSB_DATA_ROOT/empty" 2>/dev/null
}

PSB_LOCKDIR=""
psb_acquire_lock() {
    local i owner
    mkdir -p "$PSB_DATA_ROOT/state" 2>/dev/null
    PSB_LOCKDIR="$PSB_DATA_ROOT/state/.lock"
    i=0
    while ! mkdir "$PSB_LOCKDIR" 2>/dev/null; do
        owner=$(cat "$PSB_LOCKDIR/pid" 2>/dev/null)
        if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then
            rm -rf "$PSB_LOCKDIR"
            continue
        fi
        i=$((i + 1))
        if [ "$i" -ge 30 ]; then
            psb_err "另一个实例正在运行（锁: $PSB_LOCKDIR）"
            PSB_LOCKDIR=""
            return 1
        fi
        sleep 1
    done
    printf '%s\n' "$$" > "$PSB_LOCKDIR/pid" 2>/dev/null
    trap 'psb_release_lock' EXIT INT TERM HUP
    return 0
}

psb_release_lock() {
    if [ -n "$PSB_LOCKDIR" ]; then
        rm -rf "$PSB_LOCKDIR" 2>/dev/null
        PSB_LOCKDIR=""
    fi
    return 0
}

psb_check_requirements() {
    local c
    [ "$PSB_TEST_MODE" = 1 ] && return 0
    for c in nsenter mount umount realpath awk grep sed tr date wc; do
        if ! command -v "$c" >/dev/null 2>&1; then
            psb_err "缺少必需命令: $c"
            return 1
        fi
    done
    return 0
}

psb_readlink() {
    readlink "$1" 2>/dev/null
}

# Android 15 的部分 ROM 把 zygote 的 comm 改成 main，实际名字在 cmdline 首个参数。
psb_proc_is_ns_daemon() {
    local pid="$1" comm="" cmd name
    IFS= read -r comm < "$PSB_PROC/$pid/comm" 2>/dev/null
    case "$comm" in
        zygote|zygote64|zygote_secondary|usap32|usap64)
            PSB_PROC_NAME="$comm"
            return 0
            ;;
        main|app_process|app_process64) ;;
        *) return 1 ;;
    esac
    cmd=$(tr '\0' '\n' < "$PSB_PROC/$pid/cmdline" 2>/dev/null | head -n 1)
    name=${cmd##*/}
    case "$name" in
        zygote|zygote64|zygote_secondary|usap32|usap64)
            PSB_PROC_NAME="$name"
            return 0
            ;;
    esac
    return 1
}

psb_list_ns_pids() {
    local d pid ns seen
    if [ -n "${PSB_NS_PIDS:-}" ]; then
        printf '%s\n' $PSB_NS_PIDS
        return 0
    fi
    seen=" "
    for d in "$PSB_PROC"/[0-9]*; do
        [ -r "$d/comm" ] || continue
        pid=${d##*/}
        psb_proc_is_ns_daemon "$pid" || continue
        ns=$(psb_readlink "$d/ns/mnt")
        [ -n "$ns" ] || continue
        case "$seen" in
            *" $ns "*) continue ;;
        esac
        seen="$seen$ns "
        printf '%s\n' "$pid"
    done
    return 0
}

psb_get_context() {
    local ctx
    ctx=$(ls -Zd "$1" 2>/dev/null | awk '{print $1}')
    case "$ctx" in
        ''|*' '*) return 1 ;;
        *:*:*) printf '%s\n' "$ctx" ;;
        *) return 1 ;;
    esac
}

psb_app_uid() {
    ls -nd "$1" 2>/dev/null | awk '{print $3}'
}

psb_realpath() {
    realpath "$1" 2>/dev/null
}

psb_chmod() {
    if command -v chmod >/dev/null 2>&1; then
        chmod "$@" 2>/dev/null || true
    fi
    return 0
}

psb_ns_is_mounted() {
    local pid="$1" target="$2"
    nsenter -t "$pid" -m -- awk -v p="$target" '$5 == p { found=1 } END { exit(found ? 0 : 1) }' /proc/self/mountinfo 2>/dev/null
}

psb_ns_bind_mount() {
    local pid="$1" src="$2" target="$3"
    nsenter -t "$pid" -m -- mount -o bind "$src" "$target" 2>>"$PSB_LOG"
}

psb_ns_mount_tmpfs() {
    local pid="$1" target="$2" appdir="$3" ctx
    if ! nsenter -t "$pid" -m -- mount -t tmpfs -o size=64k,mode=0555,nosuid,nodev tmpfs "$target" 2>>"$PSB_LOG"; then
        return 1
    fi
    if command -v chcon >/dev/null 2>&1; then
        ctx=$(psb_get_context "$appdir")
        if [ -n "$ctx" ]; then
            if ! nsenter -t "$pid" -m -- chcon "$ctx" "$target" 2>>"$PSB_LOG"; then
                psb_log "warn: tmpfs chcon 失败，应用将看到 EACCES（仍被拦截）: $target"
            fi
        fi
    fi
    return 0
}

psb_ns_umount() {
    local pid="$1" target="$2"
    if nsenter -t "$pid" -m -- umount "$target" 2>>"$PSB_LOG"; then
        return 0
    fi
    psb_log "warn: umount $target 失败，尝试 lazy 卸载"
    nsenter -t "$pid" -m -- umount -l "$target" 2>>"$PSB_LOG"
}

psb_force_stop() {
    local pkg="$1"
    if command -v am >/dev/null 2>&1; then
        if am force-stop --user 0 "$pkg" >/dev/null 2>&1; then
            psb_log "已 force-stop $pkg"
            return 0
        fi
    fi
    if command -v cmd >/dev/null 2>&1; then
        if cmd activity force-stop --user 0 "$pkg" >/dev/null 2>&1; then
            psb_log "已 force-stop $pkg"
            return 0
        fi
    fi
    psb_log "warn: force-stop $pkg 失败（应用可能需手动结束）"
    return 1
}

psb_validate_pkg() {
    case "$1" in
        [A-Za-z]*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        *[!A-Za-z0-9_.]*|*..*) return 1 ;;
        *.*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        .*|*.) return 1 ;;
    esac
    return 0
}

psb_validate_rel() {
    local rel="$1"
    [ -n "$rel" ] || return 1
    case "$rel" in
        /*|*/|*//*) return 1 ;;
        *[!A-Za-z0-9._/-]*) return 1 ;;
    esac
    case "/$rel/" in
        */../*|*/./*) return 1 ;;
    esac
    return 0
}

psb_trim() {
    local v="$1"
    while [ -n "$v" ]; do
        case "$v" in
            [[:space:]]*) v=${v#?} ;;
            *) break ;;
        esac
    done
    while [ -n "$v" ]; do
        case "$v" in
            *[[:space:]]) v=${v%?} ;;
            *) break ;;
        esac
    done
    printf '%s\n' "$v"
}

psb_parse_enabled_config() {
    local cfg="$1" out="$2" raw line lineno pkg rest enabled mode dirs rel
    : > "$out" || return 1
    if [ ! -f "$cfg" ]; then
        psb_err "配置不存在: $cfg"
        return 1
    fi
    lineno=0
    while IFS= read -r raw || [ -n "$raw" ]; do
        lineno=$((lineno + 1))
        line=$(printf '%s' "$raw" | tr -d '\r')
        line=$(psb_trim "$line")
        case "$line" in
            ''|'#'*) continue ;;
        esac
        case "$line" in
            *'|'*'|'*'|'*) ;;
            *)
                psb_log "config:$lineno 格式错误（需要 4 段）"
                continue
                ;;
        esac
        pkg=${line%%\|*}
        rest=${line#*\|}
        enabled=${rest%%\|*}
        rest=${rest#*\|}
        mode=${rest%%\|*}
        dirs=${rest#*\|}
        pkg=$(psb_trim "$pkg")
        enabled=$(psb_trim "$enabled")
        mode=$(psb_trim "$mode")
        dirs=$(psb_trim "$dirs")
        if ! psb_validate_pkg "$pkg"; then
            psb_log "config:$lineno 非法包名: $pkg"
            continue
        fi
        case "$enabled" in
            0|1) ;;
            *)
                psb_log "config:$lineno enabled 必须为 0/1: $enabled"
                continue
                ;;
        esac
        case "$mode" in
            empty|tmpfs) ;;
            *)
                psb_log "config:$lineno 非法模式: $mode"
                continue
                ;;
        esac
        [ "$enabled" = 1 ] || continue
        if [ -z "$dirs" ]; then
            psb_log "config:$lineno 已启用但没有目录"
            continue
        fi
        for rel in $dirs; do
            if psb_validate_rel "$rel"; then
                printf '%s|%s|%s\n' "$pkg" "$mode" "$rel" >> "$out"
            else
                psb_log "config:$lineno 非法相对目录: $rel"
            fi
        done
    done < "$cfg"
    return 0
}

# Sets RT_OK, RT_APP_DIR, RT_TARGET, RT_TYPE, RT_CREATED.
psb_resolve_target() {
    local pkg="$1" rel="$2" oldfile="$3" appdir uid parent canon_app canon_parent leaf target type existed old_created created
    RT_OK=0
    RT_APP_DIR=""
    RT_TARGET=""
    RT_TYPE=""
    RT_CREATED=0
    appdir="$PSB_USER_DATA/$pkg"
    if [ ! -d "$appdir" ] || [ -L "$appdir" ]; then
        psb_log "skip $pkg/$rel: 应用数据目录不存在"
        return 1
    fi
    uid=$(psb_app_uid "$appdir")
    case "$uid" in
        ''|*[!0-9]*) uid=0 ;;
    esac
    if [ "$uid" -lt 10000 ]; then
        psb_log "skip $pkg/$rel: uid=$uid 疑似系统应用"
        return 1
    fi
    case "$rel" in
        */*) parent="$appdir/${rel%/*}" ;;
        *) parent="$appdir" ;;
    esac
    if [ ! -d "$parent" ] || [ -L "$parent" ]; then
        psb_log "skip $pkg/$rel: 父目录不存在或为符号链接"
        return 1
    fi
    canon_parent=$(psb_realpath "$parent")
    if [ -z "$canon_parent" ] || [ "$canon_parent" != "$parent" ]; then
        psb_log "skip $pkg/$rel: 父目录路径含符号链接"
        return 1
    fi
    case "$canon_parent" in
        "$appdir"|"$appdir"/*) ;;
        *)
            psb_log "skip $pkg/$rel: 目标逃出应用数据目录"
            return 1
            ;;
    esac
    leaf=${rel##*/}
    target="$parent/$leaf"
    if [ -L "$target" ]; then
        psb_log "skip $pkg/$rel: 目标是符号链接"
        return 1
    fi
    existed=1
    if [ -d "$target" ]; then
        type=dir
    elif [ -f "$target" ]; then
        type=file
    elif [ -e "$target" ]; then
        psb_log "skip $pkg/$rel: 目标不是目录或普通文件"
        return 1
    else
        type=dir
        existed=0
    fi
    old_created=0
    if [ -n "$oldfile" ] && [ -f "$oldfile" ]; then
        old_created=$(awk -F'|' -v p="$pkg" -v r="$rel" '$1 == p && $2 == r { print $5; exit }' "$oldfile")
    fi
    if [ "$existed" = 0 ]; then
        created=1
    elif [ "$old_created" = 1 ]; then
        created=1
    else
        created=0
    fi
    RT_OK=1
    RT_APP_DIR="$appdir"
    RT_TARGET="$target"
    RT_TYPE="$type"
    RT_CREATED="$created"
    return 0
}

psb_state_field() {
    local pkg="$1" rel="$2" field="$3" file="$4"
    [ -f "$file" ] || return 0
    awk -F'|' -v p="$pkg" -v r="$rel" -v f="$field" '$1 == p && $2 == r { print $f; exit }' "$file"
}

# Prepares the root-owned empty directory/file source. Sets PSB_SRC.
psb_ensure_source() {
    local pkg="$1" appdir="$2" type="$3" base ctx
    base="$PSB_DATA_ROOT/empty/$pkg"
    if [ "$type" = file ]; then
        PSB_SRC="$base/file"
    else
        PSB_SRC="$base/dir"
    fi
    if [ "$PSB_DRY_RUN" = 1 ]; then
        psb_log "DRY-RUN would prepare source: $PSB_SRC ($type)"
        return 0
    fi
    if [ "$type" = file ]; then
        if [ -e "$PSB_SRC" ] && [ ! -f "$PSB_SRC" ]; then
            psb_err "源路径类型冲突: $PSB_SRC"
            return 1
        fi
        mkdir -p "$base" 2>/dev/null || { psb_err "无法创建源目录: $base"; return 1; }
        if [ ! -f "$PSB_SRC" ]; then
            : > "$PSB_SRC" 2>/dev/null || { psb_err "无法创建空文件源: $PSB_SRC"; return 1; }
        fi
        psb_chmod 0444 "$PSB_SRC"
    else
        if [ -e "$PSB_SRC" ] && [ ! -d "$PSB_SRC" ]; then
            psb_err "源路径类型冲突: $PSB_SRC"
            return 1
        fi
        mkdir -p "$base" 2>/dev/null || { psb_err "无法创建源目录: $base"; return 1; }
        if [ ! -d "$PSB_SRC" ]; then
            mkdir "$PSB_SRC" 2>/dev/null || { psb_err "无法创建空目录源: $PSB_SRC"; return 1; }
        fi
        psb_chmod 0555 "$PSB_SRC"
    fi
    if command -v chcon >/dev/null 2>&1; then
        ctx=$(psb_get_context "$appdir")
        if [ -n "$ctx" ]; then
            chcon "$ctx" "$PSB_SRC" 2>/dev/null || psb_log "warn: chcon 源失败（仍受 root 属主权限保护）: $PSB_SRC"
        fi
    fi
    return 0
}

psb_add_changed_pkg() {
    local pkg="$1" file="$2"
    [ -f "$file" ] || : > "$file"
    grep -Fxq "$pkg" "$file" 2>/dev/null || printf '%s\n' "$pkg" >> "$file"
}

psb_do_mount() {
    local pid="$1" mode="$2" type="$3" target="$4" appdir="$5" src="$6"
    if [ "$type" = file ]; then
        psb_ns_bind_mount "$pid" "$src" "$target"
    elif [ "$mode" = tmpfs ]; then
        psb_ns_mount_tmpfs "$pid" "$target" "$appdir"
    else
        psb_ns_bind_mount "$pid" "$src" "$target"
    fi
}

psb_apply_inner() {
    local CONFIG TMP OLD_STATE NS_LIST key pkg mode rel created target appdir src
    local type old_mode old_type pid out_rc
    psb_check_requirements || return 1
    CONFIG="$PSB_CONFIG"
    if [ ! -f "$CONFIG" ]; then
        psb_err "配置文件不存在: $CONFIG"
        return 1
    fi
    psb_init_dirs || { psb_err "无法创建数据目录: $PSB_DATA_ROOT"; return 1; }
    psb_rotate_log
    TMP="$PSB_DATA_ROOT/state/tmp.$$"
    rm -rf "$TMP"
    mkdir -p "$TMP" || { psb_err "无法创建临时目录: $TMP"; return 1; }
    OLD_STATE="$TMP/old.tsv"
    if [ -f "$PSB_STATE" ]; then
        tr -d '\r' < "$PSB_STATE" | grep -v '^[[:space:]]*$' > "$OLD_STATE" 2>/dev/null
        [ -f "$OLD_STATE" ] || : > "$OLD_STATE"
    else
        : > "$OLD_STATE"
    fi
    if ! psb_parse_enabled_config "$CONFIG" "$TMP/cfg.tsv"; then
        rm -rf "$TMP"
        return 1
    fi
    mkdir -p "$PSB_DATA_ROOT/state" "$PSB_DATA_ROOT/empty" "$PSB_DATA_ROOT/logs" 2>/dev/null
    NS_LIST=$(psb_list_ns_pids)
    : > "$TMP/keys.tsv"
    : > "$TMP/plan.tsv"
    : > "$TMP/changed.tsv"
    : > "$TMP/new_state.tsv"
    PSB_ERRORS=0

    if [ ! -s "$TMP/cfg.tsv" ] && [ ! -s "$OLD_STATE" ]; then
        psb_log "配置中没有启用项，无挂载需要处理"
        if [ "$PSB_DRY_RUN" != 1 ]; then
            : > "$PSB_STATE"
        fi
        rm -rf "$TMP"
        return 0
    fi
    if [ -z "$NS_LIST" ]; then
        psb_err "未找到 zygote/usap 挂载命名空间，无法应用挂载"
        rm -rf "$TMP"
        return 1
    fi

    # Plan phase: validate/resolve all enabled targets.
    while IFS='|' read -r pkg mode rel; do
        [ -n "$pkg" ] || continue
        key="$pkg|$rel"
        if grep -Fxq "$key" "$TMP/keys.tsv" 2>/dev/null; then
            psb_log "warn: 重复配置项已忽略: $key"
            continue
        fi
        if ! psb_resolve_target "$pkg" "$rel" "$OLD_STATE"; then
            PSB_ERRORS=$((PSB_ERRORS + 1))
            continue
        fi
        printf '%s|%s\n' "$pkg" "$rel" >> "$TMP/keys.tsv"
        printf '%s|%s|%s|%s|%s|%s\n' "$pkg" "$mode" "$rel" "$RT_TYPE" "$RT_CREATED" "$RT_TARGET" >> "$TMP/plan.tsv"
    done < "$TMP/cfg.tsv"

    # Execute enabled targets.
    while IFS='|' read -r pkg mode rel type created target; do
        [ -n "$pkg" ] || continue
        appdir="$PSB_USER_DATA/$pkg"
        if [ ! -e "$target" ] && [ ! -L "$target" ]; then
            if [ "$PSB_DRY_RUN" = 1 ]; then
                psb_log "DRY-RUN would create placeholder dir: $target"
            else
                if mkdir "$target" 2>/dev/null; then
                    psb_log "已创建空占位目录: $target"
                else
                    psb_err "无法创建占位目录（父目录可能已变化）: $target"
                    PSB_ERRORS=$((PSB_ERRORS + 1))
                    continue
                fi
            fi
        fi
        if [ "$PSB_DRY_RUN" != 1 ]; then
            printf '%s|%s|%s|%s|%s\n' "$pkg" "$rel" "$mode" "$type" "$created" >> "$TMP/new_state.tsv"
        fi

        old_mode=$(psb_state_field "$pkg" "$rel" 3 "$OLD_STATE")
        old_type=$(psb_state_field "$pkg" "$rel" 4 "$OLD_STATE")
        if [ -n "$old_mode" ] && { [ "$old_mode" != "$mode" ] || [ "$old_type" != "$type" ]; }; then
            psb_log "目标模式/类型变化: $pkg/$rel ($old_mode/$old_type -> $mode/$type)"
            for pid in $NS_LIST; do
                if psb_ns_is_mounted "$pid" "$target"; then
                    if [ "$PSB_DRY_RUN" = 1 ]; then
                        psb_log "DRY-RUN would umount ns=$pid target=$target"
                    else
                        if psb_ns_umount "$pid" "$target"; then
                            psb_add_changed_pkg "$pkg" "$TMP/changed.tsv"
                            psb_log "已卸载旧挂载 ns=$pid target=$target"
                        else
                            psb_err "模式切换卸载失败 ns=$pid target=$target"
                            PSB_ERRORS=$((PSB_ERRORS + 1))
                        fi
                    fi
                fi
            done
        fi

        src=""
        if [ "$type" = file ] || [ "$mode" = empty ]; then
            if psb_ensure_source "$pkg" "$appdir" "$type"; then
                src="$PSB_SRC"
            else
                PSB_ERRORS=$((PSB_ERRORS + 1))
                psb_err "源准备失败，跳过挂载: $pkg/$rel"
                continue
            fi
        fi

        for pid in $NS_LIST; do
            if psb_ns_is_mounted "$pid" "$target"; then
                continue
            fi
            if [ "$PSB_DRY_RUN" = 1 ]; then
                if [ "$type" = file ] || [ "$mode" = empty ]; then
                    psb_log "DRY-RUN would bind-mount $src -> $target (ns=$pid)"
                else
                    psb_log "DRY-RUN would mount tmpfs -> $target (ns=$pid)"
                fi
                continue
            fi
            if psb_do_mount "$pid" "$mode" "$type" "$target" "$appdir" "$src"; then
                psb_add_changed_pkg "$pkg" "$TMP/changed.tsv"
                psb_log "已挂载 ns=$pid target=$target mode=$mode type=$type"
            else
                PSB_ERRORS=$((PSB_ERRORS + 1))
                psb_err "挂载失败 ns=$pid target=$target mode=$mode type=$type"
            fi
        done
    done < "$TMP/plan.tsv"

    # Cleanup old entries that are no longer enabled/resolved.
    while IFS='|' read -r pkg rel old_mode old_type created; do
        [ -n "$pkg" ] || continue
        key="$pkg|$rel"
        if grep -Fxq "$key" "$TMP/keys.tsv" 2>/dev/null; then
            continue
        fi
        target="$PSB_USER_DATA/$pkg/$rel"
        unmount_ok=1
        for pid in $NS_LIST; do
            if psb_ns_is_mounted "$pid" "$target"; then
                if [ "$PSB_DRY_RUN" = 1 ]; then
                    psb_log "DRY-RUN would umount ns=$pid target=$target"
                else
                    if psb_ns_umount "$pid" "$target"; then
                        psb_add_changed_pkg "$pkg" "$TMP/changed.tsv"
                        psb_log "已卸载 ns=$pid target=$target（已禁用或移除）"
                    else
                        unmount_ok=0
                        PSB_ERRORS=$((PSB_ERRORS + 1))
                        psb_err "卸载失败 ns=$pid target=$target"
                    fi
                fi
            fi
        done
        if [ "$PSB_DRY_RUN" = 1 ]; then
            if [ "$created" = 1 ]; then
                psb_log "DRY-RUN would rmdir created placeholder if empty: $target"
            fi
            continue
        fi
        if [ "$unmount_ok" = 1 ]; then
            if [ "$created" = 1 ] && [ -d "$target" ] && [ ! -L "$target" ]; then
                if rmdir "$target" 2>/dev/null; then
                    psb_log "已移除空占位目录: $target"
                else
                    psb_log "占位目录非空或无法移除，保留: $target"
                fi
            fi
        else
            printf '%s|%s|%s|%s|%s\n' "$pkg" "$rel" "$old_mode" "$old_type" "$created" >> "$TMP/new_state.tsv"
        fi
    done < "$OLD_STATE"

    if [ -s "$TMP/changed.tsv" ]; then
        while IFS= read -r pkg; do
            [ -n "$pkg" ] || continue
            if [ "$PSB_DRY_RUN" = 1 ]; then
                psb_log "DRY-RUN would force-stop $pkg"
            else
                psb_force_stop "$pkg" || PSB_ERRORS=$((PSB_ERRORS + 1))
            fi
        done < "$TMP/changed.tsv"
    fi

    if [ "$PSB_DRY_RUN" = 1 ]; then
        psb_log "DRY-RUN 结束：未修改挂载与状态（errors=$PSB_ERRORS）"
    else
        mv "$TMP/new_state.tsv" "$PSB_STATE" 2>/dev/null || {
            psb_err "写入状态失败: $PSB_STATE"
            PSB_ERRORS=$((PSB_ERRORS + 1))
        }
        psb_log "apply 结束：errors=$PSB_ERRORS"
    fi
    rm -rf "$TMP"
    [ "$PSB_ERRORS" -eq 0 ]
}

psb_restore_inner() {
    local TMP NS_LIST key pkg rel mode type created target pid unmount_ok CONFIG
    psb_check_requirements || return 1
    psb_init_dirs || { psb_err "无法创建数据目录: $PSB_DATA_ROOT"; return 1; }
    psb_rotate_log
    TMP="$PSB_DATA_ROOT/state/tmp_restore.$$"
    rm -rf "$TMP"
    mkdir -p "$TMP" || { psb_err "无法创建临时目录: $TMP"; return 1; }
    : > "$TMP/keys.tsv"
    : > "$TMP/restore.tsv"
    : > "$TMP/changed.tsv"
    PSB_ERRORS=0

    if [ -f "$PSB_STATE" ]; then
        while IFS='|' read -r pkg rel mode type created; do
            [ -n "$pkg" ] || continue
            key="$pkg|$rel"
            if ! grep -Fxq "$key" "$TMP/keys.tsv" 2>/dev/null; then
                printf '%s|%s|%s\n' "$pkg" "$rel" "$created" >> "$TMP/restore.tsv"
                printf '%s\n' "$key" >> "$TMP/keys.tsv"
            fi
        done < "$PSB_STATE"
    fi

    CONFIG="$PSB_CONFIG"
    if [ -f "$CONFIG" ]; then
        if psb_parse_enabled_config "$CONFIG" "$TMP/cfg.tsv" 2>/dev/null; then
            while IFS='|' read -r pkg mode rel; do
                [ -n "$pkg" ] || continue
                key="$pkg|$rel"
                if ! grep -Fxq "$key" "$TMP/keys.tsv" 2>/dev/null; then
                    printf '%s|%s|0\n' "$pkg" "$rel" >> "$TMP/restore.tsv"
                    printf '%s\n' "$key" >> "$TMP/keys.tsv"
                fi
            done < "$TMP/cfg.tsv"
        fi
    fi

    NS_LIST=$(psb_list_ns_pids)
    if [ -z "$NS_LIST" ] && [ -s "$TMP/restore.tsv" ]; then
        psb_err "未找到 zygote/usap 命名空间，无法卸载"
        rm -rf "$TMP"
        return 1
    fi

    while IFS='|' read -r pkg rel created; do
        [ -n "$pkg" ] || continue
        target="$PSB_USER_DATA/$pkg/$rel"
        unmount_ok=1
        for pid in $NS_LIST; do
            if psb_ns_is_mounted "$pid" "$target"; then
                if [ "$PSB_DRY_RUN" = 1 ]; then
                    psb_log "DRY-RUN would umount ns=$pid target=$target"
                else
                    if psb_ns_umount "$pid" "$target"; then
                        psb_add_changed_pkg "$pkg" "$TMP/changed.tsv"
                        psb_log "已卸载 ns=$pid target=$target"
                    else
                        unmount_ok=0
                        PSB_ERRORS=$((PSB_ERRORS + 1))
                        psb_err "卸载失败 ns=$pid target=$target"
                    fi
                fi
            fi
        done
        if [ "$PSB_DRY_RUN" != 1 ] && [ "$unmount_ok" = 1 ] && [ "$created" = 1 ]; then
            if [ -d "$target" ] && [ ! -L "$target" ]; then
                if rmdir "$target" 2>/dev/null; then
                    psb_log "已移除空占位目录: $target"
                else
                    psb_log "占位目录非空或无法移除，保留: $target"
                fi
            fi
        fi
    done < "$TMP/restore.tsv"

    if [ -s "$TMP/changed.tsv" ]; then
        while IFS= read -r pkg; do
            [ -n "$pkg" ] || continue
            if [ "$PSB_DRY_RUN" = 1 ]; then
                psb_log "DRY-RUN would force-stop $pkg"
            else
                psb_force_stop "$pkg" || PSB_ERRORS=$((PSB_ERRORS + 1))
            fi
        done < "$TMP/changed.tsv"
    fi

    if [ "$PSB_DRY_RUN" = 1 ]; then
        psb_log "DRY-RUN restore 结束：未修改挂载与状态（errors=$PSB_ERRORS）"
    elif [ "$PSB_ERRORS" -eq 0 ]; then
        : > "$PSB_STATE"
        psb_log "restore 结束：已恢复正常状态"
    else
        psb_log "restore 有失败项，保留状态文件以便下次重试（errors=$PSB_ERRORS）"
    fi
    rm -rf "$TMP"
    [ "$PSB_ERRORS" -eq 0 ]
}

psb_apply_main() {
    local rc
    case "${1:-}" in
        --dry-run) PSB_DRY_RUN=1 ;;
    esac
    if [ "$PSB_DRY_RUN" != 1 ]; then
        psb_init_dirs || { psb_err "无法创建数据目录: $PSB_DATA_ROOT"; return 1; }
    else
        mkdir -p "$PSB_DATA_ROOT/state" 2>/dev/null
    fi
    psb_acquire_lock || return 1
    psb_apply_inner
    rc=$?
    psb_release_lock
    return $rc
}

psb_restore_main() {
    local rc
    case "${1:-}" in
        --dry-run) PSB_DRY_RUN=1 ;;
    esac
    psb_init_dirs || { psb_err "无法创建数据目录: $PSB_DATA_ROOT"; return 1; }
    psb_acquire_lock || return 1
    psb_restore_inner
    rc=$?
    psb_release_lock
    return $rc
}

psb_wait_boot() {
    local i
    i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
        i=$((i + 1))
        if [ "$i" -ge "${PSB_BOOT_TIMEOUT:-180}" ]; then
            return 1
        fi
        sleep 1
    done
    return 0
}

psb_wait_unlock() {
    local i ce
    i=0
    while [ "$i" -lt "${PSB_UNLOCK_TIMEOUT:-300}" ]; do
        ce=$(getprop sys.user.0.ce_available 2>/dev/null)
        if [ "$ce" = "true" ] || [ -d "$PSB_USER_DATA/com.android.settings" ]; then
            return 0
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}
