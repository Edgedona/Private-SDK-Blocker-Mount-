#!/system/bin/sh
# Machine-readable backend for the KernelSU WebUI.
# All arguments are validated here again; the page never passes raw shell text.

case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *) MODDIR="." ;;
esac
. "$MODDIR/lib.sh"
PSB_ECHO=0
WEBUI_TMP=""
WEBUI_CR=$(printf '\r')
WEBUI_TRIMMED=""

webui_json_set() {
    case "$1" in
        *\\*|*\"*|*'
'*)
            WEBUI_JSON=$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' ')
            ;;
        *)
            WEBUI_JSON=$1
            ;;
    esac
}

webui_json_escape() {
    webui_json_set "$1"
    printf '%s' "$WEBUI_JSON"
}

webui_fail() {
    printf '{"ok":false,"error":"%s"}\n' "$(webui_json_escape "$1")"
    return 1
}

webui_cleanup() {
    psb_release_lock 2>/dev/null
    if [ -n "${WEBUI_TMP:-}" ]; then
        rm -rf "$WEBUI_TMP" 2>/dev/null
    fi
    return 0
}

webui_init() {
    mkdir -p "$PSB_DATA_ROOT/state" 2>/dev/null
    WEBUI_TMP="$PSB_DATA_ROOT/state/.webui.$$"
    rm -rf "$WEBUI_TMP" 2>/dev/null
    mkdir -p "$WEBUI_TMP" 2>/dev/null || return 1
    trap 'webui_cleanup' EXIT INT TERM HUP
    return 0
}

webui_lock() {
    psb_acquire_lock || return 1
    trap 'webui_cleanup' EXIT INT TERM HUP
    return 0
}

webui_version() {
    local v
    v=$(awk -F= '$1 == "version" { print $2; exit }' "$MODDIR/module.prop" 2>/dev/null | tr -d '\r ')
    [ -n "$v" ] || v="unknown"
    printf '%s' "$v"
}

webui_trim() {
    psb_trim "$1"
}

webui_trim_set() {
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
    WEBUI_TRIMMED=$v
}

# Parses one preset line into WEBUI_P_NAME / _PKG / _DEFAULT / _DIRS / _NOTE.
webui_parse_preset() {
    local line name rest pkg default dirs note rel
    line=$1
    case "$line" in *"$WEBUI_CR") line=${line%"$WEBUI_CR"} ;; esac
    webui_trim_set "$line"; line=$WEBUI_TRIMMED
    case "$line" in
        ''|'#'*) return 1 ;;
    esac
    case "$line" in
        *'|'*'|'*'|'*'|'*) ;;
        *) return 1 ;;
    esac
    name=${line%%\|*}
    rest=${line#*\|}
    pkg=${rest%%\|*}
    rest=${rest#*\|}
    default=${rest%%\|*}
    rest=${rest#*\|}
    dirs=${rest%%\|*}
    note=${rest#*\|}
    webui_trim_set "$name"; name=$WEBUI_TRIMMED
    webui_trim_set "$pkg"; pkg=$WEBUI_TRIMMED
    webui_trim_set "$default"; default=$WEBUI_TRIMMED
    webui_trim_set "$dirs"; dirs=$WEBUI_TRIMMED
    webui_trim_set "$note"; note=$WEBUI_TRIMMED
    [ -n "$name" ] || return 1
    psb_validate_pkg "$pkg" || return 1
    case "$default" in 0|1) ;; *) return 1 ;; esac
    [ -n "$dirs" ] || return 1
    for rel in $dirs; do
        psb_validate_rel "$rel" || return 1
    done
    WEBUI_P_NAME="$name"
    WEBUI_P_PKG="$pkg"
    WEBUI_P_DEFAULT="$default"
    WEBUI_P_DIRS="$dirs"
    WEBUI_P_NOTE="$note"
    return 0
}

# Parses one config data line into WEBUI_L_PKG / WEBUI_L_ENABLED / WEBUI_L_MODE / WEBUI_L_DIRS.
webui_parse_line() {
    local line pkg rest enabled mode dirs
    line=$1
    case "$line" in *"$WEBUI_CR") line=${line%"$WEBUI_CR"} ;; esac
    webui_trim_set "$line"; line=$WEBUI_TRIMMED
    case "$line" in
        ''|'#'*) return 1 ;;
    esac
    case "$line" in
        *'|'*'|'*'|'*) ;;
        *) return 1 ;;
    esac
    pkg=${line%%\|*}
    rest=${line#*\|}
    enabled=${rest%%\|*}
    rest=${rest#*\|}
    mode=${rest%%\|*}
    dirs=${rest#*\|}
    webui_trim_set "$pkg"; pkg=$WEBUI_TRIMMED
    webui_trim_set "$enabled"; enabled=$WEBUI_TRIMMED
    webui_trim_set "$mode"; mode=$WEBUI_TRIMMED
    webui_trim_set "$dirs"; dirs=$WEBUI_TRIMMED
    psb_validate_pkg "$pkg" || return 1
    case "$enabled" in 0|1) ;; *) return 1 ;; esac
    case "$mode" in empty|tmpfs) ;; *) return 1 ;; esac
    [ -n "$dirs" ] || return 1
    WEBUI_L_PKG="$pkg"
    WEBUI_L_ENABLED="$enabled"
    WEBUI_L_MODE="$mode"
    WEBUI_L_DIRS="$dirs"
    return 0
}

webui_target_exists() {
    local want_pkg="$1" want_rel="$2" raw d
    [ -f "$PSB_CONFIG" ] || return 1
    while IFS= read -r raw || [ -n "$raw" ]; do
        webui_parse_line "$raw" || continue
        [ "$WEBUI_L_PKG" = "$want_pkg" ] || continue
        for d in $WEBUI_L_DIRS; do
            [ "$d" = "$want_rel" ] && return 0
        done
    done < "$PSB_CONFIG"
    return 1
}

# Collects all valid rows for one package into WEBUI_C_* globals.
# The first row's enabled/mode wins; directories are de-duplicated in order.
webui_collect_pkg() {
    local want="$1" raw d first=1
    WEBUI_C_FOUND=0
    WEBUI_C_ENABLED=0
    WEBUI_C_MODE=empty
    WEBUI_C_DIRS=""
    [ -f "$PSB_CONFIG" ] || return 0
    while IFS= read -r raw || [ -n "$raw" ]; do
        webui_parse_line "$raw" || continue
        [ "$WEBUI_L_PKG" = "$want" ] || continue
        if [ "$first" = 1 ]; then
            WEBUI_C_FOUND=1
            WEBUI_C_ENABLED="$WEBUI_L_ENABLED"
            WEBUI_C_MODE="$WEBUI_L_MODE"
            first=0
        fi
        for d in $WEBUI_L_DIRS; do
            psb_validate_rel "$d" || continue
            case " $WEBUI_C_DIRS " in
                *" $d "*) ;;
                *) WEBUI_C_DIRS="${WEBUI_C_DIRS:+$WEBUI_C_DIRS }$d" ;;
            esac
        done
    done < "$PSB_CONFIG"
    return 0
}

# Replaces every row for pkg with one canonical row. Empty dirs removes the package.
webui_rewrite_pkg() {
    local pkg="$1" enabled="$2" mode="$3" dirs="$4"
    local raw tmpf="$WEBUI_TMP/config.pkg" inserted=0
    : > "$tmpf" || { webui_fail "无法创建临时配置"; return 1; }
    if [ -f "$PSB_CONFIG" ]; then
        while IFS= read -r raw || [ -n "$raw" ]; do
            if webui_parse_line "$raw" && [ "$WEBUI_L_PKG" = "$pkg" ]; then
                if [ "$inserted" = 0 ] && [ -n "$dirs" ]; then
                    printf '%s|%s|%s|%s\n' "$pkg" "$enabled" "$mode" "$dirs" >> "$tmpf"
                fi
                inserted=1
                continue
            fi
            printf '%s\n' "$raw" >> "$tmpf"
        done < "$PSB_CONFIG"
    fi
    if [ "$inserted" = 0 ] && [ -n "$dirs" ]; then
        if [ ! -s "$tmpf" ]; then
            printf '# Private SDK Blocker (Mount) 配置\n' >> "$tmpf"
        fi
        printf '%s|%s|%s|%s\n' "$pkg" "$enabled" "$mode" "$dirs" >> "$tmpf"
    fi
    psb_chmod 0600 "$tmpf"
    mv "$tmpf" "$PSB_CONFIG" || { webui_fail "保存配置失败"; return 1; }
    return 0
}

webui_status() {
    local enabled_file="$WEBUI_TMP/enabled.tsv" state_count=0 ns_list ns_count=0
    local first pkg mode rel target mounted exists pid type created
    if [ -f "$PSB_CONFIG" ]; then
        psb_parse_enabled_config "$PSB_CONFIG" "$enabled_file" 2>/dev/null || : > "$enabled_file"
    else
        : > "$enabled_file"
    fi
    [ -f "$PSB_STATE" ] && state_count=$(wc -l < "$PSB_STATE" 2>/dev/null | tr -d ' ')
    ns_list=$(psb_list_ns_pids)
    for pid in $ns_list; do
        ns_count=$((ns_count + 1))
    done
    local enabled_count
    enabled_count=$(wc -l < "$enabled_file" 2>/dev/null | tr -d ' ')
    local cfg_exists=false
    [ -f "$PSB_CONFIG" ] && cfg_exists=true

    printf '{"ok":true,"version":"%s","module_dir":"%s","data_root":"%s","config":"%s","config_exists":%s,' \
        "$(webui_json_escape "$(webui_version)")" \
        "$(webui_json_escape "$MODDIR")" \
        "$(webui_json_escape "$PSB_DATA_ROOT")" \
        "$(webui_json_escape "$PSB_CONFIG")" \
        "$cfg_exists"
    printf '"ns_count":%s,"enabled_count":%s,"state_count":%s,"ns_pids":[' "$ns_count" "$enabled_count" "$state_count"
    first=1
    for pid in $ns_list; do
        [ "$first" = 1 ] || printf ','
        first=0
        printf '"%s"' "$(webui_json_escape "$pid")"
    done
    printf '],"targets":['
    first=1
    while IFS='|' read -r pkg mode rel; do
        [ -n "$pkg" ] || continue
        target="$PSB_USER_DATA/$pkg/$rel"
        mounted=0
        for pid in $ns_list; do
            if psb_ns_is_mounted "$pid" "$target" 2>/dev/null; then
                mounted=$((mounted + 1))
            fi
        done
        exists=false
        [ -e "$target" ] && exists=true
        [ "$first" = 1 ] || printf ','
        first=0
        printf '{"pkg":"%s","rel":"%s","mode":"%s","mounted":%s,"exists":%s}' \
            "$(webui_json_escape "$pkg")" "$(webui_json_escape "$rel")" "$(webui_json_escape "$mode")" "$mounted" "$exists"
    done < "$enabled_file"
    printf '],"state_targets":['
    first=1
    if [ -f "$PSB_STATE" ]; then
        while IFS='|' read -r pkg rel mode type created; do
            [ -n "$pkg" ] || continue
            target="$PSB_USER_DATA/$pkg/$rel"
            mounted=0
            for pid in $ns_list; do
                if psb_ns_is_mounted "$pid" "$target" 2>/dev/null; then
                    mounted=$((mounted + 1))
                fi
            done
            [ "$first" = 1 ] || printf ','
            first=0
            printf '{"pkg":"%s","rel":"%s","mode":"%s","type":"%s","created":%s,"mounted":%s}' \
                "$(webui_json_escape "$pkg")" "$(webui_json_escape "$rel")" "$(webui_json_escape "$mode")" \
                "$(webui_json_escape "$type")" "$created" "$mounted"
        done < "$PSB_STATE"
    fi
    printf ']}\n'
    return 0
}

webui_config() {
    local raw pkg seen="" first=1 first_rel=1 d en
    printf '{"ok":true,"rows":['
    if [ -f "$PSB_CONFIG" ]; then
        while IFS= read -r raw || [ -n "$raw" ]; do
            webui_parse_line "$raw" || continue
            pkg="$WEBUI_L_PKG"
            case " $seen " in
                *" $pkg "*) continue ;;
            esac
            seen="${seen:+$seen }$pkg"
            webui_collect_pkg "$pkg"
            [ "$WEBUI_C_FOUND" = 1 ] && [ -n "$WEBUI_C_DIRS" ] || continue
            if [ "$WEBUI_C_ENABLED" = 1 ]; then en=true; else en=false; fi
            [ "$first" = 1 ] || printf ','
            first=0
            printf '{"pkg":"%s","enabled":%s,"mode":"%s","dirs":"%s","rels":[' \
                "$(webui_json_escape "$pkg")" "$en" "$(webui_json_escape "$WEBUI_C_MODE")" \
                "$(webui_json_escape "$WEBUI_C_DIRS")"
            first_rel=1
            for d in $WEBUI_C_DIRS; do
                [ "$first_rel" = 1 ] || printf ','
                first_rel=0
                printf '"%s"' "$(webui_json_escape "$d")"
            done
            printf ']}'
        done < "$PSB_CONFIG"
    fi
    printf ']}\n'
    return 0
}

webui_presets() {
    local raw rel first=1 first_rel=1 installed default_json existing missing
    local ename epkg edirs enote erel
    printf '{"ok":true,"presets":['
    if [ -f "$MODDIR/presets.conf" ]; then
        while IFS= read -r raw || [ -n "$raw" ]; do
            webui_parse_preset "$raw" || continue
            installed=false
            if [ -d "$PSB_USER_DATA/$WEBUI_P_PKG" ] && [ ! -L "$PSB_USER_DATA/$WEBUI_P_PKG" ]; then
                installed=true
            fi
            existing=""
            missing=""
            for rel in $WEBUI_P_DIRS; do
                if [ -d "$PSB_USER_DATA/$WEBUI_P_PKG/$rel" ] && [ ! -L "$PSB_USER_DATA/$WEBUI_P_PKG/$rel" ]; then
                    existing="$existing $rel"
                else
                    missing="$missing $rel"
                fi
            done
            if [ "$WEBUI_P_DEFAULT" = 1 ]; then default_json=true; else default_json=false; fi
            [ "$first" = 1 ] || printf ','
            first=0
            webui_json_set "$WEBUI_P_NAME"; ename=$WEBUI_JSON
            webui_json_set "$WEBUI_P_PKG"; epkg=$WEBUI_JSON
            webui_json_set "$WEBUI_P_DIRS"; edirs=$WEBUI_JSON
            webui_json_set "$WEBUI_P_NOTE"; enote=$WEBUI_JSON
            printf '{"name":"%s","pkg":"%s","default_enabled":%s,"dirs":"%s","rels":[' \
                "$ename" "$epkg" "$default_json" "$edirs"
            first_rel=1
            for rel in $WEBUI_P_DIRS; do
                [ "$first_rel" = 1 ] || printf ','
                first_rel=0
                webui_json_set "$rel"; erel=$WEBUI_JSON
                printf '"%s"' "$erel"
            done
            printf '],"existing":['
            first_rel=1
            for rel in $existing; do
                [ "$first_rel" = 1 ] || printf ','
                first_rel=0
                webui_json_set "$rel"; erel=$WEBUI_JSON
                printf '"%s"' "$erel"
            done
            printf '],"missing":['
            first_rel=1
            for rel in $missing; do
                [ "$first_rel" = 1 ] || printf ','
                first_rel=0
                webui_json_set "$rel"; erel=$WEBUI_JSON
                printf '"%s"' "$erel"
            done
            printf '],"note":"%s","installed":%s}' "$enote" "$installed"
        done < "$MODDIR/presets.conf"
    fi
    printf ']}\n'
    return 0
}

webui_edit_config() {
    local action="$1" target_pkg="$2" target_rel="$3" value="${4:-}"
    local d dirs newdirs enabled mode found=0
    webui_collect_pkg "$target_pkg"
    [ "$WEBUI_C_FOUND" = 1 ] || { webui_fail "目标不存在: $target_pkg/$target_rel"; return 1; }
    dirs="$WEBUI_C_DIRS"
    enabled="$WEBUI_C_ENABLED"
    mode="$WEBUI_C_MODE"
    for d in $dirs; do
        [ "$d" = "$target_rel" ] && found=1
    done
    [ "$found" = 1 ] || { webui_fail "目标不存在: $target_pkg/$target_rel"; return 1; }
    newdirs="$dirs"
    case "$action" in
        remove)
            newdirs=""
            for d in $dirs; do
                if [ "$d" != "$target_rel" ]; then
                    newdirs="${newdirs:+$newdirs }$d"
                fi
            done
            ;;
        set-enabled) enabled="$value" ;;
        set-mode) mode="$value" ;;
        *) webui_fail "未知操作: $action"; return 1 ;;
    esac
    webui_rewrite_pkg "$target_pkg" "$enabled" "$mode" "$newdirs" || return 1
    printf '{"ok":true}\n'
    return 0
}

webui_add() {
    local pkg="$1" mode="$2" rel selected="" json="" first=1 enabled final_mode dirs en_json
    shift 2
    [ $# -ge 1 ] || { webui_fail "用法: add <pkg> <mode> <rel> [rel...]"; return 1; }
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    case "$mode" in
        empty|tmpfs) ;;
        *) webui_fail "非法模式"; return 1 ;;
    esac
    for rel in "$@"; do
        psb_validate_rel "$rel" || { webui_fail "非法相对目录: $rel"; return 1; }
        case " $selected " in
            *" $rel "*) ;;
            *) selected="${selected:+$selected }$rel" ;;
        esac
    done
    [ -n "$selected" ] || { webui_fail "缺少相对目录"; return 1; }
    webui_lock || { webui_fail "获取锁失败，另一个实例正在运行"; return 1; }
    for rel in $selected; do
        if webui_target_exists "$pkg" "$rel"; then
            webui_fail "目标已存在: $pkg/$rel"
            return 1
        fi
    done
    webui_collect_pkg "$pkg"
    if [ "$WEBUI_C_FOUND" = 1 ]; then
        enabled="$WEBUI_C_ENABLED"
        final_mode="$WEBUI_C_MODE"
        dirs="$WEBUI_C_DIRS"
    else
        enabled=1
        final_mode="$mode"
        dirs=""
    fi
    for rel in $selected; do
        dirs="${dirs:+$dirs }$rel"
        if [ "$first" = 1 ]; then first=0; else json="$json,"; fi
        webui_json_set "$rel"
        json="$json\"$WEBUI_JSON\""
    done
    webui_rewrite_pkg "$pkg" "$enabled" "$final_mode" "$dirs" || return 1
    if [ "$enabled" = 1 ]; then en_json=true; else en_json=false; fi
    printf '{"ok":true,"added":[%s],"enabled":%s,"mode":"%s"}\n' \
        "$json" "$en_json" "$(webui_json_escape "$final_mode")"
    return 0
}

webui_add_preset() {
    local pkg="$1" raw rel found=0 p_default="" p_dirs="" pending="" 
    local enabled final_mode dirs enabled_json=true first_add=1 added_json=""
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    webui_lock || { webui_fail "获取锁失败，另一个实例正在运行"; return 1; }
    [ -f "$MODDIR/presets.conf" ] || { webui_fail "预设清单不存在"; return 1; }
    while IFS= read -r raw || [ -n "$raw" ]; do
        webui_parse_preset "$raw" || continue
        if [ "$WEBUI_P_PKG" = "$pkg" ]; then
            found=1
            p_default="$WEBUI_P_DEFAULT"
            p_dirs="$WEBUI_P_DIRS"
            break
        fi
    done < "$MODDIR/presets.conf"
    [ "$found" = 1 ] || { webui_fail "不是预设应用: $pkg"; return 1; }
    if [ ! -d "$PSB_USER_DATA/$pkg" ] || [ -L "$PSB_USER_DATA/$pkg" ]; then
        webui_fail "应用未安装或数据目录不存在"
        return 1
    fi
    for rel in $p_dirs; do
        psb_validate_rel "$rel" || continue
        if [ -d "$PSB_USER_DATA/$pkg/$rel" ] && [ ! -L "$PSB_USER_DATA/$pkg/$rel" ]; then
            webui_target_exists "$pkg" "$rel" && continue
            pending="${pending:+$pending }$rel"
        fi
    done
    if [ -z "$pending" ]; then
        webui_fail "没有可添加的预设目录（可能已全部添加或目录不存在）"
        return 1
    fi
    webui_collect_pkg "$pkg"
    if [ "$WEBUI_C_FOUND" = 1 ]; then
        enabled="$WEBUI_C_ENABLED"
        final_mode="$WEBUI_C_MODE"
        dirs="$WEBUI_C_DIRS"
    else
        enabled="$p_default"
        final_mode=empty
        dirs=""
    fi
    added_json=""
    first_add=1
    for rel in $pending; do
        case " $dirs " in
            *" $rel "*) ;;
            *) dirs="${dirs:+$dirs }$rel" ;;
        esac
        [ "$first_add" = 1 ] || added_json="$added_json,"
        first_add=0
        webui_json_set "$rel"
        added_json="$added_json\"$WEBUI_JSON\""
    done
    webui_rewrite_pkg "$pkg" "$enabled" "$final_mode" "$dirs" || return 1
    if [ "$enabled" = 1 ]; then enabled_json=true; else enabled_json=false; fi
    printf '{"ok":true,"added":[%s],"enabled":%s}\n' "$added_json" "$enabled_json"
    return 0
}

webui_remove() {
    local pkg="$1" rel="$2"
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    psb_validate_rel "$rel" || { webui_fail "非法相对目录"; return 1; }
    webui_lock || { webui_fail "获取锁失败，另一个实例正在运行"; return 1; }
    webui_target_exists "$pkg" "$rel" || { webui_fail "目标不存在: $pkg/$rel"; return 1; }
    webui_edit_config remove "$pkg" "$rel"
}

webui_set_enabled() {
    local pkg="$1" rel="$2" value="$3"
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    psb_validate_rel "$rel" || { webui_fail "非法相对目录"; return 1; }
    case "$value" in 0|1) ;; *) webui_fail "enabled 必须为 0/1"; return 1 ;; esac
    webui_lock || { webui_fail "获取锁失败，另一个实例正在运行"; return 1; }
    webui_target_exists "$pkg" "$rel" || { webui_fail "目标不存在: $pkg/$rel"; return 1; }
    webui_edit_config set-enabled "$pkg" "$rel" "$value"
}

webui_set_mode() {
    local pkg="$1" rel="$2" value="$3"
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    psb_validate_rel "$rel" || { webui_fail "非法相对目录"; return 1; }
    case "$value" in
        empty|tmpfs) ;;
        *) webui_fail "非法模式"; return 1 ;;
    esac
    webui_lock || { webui_fail "获取锁失败，另一个实例正在运行"; return 1; }
    webui_target_exists "$pkg" "$rel" || { webui_fail "目标不存在: $pkg/$rel"; return 1; }
    webui_edit_config set-mode "$pkg" "$rel" "$value"
}

webui_apply() {
    local dry="${1:-0}" rc
    if [ "$dry" = 1 ]; then
        psb_apply_main --dry-run >/dev/null 2>>"$PSB_LOG"
        rc=$?
    else
        psb_apply_main >/dev/null 2>>"$PSB_LOG"
        rc=$?
    fi
    trap 'webui_cleanup' EXIT INT TERM HUP
    if [ "$dry" = 1 ]; then
        [ "$rc" -eq 0 ] && printf '{"ok":true,"dry_run":true}\n' || printf '{"ok":false,"dry_run":true,"error":"apply 预演失败，查看日志"}\n'
    else
        [ "$rc" -eq 0 ] && printf '{"ok":true,"dry_run":false}\n' || printf '{"ok":false,"dry_run":false,"error":"apply 失败，查看日志"}\n'
    fi
    return $rc
}

webui_restore() {
    local rc
    psb_restore_main >/dev/null 2>>"$PSB_LOG"
    rc=$?
    trap 'webui_cleanup' EXIT INT TERM HUP
    [ "$rc" -eq 0 ] && printf '{"ok":true}\n' || printf '{"ok":false,"error":"restore 失败，查看日志"}\n'
    return $rc
}

webui_scan() {
    local sf="$WEBUI_TMP/scan.tsv" raw pkg rest mode rel first=1 jpkg jmode jrel
    : > "$sf"
    sh "$MODDIR/scan.sh" > "$sf" 2>/dev/null
    printf '{"ok":true,"candidates":['
    while IFS= read -r raw || [ -n "$raw" ]; do
        case "$raw" in ''|'#'*) continue ;; esac
        pkg=${raw%%\|*}
        rest=${raw#*\|}
        rest=${rest#*\|}
        mode=${rest%%\|*}
        rel=${rest#*\|}
        [ -n "$pkg" ] && [ -n "$rel" ] || continue
        [ "$first" = 1 ] || printf ','
        first=0
        webui_json_set "$pkg"; jpkg=$WEBUI_JSON
        webui_json_set "$mode"; jmode=$WEBUI_JSON
        webui_json_set "$rel"; jrel=$WEBUI_JSON
        printf '{"pkg":"%s","mode":"%s","rel":"%s"}' "$jpkg" "$jmode" "$jrel"
    done < "$sf"
    printf ']}\n'
    return 0
}

webui_apps() {
    local d pkg uid first=1 line path statf="$WEBUI_TMP/apps.stat" used=0
    printf '{"ok":true,"apps":['
    if command -v stat >/dev/null 2>&1; then
        stat -c '%u %n' "$PSB_USER_DATA"/* > "$statf" 2>/dev/null || :
        if [ -s "$statf" ]; then
            used=1
            while IFS= read -r line || [ -n "$line" ]; do
                uid=${line%% *}
                path=${line#* }
                case "$uid" in ''|*[!0-9]*) continue ;; esac
                [ "$uid" -ge 10000 ] || continue
                [ -d "$path" ] && [ ! -L "$path" ] || continue
                pkg=${path##*/}
                psb_validate_pkg "$pkg" || continue
                [ "$first" = 1 ] || printf ','
                first=0
                webui_json_set "$pkg"
                printf '{"pkg":"%s"}' "$WEBUI_JSON"
            done < "$statf"
        fi
    fi
    if [ "$used" = 0 ]; then
        for d in "$PSB_USER_DATA"/*; do
            [ -d "$d" ] || continue
            [ -L "$d" ] && continue
            pkg=${d##*/}
            psb_validate_pkg "$pkg" || continue
            uid=$(psb_app_uid "$d")
            case "$uid" in ''|*[!0-9]*) uid=0 ;; esac
            [ "$uid" -ge 10000 ] || continue
            [ "$first" = 1 ] || printf ','
            first=0
            webui_json_set "$pkg"
            printf '{"pkg":"%s"}' "$WEBUI_JSON"
        done
    fi
    printf ']}\n'
    return 0
}

webui_ls() {
    local pkg="${1:-}" rel="${2:-}" appdir base canon appcanon d name type first=1 count=0 jpkg jrel
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    appdir="$PSB_USER_DATA/$pkg"
    [ -d "$appdir" ] && [ ! -L "$appdir" ] || { webui_fail "应用数据目录不存在"; return 1; }
    if [ -n "$rel" ]; then
        psb_validate_rel "$rel" || { webui_fail "非法相对目录"; return 1; }
        base="$appdir/$rel"
    else
        base="$appdir"
    fi
    [ -d "$base" ] || { webui_fail "目录不存在"; return 1; }
    canon=$(psb_realpath "$base")
    appcanon=$(psb_realpath "$appdir")
    [ -n "$canon" ] && [ -n "$appcanon" ] || { webui_fail "realpath 失败"; return 1; }
    case "$canon" in
        "$appcanon"|"$appcanon"/*) ;;
        *) webui_fail "目录逃出应用数据目录"; return 1 ;;
    esac
    [ -L "$base" ] && { webui_fail "目标是符号链接"; return 1; }

    webui_json_set "$pkg"; jpkg=$WEBUI_JSON
    webui_json_set "$rel"; jrel=$WEBUI_JSON
    printf '{"ok":true,"pkg":"%s","rel":"%s","children":[' "$jpkg" "$jrel"
    for d in "$base"/*; do
        [ -e "$d" ] || [ -L "$d" ] || continue
        [ -L "$d" ] && continue
        if [ -d "$d" ]; then
            type=dir
        elif [ -f "$d" ]; then
            type=file
        else
            continue
        fi
        count=$((count + 1))
        [ "$count" -le 200 ] || break
        name=${d##*/}
        [ "$first" = 1 ] || printf ','
        first=0
        webui_json_set "$name"
        printf '{"name":"%s","type":"%s"}' "$WEBUI_JSON" "$type"
    done
    printf ']}\n'
    return 0
}

webui_log() {
    local n="${1:-100}"
    case "$n" in ''|*[!0-9]*) n=100 ;; esac
    [ "$n" -lt 1 ] && n=1
    [ "$n" -gt 500 ] && n=500
    [ -f "$PSB_LOG" ] && tail -n "$n" "$PSB_LOG" 2>/dev/null
    return 0
}

webui_verify() {
    local pkg="${1:-}"
    psb_validate_pkg "$pkg" || { webui_fail "非法包名"; return 1; }
    sh "$MODDIR/verify.sh" "$pkg"
}

webui_doctor() {
    sh "$MODDIR/doctor.sh"
}

if ! webui_init; then
    printf '{"ok":false,"error":"无法创建 WebUI 临时目录"}\n'
    exit 1
fi

cmd="${1:-}"
[ $# -gt 0 ] && shift
rc=0
case "$cmd" in
    status) webui_status; rc=$? ;;
    config) webui_config; rc=$? ;;
    add)
        if [ $# -lt 3 ]; then webui_fail "用法: add <pkg> <mode> <rel> [rel...]"; rc=1; else webui_add "$@"; rc=$?; fi
        ;;
    remove)
        if [ $# -ne 2 ]; then webui_fail "用法: remove <pkg> <rel>"; rc=1; else webui_remove "$1" "$2"; rc=$?; fi
        ;;
    set-enabled)
        if [ $# -ne 3 ]; then webui_fail "用法: set-enabled <pkg> <rel> <0|1>"; rc=1; else webui_set_enabled "$1" "$2" "$3"; rc=$?; fi
        ;;
    set-mode)
        if [ $# -ne 3 ]; then webui_fail "用法: set-mode <pkg> <rel> <empty|tmpfs>"; rc=1; else webui_set_mode "$1" "$2" "$3"; rc=$?; fi
        ;;
    apply)
        if [ "${1:-}" = "--dry-run" ]; then webui_apply 1; rc=$?; else webui_apply 0; rc=$?; fi
        ;;
    restore) webui_restore; rc=$? ;;
    scan) webui_scan; rc=$? ;;
    apps) webui_apps; rc=$? ;;
    presets) webui_presets; rc=$? ;;
    add-preset)
        if [ $# -ne 1 ]; then webui_fail "用法: add-preset <pkg>"; rc=1; else webui_add_preset "$1"; rc=$?; fi
        ;;
    ls) webui_ls "${1:-}" "${2:-}"; rc=$? ;;
    log) webui_log "${1:-}"; rc=$? ;;
    verify) webui_verify "${1:-}"; rc=$? ;;
    doctor) webui_doctor; rc=$? ;;
    *)
        if [ -z "$cmd" ]; then
            webui_fail "缺少命令"
        else
            webui_fail "未知命令: $cmd"
        fi
        rc=2
        ;;
esac
exit $rc
