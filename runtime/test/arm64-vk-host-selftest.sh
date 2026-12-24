#!/bin/bash
# arm64-vk-host-selftest.sh: tests arm64-vk-host.sh itself with a fake compiler whose "programs" are scripts. No
# Vulkan, no GPU, nothing outside a temporary folder; about 20 seconds. Run it after every change to arm64-vk-host.sh.
# SELFTEST_VKHOST=<path> tests another copy.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); T=${SELFTEST_VKHOST:-$HERE/arm64-vk-host.sh}
F=$(mktemp -d "${TMPDIR:-/tmp}/arm64-vk-host-selftest.XXXXXX") || exit 2
F=$(cd "$F" && pwd) || exit 2   # as the runner spells it: macOS's TMPDIR ends in a slash, and the checks below compare paths
mkdir -p "$F/wine/lib/external" "$F/wine/share/vulkan/icd.d" "$F/hdr/vulkan" "$F/m9/smoke"
: >"$F/wine/lib/external/libvulkan.1.dylib"; : >"$F/hdr/vulkan/vulkan_core.h"
for n in vkclipcache vkcoherent vkwaveloop vkpassorder vkendbarrier vkunusedatt vkaspectcopy vkmsaspectcopy vkmiplod vkstoreorder \
  vkmemtypes vksparse vksparsebc vksparsealias vkalias vkinvariance vkr64view vkatomic64 vkatomic64lanes vkatomic64umax vktimestamp \
  vksplit vkstatsfs vkdepthbias vkupdate vkoffset vknest vkhang; do
  : >"$F/m9/smoke/$n.c"; done
# the fake compiler: its output is a script that says what it was given and ends the way $F/ctl tells it to. It reads
# its standard input to the end, as a compiler wrapper may: the runner's table must not be there
cat >"$F/cc" <<EOF
#!/bin/bash
[ -f "$F/ctl" ] && . "$F/ctl"
cat >/dev/null
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { o=\$2; shift; }; shift; done
case " \${FAKE_NOBUILD:-} " in *" \$(basename "\$o") "*) echo "error: no such header"; exit 1;; esac
cat >"\$o" <<'PROG'
#!/bin/bash
[ -f "$F/ctl" ] && . "$F/ctl"
n=\$(basename "\$0"); echo "\$n \$*" >>"$F/runs"
echo "args: \$*"; echo "cache: \${MESA_SHADER_CACHE_DISABLE:-unset} home: \${HOME:-unset} icd: \${VK_DRIVER_FILES:-unset} msl: \${MESA_KK_DEBUG:-unset} \${MESA_LOG_FILE:-unset}"
# the driver's disk cache as the diskcache row meets it: one entry per program mode and driver option
if [ "\${MESA_SHADER_CACHE_DISABLE:-}" = false ] && [ -n "\${MESA_SHADER_CACHE_DIR:-}" ]; then
  d=\$MESA_SHADER_CACHE_DIR/\${FAKE_CACHE_NAME:-mach9_shader_cache}
  [ "\$2" = load ] && [ -n "\${FAKE_NOLOADDIR:-}" ] || { mkdir -p "\$d"; : >"\$d/index"; }
  case "\${2:-}" in
    cache|robust) k=\$d/\$2-\${vs_position_always_invariant:-unset}; [ -z "\${FAKE_ONEKEY:-}" ] || k=\$d/one
      if [ -f "\$k" ]; then h=7; m=0; else h=0; m=7; : >"\$k"; fi
      [ -n "\${FAKE_NOSTATS:-}" ] || [ "\${MESA_SHADER_CACHE_SHOW_STATS:-}" != 1 ] || echo "disk shader cache:  hits = \$h, misses = \$m" ;;
    save) echo data >"\$3" ;;
    load) [ -f "\$3" ] || { echo "\$n: no data file"; exit 2; }; [ -z "\${FAKE_LOADSTORE:-}" ] || : >"\$d/entry" ;;
  esac
fi
case " \${FAKE_WRONG:-} " in *" \$n "*) echo "\$n: depth 0.5, wanted 1.0"; exit 1;; esac
case " \${FAKE_HANG:-} " in *" \$n "*) echo \$\$ >"$F/hangpid"; exec sleep 60;; esac
case " \${FAKE_NORUN:-} " in *" \$n "*) echo "\$n: no device"; exit 2;; esac
echo "\$n: case a: ok"; echo "\$n: case b: ok"; exit 0
PROG
chmod +x "\$o"
EOF
chmod +x "$F/cc"
bad=0
# check <name> <ctl lines> <env words> <names> <expected exit> <expected lines, grep -E patterns, ; separated>
check() {
  local name=$1 ctl=$2 env=$3 names=$4 want=$5 pats=$6 rc p ev nm ok=1
  printf '%b' "$ctl" >"$F/ctl"; : >"$F/runs"; read -ra ev <<<"$env"; read -ra nm <<<"$names"
  env HOME="$F/home" VK_HEADERS="$F/hdr" VKHOST_OUT="$F/out-$name" VKHOST_CC="$F/cc" ${ev[@]+"${ev[@]}"} /bin/bash "$T" "$F/wine" "$F/m9" ${nm[@]+"${nm[@]}"} >"$F/res-$name.txt" 2>&1; rc=$?
  cp "$F/runs" "$F/runs-$name"; rm -f "$F/ctl"
  [ "$rc" = "$want" ] || { echo "selftest $name: exit $rc, wanted $want"; ok=0; }
  IFS=';' read -ra p <<<"$pats"
  for pat in ${p[@]+"${p[@]}"}; do grep -qE "$pat" "$F/res-$name.txt" || { echo "selftest $name: no line matching: $pat"; ok=0; }; done
  if [ $ok = 1 ]; then echo "selftest $name: ok"; else bad=1; echo "  (output in $F/res-$name.txt)"; fi
}
runs() { grep -c "$2" "$F/runs-$1"; }
inlog() { grep -q -- "$3" "$F/out-$1/$2.log" || { echo "selftest $1: $4"; bad=1; }; }   # <scenario> <row> <pattern> <what is wrong>
check clean '' '' '' 0 '^vkclipcache +PASS +vkclipcache: case b: ok;^vktimestamp +PASS;^vkdepthbias +PASS;^vkupdate +SKIP;^vkoffset +SKIP;^vknest +SKIP;^vksparse +SKIP;^diskcache +PASS;^vk-host: 29 runs'
inlog clean diskcache-first "cache: false home: unset icd: .*/share/vulkan/icd.d" 'the disk cache row ran with the cache off or with a home folder'
inlog clean diskcache-option "args: $F/wine/lib/external/libvulkan.1.dylib cache\$" 'the option run of the disk cache row did not ask for the cache mode'
inlog clean diskcache-robust "args: $F/wine/lib/external/libvulkan.1.dylib robust\$" 'the robust run of the disk cache row did not ask for a robust device'
[ "$(ls "$F/out-clean/cache")" = mach9_shader_cache ] && [ -f "$F/out-clean/vkclipcache.data" ] || { echo "selftest clean: the disk cache row did not keep its cache and data inside the work folder"; bad=1; }
[ "$(runs clean 'vkoffset\|vkupdate\|vknest\|vksparse ')" = 0 ] || { echo "selftest clean: a wait-kind program ran without VKHOST_GPUWAIT"; bad=1; }
inlog clean vkclipcache 'cache: true home: unset icd: .*/share/vulkan/icd.d' "the program's environment is not the cleared one with the disk cache off"
inlog clean vkclipcache 'msl: unset unset$' 'a program that does not ask for it got the shader text settings'
inlog clean vkstoreorder "msl: msl $F/out-clean/vkstoreorder.msl\$" 'vkstoreorder ran without the shader text settings'
inlog clean vkclipcache "args: $F/wine/lib/external/libvulkan.1.dylib\$" "the program did not get the package's loader as its only argument"
check wrong 'FAKE_WRONG="vkclipcache vkcoherent"\n' '' 'vkclipcache vkcoherent vkwaveloop' 1 '^vkclipcache +WRONG +rc 1: vkclipcache: depth 0.5;^vkcoherent +WRONG;^vkwaveloop +PASS'
check norun 'FAKE_NORUN="vkmiplod"\n' '' 'vkmiplod vkalias' 1 '^vkmiplod +NORUN +rc 2: vkmiplod: no device;^vkalias +PASS;^vk-host: 2 runs'
check hang 'FAKE_HANG="vksplit"\n' '' 'vksplit' 1 '^vksplit +TIMEOUT +no exit in 6 s'
kill -0 "$(cat "$F/hangpid")" 2>/dev/null && { echo "selftest hang: the program that ran into its limit is still running"; bad=1; }
check gpuwait '' 'VKHOST_GPUWAIT=1' 'vkoffset vknest vkupdate vksparse' 0 '^vkoffset-plain +PASS;^vkoffset-robust +PASS;^vknest +PASS;^vkupdate +PASS;^vksparse +PASS;^vk-host: 5 runs'
inlog gpuwait vkoffset-robust "args: $F/wine/lib/external/libvulkan.1.dylib robust\$" 'vkoffset did not get its case as an argument'
# the disk cache row: each way the cache can be wrong, with the fake programs playing a driver that has that fault
check cache-name 'FAKE_CACHE_NAME=mesa_shader_cache\n' '' 'diskcache' 1 '^diskcache +WRONG +after the first run the cache folder holds: mesa_shader_cache;^vk-host: 1 runs'
check cache-key 'FAKE_ONEKEY=1\n' '' 'diskcache' 1 '^diskcache +WRONG +the option run: disk shader cache: +hits = 7, misses = 0;^vk-host: 2 runs'
check cache-nostats 'FAKE_NOSTATS=1\n' '' 'diskcache' 1 '^diskcache +WRONG +the first run: no statistics line'
check cache-loaded 'FAKE_LOADSTORE=1\n' '' 'diskcache' 1 '^diskcache +WRONG +1 files in the disk cache came from pipeline cache data;^vk-host: 6 runs'
check cache-noloaddir 'FAKE_NOLOADDIR=1\n' '' 'diskcache' 1 '^diskcache +WRONG +no disk cache was made for the run that loaded'
check cache-norun 'FAKE_NORUN="vkclipcache"\n' '' 'diskcache' 1 '^diskcache +NORUN +rc 2: vkclipcache: no device;^vk-host: 5 runs'
check cache-wrong 'FAKE_WRONG="vkstoreorder"\n' '' 'diskcache vkalias' 1 '^vkalias +PASS;^diskcache +WRONG +rc 1: .*checks: the first run of vkstoreorder on one cache folder;^vk-host: 2 runs'
check not-in-table '' 'VKHOST_GPUWAIT=1' 'vkcoherent vkhang' 2 'vkhang is not in the table'
[ "$(runs not-in-table vk)" = 0 ] || { echo "selftest not-in-table: something ran although a name was refused"; bad=1; }
check no-headers '' "VK_HEADERS=$F/none" '' 2 'VK_HEADERS has no vulkan/vulkan_core.h'
check no-build 'FAKE_NOBUILD="vkpassorder"\n' '' 'vkpassorder vkendbarrier' 1 '^vkpassorder +NOBUILD;^vkendbarrier +PASS;^vk-host: 1 runs'
# shellcheck disable=SC2016 # the $ belong to the generated script
printf '#!/bin/bash\nn=$(cat %s/pc 2>/dev/null || echo 0); echo $((n+1)) >%s/pc; [ $n -lt 2 ]\n' "$F" "$F" >"$F/pre.sh"; chmod +x "$F/pre.sh"
check precheck-stop '' "GATE_PRECHECK=$F/pre.sh" '' 9 '^vkclipcache +PASS;^vkcoherent +PASS;GATE_PRECHECK said stop before vkwaveloop'
[ "$(runs precheck-stop vk)" = 2 ] || { echo "selftest precheck-stop: $(runs precheck-stop vk) programs ran, wanted 2"; bad=1; }
check nothing '' '' 'vkupdate' 2 '^vkupdate +SKIP;nothing ran'
/bin/bash "$T" "$F/wine" >"$F/res-usage.txt" 2>&1; rc=$?
if [ $rc = 2 ] && grep -q '^usage: ' "$F/res-usage.txt"; then echo "selftest usage: ok"; else echo "selftest usage: exit $rc without the checkout argument, wanted 2 and the usage line"; bad=1; fi
# a work folder that already holds something is refused: its old programs would run instead of freshly built ones
mkdir -p "$F/out-reuse-out"; : >"$F/out-reuse-out/vkalias"; chmod +x "$F/out-reuse-out/vkalias"
check reuse-out '' '' 'vkalias' 2 'VKHOST_OUT exists and is not empty'
# TERM while a program runs: the runner exits 130 and the program is gone
rm -f "$F/hangpid"; echo 'FAKE_HANG="vkalias"' >"$F/ctl"
env VK_HEADERS="$F/hdr" VKHOST_OUT="$F/out-term" VKHOST_CC="$F/cc" /bin/bash "$T" "$F/wine" "$F/m9" vkalias >"$F/res-term.txt" 2>&1 &
g=$!; k=0; while [ ! -s "$F/hangpid" ] && [ $k -lt 100 ]; do sleep 0.1; k=$((k + 1)); done
kill -TERM $g; wait $g; rc=$?; rm -f "$F/ctl"
if [ $rc = 130 ] && [ -s "$F/hangpid" ] && ! kill -0 "$(cat "$F/hangpid")" 2>/dev/null; then echo "selftest term: ok"
else echo "selftest term: exit $rc, wanted 130, or the program it had started is still running"; bad=1; fi
if [ $bad = 0 ]; then echo "selftest: all ok"; rm -rf "$F"; else echo "selftest: FAILED (kept $F)"; fi
exit $bad
