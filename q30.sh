cd /tmp/gp9486
echo "== 9b5e14a29c:"; git log -1 --format='%h %an %s' 9b5e14a29c
echo "== files in 9b5e14a29c touching getting_started:"; git show --name-status --format= 9b5e14a29c | grep -iE 'getting_started|sidebar_search'
echo "== ancestor of main?"; git merge-base --is-ancestor 9b5e14a29c origin/main && echo YES || echo NO
echo "== ancestor of HEAD?"; git merge-base --is-ancestor 9b5e14a29c HEAD && echo YES || echo NO
echo "== branch contains:"; git branch -a --contains 9b5e14a29c | head