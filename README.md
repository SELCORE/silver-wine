# Silver Wine

The Wine runtime of [Silver Palace Launcher](https://github.com/SELCORE/silver-palace-launcher), built
for Silver Palace on Apple silicon Macs.

| Variant | Script | Status |
|---|---|---|
| x86_64 (runs under Rosetta 2) | `runtime/build-wine.sh` | In use. CrossOver 26.3 source, the Azur runtime patches, DXMT, the Endfield_FineWine patches and Silver Palace's own edits. Released as `wine-spN` (and `wine-spN-lite`). |
| arm64 (no Rosetta) | `runtime/build-wine-arm64.sh` | Draft. Mach9's signed arm64 Wine (FEX, DXMT) with the Silver Palace modules put in. Not released. |

The header of each script says what it does, which patches go in and how to run it.

## Layout

- `runtime/build-wine.sh`: builds the x86_64 Silver Wine (`all`, or one step at a time).
- `runtime/build-wine-arm64.sh`: the arm64 draft (`check` reports which Silver patches fit the arm64 Wine).
- `runtime/release-wine-mac.sh`: publishes a tested build from the maintainer's Mac as a GitHub release.
- `runtime/symbolize-wine.sh`: names the function and line of a `module+0xoffset` crash address.
- `runtime/test/`: small test programs and tools used while making the patches.
- `.github/workflows/wine.yml`: a manual fallback build on a hosted Mac.

## Moving from the launcher repository

Until this repository is complete, the launcher keeps downloading the runtimes released in the
launcher repository (`wine-spN` tags there), and its `runtime/` folder stays as it is. Once the
launcher's download address points here, the copy there can go.

## License

The scripts are under the MIT License (`LICENSE`). A built package includes the Endfield_FineWine
patches, which are under the GNU GPL version 3, so a package as a whole is distributed under the GNU
GPL version 3; `wine/SOURCES.txt` inside it lists every source, patch and checksum.
