/* Creator store theme presets — prototype. Classic script, no dependencies.
 * Data: window.THEMES_CONFIG (src/themes.js, generated from themes.json by tools/sync.py). */
(function () {
  "use strict";

  var CONFIG = window.THEMES_CONFIG;
  var THEMES = CONFIG.themes;
  var STORAGE_KEY = "themes-9272:last";

  /* ---------- colour maths (WCAG 2.x), mirrors lib/utilities/contrast_color.rb ---------- */
  function hexToRgb(hex) {
    var h = String(hex).replace("#", "");
    if (h.length === 3) h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
    return [parseInt(h.slice(0, 2), 16), parseInt(h.slice(2, 4), 16), parseInt(h.slice(4, 6), 16)];
  }
  function triple(hex) { return hexToRgb(hex).join(" "); }
  function luminance(rgb) {
    var c = rgb.map(function (v) { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); });
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
  }
  function ratio(a, b) {
    var la = luminance(a), lb = luminance(b);
    return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
  }
  function composite(fg, bg, alpha) {
    return fg.map(function (c, i) { return Math.round(c * alpha + bg[i] * (1 - alpha)); });
  }
  /* Lowest alpha, from `start` up in hundredths, at which fg over every surface reaches minContrast.
   * Same walk as ContrastColor.opacity_for_non_text_contrast on the #9272 branch. */
  function lowestAlpha(fgHex, surfaces, start, minContrast) {
    var fg = hexToRgb(fgHex);
    for (var h = Math.round(start * 100); h <= 100; h++) {
      var a = h / 100;
      var ok = surfaces.every(function (s) { var bg = hexToRgb(s); return ratio(composite(fg, bg, a), bg) >= minContrast; });
      if (ok) return a;
    }
    return 1;
  }
  function num(n) { return String(Math.round(n * 1000) / 1000); }
  function px(n) { return n === 0 ? "0px" : num(n) + "px"; }

  /* ---------- theme -> CSS custom properties ---------- */
  function surfaceFor(scheme, page) {
    var s = CONFIG.surface[scheme === "dark" ? "dark" : "light"];
    return {
      background: s.background,
      page: scheme !== "dark" && page === "tan" ? s.pageTan : s.page,
      text: s.text,
      accent: s.accent
    };
  }

  function resolve(theme, surf) {
    var t = theme.tokens;
    var lightText = luminance(hexToRgb(surf.text)) > luminance(hexToRgb(surf.background));
    var surfaces = [surf.background, surf.page];

    // border colour
    var bc = t.borderColor;
    var borderHex = bc.source === "accent" ? surf.accent : bc.source === "custom" && bc.hex ? bc.hex : surf.text;
    var alpha = lightText ? bc.alphaDark : bc.alpha;

    // field border: the border colour, raised to the lowest alpha that reaches minContrast.
    // If the colour cannot reach it even when opaque (a pale accent), fall back to the text colour.
    var minC = t.fieldBorder.minContrast;
    var fieldHex = borderHex;
    var fellBack = false;
    var reachable = surfaces.every(function (s) { return ratio(hexToRgb(fieldHex), hexToRgb(s)) >= minC; });
    if (!reachable) { fieldHex = surf.text; fellBack = true; }
    var floor = lightText ? CONFIG.surface.fieldBorderAlphaFloor.lightText : CONFIG.surface.fieldBorderAlphaFloor.darkText;
    var fieldAlpha = lowestAlpha(fieldHex, surfaces, Math.max(alpha, floor), minC);
    var fieldContrast = Math.min.apply(null, surfaces.map(function (s) {
      var bg = hexToRgb(s); return ratio(composite(hexToRgb(fieldHex), bg, fieldAlpha), bg);
    }));
    var borderContrast = ratio(composite(hexToRgb(borderHex), hexToRgb(surf.background), alpha), hexToRgb(surf.background));

    // shadow
    var s = t.shadow, lift = t.hoverLift;
    var sRgb = s.source === "black" ? "0 0 0" : "var(--color)";
    var d = lift.enabled ? lift.distance : 0;
    var shadow = "none", shadowLg = "none", shadowControl = "none";
    var hoverTransform = "none", hoverShadow = "none", cardHoverTransform = "none", cardHoverShadow = "none";
    function col(a) { return "rgb(" + sRgb + " / " + num(a) + ")"; }
    if (s.kind === "hard") {
      var hard = function (k) { return px(s.offsetX * k) + " " + px(s.offsetY * k) + " 0px " + px(s.spread) + " " + col(s.alpha); };
      shadow = hard(1); shadowLg = hard(2);
      var rest = s.onControls ? s.offsetX / 2 : 0;
      if (s.onControls) shadowControl = hard(0.5);
      hoverShadow = shadowControl; cardHoverShadow = shadow;
      if (d > 0) {
        hoverTransform = "translate(" + px(-(d - rest)) + ", " + px(-(d - rest)) + ")";
        hoverShadow = px(d) + " " + px(d) + " 0px 0px " + col(s.alpha);
        cardHoverTransform = "translate(" + px(-d) + ", " + px(-d) + ")";
        cardHoverShadow = shadowLg;
      }
    } else if (s.kind === "soft") {
      // Black shadows need more strength to register on a dark surface.
      var a = lightText ? Math.min(s.alpha * 3, 0.6) : s.alpha;
      var contact = "0px 1px 2px 0px " + col(a * 0.75);
      shadow = contact + ", " + px(s.offsetX) + " " + px(s.offsetY) + " " + px(s.blur) + " " + px(s.spread) + " " + col(a);
      shadowLg = "0px 2px 6px 0px " + col(a * 0.75) + ", " + px(s.offsetX * 4) + " " + px(s.offsetY * 4) + " " +
        px(s.blur * 10 / 3) + " " + px(s.spread * 2) + " " + col(Math.min(a * 1.75, 0.8));
      if (s.onControls) shadowControl = contact;
      hoverShadow = shadowControl; cardHoverShadow = shadow;
      if (d > 0) {
        hoverTransform = "translateY(" + px(-d) + ")"; hoverShadow = shadow;
        cardHoverTransform = "translateY(" + px(-d) + ")"; cardHoverShadow = shadowLg;
      }
    }

    var stacks = CONFIG.fontStacks, ty = t.type, r = t.radius, w = t.borderWidth;
    var onAccent = ratio(hexToRgb(surf.accent), [36, 36, 35]) >= ratio(hexToRgb(surf.accent), [255, 255, 255]) ? "36 36 35" : "255 255 255";
    var ruled = t.card.style === "ruled";

    var vars = [
      // --- names that exist in the repo today ---
      ["--color", triple(surf.text)],
      ["--filled", triple(surf.background)],
      ["--body-bg", surf.page],
      ["--accent", triple(surf.accent)],
      ["--contrast-accent", onAccent],
      ["--font-family", stacks[ty.bodyFamily]],
      ["--border-alpha", num(alpha)],
      ["--color-border", "rgb(var(--border-color-rgb) / var(--border-alpha))"],
      ["--radius", px(r.control)],
      ["--radius-sm", px(r.control)],
      ["--radius-box", px(r.box)],
      ["--radius-card", px(r.card)],
      ["--shadow", shadow],
      ["--shadow-lg", shadowLg],
      ["--button-hover-offset", px(d)],
      // --- new names ---
      ["--border-color-rgb", borderHex === surf.text ? "var(--color)" : triple(borderHex)],
      ["--border-width", px(w.control)],
      ["--border-width-box", px(w.box)],
      ["--border-width-card", px(w.card)],
      ["--border-width-divider", px(w.divider)],
      ["--border-style-surface", ruled ? "solid none none" : "solid"],
      ["--surface-bg", ruled ? "transparent" : "rgb(var(--filled))"],
      ["--surface-pad", ruled ? "0" : "1"],
      ["--field-border-rgb", fieldHex === surf.text ? "var(--color)" : triple(fieldHex)],
      ["--field-border-alpha", num(fieldAlpha)],
      ["--control-alpha", "var(--field-border-alpha)"],
      ["--color-control", "rgb(var(--field-border-rgb) / var(--field-border-alpha))"],
      ["--radius-pill", r.control >= 8 ? "9999px" : px(r.control)],
      ["--radius-full", "9999px"],
      ["--radius-button", r.button === "pill" ? "9999px" : px(r.control)],
      ["--shadow-control", shadowControl],
      ["--button-hover-transform", hoverTransform],
      ["--button-hover-shadow", hoverShadow],
      ["--card-hover-transform", cardHoverTransform],
      ["--card-hover-shadow", cardHoverShadow],
      ["--focus-width", "2px"],
      ["--font-family-heading", stacks[ty.headingFamily]],
      ["--font-family-label", stacks[ty.labelFamily]],
      ["--heading-weight", String(ty.headingWeight)],
      ["--body-weight", String(ty.bodyWeight)],
      ["--label-weight", String(ty.labelWeight)],
      ["--heading-tracking", ty.letterSpacing],
      ["--label-tracking", ty.labelSpacing],
      ["--label-transform", ty.labelTransform]
    ];
    return {
      vars: vars,
      a11y: { borderContrast: borderContrast, fieldAlpha: fieldAlpha, fieldContrast: fieldContrast, fellBack: fellBack }
    };
  }

  function applyTheme(el, theme, surf) {
    var res = resolve(theme, surf || surfaceFor("light", "white"));
    res.vars.forEach(function (pair) { el.style.setProperty(pair[0], pair[1]); });
    el.setAttribute("data-theme", theme.id);
    return res;
  }

  /* ---------- the store slice (identical markup in every theme) ---------- */
  function productCard(cover, title, kind, price) {
    return '<article class="pcard lift">' +
      '<div class="cover ' + cover + '" role="img" aria-label="Cover placeholder"></div>' +
      '<div class="pcard-body"><p class="label muted">' + kind + '</p><h3 class="h pcard-title">' + title + "</h3></div>" +
      '<footer class="pcard-foot"><span class="price">' + price + '</span><button type="button" class="btn btn-primary btn-sm">Buy</button></footer>' +
      "</article>";
  }
  function storeHTML(uid) {
    return '<div class="s-wrap">' +
      '<header class="s-header">' +
        '<div class="s-avatar" aria-hidden="true"></div>' +
        '<div class="s-id"><h1 class="h s-name">Paper Lantern Studio</h1><p class="s-bio muted">Brushes, fonts and field notes for people who draw.</p></div>' +
        '<nav class="s-nav" aria-label="Store"><button type="button" class="s-link is-current">Products</button><button type="button" class="s-link">Posts</button><button type="button" class="s-link">About</button><button type="button" class="btn btn-sm">Subscribe</button></nav>' +
      "</header>" +
      '<hr class="divider">' +
      '<div class="s-tabsrow"><div class="tabs"><button type="button" class="tab is-active" aria-pressed="true">All</button><button type="button" class="tab" aria-pressed="false">Brushes</button><button type="button" class="tab" aria-pressed="false">Fonts</button><button type="button" class="tab" aria-pressed="false">Courses</button></div><span class="pill">3 new</span></div>' +
      '<div class="grid">' +
        productCard("cover-a", "Inkwell: 40 dry brushes", "Brush pack", "$18") +
        productCard("cover-b", "Lantern Sans, 6 weights", "Font", "$32") +
        productCard("cover-c", "Field notes, vol. 2", "Zine · PDF", "$9") +
      "</div>" +
      '<section class="card product" aria-label="Product page">' +
        '<div class="cover cover-d product-cover" role="img" aria-label="Cover placeholder"></div>' +
        '<div class="product-body">' +
          '<p class="label muted">Course · 6 lessons</p>' +
          '<h2 class="h product-title">Drawing from memory</h2>' +
          '<div class="product-meta"><span class="price-tag">$48</span><span class="pill">Bestseller</span></div>' +
          '<p class="product-desc">Six short lessons on seeing once and drawing later. Each one ends with a ten-minute exercise you can do on a train, in a queue, or at your desk with the reference closed.</p>' +
          '<div class="actions"><button type="button" class="btn btn-primary btn-lg">Buy</button><button type="button" class="btn btn-lg">Add to wishlist</button></div>' +
        "</div>" +
      "</section>" +
      '<div class="two">' +
        '<section class="card form" aria-label="Newsletter form">' +
          '<h2 class="h sec">Get the studio letter</h2>' +
          '<div class="row"><label class="label" for="' + uid + '-email">Email <span class="hint">· shown focused</span></label><input class="field is-focus" id="' + uid + '-email" type="email" value="mina@example.com"></div>' +
          '<div class="row"><label class="label" for="' + uid + '-topic">I mostly make</label><select class="field" id="' + uid + '-topic"><option>Illustration</option><option>Type design</option><option>Comics</option></select></div>' +
          '<fieldset class="row tiles"><legend class="label">How often</legend>' +
            '<label class="tile"><input class="radio" type="radio" name="' + uid + '-freq" checked><span>Weekly</span></label>' +
            '<label class="tile"><input class="radio" type="radio" name="' + uid + '-freq"><span>Monthly</span></label>' +
          "</fieldset>" +
          '<label class="check"><input class="checkbox" type="checkbox" checked><span>Tell me about new products</span></label>' +
          '<button type="button" class="btn">Subscribe</button>' +
        "</section>" +
        '<div class="stack">' +
          '<section class="card table-card" aria-label="Included files"><table>' +
            "<thead><tr><th>File</th><th>Format</th><th>Size</th></tr></thead>" +
            "<tbody><tr><td>Lessons 1–6</td><td>MP4</td><td>1.4 GB</td></tr><tr><td>Workbook</td><td>PDF</td><td>12 MB</td></tr><tr><td>Brush set</td><td>ABR</td><td>48 MB</td></tr></tbody>" +
          "</table></section>" +
          '<div class="box alert" role="status"><span class="alert-icon" aria-hidden="true">i</span><div><strong class="alert-title">Added to your library</strong><p>We emailed a receipt to mina@example.com.</p></div></div>' +
        "</div>" +
      "</div>" +
      '<hr class="divider">' +
      '<footer class="s-foot muted"><span>© Paper Lantern Studio</span><span class="label">Powered by Gumroad</span></footer>' +
    "</div>";
  }

  /* ---------- prototype state ---------- */
  var state = { view: CONFIG.default, scheme: "light", page: "white" };
  var $ = function (id) { return document.getElementById(id); };
  function themeById(id) { for (var i = 0; i < THEMES.length; i++) if (THEMES[i].id === id) return THEMES[i]; return null; }

  function readStored() {
    try { return JSON.parse(window.localStorage.getItem(STORAGE_KEY) || "null"); } catch (e) { return null; }
  }
  function writeStored() {
    try { window.localStorage.setItem(STORAGE_KEY, JSON.stringify(state)); } catch (e) { /* file:// or private mode */ }
  }
  function parseHash() {
    var parts = window.location.hash.replace(/^#/, "").split("/").filter(Boolean);
    if (!parts.length) return null;
    var out = {};
    parts.forEach(function (p) {
      if (p === "compare" || themeById(p)) out.view = p;
      else if (p === "dark" || p === "light") out.scheme = p;
      else if (p === "tan" || p === "white") out.page = p;
    });
    return out;
  }
  function writeHash() {
    var h = "#" + state.view + (state.scheme === "dark" ? "/dark" : "") + (state.page === "tan" ? "/tan" : "");
    if (window.location.hash !== h) { try { window.history.replaceState(null, "", h); } catch (e) { window.location.hash = h; } }
  }

  /* ---------- panels ---------- */
  function formatPreset(theme) {
    // Top level and tokens expanded, each token group on one line: short enough to read at a glance.
    var lines = ["{", '  "id": ' + JSON.stringify(theme.id) + ",", '  "name": ' + JSON.stringify(theme.name) + ",",
      '  "tagline": ' + JSON.stringify(theme.tagline) + ",", '  "tokens": {'];
    var keys = Object.keys(theme.tokens);
    keys.forEach(function (k, i) {
      lines.push("    " + JSON.stringify(k) + ": " + JSON.stringify(theme.tokens[k]).replace(/":/g, '": ').replace(/,"/g, ', "') + (i < keys.length - 1 ? "," : ""));
    });
    lines.push("  },", '  "a11y": ' + JSON.stringify(theme.a11y).replace(/":/g, '": ').replace(/,"/g, ', "'), "}");
    return lines.join("\n");
  }
  function summaryRows(theme, res, surf) {
    var t = theme.tokens, lightText = luminance(hexToRgb(surf.text)) > luminance(hexToRgb(surf.background));
    var alpha = lightText ? t.borderColor.alphaDark : t.borderColor.alpha;
    var s = t.shadow;
    return [
      ["Border", t.borderColor.source + " colour at " + Math.round(alpha * 100) + "%"],
      ["Widths", "control " + t.borderWidth.control + " · box " + t.borderWidth.box + " · card " + t.borderWidth.card + " · divider " + t.borderWidth.divider + " px"],
      ["Radii", "control " + t.radius.control + " · box " + t.radius.box + " · card " + t.radius.card + (t.radius.button === "pill" ? " · pill" : "") + " px"],
      ["Shadow", s.kind === "none" ? "none" : s.kind + " " + s.offsetX + "/" + s.offsetY + "/" + s.blur + " at " + Math.round(s.alpha * 100) + "%"],
      ["Hover lift", t.hoverLift.enabled ? t.hoverLift.distance + " px" : "off"],
      ["Type", t.type.headingFamily + " " + t.type.headingWeight + "/" + t.type.bodyWeight + (t.type.labelFamily !== t.type.bodyFamily ? " · " + t.type.labelFamily + " labels" : "") + (t.type.labelTransform === "uppercase" ? " · caps" : "")],
      ["Surfaces", t.card.style],
      ["Field border", Math.round(res.a11y.fieldAlpha * 100) + "% → " + res.a11y.fieldContrast.toFixed(2) + ":1 " + (res.a11y.fieldContrast >= t.fieldBorder.minContrast ? "✓ ≥ " + t.fieldBorder.minContrast + ":1" : "✗") + (res.a11y.fellBack ? " (fell back to text colour)" : "")]
    ];
  }
  function renderPanel(theme, res, surf) {
    $("panel-name").textContent = theme.name;
    $("panel-tagline").textContent = theme.tagline;
    $("panel-summary").innerHTML = summaryRows(theme, res, surf).map(function (r) {
      return "<div><dt>" + r[0] + "</dt><dd>" + r[1] + "</dd></div>";
    }).join("");
    $("json").textContent = formatPreset(theme);
    $("css").textContent = res.vars.map(function (p) { return p[0] + ": " + p[1] + ";"; }).join("\n");
  }

  /* ---------- render ---------- */
  function render() {
    var surf = surfaceFor(state.scheme, state.page);
    var compare = state.view === "compare";
    document.body.setAttribute("data-view", compare ? "compare" : "single");
    $("view-single").hidden = compare;
    $("view-compare").hidden = !compare;

    if (compare) {
      THEMES.forEach(function (theme) { applyTheme($("cmp-" + theme.id), theme, surf); });
    } else {
      var theme = themeById(state.view);
      var res = applyTheme($("store"), theme, surf);
      renderPanel(theme, res, surf);
      $("frame-url").textContent = "paperlantern.gumroad.com · " + theme.name + (state.scheme === "dark" ? " · dark" : state.page === "tan" ? " · tan page" : "");
    }

    Array.prototype.forEach.call(document.querySelectorAll("[data-group] [role=radio]"), function (btn) {
      var group = btn.parentNode.getAttribute("data-group");
      var on = btn.getAttribute("data-value") === state[group];
      btn.setAttribute("aria-checked", on ? "true" : "false");
      btn.tabIndex = on ? 0 : -1;
    });
    // In compare view no theme radio is checked: keep the first one reachable by Tab.
    var themeRadios = document.querySelectorAll('[data-group=view] [role=radio]');
    if (compare) themeRadios[0].tabIndex = 0;
    $("compare-toggle").setAttribute("aria-pressed", compare ? "true" : "false");
    var pageGroup = document.querySelector("[data-group=page]");
    pageGroup.classList.toggle("is-disabled", state.scheme === "dark");
    Array.prototype.forEach.call(pageGroup.querySelectorAll("[role=radio]"), function (b) { b.disabled = state.scheme === "dark"; });

    writeHash();
    writeStored();
  }
  function set(patch) {
    Object.keys(patch).forEach(function (k) { state[k] = patch[k]; });
    render();
  }

  /* ---------- controls ---------- */
  function buildSegment(el, items) {
    el.innerHTML = items.map(function (it) {
      return '<button type="button" role="radio" aria-checked="false" tabindex="-1" data-value="' + it[0] + '">' + it[1] + "</button>";
    }).join("");
    var group = el.getAttribute("data-group");
    el.addEventListener("click", function (e) {
      var btn = e.target.closest("[role=radio]");
      if (!btn || btn.disabled) return;
      var patch = {}; patch[group] = btn.getAttribute("data-value"); set(patch);
    });
    el.addEventListener("keydown", function (e) {
      var keys = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 };
      var btns = Array.prototype.slice.call(el.querySelectorAll("[role=radio]"));
      var i = btns.indexOf(document.activeElement);
      if (i < 0) return;
      var next = e.key === "Home" ? 0 : e.key === "End" ? btns.length - 1 : keys[e.key] ? (i + keys[e.key] + btns.length) % btns.length : -1;
      if (next < 0) return;
      e.preventDefault();
      var patch = {}; patch[group] = btns[next].getAttribute("data-value"); set(patch);
      btns[next].focus();
      if (btns[next].scrollIntoView) btns[next].scrollIntoView({ block: "nearest", inline: "nearest" });
    });
  }
  function copyText(text, statusEl) {
    function done(ok) {
      statusEl.textContent = ok ? "Copied" : "Copy failed: select the text instead";
      window.setTimeout(function () { statusEl.textContent = ""; }, 2000);
    }
    function fallback() {
      var ta = document.createElement("textarea");
      ta.value = text; ta.setAttribute("readonly", ""); ta.style.position = "fixed"; ta.style.opacity = "0";
      document.body.appendChild(ta); ta.select();
      var ok = false; try { ok = document.execCommand("copy"); } catch (e) { ok = false; }
      document.body.removeChild(ta); done(ok);
    }
    if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(text).then(function () { done(true); }, fallback);
    else fallback();
  }

  function init() {
    buildSegment(document.querySelector("[data-group=view]"), THEMES.map(function (t) { return [t.id, t.name]; }));
    buildSegment(document.querySelector("[data-group=scheme]"), [["light", "Light"], ["dark", "Dark"]]);
    buildSegment(document.querySelector("[data-group=page]"), [["white", "White"], ["tan", "Tan"]]);

    $("store").innerHTML = storeHTML("main");
    $("compare-row").innerHTML = THEMES.map(function (t) {
      return '<section class="cmp-item" aria-label="' + t.name + '">' +
        '<header class="cmp-head"><h2>' + t.name + '</h2><button type="button" class="ui-btn" data-open="' + t.id + '" aria-label="Open ' + t.name + '">Open</button><p>' + t.tagline + "</p></header>" +
        '<div class="cmp-frame"><div class="store" id="cmp-' + t.id + '" inert>' + storeHTML("cmp-" + t.id) + "</div></div></section>";
    }).join("");
    $("compare-row").addEventListener("click", function (e) {
      var b = e.target.closest("[data-open]");
      if (b) set({ view: b.getAttribute("data-open") });
    });
    $("compare-toggle").addEventListener("click", function () {
      set({ view: state.view === "compare" ? (state.lastTheme || CONFIG.default) : "compare" });
    });
    $("copy-json").addEventListener("click", function () {
      copyText(JSON.stringify(themeById(state.view), null, 2), $("copy-status"));
    });
    $("copy-css").addEventListener("click", function () { copyText($("css").textContent, $("copy-status-css")); });

    var stored = readStored() || {};
    var fromHash = parseHash() || {};
    ["view", "scheme", "page"].forEach(function (k) {
      var v = fromHash[k] || stored[k];
      if (k === "view" && v && v !== "compare" && !themeById(v)) v = null;
      if (v) state[k] = v;
    });
    window.addEventListener("hashchange", function () { var h = parseHash(); if (h) set(h); });
    render();

    // Layout reads the controls bar's real height (it is one, two or four rows depending on width):
    // the store frame, the pinned preview and the compare pane are all sized as "viewport minus bar".
    var bar = document.querySelector(".ui-bar");
    var syncBar = function () { document.documentElement.style.setProperty("--bar-h", bar.getBoundingClientRect().height + "px"); };
    if (window.ResizeObserver) new window.ResizeObserver(syncBar).observe(bar);
    window.addEventListener("resize", syncBar);
    syncBar();
  }

  // remember the last single theme so "Compare all" toggles back to it
  var _set = set;
  set = function (patch) {
    if (state.view !== "compare") state.lastTheme = state.view;
    _set(patch);
  };

  window.ThemePrototype = { applyTheme: applyTheme, resolve: resolve, surfaceFor: surfaceFor, config: CONFIG };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init); else init();
})();
