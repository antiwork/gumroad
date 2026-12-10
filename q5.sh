cd /tmp/gp9486
echo "== commits touching getting_started spec on branch:"; git log --oneline -- spec/requests/dashboard_getting_started_spec.rb | head
echo "== restored count sidebar_search:"; grep -c 'dashboard_sidebar_search_spec' /tmp/gp9486/cls_restored.txt
echo "== branch spec/requests dashboard files:"; git ls-tree -r --name-only HEAD -- spec/requests | grep -i -E 'search|navigation|dashboard' | head -20
echo "== main:"; git ls-tree -r --name-only origin/main -- spec/requests | grep -i -E 'search|navigation|dashboard' | head -20
