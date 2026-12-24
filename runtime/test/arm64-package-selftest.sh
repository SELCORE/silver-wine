#!/bin/bash
# Tests the part check of build-wine-arm64.sh's package step: a package must not be made while our DXMT, FEX or
# driver build is missing or left from another source (a6-beta16's first package had Mach9's FEX in it, because
# the fex step had failed and package took that for "no FEX of ours wanted").
# The functions and the lines of cmd_package that call them are taken from the script as text, and run on three
# tiny local repositories in place of DXMT, FEX and Mesa: no build, no network, any OS with git and patch.
# usage: runtime/test/arm64-package-selftest.sh      exit 0: every scenario ok, 1: one failed, 2: cannot run
# shellcheck disable=SC2034  # the names set here are read by the script's functions, which run through eval
set -u
S="$(cd "$(dirname "$0")" && pwd)/../build-wine-arm64.sh"
[ -f "$S" ] || { echo "selftest: no build-wine-arm64.sh next to runtime/test"; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/pkgst.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
bad=0
G="git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c init.defaultBranch=main"

# the script's names, pointing into $T
HERE="$T/repo/runtime"; UPSTREAM="$HERE/../patches/arm64/upstream"; OWN="$HERE/../patches/arm64/own"; AWORK="$T/work"; ROOT="$AWORK/root"
DXMT_SILVER="$AWORK/dxmt-silver"; DXMT_OUT="$AWORK/dxmt-out"; ARM64_DXMT_EDITS=""
FEX_SRC_SILVER="$AWORK/fex-src"; FEX_SILVER="$AWORK/fex-silver"; FEX_PATCHES="$HERE/../patches/arm64/fex"
MESA_SILVER="$AWORK/mesa-silver"; MESA_OUT="$AWORK/mesa-build/dist"; MESA_PIN_NOTE="$AWORK/mesa-build.pin"
MESA_REPO="$T/no-such-repository"

fn() { sed -n "/^$1() {/,/^}/p" "$S"; }   # a function of the script, as text
# cmd_package's lines from its first part check to its last
checks() { fn cmd_package | sed -n '/^  part_current dxmt /,/^  part_current mesa /p'; }
run() { # <function> [args]: in the script's shell mode, with the script's functions; output in $T/out
  ( set -euo pipefail
    die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
    eval "$(fn apply_upstream; fn dxmt_source; fn fex_source; fn mesa_source; fn part_current)"
    parts() { eval "$(checks)"; }
    "$@" ) >"$T/out" 2>&1
}
change() { # <file of the patch> <a|b|c>: a patch that sets one file of the tiny source to 2, for patch and git apply
  mkdir -p "${1%/*}"
  printf 'x\nfrom nowhere\n---\ndiff --git a/src/%s.c b/src/%s.c\n--- a/src/%s.c\n+++ b/src/%s.c\n@@ -1 +1 @@\n-int v = 1;\n+int v = 2;\n' \
    "$2" "$2" "$2" "$2" >"$1"
}
setup() { # three source clones at a first commit, one patch each for DXMT (from others, ours) and FEX, none for Mesa
  local r
  rm -rf "$T/work" "$T/repo"; mkdir -p "$HERE" "$HERE/../patches/arm64/mesa"
  for r in "$DXMT_SILVER" "$FEX_SRC_SILVER" "$MESA_SILVER"; do
    mkdir -p "$r/src"
    ( cd "$r" && $G init -q . && for f in a b c; do echo 'int v = 1;' >src/$f.c; done && $G add . && $G commit -q -m first ) || exit 2
  done
  DXMT_REF="$(git -C "$DXMT_SILVER" rev-parse HEAD)"; FEX_REF="$(git -C "$FEX_SRC_SILVER" rev-parse HEAD)"
  MESA_KK_REV="$(git -C "$MESA_SILVER" rev-parse HEAD)"
  change "$UPSTREAM/dxmt/0001-a.patch" a; change "$OWN/dxmt/0001-b.patch" b
  change "$FEX_PATCHES/0001-a.patch" a
}
build() { # <part>...: what a good run of the part's step leaves behind
  local p d r
  for p in "$@"; do
    case "$p" in
      dxmt) d="$DXMT_OUT"; r="$DXMT_SILVER" ;;
      fex) d="$FEX_SILVER"; r="$FEX_SRC_SILVER" ;;
      mesa) d="$MESA_OUT"; r="$MESA_SILVER" ;;
    esac
    run "${p}_source" || { echo "selftest: ${p}_source failed"; cat "$T/out"; exit 2; }
    mkdir -p "$d"; git -C "$r" rev-parse silver >"$d/COMMIT"
    [ "$p" != mesa ] || echo "$MESA_KK_REV" >"$MESA_PIN_NOTE"
  done
}
want() { # <scenario> <exit wanted> [<text wanted>], right after run
  local rc=$?
  if [ "$rc" = "$2" ] && { [ -z "${3:-}" ] || grep -qF -- "$3" "$T/out"; }; then echo "selftest $1: ok"
  else echo "selftest $1: exit $rc, wanted $2${3:+ and \"$3\"}; the output:"; sed 's/^/    /' "$T/out"; bad=1; fi
}

state() { for r in "$DXMT_SILVER" "$FEX_SRC_SILVER" "$MESA_SILVER"; do git -C "$r" rev-parse HEAD silver; git -C "$r" status --porcelain; done; }
setup; build dxmt fex mesa
before="$(state)"
run parts; want all-built 0
if [ "$(state)" = "$before" ] && [ ! -e "$AWORK/part-check" ]; then echo "selftest clones-untouched: ok"
else echo "selftest clones-untouched: the check moved a source clone the build steps use, or left its own clone behind"; bad=1; fi
sleep 1; run parts; want a-second-later 0   # the source made again a second later has the same commit id

rm -rf "$FEX_SILVER"; mkdir -p "$FEX_SILVER"   # as the fex step leaves it when its build fails
run parts; want fex-failed 1 "no fex build in $FEX_SILVER (run fex)"
build fex; rm "$DXMT_OUT/COMMIT"
run parts; want dxmt-missing 1 "no dxmt build in $DXMT_OUT (run dxmt)"
build dxmt; rm "$MESA_OUT/COMMIT"
run parts; want mesa-missing 1 "no mesa build in $MESA_OUT (run mesa)"
build mesa
run parts; want built-again 0

echo 'int v = 3;' >"$FEX_SRC_SILVER/src/c.c"   # a change tried by hand in the clone, in no patch and in no build
run parts; want hand-edit 0
if grep -q 'v = 3' "$FEX_SRC_SILVER/src/c.c"; then echo "selftest hand-edit-kept: ok"
else echo "selftest hand-edit-kept: the check threw the hand-made change away"; bad=1; fi
git -C "$FEX_SRC_SILVER" checkout -q -- src/c.c

change "$FEX_PATCHES/0002-b.patch" b
run parts; want fex-patch-added 1 "the fex build in $FEX_SILVER is of another source"
build fex
run parts; want fex-rebuilt 0
change "$OWN/dxmt/0002-a.patch" a   # the file 0001-a of the other folder already changed: does not fit
run parts; want dxmt-patch-unfit 1 "own/dxmt/0002-a.patch does not fit"
grep -qF "the dxmt source could not be made again" "$T/out" || { echo "selftest dxmt-patch-unfit: the second line is missing"; bad=1; }
rm "$OWN/dxmt/0002-a.patch"; change "$OWN/dxmt/0002-c.patch" c
run parts; want dxmt-patch-added 1 "the dxmt build in $DXMT_OUT is of another source"
rm "$OWN/dxmt/0002-c.patch"; change "$UPSTREAM/dxmt/0001-a.patch" b; change "$OWN/dxmt/0001-b.patch" a
run parts; want dxmt-same-source 0   # the two changes swapped between the folders: the same source, the same build

setup; build dxmt fex mesa
change "$HERE/../patches/arm64/mesa/0001-a.patch" a
run parts; want mesa-patch-added 1 "the mesa build in $MESA_OUT is of another source"
rm "$HERE/../patches/arm64/mesa/0001-a.patch"
pin="$MESA_KK_REV"; MESA_KK_REV=0123456789abcdef0123456789abcdef01234567
run parts; want other-pin 1 "is not built from Mesa $MESA_KK_REV (run mesa again)"
MESA_KK_REV="$pin"; rm "$MESA_PIN_NOTE"
run parts; want no-pin-note 1 "is not built from Mesa $MESA_KK_REV (run mesa again)"

# in the script's text: the three parts go in without a condition, and the checks come before anything is staged
p="$(fn cmd_package)"
n=0; for l in '  package_dxmt "$lib"' '  package_fex "$lib"' '  package_mesa "$tree/lib/external"'; do
  [ "$(printf '%s\n' "$p" | grep -cxF -- "$l")" = 1 ] && n=$((n + 1))
done
a="$(printf '%s\n' "$p" | grep -n '^  part_current mesa ' | cut -d: -f1)"; b="$(printf '%s\n' "$p" | grep -n '^  rm -rf "\$pkg"' | cut -d: -f1)"
if [ "$n" = 3 ] && [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then echo "selftest script-lines: ok"
else echo "selftest script-lines: a part is packaged under a condition ($n of 3 plain lines), or the checks are not before the staging"; bad=1; fi

if [ "$bad" = 0 ]; then echo "selftest: all ok"; else echo "selftest: FAILED"; fi
exit "$bad"
