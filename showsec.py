import json
b = json.load(open('/tmp/b6.json'))['body']
i = b.index('### Keep the mobile changes')
print(b[i:i+1200])
