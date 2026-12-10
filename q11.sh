cd /tmp/gp9486
git show origin/main:spec/requests/dashboard_sidebar_search_spec.rb | sed -n '290,$p' > /tmp/gp9486/block.rb
echo "block lines: $(wc -l < /tmp/gp9486/block.rb)"
echo "== block its:"; grep -n 'it "' /tmp/gp9486/block.rb
echo "== branch file its:"; git show HEAD:spec/requests/dashboard_getting_started_spec.rb | grep -n 'it "'
