cd /tmp/gp9486
git log --format='%h A:%an C:%cn %s' $(git merge-base origin/main HEAD)..HEAD
