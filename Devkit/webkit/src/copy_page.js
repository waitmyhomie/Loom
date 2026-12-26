(() => {
    if (!window.Clipboard) return;
    const kept = Clipboard.prototype.writeText, send = window.dispatchEvent.bind(window), Message = CustomEvent;
    Clipboard.prototype.writeText = {
        writeText(text) {
            const done = Reflect.apply(kept, this, arguments);
            done.then(() => send(new Message(NAME, { detail: String(text) })), () => {});
            return done;
        },
    }.writeText;
})();
