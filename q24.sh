ps -eo pid,pgid,command | grep -E 'puma|vite|sidekiq|anycable' | grep -v grep | head -20
echo "=== ports:"
lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | grep -E ':(3001|3002|3038|3039|8081)' | head
