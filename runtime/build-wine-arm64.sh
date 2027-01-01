#!/bin/bash
# Silver Wine for arm64 (no Rosetta). Experimental: builds, starts and opens the game window on the
# maintainer's Mac (2026-12-19, docs/ARM64.md); not used by the launcher yet and not released.
#
# Silver Wine (runtime/build-wine.sh) is x86_64 Wine (CrossOver 26.3) that runs under Rosetta 2. This
# script makes the arm64 variant: Wine, DXMT and the Metal side run natively, and only the game's own
# x86_64 code is emulated, by FEX (x86_64 programs run as ARM64EC processes). DirectX -> Metal
# translation stays (DXMT). D3DMetal is not in it: Apple's arm64 one is new (GPTK 4.0 beta 4, docs/ARM64.md).
#
# Base: Mach9 (https://github.com/athei/mach9, zlib license), an arm64 Wine for Apple silicon made to
# be embedded in launchers: Wine 12.0-rc2 with its macOS arm64 series (athei/wine), FEX, DXMT,
# vkd3d-proton, msync and SDL. Its Wine loader must carry the entitlement
# com.apple.developer.cross-architecture-support (4K pages, the low reserved area, hardware x86 memory
# ordering for FEX), which macOS honours only through a provisioning profile of the signing team, and
# the loader is signed with disable-library-validation. So this script does not sign a loader of its
# own: it takes Mach9's released, signed and notarized runtime bundle and puts in it the Wine modules
# that Silver Palace's patches change, built from the same Wine source commit with Mach9's own build
# scripts (same configure, same toolchain). The signed loader loads them (library validation is off).
# The modules carry an ad hoc signature, so `codesign --verify` on wine.app fails afterwards; Wine
# still starts (Mach9's README), and silverctl removes the quarantine flag when it installs a runtime.
#
# Silver Palace changes carried over (ARM64_PATCHES and ARM64_EDITS below; `check` reports which of
# build-wine.sh's set fit this Wine):
#   Endfield_FineWine stage1-macos/0005, 0006 (msync), 0012 (pipe2); ace-core 0003-0006, 0012, 0014,
#   0015 (0014's x86_64 assembly thunk is kept for x86_64 only, see ARM64_FIXUPS); misc 0009-0010
#   (tpshell, opt-in through WINE_SILVER_TPSHELL=1; its int3 stub becomes x86_64 code, see ARM64_FIXUPS)
#   build-wine.sh's edits: tpshell retarget, Retina refresh, full-screen Dock, tzpoll, yield, SDL pads
#   (DualSense), pad dead zone, volume root; for DXMT (ARM64_DXMT_EDITS, the dxmt step): getdata, vram, encoder_hold
# Not yet (to port by hand; `check` shows them failing):
#   - em-backports 0001-0017: upstream Wine 12 already has these ntoskrnl functions (backports)
#   - ace-core 0001-0002, 0007-0011, 0013, 0016-0020 (lsass stub, kernel object types, MDL, notify
#     routines): the ACE kernel driver does not load at the title screen on x86_64 either
#     (ace-status.md), so the first test goes without them
#   - stage1-macos/0001 (Rosetta exception fixes): no Rosetta here, not needed
#   - stage1-macos/0004 (msync alert index), misc/0011 (NtDelayExecution on QPC): code moved
#   - silver_launcher_dock (winemac.drv), silver_dxmt_timestamp (DXMT): code moved (silver_hidden_pacing
#     too, arm64_hidden_pacing does its job here)
#   - PE signatures: Mach9 signs its PE files with a build key (trust lists); the replaced ones are not
#
# Usage: runtime/build-wine-arm64.sh check|fetch|tools|patch|build|dxmt|fex|mesa|install|package|all
#   check    any OS with git, curl and patch: fetch the arm64 Wine source and the Endfield patches and
#            report which of the Silver patches and edits fit it (changes nothing else)
#   fetch    Mach9's runtime bundle (sha256-pinned), Mach9's scripts and the Wine source at the pins
#   tools    llvm-mingw (Mach9's pinned release, into $AWORK/llvm-mingw, no sudo) and a check of the rest:
#            Homebrew with Mach9's pins/brew-formulae, Rust (cargo), Xcode's Metal toolchain
#   patch    apply ARM64_PATCHES, patches/arm64/upstream/wine, ARM64_EDITS, ARM64_FIXUPS and patches/arm64/own/wine to the Wine source (once; fetch again to
#            redo). With SILVER_EXPORT=<dir> each edit and fixup is also written as
#            <dir>/arm64/wine/NNNN-name.patch (patches/ in the repository is that output)
#   build    Mach9's bin/build-wine.sh (Mesa, GStreamer, Wine, FEX, DXMT, vkd3d-proton). Needs what
#            Mach9's docs/internals.md "Requirements" lists: Xcode's Metal toolchain, Homebrew at
#            /opt/homebrew with pins/brew-formulae, llvm-mingw with arm64ec at MINGW_DIR, Rust (see tools)
#   dxmt     Mach9's DXMT commit + ARM64_DXMT_EDITS, built with Mach9's bin/build-dxmt.sh against the Wine
#            that build made (the first run also builds LLVM 15's static libraries). export-dxmt <dir>
#            writes those edits as <dir>/arm64/dxmt/NNNN-name.patch (source only, no build)
#   fex      FEX at FEX_REF + patches/arm64/fex, built with Mach9's bin/build-fex.sh
#   mesa     the Vulkan driver (KosmicKrisp, under vkd3d-proton) at MESA_KK_REV + patches/arm64/mesa, built with Mach9's bin/build-mesa.sh in folders of its own
#   install  `make install-lib` of the built Wine into $AWORK/inst (package does this itself, each time)
#   package  Mach9's bundle + the changed modules + our DXMT, FEX and driver (stops when one of the three is not
#            built, or built from another source than this script makes now, and when the Wine tree is not what
#            the patch step makes now or changed after its build) + wine/.silver-wine and
#            the source notes and patches -> $AWORK/out/<name>.tar.xz, ready to release: the home folder's
#            name is replaced in every file (package stops if any is left), changed Mach-O files are
#            signed ad hoc again, and the archive names no owner
# Env: WORK (default ./wine-work; this script uses $WORK/arm64), SILVER_ARM64_REV (see below),
#      MINGW_DIR (default $AWORK/llvm-mingw, where tools puts it).
# Try it: SILVER_HOME=<test folder> silverctl.sh install-runtime --from <tar.xz>, with engine dxmt and a
# copy of the prefix (an arm64 Wine updates the prefix it runs in; keep the x86_64 one untouched).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-$PWD/wine-work}"
AWORK="$WORK/arm64"
SILVER_ARM64_REV="${SILVER_ARM64_REV:-a6-beta20}"   # a1, a2: built and run 2026-12-19; a3 adds silver_fullscreen_dock, silver_yield and our own DXMT (2026-12-20: title screen on DX11 at 139% CPU, 297% with them off; not played yet); a4 adds the KosmicKrisp disk cache; a5 the two keyboard fixups (input sources without Latin letters); a6 silver_dxmt_encoder_hold (no Metal abort when a force quit ends the DXMT encode thread) and newer upstream fixes: patches/arm64/upstream, DXMT_REF, MESA_REV, FEX_REF; a6-beta3 adds arm64_hidden_pacing, silver_audio_cushion and two more upstream patches; a6-beta4 only moves FEX_REF (a thread in a tight loop could never be suspended, so exit hung); a6-beta5 adds wine's own fix for a wineserver that hangs when many processes start at once; a6-beta6 what a stress test on purpose found: patches/arm64/fex, patches/arm64/own; a6-beta7 the next round of it (32-bit DX11 readbacks, memory of killed threads, debug registers, a suspend crash) and a newer MESA_REV (less memory per DX12 pipeline); a6-beta8 three wait fixes (msync WaitAll on an abandoned mutex, WaitAny on two handles of one object, wait entries of killed threads); a6-beta9 drops the MemoryWineSharedWrite answer from a6-beta6 (fex then checked code in shared sections on every block entry and the game crawled at 1-2 fps from its first frame); a6-beta10 killed threads no longer leave locks taken (wait-on-address queues, ntdll mutexes, malloc), names too long for macos fail like windows, timed waits end on time and a low fragmentation heap for small blocks; a6-beta11 fex reports only views with a second view of their section, faster memcpy for x86 programs, hardware tso stays on during short syscalls, and checked code compiles in linear time; a6-beta12 threads killed in win32u or winemac locks no longer hang drawing, a thread killed in a unix call or a fault caught by __TRY no longer changes the signal mask of every thread (macos longjmp), and FEX_PROFILESTATS works past 40 threads; a6-beta13 no crawl after the title: wine answers MemoryWineSharedWrite only with WINE_SILVER_SHARED_WRITE=1, fex 0011 one 512 MB code buffer for 64-bit programs, fex 0012 threads share one new buffer when it fills; a6-beta14 three ntdll fixes from athei/wine (arm64ec exception record, cross-process flush flag, private copy-on-write of read-only views) and own/wine 0018 (the macos main thread, which has no TEB, no longer dies of SIGBUS when a quit signal reaches it); a6-beta15 the vulkan driver from athei/mesa of 2026-12-24 (MESA_KK_REV: its own disk cache, the fixes arm64-vk-host.sh checks), no mesa patch of ours left; a6-beta16 winemac looks at the cursor on the screen while the game hides it and hides it again (upstream/wine 0010 from athei/wine); a6-beta17 the driver of 2026-12-25 + mesa 0001 (aligned groupshared), upstream/wine 0011-0015 (reads into watched pages, CancelIo, thread pool waits, mutexes of killed processes); a6-beta18 FEX of 2026-12-27 (fex 0005 and 0007 are upstream now) and DXMT of 2026-12-27 (its own form of our occlusion query fix), a controller fix (own/wine 0019); a6-beta19 two more (own/wine 0020 and 0021)

# Mach9 v0.8.0 (2026-12-13): its scripts, its Wine fork's tag for that release, and the runtime bundle.
MACH9_REPO=https://github.com/athei/mach9
MACH9_REV=f4453a1c322b802aa885fd16402926fed2465d9f
MACH9_TAG=v0.8.0
WINE_REPO=https://github.com/athei/wine
WINE_TAG=mach9-v0.8.0
WINE_REV=ba2c1c0c41e0c9d615c69dd25456b592c42849b7
BASE_URL="$MACH9_REPO/releases/download/$MACH9_TAG/wine-$MACH9_TAG-macos-arm64.tar.xz"
BASE_SHA256=59ad449a083849a3e08cd6211b73f41812b4a6764be35bd067bdaab1c39b440c
# Mach9's other forks are pinned by branch in its pins/*.ref; these are the commits those branches
# were at for v0.8.0's scripts, passed to its build as *_REF so a rebuild gets the same sources.
# v0.8.0 itself had FEX babdaa53 and DXMT 1308b66e; since a6 both are newer (docs/ARM64.md).
FEX_REF="${FEX_REF:-d9520e01d137607e5aebd49b4cb148e53cb306ab}"
DXMT_REF="${DXMT_REF:-e98af841b790a6e3e87172167fda7d79eb607a00}"

# The commit Mach9's bundle has its Vulkan driver from ("Mesa 27.0.0-devel (git-ec4684d478)" in it).
MESA_REPO=https://github.com/athei/mesa
MESA_BUNDLE_REV=ec4684d47860553b33891d8fe37675d36ad808d1
# What Mach9's build of the Wine tree takes for its own Mesa since a6: one commit newer (a GPU command buffer that
# never ends loses the device after 10 s). Not moved with the driver, so Wine is built against the same Mesa as before.
MESA_REV=6ecb972258d9f4806e4f360c1e1cc7940013a05e
# The driver in the package (the mesa step). Up to a6-beta14: MESA_REV + our disk cache patch. Since a6-beta15:
# athei/mesa macos-patched of 2026-12-24, which has a disk cache of its own (ours is gone) and the fixes that
# runtime/test/arm64-vk-host.sh checks (docs/ARM64.md "host vulkan checks").
# a6-beta17: the same branch as of 2026-12-25 + one patch of ours.
# a6-beta20: 2026-12-31, pipelines compile on the driver's own threads now. mesa 0002 is only the part for dropped ones.
MESA_KK_REV="${MESA_KK_REV:-0c42cfc8de5f89ea0b455bde00974d0e4941c550}"

# Endfield_FineWine at build-wine.sh's pin; ARM64_PATCHES is the part that fits this Wine.
ENDFIELD_REV="$(sed -n 's/^ENDFIELD_REV="\${ENDFIELD_REV:-\([0-9a-f]*\)}"$/\1/p' "$HERE/build-wine.sh")"
ARM64_PATCHES="
stage1-macos/0005-*.patch
stage1-macos/0006-*.patch
stage1-macos/0012-*.patch
stage2-dwproton/ace-core/0003-*.patch
stage2-dwproton/ace-core/0004-*.patch
stage2-dwproton/ace-core/0005-*.patch
stage2-dwproton/ace-core/0006-*.patch
stage2-dwproton/ace-core/0012-*.patch
stage2-dwproton/ace-core/0014-*.patch
stage2-dwproton/ace-core/0015-*.patch
stage2-dwproton/misc/0009-*.patch
stage2-dwproton/misc/0010-*.patch
"
# build-wine.sh's own edits ("function path"), run through its `edit` step.
ARM64_EDITS="
silver_tpshell_retarget dlls/kernel32/module.c
silver_retina_refresh dlls/winemac.drv
silver_fullscreen_dock dlls/winemac.drv
silver_tzpoll dlls/ntdll/unix
silver_yield dlls/ntdll/unix
silver_pad_sdl dlls/winebus.sys
silver_pad_deadzone dlls/winebus.sys
silver_volume_root dlls/kernelbase/volume.c
silver_audio_cushion dlls/winecoreaudio.drv
"
# build-wine.sh's DXMT edits that fit DXMT_REF (silver_dxmt_timestamp does not).
ARM64_DXMT_EDITS="
silver_dxmt_getdata
silver_dxmt_vram
silver_dxmt_encoder_hold
"

# Fixes taken from other projects as they are, before our own edits. Each file names its source and license.
UPSTREAM="$HERE/../patches/arm64/upstream"
apply_upstream() { apply_files upstream "$1" "$2"; } # wine|dxmt <source tree>
# Our own fixes that are plain patch files, on top of all edits.
apply_own() { apply_files own "$1" "$2"; } # wine|dxmt <source tree>
apply_files() { # upstream|own wine|dxmt <source tree>
  local p dir="$HERE/../patches/arm64/$1" kind="$1"
  shift
  for p in "$dir/$1"/*.patch; do
    (cd "$2" && patch -p1 --dry-run -s -f < "$p" >/dev/null 2>&1) || die "$kind/$1/${p##*/} does not fit (nothing of it applied)"
    (cd "$2" && patch -p1 -s -f --no-backup-if-mismatch < "$p") || die "patch failed: ${p##*/}"
    echo "applied $kind/$1/${p##*/}"
  done
}
list_own() { # wine|dxmt: for the source notes
  local p
  for p in "$HERE/../patches/arm64/own/$1"/*.patch; do echo "  ${p##*/}: $(sed -n 1p "$p")"; done
}
list_upstream() { # wine|dxmt: for the source notes
  local p
  for p in "$UPSTREAM/$1"/*.patch; do echo "  ${p##*/}: $(sed -n 2p "$p")"; done
}

ROOT="$AWORK/root"        # Mach9's layout: scripts/ (Mach9), src/ (Wine), build/, cache/
SRC="$ROOT/src"
PATCHES="$AWORK/endfield"
INST="$AWORK/inst"
NAME="silver-wine-arm64-mach9-${MACH9_TAG#v}-$SILVER_ARM64_REV"

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
case "$WORK" in *" "*) die "WORK must not contain spaces: $WORK";; esac
sha_of() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }

fetch_at() { # <dir> <repo> <commit>: a shallow checkout of one commit
  rm -rf "$1"; mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" -c advice.detachedHead=false checkout -q FETCH_HEAD
  [ "$(git -C "$1" rev-parse HEAD)" = "$3" ] || die "$2 is not at $3"
}

patches_pinned() { # the x86_64 patch set is at its pin, and nothing in its folder is changed or added
  [ "$(git -C "$PATCHES" rev-parse HEAD 2>/dev/null)" = "$ENDFIELD_REV" ] && [ -z "$(git -C "$PATCHES" status --porcelain 2>/dev/null)" ]
}
fetch_patches() {
  [ -n "$ENDFIELD_REV" ] || die "no ENDFIELD_REV in build-wine.sh"
  patches_pinned && return 0
  say "Endfield_FineWine patches ($ENDFIELD_REV)"
  fetch_at "$PATCHES" https://github.com/stoicswe/Endfield_FineWine.git "$ENDFIELD_REV"
}

patch_list() { # <globs>: the patch files, in order
  local g p
  for g in $1; do
    for p in "$PATCHES"/patches/x64/$g; do [ -f "$p" ] || die "no patch matches $g"; echo "$p"; done
  done
}

edit() { WORK="$WORK" "$HERE/build-wine.sh" edit "$@"; }

cmd_check() {
  local tree="$AWORK/check/wine" p n all line
  fetch_patches
  say "Wine source $WINE_TAG ($WINE_REV)"
  [ "$(git -C "$tree" rev-parse HEAD 2>/dev/null)" = "$WINE_REV" ] || fetch_at "$tree" "$WINE_REPO" "$WINE_REV"
  git -C "$tree" checkout -q -f . && git -C "$tree" clean -qfd
  # build-wine.sh's whole set, in its order: each patch that fits all of it goes in, as fetch would.
  all="$(sed -n '/^SILVER_PATCHES="$/,/^"$/p' "$HERE/build-wine.sh" | sed '1d;$d')"
  say "Endfield patches (build-wine.sh's set, applied in order where they fit)"
  while IFS= read -r p; do
    n="${p#"$PATCHES"/patches/x64/}"
    if (cd "$tree" && patch -p1 --dry-run -s -f < "$p" >/dev/null 2>&1); then
      (cd "$tree" && patch -p1 -s -f --no-backup-if-mismatch < "$p" >/dev/null) && echo "fits    $n"
    else
      echo "NO      $n"
    fi
  done < <(patch_list "$all")
  say "build-wine.sh's edits"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    line="${line%%|*}"
    if edit "${line% *}" "$tree/${line#* }" >/dev/null 2>&1; then echo "fits    ${line% *}"; else echo "NO      ${line% *}"; fi
  done < <(sed -n '/^SILVER_EDITS="$/,/^"$/p' "$HERE/build-wine.sh" | sed '1d;$d')
  git -C "$tree" checkout -q -f . && git -C "$tree" clean -qfd
}

cmd_fetch() {
  mkdir -p "$AWORK/cache" "$ROOT"
  local tb="$AWORK/cache/${BASE_URL##*/}"
  if [ ! -f "$tb" ] || [ "$(sha_of "$tb")" != "$BASE_SHA256" ]; then
    say "Mach9 $MACH9_TAG runtime bundle"
    curl -fSL --retry 5 --retry-all-errors -o "$tb.part" "$BASE_URL"
    [ "$(sha_of "$tb.part")" = "$BASE_SHA256" ] || die "the Mach9 bundle is not the pinned file (sha256 $(sha_of "$tb.part"))"
    mv "$tb.part" "$tb"
  fi
  say "Mach9 scripts ($MACH9_REV)"
  fetch_at "$ROOT/scripts" "$MACH9_REPO" "$MACH9_REV"
  say "Wine source $WINE_TAG ($WINE_REV)"
  fetch_at "$SRC" "$WINE_REPO" "$WINE_REV"
  fetch_patches
}

cmd_tools() {
  [ "$(uname -s) $(uname -m)" = "Darwin arm64" ] || die "tools runs on an Apple silicon Mac"
  [ -x "$ROOT/scripts/bin/ci/llvm-mingw.sh" ] || die "run fetch first"
  local m="${MINGW_DIR:-$AWORK/llvm-mingw}" f missing=""
  WINE_BUILD_ROOT="$ROOT" "$ROOT/scripts/bin/ci/llvm-mingw.sh" "$m"
  [ -x /opt/homebrew/bin/brew ] || die "Homebrew is not at /opt/homebrew: install it from https://brew.sh first"
  for f in $(grep -v '^#' "$ROOT/scripts/pins/brew-formulae" | grep -v '^$'); do
    /opt/homebrew/bin/brew list --formula "$f" >/dev/null 2>&1 || missing="$missing $f"
  done
  if [ -n "$missing" ]; then
    say "Homebrew formulae:$missing"
    /opt/homebrew/bin/brew install $missing
  fi
  command -v cargo >/dev/null || [ -x "$HOME/.cargo/bin/cargo" ] ||
    die "Rust is missing: curl https://sh.rustup.rs -sSf | sh -s -- -y --profile minimal, then open a new shell"
  xcrun -f metal >/dev/null 2>&1 || die "Xcode's Metal toolchain is missing: xcodebuild -downloadComponent MetalToolchain"
  echo "tools ok: llvm-mingw at $m, Homebrew formulae, Rust, Metal"
}

# Clang defines __x86_64__ for ARM64EC as well, so x86_64 assembly a patch puts under #ifdef __x86_64__
# would go to the ARM assembler: such a guard also needs !defined(__arm64ec__) (as ace-core/0003 has).
# ace-core/0014: PsGetContextThread's x86_64 thunk; ARM64EC takes the plain C function after #else.
arm64_thunk_guard() {
  local f="$SRC/dlls/ntoskrnl.exe/ntoskrnl.c" guard='#ifdef __x86_64__'
  [ "$(grep -A1 -xF "$guard" "$f" | grep -c '^__ASM_GLOBAL_FUNC( PsGetContextThread,$')" = 1 ] ||
    die "ntoskrnl.c: ace-core/0014's PsGetContextThread thunk is not as arm64_thunk_guard expects"
  perl -0pi -e 's/^#ifdef __x86_64__\n(__ASM_GLOBAL_FUNC\( PsGetContextThread,)/#if defined(__x86_64__) \&\& !defined(__arm64ec__)\n$1/m' "$f"
  grep -q '^#if defined(__x86_64__) && !defined(__arm64ec__)$' "$f" || die "ntoskrnl.c: arm64ec guard not written"
  echo "applied arm64 fixup: ace-core/0014 thunk x86_64 only"
}

# silver_tzpoll: the unix-side NtCurrentTeb() of this Wine is get_thread_data()->teb, still NULL when
# the first process starts wineboot (NtCreateUserProcess -> silver_tzpoll_child): Wine crashed at
# start. ntdll's global peb is what process.c uses there.
arm64_tzpoll_peb() {
  local f="$SRC/dlls/ntdll/unix/system.c"
  [ "$(grep -cF 'RTL_USER_PROCESS_PARAMETERS *params = NtCurrentTeb()->Peb->ProcessParameters;' "$f")" = 1 ] ||
    die "system.c: silver_tzpoll_wanted is not as arm64_tzpoll_peb expects"
  sed -i.bak 's|RTL_USER_PROCESS_PARAMETERS \*params = NtCurrentTeb()->Peb->ProcessParameters;|RTL_USER_PROCESS_PARAMETERS *params = peb ? peb->ProcessParameters : NULL;|' "$f"
  rm -f "$f.bak"
  grep -qF 'params = peb ? peb->ProcessParameters : NULL;' "$f" || die "system.c: tzpoll fixup not written"
  echo "applied arm64 fixup: silver_tzpoll reads ntdll's peb"
}

# The arm64-only changes, "function|description" (the description goes into the exported patch).
ARM64_FIXUPS="
arm64_thunk_guard|ntoskrnl: ace-core/0014's x86_64 assembly thunk of PsGetContextThread is for x86_64 only; ARM64EC uses the C function (clang defines __x86_64__ for ARM64EC too)
arm64_tzpoll_peb|ntdll: silver_tzpoll reads the process parameters from ntdll's peb, not NtCurrentTeb(), which is still NULL when the first process starts wineboot (Wine crashed at start)
arm64_tpshell|kernel32: the tpshell int3 stub is x86_64 code in a source of its own (tpshell_x64.c, #pragma makedep arm64ec_x64), so x86_64 code that runs it under FEX gets int3
arm64_ascii_keymap|winemac.drv: while the Mac's keyboard layout has no Latin letters (Korean, Japanese kana, Zhuyin, Cangjie, Russian, Thai, Greek, Arabic, Hebrew, ...) the key map comes from the user's ASCII layout, so W is W for a game; AZERTY, QWERTZ and Dvorak stay as they are (WINE_MAC_NATIVE_KEYMAP=1 turns it off)
arm64_layout_switch|winemac.drv: a Windows program cannot change the Mac's input source; its request for another keyboard layout is refused and its layout stays the Mac's (the x86_64 base patch grants the layout, but here imm32 gives the keys to the input method by that layout). WINE_MAC_ALLOW_LAYOUT_SWITCH=1 turns it off
arm64_hidden_pacing|winemac.drv: a hidden, minimized, covered or off-Space window gets at most 60 Metal drawables a second instead of as many as the game can draw (WINE_SILVER_HIDDEN_FPS, 0 turns it off); silver_hidden_pacing of build-wine.sh for this Wine, which has no display link to ask, so macOS's occlusion state is used
arm64_guard_above_stack|ntdll: a guard page right above the thread's own stack raises its exception; the page after the end counted as stack, so the guard was dropped without a word
"

# With SILVER_EXPORT=<dir>, each step of the patch command is also written as a patch file: the tree
# is snapshotted in an index of its own (HEAD and the work tree's own index stay as they are).
export_snap() { GIT_INDEX_FILE="$AWORK/export.index" git -C "$SRC" add -A -- . && GIT_INDEX_FILE="$AWORK/export.index" git -C "$SRC" write-tree; }
export_step() { # <name> <description>: what changed since the last snapshot
  [ -n "${SILVER_EXPORT:-}" ] || return 0
  local now out
  now="$(export_snap)"; EXPORT_N=$((EXPORT_N + 1))
  out="$SILVER_EXPORT/arm64/${EXPORT_KIND:-wine}/$(printf '%04d' "$EXPORT_N")-$1.patch"
  mkdir -p "${out%/*}"
  { printf '%s\n%s\n---\n' "$1" "$2"
    git -C "$SRC" diff --no-color "$EXPORT_TREE" "$now"
  } > "$out"
  grep -q '^diff --git ' "$out" || die "$1 changed nothing"
  EXPORT_TREE="$now"
  echo "exported ${out#"$SILVER_EXPORT"/}"
}

# misc/0009's int3 stub is a naked function in x86 assembly. kernel32 is ARM64EC here, and the stub's
# address goes to x86_64 code (Tencent's protection shell) that runs it under FEX: it has to be x86_64
# code, so on ARM64EC it moves to a source of its own that Wine's makedep compiles for x86_64 and links
# into the ARM64EC module (#pragma makedep arm64ec_x64, as ntdll's signal_x86_64.c). The linker puts it
# in an X64 range of the code map, so FEX runs the four 0xCC bytes as on x86_64: int3.
arm64_tpshell() {
  local d="$SRC/dlls/kernel32"
  python3 -I - "$d/module.c" <<'PY' || die "kernel32/module.c: the tpshell int3 stub is not as arm64_tpshell expects"
import sys
p = sys.argv[1]
s = open(p).read()
old = ('static void __attribute__((naked)) int3_stub( void )\n{\n    asm("int3\\t\\n"\n'
       '        "int3\\t\\n"\n        "int3\\t\\n"\n        "int3\\t\\n");\n}\n')
if s.count(old) != 1:
    sys.exit(1)
new = ('#ifdef __arm64ec__\n'
       '/* Silver Palace arm64: x86_64 code in tpshell_x64.c, so x86_64 callers get int3 under FEX */\n'
       'extern void silver_int3_stub(void);\n'
       '#define int3_stub silver_int3_stub\n'
       '#else\n' + old + '#endif\n')
open(p, 'w').write(s.replace(old, new))
PY
  cat > "$d/tpshell_x64.c" <<'C'
/* Silver Palace arm64 (runtime/build-wine-arm64.sh in silver-wine): misc/0009's int3 stub as x86_64
 * code inside the ARM64EC kernel32, for the tpshell workaround (WINE_SILVER_TPSHELL=1). */
#if 0
#pragma makedep arm64ec_x64
#endif

#ifdef __arm64ec_x64__
asm( ".section .text,\"xr\",discard,silver_int3_stub\n\t"
     ".globl silver_int3_stub\n\t"
     ".balign 16\n"
     "silver_int3_stub:\n\t"
     "int3\n\tint3\n\tint3\n\tint3\n" );
#else
typedef int silver_tpshell_x64_empty;
#endif
C
  grep -q '^	tpshell_x64.c \\$' "$d/Makefile.in" ||
    sed -i.bak 's|^	module.c \\$|	module.c \\\
	tpshell_x64.c \\|' "$d/Makefile.in"
  rm -f "$d/Makefile.in.bak"
  grep -q '^	tpshell_x64.c \\$' "$d/Makefile.in" || die "kernel32/Makefile.in: tpshell_x64.c not added"
  echo "applied arm64 fixup: tpshell int3 stub as x86_64 code (kernel32/tpshell_x64.c)"
}

# is_inside_thread_stack() lets the end in, which is right for a stack pointer but not for a page: the
# block Windows programs get next is often the one above their stack.
arm64_guard_above_stack() {
  python3 -I - "$SRC/dlls/ntdll/unix/virtual.c" <<'PY' || die "virtual.c is not as arm64_guard_above_stack expects"
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
old = '''        if (!is_inside_thread_stack( data, page, &stack_info ))
        {
            set_page_vprot_bits( page, host_page_size, 0, VPROT_GUARD );'''
new = '''        /* the end counts as inside for a stack pointer, but the page there is not part of the stack */
        if (!is_inside_thread_stack( data, page, &stack_info ) || page >= (char *)stack_info.end)
        {
            set_page_vprot_bits( page, host_page_size, 0, VPROT_GUARD );'''
if s.count(old) != 1:
    sys.exit(1)
open(p, 'w', encoding='utf-8').write(s.replace(old, new))
PY
}

# The next two are ascii-keymap and no-layout-switch of the base patches build-wine.sh takes from
# azur-promilia-launcher (runtime/patches/apply.py), which go into the x86_64 Wine only.
#
# winemac answers MapVirtualKey(vk, MAPVK_VK_TO_CHAR) from the Mac's current layout. 2-Set Hangul has
# U+3148 on the W key, so a game that names its letter keys by that character would have no W: the
# likely reason WASD did nothing on a4 (2026-12-20).
arm64_ascii_keymap() {
  python3 -I - "$SRC/dlls/winemac.drv/cocoa_app.m" <<'PY' || die "cocoa_app.m is not as arm64_ascii_keymap expects"
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
anchor = '@implementation WineApplicationController\n'
old = 'inputSourceLayout = TISCopyCurrentKeyboardLayoutInputSource();'
if s.count(anchor) != 1 or s.count(old) != 2 or 'silver_copy_keymap_layout' in s:
    sys.exit(1)
s = s.replace(old, 'inputSourceLayout = silver_copy_keymap_layout();')
s = s.replace(anchor, '''/* Silver Palace arm64 (runtime/build-wine-arm64.sh in silver-wine): the layout for the key map. A layout
 * that cannot type ASCII (2-Set Hangul) gives way to the user's ASCII one, or games that look their keys
 * up by character find none. Text typed through an input method does not come from here. */
static TISInputSourceRef silver_copy_keymap_layout(void)
{
    TISInputSourceRef layout = TISCopyCurrentKeyboardLayoutInputSource();
    if (layout && !getenv("WINE_MAC_NATIVE_KEYMAP"))
    {
        CFBooleanRef ascii = TISGetInputSourceProperty(layout, kTISPropertyInputSourceIsASCIICapable);
        CFStringRef name = TISGetInputSourceProperty(layout, kTISPropertyInputSourceID);
        BOOL hangul = name && (CFStringFind(name, CFSTR("Hangul"), kCFCompareCaseInsensitive).location != kCFNotFound ||
                               CFStringFind(name, CFSTR("Korean"), kCFCompareCaseInsensitive).location != kCFNotFound);
        if (!ascii || !CFBooleanGetValue(ascii) || hangul)
        {
            TISInputSourceRef fallback = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
            if (fallback)
            {
                CFRelease(layout);
                layout = fallback;
            }
        }
    }
    return layout;
}


''' + anchor)
open(p, 'w', encoding='utf-8').write(s)
PY
  echo "applied arm64 fixup: key map from the ASCII layout"
}

# Unlike the base patch, which lets the program have its layout and leaves only the Mac's input source
# alone, this refuses: this Wine's imm32 decides from the thread's layout whether the input method gets
# the keys (ImeProcessKey), so a thread on a Korean layout while the Mac is on ABC would lose its letters.
arm64_layout_switch() {
  python3 -I - "$SRC/dlls/winemac.drv/keyboard.c" <<'PY' || die "keyboard.c is not as arm64_layout_switch expects"
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
inc = '#include "config.h"\n#include "macdrv.h"\n'
old = '            if (macdrv_select_input_source(layout->input_source))\n'
if s.count(inc) != 1 or s.count(old) != 1:
    sys.exit(1)
s = s.replace(inc, '#include "config.h"\n\n#include <stdlib.h>\n\n#include "macdrv.h"\n')
s = s.replace(old, '''            /* Silver Palace arm64 (runtime/build-wine-arm64.sh in silver-wine): the user picks the Mac's input
             * source, a program does not; the thread's layout keeps following the Mac. */
            if (!getenv("WINE_MAC_ALLOW_LAYOUT_SWITCH"))
                TRACE("keeping the Mac's input source, %p refused\\n", hkl);
            else if (macdrv_select_input_source(layout->input_source))
''')
open(p, 'w', encoding='utf-8').write(s)
PY
  echo "applied arm64 fixup: programs do not switch the Mac's input source"
}

# build-wine.sh's silver_hidden_pacing for this Wine: the same wait, but Mach9's winemac has no display
# link that says whether a window can be seen. macOS reports it as the window's occlusion state (covered,
# minimized, ordered out, hidden app, another Space). A window macOS never reported on counts as shown,
# so the worst case is no pacing. vkd3d-proton's layer (Mesa) is a WineMetalLayer too; Mesa waits four
# frame periods for a drawable before it drops a frame, longer than the wait here.
arm64_hidden_pacing() {
  python3 -I - "$SRC/dlls/winemac.drv" <<'PY' || die "winemac.drv is not as arm64_hidden_pacing expects"
import sys
d = sys.argv[1]
mark = 'silver-hidden-pacing v1 (arm64)'
src = {n: open(d + '/' + n, encoding='utf-8').read() for n in ('cocoa_window.h', 'cocoa_window.m')}
if any('silver-hidden-pacing' in s for s in src.values()) or 'windowDidChangeOcclusionState' in src['cocoa_window.m']:
    sys.exit(1)
def once(name, old, new):
    if src[name].count(old) != 1:
        sys.exit('%s: %d times: %s' % (name, src[name].count(old), old.strip()))
    src[name] = src[name].replace(old, new)

once('cocoa_window.m', '[WineMetalLayer layer]', '[WineMetalLayer layer]')  # else nothing would be paced
once('cocoa_window.h', '    BOOL shapePending;\n}\n', '    BOOL shapePending;\n\n'
     '    BOOL silverHidden;  /* ' + mark + ': macOS says no part of the window can be seen */\n}\n')
once('cocoa_window.h', '    - (void) setRetinaMode:(BOOL)mode;\n', '    - (void) setRetinaMode:(BOOL)mode;\n\n'
     '    - (BOOL) silverPresentHidden;  /* ' + mark + ' */\n')
once('cocoa_window.m', '    - (void)windowDidDeminiaturize:(NSNotification *)notification\n', """\
    /* %s: main thread; read by WineMetalLayer on the thread that presents. */
    - (void)windowDidChangeOcclusionState:(NSNotification *)notification
    {
        BOOL hidden = !([self occlusionState] & NSWindowOcclusionStateVisible);

        TRACE("win %%p/%%p hidden %%d\\n", self.hwnd, self, hidden);
        __atomic_store_n(&silverHidden, hidden, __ATOMIC_RELAXED);
    }

    - (BOOL) silverPresentHidden
    {
        return __atomic_load_n(&silverHidden, __ATOMIC_RELAXED);
    }

    - (void)windowDidDeminiaturize:(NSNotification *)notification
""" % mark)
once('cocoa_window.m', '#include <dlfcn.h>\n', '#include <dlfcn.h>\n#include <errno.h>\n#include <stdint.h>\n'
     '#include <stdlib.h>\n#include <sys/event.h>\n#include <time.h>\n#include <unistd.h>\n')
once('cocoa_window.m', '@implementation WineMetalLayer\n', """\
/* Silver Palace (runtime/build-wine-arm64.sh in silver-wine), %s:
 * a shown window gets drawables at the display's refresh rate, a hidden, minimized, covered or
 * off-Space one at once, and a game then draws as fast as it can for nobody. For such a window
 * nextDrawable waits until 1/WINE_SILVER_HIDDEN_FPS s (default 60; 0, or anything but 1 to 1000,
 * turns it off) have passed since its previous frame. */
static uint64_t silver_hidden_interval(void)
{
    static uint64_t cached = UINT64_MAX;
    uint64_t interval = __atomic_load_n(&cached, __ATOMIC_RELAXED);

    if (interval == UINT64_MAX)
    {
        const char *s = getenv("WINE_SILVER_HIDDEN_FPS");
        long fps = s && *s ? strtol(s, NULL, 10) : 60;

        interval = fps > 0 && fps <= 1000 ? 1000000000ull / fps : 0;
        __atomic_store_n(&cached, interval, __ATOMIC_RELAXED);
    }
    return interval;
}

/* macOS delays the ordinary timed waits of an app none of whose windows can be seen by tens of
 * milliseconds; a kevent timer marked critical is not delayed. A signal can end the wait early:
 * the caller reads the clock again. */
static void silver_wait(uint64_t ns)
{
    struct kevent64_s ev;
    struct timespec ts;
    int kq = kqueue(), n, err;

    if (kq >= 0)
    {
        EV_SET64(&ev, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_CRITICAL | NOTE_NSECONDS, (int64_t)ns, 0, 0, 0);
        n = kevent64(kq, &ev, 1, &ev, 1, 0, NULL);
        err = errno;
        close(kq);
        if ((n == 1 && !(ev.flags & EV_ERROR)) || (n < 0 && err == EINTR)) return;
    }
    ts.tv_sec = ns / 1000000000;
    ts.tv_nsec = ns %% 1000000000;
    nanosleep(&ts, NULL);
}

static void silver_pace_hidden(CAMetalLayer *layer, uint64_t *last)
{
    uint64_t interval = silver_hidden_interval(), prev, now, due;
    id delegate;
    NSWindow *window;

    if (!interval) return;
    prev = __atomic_load_n(last, __ATOMIC_RELAXED);
    now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    due = prev + interval;
    if (prev && now < due)
    {
        delegate = layer.delegate;
        window = [delegate isKindOfClass:[NSView class]] ? [(NSView *)delegate window] : nil;
        if ([window isKindOfClass:[WineWindow class]] && [(WineWindow *)window silverPresentHidden])
        {
            while (now < due)
            {
                silver_wait(due - now);
                now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            }
            /* a frame that waited counts from when it was due, so overshoot does not lower the rate */
            if (now - due < interval) now = due;
        }
    }
    __atomic_store_n(last, now, __ATOMIC_RELAXED);
}


@implementation WineMetalLayer
{
    uint64_t silverLastNext;  /* when the previous frame went on, for silver_pace_hidden */
}
""" % mark)
once('cocoa_window.m', """\
    - (id<CAMetalDrawable>) nextDrawable
    {
        if ([self.delegate isKindOfClass:[WineMetalView class]])
""", """\
    - (id<CAMetalDrawable>) nextDrawable
    {
        silver_pace_hidden(self, &silverLastNext);

        if ([self.delegate isKindOfClass:[WineMetalView class]])
""")
for n, s in src.items():
    open(d + '/' + n, 'w', encoding='utf-8').write(s)
PY
  echo "applied arm64 fixup: hidden windows get at most 60 drawables a second"
}

cmd_patch() {
  local p n line record="$SRC/.silver-arm64"
  [ -f "$SRC/configure" ] || die "run fetch first"
  [ -f "$record" ] && { echo "already patched ($(cat "$record")); fetch again to redo"; return 0; }
  say "Silver Palace patches"
  while IFS= read -r p; do
    n="${p#"$PATCHES"/patches/x64/}"
    (cd "$SRC" && patch -p1 --dry-run -s -f < "$p" >/dev/null 2>&1) || die "$n does not fit (nothing of it applied)"
    (cd "$SRC" && patch -p1 -s -f --no-backup-if-mismatch < "$p") || die "patch failed: $n"
    echo "applied $n"
  done < <(patch_list "$ARM64_PATCHES")
  apply_upstream wine "$SRC"
  if [ -n "${SILVER_EXPORT:-}" ]; then
    rm -f "$AWORK/export.index"; EXPORT_N=0; EXPORT_TREE="$(export_snap)"
  fi
  local name
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    edit "${line% *}" "$SRC/${line#* }"
    name="${line% *}"; name="${name#silver_}"
    export_step "${name//_/-}" "$(WORK="$WORK" "$HERE/build-wine.sh" describe "${line% *}")"
  done <<< "$ARM64_EDITS"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    "${line%%|*}"
    name="${line%%|*}"
    export_step "${name//_/-}" "${line#*|}"
  done <<< "$ARM64_FIXUPS"
  rm -f "$AWORK/export.index"
  apply_own wine "$SRC"
  echo "$ENDFIELD_REV $SILVER_ARM64_REV" > "$record"
  changed_modules >/dev/null
}

cmd_build() {
  [ "$(uname -s) $(uname -m)" = "Darwin arm64" ] || die "build runs on an Apple silicon Mac"
  [ -f "$SRC/.silver-arm64" ] || die "run fetch and patch first"
  # before the long build, not after it: patch says the first only when it does its work, package at the end
  changed_modules >/dev/null
  wine_current
  local m="${MINGW_DIR:-$AWORK/llvm-mingw}"
  [ -x "$m/bin/arm64ec-w64-mingw32-clang" ] || die "llvm-mingw with arm64ec is not at $m (MINGW_DIR; run tools)"
  [ -x /opt/homebrew/bin/brew ] || die "Homebrew is not at /opt/homebrew (Mach9: bin/ci/brew.sh installs pins/brew-formulae)"
  [ -d "$HOME/.cargo/bin" ] && PATH="$HOME/.cargo/bin:$PATH"
  command -v cargo >/dev/null || die "Rust (cargo) is missing (run tools)"
  xcrun -f metal >/dev/null 2>&1 || die "Xcode's Metal toolchain is missing (xcodebuild -downloadComponent MetalToolchain)"
  # Always through Mach9's build-wine.sh: it skips configure and the parts that are current, and it
  # patches the library sonames in config.h before and after make (a plain make that regenerates
  # config.h loses them: SDL, FreeType, GnuTLS would not load from the bundle). The package takes FEX,
  # DXMT and vkd3d-proton from Mach9's bundle, and Mach9's build-fex.sh stages into
  # /usr/local/share/fex-emu (its absolute DATA_DIRECTORY), which needs root on most Macs: a build
  # that stops there, after "Wine SDK staged", has all this package needs.
  local log="$AWORK/build-mach9.log"
  say "Mach9 build (Mesa, GStreamer, Wine with the Silver patches, then FEX, DXMT, vkd3d-proton); log: $log"
  # MESA_REF: Mach9 builds its own Mesa from the tip of athei/mesa macos-patched, which moves; pinned
  # to MESA_REV, what a6-beta7's tree was built from, so a rebuild doesn't pick up a newer Mesa.
  if ! WINE_BUILD_ROOT="$ROOT" WINE_SRC="$SRC" MINGW_DIR="$m" FEX_REF="$FEX_REF" DXMT_REF="$DXMT_REF" MESA_REF="$MESA_REV" \
      "$ROOT/scripts/bin/build-wine.sh" > "$log" 2>&1; then
    tail -n 30 "$log"
    grep -q '^==> Wine SDK staged for' "$log" || die "Mach9's build failed before Wine was built (see $log)"
    echo "Mach9's build stopped after Wine was built (FEX, DXMT, vkd3d-proton come from Mach9's bundle)"
  fi
}

# DXMT with ARM64_DXMT_EDITS. build-dxmt.sh builds a commit of a repository, so the edits become one
# commit in a local clone, with fixed dates: the same edits give the same commit, and its trees stay
# incremental. It puts llvm-mingw last in PATH and refuses another mingw before it (Homebrew's), so it
# runs with a PATH of its own.
DXMT_SILVER="$AWORK/dxmt-silver"
DXMT_OUT="$ROOT/build/dxmt/dist"
# The commit a source function ends with: fixed names and dates, so the same source always gets the same commit id.
# That id is what a build records (COMMIT) and how package tells a build of another source (part_current).
silver_commit() { # <clone> [-a]
  GIT_AUTHOR_NAME=silver-wine GIT_AUTHOR_EMAIL=silver-wine@localhost GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" \
  GIT_COMMITTER_NAME=silver-wine GIT_COMMITTER_EMAIL=silver-wine@localhost GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" \
    git -C "$1" -c commit.gpgsign=false commit -q ${2:+"$2"} -m "silver-wine edits"
}
# DXMT_REF with the dxmt patches and edits as one commit in a local clone, for build-dxmt.sh.
dxmt_source() {
  local f
  [ -d "$DXMT_SILVER/.git" ] || git clone -q --no-checkout https://github.com/athei/dxmt "$DXMT_SILVER"
  git -C "$DXMT_SILVER" cat-file -e "$DXMT_REF^{commit}" 2>/dev/null || git -C "$DXMT_SILVER" fetch -q --tags origin
  git -C "$DXMT_SILVER" checkout -q -f -B silver "$DXMT_REF"
  apply_upstream dxmt "$DXMT_SILVER"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    edit "$f" "$DXMT_SILVER"
  done <<< "$ARM64_DXMT_EDITS"
  apply_own dxmt "$DXMT_SILVER"
  silver_commit "$DXMT_SILVER" -a
}
cmd_dxmt() {
  [ "$(uname -s) $(uname -m)" = "Darwin arm64" ] || die "dxmt runs on an Apple silicon Mac"
  [ -f "$ROOT/build/sdk/WINE_COMMIT" ] || die "run build first (DXMT links against that Wine)"
  local m="${MINGW_DIR:-$AWORK/llvm-mingw}" t log="$AWORK/build-dxmt.log" tools="$AWORK/dxmt-tools"
  xcrun -f metal >/dev/null 2>&1 || die "no Metal compiler (xcodebuild -downloadComponent MetalToolchain; with the command line tools selected, set DEVELOPER_DIR to Xcode)"
  mkdir -p "$tools"
  for t in meson ninja cmake; do
    [ -x "/opt/homebrew/bin/$t" ] || die "$t is missing (run tools)"
    ln -sfn "/opt/homebrew/bin/$t" "$tools/$t"
  done
  say "DXMT source ($DXMT_REF) + Silver edits"
  dxmt_source
  say "Mach9's DXMT build; log: $log"
  rm -f "$DXMT_OUT/COMMIT"
  PATH="$tools:/usr/bin:/bin:/usr/sbin:/sbin" WINE_BUILD_ROOT="$ROOT" WINE_SRC="$SRC" MINGW_DIR="$m" \
    DXMT_REPO="$DXMT_SILVER" DXMT_REF=silver "$ROOT/scripts/bin/build-dxmt.sh" > "$log" 2>&1 ||
    { tail -n 30 "$log"; die "the DXMT build failed (see $log)"; }
  [ "$(cat "$DXMT_OUT/COMMIT")" = "$(git -C "$DXMT_SILVER" rev-parse silver)" ] || die "$DXMT_OUT is not this DXMT"
  echo "DXMT $(cat "$DXMT_OUT/DESCRIBE") in $DXMT_OUT"
}

# ARM64_DXMT_EDITS as patch files, from a checkout of their own (no build).
cmd_export_dxmt() { # <out dir>
  local f name SRC="$AWORK/dxmt-export" EXPORT_KIND=dxmt EXPORT_N=0 EXPORT_TREE SILVER_EXPORT
  mkdir -p "$1"; SILVER_EXPORT="$(cd "$1" && pwd)"
  say "DXMT source ($DXMT_REF) for export"
  fetch_at "$SRC" https://github.com/athei/dxmt "$DXMT_REF"
  apply_upstream dxmt "$SRC"
  rm -f "$AWORK/export.index"; EXPORT_TREE="$(export_snap)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    edit "$f" "$SRC"
    name="${f#silver_}"
    export_step "${name//_/-}" "$(WORK="$WORK" "$HERE/build-wine.sh" describe "$f")"
  done <<< "$ARM64_DXMT_EDITS"
  rm -rf "$AWORK/export.index" "$SRC"
}

# DXMT's own files of the bundle from the dxmt step. nvngx.dll and nvapi64.dll stay Mach9's: nvngx.dll
# carries the signature of Mach9's build key, which a rebuilt one cannot have.
package_dxmt() { # <lib/wine of the package>
  local lib="$1" m="${MINGW_DIR:-$AWORK/llvm-mingw}" a f
  for a in aarch64-windows i386-windows; do
    for f in dxgi d3d10core d3d11 winemetal; do
      [ -f "$lib/dxgi/dxmt/$a/$f.dll" ] || die "the bundle has no dxgi/dxmt/$a/$f.dll"
      "$m/bin/llvm-strip" --strip-all -o "$lib/dxgi/dxmt/$a/$f.dll" "$DXMT_OUT/$a/$f.dll"
      [ "$(head -c 128 "$lib/dxgi/dxmt/$a/$f.dll" | grep -ca "Wine builtin DLL")" != 0 ] || die "$a/$f.dll lost its builtin marker"
    done
  done
  [ -f "$lib/aarch64-unix/winemetal.so" ] || die "the bundle has no aarch64-unix/winemetal.so"
  cp "$DXMT_OUT/aarch64-unix/winemetal.so" "$lib/aarch64-unix/winemetal.so"
  echo "replaced DXMT (9 files)"
}

# FEX with Mach9's build-fex.sh. Its staging step installs data files into /usr/local/share/fex-emu, which
# needs root on most Macs. Nothing in the package comes from there, so a build that stops at that point is
# done: the two DLLs are taken from the build folders. The same steps on Mach9's own commit give the
# bundle's two DLLs but for the time stamp (checked 2026-12-21). The unix halves stay Mach9's.
FEX_BUILD="$ROOT/build/fex"
FEX_SILVER="$AWORK/fex-silver"
FEX_PATCHES="$HERE/../patches/arm64/fex"
FEX_SRC_SILVER="$AWORK/fex-src"
# FEX_REF with patches/arm64/fex as one commit in a local clone, with fixed dates like DXMT's, for build-fex.sh.
fex_source() {
  local p
  [ -d "$FEX_SRC_SILVER/.git" ] || git clone -q --no-checkout https://github.com/athei/FEX "$FEX_SRC_SILVER"
  git -C "$FEX_SRC_SILVER" cat-file -e "$FEX_REF^{commit}" 2>/dev/null || git -C "$FEX_SRC_SILVER" fetch -q origin "$FEX_REF"
  git -C "$FEX_SRC_SILVER" checkout -q -f -B silver "$FEX_REF"
  for p in "$FEX_PATCHES"/*.patch; do
    git -C "$FEX_SRC_SILVER" apply --index "$p" || die "${p##*/} does not fit"
    echo "applied fex/${p##*/}"
  done
  silver_commit "$FEX_SRC_SILVER"
}
cmd_fex() {
  [ "$(uname -s) $(uname -m)" = "Darwin arm64" ] || die "fex runs on an Apple silicon Mac"
  [ -x "$ROOT/scripts/bin/build-fex.sh" ] || die "run fetch first"
  local m="${MINGW_DIR:-$AWORK/llvm-mingw}" log="$AWORK/build-fex.log" t want
  say "FEX source ($FEX_REF) + Silver patches"
  fex_source
  want="$(git -C "$FEX_SRC_SILVER" rev-parse silver)"
  say "Mach9's FEX build; log: $log"
  rm -rf "$FEX_SILVER"; mkdir -p "$FEX_SILVER"
  if ! PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" WINE_BUILD_ROOT="$ROOT" MINGW_DIR="$m" FEX_REPO="$FEX_SRC_SILVER" FEX_REF=silver \
      "$ROOT/scripts/bin/build-fex.sh" > "$log" 2>&1; then
    grep -q '^==> Staging FEX into' "$log" || { tail -n 30 "$log"; die "the FEX build failed (see $log)"; }
  fi
  [ "$(git -C "$ROOT/src-fex" rev-parse HEAD)" = "$want" ] || die "$ROOT/src-fex is not this FEX"
  for t in arm64ec:libarm64ecfex wow64:libwow64fex; do
    "$m/bin/llvm-strip" --strip-all -o "$FEX_SILVER/${t#*:}.dll" "$FEX_BUILD/${t%:*}/Bin/${t#*:}.dll"
  done
  echo "$want" > "$FEX_SILVER/COMMIT"
  echo "FEX in $FEX_SILVER"
}

# Wine loads FEX as xtajit64.dll (x86_64 programs) and xtajit.dll (32-bit ones): the same files twice.
package_fex() { # <lib/wine of the package>
  local t n x f
  for t in libarm64ecfex:xtajit64 libwow64fex:xtajit; do
    n="${t%:*}"; x="${t#*:}"
    cmp -s "$1/aarch64-windows/$n.dll" "$1/aarch64-windows/$x.dll" || die "$x.dll of the bundle is not its $n.dll"
    [ "$(head -c 128 "$FEX_SILVER/$n.dll" | grep -ca "Wine builtin DLL")" != 0 ] || die "$n.dll has no builtin marker"
    for f in "$n" "$x"; do cp "$FEX_SILVER/$n.dll" "$1/aarch64-windows/$f.dll"; done
  done
  echo "replaced FEX (4 files)"
}

# KosmicKrisp at MESA_KK_REV with patches/arm64/mesa, the same way as DXMT: one commit with fixed dates in a
# local clone, or no commit while the folder has no patch. MESA_BUILD_DIR is not Mach9's, so the Mesa that Wine was
# built against stays as it is.
MESA_SILVER="$AWORK/mesa-silver"
MESA_OUT="$AWORK/mesa-build/dist"
MESA_DRIVER=libvulkan_kosmickrisp.dylib
mesa_source() {
  local p from="$MESA_REPO"
  # the Wine build left a clone of the same repository: saves the download
  [ -d "$ROOT/src-mesa/.git" ] && from="$ROOT/src-mesa"
  [ -d "$MESA_SILVER/.git" ] || git clone -q --no-checkout "$from" "$MESA_SILVER"
  git -C "$MESA_SILVER" cat-file -e "$MESA_KK_REV^{commit}" 2>/dev/null || git -C "$MESA_SILVER" fetch -q "$MESA_REPO" "$MESA_KK_REV"
  git -C "$MESA_SILVER" checkout -q -f -B silver "$MESA_KK_REV"
  for p in "$HERE"/../patches/arm64/mesa/*.patch; do
    [ -e "$p" ] || continue   # no patch in the folder: the pattern itself
    git -C "$MESA_SILVER" apply --index "$p" || die "${p##*/} does not fit"
    echo "applied ${p##*/}"
  done
  git -C "$MESA_SILVER" diff --cached --quiet || silver_commit "$MESA_SILVER"
}
cmd_mesa() {
  [ "$(uname -s) $(uname -m)" = "Darwin arm64" ] || die "mesa runs on an Apple silicon Mac"
  [ -x "$ROOT/scripts/bin/build-mesa.sh" ] || die "run fetch first"
  local log="$AWORK/build-mesa.log"
  say "Mesa source ($MESA_KK_REV) + patches/arm64/mesa"
  mesa_source
  say "Mach9's Mesa build; log: $log"
  rm -f "$MESA_OUT/COMMIT"
  # Homebrew's bison first: this Mesa's host tools have a grammar (vtn_asm.y) that macOS's bison 2.3 cannot build,
  # and the Mesa script of MACH9_REV names a bison only for the driver's stage (Mach9 fixed that later, in 3dadff0)
  [ -x /opt/homebrew/opt/bison/bin/bison ] || die "no bison at /opt/homebrew/opt/bison/bin (run tools)"
  PATH="/opt/homebrew/opt/bison/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" WINE_BUILD_ROOT="$ROOT" MESA_REPO="$MESA_SILVER" MESA_REF=silver \
    MESA_SRC="$AWORK/mesa-src" MESA_BUILD_DIR="$AWORK/mesa-build" "$ROOT/scripts/bin/build-mesa.sh" > "$log" 2>&1 ||
    { tail -n 30 "$log"; die "the Mesa build failed (see $log)"; }
  [ "$(cat "$MESA_OUT/COMMIT")" = "$(git -C "$MESA_SILVER" rev-parse silver)" ] || die "$MESA_OUT is not this Mesa"
  echo "KosmicKrisp in $MESA_OUT/lib/$MESA_DRIVER"
}

# Only the driver: Zink and the Vulkan loader of the bundle stay Mach9's.
package_mesa() { # <lib/external of the package>
  [ -f "$1/$MESA_DRIVER" ] || die "the bundle has no lib/external/$MESA_DRIVER"
  # the bundle must be the one MESA_KK_REV was chosen for, or the package would differ in more than we know
  grep -qa "git-${MESA_BUNDLE_REV:0:10}" "$1/$MESA_DRIVER" || die "the bundle's driver is not from Mesa $MESA_BUNDLE_REV"
  cp "$MESA_OUT/lib/$MESA_DRIVER" "$1/$MESA_DRIVER"
  codesign --force --options runtime --sign - "$1/$MESA_DRIVER" 2>/dev/null || die "could not sign $MESA_DRIVER"
  echo "replaced the Vulkan driver ($MESA_DRIVER)"
}

cmd_install() {
  [ -f "$ROOT/build/wine/Makefile" ] || die "run build first"
  say "Staged install of the built Wine"
  rm -rf "$INST"
  # make install may remake stale PE modules, which needs llvm-mingw on PATH (appended, as Mach9 does)
  PATH="$PATH:${MINGW_DIR:-$AWORK/llvm-mingw}/bin" make -C "$ROOT/build/wine" install-lib DESTDIR="$INST" >/dev/null
  [ -d "$INST/usr/local/lib/wine/aarch64-unix" ] || die "no lib/wine/aarch64-unix in $INST/usr/local"
}

# What else is built from a path the patches change, as "<path> <id> [<module>...]": for a file outside dlls/ and
# server/ (a shared header) the modules that use the changed lines, for the folder of a module whose sources other
# modules are built from too (PARENTSRC) the ones of them the package replaces as well. A module's own folder
# names only that module, so a path that should be here and is not would leave its change out of the package
# without a word. <id> is git's id of the file or folder as it was read when the line was written (the word
# deleted for one the patches remove): after a later change to it the line counts as missing, until somebody has
# read the change and put in the id the stop names. No module after the id: the change was read and only modules
# that are changed themselves are built from it. One line for a path, and every line is for a path that is changed
# (a module's folder may have one too): a line nothing reads stops the run.
# dlls/msvcrt: ucrtbase is the C runtime x86 programs use (vcruntime140 forwards to it). The change is a faster
# strlen and its like, upstream/wine/0020 (which __finally an exception runs) and own/wine/0042 (kept C++ errors),
# which is in the ones that have std::exception_ptr. The older msvcr* made from the same sources stay Mach9's.
# dlls/msvcp90: own/wine/0042 changes nothing in msvcp100 to 120.
# include/msctf.idl: own/wine/0055 adds two defines that only msctf uses.
# dlls/xaudio2_7, libs/faudio: own/wine/0054 and 0059, in what opens a sound device and mixes. xactengine* does too but is for xbox 360 era
# games and stays Mach9's; x3daudio* and xapofx* only calculate.
ARM64_ALSO_BUILT="dlls/msvcrt 38d153920cd4027b303f8c600a6c2f80b76b4780 ucrtbase msvcr100 msvcr110 msvcr120 concrt140
dlls/msvcp90 519038fc904fe33cd04a3c7e12fb0bf95e6a495c msvcp140
dlls/xinput1_3 b89cd6c54af305c82dda919e5f098d9f5f07d2f0 xinput1_1 xinput1_2 xinput1_4 xinputuap
include/ddk/wdm.h 980cab99d23de8797d343518e0202965eb0adc8a ntoskrnl.exe
include/msctf.idl a86c2780e216d57c408695c0722c7f3bebcc4707 msctf
include/wine/unixlib.h ad55eb16dfd95ce4ce8e2fd5564038a338562572 ntdll win32u
include/winternl.h 399484089594a58c68c40fea9fc807972d3cdaba ntdll
dlls/xaudio2_7 93de82cd8241ddb6e2ce616b77d19f27109ed6fe xaudio2_0 xaudio2_1 xaudio2_2 xaudio2_3 xaudio2_4 xaudio2_5 xaudio2_6 xaudio2_7 xaudio2_8 xaudio2_9
libs/faudio/src/FAudio_platform_win32.c 841e3e795ec69e2487ae0c506541f8d5353088dc xaudio2_0 xaudio2_1 xaudio2_2 xaudio2_3 xaudio2_4 xaudio2_5 xaudio2_6 xaudio2_7 xaudio2_8 xaudio2_9"

# The Wine modules to package, one a line, from the paths that differ from the pinned commit in the tree as it is
# (new files too): dlls/<module>/... -> <module>, programs/<name>/... -> <name>.exe, server/... -> wineserver, and
# what ARM64_ALSO_BUILT names for the path. It prints them all or dies: at a path that needs a line there and has none for what it holds now, at a
# line that is there twice or that nothing reads, at a changed server protocol (every module would have to be
# replaced), at a tree with no change. So it is called on a line of its own or as x="$(changed_modules)", where
# the die ends the run, never as "for m in $(changed_modules)".
changed_modules() {
  local tree paths parents f m need keys="" used="" n lp lid lmods has mods id out=""
  tree="$(wine_tree_id "$SRC")" || die "no id of the Wine tree in $SRC"
  paths="$(git -C "$SRC" diff-tree -r --name-only "$WINE_REV" "$tree")" || die "no list of the changed files in $SRC"
  [ -n "$paths" ] || die "the Wine tree in $SRC has no change"
  # the folders other modules take sources from
  parents="$(sed -n 's|^PARENTSRC[[:space:]]*=[[:space:]]*\.\./\([^[:space:]]*\)[[:space:]]*$|\1|p' "$SRC"/dlls/*/Makefile.in | sort -u)"
  # what a line of the table can be for, as "<1 when it must have one> <path>": a module's folder (it must when
  # others take sources from it) and a file that is in no module's folder and not the server's
  while IFS= read -r f; do
    need=1
    case "$f" in
      include/wine/server_protocol.h|server/protocol.def)
        die "the patches change the server protocol: every module would have to be replaced" ;;
      dlls/*/*) m="${f#dlls/}"; m="${m%%/*}"; out="$out$m"$'\n'; f="dlls/$m"
        case $'\n'"$parents"$'\n' in *$'\n'"$m"$'\n'*) ;; *) need=0 ;; esac ;;
      server/*) out="${out}wineserver"$'\n'; continue ;;
      programs/*/*) m="${f#programs/}"; out="$out${m%%/*}.exe"$'\n'; continue ;;
    esac
    keys="$keys$need $f"$'\n'
  done <<< "$paths"
  keys="$(printf '%s' "$keys" | sort -u)"
  while read -r need f; do
    [ -n "$f" ] || continue   # no such path at all: only the server is changed
    n=0; has=""; mods=""
    while read -r lp lid lmods; do
      case "$lp" in "$f") n=$((n+1)); has="$lid"; mods="$lmods" ;; esac
    done <<< "$ARM64_ALSO_BUILT"
    [ "$n" -le 1 ] || die "ARM64_ALSO_BUILT has $n lines for $f"
    [ "$n$need" != 00 ] || continue   # a module's own folder with no line: that module, named above
    id="$(git -C "$SRC" rev-parse -q --verify "$tree:$f" 2>/dev/null)" || id=deleted
    [ "$has" = "$id" ] ||
      die "$f is changed and ARM64_ALSO_BUILT does not say which modules built from it are packaged (its id now: $id)"
    used="$used$f"$'\n'
    # shellcheck disable=SC2086  # one line for each module after the id
    [ -z "$mods" ] || out="$out$(printf '%s\n' $mods)"$'\n'
  done <<< "$keys"
  while read -r lp lid lmods; do
    [ -n "$lp" ] || continue
    case $'\n'"$used" in *$'\n'"$lp"$'\n'*) ;;
      *) die "ARM64_ALSO_BUILT has a line for $lp, which nothing reads (no changed module folder, no changed file outside the modules and the server)" ;;
    esac
  done <<< "$ARM64_ALSO_BUILT"
  printf '%s' "$out" | sort -u
}

# A build leaves the home folder's path in debug information, __FILE__ strings and C++ names made from
# file paths (?1Users?1<name>?1). Each is replaced by one of the same length, so nothing in a file moves;
# the replacement is the one build-wine.sh's scrub-home.py uses. A changed Mach-O file gets a new ad hoc
# signature. Ends with an error if the folder's name is left anywhere: in a file (any letter case, also
# as UTF-16), a file name or a link target.
scrub_home() { # <folder>
  python3 -I - "$1" "$HOME" <<'PY' || die "the package still names the home folder (see above)"
import os, re, subprocess, sys
top, home = sys.argv[1], os.fsencode(sys.argv[2].rstrip('/'))
parent, name = os.path.split(home)
if len(name) < 4:
    sys.exit('home folder name too short to look for: check the package by hand')
fake = (b'azurbuilder' * (len(name) // 11 + 1))[:len(name)]
dash = lambda p: re.sub(rb'[^A-Za-z0-9]', b'-', p)
mangle = lambda p: p.replace(b'/', b'?1') + b'?1'
new = os.path.join(parent, fake)
end = rb'(?![A-Za-z0-9._-])'
subs = [(re.compile(re.escape(home) + end), new), (re.compile(re.escape(mangle(home))), mangle(new)),
        (re.compile(rb'(?<![A-Za-z0-9._-])' + re.escape(dash(home)) + rb'(?![A-Za-z0-9._])'), dash(new))]
text = os.fsdecode(name).lower()
left = {text.encode(), dash(name).lower(), text.encode('utf-16le'), text.encode('utf-16be')}
named = lambda b: any(x in b.lower() for x in left)
macho = (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf')
changed = signed = 0
bad = []
for folder, dirs, names in os.walk(top):
    for n in dirs + names:
        p = os.path.join(folder, n)
        if named(os.fsencode(n)) or (os.path.islink(p) and named(os.fsencode(os.readlink(p)))):
            bad.append(p + ' (its name or link target)')
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        with open(p, 'rb') as f:
            data = f.read()
        out = data
        for pat, rep in subs:
            out = pat.sub(lambda m: rep, out)
        if out != data:
            assert len(out) == len(data)
            st = os.stat(p)
            os.chmod(p, st.st_mode | 0o200)
            with open(p, 'r+b') as f:
                f.write(out)
            changed += 1
            if out[:4] in macho:
                subprocess.run(['codesign', '--force', '--sign', '-', p], check=True, capture_output=True)
                subprocess.run(['codesign', '--verify', p], check=True)
                signed += 1
            os.chmod(p, st.st_mode & 0o7777)
            os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))
        if named(out):
            bad.append(p)
print('home folder name replaced in %d files (%d signed again)' % (changed, signed))
for p in bad:
    print('still there: ' + p)
sys.exit(1 if bad else 0)
PY
}

# A Wine tree as it is, as a git tree (made in an index of its own): the files of the pinned commit and all that
# git would add, but for .silver-arm64, which is only this script's note. read-tree first: a file of the commit
# is then looked at also where an ignore rule names it.
wine_tree_id() { # <tree>
  local idx="$AWORK/tree-id.index"
  rm -f "$idx"
  GIT_INDEX_FILE="$idx" git -C "$1" read-tree "$WINE_REV" && GIT_INDEX_FILE="$idx" git -C "$1" add -A -- . ':!.silver-arm64' &&
    GIT_INDEX_FILE="$idx" git -C "$1" write-tree && rm -f "$idx"
}
# Everything the patch command changed in the Wine source, new files included, as one patch on WINE_REV.
wine_patch() { # <file>
  local id
  id="$(wine_tree_id "$SRC")" || die "no id of the Wine tree in $SRC"
  git -C "$SRC" -c core.abbrev=12 diff --no-color "$WINE_REV" "$id" > "$1"
  grep -q '^diff --git ' "$1" || die "no Wine changes for $1"
}

# A package carries our DXMT, FEX and driver, each built from the source this script makes now. A part whose step
# failed or never ran, or that is left from other patches, stops the package here: up to a6-beta15 a missing part
# stayed Mach9's own file without a word (after a fex step that failed, a package with none of our FEX patches).
part_current() { # <step> <the COMMIT file of its build> <the name of the variable with its source clone> <its pinned commit>
  local have want rc tmp="$AWORK/part-check" other="the $1 build in ${2%/*} is of another source than this script makes (run $1 again)"
  have="$(cat "$2" 2>/dev/null)" || die "no $1 build in ${2%/*} (run $1)"
  # a pin the clone has never seen: no build there is of it, and making the source would begin with a download
  git -C "${!3}" cat-file -e "$4^{commit}" 2>/dev/null || die "$other"
  # the source is made again in a clone of the clone: what the build steps use, and anything tried by hand in it,
  # stays as it is
  rm -rf "$tmp"
  git clone -q --shared --no-checkout "${!3}" "$tmp" || die "no clone of ${!3} could be made"
  # a source half made must not give an id (the clone even starts with the build's own silver): set -e again
  # inside $( ), and no "|| die" on that line, where bash would ignore it
  set +e
  want="$(set -e; eval "$3=\$tmp"; "$1_source" >/dev/null; git -C "$tmp" rev-parse silver)"; rc=$?
  set -e
  [ "$rc" = 0 ] || die "the $1 source could not be made again"
  rm -rf "$tmp"
  [ "$have" = "$want" ] || die "$other"
}
# The Wine part by the same rule: the tree must be what the patch step makes now. The step runs again on a
# checkout of its own (the tree's objects, no copy of them) and the two trees are compared (wine_tree_id). patch
# itself cannot tell: it is skipped whenever its record is there, so a patch added after it ran, or a file changed
# by hand, would go into a package under the new name, or stay out of it, without a word.
wine_current() {
  local have want rc names tmp="$AWORK/part-check"
  # a commit on top would pass the compare of the trees, and the build reads the commit too (git describe)
  [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" = "$WINE_REV" ] || die "the Wine tree in $SRC is not at the pinned commit (run fetch)"
  # the x86_64 patches the step reads: the pinned ones, as fetched
  patches_pinned || die "the patches in $PATCHES are not the pinned ones (run fetch)"
  have="$(wine_tree_id "$SRC")" || die "no id of the Wine tree in $SRC"
  rm -rf "$tmp"; git init -q "$tmp"
  echo "$SRC/.git/objects" > "$tmp/.git/objects/info/alternates"
  # as in part_current: set -e again inside $( ), and no "|| die" on that line
  set +e
  want="$(set -e; SRC="$tmp"; unset SILVER_EXPORT
          git -C "$SRC" -c advice.detachedHead=false checkout -q -f "$WINE_REV"; cmd_patch >/dev/null; wine_tree_id "$SRC")"; rc=$?
  set -e
  [ "$rc" = 0 ] || { rm -rf "$tmp"; die "the patch step could not be run again"; }
  # sed, not head: head ends the pipe after five lines, and under pipefail a long list would end the script here
  names="$(git -C "$tmp" diff-tree -r --name-only "$have" "$want" | sed -n '1,5p' | tr '\n' ' ')" || true
  rm -rf "$tmp"
  [ "$have" = "$want" ] || die "the Wine tree in $SRC is not what the patch step makes now (run fetch, patch and build again); it differs in: $names"
}

# One changed module into the package: each form of it (PE for arm64 and arm64ec, PE for i386, the unix library)
# that the bundle and the build both have. A form only one of them has stops the package: Mach9's file of a
# patched module would stay in it, or a file the bundle never had would be left out. The PE files are stripped as
# Mach9 strips its own (bundle-wine.sh, Step 4e): a6-beta19 and the first a6-beta20 kept their debug sections (9 MB).
package_module() { # <module> <the package's wine tree> <the build's install prefix>
  local m="$1" lib="$2/lib/wine" from="$3/lib/wine" n f copied=0 strip="${MINGW_DIR:-$AWORK/llvm-mingw}/bin/llvm-strip"
  if [ "$m" = wineserver ]; then
    cp "$3/bin/wineserver" "$2/bin/wineserver"; copied=1
  else
    case "$m" in *.*) n="$m" ;; *) n="$m.dll" ;; esac
    for f in "aarch64-windows/$n" "i386-windows/$n" "aarch64-unix/${m%.*}.so"; do
      # 32-bit programs keep Mach9's msvcrt and ucrtbase. own/wine/0042 (kept C++ errors) is not in those two
      case "$m:$f" in msvcrt:i386-*|ucrtbase:i386-*) continue ;; esac
      [ -f "$lib/$f" ] || [ -f "$from/$f" ] || continue
      [ -f "$lib/$f" ] && [ -f "$from/$f" ] || die "$f is in only one of the bundle and the build"
      case "$f" in
        *-windows/*)
          "$strip" --strip-all -o "$lib/$f" "$from/$f" || die "cannot strip $f"
          # without this mark in its DOS header Wine takes the file for a native Windows one
          LC_ALL=C grep -qa 'Wine builtin DLL' < <(head -c 128 "$lib/$f") || die "$f is not marked as Wine's own after the strip" ;;
        *) cp "$from/$f" "$lib/$f" ;;
      esac
      copied=$((copied + 1))
    done
  fi
  [ "$copied" -gt 0 ] || die "$m: no file of it in both the bundle and the build"
  echo "replaced $m ($copied files)"
}
cmd_package() {
  local pkg="$AWORK/pkg" out="$AWORK/out/$NAME.tar.xz" tree lib mods m list=""
  rm -f "$out" "$out.sha256"   # a run that stops must not leave the package of a run before it under its name
  [ -f "$ROOT/build/sdk/WINE_COMMIT" ] || die "run build first"
  part_current dxmt "$DXMT_OUT/COMMIT" DXMT_SILVER "$DXMT_REF"
  part_current fex "$FEX_SILVER/COMMIT" FEX_SRC_SILVER "$FEX_REF"
  part_current mesa "$MESA_OUT/COMMIT" MESA_SILVER "$MESA_KK_REV"
  # DXMT links against the Wine build, so its build must be the later one (find: it compares to the nanosecond)
  [ -n "$(find "$DXMT_OUT/COMMIT" -newer "$ROOT/build/sdk/WINE_COMMIT")" ] || die "the dxmt build is older than the Wine build it links against (run dxmt again)"
  wine_current
  mods="$(changed_modules)"
  # and the build must have seen that tree: Mach9's build writes WINE_COMMIT each time it has built Wine
  [ -z "$(find "$SRC" -path "$SRC/.git" -prune -o -type f -newer "$ROOT/build/sdk/WINE_COMMIT" -print | head -n 1)" ] ||
    die "the Wine tree changed after the last build (run build again)"
  # installed here, each time: an install folder left from a build before this one cannot get into the package
  cmd_install
  say "Mach9 bundle + the changed modules"
  [ "$(sha_of "$AWORK/cache/${BASE_URL##*/}")" = "$BASE_SHA256" ] || die "the Mach9 bundle in $AWORK/cache is not the pinned file (run fetch)"
  rm -rf "$pkg"; mkdir -p "$pkg" "$AWORK/out"
  tar -xJf "$AWORK/cache/${BASE_URL##*/}" -C "$pkg"
  tree="$pkg/wine/wine.app/Contents/SharedSupport/wine"
  lib="$tree/lib/wine"
  [ -d "$lib/aarch64-unix" ] || die "the Mach9 bundle has another layout"
  for m in $mods; do
    package_module "$m" "$tree" "$INST/usr/local"; list="$list $m"
  done
  package_dxmt "$lib"
  package_fex "$lib"
  package_mesa "$tree/lib/external"
  cat > "$pkg/wine/.silver-wine" <<EOF
name=$NAME
rev=$SILVER_ARM64_REV
arch=arm64
base=mach9 $MACH9_TAG
ace=partial
tpshell=optin
engines=dxmt
EOF
  wine_patch "$pkg/wine/SOURCES-SILVER.patch"
  { echo "Silver Wine arm64 ($SILVER_ARM64_REV, experimental), a runtime of https://github.com/SELCORE/silver-palace-launcher"
    echo "Base: Mach9 $MACH9_TAG runtime bundle ($BASE_URL, sha256 $BASE_SHA256);"
    echo "source notice of its parts: share/licenses/ inside wine.app."
    echo "Replaced modules:$list, built from $WINE_REPO at $WINE_REV with these patches of"
    echo "https://github.com/stoicswe/Endfield_FineWine (commit $ENDFIELD_REV):"
    patch_list "$ARM64_PATCHES" | sed "s|^$PATCHES/patches/x64/|  |"
    echo "these fixes from other projects (patches/arm64/upstream/wine of https://github.com/SELCORE/silver-wine):"
    list_upstream wine
    echo "and these edits (functions of runtime/build-wine.sh in silver-palace-launcher), adapted to arm64:"
    sed -e '/^$/d' -e 's/ .*//' -e 's/^/  /' <<< "$ARM64_EDITS"
    echo "and these fixes of our own (patches/arm64/own/wine of https://github.com/SELCORE/silver-wine):"
    list_own wine
    echo "All of these changes as one patch against that Wine commit: SOURCES-SILVER.patch next to this file."
    echo "To build them: apply it to that commit and build with Mach9 $MACH9_TAG's bin/build-wine.sh"
    echo "($MACH9_REPO at $MACH9_REV, WINE_SRC=<the patched source>)."
    git -C "$DXMT_SILVER" -c core.abbrev=12 diff --no-color "$DXMT_REF" "$(cat "$DXMT_OUT/COMMIT")" > "$pkg/wine/SOURCES-SILVER-DXMT.patch"
    echo "Replaced DXMT files: dxgi, d3d10core, d3d11, winemetal (.dll) and winemetal.so, built from"
    echo "https://github.com/athei/dxmt at $DXMT_REF with these edits (from the same place):"
    sed -e '/^$/d' -e 's/^/  /' <<< "$ARM64_DXMT_EDITS"
    echo "and these fixes from other projects (patches/arm64/upstream/dxmt there):"
    list_upstream dxmt
    echo "and these of our own (patches/arm64/own/dxmt there):"
    list_own dxmt
    echo "as one patch: SOURCES-SILVER-DXMT.patch. To build them: commit it on top of that commit in a clone"
    echo "and run Mach9's bin/build-dxmt.sh with DXMT_REPO=<the clone> DXMT_REF=<the commit>."
    echo "nvngx.dll and nvapi64.dll are Mach9's own. License of DXMT: LGPL 2.1."
    git -C "$FEX_SRC_SILVER" -c core.abbrev=12 diff --no-color "$FEX_REF" "$(cat "$FEX_SILVER/COMMIT")" > "$pkg/wine/SOURCES-SILVER-FEX.patch"
    echo "Replaced FEX files: libarm64ecfex, xtajit64, libwow64fex, xtajit (.dll), built from"
    echo "https://github.com/athei/FEX at $FEX_REF with SOURCES-SILVER-FEX.patch."
    echo "To build them: commit that patch on top of that commit in a clone and run Mach9's bin/build-fex.sh"
    echo "with FEX_REPO=<the clone> FEX_REF=<the commit>. License: MIT (share/licenses/fex)."
    git -C "$MESA_SILVER" -c core.abbrev=12 diff --no-color "$MESA_KK_REV" "$(cat "$MESA_OUT/COMMIT")" > "$pkg/wine/SOURCES-SILVER-MESA.patch"
    echo "Replaced Vulkan driver: lib/external/$MESA_DRIVER (KosmicKrisp), built from"
    if [ -s "$pkg/wine/SOURCES-SILVER-MESA.patch" ]; then
      echo "$MESA_REPO at $MESA_KK_REV with SOURCES-SILVER-MESA.patch."
      echo "To build it: commit that patch on top of that commit in a clone and run Mach9's bin/build-mesa.sh"
      echo "with MESA_REPO=<the clone> MESA_REF=<the commit>. License: MIT, as Mesa (share/licenses/mesa)."
    else
      rm -f "$pkg/wine/SOURCES-SILVER-MESA.patch"
      echo "$MESA_REPO at $MESA_KK_REV, unchanged."
      echo "To build it: run Mach9's bin/build-mesa.sh with MESA_REF=<that commit> and Homebrew's bison first"
      echo "on PATH. License: MIT, as Mesa (share/licenses/mesa)."
    fi
    echo "After the build the home folder name in debug paths was replaced and the changed files signed ad hoc."
    echo "License: the Endfield_FineWine patches are under the GNU GPL version 3, so this package as a"
    echo "whole is distributed under the GNU GPL version 3; its parts keep their own licenses."
  } > "$pkg/wine/SOURCES-SILVER.txt"
  cp "$PATCHES/LICENSE" "$pkg/wine/LICENSE-Endfield_FineWine" 2>/dev/null || true
  scrub_home "$pkg/wine"
  (cd "$pkg" && COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --uid 0 --gid 0 --uname '' --gname '' \
    --options xz:compression-level=9 -cJf "$out.part" wine)
  mv "$out.part" "$out"
  sha_of "$out" > "$out.sha256"
  echo "$out ($(du -h "$out" | cut -f1), sha256 $(cat "$out.sha256"))"
}

case "${1:-}" in
  check) cmd_check ;;
  fetch) cmd_fetch ;;
  tools) cmd_tools ;;
  patch) cmd_patch ;;
  build) cmd_build ;;
  dxmt) cmd_dxmt ;;
  fex) cmd_fex ;;
  export-dxmt) [ -n "${2:-}" ] || die "usage: export-dxmt <out dir>"; cmd_export_dxmt "$2" ;;
  mesa) cmd_mesa ;;
  install) cmd_install ;;
  package) cmd_package ;;
  all) cmd_fetch; cmd_tools; cmd_patch; cmd_build; cmd_dxmt; cmd_fex; cmd_mesa; cmd_package ;;
  *) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 1 ;;
esac
