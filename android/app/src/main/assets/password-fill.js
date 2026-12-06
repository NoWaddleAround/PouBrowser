(() => {
    if (self !== top || origin === 'null' || origin !== location.origin ||
        (location.protocol !== 'https:' && !['localhost', '127.0.0.1'].includes(location.hostname))) return;
    const channel = pouPasswordFill;
    const token = Array.from(crypto.getRandomValues(new Uint8Array(16)),
        byte => byte.toString(16).padStart(2, '0')).join('');
    const report = value => channel.postMessage(JSON.stringify(value));
    const ready = () => report({ token });
    const hasHint = (input, hint) => input.autocomplete.toLowerCase().split(/\s+/).includes(hint);
    const value = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
    const formAction = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'action').get;

    function visible(input) {
        if (!(input instanceof HTMLInputElement) || !input.isConnected || input.disabled || input.readOnly ||
            getComputedStyle(input).visibility !== 'visible' ||
            !Array.from(input.getClientRects()).some(rect => rect.width > 0 && rect.height > 0)) return false;
        for (let element = input; element; element = element.parentElement) {
            const style = getComputedStyle(element);
            if (Number(style.opacity) === 0 || style.display === 'none' || style.contentVisibility === 'hidden') return false;
        }
        return true;
    }

    function localDestination(form) {
        if (!form) return true;
        if (new URL(formAction.call(form), location.href).origin !== origin) return false;
        return Array.from(document.querySelectorAll('button[formaction],input[formaction]')).every(control => {
            if (control.form !== form || !['submit', 'image'].includes(control.type)) return true;
            const action = control.getAttribute('formaction');
            return new URL(action || location.href, document.baseURI).origin === origin;
        });
    }

    const passwordField = input => visible(input) && input.type === 'password' &&
        !hasHint(input, 'new-password') && !hasHint(input, 'one-time-code');
    function representable(input, text) {
        const probe = document.createElement('input');
        probe.type = input.type;
        value.set.call(probe, text);
        return value.get.call(probe) === text;
    }
    function update(input, text) {
        value.set.call(input, text);
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
    }

    function fill(user, secret, url) {
        const fields = Array.from(document.querySelectorAll('input'));
        const candidates = fields.filter(passwordField);
        const active = document.activeElement;
        const activeForm = active?.form || active?.closest?.('form');
        const matching = activeForm ? candidates.filter(input => input.form === activeForm)
            : active instanceof HTMLInputElement ? candidates.filter(input => input === active) : candidates;
        const explicit = matching.filter(input => hasHint(input, 'current-password'));
        const choices = explicit.length ? explicit : matching;
        const password = choices.length === 1 ? choices[0] : null;
        if (!password || !representable(password, secret)) return false;
        const form = password.form;
        if (!localDestination(form)) return false;
        const related = form ? fields.filter(input => visible(input) && input.form === form &&
            ['text', 'email', 'tel'].includes(input.type) && !hasHint(input, 'one-time-code')) : [];
        const named = related.filter(input => hasHint(input, 'username'));
        const preceding = related.filter(input => input.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING);
        const username = named.length === 1 ? named[0] : named.length === 0 && preceding.length === 1 ? preceding[0] : null;
        if (username && user) {
            if (!representable(username, user)) return false;
            update(username, user);
        }
        if (location.href !== url || !passwordField(password) || password.form !== form || !localDestination(form)) return false;
        update(password, secret);
        return password.isConnected && value.get.call(password) === secret;
    }

    channel.onmessage = event => {
        try {
            const request = JSON.parse(event.data);
            if (request.token !== token || request.origin !== origin || request.url !== location.href ||
                document.visibilityState !== 'visible' || typeof request.id !== 'string' ||
                typeof request.user !== 'string' || typeof request.password !== 'string') return;
            let filled = false;
            try { filled = fill(request.user, request.password, request.url); } catch { }
            report({ token, id: request.id, filled });
        } catch { }
    };
    addEventListener('pageshow', ready);
    ready();
})();
