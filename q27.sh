cd /tmp/gp9486
git show origin/main:spec/requests/dashboard_sidebar_search_spec.rb > /tmp/gp9486/main_sbs.rb
sed -n '1,60p' /tmp/gp9486/main_sbs.rb
echo "=== lines 280-360:"
sed -n '280,360p' /tmp/gp9486/main_sbs.rb
