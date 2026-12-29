#!/bin/bash
# arm64-d3dmetal.sh <wine dir> <gptk lib dir>: can the arm64 D3DMetal of GPTK 4.0 beta 4 draw d3d12 in this package, and how
# fast next to vkd3d-proton? Off screen, no window, no game. Both sides run arm64-passbench.cpp from their own copy.
# <wine dir>      an unpacked silver-wine-arm64 package. It is copied, never changed.
# <gptk lib dir>  redist/lib of the GPTK (external/D3DMetal.framework, wine/aarch64-*). Apple's files, under Apple's
#                 licence, not part of this repo or of a package built from it.
#   PASSBENCH    a built passbench.exe (see arm64-passbench.cpp)
#   OUT          work folder, new or empty (default: a new one under $TMPDIR), kept for the logs
#   CASES        passbench cases (default: all), ROUNDS: how often each side runs, in turns (default 3)
#   LIMIT        s before a run counts as hung (default 120)
#   PRECHECK     command run before every Wine start; non-zero stops with exit 9
# Exit: 0 every run of both sides drew what it should; 1 a run failed (the table says which); 2 usage or setup;
#       3 a side did not load the d3d12 it was meant to; 9 stopped by PRECHECK; 130 by a signal.
set -u
[ $# = 2 ] || { sed -n 2,3p "$0" >&2; exit 2; }
W=$(cd "$1" && pwd) && G=$(cd "$2" && pwd) || exit 2
NAMES="d3d10 d3d11 d3d12 d3d12core dxgi"
for f in "$W/bin/wine" "$W/lib/wine/aarch64-windows/d3d12.dll" "$G/external/D3DMetal.framework" "$G/external/libd3dshared.dylib" \
         "$G/wine/aarch64-windows/d3d12.dll" "${PASSBENCH:-PASSBENCH is not set}"; do [ -e "$f" ] || { echo "d3dmetal: missing $f" >&2; exit 2; }; done
if [ -n "${OUT:-}" ]; then
  mkdir -p "$OUT" && OUT=$(cd "$OUT" && pwd) || exit 2
  [ -z "$(ls -A "$OUT")" ] || { echo "d3dmetal: OUT is not empty: $OUT" >&2; exit 2; }
else OUT=$(mktemp -d "${TMPDIR:-/tmp}/arm64-d3dmetal.XXXXXX") || exit 2; fi
mkdir -p "$OUT/home" "$OUT/log" "$OUT/cache"; cp "$PASSBENCH" "$OUT/passbench.exe" || exit 2
clone() { cp -cRp "$1" "$2" 2>/dev/null || { rm -rf "$2"; cp -Rp "$1" "$2"; }; }   # $2 is always below $OUT
# HOME is a folder of its own, so Metal's and the driver's caches of the real user are not touched
wenv() { local s=$1; shift; env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" HOME="$OUT/home" WINEPREFIX="$OUT/$s/prefix" WINEMSYNC=1 \
  WINEDEBUG="${DBG:--all}" WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe,winedbg.exe=d' MESA_SHADER_CACHE_DIR="$OUT/cache/$s" \
  DYLD_FALLBACK_LIBRARY_PATH="$OUT/$s/wine/lib:$OUT/$s/wine/lib/external:/usr/lib" DYLD_FALLBACK_FRAMEWORK_PATH="$OUT/$s/wine/lib/external" "$@"; }
server() { wenv "$1" "$OUT/$1/wine/bin/wineserver" "$2" 2>/dev/null; }
cleanup() { local s; for s in vkd3d d3dmetal; do [ ! -d "$OUT/$s/prefix" ] || server $s -k; done; }
trap cleanup EXIT; trap 'echo "d3dmetal: stopped by a signal"; exit 130' INT TERM
precheck() { [ -z "${PRECHECK:-}" ] || $PRECHECK >/dev/null 2>&1 </dev/null || { echo "d3dmetal: PRECHECK said stop"; exit 9; }; }
run() { # <side> <log> <program> [args]: rc, 124 when it hung
  local s=$1 log=$2 pid t=0; shift 2; precheck
  ( cd "$OUT" && wenv "$s" "$OUT/$s/wine/bin/wine" "$@" ) </dev/null >"$log" 2>&1 & pid=$!
  while kill -0 $pid 2>/dev/null; do
    if [ $t -ge $((${LIMIT:-120} * 5)) ]; then server "$s" -k; sleep 1; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null; return 124; fi
    sleep 0.2; t=$((t + 1)); done
  wait $pid; }

for s in vkd3d d3dmetal; do
  mkdir -p "$OUT/$s"; clone "$W" "$OUT/$s/wine" || exit 2
  L=$OUT/$s/wine/lib
  if [ $s = d3dmetal ]; then
    clone "$G/external/D3DMetal.framework" "$L/external/D3DMetal.framework" && cp "$G/external/libd3dshared.dylib" "$L/external/" || exit 2
    # Mach9's compatdb loads these from the tree of its graphics choice (dxgi/dxmt), which has a d3d12.dll of its own
    for d in "$L/wine" "$L"/wine/dxgi/*; do
      [ -d "$d/aarch64-windows" ] || continue
      mkdir -p "$d/aarch64-unix"
      for n in $NAMES; do
        rm -f "$d/aarch64-windows/$n.dll" "$d/aarch64-unix/$n.so"
        cp "$G/wine/aarch64-windows/$n.dll" "$d/aarch64-windows/" && ln -s "$L/external/libd3dshared.dylib" "$d/aarch64-unix/$n.so" || exit 2
      done
    done
  fi
  run $s "$OUT/log/$s-wineboot.txt" wineboot -i || { echo "d3dmetal: wineboot failed on $s: $(tail -3 "$OUT/log/$s-wineboot.txt")"; exit 2; }
  server $s -w
  cmp -s "$L/wine/aarch64-windows/d3d12.dll" "$OUT/$s/prefix/drive_c/windows/system32/d3d12.dll" || { echo "d3dmetal: the $s prefix has another d3d12.dll"; exit 3; }
done

# proof: which files of the mac side a run really has open. One run each, looked at from outside while it draws. Wine loads
# the Vulkan driver on the d3dmetal side too, so there only D3DMetal counts
echo "== who draws"
for s in vkd3d d3dmetal; do
  case $s in vkd3d) want=libvulkan_kosmickrisp;; *) want=D3DMetal;; esac
  precheck; ( cd "$OUT" && wenv $s "$OUT/$s/wine/bin/wine" passbench.exe ${CASES:-all} 1024 1024 400 ) </dev/null >"$OUT/log/$s-who.txt" 2>&1 & pid=$!
  seen=""; for i in $(seq 100); do
    kill -0 $pid 2>/dev/null || break
    seen=$(for p in $(pgrep -f passbench.exe); do lsof -p "$p" -Fn 2>/dev/null; done | grep -o -E "^n$OUT/$s/.*(D3DMetal|libvulkan_kosmickrisp\.dylib)$" | sort -u)
    case "$seen" in *$want*) break;; esac; sleep 0.2; done
  server $s -k; wait $pid 2>/dev/null
  echo "$s: ${seen:-nothing seen}"
  case "$s $seen" in "vkd3d "*D3DMetal*) exit 3;; *$want*) ;; *) tail -5 "$OUT/log/$s-who.txt"; exit 3;; esac
done

echo "== passes"; bad=0
for ((i = 1; i <= ${ROUNDS:-3}; i++)); do
  for s in vkd3d d3dmetal d3dmetal vkd3d; do
    f=$OUT/log/$s-$i-$RANDOM.txt; run $s "$f" passbench.exe ${CASES:-all}; rc=$?
    grep '^RESULT' "$f" | sed "s/^RESULT/$s/" >>"$OUT/results.txt"
    [ $rc = 0 ] || { bad=1; echo "$s run $i: rc $rc, $(grep -c BLACK "$f") black: $(grep -E 'FAILED|BLACK' "$f" | head -2 | tr '\n' ' ')"; }
  done
done
awk '$3 + 0 > 0 { k = $1 " " $2; if (!(k in m) || $3 < m[k]) m[k] = $3; if (!($2 in s)) { s[$2] = 1; o[++n] = $2 } }
  END { printf "%-24s %10s %10s %7s\n", "case (best median, ms)", "vkd3d", "d3dmetal", "ratio"
    for (i = 1; i <= n; i++) { a = m["vkd3d " o[i]]; b = m["d3dmetal " o[i]]; printf "%-24s %10s %10s %7s\n", o[i], a, b, (a > 0 && b > 0) ? sprintf("%.2f", b / a) : "-" } }' "$OUT/results.txt"
echo "logs: $OUT"; exit $bad
