cd /Users/gumclaw/repos/gumroad
gh pr view 9486 --json body > /tmp/b6.json
python3 - <<'EOF'
import json, re
b = json.load(open('/tmp/b6.json'))['body']
print('len', len(b))
tail = b[-900:]
print(tail)
EOF
