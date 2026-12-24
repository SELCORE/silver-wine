# patches

my edits as patch files, numbered in the order they get applied.

these are generated, don't edit them by hand. the real source is the `silver_*` functions in `runtime/build-wine.sh` (and `arm64_*` in `build-wine-arm64.sh`). change the function, then export again:

    WORK=<some new folder> runtime/build-wine.sh export-patches patches     # x86_64/wine
    runtime/build-wine.sh export-dxmt-patches patches                       # x86_64/dxmt
    SILVER_EXPORT=$PWD/patches runtime/build-wine-arm64.sh patch            # arm64/wine (after fetch)
    runtime/build-wine-arm64.sh export-dxmt patches                         # arm64/dxmt

- `x86_64/wine` goes on top of crossover source + base patches + Endfield_FineWine patches
- `x86_64/dxmt` goes on top of dxmt + the base's dxmt patches
- `arm64/wine` goes on top of mach9's wine fork + the Endfield patches listed in `ARM64_PATCHES`
- `arm64/dxmt` goes on top of mach9's dxmt
- `arm64/upstream` is applied before the edits above (wine and dxmt). fixes from other projects, not generated: the first lines of each file name the source, commit and license
- `arm64/own` is applied after the edits (wine and dxmt), `arm64/fex` on top of athei's FEX. our own fixes, written by hand, no edit function
- `arm64/mesa` goes on top of mach9's mesa at `MESA_KK_REV`. written by hand too, the `mesa` step applies the files as they are. empty since a6-beta15 (upstream has the disk cache now), so the folder isn't in the repo until there is a patch again

apply with `patch -p1` or `git apply`, the text at the top of each file is skipped. the Endfield patches aren't copied here, the scripts fetch them at a pinned commit.
