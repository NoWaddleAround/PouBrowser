{
    const sameOrigin = new URL(document.currentScript.src).origin === location.origin;
    document.getElementById(sameOrigin ? 'same' : 'third').textContent =
        sameOrigin ? 'Same-site script loaded' : 'Third-party script loaded';
}
