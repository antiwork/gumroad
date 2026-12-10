cd /tmp/gp9486
echo "== search all refs for example text:"
git grep -l 'does not ask for a first product again after it is deleted' $(git rev-list --all --max-count=400) 2>/dev/null | head -5
echo "== simpler: which commits contain it:"
git log --all --oneline -S'does not ask for a first product again after it is deleted' -- spec/requests | head -5
echo "== and the sidebar_search file history:"
git log --all --oneline -3 -- spec/requests/dashboard_sidebar_search_spec.rb
