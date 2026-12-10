b = open('/tmp/pr9486body7.md').read()

old = "- **The restored horizontal header** is read behind `dashboard_header_nav`, so it only shows for a seller that flag reaches. It was off for the sellers this revert is for."
new = "- **The restored horizontal header** is read behind `dashboard_header_nav` again, so it only shows for a seller that flag reaches."
assert b.count(old) == 1
b = b.replace(old, new)

old2 = "Not covered: the whole RSpec suite locally (CI runs it), Safari and Firefox, and real seller data (seed sellers only)."
new2 = "Not covered: the whole RSpec suite locally (CI runs it), Safari and Firefox, real seller data (seed sellers only), and which sellers `dashboard_header_nav` reaches today."
assert b.count(old2) == 1
b = b.replace(old2, new2)
open('/tmp/pr9486body8.md', 'w').write(b)
print('len', len(b))
