#!/bin/bash
# Tests the part check of build-wine-arm64.sh's package step: a package must not be made while our DXMT, FEX or
# driver build is missing or left from another source (a6-beta16's first package had Mach9's FEX in it, because
# the fex step had failed and package took that for "no FEX of ours wanted").
# The functions and the lines of cmd_package that call them are taken from the script as text, and run on three
# tiny local repositories in place of DXMT, FEX and Mesa: no build, no network, any OS with git and patch.
# The line that hashes the Mach9 bundle again before it is unpacked is tested the same way, on a small file, and
# the Wine part on a tiny repository in place of Wine: the list of changed modules with its check
# (ARM64_ALSO_BUILT), the tree against what the patch step makes now (the script's own cmd_patch runs), the
# tree against the time of its build, and the copy of one module's files.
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
PATCHES="$T/endfield"; WORK="$T/w"; SILVER_ARM64_REV="a-name"; ARM64_PATCHES=""; ARM64_EDITS=""; ARM64_FIXUPS=""; PM=""

fn() { sed -n "/^$1() {/,/^}/p" "$S"; }   # a function of the script, as text, up to its "}" line
# Never "run ... ||" or "if run": bash ignores set -e in everything called from there, and the script's lines would
# go on past a command that failed, which is not how they run in the script.
# die, sha_of and say are one line each; apply_upstream is too, and what fn gives for it goes on through apply_own and apply_files
FUNCS="$(grep -e '^die() {' -e '^sha_of() {' -e '^say() {' "$S"; for f in apply_upstream silver_commit dxmt_source fex_source mesa_source \
           part_current changed_modules patch_list export_step cmd_patch patches_pinned wine_tree_id wine_current package_module; do fn "$f"; done)"
run() { # <function> [args]: in the script's shell mode, with the script's functions; output in $T/out
  ( set -euo pipefail
    eval "$FUNCS"
    # the script's edit runs functions of build-wine.sh: here one name fails, and any other leaves its name in the file
    edit() { [ "$1" != broken ] || return 1; [ -d "$2" ] || echo "/* $1 */" >>"$2"; }
    fix_one() { echo "/* fixed */" >>"$SRC/dlls/c/z.c"; }   # in place of a function of ARM64_FIXUPS
    # cmd_package's lines from its first part check to its last
    parts() { eval "$(fn cmd_package | sed -n '/^  part_current dxmt /,/^  part_current mesa /p')"; }
    bundle() { eval "$(fn cmd_package | grep -F 'is not the pinned file')"; }   # and its line about the bundle
    modules() { local m; m="$(changed_modules)"; echo $m; }                      # as cmd_package takes them, on one line
    dxmt_later() { eval "$(fn cmd_package | grep -F 'run dxmt again')"; }        # its line about the order of the two builds
    built() { eval "$(fn cmd_package | sed -n '/^  \[ -z "\$(find /,/run build again/p')"; }   # its two lines about the build's time
    module() { package_module "$PM" "$T/pm/tree" "$T/pm/inst"; }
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
want() { # <scenario> <exit wanted> [<text wanted> | =<the whole output wanted>]: runs the part checks (or what $check names)
  local rc t="${3:-}"
  run "$check"; rc=$?
  if [ "$rc" = "$2" ] && case "$t" in "") true ;; =*) [ "$(cat "$T/out")" = "${t#=}" ] ;; *) grep -qF -- "$t" "$T/out" ;; esac
  then echo "selftest $1: ok"
  else echo "selftest $1: exit $rc, wanted $2${3:+ and \"$3\"}; the output:"; sed 's/^/    /' "$T/out"; bad=1; fi
}
also() { # <scenario> <what is wrong otherwise> <command...>: one more thing that must hold
  local name="$1" why="$2"; shift 2
  if "$@"; then echo "selftest $name: ok"; else echo "selftest $name: $why"; bad=1; fi
}
state() { local r; for r in "$DXMT_SILVER" "$FEX_SRC_SILVER" "$MESA_SILVER"; do git -C "$r" rev-parse HEAD silver; git -C "$r" status --porcelain; done; }
untouched() { [ "$("$1")" = "$before" ] && [ ! -e "$AWORK/part-check" ]; }   # <the function that gave $before>
no_download() { ! grep -q "no-such-repository" "$T/out"; }
other() { echo "the $1 build in $2 is of another source than this script makes (run $1 again)"; }

setup; build dxmt fex mesa
before="$(state)"
want all-built 0
also clones-untouched "the check moved a source clone the build steps use, or left its own clone behind" untouched state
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

# the modules to package: a tiny Wine with a module (a) whose sources another one (b) is built from too, a
# module of its own (c), the server, two headers and a file right under dlls/
check=modules; SRC="$T/wine"; mkdir -p "$SRC/dlls/a" "$SRC/dlls/b" "$SRC/dlls/c" "$SRC/programs/p" "$SRC/server" "$SRC/include"
( cd "$SRC" && $G init -q . && for f in dlls/a/x.c dlls/b/y.c dlls/c/w.c dlls/c/z.c programs/p/p.c server/s.c server/protocol.def include/h.h include/hxh include/k.h dlls/top.txt h.h configure; do echo 1 >"$f"; done &&
  printf 'MODULE = b.dll\nPARENTSRC    = ../a\n' >dlls/b/Makefile.in && echo 1 >dlls/c/gen.c && echo gen.c >.gitignore &&
  $G add -f . && $G commit -q -m first ) || exit 2   # gen.c: a file of the commit that an ignore rule names
WINE_REV="$(git -C "$SRC" rev-parse HEAD)"
touched() { # <path>...: the tree with only these changed or new
  git -C "$SRC" checkout -q -f "$WINE_REV" && git -C "$SRC" clean -qfdx || exit 2
  for f in "$@"; do echo 2 >"$SRC/$f"; done
}
listed() { # <path> <module>...: the line of ARM64_ALSO_BUILT for the path as it is in the tree now
  local path="$1" t; shift
  run wine_tree_id "$SRC"; t="$(cat "$T/out")"
  echo "$path $(git -C "$SRC" rev-parse "$t:$path") $*"
}
unlisted() { echo "$1 is changed and ARM64_ALSO_BUILT does not say which modules built from it are packaged (its id now: "; }
ARM64_ALSO_BUILT=""
touched server/s.c dlls/c/z.c dlls/c/w.c
want modules-own-folders 0 "=c wineserver"
touched programs/p/p.c dlls/c/z.c
want modules-and-a-program 0 "=c p.exe"
touched dlls/c/new.c   # a file git does not know yet counts too
want modules-of-a-new-file 0 "=c"
touched
want nothing-changed 1 "the Wine tree in $SRC has no change"
touched dlls/c/z.c server/protocol.def
want protocol-changed 1 "the patches change the server protocol: every module would have to be replaced"
touched include/h.h; ARM64_ALSO_BUILT="$(listed include/h.h c wineserver)"
want modules-of-a-header 0 "=c wineserver"
echo 3 >"$SRC/include/h.h"   # changed again after its line was written
want header-changed-since-its-line 1 "$(unlisted include/h.h)"
touched dlls/c/z.c include/k.h
want header-unlisted 1 "$(unlisted include/k.h)"
touched include/hxh   # "include/h.h" read as a pattern would take this for listed
want header-like-a-listed-one 1 "$(unlisted include/hxh)"
touched h.h   # the end of a listed path
want header-ending-like-a-listed-one 1 "$(unlisted h.h)"
touched include/new.h
want header-new-and-unlisted 1 "$(unlisted include/new.h)"
touched dlls/top.txt
want file-in-no-module 1 "$(unlisted dlls/top.txt)"
touched dlls/c/z.c; ARM64_ALSO_BUILT=""
want shared-sources-untouched 0 "=c"
touched dlls/a/x.c
want shared-sources-unlisted 1 "$(unlisted dlls/a)"
ARM64_ALSO_BUILT="$(listed dlls/a b)"
want modules-of-shared-sources 0 "=a b"
echo 3 >"$SRC/dlls/a/x.c"
want shared-sources-changed-since-their-line 1 "$(unlisted dlls/a)"
ARM64_ALSO_BUILT="dlls/ab ${ARM64_ALSO_BUILT#* }"   # the same line for another folder that begins the same
touched dlls/a/x.c
want shared-sources-like-a-listed-one 1 "$(unlisted dlls/a)"
# the table itself: a line for a module's own folder, one that names no module, one for a path that is gone, and
# lines that are there twice or that nothing reads
ARM64_ALSO_BUILT=""; touched server/s.c
want modules-of-the-server-alone 0 "=wineserver"
touched dlls/c/z.c; ARM64_ALSO_BUILT="$(listed dlls/c extra)"
want line-for-a-module-folder 0 "=c extra"
touched include/h.h dlls/c/z.c; ARM64_ALSO_BUILT="$(listed include/h.h)"; ARM64_ALSO_BUILT="${ARM64_ALSO_BUILT% }"
want line-with-no-module 0 "=c"
ARM64_ALSO_BUILT="$(listed include/h.h c)"$'\n'"$(listed include/h.h wineserver)"
want line-twice 1 "ARM64_ALSO_BUILT has 2 lines for include/h.h"
touched dlls/c/z.c server/s.c; ARM64_ALSO_BUILT="$(listed server/s.c extra)"
want line-nothing-reads 1 "ARM64_ALSO_BUILT has a line for server/s.c, which nothing reads"
ARM64_ALSO_BUILT="$(listed include/h.h extra)"   # a header no patch changes
want line-for-an-unchanged-path 1 "ARM64_ALSO_BUILT has a line for include/h.h, which nothing reads"
touched dlls/c/z.c; rm "$SRC/include/k.h"; ARM64_ALSO_BUILT=""
want header-gone-and-unlisted 1 "$(unlisted include/k.h)deleted)"
ARM64_ALSO_BUILT="include/k.h deleted extra"
want header-gone 0 "=c extra"

# the Wine tree against what the patch step makes now. the step itself runs: a patch of each kind, an edit, a fixup
onefile() { # <file of the patch> <path in the tree> <new content>: a patch for patch -p1 that sets a file of one line
  mkdir -p "${1%/*}"; printf -- '--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-1\n+%s\n' "$2" "$2" "$3" >"$1"
}
mkdir -p "$PATCHES" "$HERE"; printf '#!/bin/bash\necho "what the edit does"\n' >"$HERE/build-wine.sh"; chmod +x "$HERE/build-wine.sh"
onefile "$PATCHES/patches/x64/0001-z.patch" dlls/c/z.c x64
( cd "$PATCHES" && $G init -q . && $G add . && $G commit -q -m patches ) || exit 2
ENDFIELD_REV="$(git -C "$PATCHES" rev-parse HEAD)"; ARM64_PATCHES="0001-*.patch"
onefile "$UPSTREAM/wine/0001-w.patch" dlls/c/w.c theirs; onefile "$OWN/wine/0001-s.patch" server/s.c ours
ARM64_EDITS="an_edit dlls/a/x.c"; ARM64_FIXUPS="fix_one|a fixup"
patched() { # the tree as fetch and patch leave it
  touched
  run cmd_patch
  [ $? = 0 ] || { echo "selftest: cmd_patch failed on the tiny tree"; cat "$T/out"; exit 2; }
}
# the step's own stop at its end: the edit changes dlls/a, and no line says yet what is built from it as it is then
check=cmd_patch; touched; ARM64_ALSO_BUILT=""
want patch-stops-at-an-unlisted-path 1 "$(unlisted dlls/a)"
ARM64_ALSO_BUILT="$(listed dlls/a b)"
differs() { echo "is not what the patch step makes now (run fetch, patch and build again); it differs in: $1 "; }
wine_state() { git -C "$SRC" status --porcelain --untracked-files=all; cat "$SRC/dlls/c/z.c" "$SRC/dlls/a/x.c" "$SRC/.silver-arm64"; }
check=wine_current; patched; before="$(wine_state)"
want wine-as-patched 0
also wine-tree-untouched "the check changed the tree, or left its own checkout behind" untouched wine_state
also wine-every-kind-applied "a patch, the edit or the fixup did not get into the tiny tree" eval \
  '[ "$(cat "$SRC/dlls/c/z.c" "$SRC/dlls/c/w.c" "$SRC/server/s.c" "$SRC/dlls/a/x.c" | tr "\n" " ")" = "x64 /* fixed */ theirs ours 1 /* an_edit */ " ]'
# a step that changes no Wine patch keeps the tree: the name in the record is not compared
SILVER_ARM64_REV="another-name" want wine-under-another-name 0
mkdir -p "$T/exp"   # the check must not write patch files as an export run would
SILVER_EXPORT="$T/exp" want wine-no-export 0
also wine-no-export-files "the check wrote into the export folder" eval '[ -z "$(ls -A "$T/exp")" ]'
( cd "$SRC" && $G commit -q --allow-empty -m "a commit on top" ) || exit 2   # the same files, another commit
want wine-commit-on-top 1 "the Wine tree in $SRC is not at the pinned commit (run fetch)"
git -C "$SRC" checkout -q "$WINE_REV" || exit 2
onefile "$OWN/wine/0002-y.patch" dlls/b/y.c more   # a patch added after the step ran
want wine-patch-added 1 "$(differs dlls/b/y.c)"
rm "$OWN/wine/0002-y.patch"; mv "$OWN/wine/0001-s.patch" "$T/kept.patch"; onefile "$OWN/wine/0001-y.patch" dlls/b/y.c more
want wine-patch-swapped 1 "$(differs "dlls/b/y.c server/s.c")"
rm "$OWN/wine/0001-y.patch"; mv "$T/kept.patch" "$OWN/wine/0001-s.patch"
echo "by hand" >>"$SRC/dlls/c/w.c"
want wine-hand-edit 1 "$(differs dlls/c/w.c)"
patched; echo "by hand" >>"$SRC/dlls/c/gen.c"
want wine-hand-edit-of-an-ignored-file 1 "$(differs dlls/c/gen.c)"
patched; echo new >"$SRC/dlls/c/new.c"   # a file git does not know yet
want wine-new-file 1 "$(differs dlls/c/new.c)"
rm "$SRC/dlls/c/new.c"
# more names than a pipe holds: the line that cuts the list to five must not end the run without the message
for n in 0 1 2; do seq 1000 1999 | while read -r k; do echo new >"$SRC/dlls/c/a-new-file-with-quite-a-long-name-$n$k.c"; done; done
want wine-many-new-files 1 "is not what the patch step makes now (run fetch, patch and build again); it differs in: dlls/c/a-new-file-"
patched
onefile "$OWN/wine/0002-s.patch" server/s.c again   # server/s.c is no longer "1" there: does not fit
want wine-patch-unfit 1 "own/wine/0002-s.patch does not fit"
also wine-patch-unfit-said "the line that names the step is missing" grep -qF "the patch step could not be run again" "$T/out"
# and a step that fails without a word. it is one more edit, after the one the tree has: were its failure not
# seen, the step would go on to the very tree that is there, and the check would pass
rm "$OWN/wine/0002-s.patch"
ARM64_EDITS="$ARM64_EDITS"$'\n'"broken dlls/c/z.c" want wine-edit-broken 1 "the patch step could not be run again"
ENDFIELD_REV=0123456789abcdef0123456789abcdef01234567 want wine-x64-patches-other-pin 1 "the patches in $PATCHES are not the pinned ones (run fetch)"
onefile "$PATCHES/patches/x64/0001-z.patch" dlls/c/z.c edited
want wine-x64-patches-edited 1 "the patches in $PATCHES are not the pinned ones (run fetch)"
git -C "$PATCHES" checkout -q -f .; echo stray >"$PATCHES/.DS_Store"
want wine-x64-patches-stray-file 1 "the patches in $PATCHES are not the pinned ones (run fetch)"
rm "$PATCHES/.DS_Store"
also wine-nothing-left "a check that stopped left its checkout behind" eval '[ ! -e "$AWORK/part-check" ] && [ ! -e "$AWORK/tree-id.index" ]'
mkdir -p "$AWORK/part-check/dlls/c"; echo stale >"$AWORK/part-check/dlls/c/stale.c"   # as a run that was killed leaves it
want wine-as-patched-still 0

# the tree against the time of its build: git's own files do not count, a source does
check=built; mkdir -p "$ROOT/build/sdk"; touch "$ROOT/build/sdk/WINE_COMMIT"; touch -t 203001010000 "$SRC/.git/later"
want built-after-the-tree 0
touch -t 203001010000 "$SRC/dlls/c/z.c"
want built-before-the-tree 1 "the Wine tree changed after the last build (run build again)"

# DXMT links against the Wine build: its build must be the later one
check=dxmt_later; touch -t 203001010000 "$ROOT/build/sdk/WINE_COMMIT"
want dxmt-built-before-wine 1 "the dxmt build is older than the Wine build it links against (run dxmt again)"
touch -t 200001010000 "$ROOT/build/sdk/WINE_COMMIT"
want dxmt-built-after-wine 0

# one module's files: the forms the bundle and the build both have
check=module; b="$T/pm/tree/lib/wine"; i="$T/pm/inst/lib/wine"
mkdir -p "$T/pm/tree/bin" "$T/pm/inst/bin"; for d in aarch64-windows i386-windows aarch64-unix; do mkdir -p "$b/$d" "$i/$d"; done
# in place of llvm-strip: takes the debug line out, fails on a file with "broken" in it, loses the mark with "unmarked"
mkdir -p "$AWORK/llvm-mingw/bin"; cat >"$AWORK/llvm-mingw/bin/llvm-strip" <<'EOF'
#!/bin/sh
[ "$1 $2 $#" = "--strip-all -o 4" ] && ! grep -q broken "$4" || exit 1
if grep -q unmarked "$4"; then echo build >"$3"; else grep -v debug "$4" >"$3"; fi
EOF
chmod +x "$AWORK/llvm-mingw/bin/llvm-strip"
put() { # <file>...: a file both have. A Windows one of the build has Wine's mark and a debug section
  local f; for f in "$@"; do
    echo bundle >"$b/$f"; echo build >"$i/$f"
    case "$f" in *-windows/*) printf 'build Wine builtin DLL\ndebug\n' >"$i/$f" ;; esac
  done; }
from_build() { [ "$(cat "$@" | cut -d' ' -f1 | sort -u)" = build ]; }
put aarch64-windows/c.dll i386-windows/c.dll
PM=c want module-two-forms 0 "=replaced c (2 files)"
also module-two-forms-copied "a file of the build was not copied" from_build "$b/aarch64-windows/c.dll" "$b/i386-windows/c.dll"
put aarch64-windows/winemac.drv i386-windows/winemac.drv aarch64-unix/winemac.so
PM=winemac.drv want module-with-a-dot 0 "=replaced winemac.drv (3 files)"
also module-with-a-dot-copied "the unix library was not copied" from_build "$b/aarch64-unix/winemac.so"
put aarch64-windows/msvcrt.dll i386-windows/msvcrt.dll
PM=msvcrt want module-runtime-32-bit-kept 0 "=replaced msvcrt (1 files)"
also module-runtime-32-bit-is-the-bundles "the 32-bit C runtime was replaced" grep -qx bundle "$b/i386-windows/msvcrt.dll"
echo bundle >"$T/pm/tree/bin/wineserver"; echo build >"$T/pm/inst/bin/wineserver"
PM=wineserver want module-server 0 "=replaced wineserver (1 files)"
also module-server-copied "the server was not copied" from_build "$T/pm/tree/bin/wineserver"
put aarch64-windows/d.dll; echo bundle >"$b/i386-windows/d.dll"   # the build lacks a form the bundle has
PM=d want module-form-not-built 1 "i386-windows/d.dll is in only one of the bundle and the build"
rm "$b/i386-windows/d.dll"; echo build >"$i/aarch64-unix/d.so"   # the build has a form the bundle lacks
PM=d want module-form-not-in-bundle 1 "aarch64-unix/d.so is in only one of the bundle and the build"
put aarch64-windows/e.dll; echo broken >>"$i/aarch64-windows/e.dll"
PM=e want module-strip-fails 1 "cannot strip aarch64-windows/e.dll"
put aarch64-windows/e.dll; echo unmarked >>"$i/aarch64-windows/e.dll"
PM=e want module-loses-its-mark 1 "aarch64-windows/e.dll is not marked as Wine's own after the strip"
PM=nowhere want module-nowhere 1 "nowhere: no file of it in both the bundle and the build"

# in the script's text: the three parts go in without a condition, and the checks come before anything is staged
p="$(fn cmd_package)"
n=0; for l in '  package_dxmt "$lib"' '  package_fex "$lib"' '  package_mesa "$tree/lib/external"'; do
  [ "$(printf '%s\n' "$p" | grep -cxF -- "$l")" = 1 ] && n=$((n + 1))
done
line() { printf '%s\n' "$p" | grep -n -- "$1" | cut -d: -f1; }
ahead() { # <function> <a line of it> <lines>...: each of the lines is there, before that one
  local p a b l; p="$(fn "$1")"; b="$(line "$2")"; shift 2
  for l in "$@"; do a="$(line "$l")"; [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] || return 1; done
}
if [ "$n" = 3 ] && ahead cmd_package '^  rm -rf "\$pkg"' '^  rm -f "\$out" "\$out.sha256"' '^  part_current mesa ' 'run dxmt again' \
     'is not the pinned file' '^  wine_current$' '^  mods="\$(changed_modules)"$' 'run build again' '^  cmd_install$'
then echo "selftest script-lines: ok"
else echo "selftest script-lines: a part is packaged under a condition ($n of 3 plain lines), or a check is not before the staging"; bad=1; fi
# a run that stops leaves no package: the old one goes first, the new one gets its name when it is whole
if ahead cmd_package '^  part_current dxmt ' '^  rm -f "\$out" "\$out.sha256"' && ahead cmd_package '^  mv "\$out.part" "\$out"$' 'cJf "\$out.part" wine'
then echo "selftest no-package-left-of-a-stopped-run: ok"
else echo "selftest no-package-left-of-a-stopped-run: the old package is not removed first, or the new one is written under its last name"; bad=1; fi
# the modules and the tree are checked at the end of patch, and again before the long build
if ahead cmd_build 'scripts/bin/build-wine.sh"' '^  changed_modules >/dev/null$' '^  wine_current$' && [ -n "$(fn cmd_patch | grep -x '  changed_modules >/dev/null')" ]
then echo "selftest patch-and-build-check: ok"
else echo "selftest patch-and-build-check: cmd_patch or cmd_build does not check the modules and the tree before the build"; bad=1; fi
# "run fetch" must be true advice: fetch gets the x86_64 patches again whenever the check above would refuse them
if [ -n "$(fn fetch_patches | grep -x '  patches_pinned && return 0')" ]; then echo "selftest fetch-redoes-the-patches: ok"
else echo "selftest fetch-redoes-the-patches: fetch_patches does not go by patches_pinned"; bad=1; fi

if [ "$bad" = 0 ]; then echo "selftest: all ok"; else echo "selftest: FAILED"; fi
exit "$bad"
