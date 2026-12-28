// Runs in every page after dom.js. Reports what the person's own finger does. The app ignores it unless a lesson is on.
const tell = (kind, e, text) => webkit.messageHandlers.teach.postMessage({
  kind, role: roleOf(e), label: labelOf(e), secure: isSecret(e),
  // Private values never leave the page.
  text: isSecret(e) ? "" : squeeze(text, 500),
});
const valueOf = (e) => (e.isContentEditable ? e.innerText : e.value);
const origin = (ev) => ev.composedPath()[0];
// isTrusted is false for the agent's own touches.
addEventListener("click", (ev) => {
  // detail 0 is the click a browser makes up when return is pressed in a form.
  const e = ev.isTrusted && ev.detail > 0 && origin(ev).closest?.(NAMED);
  if (e && e.tagName !== "SELECT") tell("tap", e.tagName === "LABEL" && e.control ? e.control : e, "");
}, true);
addEventListener("change", (ev) => {
  const e = origin(ev);
  if (ev.isTrusted && isTextInput(e)) tell("type", e, valueOf(e));
}, true);
addEventListener("keydown", (ev) => {
  const e = origin(ev);
  if (ev.isTrusted && ev.key === "Enter" && e.tagName === "INPUT" && isTextInput(e)) tell("submit", e, valueOf(e));
}, true);
