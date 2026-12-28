// Shared by agent.js and teach.js, so a taught step and a live control get the same name and role.
const NAMED = "button,a[href],[role=button],[role=link],[role=menuitem],[role=tab],[role=option],[role=checkbox],[role=switch],[role=radio],summary,label,input,select,textarea,[contenteditable=''],[contenteditable=true]";
const squeeze = (s, n) => (s || "").replace(/\s+/g, " ").trim().slice(0, n);
const isTextInput = (e) => e.tagName === "TEXTAREA" || e.isContentEditable ||
  (e.tagName === "INPUT" && !/^(button|submit|checkbox|radio|file|image|reset|range|color|hidden)$/i.test(e.type));
const isSecret = (e) => e.tagName === "INPUT" && (e.type === "password" ||
  /(^|\s)(cc-|one-time-code|current-password|new-password)/.test(e.autocomplete || ""));
const labelOf = (e) => {
  const root = e.getRootNode();
  const byId = (e.getAttribute("aria-labelledby") || "").split(/\s+/)
    .map((i) => i && root.getElementById?.(i)?.textContent).filter(Boolean).join(" ");
  const own = [e.getAttribute("aria-label"), byId];
  if (isTextInput(e)) own.push(e.labels?.[0]?.innerText, e.placeholder, e.name);
  else if (e.tagName === "INPUT") own.push(e.labels?.[0]?.innerText, e.value);
  else if (e.tagName === "SELECT") own.push(e.labels?.[0]?.innerText, e.name);
  else own.push(e.innerText, e.title, e.querySelector("img[alt]")?.alt, e.querySelector("svg title")?.textContent);
  return squeeze(own.find((x) => squeeze(x, 1)), 120);
};
const roleOf = (e) => {
  const r = e.getAttribute("role"), type = (e.type || "").toLowerCase();
  if (isTextInput(e)) {
    const form = e.closest("form");
    const search = type === "search" || r === "searchbox" || e.enterKeyHint === "search" || form?.getAttribute("role") === "search" ||
      (/^(q|query|search|s)$/i.test(e.name || "") && type !== "password");
    return search ? "search" : "field";
  }
  if (e.tagName === "SELECT") return "menu";
  if (type === "checkbox" || type === "radio" || /^(checkbox|switch|radio)$/.test(r || "")) return "toggle";
  if (e.tagName === "A" || r === "link") return "link";
  const form = e.closest("form");
  if (form && (type === "submit" || type === "image")) {
    const fields = [...form.elements].filter((x) => isTextInput(x));
    // Pressing the button of a search box is harmless. Any other form sends something.
    return fields.length && fields.every((x) => roleOf(x) === "search") ? "button" : "submit";
  }
  return "button";
};
