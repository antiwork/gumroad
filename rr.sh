cd /Users/gumclaw/repos/gumroad
gh api repos/antiwork/gumroad/issues/9486/timeline --paginate --jq '.[] | select(.event=="review_requested" or .event=="review_request_removed" or .event=="ready_for_review" or .event=="assigned") | "\(.created_at) \(.event) \(.actor.login // "") \(.requested_reviewer.login // .assignee.login // "")"'
echo "--- pr state:"
gh pr view 9486 --json mergeStateStatus,reviewDecision,updatedAt
