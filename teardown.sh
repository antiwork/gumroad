git -C /tmp/gp9486 worktree remove --force /tmp/gp9486main 2>&1 | tail -3
git -C /tmp/gp9486 worktree remove --force /tmp/gp9486pre 2>&1 | tail -3
rm -rf /tmp/gp9486/media
git -C /tmp/gp9486 worktree list
ls -d /tmp/gp9486main /tmp/gp9486pre /tmp/gp9486/media 2>&1
