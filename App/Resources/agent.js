// Body of callAsyncJavaScript, after dom.js. Arguments: op, id, label, text, submit, down.
const store = (globalThis.__nabra ??= { els: [] });

const collect = () => {
  const out = [];
  const visit = (root, ox, oy) => {
    for (const e of root.querySelectorAll("*")) {
      if (e.shadowRoot) visit(e.shadowRoot, ox, oy);
      if (e.tagName === "IFRAME") {
        let d = null;
        try { d = e.contentDocument; } catch (x) {}
        if (d?.body) { const r = e.getBoundingClientRect(); visit(d, ox + r.left, oy + r.top); }
        continue;
      }
      if (!e.matches(NAMED) || e.disabled) continue;
      if (e.tagName === "LABEL" && e.control) continue;
      // The outer control speaks for what is inside it.
      if (e.parentElement?.closest("button,a[href],[role=button]")) continue;
      const r = e.getBoundingClientRect();
      const top = r.top + oy, left = r.left + ox;
      if (r.width < 4 || r.height < 4 || top + r.height < 0 || top > innerHeight * 2 || left + r.width < 0 || left > innerWidth) continue;
      const s = getComputedStyle(e);
      if (s.visibility === "hidden" || +s.opacity === 0) continue;
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      if (top + r.height / 2 > 0 && top + r.height / 2 < innerHeight && left + r.width / 2 > 0 && left + r.width / 2 < innerWidth) {
        // Skip what a dialog or banner covers.
        const hit = root.elementFromPoint?.(cx, cy);
        if (hit && hit !== e && !e.contains(hit) && !hit.contains(e) && !hit.shadowRoot) continue;
      }
      out.push({ e, x: (left + r.width / 2) / innerWidth, y: (top + r.height / 2) / innerHeight });
      if (out.length >= 250) return;
    }
  };
  visit(document, 0, 0);
  return out;
};

if (op === "observe") {
  const found = collect();
  store.els = found.map((f) => f.e);
  const main = document.querySelector("main,[role=main],article");
  const body = squeeze(main?.innerText, 12000);
  return {
    address: location.href, title: document.title,
    text: body.length > 200 ? body : squeeze(document.body?.innerText, 12000),
    elements: found.map(({ e, x, y }, i) => {
      const secret = isSecret(e);
      const value = secret ? "" : e.tagName === "SELECT" ? e.selectedOptions[0]?.text
        : isTextInput(e) ? (e.isContentEditable ? e.innerText : e.value)
        : e.type === "checkbox" || e.type === "radio" ? (e.checked ? "on" : "off") : e.getAttribute("aria-checked");
      return { id: i + 1, role: roleOf(e), label: labelOf(e), value: squeeze(value, 80), secure: secret, x, y };
    }),
  };
}

const target = () => {
  const e = store.els[id - 1];
  // The check that approval and safety relied on: same control, same name.
  return e?.isConnected && labelOf(e) === label ? e : null;
};
const CHANGED = "The page changed before this step";

if (op === "tap") {
  const el = target();
  if (!el) return CHANGED;
  el.scrollIntoView({ block: "center", behavior: "instant" });
  const r = el.getBoundingClientRect(), w = el.ownerDocument.defaultView;
  const o = { bubbles: true, cancelable: true, composed: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2,
    button: 0, pointerId: 1, pointerType: "touch", isPrimary: true, detail: 1 };
  el.dispatchEvent(new w.PointerEvent("pointerdown", { ...o, buttons: 1 }));
  el.dispatchEvent(new w.MouseEvent("mousedown", { ...o, buttons: 1 }));
  el.focus?.({ preventScroll: true });
  el.dispatchEvent(new w.PointerEvent("pointerup", o));
  el.dispatchEvent(new w.MouseEvent("mouseup", o));
  el.click();
  return null;
}

if (op === "type") {
  const a = target();
  if (!a) return CHANGED;
  const w = a.ownerDocument.defaultView;
  a.scrollIntoView({ block: "center", behavior: "instant" });
  a.focus({ preventScroll: true });
  if (a.isContentEditable) {
    a.ownerDocument.execCommand("selectAll");
    a.ownerDocument.execCommand("insertText", false, text);
  } else {
    // The native setter, so frameworks such as React notice the change.
    const proto = a.tagName === "TEXTAREA" ? w.HTMLTextAreaElement.prototype : w.HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, "value").set.call(a, text);
    a.dispatchEvent(new w.InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data: text }));
    a.dispatchEvent(new w.Event("change", { bubbles: true }));
  }
  if (submit) {
    const k = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
    const go = a.dispatchEvent(new w.KeyboardEvent("keydown", k));
    a.dispatchEvent(new w.KeyboardEvent("keyup", k));
    if (go && a.form && a.tagName === "INPUT") a.form.requestSubmit();
  }
  return null;
}

if (op === "scroll") {
  const dy = (down ? 0.8 : -0.8) * innerHeight;
  let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
  while (e && e !== document.body && e !== document.documentElement) {
    if (/(auto|scroll)/.test(getComputedStyle(e).overflowY) && e.scrollHeight > e.clientHeight + 1) {
      const t = e.scrollTop;
      e.scrollBy({ top: dy, behavior: "instant" });
      if (e.scrollTop !== t) return null;
    }
    e = e.parentElement || e.getRootNode().host;
  }
  const t = scrollY;
  scrollBy({ top: dy, behavior: "instant" });
  return scrollY === t ? "Nothing more to scroll in this direction" : null;
}
return "Unknown operation";
