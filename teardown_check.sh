echo "port 3001:"; lsof -nP -iTCP:3001 -sTCP:LISTEN 2>/dev/null | tail -2
echo "port 8081:"; lsof -nP -iTCP:8081 -sTCP:LISTEN 2>/dev/null | tail -2
echo "gp9486 procs:"; ps -eo pid,command | grep -c "[g]p9486"
echo "worktrees:"
git -C /tmp/gp9486 worktree list 2>/dev/null | grep -E "gp9486main|gp9486pre" || echo "none"
ls -d /tmp/gp9486media 2>/dev/null || echo "media gone"
