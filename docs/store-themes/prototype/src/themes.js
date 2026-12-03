/* GENERATED from themes.json by tools/sync.py. Do not edit by hand. */
window.THEMES_CONFIG = {
  "version": 1,
  "default": "modern",
  "surface": {
    "light": {"background": "#ffffff", "page": "#ffffff", "pageTan": "#f4f4f0", "text": "#242423", "accent": "#ff90e8"},
    "dark": {"background": "#242423", "page": "#242423", "text": "#ffffff", "accent": "#ff90e8"},
    "fieldBorderAlphaFloor": {"darkText": 0.45, "lightText": 0.5}
  },
  "fontStacks": {
    "grotesque": "ui-sans-serif, -apple-system, \"Helvetica Neue\", Arial, sans-serif",
    "rounded": "ui-rounded, \"SF Pro Rounded\", ui-sans-serif, -apple-system, \"Helvetica Neue\", Arial, sans-serif",
    "serif": "ui-serif, Georgia, \"Times New Roman\", serif",
    "mono": "ui-monospace, \"SF Mono\", Menlo, monospace"
  },
  "schema": {
    "borderColor": "source: text|accent|custom (hex is read only when source is custom). alpha applies under dark text, alphaDark under light text.",
    "borderWidth": "px, one per level: control (buttons, fields, tabs, pills), box (alerts, product cards), card (product page, tables, forms), divider (rules, table rows).",
    "radius": "px, one per level: control, box, card. button: control (buttons and tabs use the control radius) | pill (fully round).",
    "shadow": "kind: hard|soft|none. offsetX/offsetY/blur/spread in px, alpha 0-1, source: text|black. onControls: buttons and selected tiles carry a resting shadow.",
    "hoverLift": "enabled + distance in px. Hard shadows lift diagonally, soft shadows lift straight up.",
    "type": "headingFamily/bodyFamily/labelFamily are keys of fontStacks. letterSpacing is for headings, labelSpacing for labels. labelTransform: uppercase|none.",
    "fieldBorder": "source: borderColor. The field border is the border colour raised to the lowest alpha that reaches minContrast against the surface.",
    "card": "style: boxed (border on all sides, filled) | ruled (top rule only, no fill)."
  },
  "themes": [
    {
      "id": "neobrutalist",
      "name": "Neobrutalist",
      "tagline": "Loud and proud: thick outlines, square corners, hard shadows.",
      "tokens": {
        "borderColor": {"source": "text", "hex": null, "alpha": 1, "alphaDark": 1},
        "borderWidth": {"control": 2, "box": 2, "card": 2, "divider": 2},
        "radius": {"control": 0, "box": 0, "card": 0, "button": "control"},
        "shadow": {"kind": "hard", "offsetX": 4, "offsetY": 4, "blur": 0, "spread": 0, "alpha": 1, "source": "text", "onControls": true},
        "hoverLift": {"enabled": true, "distance": 4},
        "type": {"headingFamily": "grotesque", "bodyFamily": "grotesque", "labelFamily": "grotesque", "headingWeight": 800, "bodyWeight": 500, "labelWeight": 700, "letterSpacing": "-0.02em", "labelSpacing": "0.04em", "labelTransform": "uppercase"},
        "fieldBorder": {"source": "borderColor", "minContrast": 3},
        "card": {"style": "boxed"}
      },
      "a11y": {"borderContrastOnSurface": 15.54, "fieldBorderAlpha": 1.0, "fieldBorderContrast": 15.54, "lightTan": {"borderContrastOnSurface": 15.54, "fieldBorderAlpha": 1.0, "fieldBorderContrast": 14.09}, "dark": {"borderContrastOnSurface": 15.54, "fieldBorderAlpha": 1.0, "fieldBorderContrast": 15.54}, "fallback": "field border alpha is raised until it reaches minContrast; a border colour that cannot reach it when opaque is replaced by the store text colour"}
    },
    {
      "id": "modern",
      "name": "Modern",
      "tagline": "Calm and premium: hairline borders, rounded corners, soft depth.",
      "tokens": {
        "borderColor": {"source": "text", "hex": null, "alpha": 0.11, "alphaDark": 0.35},
        "borderWidth": {"control": 1, "box": 1, "card": 1, "divider": 1},
        "radius": {"control": 8, "box": 12, "card": 16, "button": "control"},
        "shadow": {"kind": "soft", "offsetX": 0, "offsetY": 4, "blur": 12, "spread": 0, "alpha": 0.08, "source": "black", "onControls": false},
        "hoverLift": {"enabled": false, "distance": 0},
        "type": {"headingFamily": "grotesque", "bodyFamily": "grotesque", "labelFamily": "grotesque", "headingWeight": 600, "bodyWeight": 400, "labelWeight": 500, "letterSpacing": "-0.01em", "labelSpacing": "0em", "labelTransform": "none"},
        "fieldBorder": {"source": "borderColor", "minContrast": 3},
        "card": {"style": "boxed"}
      },
      "a11y": {"borderContrastOnSurface": 1.24, "fieldBorderAlpha": 0.49, "fieldBorderContrast": 3.04, "lightTan": {"borderContrastOnSurface": 1.24, "fieldBorderAlpha": 0.5, "fieldBorderContrast": 3.06}, "dark": {"borderContrastOnSurface": 3.18, "fieldBorderAlpha": 0.5, "fieldBorderContrast": 4.99}, "fallback": "field border alpha is raised until it reaches minContrast; a border colour that cannot reach it when opaque is replaced by the store text colour"}
    },
    {
      "id": "soft",
      "name": "Soft",
      "tagline": "Round and friendly: big corners, barely-there borders, a gentle float.",
      "tokens": {
        "borderColor": {"source": "text", "hex": null, "alpha": 0.04, "alphaDark": 0.18},
        "borderWidth": {"control": 1, "box": 1, "card": 1, "divider": 1},
        "radius": {"control": 12, "box": 16, "card": 24, "button": "pill"},
        "shadow": {"kind": "soft", "offsetX": 0, "offsetY": 10, "blur": 30, "spread": -6, "alpha": 0.14, "source": "black", "onControls": true},
        "hoverLift": {"enabled": true, "distance": 2},
        "type": {"headingFamily": "rounded", "bodyFamily": "rounded", "labelFamily": "rounded", "headingWeight": 600, "bodyWeight": 500, "labelWeight": 600, "letterSpacing": "-0.01em", "labelSpacing": "0em", "labelTransform": "none"},
        "fieldBorder": {"source": "borderColor", "minContrast": 3},
        "card": {"style": "boxed"}
      },
      "a11y": {"borderContrastOnSurface": 1.08, "fieldBorderAlpha": 0.49, "fieldBorderContrast": 3.04, "lightTan": {"borderContrastOnSurface": 1.08, "fieldBorderAlpha": 0.5, "fieldBorderContrast": 3.06}, "dark": {"borderContrastOnSurface": 1.78, "fieldBorderAlpha": 0.5, "fieldBorderContrast": 4.99}, "fallback": "field border alpha is raised until it reaches minContrast; a border colour that cannot reach it when opaque is replaced by the store text colour"}
    },
    {
      "id": "editorial",
      "name": "Editorial",
      "tagline": "Like a printed page: serif headlines, thin rules, no boxes.",
      "tokens": {
        "borderColor": {"source": "text", "hex": null, "alpha": 0.55, "alphaDark": 0.6},
        "borderWidth": {"control": 1, "box": 1, "card": 1, "divider": 1},
        "radius": {"control": 2, "box": 2, "card": 2, "button": "control"},
        "shadow": {"kind": "none", "offsetX": 0, "offsetY": 0, "blur": 0, "spread": 0, "alpha": 0, "source": "text", "onControls": false},
        "hoverLift": {"enabled": false, "distance": 0},
        "type": {"headingFamily": "serif", "bodyFamily": "serif", "labelFamily": "grotesque", "headingWeight": 400, "bodyWeight": 400, "labelWeight": 500, "letterSpacing": "-0.03em", "labelSpacing": "0.12em", "labelTransform": "uppercase"},
        "fieldBorder": {"source": "borderColor", "minContrast": 3},
        "card": {"style": "ruled"}
      },
      "a11y": {"borderContrastOnSurface": 3.6, "fieldBorderAlpha": 0.55, "fieldBorderContrast": 3.6, "lightTan": {"borderContrastOnSurface": 3.6, "fieldBorderAlpha": 0.55, "fieldBorderContrast": 3.5}, "dark": {"borderContrastOnSurface": 6.46, "fieldBorderAlpha": 0.6, "fieldBorderContrast": 6.46}, "fallback": "field border alpha is raised until it reaches minContrast; a border colour that cannot reach it when opaque is replaced by the store text colour"}
    },
    {
      "id": "terminal",
      "name": "Terminal",
      "tagline": "Flat and exact: monospace type, one-pixel lines, nothing floats.",
      "tokens": {
        "borderColor": {"source": "text", "hex": null, "alpha": 1, "alphaDark": 1},
        "borderWidth": {"control": 1, "box": 1, "card": 1, "divider": 1},
        "radius": {"control": 0, "box": 0, "card": 0, "button": "control"},
        "shadow": {"kind": "none", "offsetX": 0, "offsetY": 0, "blur": 0, "spread": 0, "alpha": 0, "source": "text", "onControls": false},
        "hoverLift": {"enabled": false, "distance": 0},
        "type": {"headingFamily": "mono", "bodyFamily": "mono", "labelFamily": "mono", "headingWeight": 400, "bodyWeight": 400, "labelWeight": 400, "letterSpacing": "0em", "labelSpacing": "0.06em", "labelTransform": "uppercase"},
        "fieldBorder": {"source": "borderColor", "minContrast": 3},
        "card": {"style": "boxed"}
      },
      "a11y": {"borderContrastOnSurface": 15.54, "fieldBorderAlpha": 1.0, "fieldBorderContrast": 15.54, "lightTan": {"borderContrastOnSurface": 15.54, "fieldBorderAlpha": 1.0, "fieldBorderContrast": 14.09}, "dark": {"borderContrastOnSurface": 15.54, "fieldBorderAlpha": 1.0, "fieldBorderContrast": 15.54}, "fallback": "field border alpha is raised until it reaches minContrast; a border colour that cannot reach it when opaque is replaced by the store text colour"}
    }
  ]
};
