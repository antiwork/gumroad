cd /Users/gumclaw/repos/gumroad
gh pr view 9486 --json state,isDraft,mergeStateStatus,headRefOid,updatedAt > /tmp/final9486.json
cat /tmp/final9486.json
echo
gh pr checks 9486 > /tmp/checks_final.txt 2>&1
echo "pass: $(grep -c 'pass' /tmp/checks_final.txt)  skipping: $(grep -c skipping /tmp/checks_final.txt)"
grep -E 'marketing/ready|verification/ready' /tmp/checks_final.txt
echo "--- mirror:"
cat /Users/gumclaw/agents/gumroad-private/agents/gumclaw/issues/5693-keep-the-phone-header-of-the-top-bar.md
