cd /Users/gumclaw/repos/gumroad
gh api repos/antiwork/gumroad/issues/9486/timeline --paginate --jq '.[] | "\(.created_at) \(.event // "comment") \(.actor.login // "-") \(.user.login // "-")"' 2>&1 | tail -15
