cd /tmp/gp9486
BASE=$(git merge-base origin/main HEAD)
echo "== added/modified/renamed: $(git diff --name-only --diff-filter=AMR $BASE HEAD | wc -l)"
echo "== deleted: $(git diff --name-only --diff-filter=D $BASE HEAD | wc -l)"
echo "== deleted list:"; git diff --name-only --diff-filter=D $BASE HEAD
echo "== modified (kept) with status:"; git diff --name-status --diff-filter=AMR $BASE HEAD -- $(cat /tmp/gp9486/cls_kept.txt | tr '\n' ' ')
echo "== restored that are deleted files:"; while read -r f; do if git cat-file -e $BASE:$f 2>/dev/null; then :; else echo "  (absent before) $f"; fi; done < /tmp/gp9486/cls_restored.txt | wc -l
echo "== restored present before:"; while read -r f; do if git cat-file -e $BASE:$f 2>/dev/null; then echo "$f"; fi; done < /tmp/gp9486/cls_restored.txt | wc -l
