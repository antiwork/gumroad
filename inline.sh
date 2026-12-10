cd /Users/gumclaw/repos/gumroad
gh api repos/antiwork/gumroad/pulls/9486/comments --jq '.[] | "\(.user.login) \(.created_at) \(.path):\(.line // .original_line)\n\(.body[0:300])\n---"'
