cd /Users/gumclaw/repos/gumroad
gh pr view 9486 --json comments,reviews > /tmp/thread9486.json
python3 - <<'EOF'
import json
d = json.load(open('/tmp/thread9486.json'))
for c in d['comments']:
    print('COMMENT', c['author']['login'], c['createdAt'], len(c['body']))
    print(c['body'][:900])
    print('---')
for r in d['reviews']:
    print('REVIEW', r['author']['login'], r['createdAt'], r['state'])
    print((r.get('body') or '')[:700])
    print('---')
EOF
