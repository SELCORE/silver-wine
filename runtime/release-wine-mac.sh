#!/bin/bash
# Publishes a Silver Wine release from this Mac. Silver Wine is built on the maintainer's MacBook, not in
# GitHub Actions (.github/workflows/wine.yml is only a manual fallback).
#   runtime/release-wine-mac.sh wine-sp3              build with runtime/build-wine.sh all, then publish
#   runtime/release-wine-mac.sh wine-sp3 --no-build   publish the tarball already in $WORK/out
#   runtime/release-wine-mac.sh wine-sp3-lite         Silver Wine lite: cut it from the sp3 tarball in $WORK/out
#                                                     (runtime/build-wine.sh package-lite, no compiling), then publish
# The tag's revision (sp3 for wine-sp3) must be the default SILVER_REV in runtime/build-wine.sh. The script checks
# that the tree is clean and pushed, builds (niced) unless --no-build, checks the package (sha256, marker revision,
# required files, no home folder paths left), then creates the tag at HEAD and a prerelease with
# silver-wine-*-<rev>.tar.xz and its .sha256. Lite is a release of its own (wine-<rev>-lite) and comes after the
# standard one: the tarball it is cut from must be the one published as wine-<rev>.
# The build's progress also goes to ~/silver-wine-build/build-<rev>.log (follow it from another Terminal window
# with tail -F); the long steps write their full output to $WORK/*.log, Wine's compiler output to $WORK/build.log.
# Env: WORK (default $HOME/silver-wine-build/work, no spaces).
# Needs: Xcode (when xcode-select points at the command line tools, the build uses /Applications/Xcode.app),
# Homebrew, gh (brew install gh; gh auth login).
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:-}"
MODE="${2:-}"
fail() { echo "release-wine-mac: $*" >&2; exit 1; }
[[ "$TAG" =~ ^wine-(sp[0-9]+)(-lite)?$ ]] || fail "usage: runtime/release-wine-mac.sh wine-spN[-lite] [--no-build]"
REV="${BASH_REMATCH[1]}"
PKG="${TAG#wine-}"     # how the package's name ends: sp3, or sp3-lite
LITE="${PKG#"$REV"}"   # -lite, or empty
case "$MODE" in "" | --no-build) ;; *) fail "unknown option: $MODE" ;; esac
[ "$(uname -s)" = Darwin ] || fail "run this on the Mac"
command -v gh >/dev/null || fail "gh is missing: brew install gh, then gh auth login"
gh auth status >/dev/null 2>&1 || fail "gh is not signed in: gh auth login"
grep -q "^SILVER_REV=\"\${SILVER_REV:-$REV}\"" runtime/build-wine.sh ||
  fail "the default SILVER_REV in runtime/build-wine.sh is not $REV: bump it, commit and push first"
[ -z "$(git status --porcelain)" ] || fail "the working tree has uncommitted changes"
branch="$(git rev-parse --abbrev-ref HEAD)"
git fetch -q origin "$branch"
[ "$(git rev-parse HEAD)" = "$(git rev-parse FETCH_HEAD)" ] || fail "HEAD differs from origin/$branch: push or pull first"
[ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ] || fail "tag $TAG already exists on GitHub"
if gh release view "$TAG" >/dev/null 2>&1; then fail "release $TAG already exists on GitHub"; fi

export WORK="${WORK:-$HOME/silver-wine-build/work}"
unset SILVER_REV KEEP_BUILD_PATHS   # the release uses the script's revision and scrubs build paths
# The one silver-wine-*-<end>.tar.xz in $WORK/out, checked against its .sha256: sets t, name, sha, cx, dxmt.
find_tarball() { # <how the name ends>
  local tarballs
  shopt -s nullglob
  tarballs=("$WORK"/out/silver-wine-cx*-dxmt*-"$1".tar.xz)
  shopt -u nullglob
  [ "${#tarballs[@]}" = 1 ] || fail "expected one silver-wine-*-$1.tar.xz in $WORK/out, found ${#tarballs[@]}"
  t="${tarballs[0]}"
  name="$(basename "$t")"
  [[ "$name" =~ ^silver-wine-cx([0-9.]+)-dxmt([0-9.]+)-$1\.tar\.xz$ ]] || fail "unexpected file name: $name"
  cx="${BASH_REMATCH[1]}"
  dxmt="${BASH_REMATCH[2]}"
  [ -f "$t.sha256" ] || fail "$name.sha256 is missing"
  (cd "$(dirname "$t")" && shasum -a 256 -c "$name.sha256" >/dev/null) || fail "$name does not match its .sha256"
  sha="$(cut -d' ' -f1 "$t.sha256")"
}
megabytes() { echo "$(( ($(stat -f %z "$1") + 500000) / 1000000 )) MB"; }

step=all
if [ -n "$LITE" ]; then   # lite is cut from the standard tarball in $WORK/out: that must be the published one
  step=package-lite
  find_tarball "$REV"
  std_name="$name"
  std_sha="$sha"
  std_size="$(megabytes "$t")"
  published="$(gh release download "wine-$REV" --pattern "$name.sha256" --output - | cut -d' ' -f1)" ||
    fail "cannot read $name.sha256 of release wine-$REV (see above): the standard package has to be published first"
  [ "$published" = "$sha" ] || fail "$name in $WORK/out is not the one published as wine-$REV. To get that one:
  gh release download wine-$REV --pattern 'silver-wine-*' --dir \"$WORK/out\" --clobber"
fi
if [ "$MODE" != --no-build ]; then
  if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ] &&
     [[ "$(xcode-select -p 2>/dev/null)" == /Library/Developer/CommandLineTools* ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # the DXMT build needs Xcode's Metal toolchain
  fi
  log="$HOME/silver-wine-build/build-$PKG.log"
  mkdir -p "${log%/*}"
  echo "==> Building Silver Wine $PKG from $(git rev-parse --short HEAD) ($branch) in $WORK"
  echo "    progress: $log; full step output: $WORK/*.log"
  nice -n 10 runtime/build-wine.sh "$step" 2>&1 | tee "$log"
fi
find_tarball "$PKG"

echo "==> Checking $name"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tar -xJOf "$t" wine/.silver-wine > "$tmp/marker"
grep -qx "rev=$REV" "$tmp/marker" || fail "wine/.silver-wine in the package does not say rev=$REV"
if [ -n "$LITE" ]; then
  grep -qx "flavor=lite" "$tmp/marker" || fail "wine/.silver-wine in the package does not say flavor=lite"
  grep -qx "standard_sha256=$std_sha" "$tmp/marker" ||
    fail "$name was not cut from the $std_name published as wine-$REV: run again without --no-build"
fi
tar -tJf "$t" > "$tmp/files.txt"
for f in bin/wine bin/wineserver lib/wine/x86_64-windows/ntoskrnl.exe lib/wine/x86_64-windows/lsass.exe \
         lib/wine/x86_64-windows/kernel32.dll lib/wine/x86_64-unix/winemetal.so \
         share/wine/azur-engine.env share/licenses/wine/COPYING.LIB \
         share/licenses/endfield-finewine/LICENSE share/licenses/dxmt/LICENSE .silver-wine; do
  grep -qx "wine/$f" "$tmp/files.txt" || fail "missing in package: wine/$f"
done
# Counted, not grep -q: that stops at the first match, tar then fails on the closed pipe, and pipefail
# turns the match into "nothing found" (GNU grep does the same with -c when its output is /dev/null).
leaks="$(tar -xJOf "$t" | LC_ALL=C grep -c -a -F "$HOME/" || true)"
[ "$leaks" = 0 ] || fail "the package still contains paths under $HOME: rebuild without KEEP_BUILD_PATHS"

if [ -n "$LITE" ]; then
  cat > "$tmp/notes.md" <<EOF
silver wine $REV, lite version for slower macs and small disks (the low-spec pick in the launcher, settings > advanced > wine). same code as wine-$REV ($std_name), just cut down on a mac with \`runtime/build-wine.sh package-lite\` from $(git rev-parse --short HEAD).

what's different from wine-$REV:
- no debug info or symbol tables in the windows modules, and no headers, import libs, build tools or man pages. $(megabytes "$t") download instead of $std_size, ~0.4 GB installed instead of 1.6 GB
- a game window you can't see (covered, minimized, other space) draws at most 30 fps instead of 60 (WINE_SILVER_HIDDEN_FPS)

everything a program can load is still in there, 32-bit stuff too. crashes can still be traced: code and addresses match wine-$REV, so \`runtime/symbolize-wine.sh\` turns an address (module+offset) into a function + source line using that package. the package as a whole is GPL v3 (it has the Endfield_FineWine patches). license texts are in wine/share/licenses/, sources/patches/checksums in wine/SOURCES.txt.

sha256 of $name: \`$sha\`
EOF
else
  cat > "$tmp/notes.md" <<EOF
wine runtime for silver palace launcher (macOS, apple silicon), built on my mac with \`runtime/build-wine.sh\` from $(git rev-parse --short HEAD).

crossover $cx source + the azur runtime patches, DXMT $dxmt, ACE kernel support built in (no separate ACE module), silver palace engine defaults.

what's in it (newest first):
- sp15: DXMT (dx11) burned two cpu cores just waiting: the game's RHI thread polled "is the gpu done" 5.6 million times a second and the render thread called yield 2.1 million times a second. now the first waits on metal's event and the second naps 50 us once it has spun for half a ms. title screen on my mac: 325% -> 165% cpu, same 120 fps. nothing changes on D3DMetal. WINE_SILVER_DXMT_POLL_WAIT_MS=0 / WINE_SILVER_YIELD_SLEEP_US=0 = off
- sp14: in a fullscreen game the pointer stays 2 pt inside the screen edges so hot corners don't fire anymore (#14). WINE_SILVER_EDGE_INSET sets the points, 0 = off
- sp14: new processes start with posix_spawn instead of a double fork. the fork froze the whole game for 0.1-0.25 s every time it started a web helper (3x at launch, once ~3 min in), which made the sound pop and the game hitch. WINE_SILVER_SPAWN=0 = off
- sp14: the game's shared audio buffer is at least 60 ms (wine gave it 42.7), and if it ever runs dry it fades out instead of clicking. "silver-audio:" lines show up in the game log only when something goes wrong. WINE_SILVER_AUDIO_MIN_MS sets the size (0 = off), WINE_SILVER_AUDIO_LOG=0 = no log lines
- sp13: dock and menu bar stay hidden while the game is fullscreen and in front, so the bottom edge doesn't pull up the dock and the mac cursor. WINE_SILVER_FULLSCREEN_DOCK=1 = off
- sp12: folders on external disks (Z:\\Volumes\\<disk>\\...) report their volume + free space, so the official installer doesn't say "Storage available: -1B" there
- sp11: small stick moves near the center (~9%) and triggers at rest are ignored, and no pad report goes out when nothing changed, so the game stops flipping its button prompts between pad and keyboard. WINE_SILVER_PAD_DEADZONE sets the dead zone, 0 = off
- sp10: built with SDL2 (bundled in lib/), so dualsense, dualshock 4, switch pro etc reach the game as an xinput pad
- sp9: license texts in wine/share/licenses/
- sp8: on unified memory macs DXMT reports one graphics memory value, a share of RAM (45% up to 16 GB, 50% up to 24, 60% above, capped at what metal recommends), as both video memory and local budget, with an empty non-local budget (before, the two added up to more than the mac has)
- sp7: the hidden official launcher only has a dock icon while one of its windows is on screen, so no second icon next to the game. WINE_SILVER_LAUNCHER_DOCK=1 = off
- sp6: the game starts on DXMT (DX11) too: DXMT has a timestamp query ready as soon as an event after it has finished, which the game relies on when it measures the gpu clock at start
- sp5: the official launcher's thread that spins on the clock sleeps between reads, so it doesn't eat a cpu core while the game loads. WINE_SILVER_TZPOLL=0 = off
- sp4: in retina mode the desktop keeps its size when the display's refresh rate changes (before, the mouse could get stuck in the top left quarter)
- hidden, minimized or covered game windows draw at most 60 fps (WINE_SILVER_HIDDEN_FPS sets it, 0 = off)
- the tpshell workaround is off unless WINE_SILVER_TPSHELL=1

the package as a whole is GPL v3 (it has the Endfield_FineWine patches). license texts of the parts are in wine/share/licenses/, sources/patches/checksums in wine/SOURCES.txt.

sha256 of $name: \`$sha\`
EOF
fi
echo "==> Publishing $TAG"
gh release create "$TAG" "$t" "$t.sha256" --target "$(git rev-parse HEAD)" --prerelease \
  --title "Silver Wine $REV${LITE:+ lite}" --notes-file "$tmp/notes.md"
git fetch -q origin "refs/tags/$TAG:refs/tags/$TAG"
echo "sha256 $sha  $name"
echo "Published: $(gh release view "$TAG" --json url --jq .url)"
