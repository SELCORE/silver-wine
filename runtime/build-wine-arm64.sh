#!/bin/bash
# Silver Wine for arm64 (no Rosetta). Experimental: builds, starts and opens the game window on the
# maintainer's Mac (2026-12-19, docs/ARM64.md); not used by the launcher yet and not released.
#
# Silver Wine (runtime/build-wine.sh) is x86_64 Wine (CrossOver 26.3) that runs under Rosetta 2. This
# script makes the arm64 variant: Wine, DXMT and the Metal side run natively, and only the game's own
# x86_64 code is emulated, by FEX (x86_64 programs run as ARM64EC processes). DirectX -> Metal
# translation stays (DXMT); D3DMetal cannot be used, since Apple ships it as x86_64 PE files only.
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
#   build-wine.sh's edits: tpshell retarget, Retina refresh, full-screen Dock, tzpoll, SDL pads
#   (DualSense), pad dead zone, volume root
# Not yet (to port by hand; `check` shows them failing):
#   - em-backports 0001-0017: upstream Wine 12 already has these ntoskrnl functions (backports)
#   - ace-core 0001-0002, 0007-0011, 0013, 0016-0020 (lsass stub, kernel object types, MDL, notify
#     routines): the ACE kernel driver does not load at the title screen on x86_64 either
#     (ace-status.md), so the first test goes without them
#   - stage1-macos/0001 (Rosetta exception fixes): no Rosetta here, not needed
#   - stage1-macos/0004 (msync alert index), misc/0011 (NtDelayExecution on QPC): code moved
#   - silver_hidden_pacing, silver_launcher_dock (winemac.drv), silver_dxmt_timestamp (DXMT): code moved
#   - silver_dxmt_vram: fits, but DXMT is Mach9's build for now (needs build-dxmt.sh with a local repo)
#   - PE signatures: Mach9 signs its PE files with a build key (trust lists); the replaced ones are not
#
# Usage: runtime/build-wine-arm64.sh check|fetch|tools|patch|build|install|package|all
#   check    any OS with git, curl and patch: fetch the arm64 Wine source and the Endfield patches and
#            report which of the Silver patches and edits fit it (changes nothing else)
#   fetch    Mach9's runtime bundle (sha256-pinned), Mach9's scripts and the Wine source at the pins
#   tools    llvm-mingw (Mach9's pinned release, into $AWORK/llvm-mingw, no sudo) and a check of the rest:
#            Homebrew with Mach9's pins/brew-formulae, Rust (cargo), Xcode's Metal toolchain
#   patch    apply ARM64_PATCHES, ARM64_EDITS and ARM64_FIXUPS to the Wine source (once; fetch again to
#            redo). With SILVER_EXPORT=<dir> each edit and fixup is also written as
#            <dir>/arm64/wine/NNNN-name.patch (patches/ in the repository is that output)
#   build    Mach9's bin/build-wine.sh (Mesa, GStreamer, Wine, FEX, DXMT, vkd3d-proton). Needs what
#            Mach9's docs/internals.md "Requirements" lists: Xcode's Metal toolchain, Homebrew at
#            /opt/homebrew with pins/brew-formulae, llvm-mingw with arm64ec at MINGW_DIR, Rust (see tools)
#   install  `make install-lib` of the built Wine into $AWORK/inst
#   package  Mach9's bundle + the changed modules + wine/.silver-wine -> $AWORK/out/<name>.tar.xz
# Env: WORK (default ./wine-work; this script uses $WORK/arm64), SILVER_ARM64_REV (see below),
#      MINGW_DIR (default $AWORK/llvm-mingw, where tools puts it).
# Try it: SILVER_HOME=<test folder> silverctl.sh install-runtime --from <tar.xz>, with engine dxmt and a
# copy of the prefix (an arm64 Wine updates the prefix it runs in; keep the x86_64 one untouched).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-$PWD/wine-work}"
AWORK="$WORK/arm64"
SILVER_ARM64_REV="${SILVER_ARM64_REV:-a3}"   # a1, a2: built and run 2026-12-19; a3 adds silver_fullscreen_dock (not built yet)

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
FEX_REF="${FEX_REF:-babdaa53b4dc2ae7e4344c97b179d09bc7f0bce7}"
DXMT_REF="${DXMT_REF:-1308b66e9304f9f12aa9b36cd196522b50308b0c}"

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
silver_pad_sdl dlls/winebus.sys
silver_pad_deadzone dlls/winebus.sys
silver_volume_root dlls/kernelbase/volume.c
"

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

fetch_patches() {
  [ -n "$ENDFIELD_REV" ] || die "no ENDFIELD_REV in build-wine.sh"
  [ "$(git -C "$PATCHES" rev-parse HEAD 2>/dev/null)" = "$ENDFIELD_REV" ] && return 0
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
"

# With SILVER_EXPORT=<dir>, each step of the patch command is also written as a patch file: the tree
# is snapshotted in an index of its own (HEAD and the work tree's own index stay as they are).
export_snap() { GIT_INDEX_FILE="$AWORK/export.index" git -C "$SRC" add -A -- . && GIT_INDEX_FILE="$AWORK/export.index" git -C "$SRC" write-tree; }
export_step() { # <name> <description>: what changed since the last snapshot
  [ -n "${SILVER_EXPORT:-}" ] || return 0
  local now out
  now="$(export_snap)"; EXPORT_N=$((EXPORT_N + 1))
  out="$SILVER_EXPORT/arm64/wine/$(printf '%04d' "$EXPORT_N")-$1.patch"
  mkdir -p "${out%/*}"
  { printf '%s\n\n%s\n\nApplies to: %s at %s\nwith the Endfield_FineWine patches of ARM64_PATCHES and the patches before this one.\n' "$1" "$2" "$WINE_REPO" "$WINE_REV"
    printf 'Generated by runtime/build-wine-arm64.sh; the script is the source (see docs/PATCHES.md).\n---\n'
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
  echo "$ENDFIELD_REV $SILVER_ARM64_REV" > "$record"
}

cmd_build() {
  [ "$(uname -s) $(uname -m)" = "Darwin arm64" ] || die "build runs on an Apple silicon Mac"
  [ -f "$SRC/.silver-arm64" ] || die "run fetch and patch first"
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
  if ! WINE_BUILD_ROOT="$ROOT" WINE_SRC="$SRC" MINGW_DIR="$m" FEX_REF="$FEX_REF" DXMT_REF="$DXMT_REF" \
      "$ROOT/scripts/bin/build-wine.sh" > "$log" 2>&1; then
    tail -n 30 "$log"
    grep -q '^==> Wine SDK staged for' "$log" || die "Mach9's build failed before Wine was built (see $log)"
    echo "Mach9's build stopped after Wine was built (FEX, DXMT, vkd3d-proton come from Mach9's bundle)"
  fi
}

cmd_install() {
  [ -f "$ROOT/build/wine/Makefile" ] || die "run build first"
  say "Staged install of the built Wine"
  rm -rf "$INST"
  # make install may remake stale PE modules, which needs llvm-mingw on PATH (appended, as Mach9 does)
  PATH="$PATH:${MINGW_DIR:-$AWORK/llvm-mingw}/bin" make -C "$ROOT/build/wine" install-lib DESTDIR="$INST" >/dev/null
  [ -d "$INST/usr/local/lib/wine/aarch64-unix" ] || die "no lib/wine/aarch64-unix in $INST/usr/local"
}

# The Wine modules the patches touch, from the files that differ from the pinned commit:
# dlls/<module>/... -> <module>, server/... -> wineserver.
changed_modules() {
  local f
  while IFS= read -r f; do
    case "$f" in
      dlls/*/*) f="${f#dlls/}"; echo "${f%%/*}" ;;
      server/*) echo wineserver ;;
    esac
  done < <(git -C "$SRC" diff --name-only "$WINE_REV") | sort -u
}

cmd_package() {
  local pkg="$AWORK/pkg" tree lib from m f n copied list=""
  [ -d "$INST/usr/local/lib/wine" ] || die "run install first"
  # A changed server protocol would need every module replaced (checked here: a die inside
  # $(changed_modules) would only end that subshell).
  ! git -C "$SRC" diff --name-only "$WINE_REV" | grep -qx -e include/wine/server_protocol.h -e server/protocol.def ||
    die "the patches change the server protocol: every module would have to be replaced"
  say "Mach9 bundle + the changed modules"
  rm -rf "$pkg"; mkdir -p "$pkg" "$AWORK/out"
  tar -xJf "$AWORK/cache/${BASE_URL##*/}" -C "$pkg"
  tree="$pkg/wine/wine.app/Contents/SharedSupport/wine"
  lib="$tree/lib/wine"; from="$INST/usr/local/lib/wine"
  [ -d "$lib/aarch64-unix" ] || die "the Mach9 bundle has another layout"
  for m in $(changed_modules); do
    copied=0
    if [ "$m" = wineserver ]; then
      cp "$INST/usr/local/bin/wineserver" "$tree/bin/wineserver"; copied=1
    else
      case "$m" in *.*) n="$m" ;; *) n="$m.dll" ;; esac
      for f in "aarch64-windows/$n" "i386-windows/$n" "aarch64-unix/${m%.*}.so"; do
        [ -f "$lib/$f" ] && [ -f "$from/$f" ] || continue
        cp "$from/$f" "$lib/$f"; copied=$((copied + 1))
      done
    fi
    [ "$copied" -gt 0 ] || die "$m: no file of it in both the bundle and the build"
    echo "replaced $m ($copied files)"; list="$list $m"
  done
  cat > "$pkg/wine/.silver-wine" <<EOF
name=$NAME
rev=$SILVER_ARM64_REV
arch=arm64
base=mach9 $MACH9_TAG
ace=partial
tpshell=optin
engines=dxmt
EOF
  { echo "Silver Wine arm64 ($SILVER_ARM64_REV, draft): built by runtime/build-wine-arm64.sh in"
    echo "https://github.com/SELCORE/silver-wine"
    echo "Base: Mach9 $MACH9_TAG runtime bundle ($BASE_URL, sha256 $BASE_SHA256);"
    echo "source notice of its parts: share/licenses/ inside wine.app."
    echo "Replaced modules:$list, built from $WINE_REPO at $WINE_REV with these patches of"
    echo "https://github.com/stoicswe/Endfield_FineWine (commit $ENDFIELD_REV):"
    patch_list "$ARM64_PATCHES" | sed "s|^$PATCHES/patches/x64/|  |"
    echo "and these edits of runtime/build-wine.sh:"
    sed -e '/^$/d' -e 's/ .*//' -e 's/^/  /' <<< "$ARM64_EDITS"
    echo "License: the Endfield_FineWine patches are under the GNU GPL version 3, so this package as a"
    echo "whole is distributed under the GNU GPL version 3; its parts keep their own licenses."
  } > "$pkg/wine/SOURCES-SILVER.txt"
  cp "$PATCHES/LICENSE" "$pkg/wine/LICENSE-Endfield_FineWine" 2>/dev/null || true
  (cd "$pkg" && tar -cJf "$AWORK/out/$NAME.tar.xz" wine)
  (cd "$AWORK/out" && sha_of "$NAME.tar.xz" > "$NAME.tar.xz.sha256")
  echo "$AWORK/out/$NAME.tar.xz ($(du -h "$AWORK/out/$NAME.tar.xz" | cut -f1), sha256 $(cat "$AWORK/out/$NAME.tar.xz.sha256"))"
}

case "${1:-}" in
  check) cmd_check ;;
  fetch) cmd_fetch ;;
  tools) cmd_tools ;;
  patch) cmd_patch ;;
  build) cmd_build ;;
  install) cmd_install ;;
  package) cmd_package ;;
  all) cmd_fetch; cmd_tools; cmd_patch; cmd_build; cmd_install; cmd_package ;;
  *) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 1 ;;
esac
