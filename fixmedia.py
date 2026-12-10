import json, re, subprocess

body = open('/tmp/body_after.md').read()

marker = '\n\n![The phone bar on Home](https://github.com/user-attachments/assets/'
cut = body.index(marker)
head = body[:cut]
tail = body[cut:]

# the appended block: image blocks with alt text, then bare video URLs, in attach order
blocks = [b.strip() for b in tail.strip().split('\n\n') if b.strip()]
assert len(blocks) == 11, len(blocks)
img_urls = {}
for b in blocks[:8]:
    m = re.match(r'!\[([^\]]*)\]\((https://github\.com/user-attachments/assets/[0-9a-f-]+)\)$', b)
    assert m, b
    img_urls[m.group(1)] = m.group(2)
vid_urls = []
for b in blocks[8:]:
    m = re.match(r'(https://github\.com/user-attachments/assets/[0-9a-f-]+)$', b)
    assert m, b
    vid_urls.append(m.group(1))

file_to_alt = {
    './phone-on-home.png': 'The phone bar on Home',
    './phone-on-dark-home.png': 'The phone bar on Home, dark',
    './phone-on-create.png': 'The + menu open',
    './phone-on-search.png': 'Search opened from the phone bar',
    './phone-on-drawer.png': 'The section links in the phone drawer',
    './phone-on-products.png': 'The phone bar on Products',
    './phone-off-home.png': 'Without the trial, Home on a phone',
    './phone-off-products.png': 'Without the trial, Products on a phone',
}
vids = ['./phone-flagon-phone.mp4', './phone-flagon-phone-dark.mp4', './phone-flagoff-phone.mp4']

out = head
for ref, alt in file_to_alt.items():
    url = img_urls[alt]
    assert out.count('](./' + ref[2:] + ')') == 1, ref
    out = out.replace('](./' + ref[2:] + ') |', '](' + url + ') |')
    out = out.replace('](./' + ref[2:] + ')', '](' + url + ')')
for ref, url in zip(vids, vid_urls):
    assert out.count('\n' + ref + '\n') == 1, ref
    out = out.replace('\n' + ref + '\n', '\n' + url + '\n')

assert './phone-' not in out, 'rel ref left'
assert out.count('user-attachments/assets/') == len(set(re.findall(r'user-attachments/assets/[0-9a-f-]+', out)))
open('/tmp/pr9486body5.md', 'w').write(out)
print('len', len(out))
