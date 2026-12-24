#!/bin/bash
# Tests the part check of build-wine-arm64.sh's package step: a package must not be made while our DXMT, FEX or
# driver build is missing or left from another source (a6-beta16's first package had Mach9's FEX in it, because
# the fex step had failed and package took that for "no FEX of ours wanted").
# The functions and the lines of cmd_package that call them are taken from the script as text, and run on three
# tiny local repositories in place of DXMT, FEX and Mesa: no build, no network, any OS with git and patch.
# The line that hashes the Mach9 bundle again before it is unpacked is tested the same way, on a small file.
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
HERE="$T/repo/runtime"; UPSTREAM="$HERE/../patches/arm64/upstream"; OWN="$HERE/../patches/arm64/own"; AWORK="$T/work"
ROOT="$AWORK/root"; DXMT_SILVER="$AWORK/dxmt-silver"; DXMT_OUT="$AWORK/dxmt-out"; ARM64_DXMT_EDITS=""
FEX_SRC_SILVER="$AWORK/fex-src"; FEX_SILVER="$AWORK/fex-silver"; FEX_PATCHES="$HERE/../patches/arm64/fex"
MESA_SILVER="$AWORK/mesa-silver"; MESA_OUT="$AWORK/mesa-build/dist"; MESA_REPO="$T/no-such-repository"
BASE_URL="https://no-such-host.invalid/base.tar.xz"; BASE_SHA256=""; check=parts

fn() { sed -n "/^$1() {/,/^}/p" "$S"; }   # a function of the script, as text, up to its "}" line
# Never "run ... ||" or "if run": bash ignores set -e in everything called from there, and the script's lines would
# go on past a command that failed, which is not how they run in the script.
run() { # <function> [args]: in the script's shell mode, with the script's functions; output in $T/out
  ( set -euo pipefail
    # die is one line; apply_upstream is too, and what fn gives for it goes on through apply_own and apply_files
    eval "$(grep -e '^die() {' -e '^sha_of() {' "$S"; fn apply_upstream; fn silver_commit; fn dxmt_source; fn fex_source; fn mesa_source; fn part_current)"
    edit() { [ "$1" != broken ]; }   # the script's edit runs functions of build-wine.sh; here one name fails
    # cmd_package's lines from its first part check to its last
    parts() { eval "$(fn cmd_package | sed -n '/^  part_current dxmt /,/^  part_current mesa /p')"; }
    bundle() { eval "$(fn cmd_package | grep -F 'is not the pinned file')"; }   # and its line about the bundle
    "$@" ) >"$T/out" 2>&1
}
change() { # <file of the patch> <a|b|c>: a patch that sets one file of the tiny source to 2, for patch and git apply
  mkdir -p "${1%/*}"
  printf 'x\nfrom nowhere\n---\ndiff --git a/src/%s.c b/src/%s.c\n--- a/src/%s.c\n+++ b/src/%s.c\n@@ -1 +1 @@\n-int v = 1;\n+int v = 2;\n' \
    "$2" "$2" "$2" "$2" >"$1"
}
setup() { # three source clones at a first commit, one patch each for DXMT (from others, ours) and FEX, none for Mesa
  local r f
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
    run "${p}_source"
    [ $? = 0 ] || { echo "selftest: ${p}_source failed"; cat "$T/out"; exit 2; }
    mkdir -p "$d"; git -C "$r" rev-parse silver >"$d/COMMIT"
  done
}
want() { # <scenario> <exit wanted> [<text wanted>]: runs the part checks (or what $check names)
  local rc
  run "$check"; rc=$?
  if [ "$rc" = "$2" ] && { [ -z "${3:-}" ] || grep -qF -- "$3" "$T/out"; }; then echo "selftest $1: ok"
  else echo "selftest $1: exit $rc, wanted $2${3:+ and \"$3\"}; the output:"; sed 's/^/    /' "$T/out"; bad=1; fi
}
also() { # <scenario> <what is wrong otherwise> <command...>: one more thing that must hold
  local name="$1" why="$2"; shift 2
  if "$@"; then echo "selftest $name: ok"; else echo "selftest $name: $why"; bad=1; fi
}
state() { local r; for r in "$DXMT_SILVER" "$FEX_SRC_SILVER" "$MESA_SILVER"; do git -C "$r" rev-parse HEAD silver; git -C "$r" status --porcelain; done; }
untouched() { [ "$(state)" = "$before" ] && [ ! -e "$AWORK/part-check" ]; }
no_download() { ! grep -q "no-such-repository" "$T/out"; }
other() { echo "the $1 build in $2 is of another source than this script makes (run $1 again)"; }

setup; build dxmt fex mesa
before="$(state)"
want all-built 0
also clones-untouched "the check moved a source clone the build steps use, or left its own clone behind" untouched
# made again under another clock: the dates of the commit are the script's, so the id is the same
export GIT_AUTHOR_DATE=2001-01-01T00:00:00Z GIT_COMMITTER_DATE=2001-01-01T00:00:00Z
want other-clock 0
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE

rm -rf "$FEX_SILVER"; mkdir -p "$FEX_SILVER"   # as the fex step leaves it when its build fails
want fex-failed 1 "no fex build in $FEX_SILVER (run fex)"
build fex; rm "$DXMT_OUT/COMMIT"
want dxmt-missing 1 "no dxmt build in $DXMT_OUT (run dxmt)"
build dxmt; rm "$MESA_OUT/COMMIT"
want mesa-missing 1 "no mesa build in $MESA_OUT (run mesa)"
build mesa
want built-again 0

echo 'int v = 3;' >"$FEX_SRC_SILVER/src/c.c"   # a change tried by hand in the clone, in no patch and in no build
want hand-edit 0
also hand-edit-kept "the check threw the hand-made change away" grep -q 'v = 3' "$FEX_SRC_SILVER/src/c.c"

change "$FEX_PATCHES/0002-b.patch" b
want fex-patch-added 1 "$(other fex "$FEX_SILVER")"
build fex
want fex-rebuilt 0
change "$OWN/dxmt/0002-a.patch" a   # the file 0001-a of the other folder already changed: does not fit
want dxmt-patch-unfit 1 "own/dxmt/0002-a.patch does not fit"
also dxmt-patch-unfit-said "the line that names the step is missing" grep -qF "the dxmt source could not be made again" "$T/out"
rm "$OWN/dxmt/0002-a.patch"; change "$OWN/dxmt/0002-c.patch" c
want dxmt-patch-added 1 "$(other dxmt "$DXMT_OUT")"
rm "$OWN/dxmt/0002-c.patch"; change "$UPSTREAM/dxmt/0001-a.patch" b; change "$OWN/dxmt/0001-b.patch" a
want dxmt-same-source 0   # the two changes swapped between the folders: the same source, the same build
# a step of the source that fails without a word of its own: everything after it would still run and give the
# very id of the build, if the shell did not stop there
ARM64_DXMT_EDITS=broken
want dxmt-source-broken 1 "the dxmt source could not be made again"
ARM64_DXMT_EDITS=""

change "$HERE/../patches/arm64/mesa/0001-a.patch" a
want mesa-patch-added 1 "$(other mesa "$MESA_OUT")"
rm "$HERE/../patches/arm64/mesa/0001-a.patch"
pin="$MESA_KK_REV"; MESA_KK_REV=0123456789abcdef0123456789abcdef01234567
want mesa-other-pin 1 "$(other mesa "$MESA_OUT")"
also mesa-other-pin-offline "the refusal began with a download of the other pin" no_download
MESA_KK_REV="$pin"; ref="$FEX_REF"; FEX_REF=0123456789abcdef0123456789abcdef01234567
want fex-other-pin 1 "$(other fex "$FEX_SILVER")"
FEX_REF="$ref"
want all-built-still 0

# the Mach9 bundle in the cache: only the pinned file is unpacked
check=bundle; mkdir -p "$AWORK/cache"; echo "the bundle" >"$AWORK/cache/base.tar.xz"
run sha_of "$AWORK/cache/base.tar.xz"; BASE_SHA256="$(cat "$T/out")"
[ ${#BASE_SHA256} = 64 ] || { echo "selftest: the script's sha_of gave no sha256 here"; exit 2; }
want bundle-pinned 0
echo "another file" >"$AWORK/cache/base.tar.xz"
want bundle-other 1 "the Mach9 bundle in $AWORK/cache is not the pinned file (run fetch)"
rm "$AWORK/cache/base.tar.xz"
want bundle-missing 1 "the Mach9 bundle in $AWORK/cache is not the pinned file (run fetch)"

# in the script's text: the three parts go in without a condition, and the checks come before anything is staged
p="$(fn cmd_package)"
n=0; for l in '  package_dxmt "$lib"' '  package_fex "$lib"' '  package_mesa "$tree/lib/external"'; do
  [ "$(printf '%s\n' "$p" | grep -cxF -- "$l")" = 1 ] && n=$((n + 1))
done
line() { printf '%s\n' "$p" | grep -n -- "$1" | cut -d: -f1; }
a="$(line '^  part_current mesa ')"; h="$(line 'is not the pinned file')"; b="$(line '^  rm -rf "\$pkg"')"
if [ "$n" = 3 ] && [ -n "$a" ] && [ -n "$h" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && [ "$h" -lt "$b" ]; then echo "selftest script-lines: ok"
else echo "selftest script-lines: a part is packaged under a condition ($n of 3 plain lines), or the checks are not before the staging"; bad=1; fi

if [ "$bad" = 0 ]; then echo "selftest: all ok"; else echo "selftest: FAILED"; fi
exit "$bad"
