cd /tmp/gp9486
echo "=== branch getting_started: describes/examples"
git show HEAD:spec/requests/dashboard_getting_started_spec.rb | grep -n -E '^\s*(RSpec\.)?(describe|context|it|feature|scenario) ' | head -40
echo "=== main sidebar_search: Getting started section tail"
git show origin/main:spec/requests/dashboard_sidebar_search_spec.rb | sed -n '285,300p'
echo "=== count examples in getting started on main"
git show origin/main:spec/requests/dashboard_sidebar_search_spec.rb | sed -n '290,596p' | grep -c -E '^\s*it '
