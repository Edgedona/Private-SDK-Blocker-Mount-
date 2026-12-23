'use strict';

const MODULE_DIR = '/data/adb/modules/psb_mount';
const API_SCRIPT = MODULE_DIR + '/webui.sh';
const PKG_RE = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$/;
const REL_RE = /^[A-Za-z0-9._-]+(\/[A-Za-z0-9._-]+)*$/;
const APP_PAGE_SIZE = 24;
const SCAN_PAGE_SIZE = 80;
const APPS_CACHE_KEY = 'psb_mount.apps.v1';
const APPS_CACHE_TTL = 10 * 60 * 1000;

const state = {
    bridge: null,
    status: null,
    configRows: [],
    apps: [],
    appsLoading: false,
    appsPromise: null,
    appDropdownOpen: false,
    appActiveIndex: -1,
    appPage: 1,
    appFilterTimer: null,
    scan: null,
    scanPage: 1,
    presets: null,
    presetsLoading: false,
    presetsPromise: null,
    showAllPresets: false,
    busy: false,
    picker: { pkg: '', rel: '', entries: [], loading: false },
    toastTimer: null
};

const iconObservers = Object.create(null);

const $ = (id) => document.getElementById(id);

function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
}

function button(label, className, onClick) {
    const b = el('button', className, label);
    b.type = 'button';
    if (onClick) b.addEventListener('click', onClick);
    return b;
}

function validPkg(value) {
    return typeof value === 'string' && value.length <= 120 && PKG_RE.test(value);
}

function validRel(value) {
    if (typeof value !== 'string' || !value || value.length > 200) return false;
    if (!REL_RE.test(value)) return false;
    return value.split('/').every((part) => part !== '.' && part !== '..');
}

function shQuote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'";
}

function detectBridge() {
    if (window.ksu && typeof window.ksu.exec === 'function') {
        state.bridge = 'ksu';
        return 'ksu';
    }
    if (window.kernelsu && typeof window.kernelsu.exec === 'function') {
        state.bridge = 'kernelsu';
        return 'kernelsu';
    }
    state.bridge = null;
    return '';
}

function normalizeResult(value) {
    if (value && typeof value === 'object' && ('errno' in value || 'stdout' in value || 'stderr' in value)) {
        return {
            errno: Number(value.errno) || 0,
            stdout: String(value.stdout ?? ''),
            stderr: String(value.stderr ?? '')
        };
    }
    if (typeof value === 'string') {
        return { errno: 0, stdout: value, stderr: '' };
    }
    return { errno: 0, stdout: '', stderr: '' };
}

function bridgeExec(command, timeoutMs = 30000) {
    return new Promise((resolve, reject) => {
        if (!state.bridge) {
            reject(new Error('未检测到 KernelSU 桥，请从 KernelSU 管理器打开本页面'));
            return;
        }
        let settled = false;
        let cbName = '';
        let timer = null;

        const cleanup = () => {
            if (timer) clearTimeout(timer);
            if (cbName) {
                try { delete window[cbName]; } catch (e) { window[cbName] = undefined; }
            }
        };
        const finish = (result) => {
            if (settled) return;
            settled = true;
            cleanup();
            resolve(result);
        };
        const fail = (error) => {
            if (settled) return;
            settled = true;
            cleanup();
            reject(error instanceof Error ? error : new Error(String(error)));
        };

        timer = setTimeout(() => fail(new Error('命令执行超时，请稍后重试')), timeoutMs);

        if (state.bridge === 'kernelsu') {
            let ret;
            try {
                ret = window.kernelsu.exec(command);
            } catch (e) {
                fail(e);
                return;
            }
            if (ret && typeof ret.then === 'function') {
                ret.then((value) => finish(normalizeResult(value))).catch(fail);
            } else {
                finish(normalizeResult(ret));
            }
            return;
        }

        cbName = '__psb_cb_' + Date.now() + '_' + Math.random().toString(36).slice(2);
        window[cbName] = (errno, stdout, stderr) => {
            finish({
                errno: Number(errno) || 0,
                stdout: String(stdout ?? ''),
                stderr: String(stderr ?? '')
            });
        };

        let ret;
        try {
            ret = window.ksu.exec(command, '{}', cbName);
        } catch (e) {
            try {
                ret = window.ksu.exec(command);
            } catch (e2) {
                fail(e2);
                return;
            }
        }
        if (ret && typeof ret.then === 'function') {
            ret.then((value) => finish(normalizeResult(value))).catch(fail);
        } else if (ret && typeof ret === 'object' && ('errno' in ret || 'stdout' in ret || 'stderr' in ret)) {
            finish(normalizeResult(ret));
        }
    });
}

async function runRaw(command, args = [], timeoutMs = 30000) {
    const parts = ['sh', shQuote(API_SCRIPT), command];
    for (const arg of args) parts.push(shQuote(arg));
    return bridgeExec(parts.join(' '), timeoutMs);
}

async function api(command, args = [], timeoutMs = 30000) {
    const res = await runRaw(command, args, timeoutMs);
    const stdout = (res.stdout || '').trim();
    let payload = null;
    if (stdout) {
        try {
            payload = JSON.parse(stdout);
        } catch (e) {
            payload = null;
        }
    }
    if (payload && payload.ok === false) {
        throw new Error(payload.error || '操作失败');
    }
    if (res.errno !== 0 && !(payload && payload.ok === true)) {
        const detail = (res.stderr || stdout || '').trim();
        throw new Error(detail || ('命令失败（errno ' + res.errno + '）'));
    }
    if (!payload) {
        const detail = (res.stderr || stdout || '').trim();
        throw new Error(detail || '命令没有返回有效 JSON');
    }
    return payload;
}

function updateBadge(text, kind) {
    const badge = $('bridgeBadge');
    if (!badge) return;
    badge.textContent = text;
    badge.className = 'badge ' + (kind || 'warn');
}

function showBanner(message, kind = 'error') {
    const banner = $('bridgeBanner');
    if (!banner) return;
    banner.textContent = message;
    banner.className = 'banner ' + kind;
    banner.hidden = false;
}

function hideBanner() {
    const banner = $('bridgeBanner');
    if (banner) banner.hidden = true;
}

function showToast(message, kind = '', duration = 2800) {
    const toast = $('toast');
    if (!toast) return;
    toast.hidden = false;
    toast.textContent = message;
    toast.className = 'toast' + (kind ? ' ' + kind : '') + ' show';
    if (state.toastTimer) clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(() => {
        toast.className = 'toast' + (kind ? ' ' + kind : '');
        state.toastTimer = setTimeout(() => {
            if (!toast.classList.contains('show')) toast.hidden = true;
        }, 220);
    }, duration);
}

function showError(err) {
    const message = err && err.message ? err.message : String(err);
    showToast(message, 'error', 4600);
}

function setText(id, text) {
    const node = $(id);
    if (node) node.textContent = String(text);
}

function rawText(res) {
    const parts = [];
    if (res.stdout && res.stdout.trim()) parts.push(res.stdout.trimEnd());
    if (res.stderr && res.stderr.trim()) parts.push(res.stderr.trimEnd());
    return parts.join('\n') || '（无输出）';
}

async function withBusy(action, label) {
    if (state.busy) return;
    state.busy = true;
    showToast(label || '处理中…', '', 1400);
    try {
        await action();
    } catch (e) {
        showError(e);
    } finally {
        state.busy = false;
        if (state.presets !== null) renderPresets();
        if (state.scan !== null) renderScan();
    }
}

function switchTab(name) {
    document.querySelectorAll('.tab').forEach((tab) => {
        const active = tab.dataset.tab === name;
        tab.classList.toggle('active', active);
        tab.setAttribute('aria-selected', active ? 'true' : 'false');
    });
    document.querySelectorAll('.panel').forEach((panel) => {
        panel.classList.toggle('active', panel.id === 'tab-' + name);
    });
    if (name === 'logs') {
        loadLog().catch(showError);
    }
    if (name === 'presets') {
        if (!state.presets && !state.presetsLoading) loadPresets().catch(showError);
        else renderPresets();
    }
    if (name === 'doctor') {
        renderModuleInfo();
    }
}

function renderDashboard() {
    const st = state.status;
    if (!st) {
        setText('statNs', '—');
        setText('statNsDetail', '');
        setText('statEnabled', '—');
        setText('statState', '—');
        setText('statMounted', '—');
        const statusBox = $('dashStatus');
        statusBox.textContent = '';
        statusBox.appendChild(el('div', 'empty', '还没有读到状态'));
        return;
    }

    const nsCount = Number(st.ns_count) || 0;
    const enabledCount = Number(st.enabled_count) || 0;
    const stateCount = Number(st.state_count) || 0;
    const targets = Array.isArray(st.targets) ? st.targets : [];
    const mountedSum = targets.reduce((sum, item) => sum + (Number(item.mounted) || 0), 0);

    setText('statNs', nsCount);
    setText('statNsDetail', nsCount ? 'PID: ' + (st.ns_pids || []).join(', ') : '未发现 zygote/usap 命名空间');
    setText('statEnabled', enabledCount);
    setText('statState', stateCount);
    setText('statMounted', mountedSum);

    const alert = $('dashAlert');
    let alertText = '';
    if (!nsCount) {
        alertText = '未发现可挂载的 zygote/usap 命名空间。请到“诊断”页运行 doctor，确认模块是否在开机阶段执行，以及内核是否支持 nsenter。';
    } else if (enabledCount > 0 && stateCount === 0) {
        alertText = '配置中有启用目标，但还没有挂载状态。点击“应用配置”开始挂载。';
    } else if (stateCount > 0 && mountedSum === 0) {
        alertText = '存在挂载状态，但在当前命名空间中没有找到挂载点；可能是系统重启后尚未重新应用，或进程命名空间已变化。点击“应用配置”重新挂载。';
    } else if (enabledCount > 0 && mountedSum < enabledCount * nsCount) {
        alertText = '部分目标的挂载数量少于命名空间数量：' + mountedSum + ' / ' + (enabledCount * nsCount) + '。可查看“验证”或日志。';
    }
    if (alertText) {
        alert.textContent = alertText;
        alert.className = 'banner warn';
        alert.hidden = false;
    } else {
        alert.hidden = true;
    }

    const box = $('dashStatus');
    box.textContent = '';
    const rows = [
        ['版本', st.version || '未知'],
        ['模块目录', st.module_dir || MODULE_DIR],
        ['数据目录', st.data_root || ''],
        ['配置文件', st.config_exists ? '已创建' : '尚未创建（可在目标页添加时创建）'],
        ['命名空间 PID', nsCount ? (st.ns_pids || []).join(', ') : '无'],
        ['启用目标 / 状态记录', enabledCount + ' / ' + stateCount],
        ['当前挂载点命中数', String(mountedSum)]
    ];
    for (const [key, value] of rows) {
        const row = el('div', 'dash-row');
        row.appendChild(el('span', 'k', key));
        row.appendChild(el('span', 'v', value));
        box.appendChild(row);
    }
}

function renderModuleInfo() {
    const box = $('moduleInfo');
    if (!box) return;
    box.textContent = '';
    const st = state.status || {};
    const pairs = [
        ['版本', st.version || '未知'],
        ['模块目录', st.module_dir || MODULE_DIR],
        ['数据目录', st.data_root || ''],
        ['配置', st.config || ''],
        ['命名空间', st.ns_count ? st.ns_count + ' 个 · PID ' + (st.ns_pids || []).join(', ') : '未发现']
    ];
    for (const [key, value] of pairs) {
        box.appendChild(el('dt', '', key));
        box.appendChild(el('dd', '', value));
    }
}

function appInitial(pkg) {
    const tail = String(pkg || '').split('.').pop() || '';
    const ch = tail.trim().charAt(0);
    return ch ? ch.toUpperCase() : '?';
}

function resetIconObserver(key) {
    if (iconObservers[key]) {
        iconObservers[key].disconnect();
        delete iconObservers[key];
    }
}

function iconObserverFor(key, root) {
    if (!key || !('IntersectionObserver' in window)) return null;
    if (!iconObservers[key]) {
        iconObservers[key] = new IntersectionObserver((entries, observer) => {
            for (const entry of entries) {
                if (!entry.isIntersecting) continue;
                const img = entry.target;
                observer.unobserve(img);
                const src = img.dataset.src;
                if (src) {
                    delete img.dataset.src;
                    img.src = src;
                }
            }
        }, { root: root || null, rootMargin: '100px 0px' });
    }
    return iconObservers[key];
}

function makeAppIcon(pkg, small = false, lazyKey = '', load = true) {
    const box = el('span', 'app-icon' + (small ? ' small' : ''));
    box.setAttribute('aria-hidden', 'true');
    box.appendChild(el('span', 'app-icon-text', appInitial(pkg)));
    if (load && validPkg(pkg)) {
        const img = document.createElement('img');
        img.alt = '';
        img.loading = 'lazy';
        img.decoding = 'async';
        img.draggable = false;
        img.addEventListener('load', () => {
            if (img.naturalWidth > 0) box.classList.add('loaded');
        });
        img.addEventListener('error', () => {
            if (img.parentNode === box) box.removeChild(img);
            box.classList.remove('loaded');
        });
        const url = 'ksu://icon/' + encodeURIComponent(pkg);
        const observer = iconObserverFor(lazyKey, lazyKey ? $(lazyKey) : null);
        if (observer) {
            img.dataset.src = url;
            observer.observe(img);
        } else {
            img.src = url;
        }
        box.appendChild(img);
    }
    return box;
}

function filteredApps() {
    const input = $('appFilter');
    const q = input ? input.value.trim().toLowerCase() : '';
    if (!q) return state.apps;
    return state.apps.filter((app) => app.pkg.toLowerCase().includes(q));
}

function updateAppActive() {
    const box = $('appOptions');
    if (!box) return;
    Array.from(box.querySelectorAll('.app-option')).forEach((opt, index) => {
        const active = index === state.appActiveIndex;
        opt.classList.toggle('active', active);
        if (active) opt.scrollIntoView({ block: 'nearest' });
    });
}

function renderAppOptions(resetPage = false) {
    const box = $('appOptions');
    if (!box) return;
    resetIconObserver('appOptions');
    box.textContent = '';
    const apps = filteredApps();
    if (!apps.length) {
        state.appActiveIndex = -1;
        let message = state.apps.length ? '没有匹配的应用' : '未发现应用数据目录';
        if (state.appsLoading && !state.apps.length) message = '正在读取应用列表…';
        box.appendChild(el('div', 'empty app-empty', message));
        return;
    }
    if (resetPage) state.appPage = 1;
    const totalPages = Math.max(1, Math.ceil(apps.length / APP_PAGE_SIZE));
    if (state.appPage > totalPages) state.appPage = totalPages;
    if (state.appPage < 1) state.appPage = 1;
    if (state.appActiveIndex >= apps.length) state.appActiveIndex = apps.length - 1;
    const visible = apps.slice(0, state.appPage * APP_PAGE_SIZE);
    const selected = $('appSelect').value;
    visible.forEach((app) => {
        const opt = button('', 'app-option', () => selectApp(app.pkg));
        opt.setAttribute('role', 'option');
        opt.setAttribute('aria-selected', app.pkg === selected ? 'true' : 'false');
        opt.dataset.pkg = app.pkg;
        opt.title = app.pkg;
        opt.appendChild(makeAppIcon(app.pkg, true, 'appOptions'));
        opt.appendChild(el('span', 'app-option-pkg', app.pkg));
        if (app.pkg === selected) opt.classList.add('selected');
        box.appendChild(opt);
    });
    const remaining = apps.length - visible.length;
    if (remaining > 0) {
        const more = button('显示更多（剩余 ' + remaining + ' 项）', 'app-more', () => {
            state.appPage += 1;
            renderAppOptions(false);
        });
        box.appendChild(more);
    }
    updateAppActive();
}

function renderAppSelected() {
    const btn = $('appSelectButton');
    const label = $('appSelectLabel');
    const iconSlot = $('appSelectIcon');
    const sel = $('appSelect');
    if (!btn || !label || !iconSlot || !sel) return;
    const pkg = sel.value;
    const selected = validPkg(pkg) && state.apps.some((app) => app.pkg === pkg);
    iconSlot.textContent = '';
    iconSlot.appendChild(makeAppIcon(selected ? pkg : '', false));
    if (selected) {
        label.textContent = pkg;
        label.classList.remove('placeholder');
        btn.title = pkg;
    } else {
        let text = state.apps.length ? '选择应用…' : '未发现应用数据目录';
        if (state.appsLoading && !state.apps.length) text = '正在读取应用列表…';
        label.textContent = text;
        label.classList.add('placeholder');
        btn.title = '';
    }
    btn.disabled = !state.apps.length;
    btn.setAttribute('aria-expanded', state.appDropdownOpen ? 'true' : 'false');
}

function closeAppDropdown(focusButton = false) {
    state.appDropdownOpen = false;
    state.appActiveIndex = -1;
    const dropdown = $('appDropdown');
    if (dropdown) dropdown.classList.add('hidden');
    renderAppSelected();
    if (focusButton) {
        const btn = $('appSelectButton');
        if (btn && !btn.disabled) btn.focus();
    }
}

function openAppDropdown() {
    if (!state.apps.length || state.appDropdownOpen) return;
    state.appDropdownOpen = true;
    state.appActiveIndex = -1;
    state.appPage = 1;
    const dropdown = $('appDropdown');
    if (dropdown) dropdown.classList.remove('hidden');
    const filter = $('appFilter');
    if (filter) filter.value = '';
    renderAppOptions(true);
    renderAppSelected();
    if (filter) filter.focus();
}

function selectApp(pkg) {
    if (!validPkg(pkg)) return;
    const sel = $('appSelect');
    if (!sel) return;
    sel.value = pkg;
    const verify = $('verifyPkg');
    if (verify) verify.value = pkg;
    closeAppDropdown(true);
    renderAppSelected();
}

function renderAppSelect() {
    const sel = $('appSelect');
    if (!sel) return;
    const previous = sel.value;
    const keep = previous && state.apps.some((app) => app.pkg === previous);
    sel.value = keep ? previous : '';
    if (!state.apps.length && state.appDropdownOpen) closeAppDropdown(false);
    renderAppSelected();
    if (state.appDropdownOpen) renderAppOptions(false);
}

function isConfigured(pkg, rel) {
    return state.configRows.some((row) => row.pkg === pkg && Array.isArray(row.rels) && row.rels.includes(rel));
}

function groupedConfigRows() {
    const map = new Map();
    const order = [];
    for (const row of (state.configRows || [])) {
        const pkg = row && typeof row.pkg === 'string' ? row.pkg : '';
        if (!validPkg(pkg)) continue;
        let group = map.get(pkg);
        if (!group) {
            group = {
                pkg,
                enabled: Boolean(row.enabled),
                mode: row.mode === 'tmpfs' ? 'tmpfs' : 'empty',
                rels: []
            };
            map.set(pkg, group);
            order.push(group);
        }
        for (const rel of (Array.isArray(row.rels) ? row.rels : [])) {
            if (validRel(rel) && !group.rels.includes(rel)) group.rels.push(rel);
        }
    }
    return order.filter((group) => group.rels.length);
}

function renderTargets() {
    const list = $('targetList');
    const count = $('targetCount');
    if (!list) return;
    resetIconObserver('targetList');
    const rows = groupedConfigRows();
    const dirTotal = rows.reduce((sum, row) => sum + row.rels.length, 0);
    if (count) count.textContent = rows.length ? rows.length + ' 个应用 · ' + dirTotal + ' 个目录' : '';
    list.textContent = '';
    if (!rows.length) {
        list.appendChild(el('div', 'empty', '还没有配置目标。可在上方添加，或在“扫描”页查找候选目录。'));
        return;
    }

    for (const row of rows) {
        const wrap = el('div', 'row target-item');
        const main = el('div', 'row-main');
        const ident = el('div', 'app-ident');
        ident.appendChild(makeAppIcon(row.pkg, true, 'targetList'));
        ident.appendChild(el('span', 'pkg', row.pkg));
        main.appendChild(ident);
        const rels = Array.isArray(row.rels) ? row.rels : [];
        const meta = el('div', 'meta', rels.length > 1 ? '整行共享开关/模式 · 共 ' + rels.length + ' 个目录' : '单个目录');
        main.appendChild(meta);

        const chips = el('div', 'chips');
        for (const rel of rels) {
            const chip = el('span', 'chip');
            chip.appendChild(document.createTextNode(rel));
            const remove = button('×', 'chip-remove', () => {
                removeTarget(row.pkg, rel);
            });
            remove.setAttribute('aria-label', '移除 ' + row.pkg + '/' + rel);
            remove.title = '移除该目录';
            chip.appendChild(remove);
            chips.appendChild(chip);
        }
        main.appendChild(chips);
        wrap.appendChild(main);

        const controls = el('div', 'row-controls');
        const switchLabel = el('label', 'switch');
        const checkbox = el('input');
        checkbox.type = 'checkbox';
        checkbox.checked = Boolean(row.enabled);
        checkbox.disabled = !rels.length;
        checkbox.addEventListener('change', () => {
            if (!rels.length) return;
            toggleTarget(row.pkg, rels[0], checkbox.checked);
        });
        switchLabel.appendChild(checkbox);
        switchLabel.appendChild(document.createTextNode('启用'));
        controls.appendChild(switchLabel);

        const select = el('select');
        const emptyOpt = el('option', '', 'empty');
        emptyOpt.value = 'empty';
        const tmpfsOpt = el('option', '', 'tmpfs');
        tmpfsOpt.value = 'tmpfs';
        select.appendChild(emptyOpt);
        select.appendChild(tmpfsOpt);
        select.value = row.mode === 'tmpfs' ? 'tmpfs' : 'empty';
        select.disabled = !rels.length;
        select.setAttribute('aria-label', '挂载模式');
        select.addEventListener('change', () => {
            if (!rels.length) return;
            changeMode(row.pkg, rels[0], select.value);
        });
        controls.appendChild(select);
        wrap.appendChild(controls);
        list.appendChild(wrap);
    }
}

function groupedScanRows() {
    const map = new Map();
    const order = [];
    for (const item of (Array.isArray(state.scan) ? state.scan : [])) {
        if (!item || !validPkg(item.pkg) || !validRel(item.rel)) continue;
        let group = map.get(item.pkg);
        if (!group) {
            group = {
                pkg: item.pkg,
                mode: item.mode === 'tmpfs' ? 'tmpfs' : 'empty',
                rels: []
            };
            map.set(item.pkg, group);
            order.push(group);
        }
        if (!group.rels.includes(item.rel)) group.rels.push(item.rel);
    }
    return order;
}

function renderScan() {
    const box = $('scanList');
    if (!box) return;
    resetIconObserver('scanList');
    box.textContent = '';
    if (state.scan === null) {
        box.appendChild(el('div', 'empty', '尚未扫描'));
        return;
    }
    const groups = groupedScanRows();
    if (!groups.length) {
        box.appendChild(el('div', 'empty', '没有找到已知的候选目录；可在“目标”页手动添加或浏览应用目录。'));
        return;
    }
    const totalPages = Math.max(1, Math.ceil(groups.length / SCAN_PAGE_SIZE));
    if (state.scanPage > totalPages) state.scanPage = totalPages;
    if (state.scanPage < 1) state.scanPage = 1;
    const visible = groups.slice(0, state.scanPage * SCAN_PAGE_SIZE);
    for (const group of visible) {
        const row = el('div', 'scan-item');
        const main = el('div', 'row-main');
        const ident = el('div', 'app-ident');
        ident.appendChild(makeAppIcon(group.pkg, true, 'scanList'));
        ident.appendChild(el('span', 'pkg', group.pkg));
        main.appendChild(ident);

        const pending = group.rels.filter((rel) => !isConfigured(group.pkg, rel));
        const configuredCount = group.rels.length - pending.length;
        let metaText = '候选 ' + group.rels.length + ' 个目录';
        if (configuredCount) metaText += ' · 已添加 ' + configuredCount + ' 个';
        main.appendChild(el('div', 'meta', metaText));

        const chips = el('div', 'chips');
        for (const rel of group.rels) {
            const chip = el('span', 'chip scan-chip' + (isConfigured(group.pkg, rel) ? ' preset-chip-added' : ''), rel);
            chips.appendChild(chip);
        }
        main.appendChild(chips);
        row.appendChild(main);

        let label = '已添加';
        if (pending.length) {
            label = configuredCount ? '添加剩余 ' + pending.length + ' 项' : '添加全部 ' + pending.length + ' 项';
        }
        const btn = button(label, pending.length ? 'btn primary' : 'btn ghost', () => {
            if (pending.length) addTarget(group.pkg, group.mode, pending, true);
        });
        btn.disabled = !pending.length || state.busy;
        row.appendChild(btn);
        box.appendChild(row);
    }
    const remaining = groups.length - visible.length;
    if (remaining > 0) {
        box.appendChild(button('显示更多（剩余 ' + remaining + ' 个应用）', 'app-more', () => {
            state.scanPage += 1;
            renderScan();
        }));
    }
}

async function loadLog() {
    const res = await runRaw('log', ['200']);
    const box = $('logView');
    if (box) box.textContent = rawText(res);
    return res;
}

function normalizeApps(list) {
    const seen = new Set();
    const out = [];
    for (const item of (Array.isArray(list) ? list : [])) {
        const pkg = item && typeof item.pkg === 'string' ? item.pkg : '';
        if (!validPkg(pkg) || seen.has(pkg)) continue;
        seen.add(pkg);
        out.push({ pkg });
    }
    return out;
}

function readAppsCache() {
    try {
        if (!window.localStorage) return null;
        const raw = window.localStorage.getItem(APPS_CACHE_KEY);
        if (!raw) return null;
        const data = JSON.parse(raw);
        const apps = normalizeApps(data && data.apps);
        if (!apps.length) return null;
        const ts = Number(data.ts) || 0;
        return { apps, fresh: Date.now() - ts < APPS_CACHE_TTL };
    } catch (e) {
        return null;
    }
}

function writeAppsCache(apps) {
    try {
        if (!window.localStorage) return;
        window.localStorage.setItem(APPS_CACHE_KEY, JSON.stringify({ ts: Date.now(), apps }));
    } catch (e) {
    }
}

function loadApps(force = false) {
    if (state.appsPromise) return state.appsPromise;
    if (!force && state.apps.length) {
        const cached = readAppsCache();
        if (cached && cached.fresh) return Promise.resolve(state.apps);
    }
    state.appsLoading = true;
    renderAppSelect();
    state.appsPromise = (async () => {
        try {
            const res = await api('apps', [], 45000);
            state.apps = normalizeApps(res.apps);
            writeAppsCache(state.apps);
            return state.apps;
        } finally {
            state.appsLoading = false;
            state.appsPromise = null;
            renderAppSelect();
        }
    })();
    return state.appsPromise;
}

function loadPresets(force = false) {
    if (state.presetsPromise) return state.presetsPromise;
    if (!force && state.presets) return Promise.resolve(state.presets);
    state.presetsLoading = true;
    renderPresets();
    state.presetsPromise = (async () => {
        try {
            const res = await api('presets', [], 30000);
            state.presets = Array.isArray(res.presets) ? res.presets : [];
            return state.presets;
        } finally {
            state.presetsLoading = false;
            state.presetsPromise = null;
            renderPresets();
        }
    })();
    return state.presetsPromise;
}

function renderPresets() {
    const box = $('presetList');
    if (!box) return;
    resetIconObserver('presetList');
    box.textContent = '';
    const summary = $('presetSummary');
    if (state.presetsLoading && !state.presets) {
        if (summary) summary.textContent = '读取预设清单中…';
        box.appendChild(el('div', 'empty', '正在读取预设清单…'));
        return;
    }
    if (!state.presets) {
        if (summary) summary.textContent = '';
        box.appendChild(el('div', 'empty', '尚未读取预设清单，点击“刷新预设”重试。'));
        return;
    }
    const all = state.presets;
    const installed = all.filter((p) => p && p.installed);
    if (summary) summary.textContent = '本机已安装 ' + installed.length + ' / ' + all.length + ' 项预设';
    const rows = state.showAllPresets ? all : installed;
    if (!rows.length) {
        box.appendChild(el('div', 'empty', '当前手机未安装预设清单中的应用。可勾选“显示未安装的预设”查看完整清单。'));
        return;
    }
    for (const p of rows) {
        if (!p || !validPkg(p.pkg)) continue;
        const row = el('div', 'preset-item');
        const main = el('div', 'row-main');
        const ident = el('div', 'app-ident');
        ident.appendChild(makeAppIcon(p.pkg, true, 'presetList', Boolean(p.installed)));
        const text = el('div', 'preset-text');
        text.appendChild(el('span', 'preset-name', p.name || p.pkg));
        text.appendChild(el('span', 'pkg', p.pkg));
        ident.appendChild(text);
        main.appendChild(ident);
        const existing = Array.isArray(p.existing) ? p.existing : [];
        const missing = Array.isArray(p.missing) ? p.missing : [];
        const pending = existing.filter((rel) => !isConfigured(p.pkg, rel));
        const configured = existing.filter((rel) => isConfigured(p.pkg, rel));
        let metaText = '';
        if (!p.installed) metaText = '未安装';
        else if (!existing.length) metaText = '本机没有发现预设目录';
        else metaText = '已有目录 ' + existing.length + ' 个' + (missing.length ? ' · 缺失 ' + missing.length + ' 个' : '');
        main.appendChild(el('div', 'meta', metaText));
        if (p.note) main.appendChild(el('div', 'meta preset-note', p.note));
        if (existing.length) {
            const chips = el('div', 'chips');
            for (const rel of existing) {
                const chip = el('span', 'chip' + (isConfigured(p.pkg, rel) ? ' preset-chip-added' : ''), rel);
                chips.appendChild(chip);
            }
            main.appendChild(chips);
        }
        row.appendChild(main);
        const controls = el('div', 'preset-controls');
        if (p.default_enabled === false) controls.appendChild(el('span', 'preset-badge', '谨慎'));
        let label = '一键添加';
        if (!pending.length) label = configured.length ? '已添加' : '无可用目录';
        const btn = button(label, pending.length ? 'btn primary' : 'btn ghost', () => addPreset(p.pkg));
        btn.disabled = !p.installed || !pending.length || state.busy;
        if (!p.installed) btn.title = '应用未安装';
        else if (!existing.length) btn.title = '本机没有发现预设目录';
        controls.appendChild(btn);
        row.appendChild(controls);
        box.appendChild(row);
    }
}

async function addPreset(pkg) {
    if (!validPkg(pkg)) return;
    await withBusy(async () => {
        const res = await api('add-preset', [pkg], 30000);
        await loadCore();
        renderPresets();
        const added = Array.isArray(res.added) ? res.added.length : 0;
        const disabled = res.enabled === false;
        if (added) {
            showToast('已添加 ' + added + ' 个目录' + (disabled ? '（当前为停用，可到目标页开启）' : '，记得应用配置'), 'ok', 3800);
        } else {
            showToast('没有添加目录', '', 2600);
        }
    }, '添加中…');
}

async function loadCore() {
    const results = await Promise.allSettled([
        api('status'),
        api('config')
    ]);
    const errors = [];
    if (results[0].status === 'fulfilled') {
        state.status = results[0].value;
    } else {
        errors.push('状态读取失败：' + results[0].reason.message);
    }
    if (results[1].status === 'fulfilled') {
        state.configRows = Array.isArray(results[1].value.rows) ? results[1].value.rows : [];
    } else {
        errors.push('配置读取失败：' + results[1].reason.message);
    }
    renderAppSelect();
    renderDashboard();
    renderTargets();
    renderModuleInfo();
    if (state.scan !== null) renderScan();
    if (state.presets !== null) renderPresets();
    if (errors.length) throw new Error(errors[0]);
}

async function loadAll() {
    await loadCore();
    await Promise.allSettled([
        loadApps(false),
        loadPresets(false)
    ]);
}

async function refreshAll() {
    await loadCore();
    await Promise.allSettled([
        loadApps(false),
        state.presets !== null ? loadPresets(true) : Promise.resolve(state.presets)
    ]);
}

function targetFromEnabled() {
    if (!state.status || !state.status.enabled_count) {
        showToast('没有启用的目标，请先在“目标”页添加并启用', 'error', 3200);
        return false;
    }
    return true;
}

async function doApply(dryRun) {
    if (!targetFromEnabled()) return;
    if (!dryRun) {
        const ok = await confirmAction(
            '应用配置',
            '将处理 ' + state.status.enabled_count + ' 个启用目标，并对受影响应用执行 force-stop。继续？',
            '应用'
        );
        if (!ok) return;
    }
    await withBusy(async () => {
        await api('apply', dryRun ? ['--dry-run'] : [], 180000);
        await loadCore();
        await loadLog();
        showToast(dryRun ? '预演完成，已写入日志' : '配置已应用', 'ok', 3000);
        if (dryRun) switchTab('logs');
    }, dryRun ? '预演中…' : '应用中…');
}

async function doRestore() {
    const ok = await confirmAction(
        '恢复挂载',
        '将卸载本模块创建的所有挂载，并在目录为空时清理占位目录。此操作不会删除你的应用数据，但会中止正在使用这些目录的 WebView 进程。继续？',
        '恢复'
    );
    if (!ok) return;
    await withBusy(async () => {
        await api('restore', [], 180000);
        await loadCore();
        await loadLog();
        showToast('已恢复挂载', 'ok', 3000);
    }, '恢复中…');
}

async function addTarget(pkg, mode, relOrRels, fromScan = false) {
    if (!validPkg(pkg)) {
        showToast('请选择有效的应用包名', 'error');
        return;
    }
    const rels = Array.isArray(relOrRels) ? relOrRels : [relOrRels];
    if (!rels.length) {
        showToast('请选择至少一个相对目录', 'error');
        return;
    }
    for (const rel of rels) {
        if (!validRel(rel)) {
            showToast('目录格式无效：使用字母、数字、._- 和 /，不要包含 .. 或空格', 'error', 3600);
            return;
        }
    }
    if (mode !== 'empty' && mode !== 'tmpfs') {
        showToast('模式无效', 'error');
        return;
    }
    await withBusy(async () => {
        const res = await api('add', [pkg, mode, ...rels]);
        await loadCore();
        if (fromScan) renderScan();
        const added = Array.isArray(res.added) ? res.added.length : rels.length;
        showToast('已添加 ' + added + ' 个目录，记得点击“应用配置”', 'ok', 3000);
    }, '添加中…');
}

async function removeTarget(pkg, rel) {
    const ok = await confirmAction('移除目录', '从配置中移除 ' + pkg + ' / ' + rel + '？', '移除');
    if (!ok) return;
    await withBusy(async () => {
        await api('remove', [pkg, rel]);
        await loadCore();
        showToast('已移除', 'ok');
    }, '移除中…');
}

async function toggleTarget(pkg, rel, enabled) {
    await withBusy(async () => {
        await api('set-enabled', [pkg, rel, enabled ? '1' : '0']);
        await loadCore();
        showToast(enabled ? '已启用' : '已停用', 'ok', 2000);
    }, '保存中…');
}

async function changeMode(pkg, rel, mode) {
    await withBusy(async () => {
        await api('set-mode', [pkg, rel, mode]);
        await loadCore();
        showToast('模式已更新，需重新应用配置', 'ok', 2600);
    }, '保存中…');
}

async function doScan() {
    await withBusy(async () => {
        const res = await api('scan', [], 60000);
        state.scan = Array.isArray(res.candidates) ? res.candidates : [];
        state.scanPage = 1;
        renderScan();
        if (!state.scan.length) {
            showToast('没有发现候选目录', '', 3000);
        } else {
            showToast('发现 ' + state.scan.length + ' 个候选目录', 'ok');
        }
    }, '扫描中…');
}

async function doDoctor() {
    await withBusy(async () => {
        const res = await runRaw('doctor', [], 60000);
        const box = $('doctorView');
        if (box) box.textContent = rawText(res);
        showToast(res.errno === 0 ? '诊断完成' : '诊断发现问题，请查看输出', res.errno === 0 ? 'ok' : 'error', 3600);
    }, '诊断中…');
}

async function doVerify() {
    const pkg = $('verifyPkg').value.trim();
    if (!validPkg(pkg)) {
        showToast('请输入有效包名', 'error');
        return;
    }
    await withBusy(async () => {
        const res = await runRaw('verify', [pkg], 60000);
        const box = $('verifyView');
        if (box) box.textContent = rawText(res);
        const ok = res.errno === 0;
        showToast(ok ? '验证通过' : (res.errno === 1 ? '私有内核仍在加载，请查看输出' : '验证未完成，请查看输出'), ok ? 'ok' : 'error', 3600);
    }, '验证中…');
}

function confirmAction(title, text, okLabel) {
    return new Promise((resolve) => {
        const modal = $('confirmModal');
        const okBtn = $('confirmOk');
        const cancelBtn = $('confirmCancel');
        $('confirmTitle').textContent = title;
        $('confirmText').textContent = text;
        okBtn.textContent = okLabel || '确认';
        const close = (value) => {
            modal.classList.add('hidden');
            okBtn.onclick = null;
            cancelBtn.onclick = null;
            modal.onclick = null;
            resolve(value);
        };
        okBtn.onclick = () => close(true);
        cancelBtn.onclick = () => close(false);
        modal.onclick = (event) => {
            if (event.target === modal) close(false);
        };
        modal.classList.remove('hidden');
    });
}

async function loadPicker(rel) {
    state.picker.rel = rel || '';
    state.picker.loading = true;
    renderPicker();
    try {
        const res = await api('ls', [state.picker.pkg, state.picker.rel], 30000);
        state.picker.entries = Array.isArray(res.children) ? res.children : [];
    } catch (e) {
        state.picker.entries = [];
        showError(e);
    } finally {
        state.picker.loading = false;
        renderPicker();
    }
}

function renderPicker() {
    const modal = $('pickerModal');
    if (!modal || modal.classList.contains('hidden')) return;
    const picker = state.picker;
    setText('pickerPkg', picker.pkg);
    setText('pickerPath', '/' + (picker.rel ? picker.rel : ''));
    const list = $('pickerList');
    if (!list) return;
    list.textContent = '';
    if (picker.loading) {
        list.appendChild(el('div', 'empty', '读取目录中…'));
        return;
    }
    if (!picker.entries.length) {
        list.appendChild(el('div', 'empty', '这个目录里没有子目录或文件'));
        return;
    }
    for (const entry of picker.entries) {
        const isDir = entry.type === 'dir';
        const item = button('', 'picker-item', null);
        item.disabled = !isDir;
        const name = el('span', '', entry.name + (isDir ? '/' : ''));
        item.appendChild(name);
        item.appendChild(el('span', 'type', isDir ? '目录' : '文件'));
        if (isDir) {
            item.addEventListener('click', () => {
                const next = picker.rel ? picker.rel + '/' + entry.name : entry.name;
                loadPicker(next);
            });
        }
        list.appendChild(item);
    }
    const up = $('pickerUp');
    if (up) up.disabled = !picker.rel;
    const choose = $('pickerChoose');
    if (choose) choose.disabled = !picker.rel || !validRel(picker.rel);
}

function openPicker() {
    const pkg = $('appSelect').value;
    if (!validPkg(pkg)) {
        showToast('请先选择应用', 'error');
        return;
    }
    state.picker.pkg = pkg;
    let rel = $('relInput').value.trim();
    if (rel && !validRel(rel)) rel = '';
    if (rel && !rel.split('/').every((part) => part !== '.' && part !== '..')) rel = '';
    const modal = $('pickerModal');
    modal.classList.remove('hidden');
    $('pickerPkg').textContent = pkg;
    $('pickerPath').textContent = '/' + rel;
    loadPicker(rel).catch(showError);
}

function closePicker() {
    const modal = $('pickerModal');
    if (modal) modal.classList.add('hidden');
}

function pickerUp() {
    const rel = state.picker.rel;
    if (!rel) return;
    const parts = rel.split('/');
    parts.pop();
    loadPicker(parts.join('/'));
}

function pickerChoose() {
    const rel = state.picker.rel;
    if (!validRel(rel)) {
        showToast('请选择应用数据目录下的一个子目录', 'error');
        return;
    }
    $('relInput').value = rel;
    closePicker();
    showToast('已填入目录，点击“添加目标”保存', 'ok', 2600);
}

function bindEvents() {
    document.querySelectorAll('.tab').forEach((tab) => {
        tab.addEventListener('click', () => switchTab(tab.dataset.tab));
    });
    $('btnRefresh').addEventListener('click', () => withBusy(refreshAll, '刷新中…'));
    $('btnApply').addEventListener('click', () => doApply(false).catch(showError));
    $('btnDry').addEventListener('click', () => doApply(true).catch(showError));
    $('btnRestore').addEventListener('click', () => doRestore().catch(showError));
    $('btnReloadApps').addEventListener('click', () => withBusy(async () => {
        await loadApps(true);
        showToast('应用列表已刷新', 'ok');
    }, '刷新中…'));
    $('btnBrowse').addEventListener('click', openPicker);
    $('btnAddTarget').addEventListener('click', () => {
        addTarget($('appSelect').value, $('modeSelect').value, $('relInput').value.trim());
    });
    $('btnScan').addEventListener('click', () => doScan().catch(showError));
    $('btnLoadLog').addEventListener('click', () => withBusy(loadLog, '读取日志中…'));
    $('btnDoctor').addEventListener('click', () => doDoctor().catch(showError));
    $('btnVerify').addEventListener('click', () => doVerify().catch(showError));
    $('verifyPkg').addEventListener('keyup', (event) => {
        if (event.key === 'Enter') doVerify().catch(showError);
    });
    $('relInput').addEventListener('keyup', (event) => {
        if (event.key === 'Enter') {
            addTarget($('appSelect').value, $('modeSelect').value, $('relInput').value.trim());
        }
    });

    $('pickerClose').addEventListener('click', closePicker);
    $('pickerUp').addEventListener('click', pickerUp);
    $('pickerChoose').addEventListener('click', pickerChoose);
    $('pickerModal').addEventListener('click', (event) => {
        if (event.target === $('pickerModal')) closePicker();
    });

    $('appSelectButton').addEventListener('click', () => {
        if (state.appDropdownOpen) closeAppDropdown(false);
        else openAppDropdown();
    });
    $('appSelectButton').addEventListener('keydown', (event) => {
        if (event.key === 'ArrowDown' && !event.altKey && !event.ctrlKey && !event.metaKey) {
            event.preventDefault();
            openAppDropdown();
        } else if (event.key === 'Escape' && state.appDropdownOpen) {
            event.preventDefault();
            closeAppDropdown(true);
        }
    });
    $('appFilter').addEventListener('input', () => {
        clearTimeout(state.appFilterTimer);
        state.appFilterTimer = setTimeout(() => {
            state.appActiveIndex = -1;
            state.appPage = 1;
            renderAppOptions(true);
        }, 120);
    });
    $('appFilter').addEventListener('keydown', (event) => {
        const apps = filteredApps();
        if (event.key === 'ArrowDown') {
            event.preventDefault();
            if (!apps.length) return;
            state.appActiveIndex = Math.min(state.appActiveIndex + 1, apps.length - 1);
            if (state.appActiveIndex >= state.appPage * APP_PAGE_SIZE) {
                state.appPage = Math.ceil((state.appActiveIndex + 1) / APP_PAGE_SIZE);
                renderAppOptions(false);
            } else {
                updateAppActive();
            }
        } else if (event.key === 'ArrowUp') {
            event.preventDefault();
            if (!apps.length) return;
            state.appActiveIndex = Math.max(state.appActiveIndex - 1, 0);
            const neededPage = Math.ceil((state.appActiveIndex + 1) / APP_PAGE_SIZE);
            if (neededPage !== state.appPage) {
                state.appPage = neededPage;
                renderAppOptions(false);
            } else {
                updateAppActive();
            }
        } else if (event.key === 'Enter') {
            if (!apps.length) return;
            event.preventDefault();
            const chosen = state.appActiveIndex >= 0
                ? apps[state.appActiveIndex]
                : (apps.length === 1 ? apps[0] : null);
            if (chosen) selectApp(chosen.pkg);
        } else if (event.key === 'Escape') {
            event.preventDefault();
            closeAppDropdown(true);
        }
    });
    if ($('btnPresetsReload')) {
        $('btnPresetsReload').addEventListener('click', () => withBusy(() => loadPresets(true), '读取预设中…'));
    }
    if ($('presetShowAll')) {
        $('presetShowAll').addEventListener('change', (event) => {
            state.showAllPresets = Boolean(event.target.checked);
            renderPresets();
        });
    }
    document.addEventListener('click', (event) => {
        if (!state.appDropdownOpen) return;
        const field = document.querySelector('.app-field');
        if (field && !field.contains(event.target)) closeAppDropdown(false);
    });
}

async function init() {
    bindEvents();
    const kind = detectBridge();
    if (!kind) {
        updateBadge('未连接', 'err');
        showBanner('未检测到 KernelSU WebUI 桥。请从 KernelSU 管理器的模块页面打开本 WebUI，不要在普通浏览器里直接打开。');
        setText('statNs', '—');
        setText('statNsDetail', '等待 KernelSU 桥');
        setText('statEnabled', '—');
        setText('statState', '—');
        setText('statMounted', '—');
        $('dashStatus').textContent = '';
        $('dashStatus').appendChild(el('div', 'empty', '当前页面没有 root 桥，无法读取模块状态。'));
        document.querySelectorAll('.btn').forEach((btn) => { btn.disabled = true; });
        return;
    }
    updateBadge(kind === 'kernelsu' ? '已连接 · kernelsu' : '已连接 · KernelSU', 'ok');
    const cachedApps = readAppsCache();
    if (cachedApps) {
        state.apps = cachedApps.apps;
        renderAppSelect();
    }
    try {
        await loadCore();
    } catch (e) {
        showError(e);
    }
    if (!cachedApps || !cachedApps.fresh) {
        loadApps(false).catch((e) => {
            if (!state.apps.length) showError(e);
        });
    }
}

if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', () => { init(); });
} else {
    init();
}
