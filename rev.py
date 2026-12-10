import json
d = json.load(open('/tmp/thread9486.json'))
for r in d['reviews']:
    print(json.dumps({k: r.get(k) for k in ('author', 'state', 'submittedAt', 'body')})[:700])
