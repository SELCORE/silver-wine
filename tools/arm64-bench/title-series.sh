#!/bin/bash
# title-series.sh <results folder> <run> [<run> ...]: starts the game again and again up to the title screen, samples cpu, memory, fps.
# A run is "name dx seconds [NAME=value ...]", dx is auto, 11 or 12:
#   BENCH_HOME=~/bench ./title-series.sh ~/results "A1 12 180" "B1 12 180 WINENCPU=8" "A2 12 180" "B2 12 180 WINENCPU=8"
# BENCH_HOME: a COPY of the launcher's data folder, never the one you play with. SILVERCTL: the silverctl.sh to use.
# Waits until no Wine and no launcher is up, stops if the launcher is opened. Ctrl+C closes the test game.
fail() { echo "STOPPED: $*"; exit 1; }
[ $# -ge 2 ] || { sed -n '2,6s/^# //p' "$0"; exit 2; }
T="${BENCH_HOME:?set BENCH_HOME to a copy of the data folder}"; T="${T%/}"; R="$1"; shift
S="${SILVERCTL:-/Applications/Silver Palace Launcher.app/Contents/Resources/silverctl.sh}"; TC="${THREADCPU:-$(cd "$(dirname "$0")" && pwd)/threadcpu}"
[ "$(cd "$T" 2>/dev/null && pwd -P)" != "$(cd "$HOME/Library/Application Support/Silver Palace Launcher" 2>/dev/null && pwd -P)" ] || fail "BENCH_HOME is the real data folder (or missing)"
W="$T/wine/wine.app/Contents/SharedSupport/wine/bin/wineserver"; [ -x "$W" ] || W="$T/wine/bin/wineserver"
[ -f "$S" ] || fail "missing: $S"; [ -x "$W" ] || fail "no Wine in $T"; [ -x "$TC" ] || fail "missing: $TC (see README.md)"
ctl() { mkdir -p "$T/home"; env SILVER_HOME="$T" HOME="$T/home" "$@"; }   # [NAME=value ...] /bin/bash silverctl.sh ...
nap() { sleep "$1" & NAP=$!; wait $NAP; NAP=""; }   # ends at once on Ctrl+C
owner_app() { pgrep -f 'MacOS/SilverPalaceLauncher$' >/dev/null; }
others() { ps -axo pid=,command= | grep -E 'SilverPalace(Launcher|Monitor)Global|SilverPalaceClient|MacOS/SilverPalaceLauncher$|wineserver' | grep -vE 'grep|(zsh|bash) -c' | awk '{print $1, $2}' | cut -c1-110; }
clear_wait() { # nothing else up for <s> seconds in a row
  local since said=0; since=$(date +%s)
  while [ $(( $(date +%s)-since )) -lt "$1" ]; do [ -n "$(others)" ] && { since=$(date +%s); [ $said = 0 ] && { echo "waiting since $(date +%T): $(others | head -1)"; said=1; }; }; nap 5; done; }
stopw() { local f; for f in "$T/playtime/watch.pid" "$T/.launcher-keeper.pid"; do [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null; done; WINEPREFIX="$T/prefix" WINEMSYNC=1 "$W" -k; sleep 4; }
shipping() { ps -axo pid=,rss=,command= | grep 'SilverPalaceClient-Win64-Shipping' | grep -vE 'grep|(zsh|bash) -c' | sort -k2 -n | tail -1 | awk '{print $1}'; }
compilers() { ps -axo time=,comm= | grep -E 'MTLCompilerService|WindowServer' | awk '{n=split($1,a,":"); s=0; for(i=1;i<=n;i++)s=s*60+a[i]; sub(/.*\//,"",$2); t[$2]+=s} END{for(k in t)print k,t[k]}'; }
run() { # <name> <dx> <last second> [NAME=value ...]
  local n=$1 dx=$2 END=$3 O="$R/$1" gp t0 k now fine=1; shift 3
  [ -z "$(others)" ] || { echo "$n: something else is up, waiting again"; clear_wait 60; }
  ctl /bin/bash "$S" set dx "$dx" >/dev/null || return 1
  [ "$(grep -E '^tpshell=' "$T/settings.conf" | tail -1)" = tpshell=0 ] || { echo "tpshell is not 0"; return 1; }
  mkdir -p "$O"; cat "$T/wine/.silver-runtime" > "$O/wine.txt"; echo "dx=$dx $*" > "$O/env.txt"; : > "$O/start"
  RUNNING=1; echo "$n starting $(date +%T)"
  ctl "$@" /bin/bash "$S" play > "$O/play.txt" 2>&1 </dev/null & PLAY=$!; wait $PLAY; PLAY=""
  grep -q play_result=ok "$O/play.txt" || { echo "$n: play failed: $(tail -1 "$O/play.txt" | cut -c1-120)"; stopw; RUNNING=0; return 1; }
  t0=$(date +%s); echo "$t0" > "$O/t0"; gp=$(shipping); [ -n "$gp" ] || { echo "$n: no game process found"; stopw; RUNNING=0; return 1; }
  for k in $(seq 5 5 "$END"); do
    now=$(date +%s); [ "$now" -lt $((t0+k)) ] && nap $((t0+k-now))
    owner_app && { echo "$n: the launcher was opened at +$k s"; fine=2; break; }
    kill -0 "$gp" 2>/dev/null || { echo "$n: game gone at +$k s"; echo "gone $k" > "$O/gone.txt"; break; }
    echo "$k $(ps -o %cpu=,rss= -p "$gp" | awk '{print $1,int($2/1024)}') cpu=$(ps -o time= -p "$gp" | tr -d ' ') load=$(sysctl -n vm.loadavg | cut -d' ' -f2)" >> "$O/samples.txt"
    case $k in 60) compilers > "$O/proc-60.txt"; "$TC" "$gp" 120 "$O/threads.txt" & TH=$! ;; 180) compilers > "$O/proc-180.txt" ;; esac
  done
  [ $fine = 1 ] && [ "$END" -lt 180 ] && [ -n "$TH" ] && kill $TH 2>/dev/null
  [ -n "$TH" ] && { wait $TH; TH=""; }
  stopw; RUNNING=0
  find "$T/logs" -type f -name 'launcher-*.log' -newer "$O/start" -exec cp {} "$O/" \;
  echo "$n done $(date +%T)"; [ $fine != 2 ]
}
byhand() { local p; trap '' INT TERM; for p in $NAP $PLAY $TH; do kill "$p" 2>/dev/null; done; [ $RUNNING = 1 ] && { echo "interrupted, closing the test game"; stopw; }; echo "stopped by hand $(date +%T)"; exit 130; }
RUNNING=0; NAP=""; PLAY=""; TH=""; mkdir -p "$R"; trap byhand INT TERM
caffeinate -i -w $$ &
echo "keep the game window uncovered (the fps log stops when it is covered) and don't click in it"
clear_wait 60; i=0
for r in "$@"; do
  read -ra a <<< "$r"; [ ${#a[@]} -ge 3 ] || fail "a run needs: name dx seconds"
  [ $i = 0 ] || nap 60; i=$((i+1)); echo "run $i of $#"; run "${a[@]}" || fail "after $i of $#"
done
ctl /bin/bash "$S" set dx auto >/dev/null; echo "all done $(date +%T)"
