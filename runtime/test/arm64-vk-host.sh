#!/bin/bash
# arm64-vk-host.sh <wine dir> <mach9 checkout> [name...]: runs Mach9's host Vulkan checks (smoke/vk*.c of
# https://github.com/athei/mach9, zlib licence, used from a checkout and not copied here) on the KosmicKrisp driver of an
# unpacked silver-wine-arm64 package. They are native arm64 programs: no Wine, no window, nothing on the screen. Each
# one checks a driver fault that upstream fixed, so the set is run twice around a driver change: on the old driver (the
# faults it still has) and on the new one (all of them have to pass).
#   VK_HEADERS      folder with vulkan/vulkan_core.h, the headers the package's loader was built with
#                   (Mach9's bin/build-mesa.sh puts them in <mesa build dir>/vulkan-headers-install/include)
#   VKHOST_OUT      work folder for the built programs and logs; default: a new folder under $TMPDIR. If given, it
#                   must be new or empty: programs built for an earlier run would be run again as they are
#   VKHOST_GPUWAIT=1  also run the checks marked wait. On a driver that has their fault the GPU work of those does not
#                   end until the program gives up (4 to 7 s), and work like that can stall the whole screen. Without
#                   this they are listed as SKIP. Set it for a driver that is expected to pass, with nobody at the Mac.
#   GATE_PRECHECK   command run before every program; non-zero stops with exit 9 (the same "may I use the Mac" check
#                   as arm64-gate.sh)
#   VKHOST_CC       the host compiler (default: xcrun clang)
# With names, only those rows run. Exit: 0 every row that ran passed; 1 a row did not; 2 usage, or nothing to run;
# 9 stopped by GATE_PRECHECK; 130 stopped by Ctrl-C or TERM (the program that was running is killed first).
# A row is judged by the program's exit code alone, as Mach9's bundle step does: 0 PASS, 1 or 3 WRONG (the fault is
# there), anything else NORUN (a missing feature, a failed setup, its own watchdog). The last line of its output is
# printed beside the verdict, so a program that skipped its work and still exited 0 can be seen. Rows that never got
# that far: TIMEOUT (no exit inside the limit; the program is killed), NOBUILD, NOFILE (the checkout has no such
# program). All three count as a row that did not pass.
# The driver's disk cache is off for every row of the table (MESA_SHADER_CACHE_DISABLE): a run that finds shaders of
# an earlier one does not test the compiler, and nothing is written into a user's cache. Metal still keeps its own
# cache where macOS puts it.
# After the table comes one more row, diskcache (also a name): Mach9's check of the driver's own disk cache
# (check_disk_cache_host in its bin/bundle-wine.sh), with cache folders inside the work folder. vkstoreorder runs four
# times on one folder: the first run finds nothing in it, one with a driver option set and one on a device with robust
# buffer access must find nothing either (both are part of the key), the last, like the first, must get every shader
# from it; the folder must hold mach9_shader_cache and nothing else. Then vkclipcache saves pipeline cache data in one
# process and loads it in another, and none of it may land in the disk cache. The disk cache patch of a4 to a6-beta14
# fails this row (other folder name, options not in the key); the driver has upstream's cache since a6-beta15.
# Not in the table on purpose: vkhang (makes a dispatch that never ends to see the device get lost), vkhidden.m (opens
# windows), and vkmsltext and vkscratch (Mach9 judges them by the shader text, not by the exit code). A name that is
# not in the table is refused.
set -u
[ $# -ge 2 ] || { echo "usage: arm64-vk-host.sh <wine dir> <mach9 checkout> [name...]" >&2; exit 2; }
W=$1; M9=$2; shift 2
W=$(cd "$W" && pwd) || exit 2; M9=$(cd "$M9" && pwd) || exit 2
LIB=$W/lib/external/libvulkan.1.dylib; ICD=$W/share/vulkan/icd.d
[ -f "$LIB" ] && [ -d "$ICD" ] || { echo "vk-host: no lib/external/libvulkan.1.dylib or share/vulkan/icd.d in $W" >&2; exit 2; }
[ -f "${VK_HEADERS:-}/vulkan/vulkan_core.h" ] || { echo "vk-host: VK_HEADERS has no vulkan/vulkan_core.h: ${VK_HEADERS:-not set}" >&2; exit 2; }
if [ -n "${VKHOST_OUT:-}" ]; then OUT=$VKHOST_OUT
  [ ! -e "$OUT" ] || [ -z "$(ls -A "$OUT" 2>/dev/null)" ] || { echo "vk-host: VKHOST_OUT exists and is not empty: $OUT" >&2; exit 2; }
else OUT=$(mktemp -d "${TMPDIR:-/tmp}/arm64-vk-host.XXXXXX") || exit 2; fi
mkdir -p "$OUT" || exit 2

# name | limit s | cases (program arguments, one run each; - = one run without) | kind | the fault it checks
#   kind  result = a faulty driver gives a wrong result and the program ends at once
#         msl    = result, and the program counts things in the driver's Metal shader text: it runs with
#                  MESA_KK_DEBUG=msl and MESA_LOG_FILE (a file beside its log)
#         wait   = a faulty driver leaves GPU work that does not end (VKHOST_GPUWAIT=1)
# The limits are those of Mach9's bin/bundle-wine.sh (check_vk*_host) at 23e0ec8. Its second runs under Metal's
# validation layer (vksplit, vkmsaspectcopy) and its disk cache runs (vkstoreorder, vkclipcache) are not done here.
rows() {
cat <<'EOF'
vkclipcache   |6 |-            |result|a pipeline got the shaders of one with another depth clip state from a pipeline cache
vkcoherent    |10|-            |result|workgroups that wait for each other's stores do not finish (UE5 Nanite culling)
vkwaveloop    |10|-            |result|a subgroup operation before a break covers the wrong invocations
vkpassorder   |10|-            |result|consecutive render passes on one target lose the earlier one's colours
vkendbarrier  |10|-            |result|a barrier at the end of a command buffer is dropped
vkunusedatt   |10|-            |result|draws with unused attachments write wrong colours
vkaspectcopy  |10|-            |result|a depth-only or stencil-only copy loses the other aspect
vkmsaspectcopy|10|-            |result|single-aspect copies of multisampled images
vkmiplod      |10|-            |result|a sample halfway between two mips reads the wrong one
vkstoreorder  |22|-            |msl   |an invocation's last store to a texel is not the one that stays
vkmemtypes    |10|-            |result|the memory types reported per engine
vksparsebc    |10|-            |result|sparse and reserved BC textures
vksparsealias |6 |-            |result|small sparse images and aliased sparse images
vkalias       |60|-            |result|aliased memory reads back wrong after a barrier
vkinvariance  |10|-            |result|invariant positions differ between a prepass and the shading pass
vkr64view     |10|-            |result|64-bit integer image views
vkatomic64    |10|-            |result|64-bit atomics
vkatomic64lanes|10|-           |result|64-bit atomics from several lanes of one invocation group
vkatomic64umax|10|-            |result|64-bit atomic maximum
vktimestamp   |10|-            |result|timestamp queries inside a render pass
vksplit       |6 |-            |result|a render pass split into several encoders loses state
vkstatsfs     |6 |-            |result|pipeline statistics count fragment shader runs wrong
vkdepthbias   |10|-            |result|the depth bias of a D24 target
vksparse      |6 |-            |wait  |sparse reads and split passes; a bind in the wrong order stalls Metal for 4 s
vkupdate      |17|-            |wait  |a dispatch does not wait for vkCmdUpdateBuffer and follows an unwritten list
vkoffset      |9 |plain robust |wait  |an index from a subtraction reaches the wrong place, or the shader never ends
vknest        |22|-            |wait  |compute shaders with 300 nested ifs fail to build or never end
EOF
}
known() { [ "$1" = diskcache ] || rows | cut -d'|' -f1 | tr -d ' ' | grep -qx -- "$1"; }
for n in "$@"; do known "$n" || { echo "vk-host: $n is not in the table (vkhang and vkhidden never run here)" >&2; exit 2; }; done
want() { [ $# = 1 ] && return 0; local n=$1 x; shift; for x in "$@"; do [ "$x" = "$n" ] && return 0; done; return 1; }

bad=0; ran=0; cur=""; late=0
# cur is the program of the moment. A stop must not leave it running: its GPU work would go on with nobody holding
# its limit
endcur() { [ -z "$cur" ] || { kill -9 "$cur" 2>/dev/null; wait "$cur" 2>/dev/null; cur=""; }; }
trap endcur EXIT; trap 'echo "vk-host: stopped by a signal"; exit 130' INT TERM
line() { printf '%-22s %-7s %s\n' "$1" "$2" "$3"; }
fail() { line "$1" "$2" "$3"; bad=1; return 1; }   # <row> <verdict> <text>: prints a row that did not pass
build() { # <name> <row>: builds smoke/<name>.c once
  [ ! -x "$OUT/$1" ] || return 0
  [ -f "$M9/smoke/$1.c" ] || { fail "$2" NOFILE "no smoke/$1.c in $M9"; return; }
  # -lobjc: vkpassorder calls the Objective-C runtime; the others do not mind. No standard input: it is the table
  ${VKHOST_CC:-xcrun clang} -std=c11 -O2 -I "$VK_HEADERS" -lobjc -o "$OUT/$1" "$M9/smoke/$1.c" </dev/null >"$OUT/$1.build.log" 2>&1 ||
    fail "$2" NOBUILD "see $OUT/$1.build.log"
}
run() { # <what runs, for the stop message> <limit> <log> <settings, program, arguments>: one program in the cleared
        # environment. Returns its exit code; late=1 when it had to be killed at the limit instead
  local what=$1 lim=$2 log=$3 t=0 rc; shift 3; late=0
  if [ -n "${GATE_PRECHECK:-}" ] && ! $GATE_PRECHECK >/dev/null 2>&1 </dev/null; then echo "vk-host: GATE_PRECHECK said stop before $what"; exit 9; fi
  env -i PATH=/usr/bin:/bin VK_DRIVER_FILES="$ICD" "$@" </dev/null >"$log" 2>&1 &
  cur=$!
  while kill -0 "$cur" 2>/dev/null && [ $t -lt $((lim * 10)) ]; do sleep 0.1; t=$((t + 1)); done
  ran=$((ran + 1))
  if kill -0 "$cur" 2>/dev/null; then endcur; late=1; return 0; fi
  wait "$cur"; rc=$?; cur=""; return $rc
}
passed() { # <row> <limit> <exit code> <log> <what it checks>: the verdict of one run; prints the row unless it passed
  local last; last=$(tail -1 "$4")
  [ $late = 0 ] || { fail "$1" TIMEOUT "no exit in $2 s"; return; }
  case $3 in
    0) return 0 ;;
    1|3) fail "$1" WRONG "rc $3: $last (checks: $5)" ;;
    *) fail "$1" NORUN "rc $3: $last" ;;
  esac
}
one() { # <name> <limit> <case or -> <kind> <the fault it checks>: builds once, runs, prints the row
  local name=$1 lim=$2 arg=$3 kind=$4 what=$5 id log msl
  id=$name; [ "$arg" = - ] || id=$name-$arg; log=$OUT/$id.log
  build "$name" "$id" || return
  if [ "$arg" = - ]; then set -- "$LIB"; else set -- "$LIB" "$arg"; fi
  msl=(); [ "$kind" != msl ] || msl=(MESA_KK_DEBUG=msl MESA_LOG_FILE="$OUT/$id.msl")
  run "$id" "$lim" "$log" MESA_SHADER_CACHE_DISABLE=true ${msl[@]+"${msl[@]}"} "$OUT/$name" "$@"
  passed "$id" "$lim" $? "$log" "$what" && line "$id" PASS "$(tail -1 "$log")"
}
diskcache() { # the row after the table; see the head of this file
  local id=diskcache dir=$OUT/cache r log hits misses opt mode stats has n some='[1-9][0-9]*'
  build vkstoreorder $id && build vkclipcache $id || return
  for r in first option robust last; do
    log=$OUT/$id-$r.log; hits=0; misses=$some; opt=false; mode=cache
    case $r in option) opt=true ;; robust) mode=robust ;; last) hits=$some; misses=0 ;; esac
    run "$id ($r)" 22 "$log" MESA_SHADER_CACHE_DISABLE=false MESA_SHADER_CACHE_DIR="$dir" MESA_SHADER_CACHE_SHOW_STATS=1 \
      vs_position_always_invariant=$opt "$OUT/vkstoreorder" "$LIB" $mode
    passed $id 22 $? "$log" "the $r run of vkstoreorder on one cache folder" || return
    stats=$(grep 'disk shader cache:' "$log" | tail -n 1)
    echo "$stats" | grep -qE "hits = $hits, misses = ${misses}[^0-9]*\$" ||
      { fail $id WRONG "the $r run: ${stats:-no statistics line} (only the last run may have hits, and it no misses)"; return; }
    has=$(cd "$dir" 2>/dev/null && echo *); [ "$has" != '*' ] || has=""   # an empty folder gives the pattern back
    [ "$has" = mach9_shader_cache ] || { fail $id WRONG "after the $r run the cache folder holds: ${has:-nothing}"; return; }
  done
  for r in save load; do
    log=$OUT/$id-$r.log
    run "$id ($r)" 6 "$log" MESA_SHADER_CACHE_DISABLE=false MESA_SHADER_CACHE_DIR="$OUT/cache-$r" "$OUT/vkclipcache" "$LIB" $r "$OUT/vkclipcache.data"
    passed $id 6 $? "$log" "vkclipcache: $r pipeline cache data" || return
  done
  [ -d "$OUT/cache-load/mach9_shader_cache" ] || { fail $id WRONG "no disk cache was made for the run that loaded pipeline cache data"; return; }
  n=$(find "$OUT/cache-load/mach9_shader_cache" -type f ! -name index ! -name marker | wc -l | tr -d ' ')
  [ "$n" = 0 ] || { fail $id WRONG "$n files in the disk cache came from pipeline cache data that a program loaded"; return; }
  line $id PASS "a second process gets every shader from disk, none with another option or robustness; loaded cache data stays out"
}
while IFS='|' read -r name lim cases kind what; do
  name=${name%% *}; lim=${lim%% *}; kind=${kind%% *}
  # a misspelt kind would run a wait row as an ordinary one
  case $kind in result|msl|wait) ;; *) echo "vk-host: row $name has an unknown kind: $kind" >&2; exit 2;; esac
  want "$name" "$@" || continue
  if [ "$kind" = wait ] && [ "${VKHOST_GPUWAIT:-0}" != 1 ]; then line "$name" SKIP "GPU work that may not end on a faulty driver (VKHOST_GPUWAIT=1)"; continue; fi
  for c in $cases; do one "$name" "$lim" "$c" "$kind" "$what"; done
done < <(rows)
want diskcache "$@" && diskcache
echo "vk-host: $ran runs, logs in $OUT"
[ $ran -gt 0 ] || { echo "vk-host: nothing ran" >&2; exit 2; }
exit $bad
