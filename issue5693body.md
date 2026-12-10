## What

The phone bar of the top bar trial (#9313) stays in the revert. Done on https://github.com/antiwork/gumroad/pull/9486, branch `revert-dashboard-top-bar`, behind `dashboard_omnibar`.

- A seller with the flag on, on a phone: the Gumroad wordmark, a search icon, the + create menu (New product, New email, New workflow) and the menu button, with the page's own title under the bar.
- A seller without the flag: the logo, the page's title, the search icon and the menu button, as on `main`.
- On a wide window the trial's bar comes out for every seller.

The direction left on the PR on 2026-12-10 settled the three questions: keep the bar, keep it only behind `dashboard_omnibar`, and keep search and the menu button in it beside the +.

Where it stands: head `bcf4080d` on #9486. The bar came back in `44748b72`, and `bcf4080d` reads the setting from a context so a page header still renders in an embed with no seller around it. Unit tests, `tsc`, eslint and prettier are clean at that head, and CI's `Tests` jobs pass. Stills with the flag on and off, light and dark, and three phone videos are in the PR body under "Keep the mobile changes".

Left: the merge of #9486.
