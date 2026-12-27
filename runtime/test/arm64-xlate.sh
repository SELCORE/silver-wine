#!/bin/bash
# arm64-xlate.sh <wine dir> <crossarchitecture dir>: compares the two x64 translators an arm64 package can load, FEX and
# Apple's CrossArchitecture, on the same package, with arm64-xlate.c. No game, no window.
# <wine dir>               an unpacked silver-wine-arm64 package (bin/wine). It is copied, never changed.
# <crossarchitecture dir>  Apple's files from Game Porting Toolkit 4.0 beta 4 or newer: external/CrossArchitecture.framework,
#                          wine/aarch64-unix/libcrossarchitecture.so, wine/aarch64-windows/libcrossarchitecture.dll. They are
#                          Apple's, under Apple's licence, and are not part of this repo or of any package built from it.
#   LLVM_MINGW     llvm-mingw root; without it the compiler must be on PATH
#   XLATE_OUT      work folder, new or empty (default: a new one under $TMPDIR). Kept for the logs
#   XLATE_REPS     runs of every check per translator (default 5)
#   XLATE_ROUNDS   speed rounds, each fex apple apple fex (default 3)
#   XLATE_LIMIT    s before a check counts as hung (default 60)
#   XLATE_MS       ms per speed sample (default 40)
#   XLATE_CONTROL=1  leaves the second prefix on FEX too: every check must agree and every ratio must be near 1.00.
#                  Needs no <crossarchitecture dir>
#   XLATE_ONLY     regular expression over the check names; "speed" is one of them
#   XLATE_PRECHECK command run before every Wine start; non-zero stops with exit 9
# Exit: 0 every check passed under both; 1 a check failed under either (the table says which); 2 usage or setup;
#       3 the process did not run under the translator it was meant to; 9 stopped by XLATE_PRECHECK; 130 by a signal.
# How the switch works: Wine's ntdll loads the DLL named by HKLM\Software\Microsoft\Wow64\amd64 (default value), which is
# xtajit64.dll (FEX) unless changed. The DLL has to be in the prefix's system32 too, and the .so has to stay beside its
# framework, so it is a link. 32-bit programs keep FEX. Both prefixes are copies of one, and every batch starts with
# "who", which looks at the DLL that is loaded: without that proof a wrong setup would compare FEX with FEX.
# To run the whole gate under Apple's: arm64-gate.sh <XLATE_OUT>/wine with GATE_PREFIX_CMD=<XLATE_OUT>/to-apple.sh.
set -u
CONTROL=${XLATE_CONTROL:-0}
[ $# = 2 ] || { [ $# = 1 ] && [ "$CONTROL" = 1 ]; } || { sed -n 2,3p "$0" >&2; exit 2; }
W=$(cd "$1" && pwd) || exit 2
A=""; [ "$CONTROL" = 1 ] || A=$(cd "$2" && pwd) || exit 2
HERE=$(cd "$(dirname "$0")" && pwd)
for f in "$W/bin/wine" "$W/bin/wineserver" "$W/lib/wine/aarch64-windows/ntdll.dll" "$W/lib/wine/aarch64-unix/ntdll.so" \
         ${A:+"$A/wine/aarch64-windows/libcrossarchitecture.dll" "$A/wine/aarch64-unix/libcrossarchitecture.so"} \
         ${A:+"$A/external/CrossArchitecture.framework"}; do
  [ -e "$f" ] || { echo "xlate: missing $f" >&2; exit 2; }; done
if [ -n "${XLATE_OUT:-}" ]; then
  mkdir -p "$XLATE_OUT" && OUT=$(cd "$XLATE_OUT" && pwd) || exit 2
  [ -z "$(ls -A "$OUT")" ] || { echo "xlate: XLATE_OUT is not empty: $OUT" >&2; exit 2; }
else OUT=$(mktemp -d "${TMPDIR:-/tmp}/arm64-xlate.XXXXXX") || exit 2; fi
mkdir -p "$OUT/x" "$OUT/home" "$OUT/log" || exit 2
REPS=${XLATE_REPS:-5}; ROUNDS=${XLATE_ROUNDS:-3}; MS=${XLATE_MS:-40}; fails=0
note() { printf '%s\n' "$*"; }
clone() { cp -cR "$1" "$2" 2>/dev/null || { rm -rf "$2"; cp -R "$1" "$2"; }; }   # $2 is always below $OUT
server() { env HOME="$OUT/home" WINEPREFIX="$OUT/$1" "$OUT/wine/bin/wineserver" "$2" 2>/dev/null; }
cleanup() { [ ! -x "$OUT/wine/bin/wineserver" ] || for p in fex apple; do [ ! -d "$OUT/$p" ] || server $p -k; done; }
trap cleanup EXIT; trap 'note "xlate: stopped by a signal"; exit 130' INT TERM

# ---- one Wine run in prefix <fex|apple>: the program's output, then "rc <n>" or "HANG" ----
run() { # <prefix> <limit s> <program> [args]
  local p=$1 lim=$2 pid t=0 r o; shift 2
  [ -z "${XLATE_PRECHECK:-}" ] || $XLATE_PRECHECK >/dev/null 2>&1 </dev/null || { echo STOPPED; return; }
  o=$(mktemp "$OUT/log/run.XXXXXX")
  ( cd "$OUT/x" && exec env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" HOME="$OUT/home" WINEPREFIX="$OUT/$p" \
      WINEMSYNC=1 WINEDEBUG=-all WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe,winedbg.exe=d' ${XLATE_ENV:-} \
      "$OUT/wine/bin/wine" "$@" ) </dev/null >"$o" 2>&1 &
  pid=$!
  while kill -0 $pid 2>/dev/null && [ $t -lt $((lim * 10)) ]; do sleep 0.1; t=$((t + 1)); done
  if kill -0 $pid 2>/dev/null; then server "$p" -k; sleep 0.5; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null; r=HANG
  else wait $pid; r="rc $?"; fi
  tr -d '\r' <"$o"; echo "$r"; rm -f "$o"; server "$p" -k; true
}
stopped() { case $1 in *STOPPED) note "xlate: XLATE_PRECHECK said stop"; exit 9;; esac; }
# the translator a process of this prefix really runs under
who() { local want=xtajit64.dll o; [ "$1" = apple ] && [ "$CONTROL" != 1 ] && want=libcrossarchitecture.dll
  o=$(run "$1" 60 arm64-xlate.exe who); stopped "$o"
  printf '%s\n' "$o" | grep -qx "translator $want" && [ "$(printf '%s\n' "$o" | tail -1)" = "rc 0" ] && return
  note "xlate: prefix $1 does not run under $want:"; printf '%s\n' "$o" | tail -20; exit 3; }

# ---- the package copy with Apple's files, the test, the two prefixes ----
clone "$W" "$OUT/wine" || exit 2
L=$(cd "$OUT/wine/lib/wine" && pwd -P)
case $L/ in "$(cd "$OUT" && pwd -P)"/*) ;; *) echo "xlate: the copy's lib/wine points outside of it: $L" >&2; exit 2;; esac
if [ "$CONTROL" != 1 ]; then
  clone "$A" "$OUT/crossarch" || exit 2
  cp "$OUT/crossarch/wine/aarch64-windows/libcrossarchitecture.dll" "$L/aarch64-windows/" &&
    ln -s "$OUT/crossarch/wine/aarch64-unix/libcrossarchitecture.so" "$L/aarch64-unix/libcrossarchitecture.so" || exit 2
fi
CC=${LLVM_MINGW:+$LLVM_MINGW/bin/}x86_64-w64-mingw32-clang
"$CC" -O2 -Wall -Wextra -o "$OUT/x/arm64-xlate.exe" "$HERE/arm64-xlate.c" -lntdll 2>"$OUT/log/build.txt" || { cat "$OUT/log/build.txt" >&2; exit 2; }

# to-apple.sh <prefix>: also what GATE_PREFIX_CMD wants
cat >"$OUT/to-apple.sh" <<EOF
#!/bin/bash
# switches a prefix of this folder's Wine copy to Apple's translator
cp "$OUT/crossarch/wine/aarch64-windows/libcrossarchitecture.dll" "\$1/drive_c/windows/system32/" || exit 1
run() { env -i PATH=/usr/bin:/bin HOME="$OUT/home" WINEPREFIX="\$1" WINEDEBUG=-all WINEDLLOVERRIDES='mscoree,mshtml=' "\${@:2}" </dev/null; }
run "\$1" "$OUT/wine/bin/wine" reg add 'HKLM\\Software\\Microsoft\\Wow64\\amd64' /ve /t REG_SZ /d libcrossarchitecture.dll /f >/dev/null || exit 1
run "\$1" "$OUT/wine/bin/wineserver" -w
EOF
chmod +x "$OUT/to-apple.sh"
[ -z "${XLATE_PRECHECK:-}" ] || $XLATE_PRECHECK >/dev/null 2>&1 </dev/null || stopped STOPPED
( cd "$OUT/x" && env -i PATH=/usr/bin:/bin HOME="$OUT/home" WINEPREFIX="$OUT/fex" WINEDEBUG=-all WINEDLLOVERRIDES='mscoree,mshtml=' \
    "$OUT/wine/bin/wine" wineboot -i </dev/null >"$OUT/log/wineboot.txt" 2>&1 ); server fex -w
[ -s "$OUT/fex/drive_c/windows/system32/kernel32.dll" ] || { note "xlate: wineboot made no prefix (log/wineboot.txt)"; exit 2; }
clone "$OUT/fex" "$OUT/apple"
[ "$CONTROL" = 1 ] || "$OUT/to-apple.sh" "$OUT/apple" || { note "xlate: the registry switch failed"; exit 2; }
[ "$CONTROL" != 1 ] || note "== CONTROL: both sides are FEX"
note "== translators on $W"; who fex; who apple
for p in fex apple; do note "$p: $(run $p 60 arm64-xlate.exe cpu | grep '^cpu')"; done

# ---- checks: a pass is "ok" and exit 0 inside the limit ----
want() { [ -z "${XLATE_ONLY:-}" ] || [[ $1 =~ $XLATE_ONLY ]]; }
ran=0
for c in unwind resume smc smcprot dualmap reuse newcode datamap suspend churn exit order split math; do
  want $c || continue; ran=$((ran + 1)); line=$(printf '%-9s' $c)
  for p in fex apple; do
    ok=0; why=""
    for ((i = 0; i < REPS; i++)); do
      o=$(run $p ${XLATE_LIMIT:-60} arm64-xlate.exe $c); stopped "$o"
      if [ "$(printf '%s\n' "$o" | tail -1)" = "rc 0" ] && printf '%s\n' "$o" | grep -qx ok; then ok=$((ok + 1))
      else printf '%s\n' "$o" >"$OUT/log/$c-$p-$i.txt"; why=$(printf '%s\n' "$o" | grep FAIL | head -1); why=${why:-$(printf '%s\n' "$o" | tail -1)}; fi
    done
    [ $ok = "$REPS" ] || fails=$((fails + 1))
    line="$line  $p $ok/$REPS${why:+ ($why)}"
  done
  note "$line"
done

# ---- speed: fex apple apple fex, so a drift of the machine hits both alike ----
if want speed; then
  ran=$((ran + 1))
  for ((r = 0; r < ROUNDS; r++)); do for p in fex apple apple fex; do
    o=$(run $p 120 arm64-xlate.exe speed "$MS"); stopped "$o"
    [ "$(printf '%s\n' "$o" | tail -1)" = "rc 0" ] || { note "speed: a $p run failed: $(printf '%s\n' "$o" | tail -1)"; fails=$((fails + 1)); }
    printf '%s\n' "$o" | sed -n "s/^speed /$p /p" >>"$OUT/log/speed.txt"
  done; done
  who fex; who apple
  # the median of the runs' medians, the spread of each side, and apple/fex. A ratio inside the spreads is no difference
  note "$(printf '%-11s %11s %6s %11s %6s %10s' name fex +-% apple +-% apple/fex)"
  awk '$3 != "none" { k = $1 " " $2; v[k, ++n[k]] = $3; u[$2] = $5; if (!($2 in s)) { s[$2] = 1; o[++m] = $2 } }
    function mid(k,   i, j, t) { for (i = 1; i <= n[k]; i++) for (j = i + 1; j <= n[k]; j++) if (v[k, j] < v[k, i]) { t = v[k, i]; v[k, i] = v[k, j]; v[k, j] = t }
      return n[k] % 2 ? v[k, (n[k] + 1) / 2] : (v[k, n[k] / 2] + v[k, n[k] / 2 + 1]) / 2 }
    function spread(k, x) { return (v[k, n[k]] - v[k, 1]) / x * 50 }
    END { for (i = 1; i <= m; i++) { f = "fex " o[i]; a = "apple " o[i]
      if (!n[f] || !n[a]) { printf "%-11s only on %s\n", o[i], n[f] ? "fex" : "apple"; continue }
      x = mid(f); y = mid(a); printf "%-11s %11.2f %6.1f %11.2f %6.1f %10.2f  %s\n", o[i], x, spread(f, x), y, spread(a, y), y / x, u[o[i]] } }' "$OUT/log/speed.txt"
fi
[ $ran -gt 0 ] || { note "xlate: nothing matched XLATE_ONLY=$XLATE_ONLY"; exit 2; }
note "failed: $fails (logs in $OUT/log)"
[ $fails = 0 ]
