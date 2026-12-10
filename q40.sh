cd /Users/gumclaw/repos/gumroad
ls .github/ 
echo "=== template:"
find .github -maxdepth 1 -iname '*pull*' -o -maxdepth 1 -iname '*PULL*' | head
