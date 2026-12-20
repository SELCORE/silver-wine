#!/bin/bash
# Builds Silver Wine: the launcher's own Wine runtime, tuned for Silver Palace.
#
# Base: the Azur Promilia launcher's runtime build (same author), pinned to one commit and checked
# by sha256: CodeWeavers' CrossOver source, the patches in its runtime/patches/apply.py (Korean
# keyboard and IME, Game Mode app bundle, wineserver and audio fixes, semaphore reuse, ...),
# DXMT built with its GPU hang fixes, and x86_64 FreeType/GnuTLS bundled in lib/.
#
# On top, for Silver Palace (UE5, DX11/DX12, Tencent ACE anti-cheat), patches from
# Endfield_FineWine (pinned commit) are compiled in, so the launcher needs no separate ACE module:
#   stage1-macos/0001          Rosetta 2 exception fixes (0F 1F NOP, privileged instructions)
#   stage1-macos/0004-0006     msync fixes (alert index on thread exit, wait-all rollback,
#                              one waiter node per thread): UE5 runs many worker threads on msync
#   stage1-macos/0012          pipe2 only where macOS has it (builds made with a newer SDK)
#   stage2-dwproton/em-backports, ace-core
#                              ntoskrnl kernel functions, callbacks and server objects that the
#                              ACE kernel component needs to load under Wine
#   stage2-dwproton/misc/0011  NtDelayExecution relative waits on QPC (frame pacing)
#   stage2-dwproton/misc/0009-0010, retargeted to Silver Palace (silver_tpshell_retarget)
#                              Endfield_FineWine's workaround for Tencent's protection shell
#                              (tpshell): GetProcAddress gives an int3 stub instead of
#                              KiUserApcDispatcher / KiUserCallbackDispatcher. OFF by default (the
#                              game reaches its title screen and runs for 20 minutes without it);
#                              WINE_SILVER_TPSHELL=1 turns it on, and only for
#                              SilverPalaceClient.exe and SilverPalaceClient-Win64-Shipping.exe.
#                              It hands the protection shell a stand-in for two ntdll functions, so
#                              the anti-cheat may treat it as tampering: use it only if needed.
# Silver Wine's own: winemac.drv hands a hidden, minimized, covered or off-Space window at most
#   WINE_SILVER_HIDDEN_FPS (default 60, 0 = off) Metal drawables a second (silver_hidden_pacing).
#   winemac.drv's Retina mode takes the display mode Wine started in and the same mode at another
#   refresh rate (60 Hz <-> 120 Hz) for one, so the desktop keeps its size (silver_retina_refresh).
#   The hidden official launcher has no Dock icon unless one of its windows is on screen
#   (silver_launcher_dock; WINE_SILVER_LAUNCHER_DOCK=1 turns it off).
#   While a full-screen game window is in front, the Dock and the menu bar are hidden, so the
#   pointer at the bottom edge no longer brings the Dock up and the Mac cursor back over the game
#   (silver_fullscreen_dock; WINE_SILVER_FULLSCREEN_DOCK=1 turns it off).
#   In a full-screen game the pointer stays a couple of points inside the screen's edges, so hot
#   corners and the Dock no longer react at the corners and edges (silver_fullscreen_corners;
#   WINE_SILVER_EDGE_INSET sets the points, 0 turns it off).
#   The game's window can go into a full-screen Space of its own: green button, Window > Enter Full
#   Screen or Ctrl+Cmd+F, windowed or full screen (silver_native_fullscreen, beta;
#   WINE_SILVER_NATIVE_FULLSCREEN=0 turns it off).
#   ntdll makes the official launcher's thread that spins in a busy loop around the clock sleep
#   between its reads once the launcher has started the game, so it no longer keeps a CPU core busy
#   while the game loads (silver_tzpoll; WINE_SILVER_TZPOLL=0 turns it off).
#   ntdll: a thread that spins on SwitchToThread/Sleep(0) for half a millisecond (Unreal's render thread
#   waiting for its RHI thread) sleeps 50 us per yield from then on instead of burning a core
#   (silver_yield; WINE_SILVER_YIELD_SLEEP_US=0 turns it off).
#   DXMT's Direct3D 11 has a timestamp query's value ready as soon as an event issued after it is
#   finished; without that the game stops at start on DXMT (silver_dxmt_timestamp, in the dxmt step).
#   DXMT's DXGI reports one graphics memory value on a Mac with unified memory (a share of the RAM)
#   as the adapter's video memory and the local budget, and no non-local budget (silver_dxmt_vram).
#   DXMT's Direct3D 11: a game thread that polls one not-ready query in a tight loop (Unreal's way to wait
#   for the GPU) waits on DXMT's Metal shared event instead of burning a core (silver_dxmt_getdata;
#   WINE_SILVER_DXMT_POLL_WAIT_MS=0 turns it off).
#   DXMT's winemetal holds every Metal command encoder until endEncoding: a force quit ends DXMT's encode
#   thread from outside, macOS then frees the thread's autoreleased objects, and an encoder still open
#   made Metal stop the process with a crash report (silver_dxmt_encoder_hold, since sp16).
# Controllers: Wine is built with SDL2 (the base builds it without), and libSDL2 is bundled in lib/ next to
#   FreeType and GnuTLS (silver_sdl in prepare). Silver Palace reads controllers only through XInput, and
#   without SDL winebus hands XInput only the pads it knows as Xbox pads by their USB ids: a DualSense
#   showed up as a plain HID device and the game saw no controller. SDL's game controller mapping makes
#   a DualSense, DualShock 4, Switch Pro or other known pad an XInput pad; winebus no longer insists on
#   raw HID for the two Sony pads while SDL runs (silver_pad_sdl).
#   The sticks get a small dead zone, so small stick moves do not make the game switch its prompts
#   between controller and keyboard (silver_pad_deadzone, since sp11).
# - kernelbase: GetVolumeInformationW takes the folder where a Mac disk is mounted (Z:\Volumes\<disk>\),
#   which GetVolumePathNameW gives as the volume root of every path on that disk. Wine refused it
#   (ERROR_DIR_NOT_ROOT), so Qt's QStorageInfo saw no volume and the official installer showed
#   "Storage available: -1B" for a folder on an external disk (silver_volume_root, since sp12).
# - winecoreaudio: shared-mode playback keeps at least 60 ms in its buffer (Wine gave 30 ms), and when the game's
#   audio thread is late anyway, float sound fades out and back in instead of a click; gaps go to the log
#   (silver_audio_cushion; WINE_SILVER_AUDIO_MIN_MS, 0 = Wine's size; WINE_SILVER_AUDIO_LOG=0).
# - ntdll: a new process starts with posix_spawn, not a double fork() that froze the game for 30-230 ms each time
#   it started a helper (its sound skipped a cycle; silver_spawn, WINE_SILVER_SPAWN=0 turns it off).
# Left out: misc/0008 (wintrust reports winex11.drv/winewayland.drv as signed): Linux drivers only.
#
# Usage: runtime/build-wine.sh prepare|deps|fetch|patch|configure|build|dxmt|bundle|package|all|package-lite
#   prepare   download the pinned base scripts and patches into $WORK (every other step runs it)
#   fetch     CrossOver source + base patches + the Silver Palace patches above; a new tree needs
#             configure again before build (make would remake config.h without the base's Vulkan lines)
#   patch     apply this script's own source edits again (SILVER_EDITS below); the Endfield
#             patches go in at fetch (to change them, fetch again). After an edit-only
#             change: patch, build, bundle, package (make rebuilds what changed)
#   package-lite  after package: Silver Wine lite from the packed archive, 57 MB instead of 295 MB
#             (no debug information, headers or build tools; see cmd_package_lite). Not part of all,
#             and the only step that needs neither the base scripts nor the network.
#   dxmt      as in the base script, plus this script's DXMT edits (SILVER_DXMT_EDITS). After a
#             change of those: dxmt, bundle, package
#   export-patches <dir>       fetch into $WORK (a new Wine tree: use a WORK of its own) and write each of
#             SILVER_EDITS as <dir>/x86_64/wine/NNNN-name.patch; export-dxmt-patches <dir> does the same
#             for SILVER_DXMT_EDITS on a new DXMT clone (no build). patches/ in the repository is
#             their output: export again after changing an edit.
#   the rest  as in the base script (see $WORK/base/runtime/build-runtime.sh)
# The package also carries wine/.silver-wine (rev, ace=builtin, tpshell=optin) for the launcher, and
# wine/share/wine/azur-engine.env with Silver Palace's defaults (write_engine_env below): every Wine
# process sets those variables at startup unless they are already set (the launcher still wins;
# AZUR_NO_ENGINE_DEFAULTS=1 skips the file).
# Env: WORK (default ./wine-work, no spaces), SILVER_REV (package revision, see below),
#      AZUR_REV / ENDFIELD_REV with their pinned checksums when moving to another commit.
# Output: $WORK/out/silver-wine-cx<ver>-dxmt<ver>-<rev>.tar.xz (+ .sha256), one folder "wine/"
# with the same layout as the runtime silverctl.sh installs today.
# Builds and releases run on the maintainer's Mac: bump SILVER_REV, push, then
# runtime/release-wine-mac.sh wine-<rev>. To try a build first: silverctl.sh install-runtime --from <tar.xz>.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-$PWD/wine-work}"
SILVER_REV="${SILVER_REV:-sp16}"   # bump when the patch set or base commit changes
export WORK

# Azur Promilia launcher runtime scripts at a fixed commit; each file is checked by sha256.
AZUR_REV="${AZUR_REV:-bb92191be6b8d8ce026029d20174b156efe5969b}"
AZUR_FILES="
runtime/build-runtime.sh|615a52b8b25c8a720fb06a49641971b5061d7554a8dc9f755a76c315c05e4eb4
runtime/patches/apply.py|bf24f2bb148024af895fe18f1a7e54c9523032f9d134603d3160a4fa939d5afa
runtime/patches/dxmt-apply.py|915a4df246dd593670e652b0d0a6bdc42c0d818bc4befcbaafacc82400313b54
runtime/scrub-home.py|e3f79f898d6bbbb12af2035de7bb608e377558d8a335ee23796a02437aeb6b8e
LICENSE|027aa341815a0568e48853644ac3c2c4fcd15da22f77519f19aafc650fe36180
"
ENDFIELD_REV="${ENDFIELD_REV:-f8f7f23b274c2b253b7bb0c93221638b551f4d28}"
SILVER_PATCHES="
stage1-macos/0001-*.patch
stage1-macos/0004-*.patch
stage1-macos/0005-*.patch
stage1-macos/0006-*.patch
stage1-macos/0012-*.patch
stage2-dwproton/em-backports/*.patch
stage2-dwproton/ace-core/*.patch
stage2-dwproton/misc/0011-*.patch
stage2-dwproton/misc/0009-*.patch
stage2-dwproton/misc/0010-*.patch
"
# This script's own source edits, "function path|line for SOURCES.txt": the patch step runs each
# function on its path in the Wine source, and the package's SOURCES.txt lists the second column.
SILVER_EDITS="
silver_tpshell_retarget dlls/kernel32/module.c|misc/0010 retargeted to SilverPalaceClient(-Win64-Shipping).exe, on only with WINE_SILVER_TPSHELL=1
silver_hidden_pacing dlls/winemac.drv|winemac.drv: hidden windows get at most WINE_SILVER_HIDDEN_FPS (default 60) drawables a second
silver_retina_refresh dlls/winemac.drv|winemac.drv: Retina mode ignores the refresh rate when it looks for the display mode Wine started in
silver_launcher_dock dlls/winemac.drv|winemac.drv: the official launcher has a Dock icon only while one of its windows is on screen (WINE_SILVER_LAUNCHER_DOCK=1 turns it off)
silver_fullscreen_dock dlls/winemac.drv|winemac.drv: while a full-screen window is on screen the app hides the Dock and the menu bar, so the screen edges do not bring them up (WINE_SILVER_FULLSCREEN_DOCK=1 turns it off)
silver_fullscreen_corners dlls/winemac.drv|winemac.drv: while the front window is full screen, a cursor clip that covers the whole desktop keeps the pointer WINE_SILVER_EDGE_INSET points (default 2, 0 = off) inside the screen edges, so hot corners do not fire
silver_tzpoll dlls/ntdll/unix|ntdll: once the official launcher has started the game, its thread that reads the clock in a busy loop sleeps between reads (WINE_SILVER_TZPOLL=0 turns it off)
silver_yield dlls/ntdll/unix|ntdll: a thread that yields in a tight loop for WINE_SILVER_YIELD_SPIN_US (default 500) sleeps WINE_SILVER_YIELD_SLEEP_US (default 50, 0 = off) per yield until it does other work
silver_pad_sdl dlls/winebus.sys|winebus: while SDL runs, DualSense and DualShock 4 go through SDL (XInput pads), not raw HID only (WineBus\Devices\054C Hidraw=1 undoes it)
silver_pad_deadzone dlls/winebus.sys|winebus: SDL game controllers get a small stick and trigger dead zone and send no report when nothing changed (WINE_SILVER_PAD_DEADZONE, 0 = off)
silver_volume_root dlls/kernelbase/volume.c|kernelbase: GetVolumeInformationW accepts a Mac disk's mount folder (Z:\\Volumes\\<disk>\\) that GetVolumePathNameW gives as a volume root, and GetVolumePathNameW ends that root with a backslash
silver_audio_cushion dlls/winecoreaudio.drv|winecoreaudio: shared-mode playback gets a buffer of at least WINE_SILVER_AUDIO_MIN_MS (default 60, 0 = off), float sound fades out and in around a gap instead of clicking, gaps are logged (silver-audio:, WINE_SILVER_AUDIO_LOG=0 off)
silver_spawn dlls/ntdll/unix|ntdll: a new process's loader starts with posix_spawn instead of a double fork(), which held up the whole parent (a game's picture and sound) for tens of ms per GB of its memory (WINE_SILVER_SPAWN=0 turns it off)
silver_native_fullscreen dlls/winemac.drv|winemac.drv: the game's window can go into a full-screen Space of its own (green button, Window > Enter Full Screen, Ctrl+Cmd+F), windowed or full screen (WINE_SILVER_NATIVE_FULLSCREEN=0 turns it off)
"
# This script's edits of the DXMT source, run by the base's dxmt step after its own patches:
# "function|line for SOURCES.txt".
SILVER_DXMT_EDITS="
silver_dxmt_timestamp|DXMT d3d11: a TIMESTAMP query's value is ready once an event issued after it is signalled (the game reads it once, right then)
silver_dxmt_getdata|DXMT d3d11: a thread spinning on one not-ready query waits for the GPU's next signal on DXMT's shared event (at most 1 ms a time) instead of polling on (WINE_SILVER_DXMT_POLL_WAIT_MS=0 turns it off)
silver_dxmt_vram|DXMT dxgi: on unified memory one value from the RAM size is the adapter's video memory and the local budget; the non-local budget is 0
silver_dxmt_encoder_hold|DXMT winemetal: every Metal command encoder is held until endEncoding, so a thread Wine ends from outside (force quit) no longer takes the whole process down (Metal: command encoder released without endEncoding)
"
BASE="$WORK/base"
BASE_SH="$BASE/runtime/build-runtime.sh"
PATCHES="$WORK/endfield"

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
case "$WORK" in *" "*) die "WORK must not contain spaces: $WORK";; esac

sha_of() { shasum -a 256 "$1" | cut -d' ' -f1; }

# Replace exactly one line of the base script; stop if the line is not there (the base changed).
edit_base() { # <grep -F pattern> <sed expression>
  [ "$(grep -cF -- "$1" "$BASE_SH")" = 1 ] || die "base script: expected one line with: $1"
  sed -i.bak -e "$2" "$BASE_SH" && rm -f "$BASE_SH.bak"
}

cmd_prepare() {
  # Done again whenever this script changes (its edits of the base script may have changed).
  local stamp; stamp="$BASE/.prepared-$(sha_of "$0" | cut -c1-16)"
  [ -f "$stamp" ] && [ -d "$PATCHES/x64" ] && [ -f "$PATCHES/LICENSE" ] && return 0
  say "Base scripts (azur-promilia-launcher @ $AZUR_REV)"
  rm -rf "$BASE"; mkdir -p "$BASE"
  local line f want
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    f="${line%%|*}"; want="${line#*|}"
    mkdir -p "$BASE/$(dirname "$f")"
    curl -fsSL --retry 5 --retry-all-errors -o "$BASE/$f" \
      "https://raw.githubusercontent.com/SELCORE/azur-promilia-launcher/$AZUR_REV/$f"
    [ "$(sha_of "$BASE/$f")" = "$want" ] || die "$f is not the pinned file (sha256 $(sha_of "$BASE/$f"))"
    echo "$f sha256 ok"
  done <<< "$AZUR_FILES"
  chmod +x "$BASE_SH"

  # Name the package after this launcher and say in SOURCES.txt what was added.
  edit_base 'local name="azur-runtime-cx' 's|local name="azur-runtime-cx|local name="silver-wine-cx|'
  edit_base 'This runtime was built by runtime/build-runtime.sh in https://github.com/SELCORE/azur-promilia-launcher' \
    's|^This runtime was built by runtime/build-runtime.sh in https://github.com/SELCORE/azur-promilia-launcher$|Silver Wine ${PATCH_REV}: built by runtime/build-wine.sh in https://github.com/SELCORE/silver-wine\
from runtime/build-runtime.sh of https://github.com/SELCORE/azur-promilia-launcher (commit ${SILVER_AZUR_REV}),\
plus these patches of https://github.com/stoicswe/Endfield_FineWine (commit ${SILVER_ENDFIELD_REV}):\
${SILVER_PATCH_LIST}|'
  edit_base 'in runtime/patches/apply.py (revision ${PATCH_REV}' \
    's|in runtime/patches/apply.py (revision \${PATCH_REV}|in runtime/patches/apply.py (azur-promilia-launcher at the commit above|'
  # SOURCES.txt says under which license the package is distributed (write_licenses), and names
  # DXMT's license by the file DXMT ships at this version instead of the base's wording.
  edit_base '  (GMP, Nettle, GnuTLS: LGPL; FreeType: FreeType License)' \
    's|^  (GMP, Nettle, GnuTLS: LGPL; FreeType: FreeType License)$|  (GMP, Nettle, GnuTLS: LGPL; FreeType: FreeType License; SDL2: zlib License)\
\
License: the Endfield_FineWine patches are under the GNU General Public License version 3, so this\
package as a whole is distributed under the GNU GPL version 3. Its parts keep their own licenses;\
the license texts, as each project ships them, are in share/licenses/. The complete corresponding\
source is what this file lists: the sources above at the given versions and checksums, and the\
scripts and patches in the repositories at the given commits.|'
  edit_base 'DXMT:  ${DXMT_VER} by Feifan He for CodeWeavers (LGPL-2.1-or-later)' \
    's|^DXMT:  \${DXMT_VER} by Feifan He for CodeWeavers (LGPL-2.1-or-later)$|DXMT:  ${DXMT_VER} by Feifan He (license: share/licenses/dxmt/LICENSE)|'
  # The standard engine ships no defaults file; this one ships Silver Palace's (write_engine_env).
  edit_base '  rm -f "$f"' \
    's|^  rm -f "\$f"$|  rm -f "$f"; if [ -n "${SILVER_ENGINE_ENV:-}" ]; then mkdir -p "${f%/*}"; cp "$SILVER_ENGINE_ENV" "$f"; fi|'
  # This script's DXMT edits go in right after the base's DXMT patches (step dxmt-edits below).
  edit_base '  python3 -I "$HERE/patches/dxmt-apply.py" "$src"' \
    's|^  python3 -I "\$HERE/patches/dxmt-apply.py" "\$src"$|  python3 -I "$HERE/patches/dxmt-apply.py" "$src"; "$SILVER_SELF" dxmt-edits "$src"|'

  silver_sdl

  say "Endfield_FineWine patches ($ENDFIELD_REV)"
  rm -rf "$PATCHES"; mkdir -p "$PATCHES"
  git -C "$PATCHES" init -q
  git -C "$PATCHES" fetch -q --depth 1 https://github.com/stoicswe/Endfield_FineWine.git "$ENDFIELD_REV"
  git -C "$PATCHES" checkout -q FETCH_HEAD
  [ "$(git -C "$PATCHES" rev-parse HEAD)" = "$ENDFIELD_REV" ] || die "Endfield_FineWine is not the pinned commit"
  mv "$PATCHES/patches/x64" "$PATCHES/x64.tmp"
  find "$PATCHES" -mindepth 1 -maxdepth 1 ! -name x64.tmp ! -name LICENSE -exec rm -rf {} +   # LICENSE: for write_licenses
  mv "$PATCHES/x64.tmp" "$PATCHES/x64"
  touch "$stamp"
}

# SDL2 for winebus's SDL bus (see the header): built as x86_64 from its official source release with the
# base's other libraries (deps), Wine configured --with-sdl, libSDL2 bundled in lib/ (Wine dlopens it by
# name; the launcher sets DYLD_FALLBACK_LIBRARY_PATH to lib/). Only the joystick, game controller and
# haptic parts are used, so SDL's audio, video and render parts are left out.
SDL2_LIB='sdl2|5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165|https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.tar.gz'
silver_sdl() {
  edit_base 'freetype|0550350666d427c74daeb85d5ac7bb353acba5f76956395995311a9c6f063289|' \
    "/^freetype|0550350666d4/a\\
$SDL2_LIB
"
  edit_base '  build_lib freetype --without-harfbuzz --without-png --without-bzip2 --without-brotli --with-zlib' \
    's|^  build_lib freetype --without-harfbuzz .*--with-zlib$|&\
  build_lib sdl2 --disable-audio --disable-video --disable-render|'
  edit_base '      --with-freetype --with-gnutls --with-coreaudio --without-sdl \' \
    's|--with-coreaudio --without-sdl |--with-coreaudio --with-sdl |'
  edit_base '  for l in libfreetype.6.dylib libgnutls.30.dylib; do' \
    's|^  for l in libfreetype.6.dylib libgnutls.30.dylib; do$|  for l in libfreetype.6.dylib libgnutls.30.dylib libSDL2-2.0.0.dylib; do|'
  # configure must also have found the name to dlopen: stop rather than ship a winebus that says
  # "SDL support not compiled in!" again.
  edit_base '  grep -E '"'"'SONAME_LIB(VULKAN|MOLTENVK)'"'"' "$BLD/include/config.h"' \
    's%^  grep -E .SONAME_LIB(VULKAN|MOLTENVK). "$BLD/include/config.h"$%&\
  grep -q "^.define SONAME_LIBSDL2 " "$BLD/include/config.h" || die "configure did not find SDL2 (see $WORK/configure.log)"%'
}

# Wine gives a DualSense or DualShock 4 to games as a raw HID device only, and drops SDL's copy of it,
# so with SDL built in (silver_sdl) such a pad still never became an XInput pad: on the Mac it showed
# "ignoring non-hidraw device 054c:0ce6". Silver Palace reads pads only through XInput. This edit
# keeps the raw HID preference for those two pads only when the SDL bus did not start (no libSDL2),
# so they are not lost then. The per-device registry option still wins:
# HKLM\System\CurrentControlSet\Services\WineBus\Devices\054C, Hidraw (DWORD) 1 = raw HID as before.
silver_pad_sdl() { # <dlls/winebus.sys>
  python3 -I - "$1/main.c" <<'PY'
import sys
mark = 'silver-pad-sdl v1'
path = sys.argv[1]
with open(path, encoding='utf-8') as f:
    src = f.read()
if mark in src:
    print('already ' + mark)
    sys.exit(0)
if 'silver_sdl_up' in src:
    sys.exit('ERROR: dlls/winebus.sys/main.c has a partial silver-pad-sdl: run fetch for a new tree')
edits = [
    ('static BOOL is_hidraw_enabled(WORD vid, WORD pid, const USAGE_AND_PAGE *usages, UINT buttons)\n',
     '/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + ':\n'
     ' * set by the SDL bus thread once SDL has started, before any other bus starts */\n'
     'static BOOL silver_sdl_up;\n\n'
     'static BOOL is_hidraw_enabled(WORD vid, WORD pid, const USAGE_AND_PAGE *usages, UINT buttons)\n'),
    ('    if (is_dualshock4_gamepad(vid, pid)) prefer_hidraw = TRUE;\n'
     '    if (is_dualsense_gamepad(vid, pid)) prefer_hidraw = TRUE;\n',
     '    /* ' + mark + ': with SDL running these pads go through SDL, as XInput pads */\n'
     '    if (is_dualshock4_gamepad(vid, pid) && !silver_sdl_up) prefer_hidraw = TRUE;\n'
     '    if (is_dualsense_gamepad(vid, pid) && !silver_sdl_up) prefer_hidraw = TRUE;\n'),
    ('    status = winebus_call(bus.init_code, bus.init_args);\n'
     '    *bus.init_status = status;\n',
     '    status = winebus_call(bus.init_code, bus.init_args);\n'
     '    if (!status && bus.init_code == sdl_init) silver_sdl_up = TRUE;  /* ' + mark + ' */\n'
     '    *bus.init_status = status;\n'),
]
for old, new in edits:
    if src.count(old) != 1:
        sys.exit('ERROR: dlls/winebus.sys/main.c is not as expected (silver-pad-sdl): ' + old.splitlines()[0].strip())
    src = src.replace(old, new)
with open(path, 'w', encoding='utf-8') as f:
    f.write(src)
print('applied ' + mark)
PY
}

# SDL passes every tiny stick move on to XInput. With sp10 the game switched its button prompts between
# controller and keyboard while a DualSense was on, so typing in chat was hard; small stick moves (a pad in the
# hand, a bumped desk) are the suspected cause. This edit gives the SDL game controller's sticks a small dead zone at the centre (values
# within it are 0) and the triggers a small one at rest, and sends no input report when an axis event leaves the
# report as it was. WINE_SILVER_PAD_DEADZONE=<0-16000> sets the stick dead zone (default 3000 of 32767, about
# 9%; 0 turns both off). Joysticks that SDL does not map as game controllers are not touched.
silver_pad_deadzone() { # <dlls/winebus.sys>
  python3 -I - "$1/bus_sdl.c" <<'PY'
import sys
mark = 'silver-pad-deadzone v1'
path = sys.argv[1]
with open(path, encoding='utf-8') as f:
    src = f.read()
if mark in src:
    print('already ' + mark)
    sys.exit(0)
if 'silver_pad_deadzone' in src:
    sys.exit('ERROR: dlls/winebus.sys/bus_sdl.c has a partial silver-pad-deadzone: run fetch for a new tree')
helper = ('/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + ':\n'
          ' * a small dead zone for the sticks and triggers of SDL game controllers */\n'
          'static int silver_pad_deadzone(int axis, int value)\n'
          '{\n'
          '    static int stick = -1;\n'
          '    int zone;\n\n'
          '    if (stick < 0)\n'
          '    {\n'
          '        const char *env = getenv("WINE_SILVER_PAD_DEADZONE");\n'
          '        stick = env && *env ? atoi(env) : 3000;\n'
          '        if (stick < 0 || stick > 16000) stick = 3000;\n'
          '    }\n'
          '    if (!stick) return value;\n'
          '    if (axis == SDL_CONTROLLER_AXIS_TRIGGERLEFT || axis == SDL_CONTROLLER_AXIS_TRIGGERRIGHT) zone = stick / 3;\n'
          '    else zone = stick;\n'
          '    return (value > -zone && value < zone) ? 0 : value;\n'
          '}\n\n')
edits = [
    ('static BOOL set_report_from_controller_event(struct sdl_device *impl, SDL_Event *event)\n',
     helper + 'static BOOL set_report_from_controller_event(struct sdl_device *impl, SDL_Event *event)\n'),
    ('            SDL_ControllerAxisEvent *ie = &event->caxis;\n\n'
     '            if (ie->axis == SDL_CONTROLLER_AXIS_LEFTY || ie->axis == SDL_CONTROLLER_AXIS_RIGHTY)\n'
     '                ie->value = -ie->value - 1; /* match XUSB / GIP protocol */\n\n'
     '            hid_device_set_abs_axis(iface, ie->axis, ie->value);\n'
     '            bus_event_queue_input_report(&event_queue, iface, state->report_buf, state->report_len);\n',
     '            SDL_ControllerAxisEvent *ie = &event->caxis;\n'
     '            BYTE silver_prev[1024];  /* ' + mark + ' */\n'
     '            BOOL silver_cmp = state->report_len <= sizeof(silver_prev);\n'
     '            int silver_value = silver_pad_deadzone(ie->axis, ie->value);\n\n'
     '            if (ie->axis == SDL_CONTROLLER_AXIS_LEFTY || ie->axis == SDL_CONTROLLER_AXIS_RIGHTY)\n'
     '                silver_value = silver_value ? -silver_value - 1 : 0; /* match XUSB / GIP protocol */\n\n'
     '            if (silver_cmp) memcpy(silver_prev, state->report_buf, state->report_len);\n'
     '            hid_device_set_abs_axis(iface, ie->axis, silver_value);\n'
     '            if (silver_cmp && !memcmp(silver_prev, state->report_buf, state->report_len)) break;  /* nothing changed */\n'
     '            bus_event_queue_input_report(&event_queue, iface, state->report_buf, state->report_len);\n'),
]
if '#include <string.h>' not in src:   # memcpy, memcmp
    edits.append(('#include <stdlib.h>\n', '#include <stdlib.h>\n#include <string.h>  /* ' + mark + ' */\n'))
for old, new in edits:
    if src.count(old) != 1:
        sys.exit('ERROR: dlls/winebus.sys/bus_sdl.c is not as expected (silver-pad-deadzone): ' + old.splitlines()[0].strip())
    src = src.replace(old, new)
with open(path, 'w', encoding='utf-8') as f:
    f.write(src)
print('applied ' + mark)
PY
}

silver_patch_list() { # the patch files, in order
  local g p
  for g in $SILVER_PATCHES; do
    for p in "$PATCHES"/x64/$g; do [ -f "$p" ] || die "no patch matches $g"; echo "$p"; done
  done
}

# The Endfield patches go in once, when fetch makes a new tree, and $src/.silver-endfield then says
# which (ENDFIELD_REV and the list); the patch step only checks that record. To change them: fetch.
# A patch is applied only if a dry run shows that all of it fits (patch(1) keeps the hunks that fit).
# "patch -R --dry-run" cannot tell whether a patch is in: em-backports/0001 does not reverse on a
# fully patched tree, because ace-core/0013 rewrites the functions it adds.
cmd_silver_patches() {
  local src="$WORK/wine-src" record p n want line
  [ -d "$src" ] || die "run fetch first"
  record="$src/.silver-endfield"
  want="$ENDFIELD_REV $(silver_patch_list | sed "s|^$PATCHES/x64/||" | tr '\n' ' ')"
  say "Applying the Silver Palace patches"
  if [ -f "$record" ]; then
    [ "$(cat "$record")" = "$want" ] || die "this tree has other Endfield patches than the ones listed: run fetch"
    echo "already: the Endfield patches at $ENDFIELD_REV"
  else
    while IFS= read -r p; do
      n="${p#"$PATCHES"/x64/}"
      (cd "$src" && patch -p1 --dry-run -s -f < "$p" >/dev/null 2>&1) ||
        die "$n does not fit $src (nothing of it applied): run fetch for a new tree"
      (cd "$src" && patch -p1 -s -f < "$p") || die "patch failed: $n"
      echo "applied $n"
    done < <(silver_patch_list)
    echo "$want" > "$record"
  fi
  local fn rel n=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    fn="${line%% *}"; rel="${line#* }"; rel="${rel%%|*}"; n=$((n + 1))
    if [ -n "${SILVER_EXPORT:-}" ]; then
      silver_export_one "$fn" "$src" "$rel" "$SILVER_EXPORT/x86_64/wine" "$n" "${line#*|}" \
        "CrossOver $(silver_base_var CX_VER) source with the base's patches and the Endfield_FineWine patches"
    else
      "$fn" "$src/$rel"
    fi
  done <<< "$SILVER_EDITS"
}

silver_base_var() { sed -n "s/^$1=\"\${$1:-\(.*\)}\"\$/\1/p" "$BASE_SH"; }   # a default of the base script

# One edit as a patch file (patches/ in this repository): the edit's path before and after, compared by
# git. The files are for reading and review; the edit functions in this script stay the source, so a
# changed edit is exported again (export-patches, export-dxmt-patches) instead of the file being edited.
silver_export_one() { # <function> <tree> <path in tree> <out dir> <number> <description> <what it applies to>
  local fn="$1" tree="$2" rel="$3" dir="$4" tmp out name
  name="${fn#silver_}"; name="${name//_/-}"
  out="$dir/$(printf '%04d' "$5")-$name.patch"
  tmp="$(mktemp -d)"; mkdir -p "$tmp/a" "$tmp/b" "$dir"
  (cd "$tree" && tar -cf - --exclude .git "$rel") | tar -xf - -C "$tmp/a"
  if [ "$rel" = . ]; then "$fn" "$tree" > /dev/null; else "$fn" "$tree/$rel" > /dev/null; fi
  (cd "$tree" && tar -cf - --exclude .git "$rel") | tar -xf - -C "$tmp/b"
  { printf '%s (%s)\n%s\n---\n' "$name" "$fn" "$6"
    (cd "$tmp" && git diff --no-index --no-color --src-prefix= --dst-prefix= a b) || [ $? = 1 ]
  } > "$out"
  grep -q '^diff --git ' "$out" || die "$fn changed nothing in $tree/$rel (a tree that already has the edit? export needs a new one)"
  rm -rf "$tmp"
  echo "exported ${out#"$dir"/}"
}

# DXMT edits as patch files: a new clone of DXMT at the base's version with the base's DXMT patches,
# then each of SILVER_DXMT_EDITS. Needs git and python3 only (no build).
cmd_export_dxmt() { # <out dir>
  local ver src="$WORK/dxmt-export" line n=0
  cmd_prepare
  ver="$(silver_base_var DXMT_VER)"; [ -n "$ver" ] || die "no DXMT_VER in the base script"
  say "DXMT $ver for export"
  rm -rf "$src"
  git clone -q --depth 1 --branch "$ver" https://github.com/3Shain/dxmt.git "$src"
  python3 -I "$BASE/runtime/patches/dxmt-apply.py" "$src" > /dev/null
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n + 1))
    silver_export_one "${line%%|*}" "$src" . "$1/x86_64/dxmt" "$n" "${line#*|}" "DXMT $ver with the base's DXMT patches"
  done <<< "$SILVER_DXMT_EDITS"
  rm -rf "$src"
}

# Silver Palace drew ~105 FPS for nobody and used ~0.9 more CPU core while its window was covered
# (M5 Pro, 60 Hz display, game limit 60 or 240, VSync on or off): a shown window gets Metal drawables
# at the display's refresh rate, which is what holds a game's frame limit, but a hidden, minimized,
# covered or off-Space window gets them at once. This edit makes WineMetalLayer's nextDrawable wait
# for such a window (how and why: the comments it adds). D3DMetal, DXMT and MoltenVK all draw into
# WineMetalView's WineMetalLayer. Frames that take no drawable are not paced: DXMT's blit-model swap
# chain presents nothing while minimized (the base's DXMT_HIDDEN_FPS, off here, covers that).
silver_hidden_pacing() { # <dlls/winemac.drv>
  python3 -I - "$1" <<'PY'
import re
import sys
d = sys.argv[1]
mark = 'silver-hidden-pacing v1'
src = {}
for name in ('cocoa_window.h', 'cocoa_window.m', 'd3dmetal_objc.m'):
    with open(d + '/' + name, encoding='utf-8') as f:
        src[name] = f.read()
if all(mark in s for s in src.values()):
    print('already ' + mark)
    sys.exit(0)
if any('silver-hidden-pacing' in s for s in src.values()):
    sys.exit('ERROR: dlls/winemac.drv has another or a partial silver-hidden-pacing: run fetch for a new tree')
if src['cocoa_window.m'].count('[WineMetalLayer layer]') != 1:
    sys.exit('ERROR: dlls/winemac.drv: WineMetalView no longer makes a WineMetalLayer, so nothing would be paced')

def once(name, pattern, repl):  # repl(indent, line) -> text that replaces the line
    if len(re.findall(pattern, src[name], flags=re.M)) != 1:
        sys.exit('ERROR: dlls/winemac.drv/%s: no single line matches %s' % (name, pattern))
    src[name] = re.sub(pattern, lambda m: repl(m.group(1), m.group(0)), src[name], count=1, flags=re.M)

once('cocoa_window.h', r'^([ \t]*)- \(void\) setRetinaMode:\(BOOL\)mode;\n', lambda i, line: line +
     '\n' + i + '- (BOOL) silverPresentShown;  /* ' + mark + ' */\n')
# _lastDisplayID is only set at the end of checkWineDisplayLink, which runs on every order in or out,
# occlusion, Space, screen and minimize change: non-zero while the window can be seen.
once('cocoa_window.m', r'^([ \t]*)- \(void\) checkWineDisplayLink\n', lambda i, line:
     i + '/* ' + mark + ': YES while the window can be seen (it has a display link);\n' +
     i + ' * read by WineMetalLayer on the thread that presents. NO until checkWineDisplayLink finds it on a display. */\n' +
     i + '- (BOOL) silverPresentShown\n' +
     i + '{\n' +
     i + '    return __atomic_load_n(&_lastDisplayID, __ATOMIC_RELAXED) != 0;\n' +
     i + '}\n\n' + line)
once('cocoa_window.m', r'^([ \t]*)_lastDisplayID = displayID;\n', lambda i, line:
     i + '__atomic_store_n(&_lastDisplayID, displayID, __ATOMIC_RELAXED);\n')
once('d3dmetal_objc.m', r'^()#import "d3dmetal_objc.h"\n', lambda i, line: line +
     '#include <errno.h>\n#include <stdint.h>\n#include <stdlib.h>\n#include <sys/event.h>\n'
     '#include <time.h>\n#include <unistd.h>\n')
once('d3dmetal_objc.m', r'^()@implementation WineMetalLayer\n', lambda i, line: '''\
/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), %s:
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

/* macOS delays the ordinary timed waits (nanosleep, mach_wait_until, condition variables) of an app
 * none of whose windows can be seen by tens of milliseconds (measured for the DXMT hidden-fps patch
 * of azur-promilia-launcher); a kevent timer marked critical is not delayed. A signal can end the
 * wait early: the caller reads the clock again. */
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
        if ([window isKindOfClass:[WineWindow class]] && ![(WineWindow *)window silverPresentShown])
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
''' % mark)
once('d3dmetal_objc.m', r'^([ \t]*)- \(id<CAMetalDrawable>\) nextDrawable\n\1\{\n', lambda i, line:
     line + i + '    silver_pace_hidden(self, &silverLastNext);\n\n')

for name, s in src.items():
    with open(d + '/' + name, 'w', encoding='utf-8') as f:
        f.write(s)
print('applied ' + mark)
PY
}

# Retina mode (the launcher's Retina setting) and the display's refresh rate. winemac.drv remembers
# the display mode Wine started in (a volatile registry key that lives as long as the wineserver,
# which the launcher keeps running between games) and reports the desktop in Retina pixels only while
# the display is in that mode; a running process looks again only after it changed the mode itself.
# The refresh rate was part of the comparison, so after a change of it (60 Hz <-> 120 Hz ProMotion)
# everyone was told a desktop in points, half the size, while a game that had started in Retina mode
# went on converting coordinates as Retina: at the next click in its full-screen window Wine clipped
# the cursor to the monitor as it now knew it, the game's process halved that once more, and the
# mouse could not leave the top left quarter of the screen. (A game started after the change got no
# Retina mode at all.) This edit takes the rate out of the comparison. Seen on the Mac (started at
# 120 Hz, display switched to 60 Hz): sp3 reports 1800x1169, sp4 stays at 3600x2338.
# Not changed: a mode of another size, with other flags or another pixel encoding is still not the
# start mode, nor is any mode of a display attached after the wineserver started (nothing stored for
# it), and running processes are still not told when Retina mode goes off. Cocoa's own comparison
# (mode:matchesMode: in cocoa_app.m) still tells rates apart, so a program can ask for another rate.
# Test tools: runtime/test (sp-cliptest.exe while sp-display toggle switches the rate).
silver_retina_refresh() { # <dlls/winemac.drv>
  python3 -I - "$1" <<'PY'
import sys
path = sys.argv[1] + '/display.c'
mark = 'silver-retina-refresh v1'
with open(path, encoding='utf-8') as f:
    s = f.read()
if mark in s:
    print('already ' + mark)
    sys.exit(0)
if 'silver-retina-refresh' in s:
    sys.exit('ERROR: dlls/winemac.drv/display.c has another silver-retina-refresh: run fetch for a new tree')
decl = '    double mode_refresh;\n'
test = ('    mode_refresh = CGDisplayModeGetRefreshRate(mode);\n'
        '    if (!mode_refresh)\n'
        '        mode_refresh = 60;\n'
        '    if (fabs(desc->refresh - mode_refresh) > 0.1)\n'
        '        return FALSE;\n')
note = ('    /* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), %s: the refresh\n'
        '     * rate is not compared. The mode Wine started in and the same mode at another rate (60 Hz,\n'
        '     * 120 Hz ProMotion) count as one mode, so a change of the rate while programs run does not\n'
        '     * turn Retina mode off: that left the desktop at half its size and a game that had started\n'
        '     * in Retina mode with its mouse held in the top left quarter of the screen. Size, flags and\n'
        '     * pixel encoding are compared as before. */\n' % mark)
if s.count(decl) != 1 or s.count(test) != 1:
    sys.exit('ERROR: dlls/winemac.drv/display.c: display_mode_matches_descriptor does not compare the '
             'refresh rate the way this edit expects')
s = s.replace(decl, '').replace(test, note)
with open(path, 'w', encoding='utf-8') as f:
    f.write(s)
print('applied ' + mark)
PY
}

# The hidden official launcher showed in the Dock next to the game, with the same icon, for the two
# minutes the launcher app lets it live after the game's start (user report 2026-12-12: "two
# windows"). winemac.drv gives a process its Dock icon (activation policy "regular") when it first
# shows a window, and never takes it back; the official launcher shows its window for a moment at
# start before spwin hides it. With this edit that one program has a Dock icon only while one of
# its windows is on screen: both the step to "regular" and the step back to "accessory" are decided
# a second after a window is shown or hidden, so the short flash at start gives no icon at all, and
# "Show Launcher" gets the icon back. WINE_SILVER_LAUNCHER_DOCK=1 keeps the old behaviour.
silver_launcher_dock() { # <dlls/winemac.drv>
  python3 -I - "$1" <<'PY'
import sys
mark = 'silver-launcher-dock v2'
paths = [sys.argv[1] + '/cocoa_app.m', sys.argv[1] + '/cocoa_window.m']
texts = []
for path in paths:
    with open(path, encoding='utf-8') as f:
        texts.append(f.read())
if all(mark in t for t in texts):
    print('already ' + mark)
    sys.exit(0)
# An earlier version of this edit (a tree that was built with it) is taken out first.
was = ''
if any('silver-launcher-dock' in t or 'silverDock' in t for t in texts):
    import re
    found = re.search(r'silver-launcher-dock v\d+', texts[0])
    was = found.group(0) if found else 'silver-launcher-dock'
    texts[0], n1 = re.subn(r'    /\* Silver Palace \(runtime/build-wine\.sh in silver-palace-launcher\), silver-launcher-dock v\d+\.\n.*?'
                           r'(?=    - \(void\) transformProcessToForeground:)', '', texts[0], flags=re.S)
    texts[0], n2 = re.subn(r'        /\* silver-launcher-dock v\d+: decided a second later.*?            return;\n        \}\n', '',
                           texts[0], flags=re.S)
    texts[1], n3 = re.subn(r'        \[controller performSelector:@selector\(silverDockLater\)\];[^\n]*\n', '', texts[1])
    if (n1, n2, n3) != (1, 1, 1) or any('silver-launcher-dock' in t or 'silverDock' in t or 'silver_dock' in t for t in texts):
        sys.exit('ERROR: dlls/winemac.drv has a silver-launcher-dock this edit cannot replace: run fetch for a new tree')
method = '''    - (void) transformProcessToForeground:(BOOL)activateIfTransformed
    {
'''
first = '''        if ([NSApp activationPolicy] != NSApplicationActivationPolicyRegular)
        {
            NSMenu* mainMenu;
'''
hide = '''        [self endWindowDragging];
        [controller windowWillOrderOut:self];
'''
helpers = '''    /* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ''' + mark + '''.
     * The official launcher (SilverPalaceLauncherGlobal.exe) runs with its windows hidden while it
     * starts the game, and would sit in the Dock next to the game with the same icon. For that
     * program the Dock icon follows its windows: a second after one is shown or hidden, the
     * process is "regular" if a window is on screen (or minimized) and "accessory" if none is.
     * A window that is shown and hidden again within that second changes nothing.
     * WINE_SILVER_LAUNCHER_DOCK=1 turns this off. */
    static BOOL silver_dock_pass, silver_dock_pending, silver_dock_activate;

    static BOOL silver_dock_process(void)
    {
        static int wanted = -1;

        if (wanted < 0)
        {
            const char* env = getenv("WINE_SILVER_LAUNCHER_DOCK");
            NSString* bundle = [[[NSBundle mainBundle] bundlePath] lastPathComponent];
            NSString* name = [[NSProcessInfo processInfo] processName];
            NSString* exe = @"SilverPalaceLauncherGlobal";

            wanted = !(env && !strcmp(env, "1")) &&
                     ((bundle && [bundle rangeOfString:exe options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                      (name && [name rangeOfString:exe options:NSCaseInsensitiveSearch].location != NSNotFound));
        }
        return wanted;
    }

    - (void) silverDockCheck
    {
        BOOL shown = NO;
        NSWindow* window;

        silver_dock_pending = NO;
        for (window in [NSApp windows])
        {
            if ([window isKindOfClass:[WineWindow class]] && ([window isVisible] || [window isMiniaturized]))
            {
                shown = YES;
                break;
            }
        }
        if (shown && [NSApp activationPolicy] != NSApplicationActivationPolicyRegular)
        {
            silver_dock_pass = YES;
            [self transformProcessToForeground:silver_dock_activate];
            silver_dock_pass = NO;
        }
        else if (!shown && [NSApp activationPolicy] == NSApplicationActivationPolicyRegular)
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        silver_dock_activate = NO;
    }

    /* A window of this process was shown or hidden: look at the Dock icon a second from now. */
    - (void) silverDockLater
    {
        if (!silver_dock_process() || silver_dock_pending) return;
        silver_dock_pending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [self silverDockCheck];
        });
    }

'''
gate = '''        /* ''' + mark + ''': decided a second later for the official launcher */
        if (silver_dock_process() && !silver_dock_pass &&
            [NSApp activationPolicy] != NSApplicationActivationPolicyRegular)
        {
            if (activateIfTransformed) silver_dock_activate = YES;  /* as the callers of this second asked */
            [self silverDockLater];
            return;
        }
'''
hook = '''        [controller performSelector:@selector(silverDockLater)];  /* ''' + mark + ''' */
'''
if texts[0].count(method + first) != 1 or texts[1].count(hide) != 1:
    sys.exit('ERROR: dlls/winemac.drv: transformProcessToForeground or doOrderOut is not as this edit expects it')
texts[0] = texts[0].replace(method + first, helpers + method + gate + first)
texts[1] = texts[1].replace(hide, hide + hook)
for path, text in zip(paths, texts):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
print(('replaced %s with ' % was if was else 'applied ') + mark)
PY
}

# Issue #14: the game's full-screen window is a borderless window over the whole screen, not a macOS
# full-screen Space, and winemac.drv never sets the app's presentation options. Wine holds the
# pointer inside the screen while the camera turns, but the real pointer still reaches the bottom
# edge, where macOS brings up the Dock (the Dock's reveal zone), and the Mac cursor shows over the
# game until the pointer leaves that zone. Clipping settings (UseConfinementCursorClipping, the
# event tap) only decide how the pointer is held inside the screen, so they cannot stop it. The
# Mac driver's CaptureDisplaysForFullscreen would, but it captures every display, which also hides
# the input method's candidate window and notifications.
# With this edit, while one of the app's visible windows on the current Space is full screen, the app
# asks for NSApplicationPresentationHideDock | HideMenuBar (macOS keeps them only while the app is
# in front, and puts the Dock back on Cmd-Tab). When no such window is left the edit takes back only
# what it set. WINE_SILVER_FULLSCREEN_DOCK=1 turns it off.
silver_fullscreen_dock() { # <dlls/winemac.drv>
  python3 -I - "$1" <<'PY'
import sys
mark = 'silver-fullscreen-dock v1'
path = sys.argv[1] + '/cocoa_app.m'
with open(path, encoding='utf-8') as f:
    text = f.read()
if mark in text:
    print('already ' + mark)
    sys.exit(0)
if 'silver-fullscreen-dock' in text or 'silverFullscreenDock' in text:
    sys.exit('ERROR: dlls/winemac.drv has another silver-fullscreen-dock: run fetch for a new tree')
method = '''    - (void) updateFullscreenWindows
    {
'''
helper = '''    /* Silver Palace (runtime/build-wine.sh in silver-wine), ''' + mark + '''.
     * A full-screen Wine window is a borderless window over the whole screen, not a full-screen
     * Space, so the pointer at the bottom edge brought up the Dock (and the Mac cursor) over the
     * game. While a visible window of this app on the current Space is full screen, the app hides
     * the Dock and the menu bar; macOS applies that only while the app is in front. When none is
     * left, only what this set is taken back. WINE_SILVER_FULLSCREEN_DOCK=1 turns it off. */
    - (void) silverFullscreenDock
    {
        static int off = -1;
        static BOOL hidden = NO;
        const NSApplicationPresentationOptions hide = NSApplicationPresentationHideDock |
                                                      NSApplicationPresentationHideMenuBar;
        const NSApplicationPresentationOptions others = NSApplicationPresentationAutoHideDock |
                                                        NSApplicationPresentationAutoHideMenuBar |
                                                        NSApplicationPresentationFullScreen;
        NSApplicationPresentationOptions now, want;
        BOOL anyFullscreen = NO;
        NSNumber* windowNumber;

        if (off < 0)
        {
            const char* env = getenv("WINE_SILVER_FULLSCREEN_DOCK");
            off = env && !strcmp(env, "1");
        }
        if (off) return;

        for (windowNumber in [NSWindow windowNumbersWithOptions:0])
        {
            WineWindow* window = (WineWindow*)[NSApp windowWithWindowNumber:[windowNumber integerValue]];
            if ([window isKindOfClass:[WineWindow class]] && window.fullscreen && [window isVisible])
            {
                anyFullscreen = YES;
                break;
            }
        }

        now = [NSApp presentationOptions];
        want = now;
        if (anyFullscreen && !hidden && !(now & (hide | others)))
            want = now | hide;  /* never over other Dock or menu bar options or a full-screen Space */
        else if (!anyFullscreen && hidden)
            want = now & ~hide;
        if (want == now) return;

        @try
        {
            [NSApp setPresentationOptions:want];
            hidden = (want & hide) == hide;
        }
        @catch (NSException* e)
        {
            NSLog(@"''' + mark + ''': presentation options 0x%lx not taken: %@", (unsigned long)want, e);
        }
    }

'''
call = '''        [self silverFullscreenDock];  /* ''' + mark + ''' */
'''
if text.count(method) != 1:
    sys.exit('ERROR: dlls/winemac.drv: updateFullscreenWindows is not as this edit expects it')
text = text.replace(method, helper + method + call)
with open(path, 'w', encoding='utf-8') as f:
    f.write(text)
print('applied ' + mark)
PY
}

# Issue #14, second part: macOS hot corners still fired during play with sp13. On a Mac with one
# display the game's full-screen cursor clip (win32u clip_fullscreen_window, the monitor's rect) is
# the whole desktop, and macdrv_clip_cursor turns a clip that covers every screen into no clip at
# all, so the pointer reaches the screen's corners and edges, where hot corners (and the Dock)
# react. With this edit, while the front Wine window is full screen, such a clip becomes the desktop
# rect pulled in by WINE_SILVER_EDGE_INSET points on each side (default 2, 0 turns it off), so the
# pointer stays just inside the edges. Windows programs still get the clip they asked for; the
# game's camera keeps getting mouse movement at the edge as before.
silver_fullscreen_corners() { # <dlls/winemac.drv>
  python3 -I - "$1" <<'PY'
import sys
mark = 'silver-fullscreen-corners v1'
path = sys.argv[1] + '/cocoa_app.m'
with open(path, encoding='utf-8') as f:
    text = f.read()
if mark in text:
    print('already ' + mark)
    sys.exit(0)
if 'silver-fullscreen-corners' in text or 'silver_edge_inset' in text:
    sys.exit('ERROR: dlls/winemac.drv has another silver-fullscreen-corners: run fetch for a new tree')
func = '''int macdrv_clip_cursor(CGRect r)
{
'''
loop_end = '''                if (!NSContainsRect(nsrect, [screen frame]))
                {
                    clipping = TRUE;
                    break;
                }
            }
'''
helper = '''/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ''' + mark + '''.
 * A clip that covers every screen means no clip on the Mac, so in a full-screen game the pointer
 * reached the screen's corners and edges, where hot corners and the Dock react. While the front Wine
 * window is full screen, such a clip is pulled in by WINE_SILVER_EDGE_INSET points (default 2,
 * 0 = off) on each side instead. Returns TRUE with the new rect when it applies. */
static BOOL silver_edge_inset(WineApplicationController* controller, CGRect* rect)
{
    static double inset = -1;
    WineWindow* front;
    CGRect inner;

    if (inset < 0)
    {
        const char* env = getenv("WINE_SILVER_EDGE_INSET");
        inset = env ? strtod(env, NULL) : 2;
        if (!(inset >= 0 && inset <= 64)) inset = 2;
    }
    if (inset == 0) return FALSE;

    front = [controller frontWineWindow];
    if (!front || !front.fullscreen) return FALSE;

    inner = CGRectInset(*rect, inset, inset);
    if (CGRectIsEmpty(inner)) return FALSE;
    *rect = inner;
    return TRUE;
}

'''
hook = '''            if (!clipping && silver_edge_inset(controller, &rect))  /* ''' + mark + ''' */
                clipping = TRUE;
'''
if text.count(func) != 1 or text.count(loop_end) != 1 or text.index(loop_end) < text.index(func):
    sys.exit('ERROR: dlls/winemac.drv: macdrv_clip_cursor is not as this edit expects it')
text = text.replace(loop_end, loop_end + hook)
text = text.replace(func, helper + func)
with open(path, 'w', encoding='utf-8') as f:
    f.write(text)
print('applied ' + mark)
PY
}

# Native macOS full screen for the game (beta, 12/20 ask "macOS 네이티브 전체화면 지원 (초록 버튼, 스페이스)").
# winemac.drv gives a window the green full-screen button and Window > Enter Full Screen only when
# it is resizable (WS_THICKFRAME or a maximize box). The game's window is neither: windowed it has a
# title bar with a greyed green button, full screen it is a borderless window over the screen, so
# it could never go into a Space of its own. With this edit, in the game's process
# (SilverPalaceClient*, WINE_SILVER_NATIVE_FULLSCREEN=1 for every process, 0 off), a top-level
# window with a title bar, or a borderless one that covers a screen, can go full screen: green
# button, Window > Enter Full Screen and Ctrl+Cmd+F (Wine's own shortcut is Ctrl+Opt+Cmd+F, kept in
# other processes). While it is in the Space the Cocoa window is titled and resizable, which is
# what AppKit needs to take it in and bring it back (SDL does the same); Windows still gets its own
# style, and the sizes sent to Windows are worked out with that style. Leaving the Space puts the
# window's own style back. The hot corners edge inset (silver_fullscreen_corners) also counts a
# window in a Space as full screen. What the game makes of the new size is its business: windowed,
# it gets the Space's size like a resized window; on a Mac with a notch the Space is the part below it.
silver_native_fullscreen() { # <dlls/winemac.drv>
  python3 -I - "$1" <<'PY'
import sys
mark = 'silver-native-fullscreen v1'
win_path = sys.argv[1] + '/cocoa_window.m'
app_path = sys.argv[1] + '/cocoa_app.m'
with open(win_path, encoding='utf-8') as f:
    win = f.read()
with open(app_path, encoding='utf-8') as f:
    app = f.read()
if mark in win and mark in app:
    print('already ' + mark)
    sys.exit(0)
if 'silver-native-fullscreen' in win or 'silver-native-fullscreen' in app or 'silverSpace' in win:
    sys.exit('ERROR: dlls/winemac.drv has another silver-native-fullscreen: run fetch for a new tree')

def once(text, old, new, what):
    if text.count(old) != 1:
        sys.exit('ERROR: dlls/winemac.drv: ' + what + ' is not as this edit expects it')
    return text.replace(old, new)

tag = '  /* ' + mark + ' */'

# --- cocoa_window.m ---
impl = '@implementation WineWindow\n'
head = '''/* Silver Palace (runtime/build-wine.sh), ''' + mark + '''.
 * Lets the game's window go into a full-screen Space even though Windows calls it fixed-size:
 * a titled window or a borderless one over a screen gets NSWindowCollectionBehaviorFullScreenPrimary,
 * and while it is in the Space the Cocoa window is titled and resizable (silverSpace), with the
 * style Wine wants kept in silverWineStyle until it comes back out.
 * WINE_SILVER_NATIVE_FULLSCREEN=0 off, =1 every process; else the game's process only. */
BOOL silver_native_fullscreen_process(void)
{
    static int wanted = -1;

    if (wanted < 0)
    {
        const char* env = getenv("WINE_SILVER_NATIVE_FULLSCREEN");

        if (env && !strcmp(env, "0"))
            wanted = 0;
        else if (env && !strcmp(env, "1"))
            wanted = 1;
        else
        {
            NSString* bundle = [[[NSBundle mainBundle] bundlePath] lastPathComponent];
            NSString* name = [[NSProcessInfo processInfo] processName];
            NSString* exe = @"SilverPalaceClient";

            wanted = (bundle && [bundle rangeOfString:exe options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                     (name && [name rangeOfString:exe options:NSCaseInsensitiveSearch].location != NSNotFound);
        }
    }
    return wanted;
}

@interface WineWindow ()
{
    BOOL silverSpace;               /* ''' + mark + ''': in a Space with the style below put aside */
    NSUInteger silverWineStyle;
}
@end


'''
win = once(win, impl, head + impl, '@implementation WineWindow')

old = '''    - (BOOL) preventResizing
    {
'''
new = '''    /* ''' + mark + ''': may this window go full screen though Windows does not let it resize? */
    - (BOOL) silverFullscreenWanted:(NSUInteger)style
    {
        if (silverSpace) return YES;
        if (!silver_native_fullscreen_process() || (style & NSWindowStyleMaskUtilityWindow)) return NO;
        return (style & NSWindowStyleMaskTitled) || fullscreen;
    }

    /* ''' + mark + ''': AppKit takes a window into a Space and back only if it is titled and
     * resizable. Called as the window starts to go in; silverSpaceEnd puts Wine's style back. */
    - (void) silverSpaceBegin
    {
        const NSUInteger need = NSWindowStyleMaskTitled | NSWindowStyleMaskResizable;
        NSUInteger style = [self styleMask];

        if (silverSpace || (style & need) == need || !silver_native_fullscreen_process()) return;
        silverWineStyle = style & ~NSWindowStyleMaskFullScreen;
        silverSpace = YES;
        [self setStyleMask:style | need];
        if ([[self contentView] acceptsFirstResponder])
            [self makeFirstResponder:[self contentView]];
        [self adjustFeaturesForState];
    }

    - (void) silverSpaceEnd
    {
        NSString* title;

        if (!silverSpace) return;
        silverSpace = NO;
        title = [[[self title] copy] autorelease];
        [self setStyleMask:silverWineStyle & ~NSWindowStyleMaskFullScreen];
        if ([[self contentView] acceptsFirstResponder])
            [self makeFirstResponder:[self contentView]];
        if ([[self title] length] == 0 && [title length] > 0)
            [self setTitle:title];
        [self adjustFullScreenBehavior:[self collectionBehavior]];
        [self adjustFeaturesForState];
    }

    - (BOOL) preventResizing
    {
'''
win = once(win, old, new, 'preventResizing')

old = '''        return ([self styleMask] & NSWindowStyleMaskResizable) && (disabled || !resizable || preventForClipping);
'''
new = '''        if (silverSpace) return NO;''' + tag + '''
''' + old
win = once(win, old, new, 'preventResizing')

old = '''        if (style & NSWindowStyleMaskResizable)
            [[self standardWindowButton:NSWindowZoomButton] setEnabled:!self.disabled];
'''
new = old + '''        else if (([self collectionBehavior] & NSWindowCollectionBehaviorFullScreenPrimary) &&
                 silver_native_fullscreen_process())''' + tag + '''
            [[self standardWindowButton:NSWindowZoomButton] setEnabled:!self.disabled];
'''
win = once(win, old, new, 'adjustFeaturesForState')

old = '''            style & NSWindowStyleMaskResizable && !(style & NSWindowStyleMaskUtilityWindow) && !maximized &&'''
new = '''            (style & NSWindowStyleMaskResizable || [self silverFullscreenWanted:style]) &&''' + tag + '''
            !(style & NSWindowStyleMaskUtilityWindow) && !maximized &&'''
win = once(win, old, new, 'adjustFullScreenBehavior')

old = '''        NSUInteger newStyle = style_mask_for_features(wf) | (currentStyle & ~usedStyles);
'''
new = old + '''
        if (silverSpace)''' + tag + '''
        {
            silverWineStyle = newStyle & ~NSWindowStyleMaskFullScreen;
            newStyle |= NSWindowStyleMaskTitled | NSWindowStyleMaskResizable;
        }
'''
win = once(win, old, new, 'setWindowFeatures')

old = '''            fullscreen = nowFullscreen;
'''
new = old + '''            if (silver_native_fullscreen_process())''' + tag + '''
                [self adjustFullScreenBehavior:[self collectionBehavior]];
'''
win = once(win, old, new, 'updateFullscreen')

old = '''        macdrv_event* event;
        NSUInteger style = self.styleMask;
'''
new = '''        macdrv_event* event;
        NSUInteger style = silverSpace ? silverWineStyle : self.styleMask;''' + tag + '''
'''
win = once(win, old, new, 'postWindowFrameChanged')

old = '''        enteringFullScreen = TRUE;
        nonFullscreenFrame = self.wine_fractionalFrame;
'''
win = once(win, old, old + '        [self silverSpaceBegin];' + tag + '\n', 'windowWillEnterFullScreen')

old = '''    - (void) windowDidExitFullScreen:(NSNotification*)notification
    {
        exitingFullScreen = FALSE;
'''
win = once(win, old, old + '        [self silverSpaceEnd];' + tag + '\n', 'windowDidExitFullScreen')

old = '''        enteringFullScreen = FALSE;
        enteredFullScreenTime = 0;
'''
win = once(win, old, old + '        [self silverSpaceEnd];' + tag + '\n', 'windowDidFailToEnterFullScreen')

# --- cocoa_app.m ---
impl = '@implementation WineApplicationController\n'
app = once(app, impl, 'BOOL silver_native_fullscreen_process(void);' + tag + '\n\n' + impl,
           '@implementation WineApplicationController')

old = '''            [item setKeyEquivalentModifierMask:NSEventModifierFlagCommand |
                                               NSEventModifierFlagOption |
                                               NSEventModifierFlagControl];
'''
new = '''            [item setKeyEquivalentModifierMask:silver_native_fullscreen_process() ?''' + tag + '''
                                               NSEventModifierFlagCommand | NSEventModifierFlagControl :
                                               NSEventModifierFlagCommand |
                                               NSEventModifierFlagOption |
                                               NSEventModifierFlagControl];
'''
app = once(app, old, new, 'the Window menu')

# silver_fullscreen_corners (if this tree has it): a window in a Space is full screen too.
old = '''    if (!front || !front.fullscreen) return FALSE;
'''
new = '''    if (!front || !(front.fullscreen || ([front styleMask] & NSWindowStyleMaskFullScreen))) return FALSE;''' + tag + '''
'''
if app.count(old) == 1:
    app = app.replace(old, new)
else:
    print('note: no silver-fullscreen-corners in this tree, edge inset part skipped')

with open(win_path, 'w', encoding='utf-8') as f:
    f.write(win)
with open(app_path, 'w', encoding='utf-8') as f:
    f.write(app)
print('applied ' + mark)
PY
}

# The official launcher (SilverPalaceLauncherGlobal.exe, a Qt program) keeps a CPU core busy from the
# moment it starts until it is quit, which is while the game loads. Profiled on the Mac with the
# base's WINE_AZUR_STATS (5 s windows): one of its threads makes 1.6 to 1.8 million
# NtQuerySystemInformation(SystemDynamicTimeZoneInformation) calls, 2.2 million NtQuerySystemTime and
# 0.37 million NtQueryPerformanceCounter per window and nothing else, no wait, sleep or message call.
# That is 87,000 turns a second of a loop that makes two local times (Qt asks for the time zone again
# for each one, through the C runtime's _tzset), and the 11 microseconds a turn has are what those
# calls take: a wait written as a loop around the clock. The thread spins like that for 15 to 25
# seconds at a time with single waits of 5 to 15 seconds in between, 65 to 70 seconds of CPU in the
# 125 seconds until the launcher was quit.
# This edit makes ntdll slow such a loop down, in that program only: once a thread has made these
# calls for a second without a break, each one that comes straight after the previous one sleeps
# half a millisecond first (how a loop is told from work, and the limits: the comment the edit
# adds). Only for two minutes from the moment the launcher starts the game's process, though: before
# that the loop is part of what the launcher does to get the game started. Measured on the Mac
# (2026-12-12, 130 s from Play, two runs each): slowing the loop from the launcher's start on cut the
# launcher's CPU time from 74-77 s to 12 s, but the game's process came 6 s later (21 s instead of
# 15 s) and its window 9 s later; an earlier version that found the loop sooner delayed the game
# by 45 s. With the loop left alone until the game's start (the launcher starts SilverPalaceClient.exe,
# which starts the engine's program) the game's process and window come as soon as before, and the
# launcher uses 15 to 18 s of CPU in those 130 s instead of 74 to 77. The game's process is never touched. WINE_SILVER_TZPOLL=0 turns it off. A tree that has an
# earlier version of the edit gets it replaced. Test tool: runtime/test/sp-tzspin.c.
silver_tzpoll() { # <dlls/ntdll/unix>
  python3 -I - "$1" <<'PY'
import re
import sys
path = sys.argv[1] + '/system.c'
path2 = sys.argv[1] + '/process.c'
mark = 'silver-tzpoll v3'
with open(path, encoding='utf-8') as f:
    s = f.read()
with open(path2, encoding='utf-8') as f:
    p = f.read()
# process.c: NtCreateUserProcess tells the block in system.c which program this process started.
decl_at = 'WINE_DEFAULT_DEBUG_CHANNEL(process);\n'
decl = 'extern void silver_tzpoll_child( const UNICODE_STRING *image );\n'
child_at = '    TRACE( "%s pid %04x tid %04x handles %p/%p\\n", debugstr_us(&path),\n'
child = '    silver_tzpoll_child( &path );\n'
if mark in s and p.count(decl) == 1 and p.count(child) == 1:
    print('already ' + mark)
    sys.exit(0)
if 'silver_tzpoll' in p:
    if p.count(decl) != 1 or p.count(child) != 1:
        sys.exit('ERROR: dlls/ntdll/unix/process.c has a silver-tzpoll this edit cannot replace: run fetch for a new tree')
    p = p.replace(decl, '').replace(child, '')
if 'silver_tzpoll' in p or p.count(decl_at) != 1 or p.count(child_at) != 1:
    sys.exit('ERROR: dlls/ntdll/unix/process.c: NtCreateUserProcess is not as this edit expects it')
anchor = 'static void get_timezone_info( RTL_DYNAMIC_TIME_ZONE_INFORMATION *tzi )\n{\n'
hook = '        silver_tzpoll();\n'
call = re.compile(r'(    case SystemDynamicTimeZoneInformation:[^\n]*\n    \{\n'
                  r'        RTL_DYNAMIC_TIME_ZONE_INFORMATION tz;\n\n)(        get_timezone_info\( &tz \);\n)')
# An earlier version of this edit (a tree that was built with it) is taken out first.
old = re.compile(r'/\* Silver Palace \(runtime/build-wine\.sh in silver-palace-launcher\), silver-tzpoll v\d+\.\n.*?(?='
                 + re.escape(anchor) + ')', re.S)
was = ''
if 'silver-tzpoll' in s or 'silver_tzpoll' in s:
    found = old.search(s)
    if not found or s.count(hook) != 1:
        sys.exit('ERROR: dlls/ntdll/unix/system.c has a silver-tzpoll this edit cannot replace: run fetch for a new tree')
    was = re.search(r'silver-tzpoll v\d+', found.group(0)).group(0)
    s = (s[:found.start()] + s[found.end():]).replace(hook, '')
    if 'silver-tzpoll' in s or 'silver_tzpoll' in s:
        sys.exit('ERROR: dlls/ntdll/unix/system.c: parts of %s are left: run fetch for a new tree' % was)
if s.count(anchor) != 1 or len(call.findall(s)) != 1:
    sys.exit('ERROR: dlls/ntdll/unix/system.c: get_timezone_info or its call for '
             'SystemDynamicTimeZoneInformation is not where this edit expects it')
block = '/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + r'''.
 * The official launcher (SilverPalaceLauncherGlobal.exe, a Qt program) has a thread that waits by
 * reading the clock in a loop and nothing else: Qt asks for the time zone again for every local
 * time it makes, so the loop makes about 350,000 of these calls a second, 2 to 4 microseconds
 * apart. It does that for 15 to 25 seconds at a time, again and again from the moment the
 * launcher starts, and keeps a CPU core busy while the game loads next to it.
 * A thread of that program is taken to be in such a loop once it has made SILVER_TZPOLL_CALLS of
 * these calls in each of SILVER_TZPOLL_WINDOWS windows of SILVER_TZPOLL_WINDOW_NS in a row, that
 * is for a second without a break. From then on, of calls that each come within
 * SILVER_TZPOLL_BACK_NS of the one before, the SILVER_TZPOLL_RUNth in a row and every one after it sleeps
 * SILVER_TZPOLL_SLEEP_US first. The loop then makes fewer than 2,000 of these calls a second and
 * notices what it waits for a few milliseconds late at most.
 * All of that only within SILVER_TZPOLL_GAME_NS of the moment this process started the game's
 * process (NtCreateUserProcess tells silver_tzpoll_child): slowing the loop before that made the
 * launcher start the game seconds later, so until then the loop is left alone.
 * Never delayed: other programs; a thread in its first second of such calls, so a job that is
 * done sooner; a call that comes SILVER_TZPOLL_BACK_NS or more after the one before, so calls
 * with other work in between.
 * The thread is out of the loop when it makes no call for SILVER_TZPOLL_AWAY_NS or no call had to
 * sleep for SILVER_TZPOLL_IDLE_NS, and has to be found again. In case such calls are a long job
 * after all and not waiting: one stretch of calls gets SILVER_TZPOLL_BUDGET_NS of sleep at most,
 * then it runs untouched until the thread has paused for SILVER_TZPOLL_REST_NS.
 * WINE_SILVER_TZPOLL=0 turns all of this off. */
#ifdef __APPLE__
#include <sys/event.h>
#endif

#define SILVER_TZPOLL_WINDOW_NS 100000000ull    /* counting window */
#define SILVER_TZPOLL_CALLS     5000            /* calls that make a window a busy one */
#define SILVER_TZPOLL_WINDOWS   10              /* busy windows in a row that put the thread in the loop */
#define SILVER_TZPOLL_AWAY_NS   50000000ull     /* no call for this long ends the loop and the count */
#define SILVER_TZPOLL_IDLE_NS   200000000ull    /* no call that had to sleep for this long ends the loop */
#define SILVER_TZPOLL_BACK_NS   20000ull        /* a call this soon after the last one came straight back */
#define SILVER_TZPOLL_RUN       16              /* calls straight back in a row before any is delayed */
#define SILVER_TZPOLL_SLEEP_US  500
#define SILVER_TZPOLL_BUDGET_NS 60000000000ull  /* most sleep for one stretch of calls */
#define SILVER_TZPOLL_REST_NS   1000000000ull   /* a pause this long starts a new stretch */
#define SILVER_TZPOLL_GAME_NS   120000000000ull /* how long after the game's start loops are slowed */

struct silver_tzpoll
{
    ULONGLONG    last;    /* when the thread's last call left silver_tzpoll(), 0: none yet */
    ULONGLONG    window;  /* start of the counting window */
    ULONGLONG    active;  /* when the loop was found or a call last slept */
    ULONGLONG    slept;   /* sleep handed out in this stretch */
    unsigned int calls;   /* calls in the counting window */
    unsigned int windows; /* busy windows in a row */
    unsigned int run;     /* calls in a row that came straight back, up to SILVER_TZPOLL_RUN */
    BOOL         busy;    /* in the loop */
};

static __thread struct silver_tzpoll silver_tzpoll_state;
static ULONGLONG silver_tzpoll_game;  /* when this process last started the game's process, 0: never */

static ULONGLONG silver_tzpoll_now(void)
{
    struct timespec ts;

    clock_gettime( CLOCK_MONOTONIC, &ts );
    return ts.tv_sec * 1000000000ull + ts.tv_nsec;
}

static void silver_tzpoll_sleep(void)
{
#ifdef __APPLE__
    /* macOS delays the ordinary timed waits (usleep, nanosleep) of an app none of whose windows can
     * be seen by tens of milliseconds, and the launcher is hidden while it starts the game; a
     * kevent timer marked critical is not delayed. A signal can end the wait early. */
    struct kevent64_s ev;
    int kq = kqueue(), n, err;

    if (kq >= 0)
    {
        EV_SET64( &ev, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_CRITICAL | NOTE_NSECONDS,
                  SILVER_TZPOLL_SLEEP_US * 1000, 0, 0, 0 );
        n = kevent64( kq, &ev, 1, &ev, 1, 0, NULL );
        err = errno;
        close( kq );
        if ((n == 1 && !(ev.flags & EV_ERROR)) || (n < 0 && err == EINTR)) return;
    }
#endif
    usleep( SILVER_TZPOLL_SLEEP_US );
}

static BOOL silver_tzpoll_wanted(void)
{
    static const char exe[] = "silverpalacelauncherglobal.exe";
    static int wanted = -1;

    if (wanted < 0)
    {
        RTL_USER_PROCESS_PARAMETERS *params = NtCurrentTeb()->Peb->ProcessParameters;
        const char *env = getenv( "WINE_SILVER_TZPOLL" );
        const WCHAR *name;
        unsigned int i, len;
        BOOL match;

        if (!params || !params->ImagePathName.Buffer) return FALSE;
        name = params->ImagePathName.Buffer;
        i = len = params->ImagePathName.Length / sizeof(WCHAR);
        while (i && name[i - 1] != '\\' && name[i - 1] != '/') i--;
        name += i;
        len -= i;
        match = (len == sizeof(exe) - 1) && !(env && !strcmp( env, "0" ));
        for (i = 0; match && i < len; i++)
            match = ((name[i] >= 'A' && name[i] <= 'Z') ? name[i] + 'a' - 'A' : name[i]) == exe[i];
        wanted = match;
    }
    return wanted;
}

/* NtCreateUserProcess: this process has started the program <image> (an NT path). */
extern void silver_tzpoll_child( const UNICODE_STRING *image );
void silver_tzpoll_child( const UNICODE_STRING *image )
{
    static const char game[] = "silverpalaceclient";  /* SilverPalaceClient.exe, SilverPalaceClient-Win64-Shipping.exe */
    const WCHAR *name = image->Buffer;
    unsigned int i, len;

    if (!name || !silver_tzpoll_wanted()) return;
    i = len = image->Length / sizeof(WCHAR);
    while (i && name[i - 1] != '\\' && name[i - 1] != '/') i--;
    name += i;
    len -= i;
    if (len < sizeof(game) - 1) return;
    for (i = 0; i < sizeof(game) - 1; i++)
        if (((name[i] >= 'A' && name[i] <= 'Z') ? name[i] + 'a' - 'A' : name[i]) != game[i]) return;
    silver_tzpoll_game = silver_tzpoll_now();
}

static void silver_tzpoll(void)
{
    static BOOL said;
    struct silver_tzpoll *state;
    ULONGLONG now, gap, game = silver_tzpoll_game;

    if (!game || !silver_tzpoll_wanted()) return;
    now = silver_tzpoll_now();
    if (now - game > SILVER_TZPOLL_GAME_NS) return;
    state = &silver_tzpoll_state;

    gap = now - state->last;
    if (gap > SILVER_TZPOLL_REST_NS) state->slept = 0;
    if (gap >= SILVER_TZPOLL_BACK_NS) state->run = 0;
    else if (state->run < SILVER_TZPOLL_RUN) state->run++;
    if (gap > SILVER_TZPOLL_AWAY_NS || (state->busy && now - state->active > SILVER_TZPOLL_IDLE_NS))
    {
        state->busy = FALSE;
        state->window = now;
        state->calls = state->windows = 0;
    }

    if (!state->busy)
    {
        if (now - state->window >= SILVER_TZPOLL_WINDOW_NS)
        {
            state->windows = state->calls >= SILVER_TZPOLL_CALLS ? state->windows + 1 : 0;
            state->window = now;
            state->calls = 0;
            if (state->windows >= SILVER_TZPOLL_WINDOWS)
            {
                state->busy = TRUE;
                state->active = now;
                if (!said)  /* one line in the launcher's log, whatever WINEDEBUG says */
                {
                    said = TRUE;
                    MESSAGE( "silver-tzpoll: the game is started and thread %04x of the official launcher reads the clock in a busy loop; "
                             "such a loop now sleeps %u us between reads (WINE_SILVER_TZPOLL=0 turns this off)\n",
                             (unsigned int)GetCurrentThreadId(), SILVER_TZPOLL_SLEEP_US );
                }
            }
        }
        state->calls++;
    }

    if (state->busy && state->run >= SILVER_TZPOLL_RUN && state->slept < SILVER_TZPOLL_BUDGET_NS)
    {
        silver_tzpoll_sleep();
        state->last = state->active = silver_tzpoll_now();
        state->slept += state->last - now;
        return;
    }
    state->last = now;
}

'''
s = call.sub(lambda m: m.group(1) + hook + m.group(2), s, count=1)
s = s.replace(anchor, block + anchor)
p = p.replace(decl_at, decl_at + decl).replace(child_at, child + child_at)
with open(path, 'w', encoding='utf-8') as f:
    f.write(s)
with open(path2, 'w', encoding='utf-8') as f:
    f.write(p)
print(('replaced %s with ' % was if was else 'applied ') + mark)
PY
}

# Unreal's render thread waits for the RHI thread in a loop around SwitchToThread/Sleep(0). On DXMT at the
# title screen that was 2.1 million NtYieldExecution calls a second, about 17,700 per frame, and 89% of a
# core (Mac, 2026-12-19, sp15t run P). sched_yield comes straight back when nothing else wants the core,
# so the loop just burns it. Now a thread that has yielded without a break for WINE_SILVER_YIELD_SPIN_US
# (default 500) sleeps WINE_SILVER_YIELD_SLEEP_US (default 50, 0 = off) per call from then on, until it
# does anything else for a moment. Waits shorter than the spin time are never touched.
# Mac, 2026-12-19/20 (DXMT, with silver_dxmt_getdata): title 240% -> 165% CPU, render thread 90% -> 19% of a
# core, 120 FPS either way; one blind fight round each felt the same to the owner. No change on D3DMetal.
silver_yield() { # <dlls/ntdll/unix>
  python3 -I - "$1" <<'PY'
import sys
path = sys.argv[1] + '/sync.c'
mark = 'silver-yield v1'
with open(path, encoding='utf-8') as f:
    s = f.read()
if mark in s:
    print('already ' + mark)
    sys.exit(0)
if 'silver-yield' in s or 'silver_yield' in s:
    sys.exit('ERROR: dlls/ntdll/unix/sync.c has another version of silver-yield: run fetch for a new tree')
head = '''/******************************************************************
 *		NtYieldExecution (NTDLL.@)
 */
NTSTATUS WINAPI NtYieldExecution(void)
{
'''
if s.count(head) != 1:
    sys.exit('ERROR: dlls/ntdll/unix/sync.c: NtYieldExecution is not where this edit expects it')
block = '/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + r'''.
 * A thread that calls NtYieldExecution (SwitchToThread, Sleep(0)) in a tight loop is waiting for
 * another thread, and sched_yield() comes straight back when no other thread wants the core, so
 * the loop keeps a core busy. The clock is read on every SILVER_YIELD_BATCH-th call: when a batch
 * took less than SILVER_YIELD_BATCH_NS the thread did nothing but yield. Once that has gone on for
 * the spin time, every call sleeps the sleep time instead of yielding, until one comes more than
 * SILVER_YIELD_GAP_NS after the last sleep ended (the thread did other work), which starts the
 * count again. WINE_SILVER_YIELD_SPIN_US (default 500, at most 100000) and
 * WINE_SILVER_YIELD_SLEEP_US (default 50, at most 1000, 0 = off). */
#define SILVER_YIELD_BATCH    64
#define SILVER_YIELD_BATCH_NS 200000ull
#define SILVER_YIELD_GAP_NS   30000ull

struct silver_yield
{
    ULONGLONG    last;   /* when the last batch ended or the last sleep ended */
    ULONGLONG    start;  /* when the run of tight batches began */
    unsigned int calls;
    BOOL         slow;   /* sleeping instead of yielding */
};

static __thread struct silver_yield silver_yield_state;

static ULONGLONG silver_yield_now(void)
{
    struct timespec ts;

    clock_gettime( CLOCK_MONOTONIC, &ts );
    return ts.tv_sec * 1000000000ull + ts.tv_nsec;
}

static unsigned int silver_yield_setting( const char *name, unsigned int value, unsigned int max )
{
    const char *env = getenv( name );

    if (env && *env >= '0' && *env <= '9') value = atoi( env );
    return value > max ? max : value;
}

/* TRUE: slept, the caller does not yield */
static BOOL silver_yield(void)
{
    static int sleep_us = -1;
    static ULONGLONG spin_ns;
    struct silver_yield *st = &silver_yield_state;
    ULONGLONG now;

    if (sleep_us < 0)
    {
        spin_ns = silver_yield_setting( "WINE_SILVER_YIELD_SPIN_US", 500, 100000 ) * 1000ull;
        sleep_us = silver_yield_setting( "WINE_SILVER_YIELD_SLEEP_US", 50, 1000 );
    }
    if (!sleep_us) return FALSE;
    if (!st->slow)
    {
        if (++st->calls % SILVER_YIELD_BATCH) return FALSE;
        now = silver_yield_now();
        if (now - st->last > SILVER_YIELD_BATCH_NS) st->start = now;
        else if (now - st->start >= spin_ns) st->slow = TRUE;
        st->last = now;
        if (!st->slow) return FALSE;
    }
    else
    {
        now = silver_yield_now();
        if (now - st->last > SILVER_YIELD_GAP_NS)
        {
            st->slow = FALSE;
            st->calls = 0;
            st->start = st->last = now;
            return FALSE;
        }
    }
    usleep( sleep_us );
    st->last = silver_yield_now();
    return TRUE;
}

'''
hook = '    if (silver_yield()) return STATUS_SUCCESS;  /* ' + mark + ' */\n'
s = s.replace(head, block + head + hook)
with open(path, 'w', encoding='utf-8') as f:
    f.write(s)
print('applied ' + mark)
PY
}

# Silver Palace on DXMT's Direct3D 11 stopped at start, every time, with an integer division of 0 by
# 0 in the game's own code. Found on the Mac (2026-12-12) with a DXMT build that logs its calls: right
# after its device exists the game measures the GPU's clock, several rounds of End(TIMESTAMP),
# End(EVENT), Flush, then GetData(EVENT) until that says the GPU is done, then GetData(TIMESTAMP)
# once. In Direct3D 11 the timestamp has to be there by then, it was issued before the event. In DXMT
# the event comes from the GPU itself, but a timestamp's value is handed over later, by the thread
# that cleans up after a finished command buffer, so the one read came back S_FALSE in every round
# and the game divided by its count of good rounds. This edit gives End(TIMESTAMP) an event of its
# own behind the sample; when that has been signalled and the value is not there yet, GetData waits
# for the clean-up of the command buffer the sample went into, which is then a matter of
# microseconds, instead of answering S_FALSE. Runs on the DXMT source after the base's own patches.
silver_dxmt_timestamp() { # <DXMT source directory>
  python3 -I - "$1" <<'PY'
import sys
root = sys.argv[1]
mark = 'silver-dxmt-timestamp v1'
paths = [root + '/src/d3d11/d3d11_query.hpp', root + '/src/d3d11/d3d11_context_imm.cpp']
texts = []
for path in paths:
    with open(path, encoding='utf-8') as f:
        texts.append(f.read())
if all(mark in t for t in texts):
    print('already ' + mark)
    sys.exit(0)
if any('silver' in t for t in texts):
    sys.exit('ERROR: the DXMT source has parts of another silver edit: build DXMT from a new clone')
edits = [
    # the query remembers where its sample went
    (0, '''class MTLD3D11TimestampQuery : public ID3D11Query1 {
public:
''', '', '''  /* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ''' + mark + '''.
   * End() on the immediate context notes the event it puts behind the sample and the command
   * chunk both went into; GetData() uses them (d3d11_context_imm.cpp). 0: none. */
  uint64_t silver_event_id = 0;
  uint64_t silver_chunk_id = 0;
'''),
    # End(TIMESTAMP): an event of its own right behind the sample
    (1, '''          enc.sampleTimestamp(std::move(query));
        });
''', '''        promote_flush = true;
''', '''        {
          /* ''' + mark + ''': see GetData() */
          auto silver_query = static_cast<MTLD3D11TimestampQuery *>(pAsync);
          auto silver_event_id = cmd_queue.GetNextEventSeqId();
          silver_query->silver_event_id = silver_event_id;
          silver_query->silver_chunk_id = cmd_queue.CurrentSeqId();
          EmitOP([silver_event_id](ArgumentEncodingContext &enc) mutable {
            enc.signalEvent(silver_event_id);
          });
          ctx_state.has_dirty_op_since_last_event = false;
        }
'''),
    # GetData(TIMESTAMP): the GPU is past the sample, only the hand-over of its value is missing
    (1, '''      hr = static_cast<MTLD3D11TimestampQuery *>(pAsync)->GetData(data_ptr);
''', '', '''      /* ''' + mark + ''': the value is handed over by the thread that cleans up after a finished
       * command buffer, later than the GPU signals the events in it. A program that has seen a
       * later event finished may take the timestamp for finished too (Direct3D 11 answers in
       * order), so once the event behind the sample is signalled, wait for that clean-up instead
       * of answering S_FALSE. The chunk is on its way then, so the wait is short and ends. */
      if (hr == S_FALSE) {
        auto silver_query = static_cast<MTLD3D11TimestampQuery *>(pAsync);
        if (silver_query->silver_event_id && cmd_queue.SignaledEventSeqId() >= silver_query->silver_event_id) {
          cmd_queue.WaitCPUFence(silver_query->silver_chunk_id);
          hr = silver_query->GetData(data_ptr);
        }
      }
'''),
]
# each edit: (file, the lines before the new text, the lines after it, the new text)
for index, before, after, text in edits:
    if texts[index].count(before + after) != 1:
        sys.exit('ERROR: %s is not as this edit expects it (%s)' % (paths[index], before.splitlines()[0].strip()))
for index, before, after, text in edits:
    texts[index] = texts[index].replace(before + after, before + text + after)
for path, text in zip(paths, texts):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
print('applied ' + mark)
PY
}

# Silver Palace on DXMT used about 1.6 cores more than on D3DMetal at the title screen (Mac,
# 2026-12-14): one game thread asked DXMT about 5.6 million times a second whether an EVENT query
# was done, the way Unreal waits for a query (GetData in a loop with a clock check, no sleep),
# and DXMT answers "not yet" at once. In game the same loop runs on EVENT (2.6 M/s) and OCCLUSION
# (0.87 M/s) queries. A test build that slept 200 us on every repeated poll cut the title from 251%
# to 111% CPU but played rougher in game (fixed sleeps add up). So v3 does not sleep: a thread that
# has polled the same not-ready query WINE_SILVER_DXMT_POLL_SPIN times in a row (default 1024, well
# under a millisecond) waits on DXMT's own Metal shared event instead, and wakes the moment the GPU
# signals: for an EVENT query the event it was issued with, for the others the next event (every
# command chunk signals one). Each wait ends after WINE_SILVER_DXMT_POLL_WAIT_MS at the latest
# (default 1, 0 = off, at most 4).
# Mac, 2026-12-19: title 325% -> 240% CPU (RHI thread 94% -> 12% of a core), 120 FPS and no frame over
# 20 ms either way; with silver_yield 165%.
silver_dxmt_getdata() { # <DXMT source directory>
  python3 -I - "$1" <<'PY'
import sys
root = sys.argv[1]
mark = 'silver-dxmt-getdata v3'
paths = [root + '/src/d3d11/d3d11_query.hpp', root + '/src/d3d11/d3d11_context_imm.cpp']
texts = []
for path in paths:
    with open(path, encoding='utf-8') as f:
        texts.append(f.read())
if all(mark in t for t in texts):
    print('already ' + mark)
    sys.exit(0)
if any('silver-dxmt-getdata' in t or 'silver-getdata' in t for t in texts):
    sys.exit('ERROR: the DXMT source has another version of this edit or the test build of it: build DXMT from a new clone')
edits = [
    # an EVENT query tells which event value it waits for
    (0, '''  virtual EventState CheckEventState(uint64_t coherent_seq_id) = 0;
''', '''  virtual uint64_t SilverSignalAt() = 0; /* ''' + mark + ''' */
''', 'after'),
    (0, '''  EventState CheckEventState(uint64_t coherent_seq_id) override {
''', '''  uint64_t SilverSignalAt() override { return should_be_signaled_at; } /* ''' + mark + ''' */

''', 'before'),
    # the wait, at the top of namespace dxmt
    (1, '''namespace dxmt {
''', '''
/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ''' + mark + '''.
 * A thread that has asked about the same query SilverPollSetting(spin) times in a row and got
 * "not yet" every time is spinning on it. From then on each such answer first waits on the command
 * queue's Metal shared event: for the value an EVENT query was issued with, or for the next value
 * (every command chunk signals one when the GPU is done with it). The wait ends when the GPU
 * signals, or after SilverPollSetting(wait) ms. After a signal the count starts again, so the
 * thread polls freely while the result is handed over. */
static uint64_t SilverPollSetting(bool spin) {
  static const struct Settings {
    uint64_t spin = 1024, wait_ms = 1;
    static bool read(const char *name, uint64_t &value) {
      char text[16];
      DWORD n = GetEnvironmentVariableA(name, text, sizeof(text));
      if (!n || n >= sizeof(text))
        return false;
      value = 0;
      for (DWORD i = 0; i < n && text[i] >= '0' && text[i] <= '9'; i++)
        value = value * 10 + (text[i] - '0');
      return true;
    }
    Settings() {
      read("WINE_SILVER_DXMT_POLL_SPIN", spin);
      read("WINE_SILVER_DXMT_POLL_WAIT_MS", wait_ms);
      if (spin < 1)
        spin = 1;
      if (wait_ms > 4)
        wait_ms = 4;
      WARN("silver-dxmt-getdata: after ", spin, " polls in a row of a query that is not ready, each waits for the GPU's next signal, at most ",
           wait_ms, " ms (WINE_SILVER_DXMT_POLL_SPIN, WINE_SILVER_DXMT_POLL_WAIT_MS, 0 = off)");
    }
  } settings;
  return spin ? settings.spin : settings.wait_ms;
}

static void SilverPollDone(CommandQueue &queue, ID3D11Asynchronous *query, bool not_ready, uint64_t signal_at) {
  static thread_local ID3D11Asynchronous *previous;
  static thread_local uint64_t run;
  if (!not_ready || previous != query) {
    previous = not_ready ? query : nullptr;
    run = 0;
    return;
  }
  if (++run < SilverPollSetting(true) || !SilverPollSetting(false))
    return;
  uint64_t signaled = queue.SignaledEventSeqId();
  uint64_t target = signal_at > signaled ? signal_at : signaled + 1;
  queue.event.waitUntilSignaledValue(target, SilverPollSetting(false));
  if (queue.SignaledEventSeqId() >= target)
    run = 0;
}
''', 'after'),
    # every answer of a known query type goes through it
    (1, '''      cmd_queue.CurrentFrameStatistics().event_stall++;
      Flush();
    }
    return hr;
  }
''', '''      cmd_queue.CurrentFrameStatistics().event_stall++;
      Flush();
    }
    SilverPollDone(cmd_queue, pAsync, hr == S_FALSE, /* ''' + mark + ''' */
                   hr == S_FALSE && desc.Query == D3D11_QUERY_EVENT
                       ? static_cast<MTLD3D11EventQuery *>(pAsync)->SilverSignalAt() : 0);
    return hr;
  }
''', 'replace'),
]
for index, old, new, how in edits:
    if texts[index].count(old) != 1:
        sys.exit('ERROR: %s is not as this edit expects it (%s)' % (paths[index], old.splitlines()[0].strip()))
for index, old, new, how in edits:
    texts[index] = texts[index].replace(old, old + new if how == 'after' else new + old if how == 'before' else new)
for path, text in zip(paths, texts):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
print('applied ' + mark)
PY
}

# DXMT tells a program how much graphics memory there is from Metal's recommendedMaxWorkingSetSize:
# half of it as the adapter's video memory, all of it as the budget of the local and of the
# non-local segment (so a program that adds them up sees more memory than the Mac has). On a Mac
# with unified memory one value, worked out once from the RAM size, is now reported as both the
# adapter's video memory and the local budget, and the non-local segment is empty.
silver_dxmt_vram() { # <DXMT source directory>
  python3 -I - "$1" <<'PY'
import sys
path = sys.argv[1] + '/src/dxgi/dxgi_adapter.cpp'
mark = 'silver-dxmt-vram v1'
with open(path, encoding='utf-8') as f:
    s = f.read()
if mark in s:
    print('already ' + mark)
    sys.exit(0)
if 'silver' in s:
    sys.exit('ERROR: the DXMT source has parts of another silver edit: build DXMT from a new clone')
edits = [
    # the value, worked out at the first question
    ('''class MTLDXGIAdapter : public MTLDXGIObject<IMTLDXGIAdapter> {
''', '''/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ''' + mark + '''.
 * The graphics memory reported on a Mac with unified memory, as the adapter's video memory and
 * as the budget of the local segment alike: a share of the RAM (45% up to 16 GB, 50% up to 24 GB,
 * 60% above), at most what Metal recommends. Worked out once; the log has one line with it. */
static uint64_t SilverUnifiedMemoryCap(WMT::Device device) {
  static const uint64_t cap = [&]() -> uint64_t {
    const uint64_t gib = 1ull << 30;
    uint64_t recommended = device.recommendedMaxWorkingSetSize();
    MEMORYSTATUSEX status = {};
    status.dwLength = sizeof(status);
    uint64_t ram = GlobalMemoryStatusEx(&status) ? status.ullTotalPhys : 0;
    uint64_t value = ram / 100 * (ram <= 16 * gib ? 45 : ram <= 24 * gib ? 50 : 60);
    if (!value || value > recommended)
      value = recommended;
    WARN("silver-dxmt-vram: unified memory, RAM ", ram >> 20, " MB, Metal recommends ",
         recommended >> 20, " MB: video memory and local budget ", value >> 20,
         " MB, non-local budget 0");
    return value;
  }();
  return cap;
}

''', ''),
    # the adapter's video memory
    ('''      pDesc->DedicatedVideoMemory = device_.recommendedMaxWorkingSetSize() / 2; // FIXME: use a more appropriate value
''', '''      pDesc->DedicatedVideoMemory = SilverUnifiedMemoryCap(device_); /* ''' + mark + ''' */
''', None),
    # the budgets: the same value for the local segment, nothing in the non-local one
    ('''    // we don't actually care about MemorySegmentGroup
    pVideoMemoryInfo->Budget = device_.recommendedMaxWorkingSetSize();
    pVideoMemoryInfo->CurrentUsage = device_.currentAllocatedSize();
''', '''    if (device_.hasUnifiedMemory()) {
      /* ''' + mark + ''': unified memory has no second pool, and a program that adds the two
       * budgets up must not get more than the Mac has */
      bool local = MemorySegmentGroup == DXGI_MEMORY_SEGMENT_GROUP_LOCAL;
      pVideoMemoryInfo->Budget = local ? SilverUnifiedMemoryCap(device_) : 0;
      pVideoMemoryInfo->CurrentUsage = local ? device_.currentAllocatedSize() : 0;
    } else {
      pVideoMemoryInfo->Budget = device_.recommendedMaxWorkingSetSize();
      pVideoMemoryInfo->CurrentUsage = device_.currentAllocatedSize();
    }
''', None),
]
# each edit: (the lines in the source, the new text, None to replace the lines or '' to go before them)
for old, new, keep in edits:
    if s.count(old) != 1:
        sys.exit('ERROR: %s is not as this edit expects it (%s)' % (path, old.splitlines()[0].strip()))
for old, new, keep in edits:
    s = s.replace(old, new if keep is None else new + old)
with open(path, 'w', encoding='utf-8') as f:
    f.write(s)
print('applied ' + mark)
PY
}

# When Wine ends a thread from outside (the launcher's force quit runs wineserver -k, and
# TerminateThread/TerminateProcess do the same), the thread leaves through pthread_exit, and macOS
# then empties the thread's autorelease pools. DXMT's encode thread does its work inside such a
# pool, and Metal's command encoders come out of the command buffer autoreleased: one that was still
# open (between its creation and endEncoding) is freed right there, and Metal stops the whole
# process with "Command encoder released without endEncoding" (SIGTRAP, a macOS crash report, seen
# 3 times on the owner's Mac, x86_64 and arm64 alike, always at a force quit). This edit has
# winemetal keep its own reference to every encoder it hands out and drop it right after
# endEncoding, so in normal use nothing changes (the pool still frees the encoder), and an encoder
# that was still open when its thread is ended is left alone instead of freed (the process is going
# away anyway).
silver_dxmt_encoder_hold() { # <DXMT source directory>
  python3 -I - "$1" <<'PY'
import sys
path = sys.argv[1] + '/src/winemetal/unix/winemetal_unix.c'
mark = 'silver-dxmt-encoder-hold v1'
with open(path, encoding='utf-8') as f:
    s = f.read()
if mark in s:
    print('already ' + mark)
    sys.exit(0)
if 'silver' in s.lower():
    sys.exit('ERROR: winemetal_unix.c has parts of another silver edit: build DXMT from a new clone')
hold = '  SilverHoldEncoder(params->ret); /* ' + mark + ' */\n'
edits = [
    # the helper, in front of the first function that makes an encoder
    ('''static NTSTATUS
_MTLCommandBuffer_blitCommandEncoder(void *obj) {
''', '''/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ''' + mark + '''.
 * Every encoder handed out gets one more reference, dropped right after endEncoding. An encoder
 * that is still open when Wine ends its thread from outside (pthread_exit empties the thread's
 * autorelease pools) is then not freed, which Metal answers with "Command encoder released
 * without endEncoding" and a stop of the whole process. */
static inline void
SilverHoldEncoder(obj_handle_t encoder) {
  if (encoder)
    [(id)encoder retain];
}

''', 'before'),
    ('''  params->ret = (obj_handle_t)[(id<MTLCommandBuffer>)params->handle blitCommandEncoder];
''', hold, 'after'),
    ('''      computeCommandEncoderWithDispatchType:params->arg ? MTLDispatchTypeConcurrent : MTLDispatchTypeSerial];
''', hold, 'after'),
    ('''  params->ret = (obj_handle_t)[(id<MTLCommandBuffer>)params->handle renderCommandEncoderWithDescriptor:descriptor];
''', hold, 'after'),
    ('''  params->ret = (obj_handle_t)[cmdbuf blitCommandEncoderWithDescriptor:blit_desc];
''', hold, 'after'),
    ('''  [(id<MTLCommandEncoder>)params->handle endEncoding];
''', '''  [(id<MTLCommandEncoder>)params->handle release]; /* ''' + mark + ''' */
''', 'after'),
]
for old, new, how in edits:
    if s.count(old) != 1:
        sys.exit('ERROR: %s is not as this edit expects it (%s)' % (path, old.splitlines()[-1].strip()))
for old, new, how in edits:
    s = s.replace(old, old + new if how == 'after' else new + old)
# every place that makes an encoder must hold it, or endEncoding would drop a reference it never had
makers = s.count('CommandEncoder]') + s.count('EncoderWithDescriptor:') + s.count('EncoderWithDispatchType:')
holds = s.count(hold)
if makers != holds:
    sys.exit('ERROR: %s makes %d encoders but this edit holds %d' % (path, makers, holds))
with open(path, 'w', encoding='utf-8') as f:
    f.write(s)
print('applied ' + mark)
PY
}

# misc/0010 turns the tpshell workaround on for Endfield.exe only. Here it is for Silver Palace's
# client executables instead, and only when the environment has WINE_SILVER_TPSHELL=1.
# A tree retargeted by sp1 (on unless WINE_SILVER_TPSHELL=0) is upgraded in place.
silver_tpshell_retarget() { # <dlls/kernel32/module.c>
  python3 -I - "$1" <<'PY'
import re
import sys
path = sys.argv[1]
s = open(path, encoding='utf-8').read()
if 'silver-tpshell v2' in s:
    print('already silver tpshell retarget (v2)')
    sys.exit(0)
helper = (
    '/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher) silver-tpshell v2: the tpshell\n'
    ' * workaround below is for its client executables, which ship Tencent ACE. It is off unless the\n'
    ' * environment has WINE_SILVER_TPSHELL=1. */\n'
    'static BOOL silver_tpshell_wanted( const WCHAR *name )\n'
    '{\n'
    '    WCHAR value[2];\n'
    '\n'
    '    if (wcsicmp( name, L"SilverPalaceClient-Win64-Shipping.exe" ) && wcsicmp( name, L"SilverPalaceClient.exe" ))\n'
    '        return FALSE;\n'
    "    return GetEnvironmentVariableW( L\"WINE_SILVER_TPSHELL\", value, 2 ) == 1 && value[0] == '1';\n"
    '}\n')
if 'silver_tpshell_wanted' in s:   # the sp1 helper: replace it
    new, n = re.subn(r'/\* Silver Palace \(runtime/build-wine\.sh in silver-palace-launcher\): the tpshell.*?\n}\n',
                     lambda m: helper, s, count=1, flags=re.S)
    if n != 1:
        sys.exit('ERROR: dlls/kernel32/module.c: the sp1 tpshell helper is not where expected')
    open(path, 'w', encoding='utf-8').write(new)
    print('updated silver tpshell retarget (sp1 -> v2)')
    sys.exit(0)
gate = '        ret = (!wcsicmp(name, L"Endfield.exe"));\n'
anchor = 'static BOOL needs_int3_hack(void)\n'
if s.count(gate) != 1 or s.count(anchor) != 1:
    sys.exit('ERROR: dlls/kernel32/module.c: the tpshell gate of misc/0010 is not where expected')
s = s.replace(gate, '        ret = silver_tpshell_wanted( name );\n').replace(anchor, helper + '\n' + anchor)
open(path, 'w', encoding='utf-8').write(s)
print('applied silver tpshell retarget (v2)')
PY
}

# An external Mac disk is mounted under /Volumes, which Wine shows as Z:\Volumes\<disk>. For a path on
# it, GetVolumePathNameW stops at the mount folder (Wine reports Unix mount points as
# IO_REPARSE_TAG_MOUNT_POINT), but GetVolumeInformationW takes only drive roots and fails with
# ERROR_DIR_NOT_ROOT. Qt's QStorageInfo calls the two in that order and leaves the free space at -1 when
# the second fails: the official installer then shows "Storage available: -1B" for any install folder
# on an external disk that has no drive letter (Mac 2026-12-15, a 300 GB APFS disk image with
# runtime/test/sp-volprobe.c; GetDiskFreeSpaceExW on the same folder works). Windows accepts a
# mounted folder there, so this edit lets GetVolumeInformationW open a folder that GetVolumePathNameW
# names as its own volume root. GetVolumePathNameW also returned the mount folder itself without the
# trailing backslash Windows always adds; it adds it now.
silver_volume_root() { # <dlls/kernelbase/volume.c>
  python3 -I - "$1" <<'PY'
import sys
path = sys.argv[1]
s = open(path, encoding='utf-8').read()
mark = 'silver-volume-root v1'
if mark in s:
    print('already ' + mark)
    sys.exit(0)
fn = 'BOOL WINAPI DECLSPEC_HOTPATCH GetVolumeInformationW( LPCWSTR root, LPWSTR label, DWORD label_len,\n'
check = ('    if (i != nt_name.Length / sizeof(WCHAR) - 1)\n'
         '    {\n'
         '        /* check if root contains an explicit subdir */\n')
opn = '    InitializeObjectAttributes( &attr, &nt_name, OBJ_CASE_INSENSITIVE, 0, NULL );\n    nt_name.Length -= sizeof(WCHAR);  /* without trailing slash */\n'
tail = ('    else if (length >= (nt_name.Length / sizeof(WCHAR)) - 4)\n'
        '    {\n'
        '        lstrcpynW( volume_path, nt_name.Buffer + 4, length );\n'
        '        volume_path[0] = towupper(volume_path[0]);\n')
for name, t in (('GetVolumeInformationW', fn), ('its root check', check), ('its open', opn), ('GetVolumePathNameW copy', tail)):
    if s.count(t) != 1:
        sys.exit('ERROR: dlls/kernelbase/volume.c is not as expected (silver-volume-root): ' + name)
helper = ('/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + ': a folder where\n'
          ' * a Unix disk is mounted (Z:\\Volumes\\<disk>\\) is the volume root GetVolumePathNameW gives for the\n'
          ' * paths on that disk, so GetVolumeInformationW takes it as Windows takes a mounted folder. On success\n'
          ' * nt_name is the NT name of the folder with one trailing backslash. */\n'
          'static BOOL silver_mount_root( const WCHAR *root, UNICODE_STRING *nt_name )\n'
          '{\n'
          '    WCHAR vol[MAX_PATH], *dos;\n'
          '    size_t n = wcslen( root ), m;\n'
          '\n'
          '    if (!GetVolumePathNameW( root, vol, ARRAY_SIZE(vol) )) return FALSE;\n'
          '    m = wcslen( vol );\n'
          "    while (n && root[n - 1] == '\\\\') n--;\n"
          "    while (m && vol[m - 1] == '\\\\') m--;\n"
          '    if (n <= 3 || n != m || wcsnicmp( root, vol, n )) return FALSE;\n'
          '    if (!(dos = HeapAlloc( GetProcessHeap(), 0, (n + 2) * sizeof(WCHAR) ))) return FALSE;\n'
          '    memcpy( dos, vol, n * sizeof(WCHAR) );\n'
          "    dos[n] = '\\\\';\n"
          '    dos[n + 1] = 0;\n'
          '    RtlFreeUnicodeString( nt_name );\n'
          '    if (!RtlDosPathNameToNtPathName_U( dos, nt_name, NULL, NULL ))\n'
          '    {\n'
          '        nt_name->Buffer = NULL;\n'
          '        HeapFree( GetProcessHeap(), 0, dos );\n'
          '        return FALSE;\n'
          '    }\n'
          '    HeapFree( GetProcessHeap(), 0, dos );\n'
          '    return TRUE;\n'
          '}\n\n')
s = s.replace('/***********************************************************************\n *           GetVolumeInformationW', helper + '/***********************************************************************\n *           GetVolumeInformationW', 1) if s.count(' *           GetVolumeInformationW') == 1 else sys.exit('ERROR: volume.c: no GetVolumeInformationW header comment')
s = s.replace(check, '    if (i != nt_name.Length / sizeof(WCHAR) - 1 && silver_mount_root( root, &nt_name ))\n'
                     '        goto silver_mount_root_ok;  /* ' + mark + ' */\n' + check)
s = s.replace(opn, 'silver_mount_root_ok:\n' + opn)
s = s.replace(tail, tail +
              '        {   /* ' + mark + ": a volume root ends with a backslash, as on Windows */\n"
              '            size_t len = wcslen( volume_path );\n'
              "            if (len && volume_path[len - 1] != '\\\\' && len + 1 < length)\n"
              "            { volume_path[len] = '\\\\'; volume_path[len + 1] = 0; }\n"
              '        }\n')
open(path, 'w', encoding='utf-8').write(s)
print('applied ' + mark)
PY
}

# Silver Palace's sound (Wwise over one shared-mode WASAPI stream, float32 stereo 48 kHz) crackles
# while the frame rate drops (owner 2026-12-19, M5 Pro). winecoreaudio plays from a ring buffer that
# the game fills; when the game's audio thread is late, CoreAudio's render callback finds too little
# and pads with zeros: the jump from the last sample to 0 and back is the pop. In shared mode Wine
# gives a stream 3 periods (30 ms) unless the game asks for more; if the game waits for room for
# its own 1024-sample frame (21 ms), it has only a few ms of slack. This edit
#  - raises a shared-mode render stream's buffer to WINE_SILVER_AUDIO_MIN_MS (default 60, 0 = off),
#    so a late audio thread has more time before the buffer runs dry (up to ~30 ms more latency);
#  - fades float32 sound out over 2.7 ms when the buffer runs dry and back in when data comes again,
#    so a gap that still happens is a short dip instead of a click;
#  - allocates the stream's wrap-around buffer up front and asks the HAL for the latency without the
#    stream lock: before, GetBuffer could allocate memory (Wine's virtual memory lock, which other
#    threads hold for tens of ms while the game streams) while holding the lock the output callback
#    needs. macOS logged "skipping cycle due to overload" for the game 3-4 times a session, the
#    callback taking 32-118 ms of a 11 ms budget with ~0.4 ms of CPU, so it was waiting (v2);
#  - writes one line per stream (format, buffer, period) and, every 10 s with an event in it, lines
#    with the gaps, the silence filled, the lowest fill, the longest wait between the game's writes,
#    how often and how long the output callback waited for the stream lock and the output cycles
#    macOS skipped, and holes (64+ frames of zeros inside sound) and jumps in what the game wrote
#    (v3) ("silver-audio: ..." on stderr, so in the launcher's game log; WINE_SILVER_AUDIO_LOG=0 off).
silver_audio_cushion() { # <dlls/winecoreaudio.drv>
  python3 -I - "$1/coreaudio.c" <<'PY'
import sys
path = sys.argv[1]
s = open(path, encoding='utf-8').read()
mark = 'silver-audio-cushion v3'
if mark in s:
    print('already ' + mark)
    sys.exit(0)
def once(name, old, new):
    global s
    if s.count(old) != 1:
        sys.exit('ERROR: dlls/winecoreaudio.drv/coreaudio.c is not as expected (silver-audio-cushion): ' + name)
    s = s.replace(old, new)

once('include',
     '#include <os/lock.h>\n',
     '#include <os/lock.h>\n'
     '#include <mach/mach_time.h>  /* ' + mark + ' */\n')

once('struct end',
     '    BYTE *local_buffer, *cap_buffer, *wrap_buffer, *resamp_buffer, *tmp_buffer;\n};\n',
     '    BYTE *local_buffer, *cap_buffer, *wrap_buffer, *resamp_buffer, *tmp_buffer;\n'
     '    /* ' + mark + ' */\n'
     '    BOOL silver_float, silver_dry, silver_log;\n'
     '    float silver_last[8];\n'
     '    UINT32 silver_gaps, silver_gap_frames, silver_min_held;\n'
     '    LONGLONG silver_last_write, silver_max_wait, silver_report_at;\n'
     '    UINT64 silver_lock_slow, silver_max_lock;  /* mach ticks */\n'
     '    UINT32 silver_slow_locks, silver_skips, silver_skip_frames;\n'
     '    Float64 silver_next_sample;\n'
     '    float silver_prev[8], silver_zlast;\n'
     '    UINT32 silver_zrun, silver_drops, silver_drop_max, silver_jumps;\n'
     '};\n')

once('zero_bits',
     'static ULONG_PTR zero_bits = 0;\n',
     'static ULONG_PTR zero_bits = 0;\n\n'
     '/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + ': a bigger buffer\n'
     ' * for shared-mode playback, a short fade instead of a click when the buffer runs dry, and a line\n'
     ' * in the log about such gaps. */\n'
     '#define SILVER_RAMP 128  /* frames, 2.7 ms at 48 kHz */\n'
     '\n'
     'static int silver_env_int(const char *name, int def)\n'
     '{\n'
     '    const char *v = getenv(name);\n'
     "    return v && *v >= '0' && *v <= '9' ? atoi(v) : def;\n"
     '}\n'
     '\n'
     'static BOOL silver_is_float(const WAVEFORMATEX *fmt)\n'
     '{\n'
     '    const WAVEFORMATEXTENSIBLE *ext = (const WAVEFORMATEXTENSIBLE *)fmt;\n'
     '    if (fmt->wBitsPerSample != 32 || !fmt->nChannels || fmt->nChannels > 8) return FALSE;\n'
     '    return fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT ||\n'
     '           (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE && fmt->cbSize >= 22 &&\n'
     '            IsEqualGUID(&ext->SubFormat, &KSDATAFORMAT_SUBTYPE_IEEE_FLOAT));\n'
     '}\n'
     '\n'
     '/* In the render callback, after "got" of "n" frames came from the buffer and the rest is zeros:\n'
     ' * fade in what follows a gap, ramp from the last sample down to 0 where a gap starts. */\n'
     'static void silver_declick(struct coreaudio_stream *stream, float *buf, UINT32 got, UINT32 n)\n'
     '{\n'
     '    UINT32 ch = stream->fmt->nChannels, i, c, ramp;\n'
     '\n'
     '    if (got && stream->silver_dry)\n'
     '    {\n'
     '        ramp = min(got, SILVER_RAMP);\n'
     '        for (i = 0; i < ramp; i++)\n'
     '            for (c = 0; c < ch; c++) buf[i * ch + c] *= (float)(i + 1) / (ramp + 1);\n'
     '    }\n'
     '    if (got) memcpy(stream->silver_last, buf + (got - 1) * ch, ch * sizeof(float));\n'
     '    if (got == n)\n'
     '    {\n'
     '        stream->silver_dry = FALSE;\n'
     '        return;\n'
     '    }\n'
     '    if (!stream->silver_dry || got)\n'
     '    {\n'
     '        ramp = min(n - got, SILVER_RAMP);\n'
     '        for (i = 0; i < ramp; i++)\n'
     '            for (c = 0; c < ch; c++)\n'
     '                buf[(got + i) * ch + c] = stream->silver_last[c] * (float)(ramp - i - 1) / ramp;\n'
     '        if (stream->written_frames) stream->silver_gaps++;\n'
     '    }\n'
     '    if (stream->written_frames) stream->silver_gap_frames += n - got;\n'
     '    memset(stream->silver_last, 0, sizeof(stream->silver_last));\n'
     '    stream->silver_dry = TRUE;\n'
     '}\n'
     '\n'
     '/* On the game\'s audio thread, as it hands over "n" frames: count holes inside sound (64+ frames of\n'
     ' * exact zeros between samples louder than 0.01) and jumps of more than 0.5 between two samples. These\n'
     ' * are in what the game wrote, so Wine\'s output cannot be their cause. */\n'
     'static void silver_scan(struct coreaudio_stream *stream, const float *buf, UINT32 n)\n'
     '{\n'
     '    UINT32 ch = stream->fmt->nChannels, i, c;\n'
     '\n'
     '    for (i = 0; i < n; i++)\n'
     '    {\n'
     '        float peak = 0;\n'
     '        for (c = 0; c < ch; c++)\n'
     '        {\n'
     '            float v = buf[i * ch + c], d = v - stream->silver_prev[c];\n'
     '            if (d > 0.5f || d < -0.5f) stream->silver_jumps++;\n'
     '            stream->silver_prev[c] = v;\n'
     '            if (v < 0) v = -v;\n'
     '            if (v > peak) peak = v;\n'
     '        }\n'
     '        if (peak == 0) { stream->silver_zrun++; continue; }\n'
     '        if (stream->silver_zrun >= 64 && stream->silver_zlast > 0.01f && peak > 0.01f)\n'
     '        {\n'
     '            stream->silver_drops++;\n'
     '            if (stream->silver_zrun > stream->silver_drop_max) stream->silver_drop_max = stream->silver_zrun;\n'
     '        }\n'
     '        stream->silver_zrun = 0;\n'
     '        stream->silver_zlast = peak;\n'
     '    }\n'
     '}\n'
     '\n'
     '/* From the stream\'s timer thread (every period, not the real-time thread): every 10 s with a gap. */\n'
     'static void silver_report(struct coreaudio_stream *stream)\n'
     '{\n'
     '    LARGE_INTEGER now;\n'
     '    UINT32 gaps, gap_frames, min_held, rate, slow_locks, skips, skip_frames, drops, drop_max, jumps;\n'
     '    LONGLONG max_wait;\n'
     '    UINT64 max_lock;\n'
     '    mach_timebase_info_data_t tb;\n'
     '\n'
     '    if (!stream->silver_log || stream->flow != eRender) return;\n'
     '    NtQueryPerformanceCounter(&now, NULL);\n'
     '    if (now.QuadPart < stream->silver_report_at) return;\n'
     '    os_unfair_lock_lock(&stream->lock);\n'
     '    gaps = stream->silver_gaps; gap_frames = stream->silver_gap_frames;\n'
     '    min_held = stream->silver_min_held; max_wait = stream->silver_max_wait;\n'
     '    slow_locks = stream->silver_slow_locks; max_lock = stream->silver_max_lock;\n'
     '    skips = stream->silver_skips; skip_frames = stream->silver_skip_frames;\n'
     '    stream->silver_slow_locks = stream->silver_skips = stream->silver_skip_frames = 0;\n'
     '    stream->silver_max_lock = 0;\n'
     '    drops = stream->silver_drops; drop_max = stream->silver_drop_max; jumps = stream->silver_jumps;\n'
     '    stream->silver_drops = stream->silver_drop_max = stream->silver_jumps = 0;\n'
     '    stream->silver_gaps = stream->silver_gap_frames = 0;\n'
     '    stream->silver_min_held = ~0u; stream->silver_max_wait = 0;\n'
     '    stream->silver_report_at = now.QuadPart + 100000000;  /* 10 s in 100 ns units */\n'
     '    os_unfair_lock_unlock(&stream->lock);\n'
     '    if (!gaps && !slow_locks && !skips && !drops && !jumps) return;\n'
     '    rate = stream->fmt->nSamplesPerSec;\n'
     '    mach_timebase_info(&tb);\n'
     '    if (gaps) fprintf(stderr, "silver-audio: last 10 s: %u gaps, %.1f ms of silence filled in, lowest fill %.1f ms"\n'
     '            " of %.1f ms, longest wait between the game\'s writes %.1f ms\\n", gaps,\n'
     '            gap_frames * 1000.0 / rate, (min_held == ~0u ? 0 : min_held) * 1000.0 / rate,\n'
     '            stream->bufsize_frames * 1000.0 / rate, max_wait / 10000.0);\n'
     '    else fprintf(stderr, "silver-audio: last 10 s: no gaps\\n");\n'
     '    fprintf(stderr, "silver-audio: last 10 s: the output callback waited over 2 ms for the stream lock %u times"\n'
     '            " (longest %.1f ms); macOS skipped %u output cycles (%.1f ms)\\n", slow_locks,\n'
     '            max_lock * (double)tb.numer / tb.denom / 1e6, skips, skip_frames * 1000.0 / rate);\n'
     '    fprintf(stderr, "silver-audio: last 10 s: in the sound the game wrote, %u holes (longest %.1f ms), %u jumps\\n",\n'
     '            drops, drop_max * 1000.0 / rate, jumps);\n'
     '}\n')

once('render callback lock',
     '    struct coreaudio_stream *stream = user;\n'
     '    UINT32 to_copy_bytes, to_copy_frames, chunk_bytes, lcl_offs_bytes;\n\n'
     '    os_unfair_lock_lock(&stream->lock);\n',
     '    struct coreaudio_stream *stream = user;\n'
     '    UINT32 to_copy_bytes, to_copy_frames, chunk_bytes, lcl_offs_bytes;\n'
     '    UINT64 silver_t0 = mach_absolute_time();  /* ' + mark + ': how long the lock takes */\n\n'
     '    os_unfair_lock_lock(&stream->lock);\n'
     '    silver_t0 = mach_absolute_time() - silver_t0;\n'
     '    if(silver_t0 > stream->silver_max_lock) stream->silver_max_lock = silver_t0;\n'
     '    if(stream->silver_lock_slow && silver_t0 > stream->silver_lock_slow) stream->silver_slow_locks++;\n'
     '    if(ts && (ts->mFlags & kAudioTimeStampSampleTimeValid)){  /* output cycles macOS skipped */\n'
     '        if(stream->silver_next_sample > 0 && ts->mSampleTime > stream->silver_next_sample + 0.5){\n'
     '            stream->silver_skips++;\n'
     '            stream->silver_skip_frames += (UINT32)(ts->mSampleTime - stream->silver_next_sample);\n'
     '        }\n'
     '        stream->silver_next_sample = ts->mSampleTime + nframes;\n'
     '    }\n')

once('render callback end',
     '        silence_buffer(stream, ((BYTE *)data->mBuffers[0].mData) + to_copy_bytes, nframes - to_copy_frames);\n\n'
     '    os_unfair_lock_unlock(&stream->lock);\n',
     '        silence_buffer(stream, ((BYTE *)data->mBuffers[0].mData) + to_copy_bytes, nframes - to_copy_frames);\n\n'
     '    if(stream->playing && stream->silver_float)  /* ' + mark + ' */\n'
     '        silver_declick(stream, data->mBuffers[0].mData, to_copy_frames, nframes);\n\n'
     '    os_unfair_lock_unlock(&stream->lock);\n')

once('render callback fill',
     '        lcl_offs_bytes = stream->lcl_offs_frames * stream->fmt->nBlockAlign;\n'
     '        to_copy_frames = min(nframes, stream->held_frames);\n',
     '        if(stream->held_frames < stream->silver_min_held)  /* ' + mark + ' */\n'
     '            stream->silver_min_held = stream->held_frames;\n'
     '        lcl_offs_bytes = stream->lcl_offs_frames * stream->fmt->nBlockAlign;\n'
     '        to_copy_frames = min(nframes, stream->held_frames);\n')

once('buffer size',
     '    if(params->share == AUDCLNT_SHAREMODE_EXCLUSIVE)\n'
     '        stream->bufsize_frames -= stream->bufsize_frames % stream->period_frames;\n',
     '    if(params->share == AUDCLNT_SHAREMODE_EXCLUSIVE)\n'
     '        stream->bufsize_frames -= stream->bufsize_frames % stream->period_frames;\n'
     '    else if(stream->flow == eRender)  /* ' + mark + ' */\n'
     '    {\n'
     '        int ms = silver_env_int("WINE_SILVER_AUDIO_MIN_MS", 60);\n'
     '        UINT32 floor_frames = ms > 0 && ms <= 1000 ? muldiv(ms, stream->fmt->nSamplesPerSec, 1000) : 0;\n'
     '        UINT32 asked = stream->bufsize_frames;\n'
     '\n'
     '        if(stream->bufsize_frames < floor_frames) stream->bufsize_frames = floor_frames;\n'
     '        stream->silver_float = silver_is_float(stream->fmt);\n'
     '        stream->silver_log = silver_env_int("WINE_SILVER_AUDIO_LOG", 1) != 0;\n'
     '        stream->silver_min_held = ~0u;\n'
     '        {\n'
     '            mach_timebase_info_data_t tb;\n'
     '            mach_timebase_info(&tb);\n'
     '            stream->silver_lock_slow = (UINT64)2000000 * tb.denom / tb.numer;  /* 2 ms */\n'
     '        }\n'
     '        if(stream->silver_log)\n'
     '            fprintf(stderr, "silver-audio: playback stream %u Hz, %u ch, %u-bit%s, flags 0x%x, buffer %.1f ms"\n'
     '                    " (Wine gave %.1f ms), period %.1f ms\\n", (unsigned)stream->fmt->nSamplesPerSec,\n'
     '                    stream->fmt->nChannels, stream->fmt->wBitsPerSample, stream->silver_float ? " float" : "",\n'
     '                    (unsigned)stream->flags, stream->bufsize_frames * 1000.0 / stream->fmt->nSamplesPerSec,\n'
     '                    asked * 1000.0 / stream->fmt->nSamplesPerSec, stream->period / 10000.0);\n'
     '    }\n')

once('tmp buffer up front',
     '    silence_buffer(stream, stream->local_buffer, stream->bufsize_frames);\n',
     '    silence_buffer(stream, stream->local_buffer, stream->bufsize_frames);\n'
     '    if(stream->flow == eRender)  /* ' + mark + ': no allocation later, while the output callback waits */\n'
     '    {\n'
     '        size = stream->bufsize_frames * stream->fmt->nBlockAlign;\n'
     '        if(!NtAllocateVirtualMemory(GetCurrentProcess(), (void **)&stream->tmp_buffer, zero_bits,\n'
     '                                    &size, MEM_COMMIT, PAGE_READWRITE))\n'
     '            stream->tmp_buffer_frames = stream->bufsize_frames;\n'
     '    }\n')

once('latency without the lock',
     '    OSStatus sc;\n\n'
     '    os_unfair_lock_lock(&stream->lock);\n\n'
     '    addr.mScope = get_scope(stream->flow);\n'
     '    addr.mSelector = kAudioDevicePropertyLatency;\n',
     '    OSStatus sc;\n\n'
     '    /* ' + mark + ': no stream lock around the HAL queries (they only read fields that do not change),\n'
     '     * so the output callback never waits for coreaudiod */\n\n'
     '    addr.mScope = get_scope(stream->flow);\n'
     '    addr.mSelector = kAudioDevicePropertyLatency;\n')
once('latency unlock 1',
     '        WARN("Couldn\'t get _Latency property: %x\\n", (int)sc);\n'
     '        os_unfair_lock_unlock(&stream->lock);\n',
     '        WARN("Couldn\'t get _Latency property: %x\\n", (int)sc);\n')
once('latency unlock 2',
     '    if(FAILED(params->result)){\n'
     '        os_unfair_lock_unlock(&stream->lock);\n'
     '        return STATUS_SUCCESS;\n',
     '    if(FAILED(params->result)){\n'
     '        return STATUS_SUCCESS;\n')
once('latency unlock 3',
     '    *params->latency = muldiv(latency, 10000000, stream->fmt->nSamplesPerSec) + stream->period;\n\n'
     '    os_unfair_lock_unlock(&stream->lock);\n',
     '    *params->latency = muldiv(latency, 10000000, stream->fmt->nSamplesPerSec) + stream->period;\n\n')

once('scan what the game wrote',
     '        if(stream->getbuf_last < 0)\n'
     '            ca_wrap_buffer(stream->local_buffer,\n',
     '        if(stream->silver_float)  /* ' + mark + ' */\n'
     '            silver_scan(stream, (const float *)buffer, params->written_frames);\n\n'
     '        if(stream->getbuf_last < 0)\n'
     '            ca_wrap_buffer(stream->local_buffer,\n')

once('release render buffer',
     '        stream->held_frames += params->written_frames;\n'
     '        stream->written_frames += params->written_frames;\n'
     '        stream->getbuf_last = 0;\n',
     '        stream->held_frames += params->written_frames;\n'
     '        stream->written_frames += params->written_frames;\n'
     '        stream->getbuf_last = 0;\n'
     '        {   /* ' + mark + ': the longest wait between two writes */\n'
     '            LARGE_INTEGER now;\n'
     '            NtQueryPerformanceCounter(&now, NULL);\n'
     '            if(stream->silver_last_write && now.QuadPart - stream->silver_last_write > stream->silver_max_wait)\n'
     '                stream->silver_max_wait = now.QuadPart - stream->silver_last_write;\n'
     '            stream->silver_last_write = now.QuadPart;\n'
     '        }\n')

once('start',
     '        stream->playing = TRUE;\n'
     '        params->result = S_OK;\n',
     '        stream->playing = TRUE;\n'
     '        stream->silver_last_write = 0;  /* ' + mark + ': no wait across a stop */\n'
     '        params->result = S_OK;\n')

once('timer loop',
     '    while(!stream->please_quit){\n'
     '        NtSetEvent(stream->event, NULL);\n',
     '    while(!stream->please_quit){\n'
     '        silver_report(stream);  /* ' + mark + ' */\n'
     '        NtSetEvent(stream->event, NULL);\n')

open(path, 'w', encoding='utf-8').write(s)
print('applied ' + mark)
PY
}

# A game that starts a helper process froze for 30-120 ms each time, and with it its sound: macOS
# logged "skipping cycle due to overload" for the game's audio output 3 times at start (EpicWebHelper's
# processes) and once ~178 s later, each 0.1-0.3 s before the new process showed up (Mac 2026-12-19,
# M5 Pro). ntdll starts a process with a double fork(), and fork() copies the address space map of the
# whole game (several GB under Rosetta), which holds up the game's other threads: a standalone x86_64
# test took ~10 ms per GB touched (17-21 ms at 2 GB) against ~0.1 ms for posix_spawn. This edit starts
# the new loader with posix_spawn instead, doing in the parent what the forked child did: the
# __CX_UNIX_ variables, WINEDEBUG, WINESERVERSOCKET, WINEPRELOADRESERVE, WINELOADERNOEXEC and
# WINEPRELOADERAPPNAME go into the child's environment (the parent's is not changed); setsid, the
# stdio descriptors, the working folder and SIGPIPE's default are spawn attributes and file actions;
# the Mac app bundle link is made as before. The double fork left the process to launchd; now a thread
# with every signal blocked waits for it. If posix_spawn fails, the old fork path runs.
# WINE_SILVER_SPAWN=0 turns it off.
silver_spawn() { # <dlls/ntdll/unix>
  python3 -I - "$1" <<'PY'
import sys
d = sys.argv[1]
mark = 'silver-spawn v1'
lpath, ppath = d + '/loader.c', d + '/process.c'
ls = open(lpath, encoding='utf-8').read()
ps = open(ppath, encoding='utf-8').read()
if mark in ls and mark in ps:
    print('already ' + mark)
    sys.exit(0)
if mark in ls or mark in ps:
    sys.exit('ERROR: ' + mark + ' is in only one of loader.c and process.c')

def need(s, name, text, n=1):  # n=0: at least once
    if (s.count(text) != n) if n else not s.count(text):
        sys.exit('ERROR: dlls/ntdll/unix is not as expected (silver-spawn): ' + name)

for name, text in (('posix_spawn include', '#include <spawn.h>\n'),
                   ('create_preloader_link', 'static char *create_preloader_link(const char *wineloader_path, const char *exe_name)\n'),
                   ('extract_exe_name', 'static char *extract_exe_name(const char *exe_path)\n'),
                   ('get_alternate_wineloader', 'char *get_alternate_wineloader( WORD machine )\n'),
                   ('app bundle condition', 'if (getenv("WINEDLLPATH") || !getenv("AZUR_NO_APP_BUNDLE"))'),
                   ('exec_wineloader reserve', 'if (pe_info->image_flags & IMAGE_FLAGS_ComPlusNativeReady) machine = native_machine;\n')):
    need(ls, name, text)

ls = ls.rstrip('\n') + '\n\n' + (
'/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + ': start the loader for a\n'
' * new process with posix_spawn, with the environment exec_wineloader and preloader_exec would set in a\n'
' * forked child. "changes" holds NAME=value entries to set and NAME entries to remove. argv[0] and\n'
' * argv[1] are free, as for exec_wineloader. Returns 0 or an errno value. */\n'
'static void silver_env_change( char **env, size_t *count, char *change )\n'
'{\n'
'    size_t i = 0, len = strcspn( change, "=" );\n'
'    BOOL set = change[len] == \'=\';\n'
'\n'
'    while (i < *count)\n'
'    {\n'
'        if (strncmp( env[i], change, len ) || env[i][len] != \'=\') { i++; continue; }\n'
'        if (set) { env[i] = change; return; }\n'
'        env[i] = env[--*count];\n'
'    }\n'
'    if (set) env[(*count)++] = change;\n'
'}\n'
'\n'
'int silver_spawn_wineloader( pid_t *pid, char **argv, char **changes, int socketfd,\n'
'                             const struct pe_image_info *pe_info, const char *image_path,\n'
'                             const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *attr )\n'
'{\n'
'    static char noexec[] = "WINELOADERNOEXEC=1";\n'
'    WORD machine = pe_info->machine;\n'
'    ULONGLONG res_start = pe_info->base;\n'
'    ULONGLONG res_end = pe_info->base + pe_info->map_size;\n'
'    char preloader_reserve[64], socket_env[64], *app_name = NULL, *app_env = NULL, *loader, **env;\n'
'    size_t count = 0, extra = 4, i;\n'
'    int ret = ENOENT, pass;\n'
'\n'
'    if (pe_info->wine_fakedll) res_start = res_end = 0;\n'
'    if (pe_info->image_flags & IMAGE_FLAGS_ComPlusNativeReady) machine = native_machine;\n'
'    snprintf( socket_env, sizeof(socket_env), "WINESERVERSOCKET=%u", socketfd );\n'
'    snprintf( preloader_reserve, sizeof(preloader_reserve), "WINEPRELOADRESERVE=%x%08x-%x%08x",\n'
'              (UINT)(res_start >> 32), (UINT)res_start, (UINT)(res_end >> 32), (UINT)res_end );\n'
'#ifdef __APPLE__\n'
'    if (getenv("WINEDLLPATH") || !getenv("AZUR_NO_APP_BUNDLE"))  /* as preloader_exec */\n'
'        app_name = extract_exe_name( image_path );\n'
'    if (app_name && asprintf( &app_env, "WINEPRELOADERAPPNAME=%s", app_name ) < 0) app_env = NULL;\n'
'#endif\n'
'\n'
'    for (i = 0; changes && changes[i]; i++) extra++;\n'
'    while (environ[count]) count++;\n'
'    if (!(env = malloc( (count + extra + 1) * sizeof(*env) )))\n'
'    {\n'
'        free( app_name );\n'
'        free( app_env );\n'
'        return ENOMEM;\n'
'    }\n'
'    memcpy( env, environ, count * sizeof(*env) );\n'
'    for (i = 0; changes && changes[i]; i++) silver_env_change( env, &count, changes[i] );\n'
'    silver_env_change( env, &count, preloader_reserve );\n'
'    silver_env_change( env, &count, socket_env );\n'
'    silver_env_change( env, &count, noexec );\n'
'    if (app_env) silver_env_change( env, &count, app_env );\n'
'    env[count] = NULL;\n'
'\n'
'    for (pass = 0; pass < 2; pass++)  /* as loader_exec: the other architecture\'s loader first */\n'
'    {\n'
'        if (!(loader = pass ? strdup( wineloader ) : get_alternate_wineloader( machine ))) continue;\n'
'#ifdef __APPLE__\n'
'        if (app_name)\n'
'        {\n'
'            char *link = create_preloader_link( loader, app_name );\n'
'            if (link)\n'
'            {\n'
'                free( loader );\n'
'                loader = link;\n'
'            }\n'
'        }\n'
'#endif\n'
'        argv[1] = loader;\n'
'        ret = posix_spawn( pid, loader, fa, attr, argv + 1, env );\n'
'        argv[1] = NULL;\n'
'        free( loader );\n'
'        if (!ret) break;\n'
'    }\n'
'    free( env );\n'
'    free( app_env );\n'
'    free( app_name );\n'
'    return ret;\n'
'}\n')

inc = '#include <sys/wait.h>\n'
fn = 'static NTSTATUS spawn_process( const RTL_USER_PROCESS_PARAMETERS *params, int socketfd,\n'
fork = '        goto done;\n\n    if (!(pid = fork()))  /* child */\n'
for name, text in (('sys/wait.h include', inc), ('spawn_process', fn), ('the fork in spawn_process', fork),
                   ('build_argv', 'static char **build_argv( const UNICODE_STRING *cmdline, int reserved )\n'),
                   ('CW Hack 24717', 'static const WCHAR cx_unixW[] = {\'_\',\'_\',\'C\',\'X\',\'_\',\'U\',\'N\',\'I\',\'X\',\'_\',0};\n'),
                   ('setsid rule', '            if ((peb->ProcessParameters && params->ProcessGroupId != peb->ProcessParameters->ProcessGroupId) ||\n')):
    need(ps, name, text, 0 if name in ('CW Hack 24717', 'setsid rule') else 1)

ps = ps.replace(inc, inc + '#include <spawn.h>    /* ' + mark + ' */\n#include <pthread.h>\n', 1)
helper = (
'/* Silver Palace (runtime/build-wine.sh in silver-palace-launcher), ' + mark + ': the double fork() below\n'
' * copies the memory map of the whole process, which holds up the parent\'s other threads for tens of ms\n'
' * in a game (its sound skipped). posix_spawn does not; this does in the parent what the forked child\n'
' * does before exec_wineloader. Returns 0 when the process was started, else the fork path runs. */\n'
'extern int silver_spawn_wineloader( pid_t *pid, char **argv, char **changes, int socketfd,\n'
'                                    const struct pe_image_info *pe_info, const char *image_path,\n'
'                                    const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *attr );\n'
'\n'
'static void *silver_reap( void *arg )\n'
'{\n'
'    pid_t pid = (pid_t)(intptr_t)arg, ret;\n'
'\n'
'    do ret = waitpid( pid, NULL, 0 ); while (ret < 0 && errno == EINTR);\n'
'    return NULL;\n'
'}\n'
'\n'
'static int silver_spawn( const RTL_USER_PROCESS_PARAMETERS *params, int socketfd, int unixdir,\n'
'                         char *winedebug, const struct pe_image_info *pe_info, int stdin_fd, int stdout_fd )\n'
'{\n'
'    static const WCHAR cx_unixW[] = {\'_\',\'_\',\'C\',\'X\',\'_\',\'U\',\'N\',\'I\',\'X\',\'_\',0};\n'
'    const char *off = getenv( "WINE_SILVER_SPAWN" );\n'
'    posix_spawn_file_actions_t fa;\n'
'    posix_spawnattr_t attr;\n'
'    pthread_attr_t tattr;\n'
'    pthread_t thread;\n'
'    sigset_t sigs, old;\n'
'    char **argv, **changes, *image;\n'
'    const WCHAR *ptr;\n'
'    size_t n = 0, first;\n'
'    int ret, len, in = stdin_fd, out = stdout_fd;\n'
'    short flags = POSIX_SPAWN_SETSIGDEF;\n'
'    pid_t pid;\n'
'\n'
'    if (off && *off == \'0\') return -1;\n'
'    for (ptr = params->Environment; *ptr; ptr += wcslen( ptr ) + 1) n++;\n'
'    if (!(changes = calloc( n + 2, sizeof(*changes) ))) return -1;\n'
'    if (!(argv = build_argv( &params->CommandLine, 2 )))  /* (build_argv keeps its UTF-8 copy) */\n'
'    {\n'
'        free( changes );\n'
'        return -1;\n'
'    }\n'
'    len = params->ImagePathName.Length / sizeof(WCHAR);  /* CW HACK 22144: the real image name */\n'
'    if ((image = malloc( len * 3 + 1 )))\n'
'    {\n'
'        len = ntdll_wcstoumbs( params->ImagePathName.Buffer, len, image, len * 3, FALSE );\n'
'        image[len] = 0;\n'
'    }\n'
'\n'
'    n = 0;\n'
'    if (winedebug) changes[n++] = winedebug;\n'
'    first = n;\n'
'    for (ptr = params->Environment; *ptr; ptr += wcslen( ptr ) + 1)  /* CW Hack 24717 */\n'
'    {\n'
'        const WCHAR *name = ptr + ARRAY_SIZE( cx_unixW ) - 1;\n'
'        DWORD wlen, mb_len;\n'
'        char *mb, *eq;\n'
'\n'
'        if (wcsncmp( ptr, cx_unixW, ARRAY_SIZE( cx_unixW ) - 1 ) || ptr[ARRAY_SIZE( cx_unixW )] == \'\\0\' ||\n'
'            ptr[ARRAY_SIZE( cx_unixW )] == \'=\') continue;\n'
'        wlen = wcslen( name );\n'
'        mb_len = wlen * 3 + 1;\n'
'        if (!(mb = malloc( mb_len ))) continue;\n'
'        ntdll_wcstoumbs( name, wlen + 1, mb, mb_len, FALSE );\n'
'        if ((eq = strchr( mb, \'=\' )) && !eq[1]) *eq = 0;  /* empty value: remove it */\n'
'        changes[n++] = mb;\n'
'    }\n'
'\n'
'    posix_spawn_file_actions_init( &fa );\n'
'    posix_spawnattr_init( &attr );\n'
'    if ((peb->ProcessParameters && params->ProcessGroupId != peb->ProcessParameters->ProcessGroupId) ||\n'
'        params->ConsoleHandle == CONSOLE_HANDLE_ALLOC ||\n'
'        params->ConsoleHandle == CONSOLE_HANDLE_ALLOC_NO_WINDOW ||\n'
'        params->ConsoleHandle == NULL)\n'
'    {\n'
'        flags |= POSIX_SPAWN_SETSID;\n'
'        in = out = -1;\n'
'    }\n'
'    /* as set_stdio_fd, then the child closes its extra copies */\n'
'    if (in == -1) posix_spawn_file_actions_addopen( &fa, 0, "/dev/null", O_RDWR, 0 );\n'
'    else if (in != 0) posix_spawn_file_actions_adddup2( &fa, in, 0 );\n'
'    if (out == -1) posix_spawn_file_actions_addopen( &fa, 1, "/dev/null", O_RDWR, 0 );\n'
'    else if (out != 1) posix_spawn_file_actions_adddup2( &fa, out, 1 );\n'
'    if (stdin_fd > 1) posix_spawn_file_actions_addclose( &fa, stdin_fd );\n'
'    if (stdout_fd > 1 && stdout_fd != stdin_fd) posix_spawn_file_actions_addclose( &fa, stdout_fd );\n'
'    if (unixdir != -1)\n'
'    {\n'
'#pragma clang diagnostic push\n'
'#pragma clang diagnostic ignored "-Wdeprecated-declarations"\n'
'        posix_spawn_file_actions_addfchdir_np( &fa, unixdir );  /* macOS 10.15+ */\n'
'#pragma clang diagnostic pop\n'
'        posix_spawn_file_actions_addclose( &fa, unixdir );\n'
'    }\n'
'    sigemptyset( &sigs );\n'
'    sigaddset( &sigs, SIGPIPE );\n'
'    posix_spawnattr_setsigdefault( &attr, &sigs );\n'
'    posix_spawnattr_setflags( &attr, flags );\n'
'\n'
'    ret = silver_spawn_wineloader( &pid, argv, changes, socketfd, pe_info, image ? image : argv[2], &fa, &attr );\n'
'    if (!ret)\n'
'    {\n'
'        /* the double fork left the process to launchd: a thread that gets no signals waits for it */\n'
'        sigfillset( &sigs );\n'
'        pthread_sigmask( SIG_BLOCK, &sigs, &old );\n'
'        pthread_attr_init( &tattr );\n'
'        pthread_attr_setdetachstate( &tattr, PTHREAD_CREATE_DETACHED );\n'
'        if (pthread_create( &thread, &tattr, silver_reap, (void *)(intptr_t)pid ))\n'
'            WARN( "no thread to wait for process %d\\n", (int)pid );\n'
'        pthread_attr_destroy( &tattr );\n'
'        pthread_sigmask( SIG_SETMASK, &old, NULL );\n'
'    }\n'
'    else WARN( "posix_spawn failed (%d), using fork\\n", ret );\n'
'\n'
'    posix_spawn_file_actions_destroy( &fa );\n'
'    posix_spawnattr_destroy( &attr );\n'
'    while (n > first) free( changes[--n] );\n'
'    free( changes );\n'
'    free( image );\n'
'    free( argv );\n'
'    return ret;\n'
'}\n\n')
ps = ps.replace(fn, helper + fn, 1)
ps = ps.replace(fork, '        goto done;\n\n'
                '    if (!silver_spawn( params, socketfd, unixdir, winedebug, pe_info, stdin_fd, stdout_fd ))\n'
                '        goto done;  /* ' + mark + ' */\n\n'
                '    if (!(pid = fork()))  /* child */\n', 1)
open(lpath, 'w', encoding='utf-8').write(ls)
open(ppath, 'w', encoding='utf-8').write(ps)
print('applied ' + mark)
PY
}

# The name the base's package step gives the archive (and the folder the launcher installs it in).
package_name() {
  local cx="${CX_VER:-26.3.0}" dx="${DXMT_VER:-v0.80}"
  echo "silver-wine-cx$cx-dxmt${dx#v}-$SILVER_REV"
}

# wine/.silver-wine: what the launcher reads to know what this runtime has.
write_marker() {
  local dist="$WORK/dist/wine"
  [ -x "$dist/bin/wine" ] || die "run build and bundle first"
  printf '%s\n' "name=$(package_name)" "rev=$SILVER_REV" "ace=builtin" \
    "tpshell=optin" "azur=$AZUR_REV" "endfield=$ENDFIELD_REV" > "$dist/.silver-wine"
}

# wine/share/licenses/: the license texts of what the package is built from, as each project ships
# them. The Endfield_FineWine patches are under the GPL 3.0, so the package as a whole is
# distributed under it (SOURCES.txt says so); its parts keep their own licenses.
write_licenses() {
  local to="$WORK/dist/wine/share/licenses" llvm="$WORK/llvm-project/llvm" part dir f n
  rm -rf "$to"
  if [ ! -f "$llvm/LICENSE.TXT" ]; then   # the checkout is only there if this work folder built LLVM itself
    llvm="$WORK/llvm-license"; mkdir -p "$llvm"
    curl -fsSL --retry 5 --retry-all-errors -o "$llvm/LICENSE.TXT" \
      https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-15.0.7/llvm/LICENSE.TXT
    [ "$(sha_of "$llvm/LICENSE.TXT")" = 8d85c1057d742e597985c7d4e6320b015a9139385cff4cbae06ffc0ebe89afee ] ||
      die "LLVM's LICENSE.TXT is not the pinned file"
  fi
  while IFS='|' read -r part dir; do
    [ -n "$part" ] || continue
    mkdir -p "$to/$part"
    n=0
    for f in "$dir"/COPYING* "$dir"/LICENSE* "$dir"/docs/FTL.TXT "$dir"/docs/GPLv2.TXT; do
      [ -f "$f" ] || continue
      cp "$f" "$to/$part/"
      n=$((n + 1))
    done
    [ "$n" -gt 0 ] || die "no license text of $part in $dir"
  done <<EOF
wine|$WORK/wine-src
endfield-finewine|$PATCHES
dxmt|$WORK/dxmt-src
llvm|$llvm
gmp|$WORK/libsrc/gmp
nettle|$WORK/libsrc/nettle
gnutls|$WORK/libsrc/gnutls
freetype|$WORK/libsrc/freetype
sdl2|$WORK/libsrc/sdl2
azur-promilia-launcher|$BASE
silver-wine|$HERE/..
EOF
  chmod -R u+rwX,go+rX "$to"
}

# Silver Palace's engine defaults (base apply.py 12). Only what is justified stays in. The sp1
# title-screen benchmark (M5 Pro, 60 s runs, game window in front) showed no gain from the two
# experimental switches that the base's own notes mark "no measured gain": WINE_AZUR_QPC_USER
# (CPU 213-220% with, 215-216% without) and WINE_AZUR_VPROT_FAST. They stay off (unset) for stability.
# The controller cap stays: it does nothing without a controller.
write_engine_env() {
  cat > "$WORK/silver-engine.env" <<'ENV'
# Silver Wine: defaults for Silver Palace (runtime/build-wine.sh in silver-palace-launcher).
# Every Wine process sets these at startup unless the variable is already set, so the launcher and
# the user still win. AZUR_NO_ENGINE_DEFAULTS=1 skips this file.
# Controllers: pass on at most 120 input reports a second per device. A DualSense sends 250 even
# when nobody touches it, and every report is a round trip through winedevice and wineserver.
WINE_AZUR_HID_MAX_HZ=120
# SDL reads controllers in winedevice, a process that never has the focus: let it take their input
# even though it is in the background (otherwise macOS's GameController framework may hold it back).
SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=1
ENV
}

# Silver Wine lite (step package-lite): the standard package without what only a developer needs.
#   - The Windows modules lose their debug information and symbol tables: 1.1 GB of the 1.6 GB.
#     Only a debugger reads them. sp3: 295 MB to download and 1.6 GB installed, lite 57 MB and 0.4 GB.
#     A crash can still be traced: the code and its addresses are the standard package's, so
#     runtime/symbolize-wine.sh names the function and source line of an address from that package.
#   - No headers, import libraries, build tools or man pages.
#   - One more default: a hidden game window draws 30 frames a second, not 60.
# Every module a program can load stays, the 32-bit ones too: the game and the official launcher are
# 64-bit, but the VC_redist setup programs the official launcher ships are 32-bit.
# Lite is made from the standard archive in $WORK/out (the one that is released), not from $WORK/dist
# and not with the base script: wine/.silver-wine, the defaults and SOURCES.txt stay that archive's,
# with lite's lines added (name=...-lite, flavor=lite, standard_sha256=<that archive's checksum>).
# A package without a flavor line is the standard one.
# Run after package of the same revision.
cmd_package_lite() {
  local lite="$WORK/lite" out="$WORK/out" pkg std name sha d f
  pkg="$(package_name)"
  std="$pkg.tar.xz"
  name="$pkg-lite.tar.xz"
  rm -f "$out/$name" "$out/$name.sha256"   # an archive of an earlier run must not stay if this one stops
  [ -f "$out/$std" ] && [ -f "$out/$std.sha256" ] || die "$std and its .sha256 are not in $out: run package first"
  sha="$(sha_of "$out/$std")"
  [ "$sha" = "$(cut -d' ' -f1 "$out/$std.sha256")" ] || die "$std does not match its .sha256"
  say "Silver Wine lite: unpacking $std"
  rm -rf "$lite"; mkdir -p "$lite"
  tar -xJf "$out/$std" -C "$lite"
  d="$lite/wine"
  grep -qx "name=$pkg" "$d/.silver-wine" || die "wine/.silver-wine in $std does not say name=$pkg"
  rm -rf "$d/include" "$d/share/man"
  find "$d/lib/wine" -name '*.a' -delete
  find "$d/bin" -mindepth 1 ! -name wine ! -name wineserver -delete
  say "Stripping the Windows modules"
  for f in "$d"/lib/wine/*-windows; do silver_strip_pe "$f"; done
  { sed -e 's/^name=.*/&-lite/' "$d/.silver-wine"
    printf '%s\n' "flavor=lite" "standard_sha256=$sha"; } > "$lite/marker"
  mv -f "$lite/marker" "$d/.silver-wine"
  cat >> "$d/share/wine/azur-engine.env" <<'ENV'
# Silver Wine lite, for slower Macs: a game window that cannot be seen (covered, minimized, on another
# Space, screen locked) draws at most 30 frames a second instead of 60. Covered at the title screen
# on an M5 Pro the game then used 1.1-1.2 CPU cores instead of 1.5-1.8.
WINE_SILVER_HIDDEN_FPS=30
ENV
  cat >> "$d/SOURCES.txt" <<EOF

Silver Wine $SILVER_REV lite: the package described above ($std,
sha256 $sha) cut down by runtime/build-wine.sh package-lite.
The Windows modules are without debug information and symbols (that package has them: same code, same
addresses), there are no headers, import libraries or build tools, and a hidden game window draws 30 frames
a second by default (share/wine/azur-engine.env).
EOF
  say "Packing $name"
  # As the base packs (no owner names, no macOS metadata), but at xz level 9 instead of 6: 16% smaller.
  # TAR_WRITER_OPTIONS is for macOS tar, XZ_OPT for GNU tar.
  (cd "$lite" && COPYFILE_DISABLE=1 TAR_WRITER_OPTIONS=xz:compression-level=9 XZ_OPT=-9 \
    tar --numeric-owner --no-xattrs -cJf "$out/$name" wine)
  (cd "$out" && shasum -a 256 "$name" > "$name.sha256")
  rm -rf "$lite"
  ls -l "$out/$name"; cat "$out/$name.sha256"
}

# Takes the debug information and the symbol table out of every Windows module in a folder. Wine's
# modules have them at the end of the file, after everything a program loads: the file is cut there
# and the header says so (section count, symbol table, image size, checksum). A section name longer
# than 8 characters (.eh_frame) is kept in a string table of its own, as strip does. Nothing else
# changes, and that is checked again from the written file: the sections that are left have the
# same name, address, size, flags and bytes, the data directories (exports, imports, resources,
# relocations) are the same, and the "Wine builtin DLL" mark is still there. The link time stays as
# well, so a module still names the build it came from.
# mingw's strip makes the same cut, but what else it changes depends on its version: binutils 2.42
# also makes .idata writable, without -p the link time becomes now, and the modules with nothing to
# cut are written again in another layout. This needs python3 only and gives the same file anywhere.
silver_strip_pe() { # <folder>
  python3 -I - "$1" <<'PY'
import hashlib
import os
import struct
import sys
from collections import namedtuple
folder = sys.argv[1]
Sec = namedtuple('Sec', 'name vsize va rsize rptr flags long_name')

class NotPE(Exception):
    pass

def parse(d):  # header offsets and the section table of a PE image
    if d[:2] != b'MZ' or len(d) < 0x40:
        raise NotPE
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    if d[pe:pe + 4] != b'PE\0\0':
        raise NotPE
    nsec, symptr, nsym, optsz, chars = struct.unpack_from('<H4xIIHH', d, pe + 6)
    opt = pe + 24
    magic = struct.unpack_from('<H', d, opt)[0]
    if magic not in (0x10b, 0x20b):
        raise NotPE
    dirs = opt + (112 if magic == 0x20b else 96)
    ndir = struct.unpack_from('<I', d, dirs - 4)[0]
    strtab = d[symptr + 18 * nsym:] if symptr else b''
    table = opt + optsz
    secs = []
    for i in range(nsec):
        name, vsize, va, rsize, rptr, flags = struct.unpack_from('<8sIIII12xI', d, table + 40 * i)
        name = name.rstrip(b'\0')
        long_name = name[:1] == b'/' and name[1:].isdigit()
        if long_name:  # the name is in the string table that follows the symbols
            off = int(name[1:])
            name = strtab[off:strtab.index(b'\0', off)]
        secs.append(Sec(name, vsize, va, rsize, rptr, flags, long_name))
    return pe, opt, table, symptr, nsym, chars, d[dirs:dirs + 8 * ndir], secs

def loaded(d):  # what must not change
    *_, dirs, secs = parse(d)
    return (d[0x40:0x50] == b'Wine builtin DLL', dirs,
            [(s.name, s.vsize, s.va, s.rsize, s.flags, hashlib.sha256(d[s.rptr:s.rptr + s.rsize]).digest())
             for s in secs if not s.name.startswith(b'.debug')])

def checksum(d, at):  # the PE checksum: 16-bit words added up with the carries, plus the length
    words = memoryview(d[:at] + bytes(4) + d[at + 4:] + bytes(len(d) % 2)).cast('H')
    total = sum(words)
    while total >> 16:
        total = (total & 0xffff) + (total >> 16)
    return total + len(d)

def strip(path, data):
    pe, opt, table, symptr, nsym, chars, dirs, secs = parse(data)
    keep = [s for s in secs if not s.name.startswith(b'.debug')]
    if secs[:len(keep)] != keep:
        sys.exit('ERROR: %s: a section that is loaded comes after the debug information' % path)
    if not symptr:
        if len(keep) != len(secs):
            sys.exit('ERROR: %s: debug information without a symbol table' % path)
        return
    d = bytearray(data)
    end = max([struct.unpack_from('<I', d, opt + 60)[0]] + [s.rptr + s.rsize for s in keep])  # headers, then raw data
    if symptr < end or any(s.rsize and s.rptr < end for s in secs[len(keep):]):
        sys.exit('ERROR: %s: debug information or symbols lie before the end of what is loaded' % path)
    strings = symptr + 18 * nsym  # after the symbols: the string table, with its own length in front
    if strings + struct.unpack_from('<I', d, strings)[0] != len(d):
        sys.exit('ERROR: %s: the file goes on after the debug information and symbols' % path)
    align = struct.unpack_from('<I', d, opt + 32)[0]
    image = (keep[-1].va + keep[-1].vsize + align - 1) // align * align
    for i, (rva, size) in enumerate(struct.iter_unpack('<II', dirs)):
        if (rva or size) and (i in (4, 6) or rva + size > image):  # certificates and debug data: file offsets
            sys.exit('ERROR: %s: data directory %d points past what is loaded' % (path, i))
    del d[end:]
    d[table + 40 * len(keep):table + 40 * len(secs)] = bytes(40 * (len(secs) - len(keep)))
    names = b''
    for i, sec in enumerate(keep):
        if sec.long_name:  # the long name moves to the new string table
            struct.pack_into('<8s', d, table + 40 * i, b'/%d' % (4 + len(names)))
            names += sec.name + b'\0'
    symptr = len(d) if names else 0
    if names:
        d += struct.pack('<I', 4 + len(names)) + names
    struct.pack_into('<H', d, pe + 6, len(keep))
    struct.pack_into('<II', d, pe + 12, symptr, 0)       # no symbols, only the string table if there is one
    struct.pack_into('<H', d, pe + 22, chars | 0x0208)   # local symbols and debug information stripped
    struct.pack_into('<I', d, opt + 56, image)           # SizeOfImage
    struct.pack_into('<I', d, opt + 64, checksum(d, opt + 64))
    with open(path, 'wb') as f:
        f.write(d)

n = before = after = 0
for name in sorted(os.listdir(folder)):
    path = os.path.join(folder, name)
    if os.path.islink(path) or not os.path.isfile(path):
        continue
    with open(path, 'rb') as f:
        data = f.read()
    try:
        was = loaded(data)
        times = os.stat(path)
        strip(path, data)
    except NotPE:
        continue
    except (struct.error, ValueError) as e:
        sys.exit('ERROR: %s: a damaged PE image (%s)' % (path, e))
    with open(path, 'rb') as f:
        now = f.read()
    if loaded(now) != was:
        sys.exit('ERROR: %s: stripping changed more than the debug information' % path)
    os.utime(path, ns=(times.st_atime_ns, times.st_mtime_ns))
    n += 1
    before += len(data)
    after += len(now)
print('%s: %d modules, %.0f MB -> %.0f MB, everything that is loaded unchanged' % (folder, n, before / 1e6, after / 1e6))
PY
}

base() { # run a step of the base script with this build's names
  SILVER_ENGINE_ENV="$WORK/silver-engine.env" \
  SILVER_AZUR_REV="$AZUR_REV" SILVER_ENDFIELD_REV="$ENDFIELD_REV" \
  SILVER_PATCH_LIST="$(silver_patch_list | sed "s|^$PATCHES/x64/|       |"
    sed -e '/^$/d' -e 's/^[^|]*|/       /' <<< "$SILVER_EDITS$SILVER_DXMT_EDITS")" \
  SILVER_SELF="$HERE/$(basename "$0")" WORK="$WORK" \
  PATCH_REV="$SILVER_REV" VARIANT="" "$BASE_SH" "$@"
}

step() {
  case "$1" in
    prepare) cmd_prepare ;;
    fetch) cmd_prepare; base fetch; cmd_silver_patches ;;
    patch) cmd_prepare; cmd_silver_patches ;;
    package) cmd_prepare; write_marker; write_engine_env; write_licenses; base package ;;
    package-lite) cmd_package_lite ;;
    dxmt-edits) # <DXMT source directory>: this script's DXMT edits (the base's dxmt step calls it)
      [ -d "${2:-}" ] || die "usage: dxmt-edits <DXMT source directory>"
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        "${line%%|*}" "$2"
      done <<< "$SILVER_DXMT_EDITS" ;;
    export-patches) # <out dir>: a new Wine tree (as fetch makes it), each of SILVER_EDITS written as a patch
      [ -n "${2:-}" ] || die "usage: export-patches <out dir>"
      mkdir -p "$2"; cmd_prepare; base fetch; SILVER_EXPORT="$(cd "$2" && pwd)" cmd_silver_patches ;;
    export-dxmt-patches) # <out dir>
      [ -n "${2:-}" ] || die "usage: export-dxmt-patches <out dir>"
      mkdir -p "$2"; cmd_export_dxmt "$(cd "$2" && pwd)" ;;
    describe) # <function>: the SOURCES.txt line of an edit
      sed -n "s/^${2:-none}\( [^|]*\)\{0,1\}|//p" <<< "$SILVER_EDITS$SILVER_DXMT_EDITS" | head -1 ;;
    edit) # <function> <path>: one of SILVER_EDITS or SILVER_DXMT_EDITS on another source tree
      # (runtime/build-wine-arm64.sh runs them on the arm64 Wine and DXMT sources)
      grep -q "^${2:-none}[ |]" <<< "$SILVER_EDITS$SILVER_DXMT_EDITS" || die "not an edit of this script: ${2:-}"
      [ -e "${3:-}" ] || die "usage: edit <function> <path>"
      "$2" "$3" ;;
    deps|configure|build|dxmt|bundle) cmd_prepare; base "$1" ;;
    *) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 1 ;;
  esac
}

case "${1:-}" in
  all) for s in prepare deps fetch configure build dxmt bundle package; do step "$s"; done ;;
  *) step "${1:-}" "${2:-}" "${3:-}" ;;
esac
