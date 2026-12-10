## What

The phone bar of the top bar trial (#9313) stays in the revert, on gumroad#9486, branch `revert-dashboard-top-bar`, behind `dashboard_omnibar`.

- A seller with the flag on, on a phone: the Gumroad wordmark, a search icon, a + create menu (New product, New email, New workflow) and the menu button, with the page's own title under the bar.
- A seller without the flag: the logo, the page's title, the search icon and the menu button, as on `main`.
- On a wide window the trial's bar comes out for every seller.

Decided by "Keep the mobile changes imo." on the PR on 2026-12-10, which also answers the three open questions: the bar is kept, it is kept only behind `dashboard_omnibar`, and search and the menu button stay in it beside the +.

Where it stands: commit `bcf4080d` on #9486, brought back in `44748b72` and `bcf4080d` (the page header reads the setting from a context, so it renders in an embed with no seller around it). Unit tests, `tsc`, eslint and prettier are clean, and CI's `Tests` jobs pass at that head. Stills of the bar with the flag on and off, in light and dark, and three phone videos, are in the PR body under "Keep the mobile changes". Nothing is left but the merge of #9486.
