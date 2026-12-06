const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const script = fs.readFileSync(path.join(__dirname, '../ios/Ruhe/Resources/media.js'), 'utf8');

function player(url, platform = 'webkit') {
    const listeners = new Map();
    const reports = [];
    const postMessage = message => reports.push(JSON.parse(message));
    const page = {
        URL,
        window: {},
        location: { href: 'https://example.org/page' },
        document: {
            title: 'Test page',
            elementsFromPoint: () => [{ localName: 'video', currentSrc: url, querySelector: () => null }]
        },
        addEventListener: (name, callback) => listeners.set(name, callback),
        setTimeout: callback => callback(),
        clearTimeout: () => {}
    };
    if (platform === 'webkit') page.webkit = { messageHandlers: { download: { postMessage } } };
    else page.pouMedia = { postMessage };
    vm.runInNewContext(script, page);
    return { listeners, reports };
}

for (const url of ['', 'blob:https://example.org/id', 'https://example.org/live.m3u8', 'https://example.org/live.mpd']) {
    const { listeners, reports } = player(url);
    assert.equal(listeners.has('contextmenu'), false);
    listeners.get('touchstart')({ isTrusted: true, touches: [{ clientX: 10, clientY: 10 }] });
    assert.equal(reports.length, 0);
}
const file = player('https://example.org/clip.mp4');
file.listeners.get('touchstart')({ isTrusted: false, touches: [{ clientX: 10, clientY: 10 }] });
assert.equal(file.reports.length, 0);
file.listeners.get('touchstart')({ isTrusted: true, touches: [{ clientX: 10, clientY: 10 }] });
assert.equal(file.reports[0].url, 'https://example.org/clip.mp4');

const android = player('https://example.org/clip.mp4', 'android');
let prevented = false;
android.listeners.get('contextmenu')({ clientX: 10, clientY: 10, preventDefault: () => { prevented = true; } });
assert.equal(prevented, true);
assert.equal(android.reports[0].url, 'https://example.org/clip.mp4');
console.log('Native WebKit context menu and touch download routing passed');
