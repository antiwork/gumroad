#!/bin/bash
cd /Users/gumclaw/repos/gumroad
gh pr checks 9486 > /tmp/checks9486.txt 2>&1
awk '{print $2}' /tmp/checks9486.txt | sort | uniq -c
echo ---
grep -v -E "SUCCESS|SKIPPED|pass|pending" /tmp/checks9486.txt | head
