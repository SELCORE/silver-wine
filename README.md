# Silver Wine

The Wine runtime of [Silver Palace Launcher](https://github.com/SELCORE/silver-palace-launcher), built
for Silver Palace on Apple silicon Macs.

| Variant | Script | Status |
|---|---|---|
| x86_64 (runs under Rosetta 2) | `runtime/build-wine.sh` | In use, released as `wine-spN` and `wine-spN-lite`. CrossOver 26.3 source, the Azur runtime patches, DXMT, the Endfield_FineWine patches and Silver Palace's own edits. |
| arm64 (no Rosetta) | `runtime/build-wine-arm64.sh` | Experimental. Mach9's signed arm64 Wine (FEX, DXMT, vkd3d-proton) with Silver Palace's modules put in. Starts and opens the game window; not released. |

## What Silver Wine adds

- ACE (Tencent anti-cheat) support built into ntoskrnl, and an opt-in workaround for its protection shell
- msync fixes for UE5's many worker threads
- A covered or hidden game window stops drawing 100+ frames a second for nobody
- The hidden official launcher: no busy CPU core while the game loads, no second Dock icon
- DualSense, DualShock 4 and Switch Pro pads as XInput pads, with a dead zone
- Fixes for Retina refresh-rate changes, full-screen Dock and cursor, external-disk installs
- DXMT: the game starts on Direct3D 11, and graphics memory is reported sensibly on unified memory

Every change, its reason and its off switch: [docs/PATCHES.md](docs/PATCHES.md).

## Documentation

| | |
|---|---|
| [docs/PATCHES.md](docs/PATCHES.md) | every patch and edit: what, why, since when, switch, arm64 status |
| [docs/BUILDING.md](docs/BUILDING.md) | building, trying and releasing the x86_64 runtime |
| [docs/ARM64.md](docs/ARM64.md) | how the no-Rosetta build works, how to build it, what was tested |
| [docs/RELEASES.md](docs/RELEASES.md) | what each `wine-spN` changed |
| [patches/](patches/) | the edits as patch files (generated from the scripts) |

## Layout

- `runtime/build-wine.sh`: builds the x86_64 Silver Wine; holds every `silver_*` edit.
- `runtime/build-wine-arm64.sh`: the arm64 build (`check` reports which Silver patches fit the arm64 Wine).
- `runtime/release-wine-mac.sh`: publishes a tested build from the maintainer's Mac as a GitHub release.
- `runtime/symbolize-wine.sh`: names the function and line of a `module+0xoffset` crash address.
- `runtime/test/`: small Windows test programs and tools used while making the patches.
- `patches/`: generated patch files, for reading and review.
- `.github/workflows/wine.yml`: a manual fallback build on a hosted Mac.

## Moving from the launcher repository

Until this repository is complete, the launcher keeps downloading the runtimes released in the
launcher repository (`wine-spN` tags there), and its `runtime/` folder stays as it is. Once the
launcher's download address points here, the copy there can go.

## License

The scripts are under the MIT License (`LICENSE`). A built package includes the Endfield_FineWine
patches, which are under the GNU GPL version 3, so a package as a whole is distributed under the GNU
GPL version 3; `wine/SOURCES.txt` inside it lists every source, patch and checksum.
