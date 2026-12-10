cd /tmp/gp9486
echo "== branch grep setup_guide:"; git grep -ln 'setup_guide' HEAD -- app spec test | head -20
echo "== main grep setup_guide:"; git grep -ln 'setup_guide' origin/main -- app spec test | head -20
echo "== branch DashboardPage has guide?"; git grep -n 'Welcome aboard\|Getting started' HEAD -- app/javascript/components/DashboardPage.tsx app/presenters/creator_home_presenter.rb | head
