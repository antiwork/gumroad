import json, re

b = json.load(open('/tmp/b6.json'))['body']
old = 'https://github.com/user-attachments/assets/fdf16efb-4e6c-4aaf-80c3-cd4ae8df7ed4'
new = 'https://github.com/user-attachments/assets/2335b7be-3fa5-4c98-96b7-ddc355a305a4'
assert b.count(old) == 1
b = b.replace(old, new)

trailer = '\n\n![The section links in the phone drawer](' + new + ')'
assert b.endswith(trailer), repr(b[-120:])
b = b[:-len(trailer)] + '\n'

assert b.count(new) == 1
assert './phone-' not in b
open('/tmp/pr9486body6.md', 'w').write(b)
print('len', len(b))
print(repr(b[-200:]))
