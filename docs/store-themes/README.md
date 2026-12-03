# Store themes

A design proposal for creator-facing store themes, with the config, a working prototype and the
audit that produced it. Nothing here is wired into the app yet; no Rails or React code is included.

| File | What it is |
| --- | --- |
| `spec.md` | The proposal: the five presets, the token map onto the app's CSS variables, storage per creator, accessibility rules, the editor changes, and the open questions. **Read this first.** |
| `themes.json` | The five presets as data: every token a preset sets, plus the surface colours the prototype renders against. |
| `responsive-audit.md` | The responsive pass over the prototype: what broke at 320–1920 wide and 568–1200 tall, what changed, what could not be fixed. |
| `prototype/index.html` | The prototype. Open it directly (`open docs/store-themes/prototype/index.html`); no build, no network, no dependencies. `#compare` shows all five side by side, `#modern` and the other preset ids deep-link. |

Captures of the prototype (desktop 1440, phone 320 and 390) are attached to the pull request rather
than committed, per CONTRIBUTING.md.

The prototype is driven entirely by CSS custom properties set from `themes.json` (via
`prototype/src/themes.js`), using the same variable names the app uses where a variable exists
(`--color-border`, `--border-alpha`, `--radius`, `--radius-box`, `--radius-card`, `--shadow`,
`--button-hover-offset`, `--control-alpha`), so a preset can be moved into
`app/views/layouts/custom_styles/styles.scss.erb` without renaming anything.

Note on the token names: PR #9272 was closed without merging, so `--radius-box`, `--radius-card`,
`--border-width` and `--control-alpha` exist on the branch `soften-web-design`, not on `main`. The
spec says which keys are on `main` today, which come from that branch, and which are new.
