cd /tmp/gp9486
git show HEAD:spec/requests/dashboard_getting_started_spec.rb | grep -o 'it "[^"]*"' | sort > /tmp/gp9486/a.txt
grep -o 'it "[^"]*"' /tmp/gp9486/block.rb | sort > /tmp/gp9486/b.txt
echo same:; comm -12 /tmp/gp9486/a.txt /tmp/gp9486/b.txt
