# building (x86_64)

this is the released one (`wine-spN`). arm64 is in [ARM64.md](ARM64.md).

you need an apple silicon mac with rosetta, xcode (metal toolchain, for dxmt) and homebrew. the script builds its own x86_64 libs (gmp, nettle, gnutls, freetype, sdl2) and an llvm for dxmt's shader compiler, so the first run takes a long time. after that it reuses them.

    export WORK=~/silver-wine-build/work     # no spaces in the path!
    runtime/build-wine.sh all
    # steps if you want them one by one: prepare deps fetch configure build dxmt bundle package
    runtime/build-wine.sh package-lite       # optional, the ~56 MB low-spec package

you get `$WORK/out/silver-wine-cx<ver>-dxmt<ver>-<rev>.tar.xz` + `.sha256`. inside is one `wine/` folder with `.silver-wine` (name, rev, what's built in), `SOURCES.txt` and `share/licenses/`.

only changed an edit? `patch build bundle package`. changed a dxmt edit? `dxmt bundle package`. changed the Endfield patch list? `fetch` again, and a fresh tree needs `configure` again.

everything pulled from outside is pinned: base scripts by `AZUR_REV` + sha256 per file (`AZUR_FILES`), Endfield_FineWine by `ENDFIELD_REV` + the list in `SILVER_PATCHES`, crossover/dxmt/libs by version + sha256.

## trying it

`silverctl.sh install-runtime --from <tar.xz>` with the launcher installed. that marks the wine as custom so the launcher leaves it alone. plain `install-runtime` puts the default back.

## releasing

bump `SILVER_REV`, get it onto main as one commit, then on the mac:

    runtime/release-wine-mac.sh wine-spN --no-build     # publishes the archive already tested in $WORK/out
    runtime/release-wine-mac.sh wine-spN-lite

it refuses if the checkout isn't what's pushed, if the marker or license files are missing, or if a home folder path leaked into the archive. releases go to the launcher repo for now.

## crash addresses

`runtime/symbolize-wine.sh [--32] <standard package> module+0xoffset` gives function + line. lite has the same code at the same addresses, so use the standard package of the same rev.
