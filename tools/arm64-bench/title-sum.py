# title-sum.py <results folder> [run ...]: one block per run of title-series.sh
import glob, os, re, sys, time
R = sys.argv[1]
names = sys.argv[2:] or sorted((d for d in os.listdir(R) if os.path.exists(f'{R}/{d}/t0')), key=lambda d: os.path.getmtime(f'{R}/{d}/t0'))
def sec(t):
    s = 0.0
    for x in t.split(':'): s = s * 60 + float(x)
    return s
for n in names:
    d = f'{R}/{n}/'
    rd = lambda f: open(d + f, errors='replace').read().strip() if os.path.exists(d + f) else ''
    t0 = int(rd('t0')); print('=====', n, rd('env.txt'), '|', rd('wine.txt'), '|', rd('gone.txt') or 'ran to the end')
    S = [l.split() for l in rd('samples.txt').splitlines()]
    cpu = {int(x[0]): sec(next(y for y in x if y.startswith('cpu=')).split('=')[1]) for x in S}
    if 60 in cpu: print('  game cpu seconds: %.0f up to +60 s' % cpu[60], end='')
    if 180 in cpu: print(', %.0f up to +180 s, average %.0f%% from +60 to +180 s' % (cpu[180], (cpu[180] - cpu[60]) / 1.2), end='')
    print('\n  memory at the end: %s MB' % (S[-1][2] if S else '?'))
    by = {}   # the Metal HUD log: frame number, ..., then pairs of frame interval and gpu time
    for f in glob.glob(d + 'launcher-*.log'):
        for l in open(f, errors='replace'):
            m = re.match(r'(\S+) (\d+):(\d+):([\d.]+) .*?\[(\d+):.*?metal-HUD: (.*)', l)
            if not m: continue
            try: v = [float(x) for x in m.group(6).split(',')]
            except ValueError: continue
            t = time.mktime(time.strptime(m.group(1), '%Y-%m-%d')) + int(m.group(2)) * 3600 + int(m.group(3)) * 60 + float(m.group(4)) - t0
            if 60 <= t <= 180: by.setdefault(m.group(5), []).append((v[3::2], v[4::2]))
    for rows in by.values():
        iv = sorted(i for r in rows for i in r[0] if i > 0); g = [i for r in rows for i in r[1]]
        if len(iv) > 200: print('  %d frames, fps %.1f, p99 %.1f ms, worst %.0f ms, gpu %.2f ms' % (len(iv), 1000 * len(iv) / sum(iv), iv[int(len(iv) * .99)], iv[-1], sum(g) / max(1, len(g))))
    for f in ('proc-60.txt', 'proc-180.txt'): print('  %s: %s' % (f[:-4], rd(f).replace('\n', ', ') or 'none'))
    print('\n'.join('    ' + l for l in rd('threads.txt').splitlines()[:12]))
