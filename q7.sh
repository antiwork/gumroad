cd /tmp/gp9486
echo "== pre-9313 tree:"; git ls-tree -r --name-only 13d04e1be^ -- spec/requests | grep -i -E 'getting_started|sidebar_search'
echo "== branch file vs pre-9313 diffstat:"; git diff --stat 13d04e1be^ HEAD -- spec/requests/dashboard_getting_started_spec.rb
echo "== 6c4213519b parents:"; git rev-parse 6c4213519b^1 6c4213519b^2
for p in 6c4213519b^1 6c4213519b^2; do echo "-- $p:"; git ls-tree -r --name-only $p -- spec/requests | grep -i -E 'getting_started|sidebar_search'; done
