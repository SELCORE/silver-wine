# Building the x86_64 Silver Wine

The released runtime (`wine-spN`). For the arm64 build see `docs/ARM64.md`.

## Requirements

An Apple silicon Mac with Rosetta 2, Xcode (the Metal toolchain for DXMT), Homebrew. The script
builds its own x86_64 libraries (GMP, Nettle, GnuTLS, FreeType, SDL2) and LLVM for DXMT's shader
compiler, so the first build is long; later builds reuse them.

## Steps

```bash
export WORK=~/silver-wine-build/work     # no spaces in the path
runtime/build-wine.sh all                # or one step at a time:
#   prepare deps fetch configure build dxmt bundle package
runtime/build-wine.sh package-lite       # optional: the 56 MB low-spec package from the packed one
```

Output: `$WORK/out/silver-wine-cx<ver>-dxmt<ver>-<rev>.tar.xz` and its `.sha256`, one folder `wine/`.
Inside: `wine/.silver-wine` (name, revision, what is built in), `wine/SOURCES.txt` (every source,
patch and checksum), `wine/share/licenses/`.

After changing only an edit: `patch`, `build`, `bundle`, `package`. After changing a DXMT edit:
`dxmt`, `bundle`, `package`. To change the Endfield patch set: `fetch` again (a new tree needs
`configure` again).

## Pins

Everything that comes from elsewhere is pinned and checked:

| What | Where it is pinned |
|---|---|
| Base scripts and patches (azur-promilia-launcher) | `AZUR_REV` and a sha256 per file in `AZUR_FILES` |
| Endfield_FineWine | `ENDFIELD_REV`, the patch list in `SILVER_PATCHES` |
| CrossOver source, DXMT, libraries | version and sha256 in the base script and in `build-wine.sh` |

## Trying a build

With the launcher installed: `silverctl.sh install-runtime --from <tar.xz>`. That marks the Wine as
custom, so the launcher does not replace it by itself; plain `install-runtime` puts the default back.

## Releasing

Bump `SILVER_REV`, land the change on `main` as one commit, then on the Mac:

```bash
runtime/release-wine-mac.sh wine-spN --no-build     # publishes the tested archive in $WORK/out
runtime/release-wine-mac.sh wine-spN-lite
```

The script refuses unless the checkout equals the pushed branch, the archive has its marker and
license files, and no home folder path is left in it. Releases are published in the launcher
repository for now (the launcher downloads from there); see `docs/RELEASES.md`.

## Reading a crash address

`runtime/symbolize-wine.sh [--32] <standard package> module+0xoffset` names the function and line.
The lite package has the same code at the same addresses, so use the standard package of the same
revision.
