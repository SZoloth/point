// Point Dial: runs inside a web page you are building. It finds the CSS rules that style the element
// you point at, changes their numbers live while you drag Point's sliders, and remembers each change
// so Point can write it back to your source. It reads styles only; it never reads page text or sends anything.
// Point calls this with a fresh random token each session and installs it under a name the page can't predict.
// Point still checks everything this returns: a page controls its own JavaScript, so nothing here is trusted.
((token) => {
  const NAME = "__pointDial_" + token;
  if (window[NAME]) return "ready";

  // Properties Dial offers, when a rule that styles the element sets them.
  const NUMERIC = [
    "padding", "padding-top", "padding-right", "padding-bottom", "padding-left",
    "margin", "margin-top", "margin-right", "margin-bottom", "margin-left",
    "gap", "row-gap", "column-gap", "border-radius", "border-width",
    "font-size", "line-height", "letter-spacing", "font-weight",
    "width", "max-width", "min-width", "height", "max-height", "min-height",
    "opacity", "top", "right", "bottom", "left", "outline-offset",
  ];
  // One number with an optional unit; shorthands with several values ("8px 12px") are skipped in v1.
  const ONE_NUMBER = /^(-?\d*\.?\d+)(px|rem|em|%|vh|vw|ch|pt)?$/;

  let picked = null;
  let rules = [];          // [{ id, rule, selector, source, props }] for the element picked now
  const known = new Map();  // every rule picked so far, so changes survive picking another element
  const changes = new Map(); // "ruleId|prop" -> { ruleId, selector, source, prop, from, to }

  function sourceOf(sheet) {
    if (sheet.href) return { kind: "file", href: sheet.href };
    // An inline <style>: it lives in the page's own HTML. Point finds it there by its exact text.
    return { kind: "inline", href: location.href, styleText: sheet.ownerNode?.textContent ?? "", loadedAt: performance.timeOrigin };
  }

  // Every style rule in the document, with a stable id made of sheet and rule positions.
  function* walk(list, prefix, sheet) {
    for (let i = 0; i < list.length; i++) {
      const r = list[i];
      const id = `${prefix}.${i}`;
      if (r.type === CSSRule.STYLE_RULE) yield { id, rule: r, sheet };
      else if (r.cssRules) {
        // @media and @supports: only rules that apply right now.
        if (r.media && !window.matchMedia(r.media.mediaText).matches) continue;
        yield* walk(r.cssRules, id, sheet);
      }
    }
  }

  function allRules() {
    const out = [];
    [...document.styleSheets].forEach((sheet, s) => {
      let list;
      try { list = sheet.cssRules; } catch { return; } // cross-origin sheets can't be read
      for (const r of walk(list, String(s), sheet)) out.push(r);
    });
    return out;
  }

  function describe(el) {
    let s = el.tagName.toLowerCase();
    if (el.id) s += `#${el.id}`;
    else if (el.classList.length) s += "." + [...el.classList].slice(0, 3).join(".");
    return s;
  }

  function pickAt(x, y) {
    const el = document.elementFromPoint(x, y);
    if (!el) return { error: "Nothing there." };
    return pick(el);
  }

  // The element around the current one: for when you clicked text inside the card you meant.
  function pickParent() {
    const el = picked?.parentElement;
    if (!el || el === document.documentElement) return { error: "Nothing around it." };
    return pick(el);
  }

  function pick(el) {
    picked = el;
    rules = [];
    for (const { id, rule, sheet } of allRules()) {
      let matches = false;
      try { matches = el.matches(rule.selectorText); } catch { continue; }
      if (!matches) continue;
      const props = [];
      // Only what the rule writes: the browser also reports the four sides of a shorthand like margin.
      const declared = new Set(rule.style.cssText.split(";").map((d) => d.split(":")[0].trim().toLowerCase()));
      for (const name of NUMERIC) {
        if (!declared.has(name)) continue;
        const value = rule.style.getPropertyValue(name).trim();
        const m = value.match(ONE_NUMBER);
        if (m) props.push({ name, value, number: parseFloat(m[1]), unit: m[2] || "" });
      }
      if (props.length) {
        const entry = { id, rule, selector: rule.selectorText, source: sourceOf(sheet), props };
        rules.push(entry);
        known.set(id, entry);
      }
    }
    // The rule written last in the cascade order wins ties; show it first.
    rules.reverse();
    const box = el.getBoundingClientRect();
    return {
      element: describe(el),
      box: { x: box.x, y: box.y, width: box.width, height: box.height },
      rules: rules.map(({ id, selector, source, props }) => ({ id, selector, source, props })),
    };
  }

  // Screen points (as macOS reports them) to this page's viewport, using the window's own geometry.
  function pickAtScreen(sx, sy) {
    const chromeTop = window.outerHeight - window.innerHeight;
    const scale = window.outerWidth / window.innerWidth; // page zoom
    return pickAt((sx - window.screenX) / scale, (sy - window.screenY - chromeTop) / scale);
  }

  function set(ruleId, prop, value) {
    const r = known.get(ruleId);
    if (!r) return { error: "That rule is gone. Pick the element again." };
    const key = `${ruleId}|${prop}`;
    const before = changes.get(key)?.from ?? r.rule.style.getPropertyValue(prop).trim();
    r.rule.style.setProperty(prop, value, r.rule.style.getPropertyPriority(prop));
    if (value === before) changes.delete(key);
    else changes.set(key, { ruleId, selector: r.selector, source: r.source, prop, from: before, to: value });
    return { ok: true };
  }

  function reset() {
    for (const c of changes.values()) {
      const r = known.get(c.ruleId);
      if (r) r.rule.style.setProperty(c.prop, c.from, r.rule.style.getPropertyPriority(c.prop));
    }
    changes.clear();
    return { ok: true };
  }

  window[NAME] = {
    pickAt, pickAtScreen, pickParent, set, reset,
    changes: () => [...changes.values()],
    forget: () => { changes.clear(); return { ok: true }; },
  };
  return "ready";
})
