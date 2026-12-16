(() => {
    const android = globalThis.pouElements;
    const handler = android || window.webkit.messageHandlers.inspectTarget;
    const frameDocument = android ? null : Array.from(crypto.getRandomValues(new Uint32Array(4)),
        value => value.toString(16).padStart(8, '0')).join('');
    const ids = new WeakMap();
    let nodes = new Map(), serial = 0, selected, contextNode, contextID = 0, overlay, timer, pickTimer, picking = false;
    const identifier = node => {
        if (!ids.has(node)) ids.set(node, ++serial);
        const id = ids.get(node);
        nodes.set(id, node);
        return id;
    };
    const target = event => event.composedPath().find(node => node instanceof Element && node !== overlay);
    let androidPick = 0;
    const report = kind => {
        if (android && (kind === 'pick' || kind === 'cancel')) {
            handler.postMessage(JSON.stringify({ event: kind, request: androidPick }));
        } else if (android) {
            handler.postMessage(kind);
        } else {
            handler.postMessage({ event: kind, document: frameDocument });
        }
    };

    function clear() {
        clearTimeout(timer);
        overlay?.remove();
        overlay = null;
    }

    function highlight(node) {
        clear();
        if (!node?.isConnected) return;
        const rect = node.getBoundingClientRect();
        overlay = document.createElement('div');
        overlay.style.cssText = 'all:initial!important;pointer-events:none!important;position:fixed!important;'
            + 'z-index:2147483647!important;box-sizing:border-box!important;'
            + 'background:rgba(38,128,255,.18)!important;outline:2px solid #2680ff!important;'
            + `left:${rect.left}px!important;top:${rect.top}px!important;width:${rect.width}px!important;height:${rect.height}px!important`;
        document.documentElement.append(overlay);
        timer = setTimeout(clear, 1200);
    }

    function cancel() {
        if (!picking) return;
        picking = false;
        clearTimeout(pickTimer);
        removeEventListener('pointerover', hover, true);
        removeEventListener('click', pick, true);
        removeEventListener('keydown', escape, true);
        clear();
    }

    function hover(event) {
        if (event.isTrusted) highlight(target(event));
    }

    function pick(event) {
        const node = target(event);
        if (!event.isTrusted || !node) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        cancel();
        selected = node;
        report('pick');
    }

    function escape(event) {
        if (event.isTrusted && event.key === 'Escape') {
            cancel();
            report('cancel');
        }
    }

    addEventListener('contextmenu', event => {
        if (!event.isTrusted) return;
        const path = event.composedPath().filter(node => node instanceof Element && node !== overlay);
        const node = path[0];
        if (!node) return;
        contextNode = node;
        contextID++;
        if (!android && !event.shiftKey && event.cancelable && !event.defaultPrevented && !picking) {
            const menu = window.webkit.messageHandlers.browserContextMenu;
            if (menu) {
                const link = path.find(element => element.localName === 'a' || element.localName === 'area');
                const image = path.find(element => element.localName === 'img');
                const input = path.find(element => element.localName === 'input' || element.localName === 'textarea');
                const originalLink = typeof link?.href === 'string' ? link.href : link?.href?.baseVal;
                const address = value => {
                    if (typeof value !== 'string' || value.length > 8192) return null;
                    try { return value ? new URL(value, document.baseURI).href : null; } catch (_) { return null; }
                };
                const bounds = node.getBoundingClientRect();
                const hasMousePoint = event.clientX !== 0 || event.clientY !== 0;
                const editable = node.isContentEditable === true || Boolean(input && !input.disabled && !input.readOnly &&
                    (input.localName === 'textarea' || typeof input.selectionStart === 'number'));
                const selection = getSelection();
                const selectedText = Boolean((typeof input?.selectionStart === 'number' && input.selectionStart !== input.selectionEnd) ||
                    (selection && !selection.isCollapsed));
                try {
                    menu.postMessage(JSON.stringify({ id: contextID,
                        x: hasMousePoint ? event.clientX : bounds.left, y: hasMousePoint ? event.clientY : bounds.bottom ?? bounds.top,
                        link: address(originalLink), image: address(image?.currentSrc || image?.src), editable, selectedText }));
                    event.preventDefault();
                    return;
                } catch (_) { /* Keep WebKit's menu if delivery fails. */ }
            }
        }
        report('context');
    }, false); // Bubble phase lets page context menus (e.g. YouTube) call preventDefault() first.

    if (!android && window === window.top) {
        addEventListener('copy', event => {
            if (!event.isTrusted) return;
            const text = String(getSelection() || '').slice(0, 100000);
            if (text) window.webkit.messageHandlers.clipboardOriginal.postMessage(text);
        }, true);
    }

    function matchedStyles(node) {
        const rules = [], seen = new Set();
        let remaining = 4000, budget = 80_000;
        let limited = Boolean(node.assignedSlot || node.shadowRoot || node.getAttribute('part') !== null);
        const root = node.getRootNode();
        const mediaMatches = text => !text || matchMedia(text).matches;

        function append(selector, source, style) {
            if (!style?.length) return;
            if (rules.length >= 24) { limited = true; return; }
            if (style.length > 24) limited = true;
            const declarations = [];
            for (let i = 0; i < Math.min(style.length, 24); i++) {
                const name = style[i];
                declarations.push({ name: name.slice(0, 256), value: style.getPropertyValue(name).slice(0, 512),
                    important: style.getPropertyPriority(name) === 'important' });
            }
            const entry = { selector: selector.slice(0, 512), source, declarations };
            budget -= JSON.stringify(entry).length;
            if (budget < 0) limited = true;
            else rules.push(entry);
        }

        function visitSheet(sheet, depth) {
            if (!sheet || sheet.disabled || seen.has(sheet) || !mediaMatches(sheet.media?.mediaText)) return;
            if (depth > 12 || seen.size >= 128) { limited = true; return; }
            seen.add(sheet);
            let source = sheet.ownerNode?.localName ? `<${sheet.ownerNode.localName}>` : 'adoptedStyleSheets';
            try {
                if (sheet.href) {
                    const link = new URL(sheet.href);
                    source = ['https:', 'http:'].includes(link.protocol) ? (link.host + link.pathname).slice(0, 512) : '<link>';
                }
                visitRules(sheet.cssRules, source, depth);
            } catch { limited = true; } // The CSSOM may withhold cross-origin rules.
        }

        function visitRules(list, source, depth) {
            if (!list?.length) return;
            if (depth > 12) { limited = true; return; }
            for (let i = 0; i < list.length; i++) {
                if (remaining-- <= 0 || rules.length >= 24 || budget < 0) { limited = true; return; }
                const rule = list[i];
                switch (rule.constructor.name) {
                case 'CSSNamespaceRule':
                    // Element.matches has no stylesheet namespace context. Earlier imports have their own context.
                    limited = true;
                    return;
                case 'CSSStyleRule':
                    if (rule.selectorText.length > 4096 || /:(scope|host)\b/i.test(rule.selectorText)) {
                        limited = true;
                    } else {
                        try {
                            if (node.matches(rule.selectorText)) append(rule.selectorText, source, rule.style);
                        } catch { limited = true; }
                    }
                    if (rule.cssRules?.length) limited = true;
                    break;
                case 'CSSMediaRule':
                    if (mediaMatches(rule.conditionText)) visitRules(rule.cssRules, source, depth + 1);
                    break;
                case 'CSSSupportsRule':
                    if (CSS.supports(rule.conditionText)) visitRules(rule.cssRules, source, depth + 1);
                    break;
                case 'CSSLayerBlockRule':
                    visitRules(rule.cssRules, source, depth + 1);
                    break;
                case 'CSSImportRule':
                    if (rule.supportsText) limited = true;
                    else if (mediaMatches(rule.media?.mediaText)) visitSheet(rule.styleSheet, depth + 1);
                    break;
                case 'CSSKeyframesRule':
                    break;
                default:
                    if (rule.cssRules?.length) limited = true;
                }
            }
        }

        append('', '', node.style);
        for (const sheets of [root.styleSheets, root.adoptedStyleSheets]) {
            if (!sheets) continue;
            for (let i = 0; i < Math.min(sheets.length, 128); i++) {
                if (remaining <= 0 || rules.length >= 24 || budget < 0) { limited = true; break; }
                visitSheet(sheets[i], 0);
            }
            if (sheets.length > 128) limited = true;
        }
        return { rules, limited };
    }

    function serialize(value, data = value) {
        const json = JSON.stringify(value);
        const styles = (data?.detail ?? data)?.styles;
        if (!styles?.rules.length) return json;
        const oversized = android ? json.length > 2_000_000
            : json.length > 1_000_000 && new TextEncoder().encode(json).length > 3_000_000;
        if (!oversized) return json;
        styles.rules = [];
        styles.limited = true;
        return JSON.stringify(value);
    }

    function details(node) {
        if (!node?.isConnected) return null;
        const style = getComputedStyle(node), box = node.getBoundingClientRect();
        const role = node.getAttribute('role');
        const label = node.getAttribute('aria-label') || node.getAttribute('alt') || node.getAttribute('title');
        const properties = names => names.map(name => ({ name, value: style.getPropertyValue(name).slice(0, 1000) }));
        return {
            id: identifier(node),
            html: node.cloneNode(false).outerHTML.slice(0, 6000),
            attributes: Array.from(node.attributes).slice(0, 80).map(({ name, value }) => ({ name, value: value.slice(0, 1024) })),
            styles: matchedStyles(node),
            computed: properties(Array.from(style).filter(name => style.getPropertyValue(name)).slice(0, 900)),
            box: [box.width, box.height, box.left, box.top].map(Math.round),
            layout: properties(['display', 'box-sizing', 'margin', 'padding', 'border-width', 'grid-template-columns', 'flex-direction']),
            accessibility: [
                { name: 'role', value: role || node.localName },
                { name: 'label', value: (label || '').slice(0, 1024) },
                { name: 'tabIndex', value: String(node.tabIndex ?? -1) },
                { name: 'aria-hidden', value: node.getAttribute('aria-hidden') || '' }
            ]
        };
    }

    function elementLabel(node) {
        return node.localName.slice(0, 80) + (node.id ? `#${node.id.slice(0, 80)}` : '')
            + Array.prototype.slice.call(node.classList, 0, 3).map(name => `.${name.slice(0, 60)}`).join('');
    }

    let searching = false;
    function snapshot() {
        clear();
        searching = false;
        nodes = new Map();
        if (!selected?.isConnected) selected = document.documentElement;
        const rows = [];
        const visit = (node, depth) => {
            if (node === overlay || depth > 80) return;
            rows.push({ id: identifier(node), label: elementLabel(node), depth });
            for (const children of [node.children, node.shadowRoot?.children]) {
                if (!children) continue;
                for (const child of children) {
                    if (rows.length >= 500) return;
                    visit(child, depth + 1);
                }
            }
        };
        if (document.documentElement) visit(document.documentElement, 0);
        if (selected && !nodes.has(ids.get(selected))) {
            rows.push({ id: identifier(selected), label: selected.localName, depth: 0 });
        }
        return { rows, detail: details(selected), frameDocument };
    }

    function search(mode, query) {
        if (!activeDocument || picking) return null;
        clear();
        searching = true;
        nodes = new Map();
        const rows = [];
        let status = 'complete';
        const finish = () => ({ rows, detail: details(selected), search: status, frameDocument });
        if (typeof query !== 'string' || query.length > 512 || !(query = query.trim()) ||
            !['text', 'css', 'xpath'].includes(mode)) {
            status = 'invalid';
            return finish();
        }

        const add = node => {
            if (!(node instanceof Element) || nodes.has(ids.get(node))) return true;
            if (rows.length === 100) return false;
            rows.push({ id: identifier(node), label: elementLabel(node), depth: 0 });
            return true;
        };
        const needle = query.toLowerCase();
        const includes = value => {
            if (value.length > 4096) status = 'limited';
            return value.slice(0, 4096).toLowerCase().includes(needle);
        };
        const matchesText = node => {
            if (includes(node.localName)) return true;
            if (node.attributes.length > 32) status = 'limited';
            for (let i = 0; i < Math.min(node.attributes.length, 32); i++) {
                const { name, value } = node.attributes[i];
                if (includes(name) || includes(value)) return true;
            }
            return false;
        };
        let remaining = 20_000;
        const deadline = performance.now() + 50;
        const withinBudget = () => remaining-- > 0 && (remaining % 64 !== 0 || performance.now() <= deadline);
        const queryRoot = root => {
            if (mode !== 'css') return true;
            for (const match of root.querySelectorAll(query)) {
                if (!withinBudget() || !add(match)) return false;
            }
            return true;
        };
        try {
            if (mode === 'xpath') {
                const iterator = document.evaluate(query, document, null, XPathResult.ORDERED_NODE_ITERATOR_TYPE, null);
                for (let node; (node = iterator.iterateNext());) {
                    if (!withinBudget() || !add(node instanceof Element ? node : node.ownerElement || node.parentElement)) {
                        status = 'limited';
                        break;
                    }
                }
            } else {
                const filter = NodeFilter.SHOW_ELEMENT | (mode === 'text' ? NodeFilter.SHOW_TEXT : 0);
                const walkers = [];
                if (queryRoot(document)) walkers.push(document.createTreeWalker(document, filter));
                else status = 'limited';
                while (walkers.length) {
                    const node = walkers[walkers.length - 1].nextNode();
                    if (!node) { walkers.pop(); continue; }
                    if (!withinBudget()) { status = 'limited'; break; }
                    const element = node instanceof Element;
                    if (mode === 'text' && (element ? matchesText(node) : includes(node.data)) &&
                        !add(element ? node : node.parentElement || node.parentNode?.host)) { status = 'limited'; break; }
                    if (element && node.shadowRoot) {
                        if (!queryRoot(node.shadowRoot)) { status = 'limited'; break; }
                        walkers.push(document.createTreeWalker(node.shadowRoot, filter));
                    }
                }
            }
        } catch {
            rows.length = 0;
            nodes.clear();
            status = 'invalid';
        }
        return finish();
    }

    let activeDocument = true;
    let storageTicket = '', storageRevision = 0, selectedStorageItem = null, storageResources = null;
    addEventListener('pagehide', event => {
        if (!event.isTrusted) return;
        activeDocument = false;
        if (searching) {
            searching = false;
            nodes.clear();
        }
        storageTicket = '';
        selectedStorageItem = null;
        storageResources = null;
        cancel();
        report('depart');
    });
    addEventListener('pageshow', event => {
        if (!event.isTrusted || !event.persisted) return;
        activeDocument = true;
        report('ready');
        if (!android && window === window.top) report('document');
    });

    function currentTopOrigin() {
        if (!activeDocument || window !== window.top || !['https:', 'http:'].includes(location.protocol)) return null;
        return location.origin === 'null' ? null : location.origin;
    }

    let resourceBufferFull = false;
    globalThis.performance?.addEventListener?.('resourcetimingbufferfull', event => {
        if (event.isTrusted) resourceBufferFull = true;
    });

    function readPerformance(limit = 100) {
        const origin = currentTopOrigin();
        if (!origin || !Number.isSafeInteger(limit) || limit < 1 || limit > 1000 ||
            typeof globalThis.performance?.getEntriesByType !== 'function') return null;
        const time = value => Number.isFinite(value) && value >= 0 && value <= 604800000 ? Math.round(value) : null;
        const positiveTime = value => value > 0 ? time(value) : null;
        const [page] = performance.getEntriesByType('navigation');
        const paint = performance.getEntriesByType('paint').find(entry => entry.name === 'first-contentful-paint');
        const navigation = {
            firstByte: page?.requestStart > 0 && page.responseStart > 0 ? time(page.responseStart - page.requestStart) : null,
            contentReady: positiveTime(page?.domContentLoadedEventEnd),
            load: positiveTime(page?.loadEventEnd),
            firstContentfulPaint: time(paint?.startTime),
        };
        const resource = (entry, document = false) => {
            if (typeof entry?.name !== 'string' || entry.name.length > 16384) return null;
            let url;
            try { url = new URL(entry.name); } catch { return null; }
            if (!['https:', 'http:'].includes(url.protocol) || (document && url.origin !== origin)) return null;
            const address = url.origin + url.pathname;
            const start = time(entry.startTime), duration = time(entry.duration);
            if (address.length > 1024 || start == null || duration == null) return null;
            const hasTransferSize = Number.isSafeInteger(entry.transferSize) && (entry.transferSize > 0 ||
                (entry.transferSize === 0 && (entry.encodedBodySize > 0 || entry.decodedBodySize > 0)));
            return {
                url: address,
                start,
                duration,
                initiator: document ? 'document' : typeof entry.initiatorType === 'string' ? entry.initiatorType.slice(0, 24) : '',
                status: Number.isInteger(entry.responseStatus) && entry.responseStatus >= 100 && entry.responseStatus <= 599
                    ? entry.responseStatus : null,
                bytes: hasTransferSize ? entry.transferSize : null,
                protocol: typeof entry.nextHopProtocol === 'string' ? entry.nextHopProtocol.slice(0, 24) : '',
                receive: entry.responseStart > 0 ? time(entry.responseEnd - entry.responseStart) : null,
            };
        };
        const entries = performance.getEntriesByType('resource');
        const resources = entries.slice(-2000).map(entry => resource(entry)).filter(Boolean);
        resources.sort((a, b) => b.duration - a.duration || a.start - b.start);
        return { origin, navigation, document: resource(page, true), resources: resources.slice(0, limit), bufferFull: resourceBufferFull,
            limited: entries.length > 2000 || resources.length > limit };
    }

    const storageText = (value, limit) => typeof value === 'string' && value.length <= limit && !/[\uD800-\uDFFF]/u.test(value);

    function currentWorkerScope(scope, origin) {
        if (!storageText(scope, 1024)) return false;
        try { return new URL(scope).origin === origin; } catch { return false; }
    }

    async function readStorage(offset = 0) {
        const origin = currentTopOrigin();
        if (!origin || !Number.isSafeInteger(offset) || offset < 0 || offset > 2_000_000) return null;
        storageTicket ||= Array.from(crypto.getRandomValues(new Uint32Array(4)), word => word.toString(16).padStart(8, '0')).join('');
        const ticket = storageTicket;
        const read = async get => {
            try {
                return (await get()).filter(value => typeof value === 'string').slice(0, 100)
                    .map(value => value.slice(0, 1024).replace(/[\uD800-\uDFFF]/gu, '\uFFFD'));
            } catch { return []; }
        };
        const keys = get => {
            try {
                const storage = get();
                const total = storage.length;
                const values = Array.from({ length: Math.max(0, Math.min(total - offset, 100)) }, (_, index) => storage.key(index + offset));
                const names = values.filter(key => storageText(key, 1024));
                return { names, total, omitted: values.length - names.length };
            } catch { return { names: [], total: 0, omitted: 0 }; }
        };
        const local = keys(() => localStorage), session = keys(() => sessionStorage);
        const [databases, caches, registrations] = await Promise.all([
            read(async () => (await indexedDB.databases()).map(row => row.name)),
            Promise.resolve().then(() => globalThis.caches.keys()).catch(() => null),
            Promise.resolve().then(() => navigator.serviceWorker.getRegistrations()).catch(() => null),
        ]);
        if (ticket !== storageTicket || origin !== currentTopOrigin()) return null;
        const cachePage = (caches ?? []).slice(offset, offset + 100);
        const workerPage = (registrations ?? []).slice(offset, offset + 100);
        const cacheNames = cachePage.filter(name => storageText(name, 1024));
        const workers = new Map(workerPage.filter(row => currentWorkerScope(row.scope, origin)).map(row => [row.scope, row]));
        storageResources = { cacheNames, workers };
        return { ticket, origin, local: local.names, session: session.names, databases, caches: cacheNames, workers: [...workers.keys()],
            cacheAvailable: caches !== null, workerAvailable: registrations !== null,
            more: Math.max(local.total, session.total, caches?.length ?? 0, registrations?.length ?? 0) > offset + 100,
            omitted: local.omitted + session.omitted + cachePage.length - cacheNames.length + workerPage.length - workers.size };
    }

    async function removeStorageResource(ticket, origin, area, name) {
        if (!ticket || ticket !== storageTicket || origin !== currentTopOrigin() || !storageText(name, 1024)) return null;
        try {
            let removed;
            if (area === 'cache' && storageResources?.cacheNames.includes(name)) {
                removed = await globalThis.caches.delete(name);
            } else if (area === 'worker' && storageResources?.workers.has(name)) {
                removed = await storageResources.workers.get(name).unregister();
            } else return null;
            if (ticket !== storageTicket || origin !== currentTopOrigin()) return null;
            return { status: removed ? 'removed' : 'missing' };
        } catch { return null; }
    }

    function storageArea(ticket, origin, area, name) {
        if (!ticket || ticket !== storageTicket || origin !== currentTopOrigin() ||
            !storageText(name, 1024)) return null;
        if (area === 'local') return localStorage;
        if (area === 'session') return sessionStorage;
        return null;
    }

    function storageItem(ticket, origin, area, name) {
        try {
            const storage = storageArea(ticket, origin, area, name);
            if (!storage) return null;
            const value = storage.getItem(name);
            if (value === null) return { value: null };
            const revision = ++storageRevision;
            selectedStorageItem = { revision, area, name, value };
            return { revision, value: storageText(value, 32768) ? value : null };
        } catch { return null; }
    }

    function setStorageItem(ticket, origin, area, name, expected, value) {
        if (value !== null && !storageText(value, 32768)) return null;
        try {
            const storage = storageArea(ticket, origin, area, name);
            if (!storage) return null;
            let previous = null;
            if (expected !== null) {
                const item = selectedStorageItem;
                if (!item || item.revision !== expected || item.area !== area || item.name !== name) return { status: 'changed' };
                previous = item.value;
                if (!storageText(previous, 32768) && value !== null) return null;
            }
            if (storage.getItem(name) !== previous) return { status: 'changed' };
            if (value === null) storage.removeItem(name);
            else storage.setItem(name, value);
            selectedStorageItem = null;
            return { status: 'saved' };
        } catch { return null; }
    }

    globalThis.pouInspector = {
        snapshot,
        search,
        serialize,
        readPerformance,
        readStorage,
        removeStorageResource,
        storageItem,
        setStorageItem,
        context(x, y, captured) {
            selected = captured && contextNode?.isConnected ? contextNode : document.elementFromPoint(x, y);
            contextNode = null;
            return snapshot();
        },
        inspectContext(id) {
            if (!activeDocument || id !== contextID || !contextNode?.isConnected) return null;
            selected = contextNode;
            contextNode = null;
            return snapshot();
        },
        select(id) {
            const node = nodes.get(id);
            if (!activeDocument || !node?.isConnected) return null;
            selected = node;
            if (searching) node.scrollIntoView({ behavior: 'instant', block: 'center', inline: 'nearest' });
            highlight(node);
            return details(node);
        },
        edit(id, kind, name, value) {
            const node = nodes.get(id);
            if (!activeDocument || !node?.isConnected) return null;
            if (kind === 'attribute') node.setAttribute(name, value);
            if (kind === 'style') node.style.setProperty(name, value);
            const container = node.parentNode || node.parentElement;
            if (kind === 'html' && container?.children && node !== document.documentElement) {
                const index = Array.prototype.indexOf.call(container.children, node);
                node.outerHTML = value;
                selected = container.children[index] || container.host || container;
            }
            return snapshot();
        },
        start() {
            cancel();
            picking = true;
            addEventListener('pointerover', hover, true);
            addEventListener('click', pick, true);
            addEventListener('keydown', escape, true);
            pickTimer = setTimeout(() => { cancel(); report('cancel'); }, 15000);
        },
        cancel
    };
    if (android) {
        android.onmessage = async ({ data }) => {
            let command;
            try { command = JSON.parse(data); } catch { return; }
            if (!Number.isSafeInteger(command?.request)) return;
            const { request, action, id, kind, name, value, ticket, origin, area, expected, offset, mode, query } = command;
            const inspector = globalThis.pouInspector;
            let result = null;
            try {
                switch (action) {
                case 'start': androidPick = request; inspector.start(); return;
                case 'cancel': inspector.cancel(); return;
                case 'snapshot': result = inspector.snapshot(); break;
                case 'search': result = inspector.search(mode, query); break;
                case 'context': result = inspector.context(-1, -1, true); break;
                case 'select': result = inspector.select(id); break;
                case 'outerHTML': {
                    const node = nodes.get(id);
                    if (node?.isConnected && (node.parentNode || node.parentElement)?.children && node !== document.documentElement) {
                        const html = node.outerHTML;
                        if (html.length <= 32768) result = { html };
                    }
                    break;
                }
                case 'edit':
                    if (['attribute', 'style', 'html'].includes(kind) && typeof name === 'string' && name.length <= 256
                        && typeof value === 'string' && value.length <= 32768) result = inspector.edit(id, kind, name, value);
                    break;
                case 'storage':
                    result = await inspector.readStorage(offset);
                    break;
                case 'performance':
                    result = readPerformance();
                    break;
                case 'storageItem':
                    result = inspector.storageItem(ticket, origin, area, name);
                    break;
                case 'removeStorageResource':
                    result = await inspector.removeStorageResource(ticket, origin, area, name);
                    break;
                case 'setStorageItem':
                    result = inspector.setStorageItem(ticket, origin, area, name, expected, value);
                    break;
                default: return;
                }
            } catch { /* A node may detach, or a storage API may be disabled. */ }
            android.postMessage(serialize({ request, data: result }, result));
        };
    } else if (window === window.top) {
        addEventListener('DOMContentLoaded', () => report('document'), { once: true });
    }
    report('ready');
})();
