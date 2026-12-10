cd /Users/gumclaw/agents/gumroad-private
git show --stat --oneline HEAD | head -5
echo "--- committed mirror:"
git show HEAD:agents/gumclaw/issues/5693-keep-the-phone-header-of-the-top-bar.md | tail -8
echo "--- live issue:"
cd /Users/gumclaw/repos/gumroad
gh issue view 5693 --repo antiwork/gumroad-private --json state,updatedAt > /tmp/i5693c.json
cat /tmp/i5693c.json
