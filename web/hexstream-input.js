// Zero-dependency browser snippet connecting to `hexstream serve` localhost SSE.
// Inserts final remote utterances into a `<textarea>` or `<input>` while preserving
// human edits, caret position, and native Undo (`Ctrl+Z` / `Cmd+Z`).
export function attachHexstreamInput({
  target,
  url = "http://127.0.0.1:7742/events",
  token = "",
  role = "remote",
  onHealth = null,
  onMeeting = null,
  onError = null,
} = {}) {
  const el = typeof target === "string" ? document.querySelector(target) : target;
  if (!el || !(el instanceof HTMLTextAreaElement || el instanceof HTMLInputElement)) {
    throw new TypeError("attachHexstreamInput requires a <textarea> or <input> target");
  }
  const streamUrl = token
    ? `${url}${url.includes("?") ? "&" : "?"}token=${encodeURIComponent(token)}`
    : url;
  const source = new EventSource(streamUrl);

  const insertLine = (text) => {
    const clean = String(text || "").trim();
    if (!clean) return;
    const before = el.value;
    const prefix = before.length > 0 && !before.endsWith("\n") ? "\n" : "";
    const insertion = `${prefix}${clean}\n`;
    const active = document.activeElement === el;
    const start = active ? el.selectionStart : before.length;
    const end = active ? el.selectionEnd : before.length;
    el.focus({ preventScroll: true });
    el.setSelectionRange(before.length, before.length);
    let inserted = false;
    try {
      inserted = document.execCommand("insertText", false, insertion);
    } catch {
      inserted = false;
    }
    if (!inserted) {
      el.setRangeText(insertion, before.length, before.length, "end");
      el.dispatchEvent(new Event("input", { bubbles: true }));
    }
    if (active && start !== before.length) {
      el.setSelectionRange(start, end);
    }
  };

  source.addEventListener("utterance", (ev) => {
    try {
      const payload = JSON.parse(ev.data);
      if (payload.isFinal !== false && (!role || payload.role === role)) {
        insertLine(payload.text);
      }
    } catch (err) {
      if (onError) onError(err);
    }
  });
  source.addEventListener("health", (ev) => { if (onHealth) onHealth(JSON.parse(ev.data)); });
  source.addEventListener("meeting.started", (ev) => { if (onMeeting) onMeeting("started", JSON.parse(ev.data)); });
  source.addEventListener("meeting.ended", (ev) => { if (onMeeting) onMeeting("ended", JSON.parse(ev.data)); });
  source.addEventListener("meeting.reconciled", (ev) => { if (onMeeting) onMeeting("reconciled", JSON.parse(ev.data)); });
  source.addEventListener("error", (err) => { if (onError) onError(err); });
  return { close: () => source.close(), source };
}
