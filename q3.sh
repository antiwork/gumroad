cd /tmp/gp9486
git show HEAD:spec/requests/dashboard_getting_started_spec.rb | sed -n '1,40p'
echo "== SetupGuide/GettingStarted files on branch:"; git ls-files | grep -i -E 'setup_guide|GettingStarted' 
echo "== on main:"; git ls-tree -r --name-only origin/main | grep -i -E 'setup_guide|GettingStarted'
