src = open('/tmp/pr9486body2.md').read()
reps = []


def rep(old, new):
    reps.append((old, new))


rep("Takes the dashboard's top bar trial (#9313, behind `dashboard_omnibar`) back out. A seller who was on the trial gets the dashboard every other seller already has: the black sidebar with the Search field under the logo, each page's title and tabs in the page, and each page's own create button.",
    "Takes the dashboard's top bar trial (#9313, behind `dashboard_omnibar`) back out. On a wide window a seller who was on the trial gets the dashboard every other seller already has: the black sidebar with the Search field under the logo, each page's title and tabs in the page, and each page's own create button. On a phone the trial's bar stays, because it was the part that worked: see \"Keep the mobile changes\" below.")

rep("#9482, which reshaped page headers for the top bar, is closed in favour of this. #9477, the Home setup guide, is gated on the trial's flag and built on its code, so it cannot merge as it stands. It stays open for a separate decision.",
    "#9482, which reshaped page headers for the top bar, is closed in favour of this. #9477, the Home setup guide, has merged, and the guide it adds is kept here for the trial's sellers, so it is not lost with the bar it was written for.")

rep('''The "Bullet warnings" tag at the bottom left of Sales is the development-only query log. It is on `main` too.

On a phone the trial's bar stays, so that is its own section below.''',
    '''The "Bullet warnings" tag at the bottom left of Sales is the development-only query log. It is on `main` too.

These captures come from earlier commits on this branch. Everything pushed since touches only the layout below the wide breakpoint (the phone's bar and the page header's title), so the desktop rendering is the one below; the phone captures are fresh, at the head, in the next section.''')

rep("### The phone's bar, kept\n", "### Keep the mobile changes\n\nWhat the branch keeps is what the trial had on a phone. At this head:\n")

rep('''On a phone at this head, a seller with the flag on, from Home through search, the drawer, Products and Sales:

https://github.com/user-attachments/assets/VIDEO_PHONE_ON

The same in dark:

https://github.com/user-attachments/assets/VIDEO_PHONE_ON_DARK

And a seller without the flag, whose bar is `main`'s:

https://github.com/user-attachments/assets/VIDEO_PHONE_OFF

''',
    '''On a phone at this head, a seller with the flag on, from Home through search, the drawer, Products and Sales:

./phone-flagon-phone.mp4

The same in dark:

./phone-flagon-phone-dark.mp4

And a seller without the flag, whose bar is `main`'s:

./phone-flagoff-phone.mp4

''')

rep("6. `6c4213519b` `main` merged in again; the trial's guide examples move into a file of their own, since the file they were in is one the revert deletes.",
    "6. `6c4213519b` `main` merged in again, and the trial's guide examples move into `spec/requests/dashboard_getting_started_spec.rb`, seven examples, because the file they were in is one the revert deletes.")

for old, new in reps:
    n = src.count(old)
    if n != 1:
        print("FAIL count", n, "for:", old[:70].replace("\n", "\\n"))
        raise SystemExit(1)
    src = src.replace(old, new)
open('/tmp/pr9486body3.md', 'w').write(src)
print("written", len(src))
