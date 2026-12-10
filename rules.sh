cd /Users/gumclaw/repos/gumroad
echo "--- rules for main:"
gh api repos/antiwork/gumroad/rules/branches/main --jq '.[] | {type, parameters}' 2>&1 | head -20
echo "--- timeline last 15:"
gh api repos/antiwork/gumroad/issues/9486/timeline --jq '.[-15:][] | "\(.created_at) \(.event) \(.actor.login // "")"' 2>&1 | tail -15
