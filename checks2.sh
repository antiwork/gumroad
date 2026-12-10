cd /Users/gumclaw/repos/gumroad
gh pr checks 9486 > /tmp/checks9486b.txt 2>&1
echo "pass: $(grep -c 'pass' /tmp/checks9486b.txt)"
echo "skip: $(grep -c 'skipping' /tmp/checks9486b.txt)"
echo "other:"
grep -vE 'pass|skipping' /tmp/checks9486b.txt | head -5
