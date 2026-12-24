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
# The driver's disk cache is off for every run (MESA_SHADER_CACHE_DISABLE): a run that finds shaders of an earlier one
# does not test the compiler, and nothing is written into a user's cache. Metal still keeps its own cache where macOS
# puts it.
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
known() { rows | cut -d'|' -f1 | tr -d ' ' | grep -qx -- "$1"; }
for n in "$@"; do known "$n" || { echo "vk-host: $n is not in the table (vkhang and vkhidden never run here)" >&2; exit 2; }; done
want() { [ $# = 1 ] && return 0; local n=$1 x; shift; for x in "$@"; do [ "$x" = "$n" ] && return 0; done; return 1; }

bad=0; ran=0; cur=""
# cur is the program of the moment. A stop must not leave it running: its GPU work would go on with nobody holding
# its limit
endcur() { [ -z "$cur" ] || { kill -9 "$cur" 2>/dev/null; wait "$cur" 2>/dev/null; cur=""; }; }
trap endcur EXIT; trap 'echo "vk-host: stopped by a signal"; exit 130' INT TERM
line() { printf '%-22s %-7s %s\n' "$1" "$2" "$3"; }
one() { # <name> <limit> <case or -> <kind> <the fault it checks>: builds once, runs, prints the row
  local name=$1 lim=$2 arg=$3 kind=$4 what=$5 id log t=0 rc msl last
  id=$name; [ "$arg" = - ] || id=$name-$arg; log=$OUT/$id.log
  if [ ! -x "$OUT/$name" ]; then
    [ -f "$M9/smoke/$name.c" ] || { line "$id" NOFILE "no smoke/$name.c in $M9"; bad=1; return; }
    # -lobjc: vkpassorder calls the Objective-C runtime; the others do not mind. No standard input: it is the table
    ${VKHOST_CC:-xcrun clang} -std=c11 -O2 -I "$VK_HEADERS" -lobjc -o "$OUT/$name" "$M9/smoke/$name.c" </dev/null >"$OUT/$name.build.log" 2>&1 ||
      { line "$id" NOBUILD "see $OUT/$name.build.log"; bad=1; return; }
  fi
  if [ -n "${GATE_PRECHECK:-}" ] && ! $GATE_PRECHECK >/dev/null 2>&1 </dev/null; then echo "vk-host: GATE_PRECHECK said stop before $id"; exit 9; fi
  if [ "$arg" = - ]; then set -- "$LIB"; else set -- "$LIB" "$arg"; fi
  msl=(); [ "$kind" != msl ] || msl=(MESA_KK_DEBUG=msl MESA_LOG_FILE="$OUT/$id.msl")
  env -i PATH=/usr/bin:/bin VK_DRIVER_FILES="$ICD" MESA_SHADER_CACHE_DISABLE=true ${msl[@]+"${msl[@]}"} "$OUT/$name" "$@" </dev/null >"$log" 2>&1 &
  cur=$!
  while kill -0 "$cur" 2>/dev/null && [ $t -lt $((lim * 10)) ]; do sleep 0.1; t=$((t + 1)); done
  ran=$((ran + 1))
  if kill -0 "$cur" 2>/dev/null; then endcur; line "$id" TIMEOUT "no exit in $lim s"; bad=1; return; fi
  wait "$cur"; rc=$?; cur=""; last=$(tail -1 "$log")
  case $rc in
    0) line "$id" PASS "$last" ;;
    1|3) line "$id" WRONG "rc $rc: $last (checks: $what)"; bad=1 ;;
    *) line "$id" NORUN "rc $rc: $last"; bad=1 ;;
  esac
}
while IFS='|' read -r name lim cases kind what; do
  name=${name%% *}; lim=${lim%% *}; kind=${kind%% *}
  # a misspelt kind would run a wait row as an ordinary one
  case $kind in result|msl|wait) ;; *) echo "vk-host: row $name has an unknown kind: $kind" >&2; exit 2;; esac
  want "$name" "$@" || continue
  if [ "$kind" = wait ] && [ "${VKHOST_GPUWAIT:-0}" != 1 ]; then line "$name" SKIP "GPU work that may not end on a faulty driver (VKHOST_GPUWAIT=1)"; continue; fi
  for c in $cases; do one "$name" "$lim" "$c" "$kind" "$what"; done
done < <(rows)
echo "vk-host: $ran runs, logs in $OUT"
[ $ran -gt 0 ] || { echo "vk-host: nothing ran" >&2; exit 2; }
exit $bad
