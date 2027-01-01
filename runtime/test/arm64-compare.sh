#!/bin/bash
# arm64-compare.sh <name>=<wine dir>[,VAR=value...] ...: the same d3d12 programs on two or more Wines in turns, one table.
# Off screen, no window, no game. The first side is the one the others are compared with.
#   COLDPIPES    a built arm64-coldpipes.exe: what new pipelines cost and do to frames (ARGS_COLD: default "200 8")
#   PASSBENCH    a built arm64-passbench.exe: drawing with pipelines that are ready (CASES: default all)
#   D3DMETAL=<gptk lib dir> among a side's variables puts Apple's d3d12 into its copy (redist/lib of the GPTK 4: external/
#                D3DMetal.framework, wine/aarch64-*). Apple's files, under Apple's licence, never part of this repo or a package
#   OUT          work folder, new or empty (default: a new one under $TMPDIR), kept for the logs
#   ROUNDS       default 2; each goes through the sides once forward and once back
#   LIMIT        s before a run counts as hung (default 120)
#   PRECHECK     command run before every Wine start; non-zero stops with exit 9
# arm64-compare.sh --place <wine dir> <gptk lib dir>: only puts them into that Wine (a copy of your own, where it stays).
# The Wine dirs are copied, never changed. HOME is a folder in OUT, so no cache of the real user is read or written.
# Exit: 0 every run drew what it should; 1 one did not (the table still comes); 2 usage or setup; 3 a side draws with the
#       other d3d12 than it was meant to; 9 stopped by PRECHECK; 130 by a signal.
set -u
die() { echo "compare: $*" >&2; exit 2; }
# $2 is always new. -H: a link given as the source is followed, or the copy would still be the original
clone() { cp -cRpH "$1" "$2" 2>/dev/null || { rm -rf "$2"; cp -RpH "$1" "$2"; }; }
place_d3dmetal() { # <wine dir> <gptk lib dir>
  local L="$1/lib" G d n up
  G="$(cd "$2" && pwd)" && [ -e "$G/external/D3DMetal.framework" ] && [ -e "$G/wine/aarch64-windows/d3d12.dll" ] || die "no D3DMetal for arm64 in $2"
  clone "$G/external/D3DMetal.framework" "$L/external/D3DMetal.framework" && cp "$G/external/libd3dshared.dylib" "$L/external/" || exit 2
  # Mach9's compatdb loads these from the tree of its graphics choice (dxgi/dxmt), which has a d3d12.dll of its own
  for d in "$L/wine" "$L"/wine/dxgi/*; do
    [ -d "$d/aarch64-windows" ] || continue
    mkdir -p "$d/aarch64-unix"
    # relative: the Wine is moved around after this
    up=../..; [ "$d" = "$L/wine" ] || up=../../../..
    for n in d3d10 d3d11 d3d12 d3d12core dxgi; do
      rm -f "$d/aarch64-windows/$n.dll" "$d/aarch64-unix/$n.so"
      cp "$G/wine/aarch64-windows/$n.dll" "$d/aarch64-windows/" && ln -s "$up/external/libd3dshared.dylib" "$d/aarch64-unix/$n.so" || exit 2
    done
  done
}
if [ "${1:-}" = --place ]; then
  [ $# = 3 ] && [ -x "$2/bin/wine" ] || die "--place <wine dir> <gptk lib dir>"
  [ ! -e "$2/lib/external/D3DMetal.framework" ] || die "$2 has a D3DMetal already"
  place_d3dmetal "$(cd "$2" && pwd)" "$3"; exit 0
fi
[ $# -ge 2 ] || { sed -n 2,4p "$0" >&2; exit 2; }
[ -n "${COLDPIPES:-}${PASSBENCH:-}" ] || die "COLDPIPES or PASSBENCH must be set"
if [ -n "${OUT:-}" ]; then
  mkdir -p "$OUT" || exit 2
  [ -z "$(ls -A "$OUT")" ] || die "OUT is not empty: $OUT"
else OUT="$(mktemp -d "${TMPDIR:-/tmp}/arm64-compare.XXXXXX")" || exit 2; fi
OUT="$(cd "$OUT" && pwd -P)" || exit 2   # as lsof names it, $TMPDIR goes through a link and ends with a slash
mkdir -p "$OUT/log"; names=()

wenv() { # <side> <command...>, with the side's own variables last
  local s="$1" v=(); shift; while IFS= read -r l; do v+=("$l"); done < "$OUT/$s/env"
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" HOME="$OUT/$s/home" WINEPREFIX="$OUT/$s/prefix" WINEMSYNC=1 \
    WINEDEBUG="${DBG:--all}" WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe,winedbg.exe=d' MESA_SHADER_CACHE_DIR="$OUT/$s/cache" \
    DYLD_FALLBACK_LIBRARY_PATH="$OUT/$s/wine/lib:$OUT/$s/wine/lib/external:/usr/lib" DYLD_FALLBACK_FRAMEWORK_PATH="$OUT/$s/wine/lib/external" ${v[@]+"${v[@]}"} "$@"
}
server() { wenv "$1" "$OUT/$1/wine/bin/wineserver" "$2" 2>/dev/null; }
cleanup() { local s; for s in ${names[@]+"${names[@]}"}; do [ ! -d "$OUT/$s/prefix" ] || server "$s" -k; done; }
trap cleanup EXIT; trap 'echo "compare: stopped by a signal"; exit 130' INT TERM
run() { # <side> <log> <program> [args]: its exit code, 124 when it hung. $draws: what it drew with
  local s="$1" log="$2" pid t=0; shift 2; draws=""
  # shellcheck disable=SC2086 # a command with arguments
  [ -z "${PRECHECK:-}" ] || $PRECHECK >/dev/null 2>&1 </dev/null || { echo "compare: PRECHECK said stop"; exit 9; }
  ( cd "$OUT" && wenv "$s" "$OUT/$s/wine/bin/wine" "$@" ) </dev/null >"$log" 2>&1 & pid=$!
  while kill -0 $pid 2>/dev/null; do
    if [ $t -ge $((${LIMIT:-120} * 5)) ]; then server "$s" -k; sleep 1; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null; return 124; fi
    # once a second, and only in the first 10 s: looking costs time, on every side the same
    [ $t -lt 50 ] && [ $((t % 5)) = 4 ] && draws="$draws $(drawn_with "$s")"
    sleep 0.2; t=$((t + 1))
  done
  wait $pid
}
drawn_with() { # the graphics libraries of this side that a program of ours has open now
  local p; command -v lsof >/dev/null || return 0
  for p in $(pgrep -f '(coldpipes|passbench)\.exe'); do lsof -p "$p" -Fn 2>/dev/null; done |
    sed -n -E "s#^n$OUT/$s/.*(D3DMetal|libvulkan_kosmickrisp)(\.dylib)?\$#\1#p" | sort -u | tr '\n' ' '
}

for x in "$@"; do
  s="${x%%=*}"; rest="${x#*=}"; w="${rest%%,*}"
  case "$s" in ''|*[!a-z0-9-]*) die "a side's name is lowercase letters, digits and -: $s";; esac
  [ -x "$w/bin/wine" ] || die "no Wine in $w ($s)"; [ ! -e "$OUT/$s" ] || die "two sides are called $s"
  mkdir -p "$OUT/$s/home" "$OUT/$s/cache"; clone "$w" "$OUT/$s/wine" || exit 2; : > "$OUT/$s/env"; : > "$OUT/$s/want"
  case "$rest" in *,*) printf '%s\n' "${rest#*,}" | tr ',' '\n' > "$OUT/$s/env";; esac
  g="$(sed -n 's/^D3DMETAL=//p' "$OUT/$s/env")"
  if [ -n "$g" ]; then place_d3dmetal "$OUT/$s/wine" "$g"; echo D3DMetal > "$OUT/$s/want"; fi
  names+=("$s")
  run "$s" "$OUT/log/$s-wineboot.txt" wineboot -i || die "wineboot failed on $s: $(tail -n 3 "$OUT/log/$s-wineboot.txt")"
  server "$s" -w
done
progs=()
if [ -n "${COLDPIPES:-}" ]; then cp "$COLDPIPES" "$OUT/coldpipes.exe" || exit 2; progs+=(coldpipes); fi
if [ -n "${PASSBENCH:-}" ]; then cp "$PASSBENCH" "$OUT/passbench.exe" || exit 2; progs+=(passbench); fi

order=("${names[@]}"); for ((i = ${#names[@]} - 1; i >= 0; i--)); do order+=("${names[i]}"); done
bad=0; seed="$(date +%s)"; n=0
for ((r = 1; r <= ${ROUNDS:-2}; r++)); do
  for s in "${order[@]}"; do for p in "${progs[@]}"; do
    n=$((n + 1)); f="$OUT/log/$n-$s-$p.txt"
    # a seed of its own for every run: macOS keeps compiled shaders for all programs
    # shellcheck disable=SC2086 # arguments
    case $p in coldpipes) run "$s" "$f" coldpipes.exe ${ARGS_COLD:-200 8} $((seed + n * 100003));; *) run "$s" "$f" passbench.exe ${CASES:-all};; esac; rc=$?
    grep '^RESULT' "$f" | tr -d '\r' | sed "s/^RESULT/$s/" >> "$OUT/results.txt"
    [ $rc = 0 ] || { bad=1; echo "$s $p, run $n: exit $rc $(grep -E 'FAILED|BLACK|WRONG|HANG|SETUP' "$f" | head -n 2 | tr '\n' ' ')"; }
    [ -z "${draws// /}" ] || : > "$OUT/$s/seen"
    case "$(cat "$OUT/$s/want")/$draws" in   # a short run may end before its libraries are seen
      D3DMetal/*D3DMetal*) ;;   # Wine loads the Vulkan driver there too
      /*D3DMetal*|D3DMetal/*kosmickrisp*) echo "compare: $s draws with: $draws"; exit 3;;
    esac
  done; done
done
for s in "${names[@]}"; do [ -e "$OUT/$s/seen" ] || echo "note: never saw what $s draws with, so that is not checked"; done
# best median of every case: other work on the Mac only ever makes a run slower
awk -v names="${names[*]}" '$3 ~ /^[0-9.]+$/ { k = $1 " " $2; if (!(k in m) || $3 + 0 < m[k] + 0) m[k] = $3; if (!($2 in s)) { s[$2] = 1; o[++n] = $2 } }
  END { c = split(names, a, " "); printf "%-26s", "ms, best of the runs"; for (j = 1; j <= c; j++) printf " %12s", a[j]; print ""
    for (i = 1; i <= n; i++) { printf "%-26s", o[i]; f = m[a[1] " " o[i]]
      for (j = 1; j <= c; j++) { v = m[a[j] " " o[i]]; if (v == "") v = "-"; else if (j > 1 && f + 0 > 0) v = sprintf("%s %3.0f%%", v, v / f * 100); printf " %12s", v } print "" } }' "$OUT/results.txt"
echo "logs: $OUT"; exit $bad
