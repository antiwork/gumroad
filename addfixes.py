b = open('/tmp/pr9486body6.md').read()
assert 'gumroad-private#5693' not in b
anchor = '\n---\n\nThis PR was implemented with AI assistance'
assert b.count(anchor) == 1
b = b.replace(anchor, '\nFixes antiwork/gumroad-private#5693\n' + anchor)
open('/tmp/pr9486body7.md', 'w').write(b)
print('len', len(b))
i = b.index('Fixes')
print(repr(b[i-120:i+160]))
