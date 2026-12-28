#!/bin/bash
# arm64-gate-selftest.sh: tests arm64-gate.sh itself, with a fake bin/wine and fake compilers. No Wine runs, nothing is
# built, nothing outside a temporary folder is touched; it takes about two minutes. Each scenario states the gate's expected
# verdicts and fails if the gate says something else. Run it after every change to arm64-gate.sh.
# SELFTEST_ONLY=<regex> runs only the matching scenarios; SELFTEST_GATE=<path> tests another copy of the gate.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); GATE=${SELFTEST_GATE:-$HERE/arm64-gate.sh}
F=$(mktemp -d "${TMPDIR:-/tmp}/arm64-gate-selftest.XXXXXX") || exit 2
export GATE_HOSTCC="$F/hostcc"   # the host compiler of unixhold.so: a fake too, so nothing is built
export GATE_PRESSURE_CMD="$F/press"   # the Mac's memory pressure level: a fake as well, 1 unless a scenario says otherwise
mkdir -p "$F/wine/bin" "$F/mingw/bin"
bad=0

# the fake wine answers each test program the way a good package does; switches in $F/ctl plant faults
cat >"$F/wine/bin/wine" <<EOF
#!/bin/bash
[ -f "$F/ctl" ] && . "$F/ctl"
FAKE_STARTS=$F/starts
EOF
cat >>"$F/wine/bin/wine" <<'EOF'
echo "$(date +%s) $*" >>"${FAKE_STARTS:-/dev/null}"
M=${FAKE_STARTS%/starts}   # cnt-boot and cnt-run: how far this gate run has come (the fake pressure reading looks)
if [ "$1" = wineboot ]; then : >"$M/cnt-boot"; [ "${FAKE_NOBOOT:-}" = 1 ] && exit 1; mkdir -p "$WINEPREFIX/drive_c/windows/system32"; echo x >"$WINEPREFIX/drive_c/windows/system32/kernel32.dll"; exit 0; fi
: >"$M/cnt-run"   # a test program is running now
nth() { c=$(( $(cat "$M/cnt-$1" 2>/dev/null || echo 0) + 1 )); echo $c >"$M/cnt-$1"; }   # c: which run of this kind this is
# the two ends of gdi-kill-probe that the gate reads, as the program prints them
gdi_nj() { echo "gdikill: not judged: a killed thread left the process heap's lock owned, as on Windows (12 kills before it); exit with 43"; exit "${1:-43}"; }
gdi_hang() { echo "hang: the GDI probe stopped (round 1, 12 kills, 5 s)"; echo "FAIL hang: the GDI probe stopped, and no killed thread owns the process heap's lock (see the list)"; exit 3; }
e=$1; shift; a="$*"
case "$e $a" in
  kill-*" 9"|kill-*" 10") m=${a##* }; if [ "$m" = 9 ] && [ "${FAKE_HL_NO:-}" != 1 ]; then echo "mode 9: orphaned heap lock yes (+0xd0); exit with 42"
    else echo "mode $m: orphaned heap lock no; exit with 42"; fi; exit 42 ;;
  kill-*" 1"|kill-*" 6"|kill-*" 8")
    if [ -n "${KILL2_8A:-}" ]; then
      [ "${FAKE_8A_HANG:-}" = 1 ] && exec sleep 60
      [ "${FAKE_SLOW:-}" = 1 ] && sleep 1
      if [ $(($(wc -l <"$FAKE_STARTS") % 3)) = 0 ]; then echo "8a: orphaned heap lock yes; exit with 42"; else echo "8a: orphaned heap lock no; exit with 42"; fi; exit 42; fi
    if [ -n "${KILL2_MARK:-}" ]; then
      ri=${KILL2_MARKFILE##*-}   # this lane's run number: faults go in by run, never by chance
      [ "${FAKE_OTHER:-}" = 1 ] && [ "$ri" = 0 ] && exec sleep 60
      [ "${FAKE_8B_CRASH:-}" = 1 ] && [ "$ri" = 0 ] && exit 5
      [ "${FAKE_8B_NEG:-}" = 1 ] && [ "$ri" = 0 ] && { echo "W process heap: no lock owned by the killed thread 1 in the first 4 KiB" >"$KILL2_MARKFILE"; exec sleep 60; }
      if [ "$ri" = 1 ]; then echo "W process heap: a lock at +0xd0 is owned by the killed thread 1 (recursion 1, lockcount 1)" >"$KILL2_MARKFILE"; exec sleep 60; fi
      echo "kill2 mode 8: 1 calls, wait ok, exiting"; exit 0; fi ;;
  kill-*" 7") if [ -n "${FAKE_SCAN_NJ:-}" ]; then nth scan
      if [ "$FAKE_SCAN_NJ" = all ] || [ $c = 1 ]; then echo "scan: not judged: the killed thread left the process heap's lock; exit with 43"; exit 43; fi; fi
    echo "kill2 mode 6: 1 calls, wait ok, exiting"; echo "scan: thread 1 cvwait suspend 0, context ok, others ran 5"
    [ "${FAKE_STUCK:-}" = 1 ] && echo "scan: thread 2 evwait suspend 0, context STUCK, others ran 0"; exit 0 ;;
  "dualx2.exe L") [ "${FAKE_CLEAN:-}" = 1 ] && { echo "mode L stuck 0 of 40"; echo done; exit 0; }; echo "mode L stuck 40 of 40"; exit 1 ;;
  "dualx2.exe "[stlm]) if [ -n "${WINE_SILVER_SHARED_WRITE:-}" ] || [ "${FAKE_CLEAN:-}" = 1 ]; then echo "mode $a stale 0 of 20000"; echo done; exit 0; fi
    echo "mode $a stale 7 of 20000"; exit 1 ;;
  dualx2.exe*) echo "mode $a stale 0 of 20000"; echo done; exit 0 ;;
  "hostgrain.exe c") [ "${FAKE_HOLE_CTL:-}" = 1 ] && { echo "case c stale 200 of 200"; exit 1; }; echo "case c stale 0 of 200"; echo done; exit 0 ;;
  "hostgrain.exe h") [ "${FAKE_HOLE:-}" = 1 ] && { echo "case h stale 200 of 200"; exit 1; }; echo "case h stale 0 of 200"; echo done; exit 0 ;;
  "hostgrain.exe m") [ "${FAKE_HOLE:-}" = 1 ] && { echo "case m page 1 stale 200 of 200, page 2 stale 0 of 200"; exit 1; }
    echo "case m page 1 stale 0 of 200, page 2 stale 0 of 200"; echo done; exit 0 ;;
  "hostgrain.exe t") [ "${FAKE_HOLE:-}" = 1 ] && { echo "case t page 1 write took no trap fault (a lost trap, or a timer too coarse to tell)"; echo "case t stale 200 of 200"; exit 1; }
    echo "case t page 1 write took a trap fault"; echo "case t stale 0 of 200"; echo done; exit 0 ;;
  "hostgrain.exe v") echo "case v verdict checks: 6 of 6 right"; echo done; exit 0 ;;
  hostgrain.exe*) echo "case $a stale 0 of 200"; echo done; exit 0 ;;
  swrule.exe*) if [ -n "${WINE_SILVER_SHARED_WRITE:-}" ]; then echo "wrong 0 of 8"; else echo "answer off (class unknown)"; fi; exit 0 ;;
  killwake*) exit 0 ;;
  waitio*) [ "${FAKE_WAITIO:-}" = 1 ] && exit 1; exit 0 ;;
  gdikill*" 2") if [ "${FAKE_DEADCTL:-}" = 1 ]; then echo "ok 600 kills, 100 rounds, 3 s, probe 9, kills in 25 of the 25 steps"; exit 0; fi
    gdi_nj ;;
  gdikill*" 3") [ "${FAKE_LIVECTL:-}" = 1 ] && gdi_nj
    gdi_hang ;;
  gdikill*" 4") if [ "${FAKE_FULLCTL:-}" = 1 ]; then echo "FAIL control: 18000 kills without the sweep and the probe saw no call fail"; exit 7; fi
    echo "control ok: without the sweep the probe saw a call fail after 14506 kills: CreateCompatibleDC"; exit 0 ;;
  gdikill*) if [ -n "${FAKE_GDI_NJ:-}" ]; then nth gdi
      if [ "$FAKE_GDI_NJ" = all ] || [ $c -le "$FAKE_GDI_NJ" ]; then
        [ "${FAKE_GDI_NJ_SILENT:-}" = 1 ] && exit "${FAKE_GDI_NJ_RC:-43}"
        gdi_nj "${FAKE_GDI_NJ_RC:-43}"; fi; fi
    [ "${FAKE_GDI_HANG:-}" = 1 ] && gdi_hang
    echo "ok 18000 kills, 3000 rounds, 27 s, probe 9, kills in 25 of the 25 steps"; exit 0 ;;
  tryfault*" 2") echo "conversion check: 16 lines, first pixel 5a5a5a"
    [ "${FAKE_MEM_BLIND:-}" = 1 ] && { echo "memory: not measured, the working set reads 0"; echo "control: the memory check did not fire"; exit 0; }
    echo "FAIL memory: working set 40 MB at the start, peak 810 MB (limit: 512 MB more)"; exit 5 ;;
  tryfault*) echo "conversion check: 16 lines, first pixel 5a5a5a"
    [ "${FAKE_TF_LEAK:-}" = 1 ] && { echo "FAIL memory: working set 40 MB at the start, peak 1100 MB after 9000 faulting calls; stopped early"; exit 5; }
    echo "memory: working set 40 MB at the start, peak 44 MB"; echo "ok: server calls 5, suspends 5, faulting calls 5"; exit 0 ;;
  "mmguard.exe over") [ "${FAKE_NOCRASH:-}" = 1 ] && { echo ok; exit 0; }; exit 5 ;;
  mmguard.exe*) echo ok; exit 0 ;;
  "strguard.exe wrong") echo "FAIL strlen n 17 align 0 end 0"; exit 1 ;;
  strguard.exe*) exit 0 ;;
  "unixcall.exe main-quit") [ "${FAKE_MQ_BUS:-}" = 1 ] && exit 138; echo "wine-build smoke test: aarch64 main-quit check ok"; exit 42 ;;
esac
echo "fake: unknown $e $a"; exit 3
EOF
printf '#!/bin/bash\nexit 0\n' >"$F/wine/bin/wineserver"
# fakecc <name> <path>: a compiler that makes an empty output file, and fails while $F/nocc-<name> is there
# shellcheck disable=SC2016 # the $ belong to the generated script
fakecc() { printf '#!/bin/bash\n[ -f "%s/nocc-%s" ] && exit 1\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && { touch "$2"; shift; }; shift; done\n' "$F" "$1" >"$2"; }
for c in x86_64 i686 aarch64; do fakecc "$c" "$F/mingw/bin/$c-w64-mingw32-clang"; done
fakecc host "$F/hostcc"
# the fake pressure reading: FAKE_PRESSURE in $F/ctl is the level. Two words stand for a level that rises at a point of
# the gate run, however many readings the gate takes before it: "boot" is 1 until the prefix was made and 4 from then
# on (so only the reading before a run can stop it), "run" is 1 until a test program has started (only the reading
# during a run can)
# shellcheck disable=SC2016 # the $ belong to the generated script
printf '#!/bin/bash\n[ -f "%s/ctl" ] && . "%s/ctl"\nl=${FAKE_PRESSURE:-1}; case $l in *[!0-9]*) if [ -f "%s/cnt-$l" ]; then l=4; else l=1; fi;; esac; echo "$l"\n' "$F" "$F" "$F" >"$F/press"
chmod +x "$F/wine/bin/"* "$F/mingw/bin/"* "$F/hostcc" "$F/press"

# scenario <name> <ctl lines> <gate env words> <expected exit> <expected table lines, as grep -E patterns, ; separated>
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
scenario() {
  sel "$1" || return 0
  local name=$1 ctl=$2 env=$3 want=$4 pats=$5 out=$F/out-$1 rc p ev
  printf '%b' "$ctl" >"$F/ctl"; read -ra ev <<<"$env"
  env LLVM_MINGW="$F/mingw" GATE_OUT="$out" GATE_REPS=2 ${ev[@]+"${ev[@]}"} /bin/bash "$GATE" "$F/wine" >"$F/res-$name.txt" 2>&1; rc=$?
  rm -f "$F/ctl" "$F"/nocc-* "$F"/cnt-*
  local ok=1; [ "$rc" = "$want" ] || { echo "selftest $name: gate exit $rc, wanted $want"; ok=0; }
  IFS=';' read -ra p <<<"$pats"
  for pat in ${p[@]+"${p[@]}"}; do grep -qE "$pat" "$F/res-$name.txt" || { echo "selftest $name: no line matching: $pat"; ok=0; }; done
  if [ $ok = 1 ]; then echo "selftest $name: ok"; else bad=1; echo "  (output in $F/res-$name.txt)"; fi
}
# a stop is not a verdict: the run it cut short must not be kept as a failed run
nofaillog() { ! ls "$F/out-$1/log/"*-fail-* >/dev/null 2>&1 || { echo "selftest $1: the run that was stopped is logged as a failed run"; bad=1; }; }
scenario clean '' 'GATE_INFO=1' 0 '^heaplock-i686 +gate PASS 2 of 2;^heapnolock-a64 +gate PASS 2 of 2;^kill-8a-x64-m8 +gate PASS 8 of 8, [0-9]+ with an orphaned heap lock;^dualx2-s-off +gate PASS;^dualx2-rwx-l +gate PASS;^mmguard-control +gate PASS;^hostgrain-c +gate PASS;^hostgrain-h +gate PASS;^hostgrain-v +gate PASS;^hostgrain-t +info PASS;^kill-scan-x64 +gate PASS 2 of 2 judged, 0 not judged;^kill-8b-x64-m8 +info INFO 8 runs, 4 waited;^main-quit +gate PASS 2 of 2;^tryfault-x64 +gate PASS;^tryfault-memctl +gate PASS;gating failures: 0, informational failures: 0'
scenario stale-passes-clean 'FAKE_CLEAN=1\n' 'GATE_ONLY=dualx2' 1 '^dualx2-s-off +gate FAIL;^dualx2-m-off +gate FAIL;^dualx2-rwx-l +gate FAIL;^dualx2-s-on +gate PASS;gating failures: 5'
scenario hostgrain-hole 'FAKE_HOLE=1\n' 'GATE_ONLY=hostgrain GATE_INFO=1' 1 '^hostgrain-c +gate PASS;^hostgrain-g +gate PASS;^hostgrain-h +gate FAIL;^hostgrain-m +gate FAIL;^hostgrain-t +info FAIL;gating failures: 2, informational failures: 1'
scenario hostgrain-ctl-stale 'FAKE_HOLE_CTL=1\n' 'GATE_ONLY=hostgrain' 1 '^hostgrain-c +gate FAIL;^hostgrain-g +gate PASS'
scenario stuck-suspend 'FAKE_STUCK=1\n' 'GATE_ONLY=scan-x64' 1 '^kill-scan-x64 +gate FAIL 0 of 2'
scenario control-no-crash 'FAKE_NOCRASH=1\n' 'GATE_ONLY=mmguard' 1 '^mmguard +gate PASS;^mmguard-control +gate FAIL'
scenario 8b-other 'FAKE_OTHER=1\n' 'GATE_ONLY=8b GATE_INFO=1 GATE_LANES=2 GATE_REPS=1' 3 '^kill-8b-x64-m8 +info FAIL 2 runs, 2 hung WITHOUT an orphaned heap lock;informational failures: 1'
scenario 8b-no-lock 'FAKE_8B_NEG=1\n' 'GATE_ONLY=8b GATE_INFO=1 GATE_LANES=2' 3 '^kill-8b-x64-m8 +info FAIL 4 runs, 2 hung WITHOUT an orphaned heap lock.*, 2 on the orphaned lock;informational failures: 1'
scenario scan-not-judged 'FAKE_SCAN_NJ=1\n' 'GATE_ONLY=scan-x64' 3 '^kill-scan-x64 +gate PASS 1 of 1 judged, 1 not judged'
scenario scan-none-judged 'FAKE_SCAN_NJ=all\n' 'GATE_ONLY=scan-x64' 1 '^kill-scan-x64 +gate FAIL no judged run: 4 not judged'
# the gdi kill rows have one run: a run that is not judged is run again, twice at most
scenario gdi-not-judged 'FAKE_GDI_NJ=1\n' 'GATE_ONLY=gdikill-x64' 3 '^gdikill-x64 +gate PASS 1 of 1 judged, 1 not judged'
scenario gdi-twice-not-judged 'FAKE_GDI_NJ=2\n' 'GATE_ONLY=gdikill-x64' 3 '^gdikill-x64 +gate PASS 1 of 1 judged, 2 not judged'
scenario gdi-none-judged 'FAKE_GDI_NJ=all\n' 'GATE_ONLY=gdikill-x64' 1 '^gdikill-x64 +gate FAIL no judged run: 3 not judged'
# not judged takes both: the line and the exit code
scenario gdi-nj-other-exit 'FAKE_GDI_NJ=all\nFAKE_GDI_NJ_RC=3\n' 'GATE_ONLY=gdikill-x64' 1 '^gdikill-x64 +gate FAIL 0 of 1 judged runs passed'
scenario gdi-43-no-line 'FAKE_GDI_NJ=all\nFAKE_GDI_NJ_SILENT=1\n' 'GATE_ONLY=gdikill-x64' 1 '^gdikill-x64 +gate FAIL 0 of 1 judged runs passed'
scenario gdi-hang 'FAKE_GDI_HANG=1\n' 'GATE_ONLY=gdikill-i686' 1 '^gdikill-i686 +gate FAIL 0 of 1 judged runs passed'
scenario gdi-hang-after-nj 'FAKE_GDI_NJ=1\nFAKE_GDI_HANG=1\n' 'GATE_ONLY=gdikill-x64' 1 '^gdikill-x64 +gate FAIL 0 of 1 judged runs passed.*1 not judged'
scenario gdi-deadctl-blind 'FAKE_DEADCTL=1\n' 'GATE_ONLY=gdikill' 1 '^gdikill-deadctl +gate FAIL;^gdikill-livectl +gate PASS;^gdikill-x64 +gate PASS'
scenario gdi-fullctl-blind 'FAKE_FULLCTL=1\n' 'GATE_ONLY=gdikill' 1 '^gdikill-fullctl +gate FAIL;^gdikill-deadctl +gate PASS;^gdikill-livectl +gate PASS'
scenario gdi-livectl-excused 'FAKE_LIVECTL=1\n' 'GATE_ONLY=gdikill' 1 '^gdikill-livectl +gate FAIL;^gdikill-deadctl +gate PASS'
scenario waitio-lost 'FAKE_WAITIO=1\n' 'GATE_ONLY=waitio' 1 '^waitio-x64 +gate FAIL;^waitio-i686 +gate FAIL;^waitio-a64 +gate FAIL'
scenario out-no-parent '' "GATE_OUT=$F/no-such-folder/out" 2 "GATE_OUT's parent folder is missing"
scenario 8b-crash 'FAKE_8B_CRASH=1\n' 'GATE_ONLY=8b GATE_INFO=1 GATE_LANES=2' 3 '^kill-8b-x64-m8 +info FAIL .* exited with an error;informational failures: 1'
scenario heaplock-missed 'FAKE_HL_NO=1\n' 'GATE_ONLY=heap' 1 '^heaplock-x64 +gate FAIL 0 of 2;^heaplock-a64 +gate FAIL;^heapnolock-x64 +gate PASS;partial run \(GATE_ONLY=heap\): 6 of [0-9]+ gating cases ran'
scenario partial '' 'GATE_ONLY=^swrule' 3 '^swrule-on +gate PASS;partial run \(GATE_ONLY=.swrule\): 2 of [0-9]+ gating cases ran; not a gate pass'
scenario main-quit-crash 'FAKE_MQ_BUS=1\n' 'GATE_ONLY=main-quit' 1 '^main-quit +gate FAIL 0 of 2'
sel main-quit-no-library && touch "$F/nocc-host"
scenario main-quit-no-library '' 'GATE_ONLY=main-quit' 1 '^main-quit +gate FAIL unixcall.exe did not build'
# the fault test watches its own memory: a run that grew fails, and a memory check that cannot fire fails its control
scenario tryfault-grew 'FAKE_TF_LEAK=1\n' 'GATE_ONLY=tryfault' 1 '^tryfault-x64 +gate FAIL;^tryfault-a64 +gate FAIL;^tryfault-memctl +gate PASS'
scenario memctl-blind 'FAKE_MEM_BLIND=1\n' 'GATE_ONLY=tryfault' 1 '^tryfault-x64 +gate PASS;^tryfault-memctl +gate FAIL'
# memory pressure of the machine: at the limit no Wine process starts (not the one that makes the prefix, not a test),
# a rise during a run stops it at once, and each of them is a stop (exit 9), never a verdict
scenario pressure-high 'FAKE_PRESSURE=4\n' 'GATE_ONLY=^swrule' 9 'stopped before the first prefix: memory pressure level 4, the limit is 4 '
[ ! -e "$F/out-pressure-high/pfx0" ] || { echo "selftest pressure-high: a prefix was made under critical memory pressure"; bad=1; }
scenario pressure-after-boot 'FAKE_PRESSURE=boot\n' 'GATE_ONLY=^swrule' 9 'stopped during swrule-on: memory pressure level 4, the limit is 4 '
grep -qE '^swrule-o[nf]+ +gate' "$F/res-pressure-after-boot.txt" 2>/dev/null && { echo "selftest pressure-after-boot: a case was judged under critical memory pressure"; bad=1; }
scenario pressure-rises 'FAKE_PRESSURE=run\nFAKE_8A_HANG=1\n' 'GATE_ONLY=8a-a64-m1 GATE_LANES=1 GATE_REPS=1' 9 'stopped during kill-8a-a64-m1: memory pressure level 4'
nofaillog pressure-rises
scenario pressure-warning 'FAKE_PRESSURE=2\n' 'GATE_ONLY=^swrule' 3 '^swrule-on +gate PASS'
scenario pressure-limit-2 'FAKE_PRESSURE=2\n' 'GATE_ONLY=^swrule GATE_PRESSURE=2' 9 'memory pressure level 2, the limit is 2 '
scenario pressure-off 'FAKE_PRESSURE=4\n' 'GATE_ONLY=^swrule GATE_PRESSURE=0' 3 '^swrule-on +gate PASS'
# a stop that cannot read the level is refused, unless it is switched off by name
scenario pressure-no-reading '' "GATE_ONLY=^swrule GATE_PRESSURE_CMD=$F/no-such-command" 2 'no memory pressure reading'
scenario pressure-no-reading-off '' "GATE_ONLY=^swrule GATE_PRESSURE=0 GATE_PRESSURE_CMD=$F/no-such-command" 3 '^swrule-on +gate PASS'
scenario no-match '' 'GATE_ONLY=nothing-is-called-this' 2 'no case matched GATE_ONLY'
scenario no-prefix 'FAKE_NOBOOT=1\n' '' 1 '^prefix +gate FAIL wineboot did not make a prefix.*no case was run;gating failures: 1'
grep -qE '^(kill|heap|dualx2)' "$F/res-no-prefix.txt" 2>/dev/null && { echo "selftest no-prefix: cases ran without a prefix"; bad=1; }
# the prefix hook gets the first prefix and its work reaches the lane copies; when it fails, no case runs
# shellcheck disable=SC2016 # the $ belong to the generated script
printf '#!/bin/bash\n[ -s "$1/drive_c/windows/system32/kernel32.dll" ] && echo hooked >"$1/hooked"\n' >"$F/hook.sh"; chmod +x "$F/hook.sh"
scenario prefix-cmd '' "GATE_ONLY=8a-a64-m1 GATE_LANES=2 GATE_REPS=1 GATE_PREFIX_CMD=$F/hook.sh" 3 '^kill-8a-a64-m1 +gate PASS 2 of 2'
sel prefix-cmd && { [ -s "$F/out-prefix-cmd/pfx0/hooked" ] && [ -s "$F/out-prefix-cmd/pfx1/hooked" ] || { echo "selftest prefix-cmd: the hook's work is not in both lanes"; bad=1; }; }
scenario prefix-cmd-fails '' 'GATE_ONLY=^swrule GATE_PREFIX_CMD=false' 1 '^prefix +gate FAIL GATE_PREFIX_CMD failed.*no case was run'
grep -qE '^swrule' "$F/res-prefix-cmd-fails.txt" 2>/dev/null && { echo "selftest prefix-cmd-fails: a case ran"; bad=1; }
scenario 8a-hang 'FAKE_8A_HANG=1\n' 'GATE_ONLY=8a-a64-m1 GATE_LANES=2 GATE_REPS=1' 1 '^kill-8a-a64-m1 +gate FAIL 0 of 2'
scenario zero-runs '' 'GATE_ONLY=scan-x64 GATE_REPS=0' 1 '^kill-scan-x64 +gate FAIL no run finished'
touch "$F/nocc-aarch64"
scenario no-compiler '' 'GATE_ONLY=a64' 1 '^kill-8a-a64-m1 +gate FAIL kill-a64.exe did not build;^tryfault-a64 +gate FAIL'
# shellcheck disable=SC2016 # the $ belong to the generated script
printf '#!/bin/bash\nn=$(cat %s/pc 2>/dev/null || echo 0); echo $((n+1)) >%s/pc; [ $n -lt 4 ]\n' "$F" "$F" >"$F/pre.sh"; chmod +x "$F/pre.sh"
scenario precheck-stop '' "GATE_PRECHECK=$F/pre.sh" 9 'stopped by GATE_PRECHECK'
nofaillog precheck-stop
scenario out-in-checkout '' "GATE_OUT=$HERE/../../gate-out-test" 2 'GATE_OUT is inside the checkout'
[ ! -e "$HERE/../../gate-out-test" ] || { echo "selftest: the refused GATE_OUT was created"; bad=1; }
# a reused, non-empty GATE_OUT is refused (old results, prefixes and stop files would mix in)
mkdir -p "$F/used"; touch "$F/used/old.v"
scenario reuse-out '' "GATE_OUT=$F/used" 2 'GATE_OUT exists and is not empty'
# TERM in the middle of a lane case: the gate exits 130 within 5 s and no fake wine starts after it is gone
if sel term-mid-lane; then
  echo 'FAKE_SLOW=1' >"$F/ctl"; : >"$F/starts"
  LLVM_MINGW="$F/mingw" GATE_OUT="$F/out-term" GATE_ONLY=kill-8a GATE_REPS=20 /bin/bash "$GATE" "$F/wine" >"$F/res-term.txt" 2>&1 &
  g=$!; k=0; while [ "$(grep -c 'kill-' "$F/starts")" -lt 6 ] && [ $k -lt 200 ]; do sleep 0.1; k=$((k + 1)); done
  t0=$(date +%s); kill -TERM $g; wait $g; rc=$?; dt=$(($(date +%s) - t0)); n1=$(wc -l <"$F/starts"); sleep 3; n2=$(wc -l <"$F/starts"); rm -f "$F/ctl"
  n1=$((n1 + 0)); n2=$((n2 + 0))
  if [ $rc = 130 ] && [ "$n1" = "$n2" ] && [ $dt -le 5 ]; then echo "selftest term-mid-lane: ok (exit after ${dt} s, $n1 starts, none after the exit)"
  else echo "selftest term-mid-lane: exit $rc after ${dt} s, starts $n1 at the exit and $n2 three seconds later"; bad=1; fi
fi
# The gate matches these program lines by their text, and the fake wine above prints hand copies of them. A reworded
# printf would leave everything here green while the real gate goes quiet (a STUCK thread no longer seen, an orphaned
# lock no longer counted) or fails a good package. So each text must still be in its program's source, taken up to the
# end of its string so that a comment cannot stand in for it.
if sel source-lines; then
  ok=1
  while IFS='|' read -r src text; do
    grep -qF -- "$text" "$HERE/$src" || { echo "selftest source-lines: $src no longer has: $text"; ok=0; }
  done <<'EOT'
arm64-kill-unixcall.c|8a: orphaned heap lock yes; exit with 42\n"
arm64-kill-unixcall.c|8a: orphaned heap lock no; exit with 42\n"
arm64-kill-unixcall.c|"mode %d: orphaned heap lock yes (+0x%x); exit with 42\n"
arm64-kill-unixcall.c|"mode %d: orphaned heap lock no; exit with 42\n"
arm64-kill-unixcall.c|"W process heap: a lock at +0x%x is owned by the killed thread %lu (
arm64-kill-unixcall.c|out_raw("scan: not judged: the killed thread left the process heap's lock; exit with 43\n"); ExitProcess(43);
gdi-kill-probe.c|raw("gdikill: not judged: a killed thread left the process heap's lock owned, as on Windows (%ld kills before it); exit with 43\n",k); TerminateProcess(GetCurrentProcess(),43);
gdi-kill-probe.c|raw("FAIL hang: %s, and no killed thread owns the process heap's lock (see the list)\n",what); TerminateProcess(GetCurrentProcess(),3);
gdi-kill-probe.c|raw("ok %ld kills, %ld rounds, %lu s, probe %ld, kills in %d of the %d steps\n"
gdi-kill-probe.c|raw("control ok: without the sweep the probe saw a call fail after %ld kills: %s\n"
gdi-kill-probe.c|raw("FAIL a GDI call of the probe failed after %ld kills: %s (is the handle table full?)\n"
arm64-kill-unixcall.c|wait %s, exiting\n"
arm64-kill-unixcall.c|context %s, others ran %ld\n"
arm64-kill-unixcall.c|w==0?"ok":"STUCK"
arm64-hostgrain.c|? "took a trap fault" :
arm64-hostgrain.c|printf("done\n");
try-fault-suspend.c|printf("ok: server calls %ld, suspends %ld, faulting calls %ld\n",ns,nm,nb);
try-fault-suspend.c|printf("FAIL memory: working set %lu MB at the start, peak %lu MB (limit: %d MB more)\n"
try-fault-suspend.c|puts("control: the memory check did not fire");
mach9-unixcall.c|#define PREFIX "wine-build smoke test: aarch64 "
mach9-unixcall.c|printf(PREFIX "%s check ok\n", name);
EOT
  if [ $ok = 1 ]; then echo "selftest source-lines: ok"; else bad=1; fi
fi
if [ $bad = 0 ]; then echo "selftest: all scenarios ok"; rm -rf "$F"; else echo "selftest: FAILED (kept $F)"; fi
exit $bad
