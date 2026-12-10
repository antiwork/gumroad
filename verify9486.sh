set -u
cd /Users/gumclaw/repos/gumroad
gh pr view 9486 --json body,headRefOid,isDraft,files > /tmp/pr9486e.json
python3 - <<'EOF'
import json
d = json.load(open('/tmp/pr9486e.json'))
d['headRefOid'] = d['headRefOid'].strip('"')
json.dump(d, open('/tmp/gp9486/prcheck3.json', 'w'))
b = d['body']
print('head', d['headRefOid'], 'len', len(b), 'rel', b.count('./phone-'))
print('drawer old present:', 'fdf16efb' in b, 'new present:', '2335b7be' in b)
EOF
python3 bin/verification-marker-check /tmp/gp9486/prcheck3.json > /tmp/vm3.out 2>&1; echo "verification rc=$?"
python3 bin/marketing-marker-check /tmp/gp9486/prcheck3.json > /tmp/mm3.out 2>&1; echo "marketing rc=$?"
