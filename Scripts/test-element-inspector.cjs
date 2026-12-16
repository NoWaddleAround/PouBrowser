const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

class Element {
    constructor(name, id = '') {
        this.localName = name;
        this.id = id;
        this.children = [];
        this.classList = [];
        this.attributes = [];
        this.isConnected = true;
        this.style = { setProperty: (name, value) => (this.style[name] = value) };
    }

    getAttribute(name) { return this.attributes.find(attribute => attribute.name === name)?.value ?? null; }
    scrollIntoView(options) { this.scrollBehavior = options.behavior; }
    getRootNode() { return this.root ?? this.parentElement?.getRootNode(); }
    matches(selector) {
        if (selector === '[') throw new SyntaxError('Invalid CSS selector');
        return selector === this.localName || selector === '#' + this.id;
    }
    setAttribute(name, value) {
        this.attributes = this.attributes.filter(attribute => attribute.name !== name);
        this.attributes.push({ name, value });
    }
    cloneNode() { return { outerHTML: `<${this.localName}></${this.localName}>` }; }
    getBoundingClientRect() { return { width: 40, height: 20, left: 2, top: 3 }; }
    append(child) { child.parentElement = this; this.children.push(child); }
    remove() { this.parentElement.children = this.parentElement.children.filter(child => child !== this); }
}

const root = new Element('html');
const host = new Element('article', 'host');
host.outerHTML = '<article><span>child content</span></article>';
const shadowButton = new Element('button', 'shadow-button');
const shadowText = { nodeType: 3, data: 'Save changes', parentElement: shadowButton };
const directShadowText = { nodeType: 3, data: 'Direct shadow text', parentElement: null };
function* elements(node) {
    for (const child of node.children ?? []) { yield child; yield* elements(child); }
}
function queryElements(parent, query) {
    if (query === '[') throw new SyntaxError('Invalid CSS selector');
    return Array.from(elements(parent)).filter(node => node.matches(query));
}
const declaration = (name, value, priority = '') => Object.assign([name], {
    getPropertyValue: () => value,
    getPropertyPriority: () => priority
});
class CSSStyleRule {
    constructor(selectorText, style) { Object.assign(this, { selectorText, style }); }
}
class CSSMediaRule {
    constructor(conditionText, cssRules) { Object.assign(this, { conditionText, cssRules }); }
}
class CSSSupportsRule extends CSSMediaRule {}
class CSSLayerBlockRule {
    constructor(cssRules) { this.cssRules = cssRules; }
}
class CSSNamespaceRule {}
const shadowRules = [new CSSMediaRule('(min-width: 20px)', [new CSSStyleRule('button', declaration('color', 'green', 'important'))]),
    new CSSMediaRule('(min-width: 9000px)', [new CSSStyleRule('button', declaration('color', 'red'))]),
    new CSSSupportsRule('(display: grid)', [new CSSLayerBlockRule([new CSSStyleRule('button', declaration('display', 'grid'))])]),
    new CSSSupportsRule('(display: unsupported)', [new CSSStyleRule('button', declaration('color', 'purple'))])];
host.shadowRoot = {
    host,
    children: [shadowButton],
    querySelectorAll(query) { return queryElements(this, query); },
    adoptedStyleSheets: [{ cssRules: shadowRules }]
};
directShadowText.parentNode = host.shadowRoot;
shadowButton.root = host.shadowRoot;
root.append(host);
for (let index = 0; index < 600; index++) root.append(new Element('div'));
const end = new Element('footer', 'end');
end.style = declaration('display', 'flex');
root.append(end);
const blockedSheet = { get cssRules() { throw new Error('CSSOM denied'); } };

const events = new Map();
const reported = [];
const world = vm.createContext({
    Element,
    URL,
    TextEncoder,
    crypto: require('node:crypto').webcrypto,
    CSS: { supports: condition => condition === '(display: grid)' },
    matchMedia: query => ({ matches: !query.includes('9000') }),
    document: {
        documentElement: root,
        querySelectorAll(query) { return query === ':scope' ? [root] : queryElements({ children: [root] }, query); },
        createTreeWalker(start, filter) {
            function* walk(node) {
                for (const child of node.children ?? []) { yield child; yield* walk(child); }
                if (node === shadowButton && (filter & 4)) yield shadowText;
                if (node === host.shadowRoot && (filter & 4)) yield directShadowText;
            }
            const nodes = walk(start === this ? { children: [root] } : start);
            return { nextNode: () => nodes.next().value ?? null };
        },
        evaluate(query) {
            if (query !== '//footer') throw new SyntaxError('Invalid XPath');
            let current = end;
            return { iterateNext() { const next = current; current = null; return next; } };
        },
        styleSheets: [blockedSheet, { disabled: true, cssRules: [new CSSStyleRule('article', declaration('color', 'red'))] },
            { cssRules: [new CSSNamespaceRule(), new CSSStyleRule('article', declaration('color', 'purple'))] },
            { href: 'https://example.com/layout.css?token=hidden#source', cssRules: [
                new CSSStyleRule('button', declaration('color', 'blue')),
                new CSSStyleRule('article', declaration('display', 'grid'))
            ] }],
        createElement: name => new Element(name),
        elementFromPoint: (x, y) => x === 2 && y === 3 ? host : null
    },
    getComputedStyle: node => Object.assign(['display'], {
        getPropertyValue: name => node.style[name] ?? (name === 'display' ? 'block' : '')
    }),
    NodeFilter: { SHOW_ELEMENT: 1, SHOW_TEXT: 4 },
    XPathResult: { ORDERED_NODE_ITERATOR_TYPE: 5 },
    addEventListener: (name, listener) => events.set(name, listener),
    removeEventListener: name => events.delete(name),
    setTimeout: () => 1,
    clearTimeout: () => {},
    getSelection: () => 'copied text',
    webkit: { messageHandlers: {
        inspectTarget: { postMessage: value => reported.push(value) },
        clipboardOriginal: { postMessage: value => reported.push(value) }
    } }
});
root.root = world.document;
world.window = world;
world.window.top = world.window;
const script = fs.readFileSync(path.join(__dirname, '../ios/Ruhe/Resources/inspector.js'), 'utf8');
world.location = new URL('https://example.test/active?current=private#hidden');
const performanceEvents = new Map();
world.performance = {
    now: () => 0,
    addEventListener: (name, listener) => performanceEvents.set(name, listener),
    getEntriesByType(type) {
        if (type === 'navigation') return [{ name: 'https://example.test/active?current=private#hidden',
            startTime: 0, duration: 182, responseStatus: 200, requestStart: 10, responseStart: 43, responseEnd: 72 }];
        if (type === 'paint') return [{ name: 'first-contentful-paint', startTime: 54 }];
        return [{ name: 'https://example.test/resource?secret=hidden#x', startTime: 60, duration: 15,
            initiatorType: 'fetch', responseStart: 67, responseEnd: 75 }];
    },
};
vm.runInContext(script, world);
const inspector = world.pouInspector;
const timings = inspector.readPerformance(1000);
assert.equal(timings.origin, 'https://example.test');
assert.equal(timings.document.url, 'https://example.test/active');
assert.equal(timings.document.status, 200);
assert.equal(timings.document.initiator, 'document');
assert.equal(timings.document.receive, 29);
assert.equal(timings.navigation.firstByte, 33);
assert.equal(timings.resources[0].url, 'https://example.test/resource');
assert.equal(timings.resources[0].receive, 8);
assert.equal(inspector.readPerformance(1001), null);
assert.equal(timings.bufferFull, false);
performanceEvents.get('resourcetimingbufferfull')({ isTrusted: false });
assert.equal(inspector.readPerformance(1000).bufferFull, false);
performanceEvents.get('resourcetimingbufferfull')({ isTrusted: true });
assert.equal(inspector.readPerformance(1000).bufferFull, true);
const event = (node, isTrusted = true) => ({
    isTrusted,
    composedPath: () => [node],
    preventDefault() { this.prevented = true; },
    stopImmediatePropagation() {}
});

assert.deepEqual(reported.map(value => value.event), ['ready']);
const frameDocument = reported[0].document;
assert.match(frameDocument, /^[0-9a-f]{32}$/);
events.get('contextmenu')(event(shadowButton, false));
assert.deepEqual(reported.map(value => value.event), ['ready']);
const article = inspector.context(2, 3, false).detail;
assert.match(article.html, /article/);
assert.equal(article.styles.limited, true);
assert.equal(article.styles.rules.length, 1);
assert.equal(article.styles.rules[0].selector, 'article');
assert.equal(article.styles.rules[0].source, 'example.com/layout.css');
assert.equal(article.styles.rules[0].declarations[0].value, 'grid');

events.get('contextmenu')(event(shadowButton));
const selected = inspector.context(-1, -1, true);
assert.match(selected.rows.find(row => row.id === selected.detail.id).label, /button#shadow-button/);
assert.equal(selected.rows.find(row => row.id === selected.detail.id).depth, 2);
assert.equal(selected.detail.styles.limited, false);
assert.equal(selected.detail.styles.rules.length, 2);
assert.equal(selected.detail.styles.rules[0].declarations[0].value, 'green');
assert.equal(selected.detail.styles.rules[0].declarations[0].important, true);
assert.equal(selected.detail.styles.rules[1].declarations[0].value, 'grid');

const footerSearch = inspector.search('css', '#end');
assert.equal(footerSearch.search, 'complete');
assert.deepEqual(Array.from(footerSearch.rows, row => row.label), ['footer#end']);
assert.equal(inspector.select(footerSearch.rows[0].id).html, '<footer></footer>');
assert.equal(end.scrollBehavior, 'instant');
assert.deepEqual(Array.from(inspector.search('text', 'SAVE CHANGES').rows, row => row.label), ['button#shadow-button']);
assert.deepEqual(Array.from(inspector.search('text', 'direct shadow text').rows, row => row.label), ['article#host']);
assert.deepEqual(Array.from(inspector.search('css', ':scope').rows, row => row.label), ['html']);
assert.deepEqual(Array.from(inspector.search('css', '#shadow-button').rows, row => row.label), ['button#shadow-button']);
assert.deepEqual(Array.from(inspector.search('xpath', '//footer').rows, row => row.label), ['footer#end']);
assert.equal(inspector.search('css', '[').search, 'invalid');
assert.equal(inspector.search('xpath', '//*[').search, 'invalid');
assert.equal(inspector.search('css', 'div').rows.length, 100);
assert.equal(inspector.search('css', 'div').search, 'limited');
assert.equal(inspector.search('text', 'x'.repeat(513)).search, 'invalid');
assert.equal(inspector.search('css', '#not-present').rows.length, 0);
assert.equal(inspector.snapshot().search, undefined);
const departedResult = inspector.search('css', '#end');
events.get('pagehide')({ isTrusted: true });
assert.equal(reported.at(-1).event, 'depart');
assert.equal(reported.at(-1).document, frameDocument);
assert.equal(inspector.select(departedResult.rows[0].id), null);
events.get('pageshow')({ isTrusted: true, persisted: true });
assert.equal(inspector.select(departedResult.rows[0].id), null);
events.get('contextmenu')(event(shadowButton));
inspector.context(-1, -1, true);

const macEvents = new Map(), macCapture = new Map(), macMenus = [];
const mac = vm.createContext({ ...world,
    addEventListener: (name, listener, capture) => { macEvents.set(name, listener); macCapture.set(name, Boolean(capture)); },
    webkit: { messageHandlers: { inspectTarget: { postMessage() {} }, clipboardOriginal: { postMessage() {} },
        browserContextMenu: { postMessage: value => macMenus.push(JSON.parse(value)) } } } });
mac.window = mac;
mac.top = mac;
vm.runInContext(script, mac);
assert.equal(macCapture.get('contextmenu'), false);
const link = Object.assign(new Element('a'), { href: 'https://example.test/target' });
const image = Object.assign(new Element('img'), { currentSrc: 'https://example.test/image.png' });
const macClick = extra => ({ ...event(shadowButton), cancelable: true, clientX: 16, clientY: 28,
    composedPath: () => [shadowButton, image, link], ...extra });
const syntheticMenu = macClick({ isTrusted: false });
const systemMenu = macClick({ shiftKey: true });
const siteMenu = macClick({ defaultPrevented: true });
macEvents.get('contextmenu')(syntheticMenu);
macEvents.get('contextmenu')(systemMenu);
macEvents.get('contextmenu')(siteMenu);
assert.equal(syntheticMenu.prevented, undefined);
assert.equal(systemMenu.prevented, undefined);
assert.equal(siteMenu.prevented, undefined);
assert.equal(macMenus.length, 0);
const firstMenu = macClick();
macEvents.get('contextmenu')(firstMenu);
assert.equal(firstMenu.prevented, true);
assert.equal(macMenus[0].link, 'https://example.test/target');
assert.equal(macMenus[0].image, 'https://example.test/image.png');
macEvents.get('contextmenu')(macClick({ composedPath: () => [host] }));
assert.equal(mac.pouInspector.inspectContext(macMenus[0].id), null);
assert.match(mac.pouInspector.inspectContext(macMenus[1].id).detail.html, /article/);
assert.equal(mac.pouInspector.inspectContext(macMenus[1].id), null);
const edited = inspector.edit(selected.detail.id, 'style', 'display', 'grid');
assert.equal(edited.detail.computed.find(property => property.name === 'display').value, 'grid');

inspector.start();
const click = event(end);
events.get('click')(click);
assert.equal(click.prevented, true);
assert.equal(events.has('click'), false);
assert.equal(reported.at(-1).event, 'pick');
const snapshot = inspector.snapshot();
assert.equal(snapshot.rows.length, 501);
assert.equal(snapshot.rows.find(row => row.id === snapshot.detail.id).label, 'footer');
assert.equal(snapshot.detail.styles.rules[0].selector, '');
assert.equal(snapshot.detail.styles.rules[0].declarations[0].value, 'flex');
const large = { detail: { ...snapshot.detail, html: '', styles: { ...snapshot.detail.styles } } };
const count = Math.ceil((3_000_001 - Buffer.byteLength(JSON.stringify(large))) / 3);
large.detail.html = '中'.repeat(count);
const clipped = JSON.parse(inspector.serialize(large));
assert.equal(clipped.detail.html.length, count);
assert.equal(clipped.detail.styles.limited, true);
assert.equal(clipped.detail.styles.rules.length, 0);
assert.ok(Buffer.byteLength(JSON.stringify(clipped)) <= 3_000_000);
assert.equal(inspector.select(-1), null);
events.get('copy')(event(host, false));
assert.equal(reported.at(-1).event, 'pick');
events.get('copy')(event(host));
assert.equal(reported.at(-1), 'copied text');

const androidReports = [];
const androidBridge = { postMessage: value => androidReports.push(value) };
const values = new Map([['theme', 'light'], ['lang', 'de']]);
const mockStorage = entries => ({
    get length() { return entries.size; },
    key: index => [...entries.keys()][index] ?? null,
    getItem: key => entries.get(key) ?? null,
    setItem: (key, value) => entries.set(key, value),
    removeItem: key => entries.delete(key),
});
const cachedNames = new Set(['offline', 'keep', 'x'.repeat(1025)]);
const workerScope = 'https://example.test:8443/app';
const otherLocalWorker = 'https://example.test:8443/keep';
const workerScopes = new Set([workerScope, otherLocalWorker, 'https://other.test/app']);
const android = vm.createContext({
    Element,
    URL,
    CSS: world.CSS,
    NodeFilter: world.NodeFilter,
    XPathResult: world.XPathResult,
    document: world.document,
    matchMedia: world.matchMedia,
    getComputedStyle: world.getComputedStyle,
    addEventListener: world.addEventListener,
    removeEventListener: world.removeEventListener,
    setTimeout: world.setTimeout,
    clearTimeout: world.clearTimeout,
    pouElements: androidBridge,
    location: new URL('https://example.test:8443/path'),
    crypto: require('node:crypto').webcrypto,
    performance: {
        now: () => 0,
        getEntriesByType(type) {
            if (type === 'navigation') return [{ requestStart: 5, responseStart: 45,
                domContentLoadedEventEnd: 122, loadEventEnd: 148 }];
            if (type === 'paint') return [{ name: 'first-contentful-paint', startTime: 63.4 }];
            return [{ name: 'https://name:secret@example.test:8443/slow?key=dummy#id', duration: 61,
                startTime: 10, initiatorType: 'fetch', responseStatus: 200, transferSize: 1024, nextHopProtocol: 'h2' },
            { name: 'https://another.test/image.png', duration: 8, startTime: 0, initiatorType: 'img',
                responseStatus: 0, transferSize: 0 },
            { name: 'https://example.test:8443/cached', duration: 1, startTime: 9, initiatorType: 'link',
                responseStatus: 200, transferSize: 0, encodedBodySize: 400 },
            { name: 'blob:https://example.test/123', duration: 5000 }];
        },
    },
    localStorage: mockStorage(values),
    sessionStorage: mockStorage(new Map([['current-tab', 'one']])),
    indexedDB: { databases: async () => [{ name: 'articles', version: 1 }, { name: undefined }] },
    caches: { keys: async () => [...cachedNames], delete: async name => cachedNames.delete(name) },
    navigator: { serviceWorker: { getRegistrations: async () => [...workerScopes].map(scope => ({
        scope, unregister: async () => workerScopes.delete(scope),
    })) } },
});
android.window = android;
android.top = android;
vm.runInContext(script, android);
assert.deepEqual(androidReports, ['ready']);
const submit = message => androidBridge.onmessage({ data: JSON.stringify(message) });
const lastData = () => JSON.parse(androidReports.at(-1));
const runAndroid = async () => {
    await submit({ action: 'search', request: 89, mode: 'css', query: '#end' });
    const result = lastData();
    assert.equal(result.request, 89);
    assert.equal(result.data.search, 'complete');
    assert.equal(result.data.rows[0].label, 'footer#end');
    await submit({ action: 'select', request: 90, id: result.data.rows[0].id });
    assert.equal(lastData().data.id, result.data.rows[0].id);
    await submit({ action: 'performance', request: 91 });
    const timings = lastData().data;
    assert.deepEqual(timings.navigation, { firstByte: 40, contentReady: 122, load: 148, firstContentfulPaint: 63 });
    assert.deepEqual(timings.resources, [
        { url: 'https://example.test:8443/slow', start: 10, duration: 61, initiator: 'fetch', status: 200,
            bytes: 1024, protocol: 'h2', receive: null },
        { url: 'https://another.test/image.png', start: 0, duration: 8, initiator: 'img', status: null,
            bytes: null, protocol: '', receive: null },
        { url: 'https://example.test:8443/cached', start: 9, duration: 1, initiator: 'link', status: 200,
            bytes: 0, protocol: '', receive: null },
    ]);
    assert.equal(timings.limited, false);
    const originalTimeline = android.performance.getEntriesByType;
    android.performance.getEntriesByType = type => type === 'resource' ? Array.from({ length: 106 }, (_, index) => ({
        name: 'https://example.test/timing/' + index, duration: index, startTime: 1,
    })) : originalTimeline(type);
    await submit({ action: 'performance', request: 94 });
    assert.equal(lastData().data.limited, true);
    assert.equal(lastData().data.resources.length, 100);
    assert.equal(lastData().data.resources[0].duration, 105);
    assert.equal(lastData().data.resources.at(-1).duration, 6);
    android.performance.getEntriesByType = originalTimeline;
    await submit({ action: 'snapshot', request: 1 });
    const snapshot = lastData();
    assert.equal(snapshot.request, 1);
    assert.equal(snapshot.data.rows[0].label, 'html');
    await submit({ action: 'start', request: 2 });
    events.get('click')(event(shadowButton, false));
    assert.equal(lastData().request, 1);
    events.get('click')(event(shadowButton));
    assert.deepEqual(lastData(), { event: 'pick', request: 2 });
    await submit({ action: 'snapshot', request: 3 });
    assert.match(lastData().data.detail.html, /button/);
    assert.equal(lastData().data.detail.styles.rules[0].declarations[0].value, 'green');
    await submit({ action: 'edit', request: 4, id: lastData().data.detail.id, kind: 'style', name: 'display', value: 'grid' });
    assert.equal(lastData().data.detail.computed.find(property => property.name === 'display').value, 'grid');
    await submit({ action: 'storage', request: 5 });
    const { ticket, origin, workers, more, omitted, cacheAvailable, workerAvailable, ...names } = lastData().data;
    assert.match(ticket, /^[\da-f]{32}$/);
    assert.equal(origin, 'https://example.test:8443');
    assert.deepEqual(workers, [workerScope, otherLocalWorker]);
    assert.equal(more, false);
    assert.equal(omitted, 2);
    assert.equal(cacheAvailable && workerAvailable, true);
    assert.deepEqual(names, {
        local: ['theme', 'lang'], session: ['current-tab'], databases: ['articles'], caches: ['offline', 'keep']
    });
    const removeResource = { action: 'removeStorageResource', request: 94, ticket, origin };
    await submit({ ...removeResource, area: 'cache', name: 'offline', origin: 'https://example.test' });
    assert.equal(lastData().data, null);
    await submit({ ...removeResource, area: 'cache', name: 'x'.repeat(1024) });
    assert.equal(lastData().data, null);
    await submit({ ...removeResource, area: 'worker', name: 'https://other.test/app' });
    assert.equal(lastData().data, null);
    await submit({ ...removeResource, area: 'cache', name: 'offline' });
    assert.deepEqual(lastData().data, { status: 'removed' });
    assert.equal(cachedNames.has('keep'), true);
    await submit({ ...removeResource, area: 'cache', name: 'offline' });
    assert.deepEqual(lastData().data, { status: 'missing' });
    await submit({ ...removeResource, area: 'worker', name: workerScope });
    assert.deepEqual(lastData().data, { status: 'removed' });
    assert.deepEqual([...workerScopes], [otherLocalWorker, 'https://other.test/app']);
    cachedNames.add('offline');
    for (let index = 0; index < 100; index++) cachedNames.add('cache-' + index);
    await submit({ action: 'storage', request: 95 });
    assert.equal(lastData().data.more, true);
    await submit({ action: 'storage', request: 96, offset: 100 });
    assert.deepEqual(lastData().data.caches, ['cache-97', 'cache-98', 'cache-99']);
    await submit({ ...removeResource, area: 'cache', name: 'cache-99' });
    assert.deepEqual(lastData().data, { status: 'removed' });
    for (let index = 0; index < 100; index++) cachedNames.delete('cache-' + index);
    cachedNames.delete('x'.repeat(1025));
    workerScopes.delete('https://other.test/app');
    await submit({ action: 'storageItem', request: 50, ticket, origin, area: 'local', name: 'theme' });
    assert.equal(lastData().data.value, 'light');
    const key = 'theme"\\☃';
    const item = { action: 'setStorageItem', request: 51, ticket, origin, area: 'local', name: key };
    const read = async (name, area = 'local') => {
        await submit({ action: 'storageItem', request: 50, ticket, origin, area, name });
        return lastData().data;
    };
    await submit({ ...item, expected: null, value: '' });
    assert.equal(lastData().data.status, 'saved');
    await submit({ ...item, expected: null, value: 'duplicate' });
    assert.equal(lastData().data.status, 'changed');
    const created = await read(key);
    assert.equal(created.value, '');
    await submit({ ...item, expected: created.revision, value: 'updated\nvalue' });
    assert.equal(values.get(key), 'updated\nvalue');
    const edited = await read(key);
    values.set(key, 'page changed the value');
    await submit({ ...item, expected: edited.revision, value: 'must not overwrite' });
    assert.equal(lastData().data.status, 'changed');
    assert.equal(values.get(key), 'page changed the value');
    const current = await read(key);
    await submit({ ...item, expected: current.revision, value: null, origin: 'https://another.test' });
    assert.equal(lastData().data, null);
    assert.equal(values.get(key), 'page changed the value');
    await submit({ ...item, expected: current.revision, value: null });
    assert.equal(values.has(key), false);
    await submit({ ...item, area: 'session', name: 'theme', expected: null, value: 'tab setting' });
    assert.equal(values.get('theme'), 'light');
    const session = await read('theme', 'session');
    assert.equal(session.value, 'tab setting');
    await submit({ ...item, area: 'session', name: 'theme', expected: session.revision, value: null });
    assert.equal((await read('theme', 'session')).value, null);
    assert.equal(values.get('theme'), 'light');
    values.set('oversized', 'x'.repeat(32769));
    values.set('x'.repeat(1025), 'unlisted');
    const large = await read('oversized');
    assert.equal(large.value, null);
    assert.equal(Number.isInteger(large.revision), true);
    await submit({ action: 'storage', request: 53 });
    assert.equal(lastData().data.local.length, 3);
    assert.equal(lastData().data.local.some(name => name.length >= 1024), false);
    assert.equal(lastData().data.omitted, 1);
    await submit({ ...item, name: 'oversized', expected: large.revision, value: null });
    assert.equal(lastData().data.status, 'saved');
    assert.equal(values.has('oversized'), false);
    values.set('unpaired\uD800', 'invalid key');
    values.set('smile😀', 'valid key');
    values.set('undisplayable', 'broken\uD800');
    await submit({ action: 'storage', request: 53 });
    assert.equal(lastData().data.omitted, 2);
    assert.equal(lastData().data.local.includes('smile😀'), true);
    const undisplayable = await read('undisplayable');
    assert.equal(undisplayable.value, null);
    await submit({ ...item, name: 'undisplayable', expected: undisplayable.revision, value: null });
    assert.equal(lastData().data.status, 'saved');
    for (let index = 0; index < 115; index++) values.set(`page ${index}`, 'value');
    await submit({ action: 'storage', request: 53 });
    assert.equal(lastData().data.more, true);
    await submit({ action: 'storage', request: 53, offset: 100 });
    assert.equal(lastData().data.more, false);
    assert.equal(lastData().data.local.includes('page 114'), true);
    android.top = {};
    await submit({ action: 'performance', request: 92 });
    assert.equal(lastData().data, null);
    await submit({ action: 'storage', request: 54 });
    assert.equal(lastData().data, null);
    await submit({ ...item, expected: null, value: 'child frame' });
    assert.equal(lastData().data, null);
    android.top = android;
    events.get('contextmenu')(event(host));
    await submit({ action: 'context', request: 6 });
    const target = lastData().data.detail;
    assert.equal(target.html, '<article></article>');
    await submit({ action: 'outerHTML', request: 7, id: target.id });
    assert.equal(lastData().data.html, '<article><span>child content</span></article>');
    host.outerHTML = 'x'.repeat(32769);
    await submit({ action: 'outerHTML', request: 8, id: target.id });
    assert.equal(lastData().data, null);
    await submit({ action: 'start', request: 9 });
    events.get('pagehide')({ isTrusted: true });
    assert.equal(androidReports.at(-1), 'depart');
    await submit({ action: 'performance', request: 93 });
    assert.equal(lastData().data, null);
    assert.equal(events.has('click'), false);
    events.get('pageshow')({ isTrusted: true, persisted: true });
    assert.equal(androidReports.at(-1), 'ready');
    await submit({ ...item, expected: null, value: 'stale document' });
    assert.equal(lastData().data, null);
    await submit({ ...removeResource, area: 'cache', name: 'offline' });
    assert.equal(lastData().data, null);
    assert.equal(cachedNames.has('offline'), true);
    await submit({ action: 'storage', request: 55 });
    assert.notEqual(lastData().data.ticket, ticket);
    android.navigator.serviceWorker = undefined;
    await submit({ action: 'storage', request: 97 });
    assert.equal(lastData().data.workerAvailable, false);
};
runAndroid().then(() => console.log('Elements inspector behavior passed'))
    .catch(error => { console.error(error); process.exitCode = 1; });
