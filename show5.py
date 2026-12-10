for i, l in enumerate(open('/tmp/pr9486body5.md'), 1):
    if 'phone' in l or 'assets' in l:
        print(i, l[:200].rstrip())
