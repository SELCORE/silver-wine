#!/bin/bash
# arm64-gate.sh <wine dir>: the game-free pass/fail set an arm64 package must pass before it ships.
# <wine dir> holds bin/wine (an unpacked silver-wine-arm64 package). Everything else comes from the environment:
#   LLVM_MINGW      llvm-mingw root (bin/{x86_64,i686,aarch64}-w64-mingw32-clang); without it the compilers must be on PATH
#   GATE_OUT        work folder (prefixes, home, built tests, logs); default: a new folder under $TMPDIR. If given, it must
#                   be new or empty, not inside the checkout and not the home folder. Kept for the logs; delete it when done.
#   GATE_LANES      parallel prefixes for the cases marked L (default 4: the kill cases need load to meet their case)
#   GATE_REPS       runs per lane for the cases marked R (default 10)
#   GATE_PRECHECK   command run before every Wine start; non-zero stops the gate with exit 9 (a "may I use the Mac" check)
#   GATE_PRESSURE   memory pressure level of the Mac at which the gate stops with exit 9 (1 normal, 2 warning, 4 critical;
#                   default 4, 0 = never). Read before the first prefix is made, before every run and once a second
#                   during it: a test that eats memory must not take the machine down with it, and at the limit no
#                   Wine process is started at all. Without a reading the gate refuses to start (exit 2), unless the limit
#                   is 0. GATE_PRESSURE_CMD replaces the command that prints the level (selftest)
#   GATE_HOSTCC     the host compiler for unixcall.exe's unix library (default: xcrun clang)
#   GATE_ONLY       regular expression: run only the cases whose id matches. A partial run never counts as a gate pass:
#                   it ends with exit 3 when everything it ran passed, and exit 2 when no case matched
#   GATE_PREFIX_CMD command run once with the first prefix's path, before the lane copies are made (arm64-xlate.sh uses
#                   it to switch the x64 translator); non-zero fails the gate before any case
#   GATE_INFO=1     also run the informational cases (they never change the exit code; they print what they saw)
# Exit: 0 every gating case of the whole table passed; 1 a gating case failed (a case with no finished run fails);
#       2 usage, GATE_OUT refused or nothing matched GATE_ONLY; 3 partial run, all passed; 9 stopped by GATE_PRECHECK or GATE_PRESSURE;
#       130 stopped by Ctrl-C or TERM.
# Files: reads nothing outside <wine dir>, this folder and GATE_OUT, and Wine runs with a cleared environment and HOME inside
# GATE_OUT. Metal keeps its own shader caches where macOS puts them (the per-user cache folder), whatever HOME is; the
# kill-8a-x64-m8 and kill-8b cases set DXMT_USE_DEFAULT_METAL_CACHE=1 and so write there.
# Processes: every run ends by stopping its own prefix's wineserver (wineserver -k with that WINEPREFIX), so each run
# starts a fresh one; after a hang it does that first, then kills the one wine process it started, by pid. On exit, Ctrl-C or TERM it first stops its lanes (a STOP file every run checks before it
# starts and while it waits, then the lane pids), then every prefix copy's wineserver. It never stops processes by name,
# and it has no idea who else uses the machine: GATE_PRECHECK is the place for that.
# Defaults: about 10 minutes (593 s and 546 s, two full runs on a6-beta13 on 2026-12-24), up to 4 Wine processes
# at once during the lane cases, one at a time otherwise; about 3 GB under GATE_OUT by du (the lane prefixes are copies of the first, clones where the volume can).
# Build: llvm-mingw clang -O2 -Wall -Wextra for every test (and the host compiler, -O2, for the one unix library);
# warnings go to log/build-*.txt and are counted at the end. The
# a6-beta13 kill numbers were measured with mingw-w64 gcc -O2 builds for x86_64 and i686 (clang -O2 for arm64), same libraries.
set -u
W=${1:?usage: arm64-gate.sh <wine dir>}; W=$(cd "$W" && pwd) || exit 2
[ -x "$W/bin/wine" ] || { echo "gate: no bin/wine in $W" >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
# the memory pressure stop must be able to read the level, or be switched off by name: a stop that cannot fire is refused
PRESSURE=${GATE_PRESSURE:-4}; PCMD=${GATE_PRESSURE_CMD:-/usr/sbin/sysctl -n kern.memorystatus_vm_pressure_level}
case $PRESSURE in *[!0-9]*) echo "gate: GATE_PRESSURE is not a number: $PRESSURE" >&2; exit 2;; esac
if [ "$PRESSURE" != 0 ]; then case $($PCMD 2>/dev/null) in ''|*[!0-9]*)
  echo "gate: no memory pressure reading from: $PCMD (GATE_PRESSURE=0 runs without that stop)" >&2; exit 2;; esac; fi
if [ -n "${GATE_OUT:-}" ]; then   # checked before anything is made there
  # the parent in its own assignment: in "a=$(x)/$(y) || ..." the status is basename's, and a missing parent made /name
  OUTP=$(cd "$(dirname "$GATE_OUT")" 2>/dev/null && pwd) || { echo "gate: GATE_OUT's parent folder is missing" >&2; exit 2; }
  OUT=$OUTP/$(basename "$GATE_OUT")
  REPO=$(cd "$HERE/../.." && pwd)
  case "$OUT/" in "$REPO/"*) echo "gate: GATE_OUT is inside the checkout" >&2; exit 2;; esac
  [ "$OUT" != "$(cd ~ && pwd)" ] || { echo "gate: GATE_OUT is the home folder" >&2; exit 2; }
  # a reused folder would mix old results, prefixes and stop files into this run
  [ ! -e "$OUT" ] || [ -z "$(ls -A "$OUT" 2>/dev/null)" ] || { echo "gate: GATE_OUT exists and is not empty: $OUT" >&2; exit 2; }
else OUT=$(mktemp -d "${TMPDIR:-/tmp}/arm64-gate.XXXXXX") || exit 2; fi
mkdir -p "$OUT/x" "$OUT/home" "$OUT/log" "$OUT/mk" || exit 2
LANES=${GATE_LANES:-4}; REPS=${GATE_REPS:-10}
BIN=${LLVM_MINGW:+$LLVM_MINGW/bin/}
fails=0; infofails=0; summary=(); ran=0; total=0; lanepids=()

# ---- the cases -------------------------------------------------------------------------------------------------------
# id | kind | lanes | runs | limit s | extra environment | program and arguments | pass rule
#   kind   gate = must pass; info = informational (GATE_INFO=1)
#   lanes  1, or L = GATE_LANES prefixes at once;  runs: a number, or R = GATE_REPS (per lane)
#   pass   rc:<n>       the process exits with n inside the limit
#          8a           rc:42, and the runs that say the killed thread left the heap's lock owned are counted (see the case)
#          orphan:yes   exits with 42 and says the killed thread left the process heap's lock owned (orphan:no: says not)
#          re:<re>      a line matches <re>, no FAIL or STUCK line, and the process exits with 0 inside the limit
#          rcre:<n>:<re> a line matches <re> and the process exits with n inside the limit
#          stale        the run must report stale code (exit 1): the known limit with the shared-write answer off
#          crash        a control that must not exit cleanly
#          caught       a control whose wrong result must be reported: a FAIL line, any exit code
#          8b           see the case
#          judged:<re>  re:<re>, but a run that says "<its name>: not judged" and exits with 43 is not judged: a killed
#                       thread left the process heap's lock owned, which Windows does too, and the test could not go on.
#                       At least one run must be judged and every judged run must pass. A lane that ends without a
#                       judged run gets up to two more runs
# Each block says where its expectation comes from: "a6-beta13" = a count measured on that package (2026-12-24) before
# the case became a row here; "by design" = what the test is for. The table as it was then passed on a6-beta13 in two
# full runs (docs/ARM64.md); main-quit, which a6-beta13 fails, and the fault test's present form came with a6-beta14.
# A real run that disagrees is a finding to report, not a new expectation.
# The expected-stale cases fail on a clean pass too: that would mean the default changed or the test stopped testing.
# The table is a plain here-document inside a function (bash 3.2 misparses quotes in one inside $(...)).
cases() {
cat <<'EOF'
# Wine's exit duty: a process must still exit when a killed thread left the process heap's lock owned (Windows leaves it
# owned too). Mode 9 kills a thread that holds it (HeapLock), so every run meets the case and the scan must see it; mode
# 10 is the same without the lock, the scan's negative control. One lane, no load. By design.
heaplock-x64    |gate|1|R|20||kill-x64.exe 9|orphan:yes
heaplock-i686   |gate|1|R|20||kill-i686.exe 9|orphan:yes
heaplock-a64    |gate|1|R|20||kill-a64.exe 9|orphan:yes
heapnolock-x64  |gate|1|R|20||kill-x64.exe 10|orphan:no
heapnolock-i686 |gate|1|R|20||kill-i686.exe 10|orphan:no
heapnolock-a64  |gate|1|R|20||kill-a64.exe 10|orphan:no
# kill a thread inside a unix call (vulkan, dxmt), then exit at once with no heap use: the process must still end. Under
# load the killed thread sometimes holds the heap's lock; the test says so per run and the gate counts those runs, so a
# gate run that never met the case says so. a6-beta13, 4 lanes: 400 of 400 exited, with an older build of the test that
# read its switch after the kill and did not record the lock.
kill-8a-x64-m1  |gate|L|R|20|KILL2_8A=1|kill-x64.exe 1|8a
kill-8a-x64-m6  |gate|L|R|20|KILL2_8A=1|kill-x64.exe 6|8a
kill-8a-x64-m8  |gate|L|R|20|KILL2_8A=1 DXMT_USE_DEFAULT_METAL_CACHE=1|kill-x64.exe 8|8a
kill-8a-i686-m6 |gate|L|R|20|KILL2_8A=1|kill-i686.exe 6|8a
kill-8a-a64-m1  |gate|L|R|20|KILL2_8A=1|kill-a64.exe 1|8a
kill-8a-a64-m6  |gate|L|R|20|KILL2_8A=1|kill-a64.exe 6|8a
# after a kill in a unix call every other thread must still take a suspend (own/wine 0015). a6-beta13: 0 of 16 stuck.
# The kill can leave the process heap's lock owned, as Windows does; the scan then could not print. Such a run says so with
# a raw write right after the kill and exits with 43 before any heap use: not judged, and counted in the table.
kill-scan-x64   |gate|1|R|40|KILL2_SCAN=1|kill-x64.exe 7|judged:exiting
kill-scan-a64   |gate|1|R|40|KILL2_SCAN=1|kill-a64.exe 7|judged:exiting
# code changed through a second view (own/wine 0011 v2). With WINE_SILVER_SHARED_WRITE unset (the default) s, t, l, m run
# stale code: the known limit, expected. With the variable on they must pass. x and y pass either way (y prints its
# known-limit line and passes): a6-beta13. rwx-* are modes S, M, X and L, the same on one RWX page, the plain write-trap
# path (ids that differ only in case would clash on a case-insensitive disk). rwx-s, rwx-m, rwx-x must pass: by design.
# rwx-l stays stuck everywhere, since a block that loops on itself never sees the plain write trap (an upstream fex
# limit): expected stuck, and a clean pass fails it like the -off cases. By design.
dualx2-s-off    |gate|1|1|200||dualx2.exe s|stale
dualx2-t-off    |gate|1|1|200||dualx2.exe t|stale
dualx2-l-off    |gate|1|1|200||dualx2.exe l|stale
dualx2-m-off    |gate|1|1|200||dualx2.exe m|stale
dualx2-s-on     |gate|1|1|200|WINE_SILVER_SHARED_WRITE=1|dualx2.exe s|re:^done$
dualx2-t-on     |gate|1|1|200|WINE_SILVER_SHARED_WRITE=1|dualx2.exe t|re:^done$
dualx2-l-on     |gate|1|1|200|WINE_SILVER_SHARED_WRITE=1|dualx2.exe l|re:^done$
dualx2-m-on     |gate|1|1|200|WINE_SILVER_SHARED_WRITE=1|dualx2.exe m|re:^done$
dualx2-x        |gate|1|1|200||dualx2.exe x|re:^done$
dualx2-y        |gate|1|1|200||dualx2.exe y|re:^done$
dualx2-rwx-s    |gate|1|1|200||dualx2.exe S|re:^done$
dualx2-rwx-m    |gate|1|1|200||dualx2.exe M|re:^done$
dualx2-rwx-x    |gate|1|1|200||dualx2.exe X|re:^done$
dualx2-rwx-l    |gate|1|1|200||dualx2.exe L|stale
# host page grain (arm64-hostgrain.c): code rewritten next to pages that were written or untrapped on the same 16 KiB
# span. Predicted stale for h and m's page 1, on the belief that the host page is 16 KiB; measured on a6-beta13: 0 of 200
# stale in all four cases, because Mach9's loader runs with 4 KiB host pages (its cross-architecture entitlement; Wine's
# +virtual trace says "host page size: 4k"), so the union of page protections never spans two Windows pages. All four
# must stay clean: a loader or Wine change that brings a coarser host page would make c itself stale (only the code page
# is trapped, so its neighbours would open it). t is informational: it times each write (a trap fault costs about 20 us,
# a plain write under 1 us) and says whether the code page's write still took its fault; v checks t's verdict rule on
# fixed timings, a lost trap included (by design).
hostgrain-c     |gate|1|1|60||hostgrain.exe c|re:^done$
hostgrain-h     |gate|1|1|60||hostgrain.exe h|re:^done$
hostgrain-g     |gate|1|1|60||hostgrain.exe g|re:^done$
hostgrain-m     |gate|1|1|60||hostgrain.exe m|re:^done$
hostgrain-v     |gate|1|1|60||hostgrain.exe v|re:^done$
hostgrain-t     |info|1|1|60||hostgrain.exe t|re:took a trap fault
swrule-on       |gate|1|1|60|WINE_SILVER_SHARED_WRITE=1|swrule.exe|re:^wrong 0 of
swrule-off      |gate|1|1|60||swrule.exe|re:^answer off
# killed threads must not leave ntdll, gdi32/win32u or winemac locks taken (fex 0009, own/wine 0010, 0014, 0017).
# killwake: every killed waiter ends and the waker keeps going. gdi-kill-probe: 18000 kills and the probe never stops;
# a run in which a killed thread still owns the process heap's lock (as on Windows) is not judged. The test's earlier
# form failed with everything stuck in 2 of 24 i686 runs on 2026-12-25 (after 14238 and 14718 kills; x64 0 of 10) and
# could not say why; it also killed threads that had not begun (the loader's lock, the heap). The form that kills
# only threads at their work: 40 of 40 i686 runs and 10 of 10 x64 on a6-beta14, none not judged.
# gdikill-deadctl and gdikill-livectl are the controls of the heap reading: the first kills a thread that holds the
# heap's lock and must come out as not judged, the second leaves that thread alive and must fail.
# The test deletes what the killed threads left (some 4 objects a kill by the counted steps; the handle table holds
# 65536, so 18000 kills came close to filling it) and its probe fails the run when a call of its own fails.
# gdikill-fullctl is the control of both: without the deleting the probe must see the table fill up.
# try-fault-suspend: no wrong server reply, no stall, and its own working set stays flat (tryfault-memctl is the
# control of that memory check: it touches 768 MB and must be caught). By design (passed before in the a6-beta10 regression runs:
# killwake, gdi-kill-probe 6 of 6 per arch, try-fault-suspend in its earlier form).
killwake-x64    |gate|1|1|120||killwake-x64.exe|rc:0
killwake-i686   |gate|1|1|120||killwake-i686.exe|rc:0
gdikill-x64     |gate|1|1|330||gdikill-x64.exe 18000 300|judged:^ok [0-9]+ kills
gdikill-i686    |gate|1|1|330||gdikill-i686.exe 18000 300|judged:^ok [0-9]+ kills
gdikill-deadctl |gate|1|1|60||gdikill-x64.exe 600 40 2|rcre:43:^gdikill: not judged
gdikill-livectl |gate|1|1|60||gdikill-x64.exe 600 40 3|rcre:3:^FAIL hang
gdikill-fullctl |gate|1|1|330||gdikill-x64.exe 24000 300 4|judged:^control ok: without the sweep
tryfault-x64    |gate|1|1|60||tryfault-x64.exe 20 1|re:^ok:
tryfault-a64    |gate|1|1|60||tryfault-a64.exe 20 1|re:^ok:
tryfault-memctl |gate|1|1|60||tryfault-x64.exe 0 2|caught
# waits and reads that lost something: data read into a write-watched page, an APC run inside CancelIo, a signal taken for
# a removed thread pool wait, a mutex kept by a killed process (upstream/wine 0011-0015, one case each in the test).
waitio-x64      |gate|1|1|180||waitio-x64.exe|rc:0
waitio-i686     |gate|1|1|180||waitio-i686.exe|rc:0
waitio-a64      |gate|1|1|180||waitio-a64.exe|rc:0
# the C runtime's copies and string calls stay inside their buffers: no fault, no wrong result. The controls must fail
# (reading past a buffer crashes; a wrong strlen is caught), or the two tests prove nothing. By design.
mmguard         |gate|1|1|60||mmguard.exe|re:^ok$
mmguard-control |gate|1|1|60||mmguard.exe over|crash
strguard        |gate|1|1|60||strguard.exe|rc:0
strguard-control|gate|1|1|60||strguard.exe wrong|caught
# the macOS main thread runs the Cocoa run loop without a TEB and must outlive its end on the server side: after
# NtTerminateProcess(NULL) a SIGQUIT to it neither ends the unix process nor moves the main queue, and the program exits
# with 42 (Mach9's smoke/unixcall.c main-quit, copied as mach9-unixcall.c and mach9-unixhold.c). own/wine 0010 read the
# kill mark of that NULL teb, and a6-beta10 to a6-beta13 died with SIGBUS (rc 138) in every run; stock Mach9 v0.8.0 and
# a6-beta9 exit 42 (own/wine 0018).
main-quit       |gate|1|R|20||unixcall.exe main-quit|rcre:42:aarch64 main-quit check ok
# 8b: the same kill as kill-8a-x64-m8, then main uses the process heap. When the killed thread owned the heap's lock, main
# waits forever, as on Windows: counted, not failed. A hang where the test's watcher found NO lock owned by the killed
# thread, or an exit with any code but 0, is something else and is reported as a failure (informational: the exit code
# of the gate does not change).
kill-8b-x64-m8  |info|L|R|20|KILL2_MARK=1 DXMT_USE_DEFAULT_METAL_CACHE=1|kill-x64.exe 8|8b
EOF
}

note() { printf '%s\n' "$*"; }
result() { # <id> <kind> <PASS|FAIL|INFO> <text>
  summary+=("$(printf '%-17s %-4s %-4s %s' "$1" "$2" "$3" "$4")"); note "$1: $3 $4"
  if [ "$3" = FAIL ]; then if [ "$2" = gate ]; then fails=$((fails + 1)); else infofails=$((infofails + 1)); fi; fi; }
want() { [ -z "${GATE_ONLY:-}" ] || [[ "$1" =~ $GATE_ONLY ]]; }
stopping() { [ -f "$OUT/STOP" ]; }
count() { cat "$OUT/log/$id".*.v | grep -c "$1"; }   # this case's runs whose verdict line matches
# a stop inside a lane subshell leaves a STOP file; every run and the main loop check it
precheck() { [ -z "${GATE_PRECHECK:-}" ] || $GATE_PRECHECK >/dev/null 2>&1 </dev/null || { echo precheck >"$OUT/STOP"; note "gate: GATE_PRECHECK said stop"; exit 9; }; }
# the Mac's memory pressure level at or over the limit: leaves a STOP file like the precheck
pressure() { local l; { [ "$PRESSURE" -gt 0 ] && l=$($PCMD) && [ "$l" -ge "$PRESSURE" ]; } 2>/dev/null || return 1
  stopping || echo "pressure level $l" >"$OUT/STOP"; }
server() { env HOME="$OUT/home" WINEPREFIX="$1" "$W/bin/wineserver" "$2" 2>/dev/null; }
table() { note ""; note "== arm64 gate: $W"; [ ${#summary[@]} = 0 ] || printf '%s\n' "${summary[@]}"
  note "gating failures: $fails, informational failures: $infofails, build warnings: $(cat "$OUT"/log/build-*.txt 2>/dev/null | grep -c 'warning:') (logs in $OUT/log)"; }
cleanup() { # lanes first, so none starts Wine again, then the servers
  local j; stopping || echo exit >"$OUT/STOP"
  for j in ${lanepids[@]+"${lanepids[@]}"}; do kill "$j" 2>/dev/null; done
  for j in ${lanepids[@]+"${lanepids[@]}"}; do wait "$j" 2>/dev/null; done
  for ((j = 0; j < LANES; j++)); do [ -d "$OUT/pfx$j" ] && server "$OUT/pfx$j" -k; done; }
trap cleanup EXIT; trap 'note "gate: stopped by a signal"; exit 130' INT TERM

# ---- build the tests: a test that does not build fails its cases ----
build() { # <compiler> <out.exe> <source> [libs...]
  local cc=$BIN$1 o=$2 src=$HERE/$3; shift 3
  if ! command -v "$cc" >/dev/null; then echo "no compiler $cc (set LLVM_MINGW)" >"$OUT/log/build-$o.txt"; return 1; fi
  "$cc" -O2 -Wall -Wextra -o "$OUT/x/$o" "$src" "$@" >"$OUT/log/build-$o.txt" 2>&1
}
KL=(-ld3d12 -ld3d11 -ldxguid -lsynchronization -lntdll)
build x86_64-w64-mingw32-clang kill-x64.exe arm64-kill-unixcall.c "${KL[@]}"
build i686-w64-mingw32-clang kill-i686.exe arm64-kill-unixcall.c "${KL[@]}"
build aarch64-w64-mingw32-clang kill-a64.exe arm64-kill-unixcall.c "${KL[@]}"
build x86_64-w64-mingw32-clang dualx2.exe arm64-dualx2.c
build x86_64-w64-mingw32-clang hostgrain.exe arm64-hostgrain.c
build x86_64-w64-mingw32-clang swrule.exe arm64-swrule.c -lntdll
build x86_64-w64-mingw32-clang killwake-x64.exe arm64-killwake.c -lsynchronization
build i686-w64-mingw32-clang killwake-i686.exe arm64-killwake.c -lsynchronization
build x86_64-w64-mingw32-clang gdikill-x64.exe gdi-kill-probe.c -lgdi32
build i686-w64-mingw32-clang gdikill-i686.exe gdi-kill-probe.c -lgdi32
build x86_64-w64-mingw32-clang tryfault-x64.exe try-fault-suspend.c -lgdi32 -lntdll
build aarch64-w64-mingw32-clang tryfault-a64.exe try-fault-suspend.c -lgdi32 -lntdll
WL=(-lws2_32 -ladvapi32 -lntdll)
build x86_64-w64-mingw32-clang waitio-x64.exe arm64-waitio.c "${WL[@]}"
build i686-w64-mingw32-clang waitio-i686.exe arm64-waitio.c "${WL[@]}"
build aarch64-w64-mingw32-clang waitio-a64.exe arm64-waitio.c "${WL[@]}"
build x86_64-w64-mingw32-clang mmguard.exe arm64-mmguard.c
build x86_64-w64-mingw32-clang strguard.exe arm64-strguard.c
build aarch64-w64-mingw32-clang unixcall.exe mach9-unixcall.c
# unixcall.exe loads its unix library from beside it by its path: host code, built with the host compiler. Without the
# library the program cannot test anything, so its rows fail as "did not build" then.
if ! ${GATE_HOSTCC:-xcrun clang} -O2 -shared -o "$OUT/x/unixhold.so" "$HERE/mach9-unixhold.c" -framework CoreFoundation >"$OUT/log/build-unixhold.so.txt" 2>&1; then
  rm -f "$OUT/x/unixcall.exe"; echo "unixhold.so did not build (log/build-unixhold.so.txt)" >>"$OUT/log/build-unixcall.exe.txt"; fi

# ---- one Wine run: prints the output, then "rc <n>", "HANG" or "STOPPED" ----
run() { # <prefix> <limit s> <environment words> <program> [args]
  local p=$1 lim=$2 o pid t=0 r ev; read -ra ev <<<"$3"; shift 3
  stopping && { echo STOPPED; return; }; precheck; pressure && { echo STOPPED; return; }
  o=$(mktemp "$OUT/log/run.XXXXXX")
  ( cd "$OUT/x" && exec env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" HOME="$OUT/home" WINEPREFIX="$p" \
      WINEMSYNC=1 WINEDEBUG=-all DXMT_LOG_PATH=none WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe,winedbg.exe=d' ${ev[@]+"${ev[@]}"} \
      "$W/bin/wine" "$@" ) </dev/null >"$o" 2>&1 &
  pid=$!
  while kill -0 $pid 2>/dev/null && [ $t -lt $((lim * 10)) ] && ! stopping; do sleep 0.1; t=$((t + 1)); [ $((t % 10)) != 0 ] || pressure; done
  if kill -0 $pid 2>/dev/null; then server "$p" -k; sleep 0.5; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null; tr -d '\r' <"$o"
    if stopping; then echo STOPPED; else echo HANG; fi
  else wait $pid; r=$?; tr -d '\r' <"$o"; echo "rc $r"; fi
  rm -f "$o"; server "$p" -k; true
}
judge() { # <pass rule> <output>: exit 0 when this run passed (8b and judged have more than two outcomes: see verdict)
  local rule=$1 o=$2 last; last=$(printf '%s\n' "$o" | tail -1)
  case $last in "rc "*) ;; *) return 1;; esac   # HANG or STOPPED
  case $rule in
    rc:*) [ "$last" = "rc ${rule#rc:}" ] ;;
    rcre:*) local n=${rule#rcre:}; [ "$last" = "rc ${n%%:*}" ] && printf '%s\n' "$o" | grep -qE "${n#*:}" ;;
    8a) [ "$last" = "rc 42" ] ;;
    orphan:*) [ "$last" = "rc 42" ] && printf '%s\n' "$o" | grep -q "orphaned heap lock ${rule#orphan:}" ;;
    caught) printf '%s\n' "$o" | grep -q FAIL ;;
    re:*) [ "$last" = "rc 0" ] && printf '%s\n' "$o" | grep -qE "${rule#re:}" && ! printf '%s\n' "$o" | grep -qE 'FAIL|STUCK' ;;
    stale) [ "$last" = "rc 1" ] && printf '%s\n' "$o" | grep -qE '(stale|stuck) [1-9]' ;;  # a clean "done" fails here
    crash) [ "$last" != "rc 0" ] ;;
    *) return 1 ;;
  esac
}
# verdict <pass rule> <output> <marker file or "">: prints this run's verdict word. pass or fail; 8b: pass, windows or
# other; judged: pass, fail or nojudge
verdict() {
  local rule=$1 o=$2 mk=$3 last; last=$(printf '%s\n' "$o" | tail -1)
  case $rule in
    8b) if [ "$last" = "rc 0" ]; then echo pass
        # the positive line only: the negative one reads "no lock owned by the killed thread"
        elif [ "$last" = HANG ] && grep -qE '^W process heap: a lock at \+0x[0-9a-f]+ is owned by the killed thread' "$mk" 2>/dev/null; then echo windows
        else echo other; fi ;;
    judged:*) if [ "$last" = "rc 43" ] && printf '%s\n' "$o" | grep -qE '^[a-z0-9]+: not judged'; then echo nojudge
          elif judge "re:${rule#judged:}" "$o"; then echo pass; else echo fail; fi ;;
    *) if judge "$rule" "$o"; then echo pass; else echo fail; fi ;;
  esac
}

# ---- prefixes: one wineboot, the lanes are copies. Without a prefix nothing below can mean anything: stop here ----
P0=$OUT/pfx0; precheck
pressure && { note "gate: stopped before the first prefix: memory $(cat "$OUT/STOP"), the limit is $PRESSURE (GATE_PRESSURE)"; exit 9; }
( cd "$OUT/x" && env -i PATH=/usr/bin:/bin HOME="$OUT/home" WINEPREFIX="$P0" WINEDEBUG=-all WINEDLLOVERRIDES='mscoree,mshtml=' \
    "$W/bin/wine" wineboot -i </dev/null >"$OUT/log/wineboot.txt" 2>&1 ); server "$P0" -w
if [ ! -s "$P0/drive_c/windows/system32/kernel32.dll" ]; then
  result prefix gate FAIL "wineboot did not make a prefix (log/wineboot.txt); no case was run"; table; exit 1; fi
if [ -n "${GATE_PREFIX_CMD:-}" ] && ! $GATE_PREFIX_CMD "$P0" >"$OUT/log/prefix-cmd.txt" 2>&1 </dev/null; then
  result prefix gate FAIL "GATE_PREFIX_CMD failed (log/prefix-cmd.txt); no case was run"; table; exit 1; fi
for ((j = 1; j < LANES; j++)); do cp -cR "$P0" "$OUT/pfx$j" 2>/dev/null || cp -R "$P0" "$OUT/pfx$j"; done

# ---- run each case ----
while IFS='|' read -r id kind lanes runs lim ev cmd rule; do
  id=${id%% *}; case $id in ''|'#'*) continue;; esac
  [ "$kind" = gate ] && total=$((total + 1))
  want "$id" || continue; [ "$kind" = gate ] || [ "${GATE_INFO:-0}" = 1 ] || continue
  [ "$kind" = gate ] && ran=$((ran + 1))
  read -ra prog <<<"$cmd"; [ -f "$OUT/x/${prog[0]}" ] || { result "$id" "$kind" FAIL "${prog[0]} did not build (log/build-${prog[0]}.txt)"; continue; }
  nl=1; [ "$lanes" = L ] && nl=$LANES; nr=$runs; [ "$runs" = R ] && nr=$REPS
  lanepids=()
  for ((j = 0; j < nl; j++)); do
    # what makes a run unjudgeable is rare and not the row's subject: a lane without a judged run goes on, twice at most
    ( got=0
      for ((i = 0; i < nr || (nr > 0 && got == 0 && i < nr + 2); i++)); do
        stopping && break
        e=$ev; mk=""; [ "$rule" = 8b ] && { mk=$OUT/mk/$id-$j-$i; e="$e KILL2_MARKFILE=$mk"; }
        o=$(run "$OUT/pfx$j" "$lim" "$e" "${prog[@]}")
        stopping && break   # STOPPED, or GATE_PRECHECK said stop inside this run: not a result
        v=$(verdict "$rule" "$o" "$mk"); [ "$v" = nojudge ] || got=1
        case $v in fail|other) { printf '%s\n' "$o"; [ -z "$mk" ] || { echo "-- marker file"; cat "$mk" 2>/dev/null; }; } >"$OUT/log/$id-$v-$j-$i.txt";; esac
        printf '%s\n' "$o" | grep -q 'orphaned heap lock yes' && v="$v orphan"
        echo "$v"
      done ) </dev/null >"$OUT/log/$id.$j.v" &
    lanepids+=($!)
  done
  wait; lanepids=()
  if stopping; then
    why=$(cat "$OUT/STOP"); case $why in
      precheck) note "gate: stopped by GATE_PRECHECK during $id"; table; exit 9;;
      pressure*) note "gate: stopped during $id: memory $why, the limit is $PRESSURE (GATE_PRESSURE)"; table; exit 9;;
    esac
    exit 130; fi
  n=$(count ''); ok=$(count '^pass')
  if [ "$n" = 0 ]; then result "$id" "$kind" FAIL "no run finished"
  elif [ "$rule" = 8b ]; then
    win=$(count '^windows'); oth=$(count '^other')
    if [ "$oth" = 0 ]; then result "$id" "$kind" INFO "$n runs, $win waited on the heap lock the killed thread left (Windows does the same)"
    else result "$id" "$kind" FAIL "$n runs, $oth hung WITHOUT an orphaned heap lock or exited with an error (log/$id-other-*.txt), $win on the orphaned lock"; fi
  elif [ "${rule%%:*}" = judged ]; then
    nj=$(count '^nojudge'); jd=$((n - nj)); x="$nj not judged (runs whose kill left the heap lock owned)"
    if [ "$jd" = 0 ]; then result "$id" "$kind" FAIL "no judged run: $x"
    elif [ "$ok" = "$jd" ]; then result "$id" "$kind" PASS "$ok of $jd judged, $x"
    else result "$id" "$kind" FAIL "$ok of $jd judged runs passed (log/$id-fail-*.txt), $x"; fi
  elif [ "$ok" = "$n" ]; then
    x=""; [ "$rule" = 8a ] && { orph=$(count orphan); x=", $orph with an orphaned heap lock"; [ "$orph" = 0 ] && x="$x (the case was not met in this run)"; }
    result "$id" "$kind" PASS "$n of $n$x"
  else result "$id" "$kind" FAIL "$ok of $n passed (log/$id-fail-*.txt)"; fi
done < <(cases)

table
if [ -n "${GATE_ONLY:-}" ]; then
  [ "$ran" -gt 0 ] || [ ${#summary[@]} -gt 0 ] || { note "partial run: no case matched GATE_ONLY=$GATE_ONLY"; exit 2; }
  note "partial run (GATE_ONLY=$GATE_ONLY): $ran of $total gating cases ran; not a gate pass"
  [ $fails = 0 ] && exit 3; exit 1
fi
[ $fails = 0 ]
