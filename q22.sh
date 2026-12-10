cd /tmp/gp9486
BASE=$(git merge-base origin/main HEAD)
echo "JS/TS files changed: $(git diff --name-only --diff-filter=AMR $BASE HEAD | grep -cE '\.(ts|tsx|js|jsx|scss|css)$')"
echo "Ruby files changed: $(git diff --name-only --diff-filter=AMR $BASE HEAD | grep -cE '\.rb$')"
echo "all changed (excl deleted): $(git diff --name-only --diff-filter=AMR $BASE HEAD | wc -l)"
echo "deleted: $(git diff --name-only --diff-filter=D $BASE HEAD | wc -l)"
echo "== label changes in shared nav:"
git diff $BASE HEAD -- app/javascript/components/client-components/Nav/footer.tsx app/javascript/components/client-components/Nav/index.tsx | grep -E '^[-+].*(aria-label|alt=|Gumroad home|Home)' | head -20
