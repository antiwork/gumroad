import sys
src = open('/tmp/body_live2.md').read()
reps = []
def rep(old, new):
    reps.append((old, new))

rep("- the bar across the top: search, the + menu, Feedback, notifications, help and the account menu\n- on a phone, the wordmark and the + button in the black bar (the logo, the page's title, search and the menu button are back)\n",
    "- the bar across the top on a wide screen: search, the + menu, Feedback, notifications, help and the account menu\n")

rep("- every `dashboard_omnibar` check, in Rails and in the frontend",
    "- the `dashboard_omnibar` checks that built the bar, in Rails and in the frontend")

rep("Kept from #9313, because every seller has them and none of it was part of the trial:\n\n- **Products pagination.**",
    "Kept from #9313: the phone's bar and the one-step guide on Home, which the trial's sellers keep, and three fixes that every seller has and that were not part of the trial's look.\n\n"
    "- **The phone's bar.** A seller with `dashboard_omnibar` on keeps what the trial had on a phone: the wordmark, a search icon, the + create menu (New product, New email, New workflow) and the menu button, with the page's own title under the bar. The page header reads this from a context rather than from the logged-in user, because a page header also renders in embeds and in tests with no seller around it.\n"
    "- **The one-step \"Getting started\" guide on Home** (#9477), in place of the checklist.\n"
    "- **Products pagination.**")

old_commits = ("The branch is three commits so the revert can be read on its own:\n\n"
"1. `git revert 13d04e1be`, untouched.\n"
"2. The two fixes: six pagination files taken from `main` as they are, and the link fix ported into the restored sidebar, with a unit test and a browser example.\n"
"3. `aria-expanded` on the menu button, with a unit test.\n\n"
"Of #9313's 121 files, 112 are back to exactly what they were before it. The other 9 are the six pagination files, the sidebar component with its test, and the shared nav. Nothing merged since #9313 touches any of the 121. Two files outside them change, both tests: `spec/requests/main_navigation_spec.rb` and `app/javascript/components/Nav.test.tsx`.\n")
new_commits = ("The flag now means one thing: keep the trial's phone bar and the one-step guide. Nothing else about the trial comes back.\n\n"
"The branch is seven commits, so the revert can be read on its own:\n\n"
"1. `d1d429c5` `git revert 13d04e1be`, untouched.\n"
"2. `706b763e` the two fixes: six pagination files taken from `main` as they are, and the link fix ported into the restored sidebar, with a unit test and a browser example.\n"
"3. `83c832ec` `aria-expanded` on the menu button, with a unit test.\n"
"4. `d95bbcd1` `main` merged in.\n"
"5. `44748b72` the phone's bar, in eight files, behind `dashboard_omnibar`.\n"
"6. `6c4213519b` `main` merged in again; the trial's guide examples move into a file of their own, since the file they were in is one the revert deletes.\n"
"7. `bcf4080d` the bar read from a context, so a page header renders with no seller around it, with two unit tests.\n\n"
"Against `main` the diff is 118 files, +2,295 and -3,394. Of #9313's 121 files, 115 are here: 100 are byte-identical to the tree before #9313, and 15 are edited (the phone bar, the page header and its test, the layout, the nav and its tests, the two presenters and their specs, `public_controller.rb` and `DashboardPage`). The other six are the pagination files, which do not show in the diff because they are already `main`'s exactly. Three files are outside #9313's set, all tests: `app/javascript/components/Nav.test.tsx`, `spec/requests/main_navigation_spec.rb` and `spec/requests/dashboard_getting_started_spec.rb`.\n")
rep(old_commits, new_commits)

rep("(this PR removes 3,446 lines and adds 2,104 back)", "(this PR removes 3,394 lines and adds 2,295 back)")

rep('''The "Bullet warnings" tag at the bottom left of Sales is the development-only query log. It is on `main` too.

| Home, phone, before | Home, phone, after | Dark, before | Dark, after |
| --- | --- | --- | --- |
| ![Home on a phone before](https://github.com/user-attachments/assets/60c49c3f-a2c9-4caf-b240-91e7cb1e4f94) | ![Home on a phone after](https://github.com/user-attachments/assets/c163342e-2034-43fa-9383-0c6dbc38abb7) | ![Home on a phone before, dark](https://github.com/user-attachments/assets/aa3a4ae8-a910-43f8-9318-8a1128da0630) | ![Home on a phone after, dark](https://github.com/user-attachments/assets/413a6aee-1ef1-42cd-9994-a879ad0df6ba) |

| Products, phone, before | Products, phone, after | Search, phone, before | Search, phone, after |
| --- | --- | --- | --- |
| ![Products on a phone before](https://github.com/user-attachments/assets/91249430-5e88-4631-8c43-17e66dbcc44a) | ![Products on a phone after](https://github.com/user-attachments/assets/93d0712b-2584-4eb4-9b41-3f74e3515889) | ![Search on a phone before](https://github.com/user-attachments/assets/15d01fc0-b7cf-453f-ad20-044b60fb8d22) | ![Search on a phone after](https://github.com/user-attachments/assets/285e97fa-26b7-4b18-af0b-c8d151e26e73) |
''','''The "Bullet warnings" tag at the bottom left of Sales is the development-only query log. It is on `main` too.

On a phone the trial's bar stays, so that is its own section below.
''')

phone_section = '''### The phone's bar, kept

A seller with `dashboard_omnibar` on, on a phone, at this head. The wordmark stands where the logo and the page's title used to be, and the + opens the create menu:

| Home | Home, dark | The + menu |
| --- | --- | --- |
| ![The phone bar on Home](./phone-on-home.png) | ![The phone bar on Home, dark](./phone-on-dark-home.png) | ![The + menu open](./phone-on-create.png) |

| Search from the bar | The section links | Products |
| --- | --- | --- |
| ![Search opened from the phone bar](./phone-on-search.png) | ![The section links in the phone drawer](./phone-on-drawer.png) | ![The phone bar on Products](./phone-on-products.png) |

A seller without the flag gets the logo, the page's title, the search icon and the menu button, as on `main`:

| Home | Products |
| --- | --- |
| ![Without the trial, Home on a phone](./phone-off-home.png) | ![Without the trial, Products on a phone](./phone-off-products.png) |

### Videos

'''
rep("### Videos\n\n", phone_section)

rep('''Before, phone:

https://github.com/user-attachments/assets/76f66ad2-1857-4316-a9e9-c5141ae187ea

After, phone:

https://github.com/user-attachments/assets/754a1d33-4119-45e9-a3a9-010a4a62bb93

Before, phone, dark:

https://github.com/user-attachments/assets/f6d6f86c-7569-42de-b43c-41b2943fbcde

After, phone, dark:

https://github.com/user-attachments/assets/13ea481a-1935-4e29-a2cd-83254bd9c551

''','''On a phone at this head, a seller with the flag on, from Home through search, the drawer, Products and Sales:

https://github.com/user-attachments/assets/VIDEO_PHONE_ON

The same in dark:

https://github.com/user-attachments/assets/VIDEO_PHONE_ON_DARK

And a seller without the flag, whose bar is `main`'s:

https://github.com/user-attachments/assets/VIDEO_PHONE_OFF

''')

rep('''4. On a phone, the black bar has the logo, the page's title, a search icon and the menu button. The search icon opens the same dialog, and the menu button opens the section links.
5. Open Saved on a seller's subdomain (`<username>.<app domain>/wishlists`) and click Products in the sidebar. Products opens on the app domain.
6. `Feature.activate_user(:dashboard_omnibar, seller)` no longer changes anything.''',
'''4. On a phone as a seller with `dashboard_omnibar` on, the black bar has the wordmark, a search icon, the + create menu and the menu button, and the page's own title sits under the bar. The + offers New product, New email and New workflow; the search icon opens the search dialog.
5. As a seller without the flag on a phone, the bar has the logo, the page's title, the search icon and the menu button, as on `main`.
6. Open Saved on a seller's subdomain (`<username>.<app domain>/wishlists`) and click Products in the sidebar. Products opens on the app domain.
7. `Feature.activate_user(:dashboard_omnibar, seller)` adds the phone bar and the one-step guide on Home, and changes nothing on a wide window.''')

rep('''- `Feature.deactivate(:dashboard_omnibar)` takes sellers off the top bar at once, without waiting for this to deploy, and tidies the flag up afterwards.''',
'''- `Feature.deactivate(:dashboard_omnibar)` now only puts a seller back on the logo-and-title phone bar and takes the one-step guide away. It no longer removes a bar, because this branch leaves none to remove.''')

old_tests_start = "- `npx vitest run`: 328 files, 3,903 tests passed."
i = src.index(old_tests_start)
j = src.index("Not covered: the whole RSpec suite locally")
new_tests = '''- `npx vitest run` at this head: 330 files, 3,836 passed, 81 failed in 10 files, 23 skipped. `main` at `9c2ca622a0`: 332 files, 3,845 passed, 83 failed in 10 files, 23 skipped. The failing files are the same set on both sides: `RecentlyViewed`, `PasskeySetupPrompt`, `DiscoverEligibilityPromo`, `SetupGuide`, `ContactSupportModal`, `client-components/Nav/index.test.tsx` (the `inert` attribute case, which React 18.3.1 renders as a boolean), `inertia/prefetch_rejection`, `Checkout/Returns/Pending`, `UrlRedirects/epubjs-patch` and `videoPlayer`. The branch adds no failure.
- `npx tsc --noEmit` clean. ESLint and Prettier clean on the JS/TS files the branch changes.
- CI at this head: every `Tests` job passed, the whole Slow suite included, because the PR carries `run-all-specs`; a check that maps `config/routes.rb` to specs cannot, so the full suite is the only way to run it. Three Slow shards failed once on a cold cache (two in "Check out repository" after five minutes, one in an `after(:suite)` hook) and all three passed on rerun.
- The trial's guide examples, seven of them, moved to their own file. On this machine they fail inside the browser driver (`invalid argument: * is not a valid URL`), the same way `main`'s navigation specs fail here; CI runs them and passes.
- Without the link fix, with the sidebar component as the revert leaves it: the new unit test fails, and the new browser example ends on the subdomain's `/wishlists` where it expects the app domain's `/products`.
- Without the pagination fix, with the helper and presenters as the revert leaves it: `ProductsHelperTest` "preserves controller params when the helper loads after Pagy standalone" errors with `undefined method 'permit' for an instance of Hash`, and `ProductPaginationTest` cannot load.
- Without `aria-expanded`: both new cases in `Nav.test.tsx` fail (`expected null to be 'false'`).
- A seller outside the trial: the eleven captures listed above match between `main` and this branch. The sidebar gains a row the first time a seller uses a section, so both sets were taken after the same visits.
- The stills and videos of the phone bar were taken at this head in a local app with seed data.

'''
src = src[:i] + new_tests + src[j:]

rep('''Verification: verified @ 83c832ec92d0ade7b49ec048388c6d840c146e70 (ran: npx vitest run, npx tsc --noEmit, the sidebar search and navigation system specs in headless Chrome on desktop and phone, rails test on the two pagination test files, and the local app as a seller on the trial and as a seller outside it; saw: 3903 unit tests, 89 desktop and 5 phone browser examples and 21 Minitest runs passing, the sidebar Search opening Payouts for the seller who was on the trial, and 11 captures of the seller outside the trial identical to main)''',
'''Verification: verified @ bcf4080d002e155f1800eff6c5020c56b20d1e77 (ran: npx vitest run at this head and on main, npx tsc --noEmit, eslint and prettier on the changed JS/TS files, and the local app as a seller with dashboard_omnibar on and one with it off, on a phone and on a wide window; saw: 3836 unit tests passing with the same ten failing files as main, tsc and eslint and prettier clean, and the trial's phone bar with the wordmark, search, the + menu and the menu button, the page's own title under it, and the logo and title bar for the seller outside the trial)''')

rep("Marketing: exempt (revert of a trial behind a flag, no feature ships) @ 83c832ec92d0ade7b49ec048388c6d840c146e70",
    "Marketing: exempt (revert of a trial behind a flag, nothing new ships) @ bcf4080d002e155f1800eff6c5020c56b20d1e77")

for old, new in reps:
    n = src.count(old)
    if n != 1:
        print("FAIL count", n, "for:", old[:70].replace("\n", "\\n"))
        sys.exit(1)
    src = src.replace(old, new)
open('/tmp/pr9486body2.md', 'w').write(src)
print("written", len(src))
