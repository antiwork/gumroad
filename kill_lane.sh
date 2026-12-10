#!/bin/bash
set -u
kill -TERM -17004 2>/dev/null
sleep 5
ps -o pid,command -g 17004 2>/dev/null | head
echo "--- port 3001:"
lsof -nP -iTCP:3001 -sTCP:LISTEN 2>/dev/null | head -3
echo "--- port 8081:"
lsof -nP -iTCP:8081 -sTCP:LISTEN 2>/dev/null | head -3
