# arm64 (no rosetta)

experimental. builds, starts, opens the game window on my mac (m5 pro, macos 27). out as prerelease `wine-arm64-a4`, the launcher has a switch for it (experimental tab).

## the idea

the game is an x86_64 windows exe so something always has to translate it. with the normal build rosetta translates everything: game, wine, dxmt. here wine/dxmt/vkd3d-proton are native arm64 and only the game's own code goes through FEX.

    x86_64 build                          arm64 build
    game (x86_64)                         game (x86_64)   <- fex translates just this
    wine + dxmt/d3dmetal (x86_64)         wine + dxmt + vkd3d-proton (arm64)
      ^ rosetta translates all of it
    macos / metal                         macos / metal

- x86_64 programs run as ARM64EC processes. wine's dlls are ARM64X, fex (`libarm64ecfex`) runs the program's x86 code. 32-bit stuff (the launcher's installers) goes through fex's wow64 side
- d3d -> metal translation is still there. d3d10/11 = dxmt, d3d12 = vkd3d-proton on mach9's vulkan driver
- **no d3dmetal.** apple only ships it as x86_64 PE files
- rosetta isn't needed (apple says it's mostly going away with macos 28)

## why mach9

built on [mach9](https://github.com/athei/mach9) (zlib): wine 12.0-rc2 with macos arm64 patches, fex, dxmt, vkd3d-proton, msync, sdl. pinned to v0.8.0, wine fork tag `mach9-v0.8.0`, bundle by sha256.

i can't ship my own loader. the wine loader needs the `com.apple.developer.cross-architecture-support` entitlement (4k pages, low reserved area, hardware TSO for fex) and macos only honours that through the signing team's provisioning profile. so the package is mach9's signed bundle with the modules my patches touch swapped in: `kernel32`, `kernelbase`, `ntdll`, `ntoskrnl.exe`, `winebus.sys`, `winemac.drv`, `wineserver`, since a3 also dxmt and since a4 the vulkan driver. built from the same wine commit with mach9's own build scripts. the loader takes them because library validation is off. `codesign --verify` on `wine.app` fails afterwards, that's expected, wine still runs.

## building

apple silicon mac, macos 27, xcode.

    export WORK=~/silver-wine-build/work-arm64     # own folder, ~15 GB
    runtime/build-wine-arm64.sh fetch              # mach9 bundle + scripts, wine source
    runtime/build-wine-arm64.sh tools              # llvm-mingw (no sudo), brew formulae, checks
    runtime/build-wine-arm64.sh patch
    runtime/build-wine-arm64.sh build              # ~20 min on an m5 pro
    runtime/build-wine-arm64.sh dxmt               # own dxmt with the getdata + vram edits
    runtime/build-wine-arm64.sh mesa               # vulkan driver with the shader store, ~1 min (DEVELOPER_DIR=xcode if the command line tools are selected)
    runtime/build-wine-arm64.sh install
    runtime/build-wine-arm64.sh package            # $WORK/arm64/out/silver-wine-arm64-mach9-<ver>-<rev>.tar.xz

if it complains about the sdk being too old, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

`build` runs mach9's `build-wine.sh`, which dies at the fex staging step if `/usr/local` belongs to root. that's fine and the script accepts it, fex/vkd3d come from mach9's bundle anyway.

`check` only needs git, curl and patch (works on linux too) and says which patches fit.

## tested so far (2026-12-19, m5 pro, macos 27)

- `wineboot -i`, `cmd /c ver`, `reg query` work (windows 10.0.19045)
- x86_64 and i686 test exes (threads, GetProcAddress, float) give correct results
- winebus starts its sdl loop, sdl loaded from the bundle (no pad plugged in though)
- tpshell: client exe name + `WINE_SILVER_TPSHELL=1` gets the `cc` stub, with 0 or any other exe it gets the real ntdll address
- winemine opens and closes
- the game, one 80 second run, tpshell off: window after 24.3 s (x86_64 build: 15.4 s), 3600x2338, no crash, ~113-120 fps at the 120 cap on a loading/title screen, cpu 308-338 %, 2.2 GB ram. it rendered through d3d12 (vkd3d-proton) with dx=auto

a3 (2026-12-20): `package` now makes the release archive by itself (home path scrub, ad hoc re-sign, source notes + patches, no owner names). local only, not published.

- wine.app is byte for byte the a3t build that ran the title screen
- title screen on dx11, cpu: edits off 301 / 293 %, on 138 / 140 %. dx12 377 % (one run on a busy mac, so don't trust it much)
- both source patches apply to clean checkouts of their base commits
- wineboot, cmd 64/32 bit, 7 dxmt smoke cases on x86_64 + i686, getdata and yield tests ok. vram and fullscreen_dock not tested
- `nvext=true` for the game exe name loads nvngx/nvapi64, other exes don't get it. dlss in the game not tried

a4 (2026-12-20): a3 + our own kosmickrisp (`patches/arm64/mesa`). published. the driver is the only binary that differs from a3.

- why: on dx12 the game bakes shaders all the time, and at every start the driver redid SPIR-V -> MSL for everything baked so far. now it keeps the result on disk
- title screen, dx12, 3 min each, test build with the slow zlib level (and one mesa commit newer, gpu hang handling only): time above 600 % cpu at the start 65 s -> 5 s, game cpu time 1132 -> 561 s. fps the same (95 / 92), new shaders still bake. the very first start was heavier (95 s)
- a4 itself uses the fastest zlib level. 850 shaders from the game: 24 cpu-s without the store, 24 while filling it (slow level: 32), 0.5 from it. files ~20 % bigger. not run in the game yet
- same pixels with the store off, filling, on and with damaged files (vs/ps/gs/cs, no tessellation)

it's off unless `MESA_SHADER_CACHE_DIR` is set. the launcher (0.4.3+) sets:

    MESA_SHADER_CACHE_DIR=<data folder>/cache/kosmickrisp    # made if missing; the files go into mesa_shader_cache in it
    MESA_SHADER_CACHE_MAX_SIZE=1024G                         # so no real limit. mesa's default is 1G, the test clone was past that

clearing = the launcher's clear button, or delete that folder while the game is closed. worth doing when the wine version changes, the old driver's files are never read again.

the tools for these numbers are in `tools/arm64-bench`.

don't know yet: longer real play, in-game speed vs x86_64, controllers, dlss, what ACE thinks about running under fex. everything above is the title screen.

a5 (2026-12-20): a4 + two keyboard fixes, `winemac.so` is the only binary that differs from a4.

- why: WASD did nothing in the game on a4 while the mac's input source was korean. `MapVirtualKey` gave ㅈ ㅁ ㄴ ㅇ there, the x86_64 wine has a patch for that and arm64 didn't
- small test exe (64 + 32 bit) with korean on: a4 ㅈ ㅁ ㄴ ㅇ, a5 W A S D. all 262 layouts macos ships went through the patched function outside wine, see PATCHES.md
- programs can't switch the mac's input source anymore (read and built, not tried at runtime)
- not played yet. if the game window has an input context, imm32 may still take the letters while an input method (korean, japanese, chinese) is on

## todo

- port `silver_hidden_pacing`, `silver_launcher_dock`, `silver_fullscreen_corners`, `silver_audio_cushion`, `silver_spawn`, stage1-macos/0004, misc/0011 and the rest of ace-core
- port `silver_dxmt_timestamp` (dxmt itself is built here now: `dxmt` step, getdata + vram edits)
- mach9 signs its PE files with a build key, my swapped modules are unsigned

## trying a package

never point it at the prefix you actually play in. make a copy of the launcher's data folder (`cp -cR` = apfs clone, cheap) and `SILVER_HOME=<copy> silverctl.sh install-runtime --from <tar.xz>`, engine `dxmt`.
