b = open('/tmp/pr9486body6.md').read()
i = b.index('### Keep the mobile changes')
print(b[i:i+1100])
