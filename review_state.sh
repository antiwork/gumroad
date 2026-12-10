cd /Users/gumclaw/repos/gumroad
gh api repos/antiwork/gumroad/pulls/9486 --jq '{mergeable,mergeable_state,review_comments,commits,additions,deletions}'
echo "--- reviews:"
gh api repos/antiwork/gumroad/pulls/9486/reviews --jq '.[] | "\(.user.login) \(.state) \(.submitted_at)"'
echo "--- requested reviewers:"
gh api repos/antiwork/gumroad/pulls/9486/requested_reviewers --jq '{users:[.users[].login],teams:[.teams[].slug]}'
