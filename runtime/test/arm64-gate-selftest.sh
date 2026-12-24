#!/bin/bash
# arm64-gate-selftest.sh: tests arm64-gate.sh itself, with a fake bin/wine and fake compilers. No Wine runs, nothing is
# built, nothing outside a temporary folder is touched; it takes about a minute. Each scenario states the gate's expected
# verdicts and fails if the gate says something else. Run it after every change to arm64-gate.sh.
# SELFTEST_ONLY=<regex> runs only the matching scenarios; SELFTEST_GATE=<path> tests another copy of the gate.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); GATE=${SELFTEST_GATE:-$HERE/arm64-gate.sh}
F=$(mktemp -d "${TMPDIR:-/tmp}/arm64-gate-selftest.XXXXXX") || exit 2
mkdir -p "$F/wine/bin" "$F/wine/share/fonts" "$F/mingw/bin"; touch "$F/wine/share/fonts/tahoma.ttf"
bad=0

# the fake wine answers each test program the way a good package does; switches in $F/ctl plant faults
cat >"$F/wine/bin/wine" <<EOF
#!/bin/bash
[ -f "$F/ctl" ] && . "$F/ctl"
EOF
cat >>"$F/wine/bin/wine" <<'EOF'
if [ "$1" = wineboot ]; then mkdir -p "$WINEPREFIX/drive_c/windows/system32"; echo x >"$WINEPREFIX/drive_c/windows/system32/kernel32.dll"; exit 0; fi
e=$1; shift; a="$*"
case "$e $a" in
  kill-*" 1"|kill-*" 6"|kill-*" 8")
    if [ -n "${KILL2_8A:-}" ]; then
      [ "${FAKE_8A_HANG:-}" = 1 ] && exec sleep 60
      if [ $((RANDOM % 3)) = 0 ]; then echo "8a: orphaned heap lock yes; exit with 42"; else echo "8a: orphaned heap lock no; exit with 42"; fi; exit 42; fi
    if [ -n "${KILL2_MARK:-}" ]; then
      [ "${FAKE_OTHER:-}" = 1 ] && [ $((RANDOM % 2)) = 0 ] && exec sleep 60
      if [ $((RANDOM % 3)) = 0 ]; then echo "W process heap: a lock at +0xd0 is owned by the killed thread 1 (recursion 1, lockcount 1)" >"$KILL2_MARKFILE"; exec sleep 60; fi
      echo "kill2 mode 8: 1 calls, wait ok, exiting"; exit 0; fi ;;
  kill-*" 7") echo "scan: thread 1 cvwait suspend 0, context ok, others ran 5"
    [ "${FAKE_STUCK:-}" = 1 ] && echo "scan: thread 2 evwait suspend 0, context STUCK, others ran 0"; echo "kill2 mode 7: exiting"; exit 0 ;;
  "dualx2.exe L") [ "${FAKE_CLEAN:-}" = 1 ] && { echo "mode L stuck 0 of 40"; echo done; exit 0; }; echo "mode L stuck 40 of 40"; exit 1 ;;
  "dualx2.exe "[stlm]) if [ -n "${WINE_SILVER_SHARED_WRITE:-}" ] || [ "${FAKE_CLEAN:-}" = 1 ]; then echo "mode $a stale 0 of 20000"; echo done; exit 0; fi
    echo "mode $a stale 7 of 20000"; exit 1 ;;
  dualx2.exe*) echo "mode $a stale 0 of 20000"; echo done; exit 0 ;;
  swrule.exe*) if [ -n "${WINE_SILVER_SHARED_WRITE:-}" ]; then echo "wrong 0 of 8"; else echo "answer off (class unknown)"; fi; exit 0 ;;
  killwake*) exit 0 ;;
  gdikill*) echo "ok 18000 kills, 30 rounds, 40 s, probe 9"; exit 0 ;;
  tryfault*) echo "ok: server calls 5, suspends 5, faulting calls 5 (0 returned a handle)"; exit 0 ;;
  "mmguard.exe over") [ "${FAKE_NOCRASH:-}" = 1 ] && { echo ok; exit 0; }; exit 5 ;;
  mmguard.exe*) echo ok; exit 0 ;;
  "strguard.exe wrong") echo "FAIL strlen n 17 align 0 end 0"; exit 1 ;;
  strguard.exe*) exit 0 ;;
esac
echo "fake: unknown $e $a"; exit 3
EOF
printf '#!/bin/bash\nexit 0\n' >"$F/wine/bin/wineserver"
for c in x86_64 i686 aarch64; do
  # shellcheck disable=SC2016 # the $ belong to the generated script
  printf '#!/bin/bash\n[ -f "%s/nocc-%s" ] && exit 1\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && { touch "$2"; shift; }; shift; done\n' "$F" "$c" >"$F/mingw/bin/$c-w64-mingw32-clang"
done
chmod +x "$F/wine/bin/"* "$F/mingw/bin/"*

# scenario <name> <ctl lines> <gate env words> <expected exit> <expected table lines, as grep -E patterns, ; separated>
scenario() {
  [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]] || return 0
  local name=$1 ctl=$2 env=$3 want=$4 pats=$5 out=$F/out-$1 rc p ev
  printf '%b' "$ctl" >"$F/ctl"; read -ra ev <<<"$env"
  env LLVM_MINGW="$F/mingw" GATE_OUT="$out" GATE_REPS=2 ${ev[@]+"${ev[@]}"} /bin/bash "$GATE" "$F/wine" >"$F/res-$name.txt" 2>&1; rc=$?
  rm -f "$F/ctl" "$F"/nocc-*
  local ok=1; [ "$rc" = "$want" ] || { echo "selftest $name: gate exit $rc, wanted $want"; ok=0; }
  IFS=';' read -ra p <<<"$pats"
  for pat in ${p[@]+"${p[@]}"}; do grep -qE "$pat" "$F/res-$name.txt" || { echo "selftest $name: no line matching: $pat"; ok=0; }; done
  if [ $ok = 1 ]; then echo "selftest $name: ok"; else bad=1; echo "  (output in $F/res-$name.txt)"; fi
}
scenario clean '' 'GATE_INFO=1' 0 '^kill-8a-x64-m8 +gate PASS 8 of 8, [0-9]+ with an orphaned heap lock;^dualx2-s-off +gate PASS;^dualx2-rwx-l +gate PASS;^mmguard-control +gate PASS;^kill-8b-x64-m8 +info INFO 8 runs;gating failures: 0, informational failures: 0'
scenario stale-passes-clean 'FAKE_CLEAN=1\n' 'GATE_ONLY=dualx2' 1 '^dualx2-s-off +gate FAIL;^dualx2-m-off +gate FAIL;^dualx2-rwx-l +gate FAIL;^dualx2-s-on +gate PASS;gating failures: 5'
scenario stuck-suspend 'FAKE_STUCK=1\n' 'GATE_ONLY=scan-x64' 1 '^kill-scan-x64 +gate FAIL 0 of 2'
scenario control-no-crash 'FAKE_NOCRASH=1\n' 'GATE_ONLY=mmguard' 1 '^mmguard +gate PASS;^mmguard-control +gate FAIL'
scenario 8b-other 'FAKE_OTHER=1\n' 'GATE_ONLY=8b GATE_INFO=1 GATE_LANES=2' 0 '^kill-8b-x64-m8 +info FAIL .* hung WITHOUT an orphaned heap lock;informational failures: 1'
scenario 8a-hang 'FAKE_8A_HANG=1\n' 'GATE_ONLY=8a-a64-m1 GATE_LANES=1' 1 '^kill-8a-a64-m1 +gate FAIL 0 of 2'
scenario zero-runs '' 'GATE_ONLY=scan-x64 GATE_REPS=0' 1 '^kill-scan-x64 +gate FAIL no run finished'
touch "$F/nocc-aarch64"
scenario no-compiler '' 'GATE_ONLY=a64' 1 '^kill-8a-a64-m1 +gate FAIL kill-a64.exe did not build;^tryfault-a64 +gate FAIL'
# shellcheck disable=SC2016 # the $ belong to the generated script
printf '#!/bin/bash\nn=$(cat %s/pc 2>/dev/null || echo 0); echo $((n+1)) >%s/pc; [ $n -lt 4 ]\n' "$F" "$F" >"$F/pre.sh"; chmod +x "$F/pre.sh"
scenario precheck-stop '' "GATE_PRECHECK=$F/pre.sh" 9 'stopped by GATE_PRECHECK'
scenario out-in-checkout '' "GATE_OUT=$HERE/../../gate-out-test" 2 'GATE_OUT is inside the checkout'
[ ! -e "$HERE/../../gate-out-test" ] || { echo "selftest: the refused GATE_OUT was created"; bad=1; }
if [ $bad = 0 ]; then echo "selftest: all scenarios ok"; rm -rf "$F"; else echo "selftest: FAILED (kept $F)"; fi
exit $bad
