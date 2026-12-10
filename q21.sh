cd /Users/gumclaw/repos/gumroad
gh run list --commit bcf4080d002e155f1800eff6c5020c56b20d1e77 --limit 20 --json databaseId,workflowName,conclusion > /tmp/gp9486/runs.json
python3 -c "
import json
rs=json.load(open('/tmp/gp9486/runs.json'))
for r in rs: print(r['databaseId'], r['workflowName'], r['conclusion'])
"
