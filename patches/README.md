# patches/

Silver Palace's own changes as patch files, one per edit, in the order they are applied.

These files are **generated**. The source of each change is its function in
`runtime/build-wine.sh` (`silver_*`) or `runtime/build-wine-arm64.sh` (`arm64_*`). To change one,
change the function and export again; do not edit a patch file.

| Folder | Applies to | Made by |
|---|---|---|
| `x86_64/wine/` | CrossOver source with the base's patches and the Endfield_FineWine patches | `WORK=<new folder> runtime/build-wine.sh export-patches patches` |
| `x86_64/dxmt/` | DXMT with the base's DXMT patches | `runtime/build-wine.sh export-dxmt-patches patches` |
| `arm64/wine/` | Mach9's Wine fork at the pinned commit with the Endfield_FineWine patches of `ARM64_PATCHES` | `SILVER_EXPORT=$PWD/patches runtime/build-wine-arm64.sh patch` (after `fetch`) |

Each file starts with a short description and what it applies to; `git apply` and `patch -p1` skip
that header. The Endfield_FineWine patches themselves are not copied here: the scripts fetch them at
a pinned commit. What each patch is for: `docs/PATCHES.md`.
