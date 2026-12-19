# silver wine

wine build for [silver palace launcher](https://github.com/SELCORE/silver-palace-launcher). only cares about one game (silver palace) on apple silicon macs.

two flavours:

- **x86_64** (`runtime/build-wine.sh`) - the one people actually use. crossover 26.3 source + azur launcher's runtime patches + dxmt + Endfield_FineWine patches + my own edits. runs under rosetta. released as `wine-spN` / `wine-spN-lite`.
- **arm64** (`runtime/build-wine-arm64.sh`) - no rosetta, experimental. mach9's signed arm64 wine with my modules dropped in. runs at the title screen, nobody has really played on it yet. released as `wine-arm64-aN` prereleases.

## what's different from plain wine

- ACE anti-cheat bits in ntoskrnl (from Endfield_FineWine), plus an opt-in workaround for the tencent protection shell
- msync fixes, ue5 spawns a ton of worker threads
- game window that's hidden/covered stops rendering 100+ fps for nobody
- the hidden official launcher doesn't burn a cpu core while the game loads and doesn't get a second dock icon
- dualsense / ds4 / switch pro show up as xinput pads, with a small dead zone
- retina 60/120hz mouse bug, fullscreen dock popping up, installer showing -1B on external disks
- hot corners don't fire in fullscreen
- no more freezes and sound pops when the game starts a helper process, bigger audio buffer
- dxmt: game starts on d3d11, vram reported sanely on unified memory, waits for the gpu instead of burning two cores
- arm64: dx12 shaders are kept on disk between starts

full list with the env switches is in [docs/PATCHES.md](docs/PATCHES.md).

## where stuff is

- `runtime/build-wine.sh` - x86_64 build. every `silver_*` edit lives in here
- `runtime/build-wine-arm64.sh` - arm64 build. `check` tells you which patches still fit
- `runtime/release-wine-mac.sh` - publishes a tested build from my mac
- `runtime/symbolize-wine.sh` - turns `module+0xoffset` from a crash into function + line
- `runtime/test/` - small windows test programs i used while writing the patches
- `tools/arm64-bench/` - what i measure the arm64 build with
- `patches/` - the edits dumped as patch files so you can read them without running the script
- `docs/` - [PATCHES](docs/PATCHES.md), [BUILDING](docs/BUILDING.md), [ARM64](docs/ARM64.md), [RELEASES](docs/RELEASES.md)
- `.github/workflows/wine.yml` - manual fallback build, normally not used

## note about the launcher repo

releases still live in the launcher repo (`wine-spN` tags there) and the launcher downloads from there. `runtime/` over there stays until this repo fully takes over.

## license

scripts are MIT. a built package contains the Endfield_FineWine patches (GPL 3), so the package as a whole is GPL 3. `wine/SOURCES.txt` inside a package lists every source and checksum.
