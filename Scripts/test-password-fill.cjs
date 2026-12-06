const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')

const source = fs.readFileSync('android/app/src/main/assets/password-fill.js', 'utf8')
function documentFixture(options = {}) {
    const url = new URL('https://www.example.org:8443/login')
    const messages = []
    let active = null
    let inputs = []
    class Input {
        constructor(type, autocomplete = '', form = null) {
            Object.assign(this, { type, autocomplete, form, disabled: false, readOnly: false, isConnected: true, value: '' })
            this.events = []
        }
        getClientRects() { return [{ width: this.zeroSize ? 0 : 100, height: 20 }] }
        dispatchEvent(event) { this.events.push(event.type) }
        compareDocumentPosition(input) { return inputs.indexOf(this) < inputs.indexOf(input) ? 4 : 0 }
        set value(value) { this.text = value.replace(/[\r\n]/g, '') }
        get value() { return this.text }
    }
    class Form {
        get action() { return options.action || url.href }
    }
    const form = options.unowned ? null : new Form()
    if (options.actionField) Object.defineProperty(form, 'action', { value: '/login' })
    const submitter = { form, type: 'submit', getAttribute: () => options.overrideAction }
    const user = new Input('email', 'username', form)
    const password = new Input('password', options.autocomplete || 'current-password', form)
    if (options.replaceOnUsername) user.dispatchEvent = () => { password.isConnected = false }
    if (options.hidden) password.parentElement = { opacity: '0' }
    if (options.zeroSize) password.zeroSize = true
    inputs = options.ambiguous ? [user, password, new Input('password', 'current-password', form)] : [user, password]
    if (options.focused) active = password
    if (options.otherForm) active = new Input('search', '', new Form())
    if (options.focusedReplacement) {
        active = new Input('password', '', form)
        inputs.push(active)
    }
    const channel = { postMessage: value => messages.push(JSON.parse(value)) }
    const window = {}
    vm.runInNewContext(source, {
        self: window, top: options.frame ? {} : window,
        origin: options.opaque ? 'null' : url.origin, location: url, pouPasswordFill: channel,
        document: { visibilityState: 'visible', baseURI: url.href,
            querySelectorAll: selector => selector === 'input' ? inputs : options.overrideAction ? [submitter] : [],
            createElement: () => new Input('text'), activeElement: active },
        HTMLInputElement: Input, HTMLFormElement: Form, Node: { DOCUMENT_POSITION_FOLLOWING: 4 },
        crypto: { getRandomValues: array => array.fill(12) },
        Event: class { constructor(type) { this.type = type } }, URL, addEventListener() {},
        getComputedStyle: element => ({ visibility: 'visible', display: 'block', opacity: element.opacity || '1' }),
    })
    return {
        user, password, active, messages,
        send(overrides = {}) {
            channel.onmessage({ data: JSON.stringify({
                token: messages[0].token, id: 'check-1', origin: url.origin, url: url.href,
                user: 'demo@example.org', password: 'example-only', ...overrides,
            }) })
            return messages.at(-1)
        },
    }
}

for (const options of [{ frame: true }, { opaque: true }]) assert.deepEqual(documentFixture(options).messages, [])
for (const options of [
    { autocomplete: 'new-password' }, { ambiguous: true }, { action: 'https://other.example/' },
    { action: 'https://other.example/', actionField: true }, { overrideAction: 'https://other.example/' },
    { hidden: true }, { zeroSize: true }, { otherForm: true },
]) {
    const page = documentFixture(options)
    assert.equal(page.send().filled, false)
    assert.equal(page.password.value, '')
}
const unowned = documentFixture({ unowned: true, focused: true })
assert.equal(unowned.send().filled, true)
assert.equal(unowned.user.value, '')
const change = documentFixture({ focusedReplacement: true })
assert.equal(change.send().filled, true)
assert.equal(change.password.value, 'example-only')
assert.equal(change.active.value, '')
const rebuilt = documentFixture({ replaceOnUsername: true })
assert.equal(rebuilt.send().filled, false)
assert.equal(rebuilt.password.value, '')
const good = documentFixture({ focused: true })
for (const field of [{ origin: 'https://www.example.org' }, { token: 'another document' }, { url: 'https://www.example.org:8443/other' }]) {
    good.send(field)
    assert.equal(good.password.value, '')
}
assert.equal(good.send({ password: 'bad\nvalue' }).filled, false)
assert.equal(good.password.value, '')
assert.equal(good.user.value, '')
assert.equal(good.send().filled, true)
assert.equal(good.user.value, 'demo@example.org')
assert.equal(good.password.value, 'example-only')
assert.deepEqual(good.password.events, ['input', 'change'])
console.log('Password helper binds fill to the current origin, document and login fields')
