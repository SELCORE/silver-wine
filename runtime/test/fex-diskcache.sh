#!/bin/bash
# fex's disk cache (FEX_DISKCACHE=1) on linux arm64: what it saves, and what a damaged file does.
# same FEXCore as on the mac, but linux files and no wine, so the times are only good for comparing.
# usage: fex-diskcache.sh <FEX binary> <x86_64 root with python3> [runs]
set -u
FEX="$1"; export FEX_ROOTFS="$2"; runs="${3:-5}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export FEX_SILENTLOG=1 HOME="$T" PYTHONHASHSEED=0 PYTHONDONTWRITEBYTECODE=1
py="$FEX_ROOTFS/usr/local/bin/python3"; [ -e "$py" ] || py="$FEX_ROOTFS/usr/bin/python3"
# a start that touches much code once, like a game's first minute
cat > "$T/w.py" <<'P'
import sys, json, hashlib, zlib, bz2, lzma, re, decimal, random, ast, sqlite3, struct, datetime, unicodedata, glob, os
random.seed(1); h = hashlib.sha256()
for f in sorted(glob.glob(os.path.dirname(os.__file__) + "/*.py"))[:60]:
    s = open(f, encoding="utf-8", errors="replace").read()
    h.update(ast.dump(ast.parse(s)).encode()); h.update(unicodedata.normalize("NFKD", s).encode("utf-8", "replace"))
d = bytes(random.randrange(256) & 0x3f for _ in range(40000))
for m in (zlib, bz2, lzma): h.update(m.decompress(m.compress(d)))
for n in ("md5", "sha1", "sha3_256", "blake2b", "sha512"): h.update(hashlib.new(n, d).digest())
c = sqlite3.connect(":memory:"); c.execute("create table t(a integer primary key, b text, c real)")
c.executemany("insert into t values(?,?,?)", ((i, str(random.random()), random.random()) for i in range(3000)))
for q in ("select count(*), sum(c), max(b) from t where a % 3 = 1", "select a % 7, avg(c) from t group by 1 order by 2", "select x.a from t x join t y on x.a = y.a + 1 where x.c > y.c order by x.b limit 50"): h.update(repr(c.execute(q).fetchall()).encode())
decimal.getcontext().prec = 200; h.update(str(decimal.Decimal(2).sqrt().exp().ln()).encode())
h.update(json.dumps(json.loads(json.dumps([[random.random(), str(i), None] for i in range(2000)]))).encode())
h.update(struct.pack("<4d", *(random.gauss(0, 1) for _ in range(4)))); h.update(re.sub(r"(\w+)-(\d+)", r"\2:\1", "ab-12 cd-34 " * 500).encode())
print(h.hexdigest())
P
one() { # <cache dir or off> -> "<wall ms> <cpu ms>", output in $T/out
  local c="$1" t
  if [ "$c" = off ]; then unset FEX_DISKCACHE FEX_DISKCACHEPATH; else export FEX_DISKCACHE=1 FEX_DISKCACHEPATH="$c/"; fi
  t="$( { TIMEFORMAT='%R %U %S'; time timeout 120 "$FEX" "$py" "$T/w.py" > "$T/out" 2> "$T/err"; echo "$?" > "$T/rc"; } 2>&1 | tail -n 1)"
  echo "$t" | awk '{printf "%d %d\n", $1*1000, ($2+$3)*1000}'
}
mid() { sort -n | awk '{a[NR]=$0} END{print a[int((NR+1)/2)]}'; }
case_() { # <name> <off|new|kept>
  local i r; : > "$T/wall"; : > "$T/cpu"
  for i in $(seq "$runs"); do
    case "$2" in off) r="$(one off)";; new) rm -rf "$T/c.$i"; mkdir "$T/c.$i"; r="$(one "$T/c.$i")";; kept) r="$(one "$T/c.$i")";; esac
    [ "$(cat "$T/rc") $(cat "$T/out")" = "0 $want" ] || { echo "WRONG: $1, run $i: rc $(cat "$T/rc") $(head -c 200 "$T/out") $(tail -n 2 "$T/err")"; bad=1; }
    echo "$r" | cut -d' ' -f1 >> "$T/wall"; echo "$r" | cut -d' ' -f2 >> "$T/cpu"
  done
  echo "$1: wall $(mid < "$T/wall") ms, cpu $(mid < "$T/cpu") ms"
}
bad=0; one off > /dev/null; one off > /dev/null; want="$(cat "$T/out")"
[ -n "$want" ] || { echo "the program does not run under FEX: rc $(cat "$T/rc") $(tail -n 3 "$T/err")"; exit 2; }
case_ "no cache" off; case_ "cache, first start" new; case_ "cache, next starts" kept; case_ "no cache again" off
du -sh "$T/c.1" | cut -f1 | sed 's/^/size of one cache: /'
# what a power cut leaves: the index is there, parts of the code are zero or something else
for kind in zero noise cut; do
  for i in $(seq "$runs"); do
    rm -rf "$T/d"; cp -r "$T/c.1" "$T/d"
    python3 - "$T/d" "$kind" "$i" <<'P'
import glob, random, sys, os
random.seed(int(sys.argv[3]))
for f in glob.glob(sys.argv[1] + "/**/*.foz", recursive=True):
    if f.endswith("_idx.foz"): continue
    n = os.path.getsize(f)
    with open(f, "r+b") as o:
        if sys.argv[2] == "cut": o.truncate(n * 2 // 3 & ~4095); o.truncate(n); continue
        for p in random.sample(range(1, n // 4096), n // 4096 // 20 + 1):
            o.seek(p * 4096); o.write(bytes(4096) if sys.argv[2] == "zero" else random.randbytes(4096))
P
    one "$T/d" > /dev/null
    [ "$(cat "$T/rc") $(cat "$T/out")" = "0 $want" ] && echo ok || echo "wrong (rc $(cat "$T/rc"))"
  done | sort | uniq -c | sed "s/^ */damaged files, $kind: /" | tee "$T/dam"
  grep -q wrong "$T/dam" && bad=1
done
exit "$bad"
