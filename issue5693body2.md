## What

The phone bar of the top bar trial (#9313) stays when the trial is reverted, behind `dashboard_omnibar`.

- With the flag on, on a phone: the Gumroad wordmark, a search icon, the + create menu (New product, New email, New workflow) and the menu button, with the page's own title under the bar.
- Without the flag: the logo, the page's title, the search icon and the menu button, as on `main`.
- On a wide window the trial's bar comes out for every seller.

The three questions this issue opened with are answered that way: the bar is kept, only behind `dashboard_omnibar`, and search and the menu button stay in it beside the +.

## Where the code is

gumroad#9486, branch `revert-dashboard-top-bar`. `44748b72` brings the bar back; `bcf4080d` takes the setting from a context so a page header still renders in an embed or a test with no seller around it, with two unit tests. The rest of the revert restores `main`'s tree as it was before #9313.

## What is left

The merge of gumroad#9486.
