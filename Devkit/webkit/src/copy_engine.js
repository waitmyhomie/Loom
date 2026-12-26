(() => {
    const tell = text => { if (text && navigator.userActivation?.isActive) window.webkit.messageHandlers[NAME].postMessage(text); };
    window.addEventListener(NAME, event => { if (typeof event.detail === 'string') tell(event.detail); }, true);
    window.addEventListener('copy', event => {
        if (!event.isTrusted) return;
        const text = event.defaultPrevented ? event.clipboardData?.getData('text/plain') : SELECTED;
        setTimeout(() => tell(text));
    });
})();
