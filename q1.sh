cd /tmp/gp9486
git diff origin/main...HEAD --stat -- spec/requests/dashboard_sidebar_search_spec.rb spec/requests/dashboard_getting_started_spec.rb
echo "--- main sidebar_search lines: $(git show origin/main:spec/requests/dashboard_sidebar_search_spec.rb | wc -l)"
echo "--- branch sidebar_search exists? $(git cat-file -e HEAD:spec/requests/dashboard_sidebar_search_spec.rb 2>&1 && echo yes || echo NO)"
echo "--- branch getting_started lines: $(git show HEAD:spec/requests/dashboard_getting_started_spec.rb | wc -l)"
echo "--- main getting_started exists? $(git cat-file -e origin/main:spec/requests/dashboard_getting_started_spec.rb 2>&1 && echo yes || echo NO)"
git log --oneline -3 origin/main -- spec/requests/dashboard_sidebar_search_spec.rb
echo "=== main: Getting started block?"
git show origin/main:spec/requests/dashboard_sidebar_search_spec.rb | grep -n 'Getting started on Home' | head
