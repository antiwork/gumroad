# Store themes: five presets, one per creator

Prototype: `prototype/index.html` (open it directly, or `prototype/index.html#compare`). Presets: `themes.json`. Responsive evidence: `responsive-audit.md`.

**Read this first.** PR #9272 is not on `main`. Its work is the branch `origin/soften-web-design` (checked at `2aa890a0db1`; `main` checked at `aee579c9011`). So a token in this spec is in one of three states, and every table below says which:

- **main**: exists on `origin/main` today.
- **#9272**: exists only on the PR branch (`--radius-box`, `--radius-card`, `--control-alpha`, `--color-control`, `--border-width`, the per-store `--border-alpha`).
- **new**: does not exist anywhere yet; this spec adds it.

Two names in the brief differ from what #9272 actually landed, and the spec follows the branch:

- The field-border alpha is `--control-alpha` on the branch. The prototype emits the brief's `--field-border-alpha` and aliases `--control-alpha` to it; production should keep `--control-alpha` and not add a second name.
- `--border-width` is not new: #9272 declares it in `_definitions.scss`. Only the box, card and divider widths are new.

## 1. What a theme is

A theme is one named preset chosen for one creator's store. It decides the *shape* of the store: how strong and how thick borders are, how round each level of corner is, what shadows look like, whether things lift on hover, and how headings and labels are set.

It does not decide colour. The creator's background, accent and (optionally) font still apply on top of whichever preset they pick, exactly as today. A preset that says "borders are the text colour at 11%" resolves against that store's own text colour.

One store has one theme. There is no per-product or per-page theme.

## 2. The five presets

| | Neobrutalist | Modern (default) | Soft | Editorial | Terminal |
|---|---|---|---|---|---|
| For | Creators who want the old Gumroad look, on purpose | Everyone who has not chosen; the #9272 look | Friendly, consumer-facing stores | Writers, publications, type and print work | Developers, tools, technical products |
| Border colour | text, 100% | text, 11% (35% on dark) | text, 4% (18% on dark) | text, 55% (60% on dark) | text, 100% |
| Border widths (control / box / card / divider) | 2 / 2 / 2 / 2 px | 1 / 1 / 1 / 1 px | 1 / 1 / 1 / 1 px | 1 / 1 / 1 / 1 px | 1 / 1 / 1 / 1 px |
| Radii (control / box / card) | 0 / 0 / 0 | 8 / 12 / 16 px | 12 / 16 / 24 px, pill buttons | 2 / 2 / 2 px | 0 / 0 / 0 |
| Shadow | hard 4px 4px, text colour; buttons rest on 2px 2px | soft 0 4px 12px at 8% (the #9272 shadow) | soft 0 10px 30px -6px at 14%; buttons carry a 1px contact shadow | none | none |
| Hover lift | on, 4px diagonal | off | on, 2px straight up | off | off |
| Type | grotesque 800 headings, 500 body, uppercase bold labels | grotesque 600 / 400, sentence-case labels | rounded sans 600 / 500 | serif 400 headings at -0.03em, serif body, spaced uppercase sans labels | monospace 400 throughout, uppercase labels |
| Surfaces | boxed | boxed | boxed | ruled (top rule only, no fill) | boxed |

What each looks like:

- **Neobrutalist.** Every edge is a 2px line in the text colour, every corner is square, cards cast a hard offset shadow and buttons jump up-left when hovered. Labels and buttons are bold capitals. It is loud everywhere, consistently, so it reads as a choice.
- **Modern.** Hairlines you barely notice, 8px controls inside 12px boxes inside 16px cards, a faint soft shadow under cards, nothing moves on hover. This is what a store looks like if the creator never opens the picker.
- **Soft.** The border all but disappears and a wide blurred shadow does the separating. Big corners, pill-shaped buttons and tabs, a 2px float on hover.
- **Editorial.** No boxes. Cards lose their sides and fill and keep only a top rule, like sections on a printed page. Serif headlines set tight, small spaced capitals for labels, no shadow at all.
- **Terminal.** One-pixel full-strength lines, square corners, monospace for everything, nothing floats. It differs from Neobrutalist in weight (1px and regular against 2px and extra-bold) and in having no shadow or lift.

## 3. Token map

Files, all real paths:

- `app/views/layouts/custom_styles/styles.scss.erb`: the per-seller `:root` block, compiled by `SellerProfile#custom_styles` in `app/models/seller_profile.rb`. **Every theme variable is emitted here.**
- `app/javascript/stylesheets/tailwind.css`: app-wide defaults in `@theme`.
- `app/javascript/stylesheets/_global.scss` and `_definitions.scss`: the `*` reset and the SCSS variables behind it.

| Theme key | CSS variable | Declared today in | State |
|---|---|---|---|
| (creator colour) | `--color`, `--filled`, `--body-bg`, `--accent`, `--accent-with-text`, `--contrast-accent` | `styles.scss.erb` | main; unchanged, never set by a preset |
| `borderColor.alpha` / `alphaDark` | `--border-alpha` | `styles.scss.erb` (`1` on main; per text colour on #9272) | main; value becomes per-theme |
| `borderColor.source` | `--border-color-rgb`, consumed by `--color-border` | `--color-border` is in `tailwind.css` as `rgb(var(--color) / var(--border-alpha))` | `--color-border` main; `--border-color-rgb` new (defaults to `var(--color)`) |
| `borderWidth.control` | `--border-width` | `_definitions.scss` | #9272 |
| `borderWidth.box` / `.card` / `.divider` | `--border-width-box`, `--border-width-card`, `--border-width-divider` | nowhere | new |
| `radius.control` | `--radius`, `--radius-sm` | `tailwind.css`; overridden in `styles.scss.erb` | main |
| `radius.box` / `.card` | `--radius-box`, `--radius-card` | `_global.scss`, on `*` | #9272 |
| `radius.button` | `--radius-button` | nowhere | new |
| `shadow` | `--shadow`, `--shadow-lg` | `tailwind.css` | main (hard offsets on main, soft on #9272) |
| `shadow.onControls` | `--shadow-control` | nowhere | new |
| `hoverLift` | `--button-hover-offset` | `tailwind.css`; overridden in `styles.scss.erb` | main |
| `hoverLift` + `shadow.kind` | `--button-hover-transform`, `--button-hover-shadow` | nowhere (the transform is written inline in `app/javascript/components/Button.tsx`) | new |
| `type.bodyFamily` | `--font-family` | `styles.scss.erb` | main |
| `type.headingFamily` / `labelFamily` | `--font-family-heading`, `--font-family-label` | nowhere; the store has one font today | new |
| `type.*Weight`, `letterSpacing`, `labelSpacing`, `labelTransform` | `--heading-weight`, `--body-weight`, `--label-weight`, `--heading-tracking`, `--label-tracking`, `--label-transform` | nowhere | new |
| `fieldBorder` | `--control-alpha` (prototype: `--field-border-alpha`), consumed by `--color-control` | `styles.scss.erb` and `tailwind.css` | #9272 |
| `card.style` | `--border-style-surface`, `--surface-bg`, `--surface-pad` | nowhere | new |
| derived helpers | `--radius-pill`, `--field-border-rgb`, `--card-hover-transform`, `--card-hover-shadow` | nowhere | new; prototype conveniences, fold into components if preferred |

Three things in the repo the implementation has to change, not just add to:

1. **`--radius-box` and `--radius-card` are declared on `*`** (`_global.scss`, #9272) as formulas over `--radius`. A value set on `:root` is therefore re-derived on every element and never arrives. Soft (12/16/24) and Editorial (2/2/2) cannot be expressed by that formula, so it has to read a theme value first: `--radius-box: var(--theme-radius-box, <today's formula>)`.
2. **`--radius-sm` resolves on `:root`** (`tailwind.css` comment), so the theme block must restate it next to `--radius`, as the editor preview already does.
3. **The hover lift is diagonal and pinned to black** in `Button.tsx` (#9272). Soft lifts straight up with a soft shadow, so the transform and shadow need to become variables.

### The CSS each preset emits

Printed by the prototype's `applyTheme()` for the default light store (text `#242423`). Colour variables are omitted because they come from the creator, not the preset. `--field-border-alpha` is computed per store (section 5); the value shown is for white.

**`neobrutalist`**

```css
--font-family: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--border-alpha: 1;
--color-border: rgb(var(--border-color-rgb) / var(--border-alpha));
--radius: 0px;
--radius-sm: 0px;
--radius-box: 0px;
--radius-card: 0px;
--shadow: 4px 4px 0px 0px rgb(var(--color) / 1);
--shadow-lg: 8px 8px 0px 0px rgb(var(--color) / 1);
--button-hover-offset: 4px;
--border-color-rgb: var(--color);
--border-width: 2px;
--border-width-box: 2px;
--border-width-card: 2px;
--border-width-divider: 2px;
--border-style-surface: solid;
--surface-bg: rgb(var(--filled));
--surface-pad: 1;
--field-border-rgb: var(--color);
--field-border-alpha: 1;
--control-alpha: var(--field-border-alpha);
--color-control: rgb(var(--field-border-rgb) / var(--field-border-alpha));
--radius-pill: 0px;
--radius-button: 0px;
--shadow-control: 2px 2px 0px 0px rgb(var(--color) / 1);
--button-hover-transform: translate(-2px, -2px);
--button-hover-shadow: 4px 4px 0px 0px rgb(var(--color) / 1);
--card-hover-transform: translate(-4px, -4px);
--card-hover-shadow: 8px 8px 0px 0px rgb(var(--color) / 1);
--font-family-heading: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--font-family-label: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--heading-weight: 800;
--body-weight: 500;
--label-weight: 700;
--heading-tracking: -0.02em;
--label-tracking: 0.04em;
--label-transform: uppercase;
```

**`modern`**

```css
--font-family: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--border-alpha: 0.11;
--color-border: rgb(var(--border-color-rgb) / var(--border-alpha));
--radius: 8px;
--radius-sm: 8px;
--radius-box: 12px;
--radius-card: 16px;
--shadow: 0px 1px 2px 0px rgb(0 0 0 / 0.06), 0px 4px 12px 0px rgb(0 0 0 / 0.08);
--shadow-lg: 0px 2px 6px 0px rgb(0 0 0 / 0.06), 0px 16px 40px 0px rgb(0 0 0 / 0.14);
--button-hover-offset: 0px;
--border-color-rgb: var(--color);
--border-width: 1px;
--border-width-box: 1px;
--border-width-card: 1px;
--border-width-divider: 1px;
--border-style-surface: solid;
--surface-bg: rgb(var(--filled));
--surface-pad: 1;
--field-border-rgb: var(--color);
--field-border-alpha: 0.49;
--control-alpha: var(--field-border-alpha);
--color-control: rgb(var(--field-border-rgb) / var(--field-border-alpha));
--radius-pill: 9999px;
--radius-button: 8px;
--shadow-control: none;
--button-hover-transform: none;
--button-hover-shadow: none;
--card-hover-transform: none;
--card-hover-shadow: 0px 1px 2px 0px rgb(0 0 0 / 0.06), 0px 4px 12px 0px rgb(0 0 0 / 0.08);
--font-family-heading: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--font-family-label: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--heading-weight: 600;
--body-weight: 400;
--label-weight: 500;
--heading-tracking: -0.01em;
--label-tracking: 0em;
--label-transform: none;
```

**`soft`**

```css
--font-family: ui-rounded, "SF Pro Rounded", ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--border-alpha: 0.04;
--color-border: rgb(var(--border-color-rgb) / var(--border-alpha));
--radius: 12px;
--radius-sm: 12px;
--radius-box: 16px;
--radius-card: 24px;
--shadow: 0px 1px 2px 0px rgb(0 0 0 / 0.105), 0px 10px 30px -6px rgb(0 0 0 / 0.14);
--shadow-lg: 0px 2px 6px 0px rgb(0 0 0 / 0.105), 0px 40px 100px -12px rgb(0 0 0 / 0.245);
--button-hover-offset: 2px;
--border-color-rgb: var(--color);
--border-width: 1px;
--border-width-box: 1px;
--border-width-card: 1px;
--border-width-divider: 1px;
--border-style-surface: solid;
--surface-bg: rgb(var(--filled));
--surface-pad: 1;
--field-border-rgb: var(--color);
--field-border-alpha: 0.49;
--control-alpha: var(--field-border-alpha);
--color-control: rgb(var(--field-border-rgb) / var(--field-border-alpha));
--radius-pill: 9999px;
--radius-button: 9999px;
--shadow-control: 0px 1px 2px 0px rgb(0 0 0 / 0.105);
--button-hover-transform: translateY(-2px);
--button-hover-shadow: 0px 1px 2px 0px rgb(0 0 0 / 0.105), 0px 10px 30px -6px rgb(0 0 0 / 0.14);
--card-hover-transform: translateY(-2px);
--card-hover-shadow: 0px 2px 6px 0px rgb(0 0 0 / 0.105), 0px 40px 100px -12px rgb(0 0 0 / 0.245);
--font-family-heading: ui-rounded, "SF Pro Rounded", ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--font-family-label: ui-rounded, "SF Pro Rounded", ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--heading-weight: 600;
--body-weight: 500;
--label-weight: 600;
--heading-tracking: -0.01em;
--label-tracking: 0em;
--label-transform: none;
```

**`editorial`**

```css
--font-family: ui-serif, Georgia, "Times New Roman", serif;
--border-alpha: 0.55;
--color-border: rgb(var(--border-color-rgb) / var(--border-alpha));
--radius: 2px;
--radius-sm: 2px;
--radius-box: 2px;
--radius-card: 2px;
--shadow: none;
--shadow-lg: none;
--button-hover-offset: 0px;
--border-color-rgb: var(--color);
--border-width: 1px;
--border-width-box: 1px;
--border-width-card: 1px;
--border-width-divider: 1px;
--border-style-surface: solid none none;
--surface-bg: transparent;
--surface-pad: 0;
--field-border-rgb: var(--color);
--field-border-alpha: 0.55;
--control-alpha: var(--field-border-alpha);
--color-control: rgb(var(--field-border-rgb) / var(--field-border-alpha));
--radius-pill: 2px;
--radius-button: 2px;
--shadow-control: none;
--button-hover-transform: none;
--button-hover-shadow: none;
--card-hover-transform: none;
--card-hover-shadow: none;
--font-family-heading: ui-serif, Georgia, "Times New Roman", serif;
--font-family-label: ui-sans-serif, -apple-system, "Helvetica Neue", Arial, sans-serif;
--heading-weight: 400;
--body-weight: 400;
--label-weight: 500;
--heading-tracking: -0.03em;
--label-tracking: 0.12em;
--label-transform: uppercase;
```

**`terminal`**

```css
--font-family: ui-monospace, "SF Mono", Menlo, monospace;
--border-alpha: 1;
--color-border: rgb(var(--border-color-rgb) / var(--border-alpha));
--radius: 0px;
--radius-sm: 0px;
--radius-box: 0px;
--radius-card: 0px;
--shadow: none;
--shadow-lg: none;
--button-hover-offset: 0px;
--border-color-rgb: var(--color);
--border-width: 1px;
--border-width-box: 1px;
--border-width-card: 1px;
--border-width-divider: 1px;
--border-style-surface: solid;
--surface-bg: rgb(var(--filled));
--surface-pad: 1;
--field-border-rgb: var(--color);
--field-border-alpha: 1;
--control-alpha: var(--field-border-alpha);
--color-control: rgb(var(--field-border-rgb) / var(--field-border-alpha));
--radius-pill: 0px;
--radius-button: 0px;
--shadow-control: none;
--button-hover-transform: none;
--button-hover-shadow: none;
--card-hover-transform: none;
--card-hover-shadow: none;
--font-family-heading: ui-monospace, "SF Mono", Menlo, monospace;
--font-family-label: ui-monospace, "SF Mono", Menlo, monospace;
--heading-weight: 400;
--body-weight: 400;
--label-weight: 400;
--heading-tracking: 0em;
--label-tracking: 0.06em;
--label-transform: uppercase;
```

On a dark store the same presets emit different alphas and shadow strengths, for example Modern: `--border-alpha: 0.35; --field-border-alpha: 0.5; --shadow: 0px 1px 2px 0px rgb(0 0 0 / 0.18), 0px 4px 12px 0px rgb(0 0 0 / 0.24);`

Shadow rule, so the JSON stays one object: a `soft` shadow emits a fixed contact layer (`0 1px 2px` at 0.75× alpha) plus the declared layer; `--shadow-lg` is 4× the offset, 10/3× the blur and 1.75× the alpha. With Modern's values this reproduces #9272's `--shadow` and `--shadow-lg` exactly. A `hard` shadow emits one layer, and `--shadow-lg` doubles the offset, which reproduces `main`.

## 4. Storage, per creator

**Recommendation: two new columns on `seller_profiles`, `theme` (string, nullable) and `theme_overrides` (json, nullable). Not `json_data`.**

Why not `json_data`, although the column exists:

- Its schema, `lib/json_schemas/seller_profile.json`, is `required: ["tabs"]` with `additionalProperties: false`. It is the pages-and-sections document, and `SellerProfile#layout_version` fingerprints it for the stale-tab check. Theme keys would have to be carved out of that.
- `theme` needs to be queryable: counts per preset, a backfill by `WHERE`, `saved_change_to_theme?` for the cache callback. A key inside a JSON document gives none of that cheaply.
- Every existing look setting (`highlight_color`, `background_color`, `font`, `border_radius`, `button_hover`) is already its own column. A theme is the same kind of thing.

**How it composes with the existing columns: they stay authoritative. A NULL column means "follow the theme".**

- `highlight_color`, `background_color`: always the creator's. No preset contains a colour.
- `border_radius`: NULL follows the preset's three radii. A value (`none` / `small` / `medium` / `large`) is the creator's corner override and wins; it sets `--radius` and lets #9272's formula derive box and card from it.
- `button_hover`: NULL follows the preset's `hoverLift`. `lift` or `none` wins.
- `font`: NULL follows the preset's type families. A value replaces the families (heading and body); weights, tracking and label casing still come from the preset.

Defence: this is the meaning NULL already has on the #9272 branch. `Onetime::ResetFormerStoreThemeDefaults` sets `border_radius` and `button_hover` to NULL precisely so those stores "follow the current defaults". Extending "the default" to "the theme's value" needs no data migration and breaks no saved choice. The alternative, copying preset values into the columns when a preset is picked, loses the distinction between "chose large corners" and "chose Soft", so switching preset could never be clean.

One required code change follows from it: `after_initialize` in `seller_profile.rb` fills `border_radius`, `button_hover` and `font` with `||=`, and the next save writes those into the row. That has to stop for these three, with the fallback moved into the readers (`border_radius_css`, `button_hover_offset_css`, `font_family`).

**`theme_overrides`** holds only keys that have no column: border colour source and the width scale. It is validated against an allow-list schema with `additionalProperties: false`. In v1 the editor writes nothing to it (section 6), so it ships empty; it exists so that an "advanced" control later is a UI change, not a migration. If Sahil would rather not ship an unused column, drop it from v1; nothing else depends on it.

**Validation.**

- `theme`: inclusion in the preset ids, `allow_nil: true`. Add it to `custom_style_attributes_safe?`, which is what keeps unvalidated strings out of the compiled CSS.
- `theme_overrides`: JSON schema as above; any hex goes through the existing `HexColorValidator`.
- Preset values never come from the request. They are code, read by id.

**Defaults and backfill.**

- `theme` NULL resolves to the default preset, `modern`. No row is backfilled. Changing the default later moves only stores that never chose.
- A store on the old 4px default: #9272's one-time task already NULLs `border_radius: "small"` and `button_hover: "lift"`, so that store becomes Modern, which is what #9272 does to it anyway. Its creator gets the old look back by picking Neobrutalist, which restores more than the two old toggles could (full-strength 2px borders and hard shadows too).
- A store with a deliberate non-default value (`border_radius: "none"`, say) keeps it as an override on top of Modern.

**Cache invalidation.** `custom_style_cache_name` is `"users/#{seller.id}/custom_styles_v5"`: per seller, with no content in the key. It is cleared by an `after_commit` that lists five columns. Now:

1. Add `theme` and `theme_overrides` to that `after_commit` list.
2. The key must include a digest of the preset definitions, e.g. `custom_styles_v6/#{theme_presets_digest}`. Preset values live in code, so retuning Modern has to invalidate every store on it without touching a row. Because NULL means "the default", the digest must cover the default id as well.
3. Bump `v5` to `v6` on deploy so CSS compiled before themes existed is dropped.

## 5. Accessibility, non-negotiable

**The rule.** A field's border is its only edge, so it must reach 3:1 against the surface it sits on (`ContrastColor::WCAG_AA_NON_TEXT`). A preset declares a *decorative* border alpha; the *field* border is that same colour raised to the lowest alpha that reaches 3:1 for this store's colours. That is the mechanism #9272 landed: `SellerProfile#control_border_alpha_css` calls `ContrastColor.opacity_for_non_text_contrast` and emits `--control-alpha` per store. (The brief's figure that 63% of backgrounds fell short with a fixed alpha is quoted from the brief; I did not find it in the repo and did not re-derive it.)

The theme changes two inputs to that existing function and nothing else: the starting alpha becomes `max(theme alpha, the #9272 floor)` (floors 0.45 under dark text, 0.5 under light), and the check runs against both the store background and the page behind it.

**What each preset guarantees** (measured with a small contrast script, ratios quoted below):

| Preset | Declared border on white | Field border emitted | On dark `#242423` |
|---|---|---|---|
| Neobrutalist | 100% = 15.54:1 | 100% = 15.54:1 | 100% = 15.54:1 |
| Modern | 11% = 1.24:1 (decorative only) | raised to 49% = 3.04:1 | raised to 50% = 4.99:1 |
| Soft | 4% = 1.08:1 (decorative only) | raised to 49% = 3.04:1 | raised to 50% = 4.99:1 |
| Editorial | 55% = 3.60:1 | 55% = 3.60:1 | 60% = 6.46:1 |
| Terminal | 100% = 15.54:1 | 100% = 15.54:1 | 100% = 15.54:1 |

The brief says Neobrutalist's black on white is 21:1. That is pure `#000000`; the brief's own default text colour `#242423` gives 15.54:1. On `main`, `ContrastColor.for` returns pure black or white, so production will see 21:1.

**Neobrutalist on a dark store.** The preset never says "black". It says "the text colour", and `--color` is `text_color_on_background`, which flips to white on a dark background. So borders and the hard shadow both become white: 15.54:1 on `#242423` (capture attached to the pull request). No fallback is needed, because `ContrastColor.for` only ever picks a text colour that clears 4.5:1 against the background, so a full-strength border in that colour clears 3:1 on any store. Measured worst case, mid-grey `#808080`: 5.32:1.

**How a creator's own colours are checked before a theme is applied.**

1. On save and on every live preview frame, compute the field alpha for (preset, background, text colour). It always succeeds for `source: text`, for the reason above.
2. If an override sets the border colour to the accent or a custom hex, test that colour opaque against the background. If it cannot reach 3:1, the field border silently uses the text colour instead and the editor says so next to the control. Decorative borders keep the creator's colour. Measured: accent `#ff90e8` on white fails and falls back to text at 15.54:1.
3. Nothing is rejected. The creator's saved colours are never rewritten, which matches how `accessible_accent` treats the accent today.

**Not covered:** decorative card and divider borders in Modern and Soft are below 3:1 by design. They are not the only cue for anything; the same is true of #9272.

## 6. What the creator sees

In Settings → Profile → Design (`app/javascript/pages/Settings/Profile/Show.tsx`), above the existing Font / Colors / Corners groups:

- **A preset picker.** Five tiles, each a miniature of that preset drawn in the creator's own colours, with the name and one-line tagline from `themes.json`. One is always selected; a store that never chose shows Modern.
- **Still adjustable:** colours (unchanged), font (gains a first option, "Theme default"), corners (gains "Theme default"; the four existing sizes remain and override the preset).
- **Locked by the preset:** border strength and width, shadow, label casing, heading weight and tracking, boxed or ruled surfaces. These are what make a preset recognisable, so they are not offered as controls in v1.
- **The hover-effect toggle** stays, with its initial state taken from the preset.
- **Live preview.** #9272 already pins store tokens onto three preview panes: the profile editor (`Settings/Profile/Show.tsx`), the product editor (`components/ProductEdit/Layout.tsx`) and the bundle editor (`components/BundleEdit/Layout.tsx`). Reuse them. Each sets `--border-alpha`, `--control-alpha`, `--radius` and `--radius-sm` inline today; move that into one shared `themeStyle(theme, colours)` helper that sets the full variable list from section 3, and all three follow the picker with no new preview surface. The presenter already ships `theme_options` (`app/presenters/profile_presenter.rb`); add the preset table to it.

## 7. Not in scope

I did not design any of these:

- Marketing pages, the dashboard and the rest of the logged-in app. They keep #9272's look.
- Emails. Clients cannot read CSS variables; the email stylesheet has its own fixed tokens (`app/javascript/stylesheets/email/_tokens.scss`).
- Checkout chrome and the Stripe payment element. Stripe's Appearance API needs literal values (`app/javascript/components/Checkout/checkoutTheme.tsx`); mapping a preset onto it is separate work.
- Custom CSS upload, custom fonts, or creator-defined presets.
- New colour palettes. Presets carry no colour.
- Web fonts. The prototype uses system stacks; which entries of `SellerProfile::FONT_CHOICES` stand in for the serif and mono presets in production is not decided here.
- Any Rails or React code. The repo is untouched.

## 8. Open questions

1. **Existing stores.** After #9272, does a store that still looks neobrutalist today become Modern (what the branch does now), or is it assigned Neobrutalist so nothing changes until its creator chooses?
2. **How much can be adjusted.** Are presets fixed apart from colour, font and corners, or should border width and colour be creator-editable? This decides whether `theme_overrides` ships at all.
3. **Fonts for Editorial and Terminal.** Should those presets switch the store to Domine and Roboto Mono (already in `FONT_CHOICES`) when the creator has not picked a font, or only change weights and casing and leave ABC Favorit?
4. **Reach.** Does the theme stop at the profile and product pages, or must checkout and the Stripe payment element match it at launch?
5. **Names.** "Neobrutalist" and "Modern" came from the request. Are "Soft", "Editorial" and "Terminal" the names creators should see, and is five the right number to launch with?
