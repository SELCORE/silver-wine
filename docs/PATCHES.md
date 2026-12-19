# Patches

What Silver Wine changes in Wine and DXMT, why, and how to turn each change off. The build scripts
are the source of every change; the files under `patches/` are generated from them for reading and
review (see `patches/README.md`).

## Layers

A Silver Wine package is built from four layers, applied in this order:

1. **CrossOver source** (x86_64) or **Mach9's Wine fork** (arm64), at a pinned version.
2. **Base patches**: the Azur Promilia launcher's runtime patches (`runtime/patches/apply.py` there,
   pinned by commit and sha256): Korean keyboard and IME, Game Mode app bundle, wineserver and audio
   fixes, DXMT GPU hang fixes. x86_64 only; Mach9 has its own series.
3. **Endfield_FineWine patches** (pinned commit, GPL 3.0): what a UE5 game with Tencent ACE needs.
4. **Silver Palace's own edits**: functions named `silver_*` in `runtime/build-wine.sh`, each
   idempotent and each stopping the build when the source is not as it expects.

## Endfield_FineWine patches

| Patch | What it does | x86_64 | arm64 |
|---|---|---|---|
| stage1-macos/0001 | Rosetta 2 exception fixes (0F 1F NOP, privileged instructions) | yes | not needed (no Rosetta) |
| stage1-macos/0004 | msync: keep the alert index open on thread exit | yes | to port (code moved) |
| stage1-macos/0005, 0006 | msync: wait-all rollback, one waiter node per thread (UE5 runs many workers) | yes | yes |
| stage1-macos/0012 | pipe2 only where macOS has it | yes | yes |
| stage2-dwproton/em-backports 0001-0017 | ntoskrnl functions ACE's driver imports | yes | already in Wine 12 |
| stage2-dwproton/ace-core 0001-0020 | ntoskrnl callbacks, kernel objects, MDL, notify routines, lsass stub | yes | 0003-0006, 0012, 0014, 0015; the rest to port |
| stage2-dwproton/misc/0009, 0010 | tpshell workaround: GetProcAddress hands Tencent's protection shell an int3 stub for two ntdll dispatchers | yes, opt-in | yes, opt-in |
| stage2-dwproton/misc/0011 | NtDelayExecution relative waits on QPC (frame pacing) | yes | to port (code moved) |
| stage2-dwproton/misc/0008 | wintrust: Linux drivers reported as signed | left out | left out |

`runtime/build-wine-arm64.sh check` prints the current fit of every patch and edit on the arm64 Wine.

## Silver Palace's edits (Wine)

| Edit | Since | What it does | Switch | arm64 |
|---|---|---|---|---|
| `silver_tpshell_retarget` | sp1, opt-in since sp2 | misc/0010 aimed at `SilverPalaceClient.exe` and `SilverPalaceClient-Win64-Shipping.exe` | `WINE_SILVER_TPSHELL=1` turns it on | yes (a2) |
| `silver_hidden_pacing` | sp3 | winemac: a hidden, minimized, covered or off-Space window gets at most 60 Metal drawables a second. The game drew about 105 FPS for nobody and used 0.9 more CPU core while covered | `WINE_SILVER_HIDDEN_FPS` (0 = off) | to port |
| `silver_retina_refresh` | sp4 | winemac: Retina mode treats the start display mode and the same mode at another refresh rate as one. After a 60/120 Hz change the mouse was held in the top left quarter | none | yes (a1) |
| `silver_tzpoll` | sp5 | ntdll: once the official launcher has started the game, its thread that reads the clock in a busy loop sleeps between reads, freeing a CPU core while the game loads | `WINE_SILVER_TZPOLL=0` | yes (a1, with the peb fixup) |
| `silver_launcher_dock` | sp7 | winemac: the hidden official launcher has a Dock icon only while one of its windows is on screen | `WINE_SILVER_LAUNCHER_DOCK=1` turns it off | to port |
| `silver_sdl`, `silver_pad_sdl` | sp10 | Wine built with SDL2; DualSense, DualShock 4, Switch Pro and other known pads reach the game as XInput pads (the game reads only XInput) | registry `WineBus\Devices\054C Hidraw=1` undoes it | yes (a1; Mach9 bundles SDL) |
| `silver_pad_deadzone` | sp11 | winebus: small stick and trigger dead zone, no report when nothing changed, so the game stops flipping its prompts between pad and keyboard | `WINE_SILVER_PAD_DEADZONE` (0 = off) | yes (a1) |
| `silver_volume_root` | sp12 | kernelbase: `GetVolumeInformationW` accepts a Mac disk's mount folder (`Z:\Volumes\<disk>\`). The official installer showed "Storage available: -1B" on an external disk | none | yes (a1) |
| `silver_fullscreen_dock` | sp13 | winemac: while a full-screen window is in front the app hides the Dock and menu bar, so the screen edges do not bring them (and the Mac cursor) up | `WINE_SILVER_FULLSCREEN_DOCK=1` turns it off | in the script (a3), not built yet |

## Silver Palace's edits (DXMT)

| Edit | Since | What it does | arm64 |
|---|---|---|---|
| `silver_dxmt_timestamp` | sp6 | d3d11: a TIMESTAMP query's value is ready once an event issued after it is signalled. Without it the game closed at start on DXMT | to port (Mach9's DXMT differs) |
| `silver_dxmt_vram` | sp8 | dxgi: on unified memory one value (a share of the RAM, at most what Metal recommends) is both the adapter's video memory and the local budget; the non-local budget is 0 | fits; arm64 packages use Mach9's DXMT build for now |

## arm64-only changes

| Change | Why |
|---|---|
| `arm64_thunk_guard` | clang defines `__x86_64__` for ARM64EC too, so x86_64 assembly under `#ifdef __x86_64__` reaches the ARM assembler. ace-core/0014's thunk gets `!defined(__arm64ec__)` |
| `arm64_tzpoll_peb` | the unix-side `NtCurrentTeb()` of this Wine is NULL while the first process starts wineboot; `silver_tzpoll` read through it and Wine crashed at start. It reads ntdll's `peb` instead |
| `arm64_tpshell` | the int3 stub must be x86_64 code, since x86_64 code runs it under FEX. It moves to `dlls/kernel32/tpshell_x64.c` (`#pragma makedep arm64ec_x64`), which lands in an X64 range of kernel32's code map |

## Engine defaults

The package carries `wine/share/wine/azur-engine.env`: variables every Wine process sets at startup
unless they are already set (`AZUR_NO_ENGINE_DEFAULTS=1` skips the file). Only what was measured to
help stays in; see `write_engine_env` in `runtime/build-wine.sh`.

## Adding or changing an edit

1. Write or change the `silver_*` function in `runtime/build-wine.sh` and its line in `SILVER_EDITS`
   (or `SILVER_DXMT_EDITS`). An edit checks what it replaces and stops when the source differs.
2. `runtime/build-wine.sh patch`, `build`, `bundle`, `package`; try it with the launcher's
   `silverctl.sh install-runtime --from <tar.xz>`.
3. Export the patch files again (`patches/README.md`) and add the row here.
4. If it should go into the arm64 build too, add it to `ARM64_EDITS` once `check` says it fits.
