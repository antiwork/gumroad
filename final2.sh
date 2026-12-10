cd /Users/gumclaw/repos/gumroad
gh issue view 5693 --repo antiwork/gumroad-private --json body,state > /tmp/i_final.json
python3 - <<'EOF'
import json
d = json.load(open('/tmp/i_final.json'))
b = d['body']
print('state', d['state'], 'len', len(b))
print('stale phrasing:', 'rests of' in b)
print(b[-160:])
EOF
echo "--- works/"
grep -c . /dev/null; true
