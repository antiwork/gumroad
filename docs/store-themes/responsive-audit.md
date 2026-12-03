# Responsive audit — store-theme prototype

Request (Sahil, 2026-12-03): "use fable to do a design audit at diff responsiveness widths and heights and do text and stuff to be better fits at all."

## Result

| | Before | After |
|---|---|---|
| Matrix cells (10 widths × 5 heights × 9 view/scheme/page variants) | 450 | 450 |
| Cells failing at least one rule | **450** | **20** |
| Violations, all rules | **7,414** | **250** |
| Rules 1, 2, 3, 8 (must be 0) | 0 / 255 / 20 / 0 | **0 / 0 / 0 / 0** |

The 250 remaining violations are all rule 6 (line length) inside the side-by-side compare columns at 1024–1920. That rule cannot be met there without breaking another requirement; see [Unmet](#unmet).

The five presets, their ids, names, taglines and tokens are untouched. `themes.json`, `src/themes.js` and `index.html` were not edited. The previous lane's distinctness check passes with the same computed values, and the emitted CSS variables are byte-identical.

## How it was measured

A Node + Playwright harness, kept outside this diff, loads the prototype over `file://` in headless
Chromium and runs the assertions in the page for every cell, writing a JSON per run plus a
screenshot per cell. "Before" is a byte-for-byte copy of the prototype taken before any edit;
"after" is the prototype in this PR. The matrix and the rules below are the whole of it, so it can
be rebuilt from this document.

Things to know about the harness:

- **Scrollbars are shown.** Playwright hides them by default, which makes every scroller look undeclared. Both runs drop that flag.
- **"Declared scroller"** means `overflow-x: auto|scroll` *and* a scrollbar that occupies layout space, so the affordance is measured, not assumed.
- **Rendered text size** is computed font size × CSS zoom. This matters for the old compare view, which was zoomed to 80%.
- **Line length** is counted per character with `Range` rects: longest line ≤ 75, and ≥ 45 if the block wraps.
- **Rule 9 is mine.** The brief's heights section had no numbered assertion, so I added one: sticky bar ≤ 25% of the viewport, pinned blocks fit the viewport, store frame ≤ viewport height.
- **Rule 5 skips the compare previews**, which are `inert`.

## Findings by rule

| Rule | Before: violations (cells) | After | What was wrong |
|---|---|---|---|
| 1 Page scrolls sideways | 0 | 0 | Never happened; the overflow was inside undeclared scrollers (rule 2). |
| 2 Element wider than its box | 255 (200) | 0 | Theme picker scrolled sideways with its scrollbar hidden at ≤414 (397px of buttons in 184px at 320). Compare strip scrolled at every width up to 1280 with no visible scrollbar. Radio tiles overflowed their form at 320. |
| 3 Clipped text | 20 (20) | 0 | The fake URL in the frame bar was cut with an ellipsis at 320. |
| 4 Text size floors | 1,205 (50) | 0 | Compare view rendered at 80% zoom: labels 9.6px, buttons 10.4px, body 11.2–12px, in all 50 compare cells. |
| 5 Hit boxes | 5,080 (420) | 0 | Nothing reached 40px on phones: bar buttons 32px, tabs 35.5px, Buy/Subscribe 35px, nav links 29.5px, the checkbox row 22.5px. Nav links and checkbox row also missed 32px on desktop. |
| 6 Line length | 340 (50) | 250 (20) | Store bio squeezed to 26–34 chars by the nav at 768. Terminal's product copy 34 chars at 768. Compare columns 26–32 chars. |
| 7 Headings | 0 | 0 | Fine before and after. |
| 8 Bar overlaps content | 0 | 0 | Fine before and after. |
| 9 Heights | 514 (402) | 0 | Store frame up to 2,982px tall, so the document was up to 4,098px at 320×568. Inspector panel was pinned but 1,022px tall, leaving its bottom unreachable for ~520px of scroll at 568 high. Sticky bar took 32% of a 568px viewport. |

## Before → after

| # | Viewport | Defect | Fix |
|---|---|---|---|
| 1 | 320–414, all heights | Theme picker is a sideways scroller with a hidden scrollbar; Terminal and Compare all are off-screen at 320. | Picker becomes a 3×2 grid of 40px targets with Compare all in the sixth cell; Store/Page share one row below. Every button is on screen; arrow keys, `aria-checked` and `aria-pressed` unchanged. |
| 2 | 600–1199 | Bar wraps wherever it happens to break; at 1024 the Page group is orphaned on its own row. | Two deliberate rows: title + Store/Page, then the picker. One row from 1200. |
| 3 | 320–600, 568 high | Bar is pinned and 180px tall, 32% of the screen. | Below 600 the bar is not pinned, so it scrolls away. Above 600 it stays pinned at 59–108px. |
| 4 | Compare, 320–768 | Five 264px columns in a sideways strip, zoomed to 80%; text down to 9.6px. | Vertical stack, each preset full width at real size (minimum text 12px, body 15px). |
| 5 | Compare, 1024–1920 | Same strip; the horizontal scrollbar sits at the bottom of a 2,500px page, out of sight. | A viewport-high pane with five 260px-minimum columns, pinned and aligned headers, and an always-visible scrollbar. Fits without sideways scroll from 1408; text is no longer zoomed. |
| 6 | All widths, 568–800 high | Code panes fixed at 268/200px; the panel column is ~1,020px and pinned, so the CSS pane is cut off. | Panes are `max-height: min(268px, 40vh)` and `min(200px, 32vh)`, with a visible scrollbar and an edge fade where content continues. The panel column scrolls normally. |
| 7 | All sizes | Store frame grows with the store; the page is 1,600–4,100px tall. | Store scrolls inside its frame, which is capped at viewport minus bar. On desktop the frame stays pinned while panels scroll. Document at 320×568: 4,098px → 1,781px. |
| 8 | 320 | "paperlantern.gumroad.com · Neobrutalist" truncated with an ellipsis. | The frame URL wraps to a second line. |
| 9 | 320, Terminal and Neobrutalist | Weekly/Monthly tiles are 228px wide in a 218px form. | Tiles sit two-up while both fit and stack when they don't. |
| 10 | 320–414 | Tap targets 22–35px high. | 40px floor in a phone-width store and on bar buttons; 32px floor elsewhere (nav links and checkbox row were under it). |
| 11 | 768 | Nav squeezes the store bio to two lines of ~30 chars; Terminal's product copy runs 34 chars beside the cover. | Nav drops to its own row unless name and bio keep ~50ch. Product cover and copy sit side by side only while the copy keeps ~50ch in the preset's own font, else the cover goes on top. Bio is now one 51-char line; Terminal's copy 51 chars. |
| 12 | 600 | Three product cards at 159px each. | Grid is 1-up on phones, 2-up from ~480px of store width, 3-up from ~700px. |

## Type scale

Sizes are CSS variables on the store wrapper and step with the store's own width, so the same scale serves a 320 phone, a 260px compare column and a 1,000px desktop preview. Family, weight, tracking and case still come from the preset.

| Role | Store < 340px | 340–759px | ≥ 760px |
|---|---|---|---|
| Store name | 20 | 22 | 24 |
| Product title | 27 | 32 | 38 |
| Section heading | 19 | 20 | 20 |
| Card title / price | 16 | 17 | 17 |
| Price tag | 17 | 18 | 18 |
| Body / small / UI / label | 15 / 14 / 13 / 12 | same | same |
| Label tracking | preset × 0.7 | preset | preset |

Product copy is capped at `min(60ch, 31em)` and the bio at `min(62ch, 33em)`. The `em` cap is needed because a `ch` is much wider than an average glyph in the rounded and serif stacks: Soft reached 86 characters per line under a plain `60ch`. Headings use `text-wrap: balance`. Prototype chrome: compare taglines 12 → 13px, bar buttons 13px below 600, code stays 12px.

Preset personality at small sizes was checked by eye in the captures attached to this pull request (terminal and editorial at 360×700, neobrutalist at 320 and 1440, the compare view at 390 and 1440): heavy uppercase, serif, mono, pill buttons and hairlines all survive.

## Left alone

- Preset tokens and the token → CSS variable code. No scale token was added because the scale did not need to differ per preset.
- `index.html`. No fix required a markup change there.
- Colours, borders, radii, shadows and hover behaviour of the store.
- The 1480px page cap, which already centres the layout at 1920. I added a 1120px cap on the store content as a guard; it is not reached today.
- The prototype's earlier working files (`SHOTS/`, `RESULT.json`, `THEMES.md`, `verify/`, `tools/shots.js`): prototype-local artefacts, not part of this diff.

## Unmet

1. **Rule 6 in the compare columns, 1024–1920 (20 cells, 250 violations).** Five stores side by side leave 260–366px per column. At body sizes that is 18–31 characters for the bio and product copy and 38–41 for the column tagline (56 at 1920, which passes). Reaching 45 needs ~420px columns, which would make the row scroll sideways even at 1920 and contradict "scroll only when it genuinely cannot fit". Single view passes rule 6 in every cell, and so does the stacked compare view at 768.
2. **"Controls bar stays on one line-height budget" below 600.** Seven 40px targets do not fit one row at 320. The bar is 186px there and unpinned, so on a phone you scroll up to switch preset.
3. **Rule 5 was not asserted on the compare previews.** They are inert. They share the store CSS, so they are 40px high in the phone stack, but their widths were not checked.

## Risks

- **One engine.** Verified in headless Chromium on macOS only; not run in Safari or Firefox.
- **Scrollbar affordance.** The always-visible scrollbars use `::-webkit-scrollbar`. Firefox on macOS may still show overlay scrollbars; the code panes keep their edge fade, but the store frame and compare pane would rely on cut-off content as the cue.
- **Nested scrolling.** The store scrolls inside its frame, as the brief asked. On touch the page takes over once the store reaches its end.
- **Bar height from JS.** `app.js` writes the bar's measured height to `--bar-h`; the frame, pinned preview and compare pane are sized from it. The CSS fallback is 60px.
- **Fonts.** Character counts depend on the installed `ui-rounded`, `ui-serif` and `ui-monospace`. Breakpoints are in `ch` of the preset's own font to absorb this, but another OS may wrap a line earlier or later.
- **Visible layout changes beyond "fits".** Product cover and copy stack more often (at 768 for all presets, at 1280 for Terminal). The nav takes its own row when space is tight. The grid is 2+1 around 600. The preview is pinned on desktop.
- **Compare between 769 and 1407 wide** scrolls sideways, with a visible scrollbar.
- **Stale log line.** `tools/shots.js` still prints "compare view body text renders at 12.0px (15px x zoom 0.8)". The zoom is gone and the text is 15px. It is a log line, not an assertion; I left the script unmodified.

## Also checked

- **Off-matrix sweep:** 18 more widths (340–2560) × 3 heights (480, 740, 1080), 486 cells. Zero violations on every rule except the same compare-column rule 6. The sweep caught one edge I then fixed: the pinned preview was 7.6px too tall in a 480px-high desktop window.
- **Grid pixel check:** 1 column at 320, 390 and 414; 2 at 600; 3 at 768 and 1440.
- **Keyboard at 360:** ArrowRight moves Modern → Soft with focus and hash; End lands on Terminal with one tab stop; Compare all toggles `aria-pressed`; Dark disables the Page group.
- **Deep links:** `#<preset>`, `#compare`, `/dark` and `/tan` all still route; no console errors in either run.

Raw output is in `RESULT-RWD.json`; every before-violation string is in `tools/rwd-before.json`.
