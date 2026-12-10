cd /Users/gumclaw/agents/gumroad-private
git log --oneline -3
echo ---
git show HEAD --stat | tail -6
echo "--- skill note present:"
grep -c "prints a JSON-QUOTED string" agents/gumclaw/skills/github/github-write-verification/SKILL.md
