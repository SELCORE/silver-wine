#!/usr/bin/env python3
"""Silver Wine test: adds one log line (WARN "silver-trace <file> <method>") at the entry of every COM
method (a definition that follows STDMETHODCALLTYPE) in the DXMT source files given, to see which
Direct3D 11 and DXGI calls a game makes before it stops. For a throwaway build only: it edits the
files in place, so work on a copy of the DXMT tree.
  usage: dxmt-trace.py file.cpp ..."""
import re, sys, os
pat = re.compile(r'(STDMETHODCALLTYPE\s*\n?\s*)(\w+)\s*\(((?:[^()]|\([^()]*\))*)\)\s*((?:const\s*)?(?:override|final)?\s*)\{', re.S)
skip = {'AddRef', 'Release', 'QueryInterface', 'GetPrivateData', 'SetPrivateData', 'SetPrivateDataInterface'}
for path in sys.argv[1:]:
    s = open(path, encoding='utf-8').read()
    tag = os.path.basename(path)
    n = 0
    def add(m):
        global n
        if m.group(2) in skip: return m.group(0)
        n += 1
        return m.group(0) + ' WARN("silver-trace %s %s"); ' % (tag, m.group(2))
    s2 = pat.sub(add, s)
    open(path, 'w', encoding='utf-8').write(s2)
    print(path, n)
