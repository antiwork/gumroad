cd /Users/gumclaw/repos/gumroad
gh api repos/antiwork/gumroad/actions/runs/48480167523/jobs --jq '.jobs[] | "\(.databaseId) \(.name)"' > /tmp/gp9486/jobs.txt 2>&1
cat /tmp/gp9486/jobs.txt | head -30
