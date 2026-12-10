cd /Users/gumclaw/repos/gumroad
gh run view 48480167523 --json jobs --jq '.jobs[] | "\(.conclusion) \(.name)"' | sort | uniq -c | head -20
