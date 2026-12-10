cd /tmp/gp9486
echo "== commits adding this path anywhere:"; git log --all --oneline --diff-filter=A -- spec/requests/dashboard_getting_started_spec.rb | head
echo "== exists at 44748b7218?"; git cat-file -e 44748b7218:spec/requests/dashboard_getting_started_spec.rb 2>&1 && echo yes
echo "== 44748b7218 spec/requests matches:"; git ls-tree -r --name-only 44748b7218 -- spec/requests | grep -i -E 'getting|sidebar'
