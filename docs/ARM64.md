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
- **no d3dmetal.** older gptks only had it as x86_64 PE files. gptk 4.0 beta 4 also has an arm64 one (ARM64X `d3d11`,
  `d3d12`, `dxgi`, `nvapi64` and an arm64 slice in `D3DMetal` and `libd3dshared`, READ from the file headers 2026-12-29).
  it draws: `runtime/test/arm64-compare.sh` with `D3DMETAL=` on one side, off screen, a6-beta19, M5 Pro, 2026-12-30, 3 rounds, every case right on both
  sides. MEASURED against vkd3d-proton: many small command lists and submits 5 to 10 times faster (passes 0.96 against
  10.1 ms), shader heavy work the same, one case of many draws 2.2 times slower (6.8 against 3.1 ms), adapter shown as amd.
  no game was started with it, and it is not in a package
- rosetta isn't needed (apple says it's mostly going away with macos 28)

## why mach9

built on [mach9](https://github.com/athei/mach9) (zlib): wine 12.0-rc2 with macos arm64 patches, fex, dxmt, vkd3d-proton, msync, sdl. pinned to v0.8.0, wine fork tag `mach9-v0.8.0`, bundle by sha256.

i can't ship my own loader. the wine loader needs the `com.apple.developer.cross-architecture-support` entitlement (4k pages, low reserved area, hardware TSO for fex) and macos only honours that through the signing team's provisioning profile. so the package is mach9's signed bundle with the modules my patches touch swapped in: `kernel32`, `kernelbase`, `ntdll`, `ntoskrnl.exe`, `winebus.sys`, `winemac.drv`, `wineserver`, since a3 also dxmt, since a4 the vulkan driver and since a6 fex. built from the same wine commit with mach9's own build scripts. the loader takes them because library validation is off. `codesign --verify` on `wine.app` fails afterwards, that's expected, wine still runs.

## building

apple silicon mac, macos 27, xcode.

    export WORK=~/silver-wine-build/work-arm64     # own folder, ~15 GB
    runtime/build-wine-arm64.sh fetch              # mach9 bundle + scripts, wine source
    runtime/build-wine-arm64.sh tools              # llvm-mingw (no sudo), brew formulae, checks
    runtime/build-wine-arm64.sh patch
    runtime/build-wine-arm64.sh build              # ~20 min on an m5 pro
    runtime/build-wine-arm64.sh dxmt               # own dxmt with the getdata + vram edits
    runtime/build-wine-arm64.sh fex                # newer fex than mach9's bundle (since a6)
    runtime/build-wine-arm64.sh mesa               # vulkan driver with the shader store, ~1 min (DEVELOPER_DIR=xcode if the command line tools are selected)
    runtime/build-wine-arm64.sh install
    runtime/build-wine-arm64.sh package            # $WORK/arm64/out/silver-wine-arm64-mach9-<ver>-<rev>.tar.xz

if it complains about the sdk being too old, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

`build` runs mach9's `build-wine.sh`, which dies at the fex staging step if `/usr/local` belongs to root. that's fine and the script accepts it. vkd3d comes from mach9's bundle, fex from the `fex` step, which stops at the same point and takes its two dlls from the build folders. the same steps on mach9's own fex commit gave the bundle's dlls except 6 bytes in the header, so it's the same build.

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

    MESA_SHADER_CACHE_DIR=<data folder>/cache/kosmickrisp    # made if missing; the files go into mesa_shader_cache in it (mach9_shader_cache from a6-beta15 on)
    MESA_SHADER_CACHE_MAX_SIZE=1024G                         # so no real limit. mesa's default is 1G, the test clone was past that

clearing = the launcher's clear button, or delete that folder while the game is closed. worth doing when the wine version changes, the old driver's files are never read again.

the tools for these numbers are in `tools/arm64-bench`.

don't know yet: longer real play, in-game speed vs x86_64, controllers, dlss, what ACE thinks about running under fex. everything above is the title screen.

a5 (2026-12-20): a4 + two keyboard fixes, `winemac.so` is the only binary that differs from a4.

- why: WASD did nothing in the game on a4 while the mac's input source was korean. `MapVirtualKey` gave ㅈ ㅁ ㄴ ㅇ there, the x86_64 wine has a patch for that and arm64 didn't
- small test exe (64 + 32 bit) with korean on: a4 ㅈ ㅁ ㄴ ㅇ, a5 W A S D. all 262 layouts macos ships went through the patched function outside wine, see PATCHES.md
- programs can't switch the mac's input source anymore (read and built, not tried at runtime)
- not played yet. if the game window has an input context, imm32 may still take the letters while an input method (korean, japanese, chinese) is on

a6-beta2 (2026-12-21): a5 + `silver_dxmt_encoder_hold` + fixes from other projects. stability only, don't expect more fps. not played yet.

| from | commit | license | what |
|---|---|---|---|
| athei/dxmt | 6bf11f6 | LGPL 2.1 | with nvext on, the display adapter also reports an nvidia driver version |
| athei/dxmt | adfe801 | LGPL 2.1 | keyed mutex event could be used after it was freed |
| athei/dxmt | bbf9ddf | LGPL 2.1 | a released resource lives until the next commit, not freed under a late call |
| athei/dxmt | 34473a5 | LGPL 2.1 | textures opened from a shared handle were never freed |
| athei/mesa | a5f6a8e | MIT | a gpu command buffer that never ends loses the device after 10 s instead of waiting forever |
| athei/FEX | 9d3a469 | MIT | code on a page that was patched in place could keep running the old version |
| athei/FEX | a51beb1 | MIT | only raises the version of its (unused) disk cache |
| athei/wine | b0de031, the missing part | LGPL 2.1+ | a thread killed inside a unix call at exit could trap (mach9 issue 380) |
| athei/wine | beaabdf | LGPL 2.1+ | Sorting\Ids key is opened once at startup |
| Endfield_FineWine | patches/dxmt 0010 at 1731f43 | GPL 3 | tessellation workload counter is cleared once per group. changes dxmt's shader cache key, so dx11 shaders are made again once |

wine and Endfield ones are files in `patches/arm64/upstream`, the rest is `DXMT_REF`, `MESA_REV`, `FEX_REF`. looked at and left out: athei/wine 2167532 (changes the server protocol, every module would have to be swapped), 1c1b9bd (needs a newer compatdb), Endfield dxmt 0011, 0012 (don't apply), 0013 (workaround for another game), 0020 (white screen when a swap chain is made again on the same window. not possible here: mach9 gives every dxmt swap chain a view of its own).

checked without the game (m5 pro, macos 27, throwaway prefixes, a5 next to it):

- wineboot, cmd 64/32 bit, 14 dxmt smoke cases, getdata, yield and WASD tests ok
- mach9's newest fex test (64 + 32 bit, disk cache off and on): a6-beta2 passes, a5 fails `validated_page_below`, so that stale code bug was real on a5
- dx12 test pictures are the same as on a5 with the shader store off, filling and on. compile time for new shaders is the same too
- 300 processes that exit while their threads are busy: all clean, but on a5 too, so this doesn't prove the exit fix does something. the dxmt and gpu timeout fixes had no test that shows the bug either
- not tried: the force quit fix on arm64, any real play

a6-beta3 (2026-12-21, on the beta server, not played yet): a6-beta2 +

- `arm64_hidden_pacing` - same as `silver_hidden_pacing`, a window nobody can see draws at most 60 fps. written again for this winemac, it asks macos for the window's occlusion state. a window macos never said anything about isn't slowed down. `WINE_SILVER_HIDDEN_FPS`, 0 = off
- `silver_audio_cushion` - the x86_64 edit, now also knows this wine's second output path (one buffer per channel)
- Endfield_FineWine patches/runtime 0033 at 1731f43 (GPL 3) - switching back to the game re-reads the displays only when they changed. `FINEWINE_DISPLAY_RESYNC=always` = old way
- Endfield_FineWine patches/runtime 0075 at 1731f43 (GPL 3) - `InternetGetConnectedState` keeps its answer for a second. no idea if this game calls it

0159 of the same set (msync, skip wakes nobody waits for) doesn't apply and would need a port.

checked without the game or a window: everything a6-beta2 passed, plus a program that writes silence late (buffer 60 ms instead of 32, the gaps show up in the `silver-audio:` lines) and Endfield_FineWine's netstate.c (2000 calls in ~0 us each after the first). not checked: the hidden window pacing and the display re-read (need a window), whether the fade really stops the clicks, whether the game calls InternetGetConnectedState at all

a6-beta4 (built and tested on one mac, not released, not played): a6-beta3 + a newer FEX, nothing else. stability, not fps.

| from | commit | license | what |
|---|---|---|---|
| athei/FEX | b361154 | MIT | a thread spinning in a loop like `pause; cmp; je` never got to a suspend check, so `ExitProcess` and `GetThreadContext` waited for it forever. now every backward jump checks |
| athei/FEX | fec9740 | MIT | code patched through a second mapping of the same memory. does nothing here: it needs a wine that knows `MemoryWineSharedWrite`, ours says no and FEX goes on as before |
| athei/FEX | 0d4222b | MIT | disk cache version again (the same number as a51beb1 had) |

- the hang is real on a6-beta3: a small program with one such thread never exits, 64 and 32 bit. no idea if the game has a loop like that
- a6-beta4 fixes it: the same program exits, `GetThreadContext` answers, and FEX's own suspend_loops test passes (it hangs or fails on a6-beta3), 64 and 32 bit
- speed against a6-beta3, 5 rounds taking turns, medians: most tests within 2%. slower: tiny nested loops 7%, `repe scasb` 30% (64 bit), many small calls 12-16% (noisy), 32 bit sse 8%. some load/store tests came out much faster, but those jump between two speeds on their own, so that's not a win
- known problem, not fixed here: when many processes start at the same moment the wineserver can throw away another process's port message and wait forever, then everything stops. a6-beta3 does it too, the code is the same since mach9 v0.8.0. wine fixed it (ccb929c, 079aa87)
- only the two FEX dlls change. mach9's unix halves still fit, that code is the same
- same disk cache version, other code: whoever set `FEX_DISKCACHE=1` on a6-beta2/3 should empty `AppData/Local/fex-emu/DiskCache` once. it's off by default
- left out: FEX-Emu 74270a7 (32 bit, suspended while holding a lock). doesn't apply, and athei's fork already handles that case its own way (a3d06b6)

a6-beta5 (built and tested on one mac, not released, not played): a6-beta4 + two wine commits. stability, not fps.

| from | commit | license | what |
|---|---|---|---|
| wine | ccb929c | LGPL 2.1+ | the port lookup doesn't leave an old error behind when it worked |
| wine | 079aa87 | LGPL 2.1+ | when several processes start at the same moment, the server keeps the port messages of the others instead of throwing them away. that was the hang from the a6-beta4 notes |

a6-beta6 (2026-12-22, on the beta server, not played yet): a6-beta5 + what came out of breaking it on purpose with small test programs, 64 and 32 bit, no window. stability, not fps.

| where | what was wrong |
|---|---|
| `patches/arm64/fex` | freeze when threads start and end at the same time |
| `patches/arm64/fex` | single step skipped the instruction after a `ret` |
| `patches/arm64/fex` | dividing by zero (or a result that doesn't fit) didn't raise the exception |
| `arm64_guard_above_stack` | a guard page right above the stack broke exceptions |
| `own/dxmt/0001` | dx11 occlusion queries sometimes said 0 for something visible (64 bit) |
| `own/wine/0001` | a program couldn't handle its own stack overflow, the thread just died |
| `own/wine/0002` | the stack of a thread killed with `TerminateThread` was never freed |
| `own/wine/0003` | debug registers of 64 bit threads always read 0 |
| `upstream/wine/0007` | athei/wine, LGPL 2.1+: code changed through a second mapping of the same memory kept running the old version |

- no idea if the game runs into any of these
- checked without the game: 39 small tests + 12 dx11/dx12 ones + files, sockets, registry, timers and silent audio, 64 and 32 bit, 3 runs each. 200 exits, 16 rounds of many processes starting at once. dx12 test pictures are the same as on a6-beta5
- speed: the same as a6-beta5 within the noise, only the first use of new code is 1.6% slower
- 28 KB less of each stack is usable, wine keeps it for the overflow handler
- still open: hardware breakpoints don't fire in 64 bit code. a killed 64 bit thread gives its stack back but not fex's own memory for it. `SetThreadStackGuarantee` above 32 KB still gives about 32 KB


a6-beta7 (2026-12-22, built and tested on one mac, not uploaded, not played): a6-beta6 + the next round of breaking it on purpose, and a newer kosmickrisp. stability and dx12 memory, not fps.

| where | what was wrong |
|---|---|
| `own/dxmt/0002` | 32 bit dx11: a copy from the gpu sometimes never arrived, the program read old memory. metal now and then refuses a no-copy buffer on a heap block. old bug, plain mach9 v0.8.0 has it too (4 in 80 runs) |
| `patches/arm64/fex` 0004 | a 64 bit thread suspended right before it entered native code crashed when its registers were written back |
| `patches/arm64/fex` 0005 | a 64 bit thread killed with `TerminateThread` left fex's malloc heap behind: 300 kills, 151 GB of address space and 3.3 GB committed. now 0.5 GB and 0.7 GB, like threads that end themselves |
| `own/wine/0003` | debug registers set on a thread that hadn't started yet were lost |
| `MESA_REV` | athei/mesa 6ecb972: about half the memory per dx12 pipeline (400 pipelines: +246 to +325 MB instead of +493 to +556 MB) |

- no idea if the game runs into any of these
- the 32 bit dx11 fix: 200 of 200 runs clean, a6-beta6 at the same time 92 of 100. all 12 dx11/dx12 tests pass, 64 and 32 bit
- checked without the game: 39 small tests (6 runs each, both archs), 12 dx11/dx12, files/sockets/registry/timers/audio, the hardware tso set. 1041 of 1044 passed. the 3 misses were `timeouts` (a 14 ms wait took 0.5 to 1 s) while everything ran at once; not seen again in 40 runs alone and 40 under the same graphics load, a6-beta6 neither
- killing a thread while it is still in `DLL_THREAD_ATTACH` leaves the loader lock held and the process can't exit. windows does the same, it's not a bug here, but tests must only kill running threads
- still open: a killed 64 bit thread still leaves about 2 MB committed in wine itself. hardware breakpoints in 64 bit code. hardware tso kept on during short syscalls is not in this package (the speed gain didn't show up clearly when measured again)

a6-beta10 (2026-12-23, built and tested on one mac, game start checked on a copy of the data folder, not played): a6-beta9 + five wine fixes from the stress rounds.

| where | what was wrong |
|---|---|
| `own/wine/0006` | a thread killed while it held a wait-on-address queue lock left it taken, and the next waiter at that address hung |
| `own/wine/0007` | a name too long for macos was cut short or failed with the wrong error. now `ERROR_FILENAME_EXCED_RANGE` (206), like windows |
| `own/wine/0008` | timed waits could end late |
| `own/wine/0009` | small blocks (1-4 KiB) had no low fragmentation heap. 4 threads allocating and freeing: 2.6 M calls/s on a6-beta9, 250 M on a6-beta10 |
| `own/wine/0010` | a thread killed inside an ntdll mutex or malloc/free left it locked |

- checked without the game: s1 (all but `dual`, which is open again since a6-beta9), dx11/dx12, input, the hardware tso set, suspend/apc/abandoned mutexes/exit waits/named pipes/shared mappings/killed waiters, many killed threads, `arm64-shw` (1.07 and 0.94)
- file and path calls cost the same as a6-beta9 (5 runs each, within 1-2%)
- game start on a copy of the data folder, 3 minutes: first pipeline lines at +24 s, metal compiler 700-930%, game cpu ~380%, memory steady, like a6-beta3 and a6-beta9
- still open: `killwake` in 32 bit (also on a6-beta8 and a6-beta9)

a6-beta9 (2026-12-23): a6-beta8 without `upstream/wine/0007` (the MemoryWineSharedWrite answer). nothing else changes.

a6-beta6 to a6-beta8 started the game at 1 to 2 fps from its first frame and never got to its shader work. found with game starts on a copy of the data folder, one per build (time from the swapchain to the first pipeline lines, metal compiler cpu, game cpu):

| build | first pipeline lines | metal compiler | game cpu |
|---|---|---|---|
| a6-beta3 | +24 s | ~970% | ~340% |
| a6-beta6, a6-beta8 | none in 75 s | 0% | ~180% |
| a6-beta8 with a6-beta3's fex dlls | +24 s | ~930% | ~360% |
| a6-beta8 with a6-beta5's fex dlls | none in 75 s | 0% | ~180% |
| a6-beta9 | +24 s | ~660-980% for 150 s | ~360% |

- the fex in a6-beta4 (athei fec9740) checks the code of section views another mapping can write, before every block runs, until the process flushes such a view. it only does that when wine answers MemoryWineSharedWrite, which our 0007 did from a6-beta6. the game never flushes one
- without the answer fex treats these views as on a6-beta5 and before: code patched through a second mapping without FlushInstructionCache can run stale again. nothing we know needs that
- the test that would have caught it without the game: `runtime/test/arm64-shw.c` (small functions run from a never-flushed view of a section without a file). a6-beta8 1.30x slower than private memory, a6-beta5 and a6-beta9 1.04-1.08x. the earlier two-mapping test flushed once at its start, which turns the checks off
- a6-beta3's mesa (a6-beta6 has the same driver file) and the rest of wine are not it: a6-beta6 is slow with a6-beta3's driver, a6-beta8 is fast with only the fex dlls swapped

a6-beta8 (2026-12-22, built and tested on one mac, not played): a6-beta7 + three wait fixes from the next round. stability only, same speed.

| where | what was wrong |
|---|---|
| `own/wine/0004` | msync: `WaitForMultipleObjects` with wait-all on a mutex whose owner had exited never returned, not even at its timeout (6 of 6 runs hung, plain mach9 too). now it returns abandoned |
| `own/wine/0004` | msync: wait-any on two handles of the same object reported the second one (41 to 426 times in 100000 waits); windows reports the first. now 0 |
| `own/wine/0005` | a thread killed while it waited in a condition variable, an srw lock or `WaitOnAddress` crashed the next thread that waited at that address. its wait entry was on its stack, which 0002 frees since a6-beta6. the entries are now in memory of their own. a6-beta7 crashed in 6 of 6 runs, now 40 of 40 clean per arch |
| build | mach9's own mesa is pinned to `MESA_REV`; its default branch moved and a rebuild picked up a newer mesa. same mesa as a6-beta7 |

- no idea if the game runs into any of these
- checked without the game: the beta7 set (s1 468 of 468, dx11/dx12 96 of 96 with the same pictures, i1 64 of 64, the hardware tso set 56 of 56), and new ones: suspend, apc, abandoned mutexes across processes, waits at exit, named pipes, shared mappings, 2 runs each, both archs, all clean. killed waiters 40 runs per arch, 200 exits, 6 rounds of many processes starting at once (as fast as a6-beta7)
- old, still open (plain mach9 has it): killing threads that wait in a condition variable or at an address while another thread keeps waking them can leave the waking thread stuck. windows doesn't promise anything when a thread is killed there either
- dropped: hardware tso kept on during short syscalls. measured again with care, between -3.6% and +0.6%, no clear gain

a6-beta12 (source only on this branch, no release, not played yet):
- fex 0010: with `FEX_PROFILESTATS=1` a program hung once it had about 40 threads (the stats memory can't grow on macOS). manythr 200 threads 0/3 -> 3/3 on both archs. only the DLL half: the package keeps mach9's unix half, so threads past the first page get no stats slot. open: 32-bit 1000-thread runs hung at exit 3 of 39 times with it, 0 of 36 with a unix half that sizes the object up front (not significant, only with the variable set)
- own/wine 0014: a thread killed while win32u held one of its locks or was in malloc no longer hangs every other drawing thread. g7 0/12 -> 12/12 in 20 s runs, but those were short (the test processes were throttled then); g7 counted time, not kills. with a fixed number of kills (`runtime/test/gdi-kill-probe.c`, 18000) 0014 alone still hangs in most 64-bit runs: the rest is winemac's lock, own/wine 0017. gs7 records and pixels the same. costs about 13% on 64-bit GDI object churn (gs7), 32 bit no clear change; message path not measured yet
- own/wine 0015: a thread killed in a unix call (vulkan, d3d12, dxmt...) blocked the server's signals in every other thread, because macos's longjmp restores the saved mask with sigprocmask, which sets it for the whole process. other threads then ignored suspends; under fex the exit (`TerminateProcess`, which suspends each thread first) hung. `runtime/test/arm64-kill-unixcall.c`, same source with and without: x86_64 exit hangs 6/8 -> 0/8, dx11 through dxmt 6/6 -> 0/6, i686 3/6 -> 0/6, native arm64 stuck suspends 6/10 -> 0/10, the lazy d3d12 killbind 8/8 -> 0/8. a6-beta3 and a6-beta9 have it too (mach9's code). `longjmp-mask-macos.c` shows the mask change on plain macos
- own/wine 0016: the same jump in the unix-side `__TRY` (`include/wine/unixlib.h`) and the segv handler: each fault caught there (buffer checks, `NtReadVirtualMemory`, win32u font and dib code) unblocked the server's signals in every thread, in the middle of their server calls too. `runtime/test/try-fault-suspend.c`: x86_64 wrong server replies in 6/6 runs -> 0/6, native arm64 hangs 6/6 -> 0/6. the x86_64 build has the same `__TRY`
- own/wine 0017: the same for winemac.so, which 0014 didn't cover: every new memory DC takes winemac's `device_data_mutex`, and a drawing thread killed inside it hung `CreateCompatibleDC` in every thread. `runtime/test/gdi-kill-probe.c` (verdict after a fixed number of kills, prints where the probe stopped and which calls still work): x86_64 hangs 5/6 -> 0/6, i686 5/12 -> 0/12, with 0014 in both
- left out: the x86_64 build's silver_kill_in_thread_init (a thread killed while starting up kept the loader lock). on arm64 mkill n passes 12 of 12 without it, both archs, so there is nothing to fix here yet. port it only with a test that fails first
- left out: silver_wow64_redirect_env. it changes CrossOver's WINEWOW6432BPREFIXMODE lookup, which mach9's wow64 doesn't have
- checked without the game on the built package: the regression set passes (s1, g1, i1, the hardware tso set, kills, quit 200 of 200, storm, killwake, killbind, gdi-kill-probe 6 of 6 per arch, try-fault-suspend, manythr all 8 kinds), the package checks pass. what failed: the kill-unixcall hangs below, and one of 3 timed 32-bit g7 runs (not looked into yet)
- the exit hang after a kill in a unix call (looked into 2026-12-24 on a6-beta13): not a wine bug. the killed thread sometimes dies while it owns the process heap's lock (`TerminateThread` lands inside dxmt's buffer create or release, which allocate there). windows leaves that lock owned too, and every later user of the process heap then waits forever. how it was shown (`runtime/test/arm64-kill-unixcall.c`, `KILL2_MARK=1`, markers in a file-backed mapping that needs no server call): a watcher thread made before the kill probes what still works. in every hang with a watcher line (6 of 6, later 15 of 15) syscalls, events, server calls, `VirtualAlloc` and a private heap work, only the process heap blocks, and its lock at +0xd0 is owned by the dead thread (recursion 1). a healthy run shows no such owner
- 5 of the first 25 hangs had no watcher line at all. with the watcher made ready before the kill and three more rounds (560 runs): 15 hangs, 0 without one, every one with the lock owned by the dead thread (MEASURED). so the silent ones were most likely the watcher's own start (dll attach calls use the process heap) blocked on the same lock
- how often, x86_64 mode 8 (the dxmt buffer case): 0 of 64 on one lane, 2 of 160 with 4 lanes at once, 6 to 16 of 160 with `DXMT_USE_DEFAULT_METAL_CACHE=1` (the launcher doesn't set it). the old "4 of 16 in the full regression" were most likely the same thing under load
- what wine owes is that the process can still exit with such a lock left over. in the code that should hold: ntdll's critical-section wait returns at once once the process is shutting down (`RtlpWaitForCriticalSection`, `process_detaching`), and `RtlExitUserProcess` ends the other threads before the dll detach calls run (READ, not measured). measured so far: `KILL2_8A=1` exits straight after the kill and 400 of 400 runs exited with the code (x86_64 modes 1, 6 and 8, i686 6, arm64 1 and 6, 4 lanes). that does not prove the duty: the runs didn't record whether a lock was left, and that version read its switch with `GetEnvironmentVariableA` after the kill, which allocates from the process heap. fixed in the test since (switch read before the kill, per-run scan, the scan steps by pointer size so it finds the lock on i686 too), and a deterministic case added: mode 9 kills a thread that holds the heap's lock (`HeapLock`), so every run meets the case; mode 10, the same without the lock, is the scan's negative control. run on a6-beta13 (2026-12-24, 10 runs per arch and mode): every mode 9 run found the lock left and still exited with 42, every mode 10 run found none and exited with 42 (MEASURED)
- not known: whether the game ever kills its own threads like this. the launcher's force quit kills the whole process, which doesn't go through any of this
- known problem, not fixed: 32-bit runs with 1000 threads hang at exit 4 of 40 times without the stats variable. the shipped a6-beta11 does the same (4 of 40), so it's older than this build

a6-beta13 candidate (source only, no release): the slow start

the 1-5 fps for the first minutes after the title came from fex, not the gpu. measured in a copy of the game with counters in fex (the player's own install untouched), each start about 1-4 minutes:

| start | what | fex code | title |
|---|---|---|---|
| 4 | a6-beta11, warm | new 128 MB code buffers 3-7 a minute in waves, up to 142 alive | first frame at +121 s, then 1-5 fps with short 30-46 spurts |
| 6 | a6-beta11, buffer-fill fix on | 86-88% of instructions checked, 181 host bytes each against 11 unchecked, 1.2 GB unique code, 206 buffers in 2 minutes | stopped by the test's memory limit before frames |
| 7 | the same with the shared-write answer ignored, one 512 MB buffer | 19 bytes per instruction, one buffer, 203 MB unique code, translation done after about 20 s | stopped by the test's memory limit before frames |
| 8 | start 7 again | the same, 211 MB at +60 s | first frame at +35 s, 43-61 fps in the first minute; the mac was short of memory in this start and the test's swap limit stopped it at +70 s |
| 11 | start 7 again, more free memory, 280 s | the same, 209 MB, nothing new after +30 s | first frame at +25 s, 117-118 fps (the 120 Hz display limit), gpu about 6 ms a frame, the game's memory figure 6.0 GB flat for 280 s |
| 12 | the exact candidate build (fex 0011 + 0012, no counters, no switches, own/wine 0011 v2 with the variable unset), 280 s | no counters in this build; the cpu profile matches 13 and 14 to a tenth of a percent (fex dll 1.9% of samples) | first frame at +25 s, no crawl, but about 100 fps for the whole run (one frame in seven took two refreshes), gpu 6 ms, 5.9 GB flat; macos game mode never came on in this start |
| 13 | start 11 again as a control, 280 s | 210 MB, 401k compiles, the same as 11 | first frame at +25 s, 116 fps before game mode came on, 120 fps after (automatic, from about +90 s) |
| 14 | 13 with own/wine 0011 v2 and the variable unset, so fex takes the class-unknown path as in 12, 280 s | counters the same as 13 to within 0.5%: compiles, block sizes, write faults, invalidations | first frame at +25 s, 114 fps before game mode, 119-120 after |
| 15 | 12 again, the exact candidate build, 280 s | (no counters) | first frame at +25 s, 119-120 fps from +60 s while game mode was on; frames thinned and then stopped at about +225 s when other apps became active and game mode went off |
| 16 | the built a6-beta13 package itself (no counters, nothing set), its newer kosmickrisp so none of the old pipeline store fit (package-cold; not a brand-new mac, the system's metal cache was there but saved little), 900 s | (no counters) | first frame at +41 s (a6-beta11 cold: +127 s), 118-120 fps from +35 s to the end with game mode on, gpu 6 ms; the metal compiler stayed at 7-10 cores for all 900 s and never went quiet, writing 19,657 new pipeline store files; in-world not measured |

starts 7, 8, 11 and 13 got this through switches on a counter build of fex (answer ignored, one 512 MB buffer, the buffer-fill fix); 12 and 15 ran the exact candidate build (these patches, no counters, no switches). 12's 100 fps is not explained by anything measured: fex work and the cpu profile were the same as in 13 and 14, and 15, the same build again, reached 119-120. the only recorded difference is that macos game mode never came on in 12, which it does when the game is the frontmost full-screen app; that something covered the game window in 12 is a guess, not measured. 14 shows the class-unknown path (what the variable unset gives, and what wine without the patch gives) costs nothing.

- the checks: fex checks every instruction compiled from a view that another mapping can write (athei/FEX fec9740c12), and wine says which views those are (MemoryWineSharedWrite, own/wine 0011). the game has one 230 MB view with a full writable alias of it, so nearly all of its code was checked, and the checks made the code about 10 times bigger than the 128 MB buffer. a6-beta9 left the wine side out (fast start); a6-beta11 put it back (slow start)
- own/wine 0011 v2: the answer is off unless `WINE_SILVER_SHARED_WRITE=1`, so fex traps the view like other writable code again (writes through the view itself are caught; code changed only through the other mapping can run stale, `runtime/test/arm64-dualx2.c` s, t, l, m). with the variable on, the rule is narrower: only another mapping that overlaps the view's part of the file and can write it counts (`runtime/test/arm64-swrule.c`)
- fex 0011: 64-bit programs get one 512 MB code buffer from the start. even without checks the title needs about 211 MB of code, more than the old 128 MB maximum, so the old sizes kept filling and dropping everything. herd test: settles after one pass, later passes 66x faster. a program with about 640 MB of unique code (`arm64-herd-gen.py`, 330000 functions) keeps refilling 512 MB every pass (15 s a pass); with a 1024 MB maximum it settled in one of two rounds, because code compiled twice fills the rest. the game needs about 210 MB
- fex 0012: threads that find the buffer full share one new buffer (each used to allocate its own)
- checked without the game: stress set s1 78 of 78 four times (shipped fex and the candidate, taking turns), `arm64-swrule` wrong 0 of 8 with the variable on and "answer off" without it, `arm64-dualx2` as described above, wine boot and a first exe start no slower (10.4-11.8 s either way). block checks (`FEX_SILVER_BLOCK_CHECK`, test switch only) cost +15% on long blocks, +35% on 6-instruction blocks and 2.3-3.1x on 2-instruction blocks against no check, today's per-instruction check 2.6-5.7x (`arm64-swcost`)
- first start on a fresh pipeline store (start 16): the title is up in well under a minute and runs at the display limit, while the mac compiles pipelines in the background for about 15 minutes at high cpu (fans, heat). the next start finds them on disk. the built package also passes the package checks and the regression set; `dual` with the variable unset is expected to run stale and is counted that way
- not done: a cheap way to catch writes through the alias, so the protection can come back on by default. measuring a check once per block (`runtime/test/arm64-swcost.c`) first

a6-beta14 (2026-12-25, not uploaded, not started with the game yet): a6-beta13 + three fixes from athei/wine's newer
arm64 branch, each with a check that failed on a6-beta13 first, + own/wine 0018. built three times: a6-beta14-c1, a
first a6-beta14 from 715e3a8 (both have 0018's first form and were never given out), and the one that counts, from a
fresh clone at 4546029: `silver-wine-arm64-mach9-0.8.0-a6-beta14.tar.xz`, 103,890,860 bytes, sha256
`32339f6aa258b91a6ce90c89c96da8031c055cc8670bd9b8641bf0dbdfc159e6`. its checks are the last point of this list.

- `upstream/wine/0007` (b4b5be59): the ARM64EC x64 dispatcher gave a Wow64PrepareForException hook a record pointer
  0x1a0 bytes too low. mach9 smoke `exceptflags` x86_64: hook-rec-code 0 instead of 0xc0000005 on a6-beta13, passes now
- `upstream/wine/0008` (c372eee2): a cross-process work entry pushed onto an empty list linked to the bare flush flag.
  mach9 smoke `ntdll` work-list on aarch64 and x86_64: "entry 0 is at offset 0, wanted 0x8" on a6-beta13, passes now
- `upstream/wine/0009` (df1277f6, the virtual.c part): a write through PAGE_WRITECOPY on a read-only view went to the
  file and the section's other views. `runtime/test/arm64-writecopy.c` (wine's test_view_writecopy and its race test,
  plus our "ro" cases): 40 of 52 on a6-beta13, cases 0-3 leaked into the other view and the file, case 5's
  VirtualProtect was refused; 69 of 69 now on aarch64, x86_64 and i686. **a behaviour change, on purpose**: on a view
  of a section that is read-only on disk, two writes that failed before now go into a private copy
  (before: `ro 1 WriteProcessMemory failed (error 5)`, `ro 2 VirtualProtect(PAGE_WRITECOPY) failed (error 5)`;
  after: `ro 1 WriteProcessMemory ok (error 0), view now has view`, `ro 2 VirtualProtect(PAGE_WRITECOPY) ok (error 0),
  view now has view`). ro 0 (error 998) and ro 3 (private) are unchanged, and the file is never written. the patch
  header has the same lines
- own/wine 0018: own/wine 0010 put the kill deferral check at the top of quit_handler, and it read the mark byte of a
  NULL TEB on the macOS main thread (which runs the Cocoa run loop without one). a SIGQUIT to that thread then killed
  the whole process with SIGBUS (rc 138) instead of letting it run on. mach9 smoke `unixcall main-quit`: stock mach9
  v0.8.0, a6-beta3, a6-beta6 and a6-beta9 exit 42; a6-beta10, 11, 12 and 13 die every run (0 of 13 on a6-beta13); 11
  of 11 exit 42 on the candidate. each failing run leaves a `wine-*.ips` crash report, and the launcher counts those
  of its own processes as a game crash. the check is inside `silver_futex_kill_deferred()`, so it also covers its
  other caller (server_ended_thread), which one crash report of a 2026-12-23 test run shows on a non-main thread.
  whether a normal game quit sends SIGQUIT to the main thread is not known; the gate has a `main-quit` row now
  (Mach9's smoke/unixcall.c and unixhold.c, zlib, copied as `runtime/test/mach9-unixcall.c` and `mach9-unixhold.c`)
- own/wine 0018, second form (review, 2026-12-24 night): the first form returned for every NULL TEB before the count
  of ntdll mutexes and malloc calls, so a thread without a TEB that is not the main thread would have been ended with
  such a lock taken, the hang own/wine 0010 was written against. now: the macOS main thread is never put off (it is
  never ended by a kill), any other thread is still put off while it is inside an ntdll mutex or malloc, and only the
  wait-queue mark in the TEB is skipped when there is no TEB. main-quit tests the first case; no test meets the second
  (READ, not measured). a6-beta14-c1 and the first a6-beta14 package (built from 715e3a8, never given out) have the
  first form: a6-beta14 is built again from the commit with this form
- the rest of the mach9 smoke set on the candidate: ntdll-all, terminate, tls and all 11 unixcall modes pass on every
  arch; fex fails only alias_view_rx (the shared-write answer is off by default, as on a6-beta13 and stock mach9) and
  passes without the alias cases
- package: 103,917,576 bytes (a6-beta13: 103,914,620), 2045 files in both, none added or removed. 38 differ: the
  three source notes (`.silver-wine`, `SOURCES-SILVER.patch`, `SOURCES-SILVER.txt`), `ntdll.so` (code), aarch64
  `ntdll.dll` (code) and i386 `ntdll.dll` (142 bytes), and 32 more of the same size whose only differences are build
  stamps: a PE timestamp pair in each `.dll`/`.sys`/`.exe` (fex's dlls and dxmt's winemetal.dll included), and in the
  host files symbol data with every code and data section identical, except dxmt's `winemetal.so`, whose `__stubs` and
  `__objc_stubs` differ at the same size (link order; its code is otherwise the same). the kosmickrisp driver and
  vkd3d-proton are byte-identical, so the launcher keeps the pipeline store
- gate: full run on a6-beta14-c1 (2026-12-24, `GATE_INFO=1`, with the new `main-quit` row): 46 of 46 gating cases, no informational failure, 585 s (MEASURED). four earlier runs stopped through `GATE_PRECHECK` (the owner on the mac twice, low disk twice) with every row before the stop passing. the low disk came from the gate itself: a sampler beside it (one line every 10 s) shows each tryfault row (one wine process, 20 s) driving swap from about 3 GB to 17-26 GB and macos memory pressure to critical (level 4), back to normal when the process ends; the swap files are the dip in free disk. try-fault-suspend adds a 144 KB font with a bad count pointer in a tight loop, so every call leaves an added font behind: the test's shape, not something a game does (READ, not measured per call). gdikill grows to 1.2 GB (x64) and 2.9 GB (i686) without swap moving (a killed thread keeps its teb and stacks; not looked at yet). both fixed in the test and the gate, next two points
- the fault test, rewritten (2026-12-24): `try-fault-suspend` now faults in win32u's other unix-side `__TRY`. it calls `SetDIBits` with a 24-bit source at an unreadable address for a 32-bit bitmap, so `convert_bitmapinfo` faults on its first read and nothing is kept: the converted buffer is freed on the way out (READ in win32u at `WINE_REV`). the source format has to differ from the bitmap's, a source in the bitmap's own format is copied outside the `__TRY`. the program first checks that the same call with a readable source converts, fails when a faulting call returns success, and watches its own working set: 512 MB over the start fails it, 1 GB stops it early. `tryfault-memctl` is the control of that check (touches 768 MB, must say FAIL). on linux wine 9.0, x86_64 (MEASURED): 333,146 calls in 1 s, each one with win32u's "invalid bits pointer" warning, working set 14 to 17 MB, and the control fails as it must. it also fails when its faulting thread's own bitmap does not take a 24-bit source or when no faulting call was made (review: a run where nothing faulted could pass). on macos (MEASURED 2026-12-24 on the first a6-beta14 package): 20 s make 5,734,674 faulting calls on x86_64 and 6,970,522 on arm64, working set 30 to 37 MB and 26 to 29 MB, swap flat and memory pressure normal in every sample; the control says FAIL at 803 MB. and it still catches what own/wine 0016 fixed: on a6-beta11 (no 0016, unpacked from its tarball) the two rows fail 6 of 6 gate runs like the old form did, x86_64 with 207, 48 and 179 wrong server replies (status 103, exit 4), arm64 with a hang every time, and the conversion check passes in all six, so the faulting call is reached
- the gate now reads the mac's memory pressure level before every run and once a second during it (`GATE_PRESSURE`, default 4, critical) and stops with exit 9 like the precheck: a stop, never a verdict. it refuses to start when it cannot read the level, unless the limit is 0, so the stop cannot be off without anyone knowing. selftest: seven scenarios for it and two for the memory check. eight planted breaks of the new gate code: seven caught at once, and the eighth (the reading during a run removed) slipped through after i added the reading at the start, because the fake level counted readings; the fake now goes critical when a test program starts, and all eight are caught. on the mac (MEASURED): with `GATE_PRESSURE=1` a run stops with exit 9 and no test program starts, with the default limit it passes. that run also showed a hole: the level was not read before the wineboot that makes the first prefix, so one wine process still started. it is read there too now ("stopped before the first prefix", no prefix folder); the selftest's fake level can rise once the prefix is there (`boot`) or once a test program runs (`run`), so each of the three readings has a scenario only it can pass. twelve planted breaks of the pressure code, the control row and the fake compilers: twelve caught
- cleanup pass on the four test files (four separate reads: reuse, simplification, efficiency, altitude; no verdict changed): the fault test's `SetDIBits` call is one `put()` so the setup check and the faulting call cannot drift apart, its `mem()` gives one number, writecopy got `make_file()` and `check4()` instead of the same lines twice and ten times, the memory control row no longer spins its two threads for 2 s (`0 2`). the programs print the same lines before and after on linux wine 9.0 (MEASURED; that old wine fails 12 of writecopy's 64 checks there, the same leak into the file, so the failing paths were compared too)
- the a6-beta14 that counts (fresh clone at 4546029, 2026-12-25 00:20 to 00:38, all MEASURED on the mac): gate selftest all ok on bash 3.2.57 (170 s). `GATE_PRESSURE=1` ends in 10 s with "stopped before the first prefix: memory pressure level 1, the limit is 1", exit 9, no prefix folder; the default limit passes. the mach9 smoke set as before (only fex alias_view_rx fails, the known answer-off limit). writecopy from the refactored source prints line for line what the first a6-beta14 printed, 69 of 69 on three arches. main-quit 30 of 30 exit 42. full gate with `GATE_INFO=1`: 47 of 47 gating rows, no informational failure, 582 s, 101 build warnings, kill-8b waited 2 of 40; memory pressure normal in all 57 samples of the sampler beside it, swap at most 1.6 GB (the old fault test took it to 17-26 GB), free disk never under 36 GB. the fault test in that prefix: 5,750,771 faulting calls in 20 s on x86_64 (working set 30 to 37 MB), 7,123,745 on arm64 (26 to 29 MB), control caught at 802 MB. file compare against the first a6-beta14: 2045 files each, 36 differ: `ntdll.so` (code, same size: the second form of 0018), `SOURCES-SILVER.patch` (the new hunk) and `SOURCES-SILVER.txt`, and 33 with build stamps only. the kosmickrisp driver and vkd3d-proton are byte-identical to a6-beta13's, so the shader caches carry over

a6-beta15 (2026-12-25, built first as a6-beta15-c1 and then under its own name, not uploaded, not started with the
game; the last entry of this list has the final build): a6-beta14
with a newer vulkan driver and nothing else. wine, fex, dxmt and vkd3d-proton stay as they are, so the driver is the
only binary that differs.

- the driver is athei/mesa macos-patched of 2026-12-24 (`MESA_KK_REV` 446b875) instead of the 12/19 pin + our disk
  cache patch. upstream has a disk cache of its own now (the same idea, plus the macos build, gpu family and driver
  options in the key), so `patches/arm64/mesa` is empty. wine is still built against `MESA_REV`
- why: the 15 WRONG rows in "host vulkan checks" below are faults upstream fixed after our pin. they are the
  fail-before list: the candidate has to turn them into PASS, and the rows that wait on the gpu can only run on it
- for an install: same settings (`MESA_SHADER_CACHE_DIR`, `MESA_SHADER_CACHE_MAX_SIZE`), the files go into
  `mach9_shader_cache` in that folder instead of `mesa_shader_cache`. the launcher sizes, clears and (when a wine
  with another driver file is installed) throws away the folder as a whole (READ in launcher main 5cd5c6d), so it
  needs no change, but every install builds its shader store again once after this update
- without `MESA_SHADER_CACHE_DIR` the new driver keeps a cache in `~/.cache/mach9_shader_cache` (ours was off then).
  the gate runs wine with a home folder inside its own output folder and the vk runner turns the cache off
- build: this mesa's host tools have a bison grammar that macos's bison 2.3 can't build and the mesa script of
  `MACH9_REV` names a bison only for the driver stage, so the `mesa` step puts homebrew's bison first on PATH (mach9
  fixed its script the same day, 3dadff0). `package` refuses a driver left in the build folder from another pin.
  checked with a fake build script in the cloud: 9 cases, and 8 planted breaks all caught
- built on the mac in a copy of a6-beta14's work folder, `mesa` then `package` only (MEASURED): the mesa step 56 s
  (bison 3.8.2 found, build caches warm), package 2 min 19 s, 104,065,224 bytes. against the a6-beta14 package:
  2044 files instead of 2045 (SOURCES-SILVER-MESA.patch is gone), 3 differ: the driver (9,422,496 -> 9,546,176 bytes,
  "Mesa 27.0.0-devel (git-446b8757b4)", the same 10 libraries in `otool -L`) and the two note files. every wine, fex
  and dxmt file is byte-identical
- host vulkan checks on it (MEASURED): 23 of 23 plain rows PASS where a6-beta14's driver has 8 PASS and 15 WRONG, and
  the rows that wait on the gpu, run one at a time on this driver only, pass too (vksparse, vkoffset plain and robust,
  vkupdate: 0 of 5000 dispatches read a list from before the update, vknest). nothing visible happened on the mac
- speed, for what three small programs can say (7 runs each, old and new alternating, medians): vkatomic64umax
  2.64 -> 2.06 ms and 0.24 -> 0.36 ms for its two cases (the samples overlap), vkatomic64 8/7/5/21 -> 8/6/7/21 ms,
  vkatomic64lanes the same within 1 ms in all 17 cases. no difference that stands out; the game was not measured
- the driver's own disk cache, the runner's `diskcache` row (MEASURED): PASS on the candidate. four runs of
  vkstoreorder on one cache folder say "hits = 0, misses = 160" three times (first, another driver option, a robust
  device) and "hits = 80, misses = 0" for the second process; the folder holds only `mach9_shader_cache` (170 entries,
  3 MB), and pipeline cache data loaded from a file adds no shader files. on a6-beta14's driver the row is WRONG in
  its first run already (vkstoreorder itself is wrong there). the runner's selftest (20 scenarios) passes on bash
  3.2.57 with both TMPDIR forms; 37 planted breaks all caught in the cloud
- mach9's `smoke/vulkan.c` under wine (no window): x86_64 and i686 find the device on both packages, exit 0
- full gate on the candidate with `GATE_INFO=1` (MEASURED): 46 of 47 gating rows, no informational failure, 625 s.
  the one failure is `gdikill-i686`, "the GDI probe stopped" after 14238 kills with every check line stuck. not the
  driver: the wine files are byte-identical to a6-beta14's, the test uses no vulkan, and the same test fails the same
  way on a6-beta14 in 1 of 20 i686 runs (after 14718 kills; x64 0 of 10). so a6-beta14's "47 of 47" had a row in it
  that fails about one i686 run in twelve (2 of 24)
- what that failure is, is not known yet. the old test could not say: every check was a new thread, and a new thread
  needs the loader's lock and the heap to start, so "all stuck" fits a killed thread that left the process heap's lock
  (windows does the same, not our subject), one killed while it was starting (the loader's lock, same), and a fault
  of ours alike. the test also killed threads 1-3 ms after CreateThread without knowing whether they had begun
- so the test is rewritten (g8): a thread is killed only once it runs its gdi work; after every round, with the
  handles of the killed threads still open, it reads the owner of the process heap's lock, and if one of them owns it
  the run says "not judged" and exits with 43; on any other hang, threads made before the first kill say which steps
  still work, and the list ends with the heap lock's owner and count. it also counts the step each thread was in when
  it was killed and fails if the kills did not spread. the gate has a rule for it (`judged:<re>`, shared with the
  kill-scan rows: at least one judged run, every judged run passes, a lane without one gets up to two more runs) and
  two control rows, `gdikill-deadctl` (a thread that holds the heap's lock is killed: must say not judged) and
  `gdikill-livectl` (that thread stays alive: must fail)
- checked in the cloud so far, on debian's wine 9.0, which has none of our kill patches and runs only the x86_64
  build (MEASURED): the plain mode
  fails in the first round in 5 of 5 runs with "HeapLock ok, new thread starts ok, heap lock free" and the
  gdi steps stuck, which is the fault 0014 and 0017 fix; the two controls come out as meant; 8 planted breaks in the
  program are all caught by one of the controls, 15 in the gate's rule by its selftest (45 scenarios). not yet run
  on the mac, so how often a real run is "not judged" and whether the 1 in 12 was the heap's lock is still open
- g8 on the mac (MEASURED, a6-beta14): the controls come out as meant on both arches (the heap lock's owner is found
  at +0xe0 and +0x84); a6-beta11, the last package without 0014 and 0017, fails in the first round in 6 of 6 runs
  with the heap's lock free and the gdi steps stuck, never "not judged"; a planted break of the spread check is
  caught; the plain mode passes 40 of 40 i686 runs and 10 of 10 x64, none not judged, kills in 25 of the 25 steps
  every time. with the old test's rate (2 of 24) 40 clean runs would be a 3% chance, so the old failures most likely
  were kills of threads that had not begun (the loader's lock or the heap, as on windows); that is INFERRED, the old
  test's output can't show it, and it doesn't explain why both came late in the run
- full gate on the candidate with g8, `GATE_INFO=1` (MEASURED): 49 of 49 gating rows, no informational failure, 598 s,
  memory pressure normal in all samples
- one thing i had wrong for an hour: i took the handle table for the cause (65536 entries, the test never deleted
  what a killed thread had made, and i guessed 4.5 objects per kill, which put the table's end at 14500 kills, right
  where the two failures were). the counted steps of the g8 runs give 3.7 to 4.0 objects per kill, so the table
  fills around kill 16400 to 17700: after both failures, so not their cause. it is still a weakness of the test:
  the last few hundred to 1600 kills of every run met a full table, where every create returns NULL at once (on
  debian's wine 9.0 a program gets 65468 objects, then NULL with error 0, MEASURED). so g9: each thread notes what
  it has made, a thread made before the first kill deletes what the killed ones left after every round, and the
  probe fails the run when a call of its own fails. third control row, `gdikill-fullctl`: without the deleting the
  probe must see the table fill up. 50 gating rows, 46 selftest scenarios
- g9 on the mac so far (MEASURED, a6-beta14, x86_64): 18000 kills pass and the sweeper deleted 69659 objects, 3.8 per
  kill. that is more than the table holds, so without it the table did fill, around kill 17000; peak memory 1119 MB
  instead of 1284. the first form of control 4 was broken: it also started the thread of controls 2 and 3 that sits
  on the heap's lock, so it hung in the first round, 6 of 6. the mac run and the code review found it at the same
  time; the cloud run had shown the same hang and i read it as the stock wine's own fault without looking at the
  list. fixed, with the two other review findings: the wait for that thread has a limit now, and `package` takes a
  driver only if it was built from the pin itself or the one commit the mesa step puts on it (it took anything
  that had the pin in its past; the fake-build harness has the case now, 11 cases, 10 planted breaks all caught)
- control 4 on the mac after the fix (MEASURED, a6-beta14): 6 of 6 runs end "control ok"; the probe sees a call fail
  after 16176 to 16422 kills on both arches. that is where the table fills, after both old failures. with the sweep
  18000 kills pass on both arches and 68672 / 69418 objects are deleted (3.8 per kill). planted breaks: with the
  sweep off the probe fails the run after 16392 kills (exit 8); with the old `ks>=2` the control hangs in the first
  round; with the probe's own check off, control 4 did not reach its "saw no call fail" end: after 35994 kills, some
  19600 of them on a full table, a killed thread left the heap's lock and the run said not judged. that is the
  full table's side effect seen once (the threads sit in the heap then), and for the gate a control row without a
  judged run fails all the same. the row's target went from 40000 to 24000 kills so a blind control ends sooner
- cleanup pass before main (four reviewers): the mesa step writes a note of the pin it built from once its build is
  checked, and `package` compares that note as text instead of reading git history back. the form before it ended
  the script without a word when the clone had never seen the pin (`set -e` on a plain assignment), which is the
  commonest stale case; the harness has it now and the committed form failed it (11 cases, 12 planted breaks all
  caught). the vk runner's `run` and `passed` are one function again (a global flag sat between them). the gate's
  retry is in the loop head. the test program reads kstyle once into named flags (the control 4 bug was a raw
  `ks>=2`). the selftest's fake program prints only lines the real one has. in the cloud: both selftests pass
  (46 and 20 scenarios), planted breaks 19 of 19 for the gate rule, 39 of 39 for the runner, 8 of 8 for the program
- the final build (MEASURED on the mac, one fresh clone at the commit of that cleanup): both selftests pass on
  bash 3.2 (46 and 20 scenarios). `package` alone in the old work folder refuses ("not built from Mesa 446b875...
  (run mesa again)", no package written), then `mesa` (4 s, nothing to rebuild) and `package` (2 min 14 s) give
  silver-wine-arm64-mach9-0.8.0-a6-beta15.tar.xz, 104,067,872 bytes, sha256
  1098b4cad822aac826b5e3c4ce3ef8eb0ce92695cc48ba31a5778a39778247b1. against a6-beta14: 2044 files for 2045 (the
  mesa patch note is gone), three differ: the driver and the two notes. against a6-beta15-c1: only the two notes,
  the driver is the same bytes. checks on it:
  - vk runner: 23 plain rows and `diskcache` PASS in one run, then the wait rows one at a time (vksparse, vkoffset
    twice, vkupdate, vknest) all PASS
  - gdi kill test: on a6-beta11 4 of 4 runs fail (exit 3, heap lock free; they stop in the deleting step now or in
    the probe), on a6-beta15 20 of 20 i686 and 10 of 10 x86_64 runs of 18000 kills pass, none not judged, kills in
    25 of 25 steps (24 once), 3.8 objects deleted per kill, peak memory 2.3 to 2.9 GB i686 and 1.1 GB x86_64
  - full gate with the informational rows: exit 0, 613 s, 50 of 50 gating rows, no informational failure, memory
    pressure normal in all 60 samples
  - mach9's wine-side smoke set: the same as a6-beta14 (all pass but fex alias_view_rx, which is known and off by
    default here; main-quit 30 of 30)
  - no cache folder appeared in the home folder
  not measured: anything in the game. the driver has never run under it
- mach9's other wine-side smoke programs on it (MEASURED on the mac, mach9 23e0ec8, each built and run the way its
  check in bin/bundle-wine.sh does, 21 programs we had never run): attach, childenv, overlapped, vcruntime, reloc,
  unixfault, unixload, steamclient, ecimport, linger, exepath, dlopen (59 of 59 dylibs load), streamout and
  sharedres pass on every arch they have; unixhold and tlscount are parts of checks that already passed. skipped:
  clrhost (needs wine mono, which the package does not have) and dxmthold (only used by a case that opens a
  window). three checks fail, the same way on a6-beta14, because they look for things mach9 added after v0.8.0:
  gdi32 has no `D3DKMTSetProcessSchedulingPriorityClass` export (steam calls it when it stops a game; v0.8.0's own
  gdi32 has the same 49 D3DKMT exports as ours), and compatdb has no built-in rule that puts d3d8 on mtld3d (ours
  is the same file as v0.8.0's), which d3dversion's no-rule d3d8 leg and hello's default-tree lines want. neither
  is the driver and neither is new; this game uses d3d11 and d3d12

a6-beta16 (2026-12-25; on the beta's arm64 slot since 13:43 KST, started once with the game, both at the end of
this part):
a6-beta15 with one more wine fix from athei/wine and nothing else.

- `upstream/wine/0010` (f4e66b8, 2026-12-23, as it is): macos can show the arrow while appkit still records the
  blank cursor, also with the pointer at rest and no event that tells wine (pad play), so the mac cursor stayed
  over a game that hides it. every 0.25 s, while the game hides the cursor and wine is the active app, winemac
  compares the cursor on the screen with its blank one (by image size, no system cursor has that size) and sets
  the blank one again when the pointer is over a wine window. this is the "mac cursor shows during play" report;
  the x86_64 wine has its own `silver_cursor_hold` for it, the arm64 one had nothing
- fit (MEASURED in the cloud, the `patch` step on a fresh tree): upstream's diff applies after `upstream/wine/0003`
  with offsets only (45 lines), the file here is that diff made again at its place, and every later edit and
  patch of ours still applies (55 applied lines, exit 0). against the tree before it only the lines of this patch
  are new, in cocoa_app.h and cocoa_app.m
- what no game-free test can show: that it works. it only runs while a wine window hides the cursor and wine is
  the active app, so it needs the game on the screen in front of a person. the gate and the file compare can only
  say that nothing else moved
- the first package of it was wrong, and the file compare is what caught it (MEASURED on the mac). it was built in
  a copy of the work folder (the one a6-beta15's driver was built in). FEX's cmake trees still named the folder
  they were copied from, so the `fex` step failed, after it had emptied its output folder as it always does first.
  `package` then found no FEX build and took that for "no FEX of ours wanted": the package came out with mach9's
  own FEX, without one of the twelve FEX patches (no 512 MB code buffer, no shared new buffer, none of the kill
  fixes), under our name and with exit 0. i had told the mac to skip the failed step because i believed the folder
  still held the FEX that a6-beta14 built. that package is deleted and was never run
- so `package` no longer treats a part as optional. our DXMT, FEX and driver must each be built, and built from the
  source the script makes now: the step's source function runs again (a local checkout of the pin plus the
  patches, as one commit with fixed names and dates, so the same source always has the same id) and its id must be
  the one the build recorded. it runs in a throwaway clone of the step's clone, so the clones the build steps use,
  and anything tried by hand in them, stay as they are (the first form reset them; the code review found that).
  missing, or left from other patches or another pin: `package` stops before it stages anything and names the step
  to run
- cleanup pass on that check (four reviewers), what changed:
  - a hole: the id was read in `x="$(set -e; ...)" || die`, and bash ignores `set -e` in a command that is tested
    by `||` (MEASURED, bash 5.2: the lines after a failing one ran and the id came out). the throwaway clone also
    starts with the build's own `silver` branch, so a source function that failed half way without a word would
    have given the build's own id: "same source". now the line is not under `||` and its exit code is read after it
  - one rule for the three parts: a pin the clone has never seen is refused before anything is made (no download
    in the middle of `package`). that was a special case for the driver with a note file written by the mesa step
    (`mesa-build.pin`); the note is gone, the mesa step only removes its old `COMMIT` before it builds, as the
    DXMT and FEX steps do in their way
  - the three source functions end in one helper for the commit with the fixed names and dates
  - `package` checks the sha256 of the mach9 bundle again before it unpacks it (it was only checked at `fetch`)
  - `runtime/test/arm64-package-selftest.sh` tests those lines of the script, taken from it as text, on tiny
    local repositories (no build, no network): a source step that fails without a word, another pin with no
    network, the same source made under another clock, patches swapped between the two folders, another file in
    place of the bundle, and the rest (counts below)
  - looked at then, none of them new, closed in the points below: the wine part had no such check (`patch` is
    skipped whenever its record is there, whatever it says), a module form the build lacks was skipped without a
    word when the bundle has it, and an install folder older than the build was not noticed
- one of the open points closed: a change outside a module's own folder was packaged in no module, without a word.
  `changed_modules` names a module for a file in `dlls/<module>/` and the server for `server/`, and that was all:
  a shared header (three are changed now: wdm.h, unixlib.h, winternl.h) named nothing, and it only came out right
  because the modules that use the changed lines are changed themselves. the one case that was known, ucrtbase
  being built from msvcrt's sources, was a line of awk. now `ARM64_ALSO_BUILT` lists each such path with the
  modules built from it, those modules are packaged, and `patch` (at its end) and `package` (before staging) stop
  at a changed path that needs a line and has none: a file outside `dlls/` and `server/`, or the folder of a
  module that others take sources from (PARENTSRC, read from the tree's Makefile.in files). MEASURED in the cloud
  on the patched tree: the module list is the same 14 as before, and with any of the four lines taken out the
  check stops and names the path. what it does not see: a new file that git does not track yet, and whether the
  modules named in a line are the right ones (that is read by a person once, when the line is written)
  (the selftest at that point: 36 scenarios, 42 planted breaks, 42 caught; on the mac's bash 3.2 the 36 pass too)
- the code review of that check found one thing: the stop at the end of `patch` only held on its first run (a
  second `patch` says "already patched" and exits 0, and `build` went on). `build` checks the list itself now,
  before Mach9's build starts
- the wine part, by the rule of the other three (`wine_current`, in `build` before the long build and in `package`
  before staging): the patch step runs again on a checkout of its own (a new git folder that borrows the tree's
  objects, nothing copied, nothing of the build's tree touched) and the two trees are compared as git trees, all
  that git would add but for the step's record. so a patch added or taken out after `patch` ran, a file changed
  by hand and a new file all stop it, with the names of up to five files that differ; the name of the package in
  the record is not compared, so a step that changes no wine patch (a6-beta15 was one) keeps its tree. the
  x86_64 patch set it reads must be at its pin and clean. then `package` wants nothing in the tree newer than
  `WINE_COMMIT`, which Mach9's build writes each time it has built wine, and runs the install itself, each time
  (3 s on the mac), so no install folder left from an older build can get in
  - what made this safe to do (MEASURED on the mac, step 20): the build writes nothing into the source tree
    (status, untracked and ignored files and every mtime are those of a freshly patched tree: 49 changed, 2
    untracked)
  - MEASURED in the cloud on the real patched tree (8 s): passes as it is; a patch added (one more line in
    wininet's http.c), a line added by hand to gdi32's dc.c and a new file each stop it and name the file; passes
    again after each is undone; the tree's status is the same before and after
- one module's files go in through `package_module` now, and a form that only the bundle or only the build has
  stops the package (it was skipped: Mach9's file of a patched module would have stayed in). MEASURED on the mac
  (step 20): for the 14 changed modules no such form exists, so nothing changes for this package
- the selftest after these: 66 scenarios (the script's own `cmd_patch` runs in it, on a tiny tree with a patch of
  each kind, an edit and a fixup), 73 planted breaks in the script, 73 caught. MEASURED in the cloud on bash 5.2
- on the mac (MEASURED, step 21, clone at 81fa325): the 66 scenarios pass on bash 3.2; `package` with these checks
  takes 148 s for 139 s and gives the gated tree again (2044 files, 0 differ); and with one new file planted in
  the built wine tree it stops after 9 s with the file's name, before the install and before anything is staged
- the code review of the wine check found three things, each fixed with a scenario that fails on the old form:
  the line that cuts the list of differing files to five used `head`, which ends the pipe early, so under
  pipefail a long list ended the script with no message (now `sed`); a changed file in the x86_64 patch folder
  made the check say "run fetch", and fetch did not get that folder again while its commit was right (now one
  test, `patches_pinned`, for both); and the tree id was made from an empty index, where an ignore rule hides
  even a file the commit has (now the commit is read into the index first, as the source patch always did).
  70 scenarios
- cleanup pass on the wine check and the module list (four reviewers), what changed:
  - the module list is made in one place, and that place prints the list or stops. it was a list function and a
    check beside it that every caller had to remember, and `package` read the list in `for m in $(...)`, where
    bash goes on with an empty list when the command fails. `package` takes the list into a variable on a line of
    its own now, so a stop in it is a stop of the run
  - the list is read from the tree that `wine_current` has just compared (the pinned commit against the tree id),
    no longer from `git diff` over tracked files. a new file names its module too, a new header stops like a
    changed one, and it stops when nothing is changed at all or when the server protocol is (that was a check of
    its own)
  - a line of `ARM64_ALSO_BUILT` carries the id of what it was written for: git's id of the header, or of the
    folder for shared sources. the line said "these modules are built from this path" for the changes of that
    day, and a later patch that touches the same header at a place another module uses would have passed on the
    old line. now a changed path whose id is not the line's stops `patch`, `build` and `package` and prints the
    new id; a person reads the change, then writes the id in
  - `package` removes the package of that name and its sha256 file first and writes under `.part` until tar has
    ended, so a run that stops leaves no package of an earlier run under the name (the wrong first package above
    is why: a name must not say more than the run that made it)
  - the dxmt build must be newer than the wine build it links against. READ in mach9's scripts: build-wine.sh
    writes `WINE_COMMIT` when it has staged its sdk, and nothing in `install` does; build-dxmt.sh never takes a
    build against a tree with uncommitted changes (ours always is one) as current, so `dxmt` run again is an
    incremental build, and it writes its `COMMIT` last
  - the wine tree must be at the pinned commit: a commit made on top of it was compared as part of "the commit"
  - the source patch in the package is the diff of the pinned commit against that same tree id (it made an
    index of its own for it)
  - left as they are: mach9's i386 msvcrt and ucrtbase being kept is still a line of code and not data in the
    table, nothing compares what the patch step's record says, and mach9's `scripts` checkout has no pin check
  - MEASURED in the cloud on the real patched tree: the same 14 modules (3 s), the wine check passes, the source
    patch is byte for byte the one the old lines made (177,872 bytes); a header and msvcrt's folder changed after
    their line and a new header each stop with the id, a new file in advapi32 adds advapi32 to the list, and the
    tree is as before after each. the selftest: 81 scenarios, 87 planted breaks in the script, 87 caught (bash 5.2)
- the code review of that pass found four things, all in how the table is read, each with a scenario that fails on
  the form before:
  - a line for a module's own folder, or for anything under `server/`, was read by nothing and nobody was told
    (the list function before the pass read the table for every changed path). now a module's folder may have a
    line, and a line that nothing reads stops the run: one for a path no patch changes, a file inside a module's
    folder, the server
  - two lines for one path: the last one counted and the modules of the other were gone. now it stops
  - a line with an id and no module made the id a module's name. such a line is allowed now and means "read, and
    only modules that are changed themselves are built from it"
  - a header that a patch removes had no id to write, so no line could get it past the stop. its id is the word
    `deleted`
  - MEASURED in the cloud on the real patched tree: the same 14 modules; a header changed after its line, msvcrt
    changed after its line, a new header and a header of the commit removed each stop (the last with
    "its id now: deleted"); the tree as before after each. the selftest: 89 scenarios
  - the fix made one scenario blind, and the planted breaks are what showed it. the scenario with a patch step
    that fails without a word failed an edit the tree then lacked; with the new rule that run stops anyway, at
    the table line nothing reads, so the script with `set -e` taken out of the second run passed all 89. the
    scenario now fails one more edit after the ones the tree has: were the failure not seen, the step would end
    at the very tree that is there and the check would pass. the script was right all along, the test was not
    (MEASURED: with the scenario as it is now, 95 planted breaks in the script, 95 caught, bash 5.2)
- on the mac (MEASURED, step 22, clones at 724696d and 7ec243b): the 89 scenarios pass on bash 3.2 (11 s);
  `package` takes 151 s and gives the gated tree again (2044 files, 0 differ) with nothing left behind (no `.part`,
  no check folder) and `WINE_COMMIT` untouched; the build records stand in the order the new check wants (dxmt's
  34 s after wine's); with a new header planted in the built tree it stops after 13 s, nothing staged, and the out
  folder then holds no package of that name (the gated one was put back from its copy)
- built again in the one folder all packages come from, and checked (MEASURED on the mac, step 19, from a clone at
  fafaacb): `package` in the copy folder now stops with "no fex build"; build 987 s with no error; the driver
  built here is the same file as the one built in the copy folder (9,546,176 bytes, same Mach-O UUID), so the
  folder's name is not in the driver; package 104,070,944 bytes, sha256
  6e3734a32d08773de2a3726c1973e420892809d536ea06a6f8264df66eb594cf
  - against a6-beta15: 2044 files for 2044, 37 differ. code in one: winemac.so (712,368 -> 713,040 bytes, the
    patch's two strings are in it and in a6-beta15's not). link stamps in 33: five more mach-o files (wineserver,
    ntdll.so, win32u.so, winebus.so, winecoreaudio.so) with __text, __cstring and __const the same and every
    other byte in LC_UUID, __LINKEDIT or the signature, and 28 PE files with exactly 4 bytes each (link time and
    checksum). three notes. FEX's four dlls differ in the stamp only, DXMT's d3d10core, d3d11, dxgi and
    winemetal.so are the same files, the driver is the same file
  - full gate with the informational rows: exit 0, 614 s, 50 of 50, no informational failure. mach9's smoke set
    and the 21-program sweep: line for line as on a6-beta15 (the same known fex alias_view_rx line, the same
    three checks newer than our base)
  - shader store: a store filled with a6-beta15's driver (160 misses, 81 files) is read whole with a6-beta16's
    (80 hits, 0 misses). there is no control for it, the two drivers being one file
  - not measured by then: anything in the game, and the cursor fix itself (see above)
- the same compare showed that bytes depend on the build folder's name: wine's PE files carry the path (same sizes,
  other bytes) and DXMT's winemetal.so differs in 24014 bytes of code at the same size when built in the copy
  (same source commit; it looks like addresses that moved, nobody took it apart). so a package is
  built in the one folder all packages were built in. the driver's Mach-O UUID is what its shader cache is keyed
  on (READ in kk_instance.c and kk_physical_device.c: LC_UUID, the options, the gpu family, the macos build), so
  a driver file with other bytes would make every install build its shader store once more; the driver turned
  out not to depend on the folder (step 19 above)
- first start with the game (MEASURED on the mac, 2026-12-25 13:21-13:32 KST: a copy of the game folder, wine's
  sound driver off, tpshell 0, stopped by a 610 s cap; next to the a6-beta13 package's start of the day before):
  - window after 30 s, first frame after 40 s (a6-beta13: 30 and 41), the title reached, no crash, no hang, no
    device-removed line. stopped with `wineserver -k`, every process gone a second later, no crash report: the bus
    error at quit that a6-beta13 has did not come (one stop, so that says little yet)
  - 117-120 fps from the second minute, gpu time 6.10 ms a frame (a6-beta13: 6.09). then, 110 s after the first
    frame, a hitch of about 1.5 s and 90-91 fps to the end: gpu 7.8 ms, a third of the frames one refresh late,
    the game's cpu unchanged
  - what the records say about that step: in those minutes no other program took or dropped a playback assertion
    and none rose by half a core, so "something else on the mac" is not what they show. the game itself fetched a
    content update at the title, new global shaders among it, and its files landed 3 to 6 s before the step.
    INFERRED: the title's gpu work changed with the game's update, not with this package. not proven: that takes
    a6-beta13 on the updated game, or this package with the window known to be in front. a6-beta16 costing more
    than a6-beta13 on the new shaders is not ruled out
  - looked at and not it (MEASURED, read-only): the game's graphics settings file is rewritten at every start
    with the same content (six kept copies, 12/23 to 12/25), and vkd3d made the swapchain once, 3600 x 2338, with
    no resize or recreate line later in either start. the game's inner render scale is in no log
  - no compile wave: the metal compiler was busy once at 30 s and idle after, where a6-beta13's start kept it at
    nine cores for all 15 minutes. the driver's store was empty for this driver (it keeps it under a new folder
    name, `mach9_shader_cache`) and got 234 files, 5.8 MB. the game's own pipeline precompile threads never
    showed up in this start (twelve of them at 42-45% the day before), so the wave of the day before was the game
    precompiling and this time it did not; why is open (the shipping game writes no log that says). the system's
    metal cache was warm from the day before (+7.6 MB against +234 MB). the old folder name `mesa_shader_cache`
    is still written by the second mesa in the package (libgallium, built at the older pin): 17 files while the
    launcher was up
  - game memory 2.5 GB resident at most (a6-beta13: 3.2), pressure normal throughout, no window-server fence
    line, no sound thread in the game in 20 checks
- on the beta (2026-12-25 13:43 KST): the gated package as it is (sha256 above), the arm64 slot only. the other
  entries of the manifest are as before and the file fetched back from the server has the same hash. no github
  release, no binary here. every arm64 beta install builds its driver store once more after this (small at the
  title, see the start above; in the world not measured)
- the upload went out before the read of the records above was in: i took a guess ("probably another program")
  for a go. the read then said it was not another program. the owner chose to keep it; a6-beta13's file stays on
  the server to go back to
- found on the way in the test tools on the mac (scratch, not in this repo): the memory watchdog's sum skipped
  the game process (its name has a space in it), fixed with a test that fails on the old form; a sound check ran
  the new driver without `MESA_SHADER_CACHE_DIR`, so the driver made its default cache folder in the home
  directory (moved into the test folder, nothing deleted), and the scripts now set the variable and check it

a6-beta17 (2026-12-27, on the beta until 2026-12-29): a6-beta16 with a newer vulkan driver, one
small driver patch of ours and five more wine fixes from athei/wine. a build for stability, not for speed.

- the driver is athei/mesa macos-patched of 2026-12-25 (`MESA_KK_REV` 260cbd2). what it brings for a long run: a
  command buffer with too many render passes is split, an encoder ends before metal's scissor store is full, a page is
  mapped behind sparse unmaps, a compile that another shader interrupted is tried again, and when a command buffer
  fails the log names the shaders with loops it ran
- one metal commit per submit, tried and dropped (MEASURED 2026-12-27, passbench, 5 rounds of three drivers taking
  turns, 315 runs): kosmickrisp commits every vulkan command buffer by itself, and 128 small lists in one
  ExecuteCommandLists cost about 20 us each against 4 on d3dmetal, so that looked like the reason. it is not: with one
  commit for all of them the lists cost 19.3 us instead of 19.6, bigger ones 36.3 instead of 36.4. no gain, so the
  patch is not here. the same small work in ONE list is as fast as on d3dmetal (2.08 against 2.02 ms for 128), so about
  10 us are the price of a list: more or fewer lists per frame matters, the barriers in them do not
- the newer driver by itself: none of the 21 cases differs from the old one by more than its own spread
- `mesa/0001`: threadgroup memory is a char array in the shader text, and metal goes by its alignment, so each access
  was done in bytes. aligned to 16 now. 2.25x in a loop over it in a plain metal test, 12 to 29% in passbench's
  `group` (MEASURED twice), next to nothing in this game, its shaders have few such accesses
- `upstream/wine/0011` to `0015`: a wineserver reply or a read into a write-watched page ended the thread or lost the
  data, a cancelled read's APC ran inside CancelIo, a signal could go to a removed thread pool wait, and a killed
  process could keep a mutex for good. `runtime/test/arm64-waitio.c` has a case for each and is in the gate.
  MEASURED on the mac, x64, i686 and arm64: all six cases fail 5 of 5 on a6-beta16 and pass 5 of 5 on a6-beta17
- the whole gate: 0 failures, 0 informational ones. mach9's smoke set as before (fex alias_view_rx still fails there,
  as on every build since a6-beta13)
- not taken: upstream's rewrite of the msync event waits (2026-12, in mach9 0.9.0-rc.1) and the fixes on top of it. it
  changes how every auto-reset event is waited on, that is a step of its own
- the shader store is built again once after this update. in its only game start so far (a test copy) the window came
  after 25 s and then the metal compiler ran for 3.5 minutes without a frame, until our own script stopped it too early.
  no crash and no gpu error, but nobody has seen the title screen on this build yet

a6-beta18 (2026-12-28, built and tested without the game on one mac, not on the beta, not played): newer fex, newer dxmt,
one controller fix. for stability and for dx11, not for speed.

- fex is athei/FEX macos-patched of 2026-12-27 (`FEX_REF` 539790d). it fixes two of the three faults the translator test
  below found in a6-beta17: the upper half of a ymm register was lost when a handler repairs a fault, and an atomic add
  across two cache lines lost or repeated adds. also threads that link to a block that was just dropped, unchanged code
  that was translated again, and fex's own memory looking like the program's in VirtualQuery
- our fex patches were moved to it by hand. 0005 (the heap of a killed thread) and 0007 (appending blocks) are upstream
  now and gone here, 0012 is only the half upstream does not have, 0009 also checks that the stop worked
- `fex/0013` takes one upstream commit out (059f0d3): it counts on a newer wine that shows other processes the program's
  own page protection. ours shows the write trap's, so a WriteProcessMemory into a page with translated code could leave
  the page read-only for the program (READ, not reproduced)
- the rest of the new fex fits this wine as far as i can READ: the work list it looks at has the same layout, and wine
  reads only the low byte of the protection, so the new "only trapping writes" flag does nothing here
- 0/0 still gives the wrong sign of nan in fex, no fix for it upstream
- dxmt is athei/dxmt macos-patched of 2026-12-27 (`DXMT_REF` ad4dd3b), 84 commits newer. of the 24 dx11 checks made for
  the normal wine 16 fail on a6-beta17 (two of them crash), 0 on a6-beta18 (MEASURED). `own/dxmt/0001` is gone, upstream
  orders the occlusion count itself now
- `own/wine/0019`: after two or more pads left at once the next one that connects was never started until wine itself
  restarted. MEASURED: 10 of 10 on a6-beta17, 0 of 10 on a6-beta18 (`runtime/test/sp-padlate.c` with `runtime/test/sp-fakepad.c`, no real pad
  needed). the same fix as in the normal silver wine
- the other pad fix of the normal wine (`silver_pad_notify`, a pad connected after the game started) is not here: on
  a6-beta17 that pad was found 50 of 50 times, 40 of them on a busy mac, this wine sends the device message twice and the second one comes when the
  pad is ready
- MEASURED, a6-beta17 and a6-beta18 in turns: the whole gate has 0 failures, the translator checks fail only on the sign
  of 0/0, mach9's smoke set gives the same verdicts on both (fex alias_view_rx still fails). of the 20 speed numbers 18
  are the same (3%), many functions is 4% faster, the first run of new code 2% slower
- nothing but fex, dxmt and winebus differs in code from a6-beta17. the vulkan driver and vkd3d-proton are the same bytes,
  so the dx12 shader store is not built again
- the dx11 shader cache is made again after this update

a6-beta19 (built 2026-12-28 from 08f6150, on the beta since 2026-12-29, source only here): a6-beta18 with five more controller fixes the normal silver wine has got.

these were tried first on a linux x86_64 build of the same patched wine, with the fake pad and one module swapped at a
time (MEASURED there, 20 s runs of `runtime/test/sp-padrelay.sh`, the pad is replugged all the time). the numbers say
that the code is wrong and the fix right, not how often it happens on a mac.

- `own/wine/0020`: XInputEnable off and on, as when a window loses and gets the focus, could leave xinput's pad thread
  waiting with its lock held, so the next xinput call hangs until the pad sends something (`runtime/test/sp-padhold.c`).
  20 of 20 hang on a6-beta18 on the mac, 10 of 10 on linux without it, 0 of 10 with it
- `own/wine/0021`: a pad that goes away while it still starts left an entry for a removed device behind. the one thread
  that starts and removes devices then crashed on it, winedevice.exe was gone and no pad was noticed until wine started
  again. 1 of 10 runs of 120 s on a6-beta18 on the mac. linux: 6 of 6 runs crash without it, 0 of 6 with it; with only
  this fix 0 of 4, with every other fix but this one 4 of 4
- MEASURED on the mac as a package (2026-12-28), a6-beta18 against a6-beta19: sp-padhold 2 of 2 hang against 0 of 10,
  `sp-hidstorm.c` with freed memory filled 2 of 2 crash in the first second against 0 of 4 runs of 30 s, the relay test
  with freed memory filled 1 of 3 crash against 0 of 3, plain relay runs of 60 s 0 of 3 against 0 of 8
- `own/wine/0022`: a cancelled read of a pad that ends just before the cancel gets there. the cancel went by address and
  worked on freed memory, or on a newer request at the same address. on the normal wine winedevice died in 6 of 6 runs
  once freed memory was filled (`GlobalFlag` 0x20 for winedevice.exe). on linux without it 0 of 3 crashed with memory
  filled, but with 3 ms of delay before the cancel as well 3 of 3 did, and 0 of 3 with the fix
- `own/wine/0023`: a pad that comes back at once fails on the device names of the one that just went away and stays gone
  until it is connected again. without it 300 to 371 name collisions in each of 6 runs and the pad was there in 2 to 9
  of 19 seconds, with it 0 collisions and 12 to 17 of 19 seconds. it hid behind 0021: on a6-beta18 the crash comes first
- `own/wine/0024`: a request to a pad looked once whether the pad is gone and then used memory that the removal frees on
  another thread. never seen by itself: with a 40 ms pause put in after that look (closing, asking, cancelling, one place
  per build) 6 of 18 runs of `runtime/test/sp-hidstorm.c` crashed or hung without it, 0 of 18 with it (linux, freed memory
  filled, pads replugged every 200 ms; at 50 ms the test only opens wine's own mouse and shows nothing)
- the rest is as before (MEASURED): only ntoskrnl, hidclass, winexinput and the xinput modules differ in code from
  a6-beta18, the gate has 0 failures, mach9's smoke set and the d3d sweep give the same verdicts. all of this without the
  game and with a fake pad, no real one
- not here: new device names in winebus and hidclass as in the normal wine. 0 collisions of either in all these runs, and
  hidclass lets windows make the names here

a6-beta20 (built 2027-01-02 from 2caecef, source only here): a6-beta19 with more fixes for programs that hang or crash, and a driver
that can compile pipelines in the background.

- `own/wine/0025`: a program that quits hung for good when a dll waited, while the program ends, for a lock, a condition
  variable, a run-once or a timer of a thread that was already ended. MEASURED on the linux build of this wine: 8 of 17
  modes of `runtime/test/sp-exitwait.c` hang as x86_64 and 9 of 17 as i686, after it 0 of 340 runs, with the right exit
  code every time. such an exit takes about 0.25 s longer than a clean one. not tried on arm64 yet, and not known to be
  what keeps the game from quitting (the normal silver wine has the same fix)
- `own/wine/0026`: a program froze when it removed a window class with an icon, or gave it another icon, just as one of
  its threads ended: two locks taken in opposite order (user lock and loader lock). only until the program sets a cursor
  for the first time, so while it starts. MEASURED on the linux build with `runtime/test/sp-classicon.c`: 15 of 16 cases
  froze before, 0 of 16 after. found while checking another class bug of the normal wine, which this wine does not have.
  not known to have hit the game
- `own/wine/0027` to `0038`: fixes of the normal silver wine that this wine needs too (found there with its storm tests,
  `runtime/test/sp-storm.sh` in silver-palace-launcher). what each one is stands in the patch. MEASURED on the linux build
  of this wine with those tests, 64 and 32 bit: closing windows 4 of 14 wrong before and 0 after, the first window class
  hung before, thread pool timers hung, rpc failed with 1727, driver timers hung in 6 of 6 runs, sockets closed under a
  waiting call gave 40 wrong answers a run, all fine after. not built on a mac yet and not known to have hit the game.
  the commit message of `0027` to `0038` says all of them fail before and pass after here, that is too much: the text
  cache (0027), the three leaks and connection fixes 0030 to 0032, `0037` and `0038` were only shown failing on the normal
  wine, here they are just built and break nothing
- `own/wine/0039` to `0042`: the second lot of fixes from the normal silver wine (sp17). waits, timers and the thread pool
  end on time and do not follow the system clock (0039), a request with a bad size no longer hangs the program (0040),
  broken exe and dll files no longer lock up memory or stay in use (0041), a kept c++ error is not destroyed twice (0042).
  each one wrong before and right after on the linux build of this wine, 64 and 32 bit, numbers in the patches. the "on
  time" half of 0039 is macos only and was measured there with the normal wine, not with this one yet
- `own/wine/0043`: a tcp socket whose connection was refused can try again. macos never lets one, so programs got "already
  connected". MEASURED on linux with a shim that does what macos does (`runtime/test/ci-refused.sh` in
  silver-palace-launcher): fails before, fine after. not measured on a mac yet
- `own/wine/0044`: a program reads the memory it really uses, not the size of its address space, and a page file that counts
  the swap macos can still make. MEASURED on linux for `PrivateUsage` only (`runtime/test/sp-memnumbers.c` in
  silver-palace-launcher), the macos parts are not measured with this wine yet
- `own/wine/0045`: a controller that is slow to take its rumble, or never does, no longer stops the game's main thread.
  MEASURED on linux with a fake pad (`runtime/test/ci-padfreeze.sh` in silver-palace-launcher), not with a real one yet
- `own/wine/0046` to `0048`: one service manager after `wineboot -i` instead of two, and a slow service does not make the
  next one fail (0046), a registry file that a crash left empty or cut short comes back from the save before (0047), tls
  keys and certificates of a server are freed (0048). MEASURED on the linux build of this wine, 64 and 32 bit, each one
  wrong before and right after, numbers in the patches. not measured on a mac with this wine yet
- `own/wine/0049`: no slow 10 to 18 s after the window was hidden when amd's frame generation runs, which only happens with
  apple's d3dmetal. MEASURED in made-up time only (`runtime/test/return-gap.sh` in silver-palace-launcher), not in a game
- `own/wine/0050` to `0052`: window events still arrive after their window is gone (0050), text from several threads at once
  does not crash (0051), a video player that closes its work queue from its own callback does not freeze (0052). MEASURED on
  the linux build with `runtime/test/sp-libstorm.c` in silver-palace-launcher: 4 of 4 runs fail before, 0 of 4 after, each
  fix checked alone too. the fourth one of that lot, lost signals of thread pool waits, is left out: 0039 already looks at
  its update event first, and 30000 tries here lost none
- `own/wine/0053`: a thread with no stack left ends the program as on windows, before it vanished with its locks and the rest
  hung. `0054`: no crash in xaudio2 without an output device. MEASURED on the linux build, sp-memstorm.c and sp-soundstorm.c
  in silver-palace-launcher, wrong in every run before, nothing wrong after. not on a mac yet. what sp-drvstorm.c still finds
  wrong on this wine is known: drivers are not told about dlls and handles of other programs, that needs the server protocol
  changed, and then every module of mach9 would have to be replaced
- `upstream/wine/0016` to `0027`: what wine fixed after the 12.0-rc2 this wine is based on (101 commits up to 2026-12-23,
  rc3 included) and a game can meet. kept registers of a suspended thread (0016, 0018), stack bounds (0017), which
  `__finally` blocks an exception runs (0019, 0020), very long timeouts (0021), a thread that waited for a message only
  wine uses (0022), leaked handles and memory (0023, 0026), the cursor names key (0024), an old error code after a
  connection check (0025), stepping back in korean text (0027). MEASURED with `runtime/test/sp-rc3.c` on the linux build,
  3 runs each: `__finally` wrong in ntdll, msvcrt and ucrtbase and korean text wrong before, all right after. the same
  program does not show 0021, 0023 and 0025 failing before, and 0016, 0018 and 0024 are arm64 and mac code that linux does
  not build. left out: window menus, x11, 16-bit programs, xml, ntlm, storage files. the closed ime change (92fa9c76) too,
  mach9 needed two more fixes after it
- mach9 v0.9.1 (2026-12-28) is on wine 12.0-rc3 already and has about 100 more fixes of its own, a good part of them the
  same faults our patches fix. so moving the base is the next big step, not more single fixes
- left out: more room for the handler of a full stack
  (written for intel macs), and the longer wait for a second services.exe, which made a new prefix 28 s slower there
- the vulkan driver is athei/mesa of 2026-12-31 now (0c42cfc8, was 2026-12-25). it compiles pipelines on threads of its
  own, does not wait for them when a command list only binds them, keeps its disk cache over macos updates and puts fewer
  fences around image stores. not built or run on a mac with our patches yet
- `mesa/0002` is written new for it and much smaller. what it still adds: the game makes thousands of pipelines ahead of
  time after an install or an update and drops most at once (MEASURED on a6-beta13 and a6-beta17: 8 to 9 cores for more
  than 15 minutes). the new driver would compile all of those too, on 7 of 8 cores at normal priority. with the patch a
  dropped one leaves only its key, and a few low priority threads compile it when nothing else waits, over several starts
  if needed. on by default, `KK_LAZY_PIPELINES=0` is the plain driver.
  tried on linux against a fake metal where a compile takes 100 ms on average (MEASURED, 4 threads, made up numbers for
  metal, so only good for comparing): 200 pipelines made and dropped take 7.9 s with the old driver, 0.05 s with the new
  one. 80 pipelines made and most of them drawn with: 3.2 s old, 1.05 s new, 0.95 s new + patch. 3 s after 800 dropped
  ones the plain driver had compiled 128 shaders, with the patch 25. goes on after a quit and after kill -9, damaged cache files,
  two programs at once, failing compiles and pipelines dropped while they compile are fine, address sanitizer finds
  nothing in it, thread sanitizer only races in mesa's own nir and spirv code.
  the first form of the patch on a mac (small d3d12 programs, no game): 180 new pipelines 11.0 s without, 1.7 s with it
- fex is athei/FEX of 2026-12-31 (d30aef65, was 12-27): two hot functions no longer push each other out of the small
  lookup table, no branch for the suspend check at each block, no page query on a read fault, return targets are dropped
  together. all 11 patches of ours are on it. `fex/0003` only got a new cache number, `fex/0013` also takes back 84555e69b,
  which needs the same newer wine. both modules compile in the cloud, and fex's own asm tests (7704, a few skipped by fex)
  pass with our patches on linux arm64 (`.github/workflows/fex.yml`). not run on a mac yet
- dxmt is athei/dxmt of 2026-12-31 (e98af841, was 12-27), fixes only. all our patches and edits apply, not built yet
- fex can keep translated code on the disk (`FEX_DISKCACHE=1`). tried on linux arm64 with a python start that runs much
  code once (MEASURED, 5 runs, medians): 1535 ms without, 1381 ms with it, but the first start takes 1782 ms. 10% for a
  second file that grows, so it stays off. whether damage in that file is noticed is not checked
- `runtime/test/arm64-coldpipes.cpp` makes pipelines nobody has seen, uses one half and drops the other, and measures small
  frames meanwhile. `runtime/test/arm64-compare.sh` runs it and passbench on two or more wines in turns and prints one table.
  both tried on a linux wine with a software gpu only
- own/wine 0055 and 0056: letters that are still being put together (korean, japanese, chinese) show in chats that ask msctf
  for the keyboard, and a half typed one does not come back in the next chat. tried on a github mac with the normal wine
  (silver-palace-launcher, `wine-ime.yml`), here they only compile
- own/wine 0057: the sound goes on when headphones come or go. the program got an error for its latency in that moment.
  two edits of the x86_64 wine, proven there on a mac. here it only applies, the next mac build compiles it
- `mesa/0003`: `KK_PASS_STATS=10` logs how an average frame is split into encoders. off by default, for the next test
- tried and dropped: textures with views in another format without metal's pixel format view flag, so they stay compressed.
  MEASURED on the M5: 36 of 36 pairs read right, but metal's own checks (MTL_DEBUG_LAYER=1) refuse 32 of them, and the
  srgb ones it allows are no faster (100 %, only 16 bit float gained, 3.76 to 1.40 ms, and the game's are typed already)
- `upstream/wine/0028` to `0035`, from athei/wine of 2026-12-27 to 2027-01-01: QueryPerformanceCounter reads the cpu's
  counter and no longer goes through the unix side, a memory call with a bad result pointer no longer leaves every other
  thread waiting, an exception walk that never ended, x18 in contexts, memory calls into a process that crashes meanwhile,
  receives that finish at once, a signal inside malloc, a server crash when a process ends itself by ending another one.
  not taken: the return to emulated code without a signal (from metalsharp-wine, AGPL), the newer msync waits (they need
  a rework our tree doesn't have), the window changes (not looked at closely enough). the thread pool ones are 0062
  `sp-badresult.c`: on the old tree the first call hung every other thread, with 0029 all four kinds work (MEASURED on the
  linux build). `sp-clockcall.c`: what the counter costs and if it is right
- own/wine 0058: a big VirtualFree goes in steps, the other threads waited 24 ms per GB on the M5 (MEASURED, a6-beta19).
  from the x86_64 wine (silver_big_free). after the fix only measured on linux: 13-17 ms down to 2.5-6 per GB
- own/wine 0059 and 0060, also from the x86_64 wine: sound threads (xaudio2's mixing thread, "Pro Audio" ones) get the
  priority of wine's own sound threads, and FlushViewOfFile no longer holds the memory lock. priority seen on linux (15), not
  measured on a mac yet
- own/wine 0061: MEM_RESET without the memory lock on macos. what makes the others wait on a6-beta19, for 512 MB (MEASURED on the
  M5, sp-standstill.c of the launcher repo): flush view 144-164 ms (0060), MEM_RESET 25, unmap section 7.5, heap grow 12,
  decommit, release and heap free 10 (0058), protect 3. reading, copying and deleting files hold nobody up
- MEASURED on the M5 with 0028 to 0035 in: a clock call 39 -> 19 ns and right (sp-clockcall.c), sp-badresult.c hangs a6-beta19
  at the flush call and is fine now
- fex 0014: with 0058 in, other threads' VirtualQuery waits 1-2 ms for a free of 1 GB instead of 24, their allocations still
  waited for all of it (MEASURED on the M5). READ why: fex holds ThreadCreationMutex around every memory call. it lets go of it
  now when the range holds no code. `arm64-freerace.c` looks for old code running at a reused place. MEASURED on the M5:
  alloc and query wait 1.5-2.9 ms per GB now, both were 24 on a6-beta19. freerace 0 wrong in 4 runs, two builds broken on
  purpose give 29371 and 4 wrong. small command lists cost the same with and without it
- 0058, 0060 and 0061 on the M5 (MEASURED, 512 MB): flush view 164 -> 0.05 ms, MEM_RESET 25 -> 0.03, decommit, release and heap
  free 10-11.6 -> 1.3-1.6, heap grow 12.7 -> 1.5. left: unmap section about 8, unmap file 6, protect 3
- own/wine 0062: ten thread pool fixes from athei/wine of 2026-12-26 and 27 (in own/wine because they go on top of 0028 and 0039).
  wine's own threadpool test of 7ba5ef2 (MEASURED, linux build): the old ntdll fails 25 checks and then hangs, with 0062 0 of 4908
  in 3 runs. the first port was wrong (a restarted timeout on the other clock), that test caught it. same on the M5 (MEASURED,
  msync): 23 failed checks and a hang before, 0 of 4908 in 3 runs as x86_64 and 1 as arm64 after
- own/wine 0063, found by the x86_64 side: a program that ends itself turned wine's own locks off while its other threads were
  still in memory calls. `sp-exitrace.c` (MEASURED, linux build): 44 of 100 programs crashed or ended with the wrong code, 0 of
  600 after. with a lock left behind on purpose they still end, after 1.7 s. on the M5 (MEASURED): as arm64 126 of about 160
  wrong and 24 crash reports before, 0 of 900 after. as x86_64 and i686 under fex it never showed, before or after
- the package on the M5 (MEASURED, 2027-01-02, title screen, no sound, one start each of ~4.5 min): a6-beta19 119.95 fps and 230-237% cpu,
  a6-beta20 120.03 fps and 232-239%, memory the same, no error lines. nobody has played it yet, so nothing is known about the world
- after that package, for the next one: own/wine 0064. `sp-exitmix.c`, programs that end while their threads work with files, the
  registry, sockets, windows and the heap. MEASURED on the linux build: 39 of 164 programs wrong before (and 18 of 200 as i686), 0 of
  1500 after (0 of 1800 as i686). not run on a mac yet. the rest of 1205 is not here: our killed threads have SIGQUIT blocked already,
  the lock of the 64-bit heap under wow64 showed no difference, and the asserts in win32u's list of screens were never hit
- own/wine 0065, also for the next one: `sp-killending.c` ends 20000 threads right when they start or end. MEASURED on the linux
  build: the program hung for good in 4 of 4 runs, after it 0 of 6. as i686 it still hangs there (not looked at: fex ends 32-bit
  threads in its own way). `sp-flskill.c` ends threads while they run an fls callback: hung within 5 threads in 3 of 3 runs,
  after it 0 of 80 runs of 1000 threads. not run on a mac yet
- own/wine 0066, also for the next one: a 32-bit program that ends while its threads are in calls that use the 64-bit heap.
  MEASURED on the linux build with `sp-exitheap.c` as i686: 5 of 62 programs hung for good, after it 0 of 800. whether fex
  behaves the same on a mac is not known yet. a lock of a thread that was gone before the exit began: ends after 1.1 s (`sp-heapgone.c`)
- own/wine 0067, also for the next one: threads ended inside of fopen, readdir, localtime and so on. MEASURED on the linux
  build, `sp-exitmix.c` now also reads the process list: 3 of 300 programs ended with the wrong code, after it 0 of 1200
- own/wine 0068, also for the next one: threads of a 32-bit program ended in the middle of a call. MEASURED on the linux build
  with `sp-killquery.c` as i686: nobody got an answer any more after 26 rounds, after it 0 of 2160. as x86_64 it was fine before
- `sp-killcalls.c` does the same with files, folders, the registry, views, memory and process calls. nothing new found: every
  call still answers after 800 to 2000 rounds as x86_64 and 300 as i686, on the linux build
  (with the waiting for locks of 0010 taken out on purpose, folders hang in round 0 and the process calls kill the program)
- own/wine 0069, also for the next one: an image with sections on top of each other could hang the program inside of macos for
  good, unkillable. seen with the normal wine on the mac (10 of 10 in a test without wine), READ to be the same code here. the
  fix only compiled on linux so far, where that part isn't used
- own/wine 0070 and 0071, also for the next one: winhttp crashed on a request without a connection (`sp-noconnect.c`), and the
  thread pool could be one thread short, callbacks stayed in the queue for good: 17 of 20 rounds of `sp-poolshort.c`, after it 0.
  MEASURED on the linux build, x86_64 and i686
- own/wine 0073, also for the next one: five small leaks. MEASURED on the linux build over 12 s: input contexts 4.0 to 10.1 MB,
  after it flat at 4.5, work queues 6.4 to 8.7, after it flat at 5.7. the three others are READ only
- `check-patches.py` fails when a patch changes a shared header and ARM64_ALSO_BUILT doesn't name its modules
- fex is athei/FEX of 2027-01-01 (d9520e01): code another thread wrote is picked up at cpuid, iret and serialize too.
  fex 0003 refreshed for it (its cache number is 67 now). both modules compile in the cloud
- the faster start of the normal wine (`silver_boot_name`) is not here: this wine asks for the mac's name in the newer way.
  whether that is quick on every mac is not measured

## todo

- port `silver_launcher_dock`, `silver_fullscreen_corners`, `silver_spawn`, stage1-macos/0004, misc/0011 and the rest of ace-core
- port `silver_dxmt_timestamp` (dxmt itself is built here now: `dxmt` step, getdata, vram, encoder_hold edits)
- mach9 signs its PE files with a build key, my swapped modules are unsigned
- the driver step is the a6-beta15 candidate above. one thing it fixes that our own patch made worse: the 12/19 pin lacks "kk: Hash all the graphics state the shaders are built from", so two pipelines that differ only in depth clip/clamp, attachment maps, alpha to coverage or lines get one cache key and one is built from the other's shaders. stock mach9 only looks up when the app passes a pipeline cache; with our disk cache patch on (the launcher sets `MESA_SHADER_CACHE_DIR`) every pipeline is looked up, so a4 to a6-beta14 are more exposed (READ; whether the game has such a pair is not known). mach9's `smoke/vkclipcache.c` is the test and it fails on a6-beta14 (MEASURED, below)

## the gate

`runtime/test/arm64-gate.sh <wine dir>` is the game-free pass/fail set a package has to pass before it ships: wine's exit duty with a heap lock left by a killed thread (modes 9 and 10, every run meets the case), kills inside unix calls, code changed through a second view, killed threads and locks, the c runtime's buffer edges. it builds its tests with llvm-mingw (`LLVM_MINGW=$WORK/arm64/llvm-mingw`, warnings counted), makes a throwaway prefix and home in a new folder under `$TMPDIR` (or `GATE_OUT`: new or empty, never inside the checkout), prints one line per case and exits 0 only if every gating case of the whole table passed. each case's expectation, and where it comes from (a count measured on a6-beta13 before the case became a row, or by design), sits next to it in the script. cases that are expected to run stale code (dualx2 s, t, l, m with the shared-write answer off, and the same-view loop `L`, which the plain write trap never catches) fail on a clean pass too. `GATE_ONLY=<regex>` runs a part and then never exits 0 (3 if all of it passed), `GATE_INFO=1` adds the informational cases, `GATE_PRECHECK=<command>` is asked before every wine start. with the defaults it uses up to 4 prefixes at once for the lane cases and takes about 10 minutes (593 s and 546 s on a6-beta13).

first full run on a real package: 2026-12-24, a6-beta13, from a fresh clone of commit 6a99e8c with nothing from scratch on the path, `GATE_INFO=1`: 42 of 42 gating cases passed, no informational failure, 593 s (MEASURED). two things that pass without proving much: five of the six kill-8a rows never met their case in that run (0 orphaned heap locks in 40 runs each, only x86_64 mode 8 met it once), so the exit with a lock left over is shown by the heap rows, where modes 9 and 10 meet their case in every run (60 of 60 exited with 42, every mode 9 run with the lock left). kill-8b waited on the lock the killed thread left in 3 of 40 runs, as windows does (recounted after the classifier fix below with the watcher's positive line only: still 3, and all 15 hangs of the ready-flag rounds h5, h6a and h6b carry it, 0 silent). the hostgrain cases came from a wrong belief, that the host page is 16 KiB and wine's union of page protections would let an untrap of one 4 KiB page open its neighbours; mach9's loader runs with 4 KiB host pages (the entitlement above), all four cases ran 0 of 200 stale, and they now gate so a coarser host page can't come back unnoticed. `runtime/test/arm64-gate-selftest.sh` tests the gate itself with a fake wine and fake compilers (no wine, nothing built, about 2 minutes): a good package passes, and each planted fault gives the verdict it should (a stuck suspend, a clean pass of a stale case, a control that doesn't crash, a missed heap lock, 8b hangs without the lock and 8b crashes, a hang at the limit, a case with no runs, a missing compiler, no prefix, a partial or empty `GATE_ONLY`, a precheck stop, a refused `GATE_OUT`, and TERM in the middle of a lane case: out within 5 s and no wine started after). breaking the gate's own rules on purpose makes the matching scenario fail. a review of the whole diff on 2026-12-24 found five defects in the tests, all fixed with a scenario or check that fails without the fix: 8b counted a hang with NO lock left as windows behaviour (the gate matched "owned by the killed thread", which the watcher's negative line contains too; now the positive line only); hostgrain t could not report a lost trap (now a trap is claimed only when the code page's write is clearly slower than the plain writes, and case v checks that rule on fixed timings); a `GATE_OUT` with a missing parent became a folder at the filesystem root; 8b-other and 8b-crash planted their fault by chance and missed it one time in sixteen (now by run number); and the kill-scan rows could fail a good package when the kill left the heap lock owned, since the scan prints and walks the threads with the heap. such a run now says `scan: not judged` with a raw write right after the kill and exits with 43, the row needs at least one judged run and prints how many were not.

second full run, after those fixes: a6-beta13 again, fresh clone of commit 97ff178: 45 of 45 gating cases (the table grew by hostgrain v and by h and m becoming gating), no informational failure, 546 s (MEASURED). what it did not meet: all six kill-8a rows saw 0 orphaned locks and kill-8b waited 0 of 40 times, so again only the heap rows showed the exit with a lock left; and no kill-scan run was `not judged`, neither in that full run nor in the run of the changed rows just before it (10 of 10 judged, 0 not judged, on both rows each time), so that path has only been seen against the fake wine so far. it is the same three calls as the 8a exit (the read-only scan, a raw write, `ExitProcess`), and if it broke the row would fail, not pass.

a cleanup pass after that changed no verdict: the rules that hid behind a value got names (`8a` was `rc:42` with an extra count, `caught` was `re:FAIL` meaning the opposite of `re:`), the per-run verdict moved into one function, a run cut short by `GATE_PRECHECK` is no longer logged as a failed run, and the selftest got faster. the selftest also checks now that every program line the gate matches by text (the heap lock lines, `scan: not judged`, `STUCK`, `exiting`, `took a trap fault`, `done`) is still in the program's source: its fake wine prints hand copies of those lines, three of which had drifted, and a reworded printf would otherwise leave the selftest green while the real gate goes quiet.

third full run, after the cleanup: a6-beta13, fresh clone of commit 3e5d823: 45 of 45 gating cases, no informational failure, 586 s, and the selftest passed on macOS's bash 3.2 in 158 s (MEASURED). kill-8a x86_64 mode 8 met its case once (1 of 40 runs exited with the lock left, in this run and in the run of the changed rows just before it), the other five 8a rows didn't; kill-8b waited on the lock 3 of 40 times; kill-scan was again 10 of 10 judged on both rows, so the `not judged` path is still only seen against the fake wine.

## apple's x64 translator (off by default, not part of the package)

gptk 4.0 beta 4 has `CrossArchitecture.framework` plus a wine side (`libcrossarchitecture.dll` / `.so`): an x64 translator
that takes fex's place for x86_64 programs. i386 stays on fex. what the sources say (READ, 2026-12-28):

- wine picks it by itself: ntdll loads the dll named in the default value of `HKLM\Software\Microsoft\Wow64\amd64`. no patch
  needed. the dll also has to be in the prefix's system32, and the `.so` has to be a link so it finds the framework beside it
- it needs the same loader entitlement fex's hardware tso needs, so mach9's signed loader should do. yaagl ships it for a wine
  on the same mach9 v0.8.0 base, macos 26.4 and up
- all our fex fixes and settings stop counting with it, and it has none of mach9's extra calls (`__wine_fix_memory_info`,
  `__wine_notify_memory_write`)
- faults others report with it, in their own wines: flushed code in a second view stays old, a dll mapped as plain data
  crashes, wrong registers after a caught hardware exception, a guard page fault shown as an access violation, a suspend a
  tight loop never answers (about 1 run in 8), and one lock around every VirtualProtect that gets slow with many threads.
  our ntdll has the same code in those places, so expect them here too
- apple's files are under apple's licence and are not in this repo or in any package

`runtime/test/arm64-xlate.sh <wine dir> <crossarchitecture dir>` compares the two on a copy of a package: 14 checks (one for
each fault above and then some) and 20 speed numbers, taken fex apple apple fex. it proves which translator is loaded before
and after, and `XLATE_CONTROL=1` runs fex against fex to show the noise. the checks pass on a plain x86_64 wine, and the ones
with a `break` form fail there when broken. the whole gate runs under apple's with `GATE_PREFIX_CMD=<out>/to-apple.sh`.

result (MEASURED 2026-12-28, a6-beta17 on an m5 pro, macos 27.0.1, fex against fex stays within 0.97 to 1.03):

| apple's time / fex's time | |
|---|---|
| faster | protect with 8 threads 0.28, critical section 0.33, many functions 0.36, new code 0.50, protect 0.56, call 0.85 |
| the same (5%) | int, branch, sse, loadstore, lock, event, raise, query |
| slower | heap 1.10, api 1.15, avx2 1.76, `rep movsb` 13.5, x87 16 |

- wrong under apple's, every time: registers after a caught null read, and code flushed through a second view stays old
- wrong under fex, every time: the upper ymm half after a repaired fault, an atomic add across two cache lines (1 to 31
  of 400000 adds), the sign of 0/0. the first two are fixed in the fex of a6-beta18
- the suspend a tight loop never answers did not show: 25 of 25 on both
- the whole gate under apple's: 8 rows fail that pass with fex. four second-view rows, both gdikill x86_64 rows (stuck
  after killed threads), tryfault x86_64 (hangs), and one row that expects stale code and gets fresh code
- so it stays fex. not tried with the game: neither the speed there nor what the anti-cheat makes of it is known
- the launcher gets an experimental switch for it (setting `arm64_apple`, off). it copies the `.so` and the framework into the
  wine (`lib/wine/aarch64-unix`, `lib/external`) instead of linking them, and goes back to fex when x64 programs don't start.
  tested with a fake wine only so far

## host vulkan checks

`runtime/test/arm64-vk-host.sh <wine dir> <mach9 checkout>` builds mach9's `smoke/vk*.c` from a checkout of
https://github.com/athei/mach9 (zlib; used from the checkout, not copied here) and runs each on the package's
kosmickrisp: native arm64 programs, no wine, no window, cleared environment, the driver's disk cache off. each program
checks one driver fault that upstream fixed, so the table is run before and after a driver change. a row is judged by
the exit code as mach9's bundle step does (0 PASS, 1 or 3 WRONG, else NORUN). rows whose fault leaves gpu work that
does not end (vkupdate, vkoffset, vknest, vksparse) only run with `VKHOST_GPUWAIT=1`; vkhang and vkhidden are not in
the table and a name outside it is refused. `arm64-vk-host-selftest.sh` tests the runner with a fake compiler.
`arm64-package-selftest.sh` tests the part check of the build script's package step (see a6-beta16).

first runs, 2026-12-25, on a6-beta14's driver (the 12/19 pin `MESA_REV` 6ecb972 + mesa/0001), mach9 at 23e0ec8
(MEASURED; the first twelve WRONG rows twice with the same verdicts, the last three once): 8 PASS (vkalias,
vkinvariance, vkr64view, vkatomic64, vkatomic64lanes, vkatomic64umax, vktimestamp, vkstatsfs) and 15 WRONG, which is
the list of what the driver step has to fix:

- vkclipcache: a pipeline that differs from an earlier one only in depthClipEnable gets the earlier one's shaders from
  a pipeline cache and writes the wrong depth (0.900 for 0.750, 1.000 for 0.850, all 256 pixels), from a shared cache
  and from saved cache data; alone it is right. this is the cache key that mesa/0001 exposes more (see todo)
- vkcoherent: workgroups that wait for each other's stores to a coherent buffer, as unreal engine 5's nanite culling
  does: both faults there, "scans" and "loads", every workgroup gives up and up to 4,194,240 of 4,194,304 nodes are
  never visited. the game is ue5; what this does in the game is not known (not started in the world on arm64 yet)
- vkwaveloop: a subgroup operation before a break covers the wrong invocations (64 of 64 wrong in two of three results)
- vkendbarrier: a barrier at the end of a command buffer is dropped (texels and 258,048 words lost)
- vkunusedatt: draws with unused attachments write wrong colours
- vkaspectcopy, vkmsaspectcopy: depth-only and stencil-only copies, and single-aspect copies of multisampled images
- vkmiplod: the wrong mip halfway between two, and LOD queries with clamps
- vkstoreorder: the first of an invocation's two stores to a texel stays (tessellation evaluation, two views)
- vksparsebc, vksparsealias: sparse BC textures and aliased sparse images
- vkmemtypes: expects another vendor id for one game (not ours) and other memory type bits
- vkpassorder: consecutive render passes on one target, 16 cases (texels lost in a resolve, fewer barriers than passes)
- vksplit: one scenario of a render pass split into several encoders
- vkdepthbias: 61 of 130 depth bias cases on a D24 target

not judged: vksparse ran into its own watchdog in the first run (its bind stalls metal for 4 s on a driver that maps
in the wrong order; it is a wait row now) and the wait rows were skipped as meant. in the first run vkpassorder did
not link (the runner lacked `-lobjc`). nothing visible happened on the mac and memory pressure stayed normal. the
runner's selftest passes on macos's bash 3.2, with macos's own TMPDIR too (it ends in a slash, which an earlier
form of the selftest tripped over).

## trying a package

never point it at the prefix you actually play in. make a copy of the launcher's data folder (`cp -cR` = apfs clone, cheap) and `SILVER_HOME=<copy> silverctl.sh install-runtime --from <tar.xz>`, engine `dxmt`.
