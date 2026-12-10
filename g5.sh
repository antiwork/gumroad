cd /Users/gumclaw/repos/gumroad
gh pr view 9498 --json body -q .body > /tmp/gp9486/b9498.md
wc -c /tmp/gp9486/b9498.md
grep -n -i -E 'scope|design|build|QA|Shipped|Market|Sell' /tmp/gp9486/b9498.md | head -20
