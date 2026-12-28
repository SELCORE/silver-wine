# patches

what gets changed in wine and dxmt and how to switch each thing off. the build scripts are the source, `patches/` is just a dump for reading.

build order: crossover source (or mach9's wine fork on arm64) -> azur launcher's base patches (korean ime, game mode bundle, wineserver/audio fixes, dxmt gpu hang fixes; x86_64 only, two of the keyboard ones are redone for arm64 below, typing korean in game chat isn't) -> Endfield_FineWine patches (GPL 3, the ue5 + ACE stuff) -> my `silver_*` edits. each edit checks the code it's replacing and kills the build if the source looks different.

## Endfield_FineWine patches used

- stage1-macos/0001 - rosetta exception fixes. arm64: not needed
- stage1-macos/0004 - msync, keep alert index open on thread exit. arm64: needs porting
- stage1-macos/0005, 0006 - msync wait-all rollback, one waiter node per thread. arm64: ok
- stage1-macos/0012 - pipe2 only where macos has it. arm64: ok
- stage2-dwproton/em-backports 0001-0017 - ntoskrnl functions ACE's driver imports. arm64: already in wine 12
- stage2-dwproton/ace-core 0001-0020 - ntoskrnl callbacks, kernel objects, MDL, notify routines, lsass stub. arm64: only 0003-0006, 0012, 0014, 0015 fit so far
- stage2-dwproton/misc/0009, 0010 - tpshell workaround (GetProcAddress gives the protection shell an int3 stub for two ntdll dispatchers). opt-in on both
- stage2-dwproton/misc/0011 - NtDelayExecution relative waits on QPC. arm64: needs porting
- misc/0008 (wintrust) is left out on purpose

`runtime/build-wine-arm64.sh check` prints what currently fits on arm64.

## my wine edits

**silver_tpshell_retarget** (sp1, opt-in since sp2) - points misc/0010 at `SilverPalaceClient.exe` and `SilverPalaceClient-Win64-Shipping.exe`. on with `WINE_SILVER_TPSHELL=1`. arm64: yes

**silver_hidden_pacing** (sp3) - winemac. hidden / minimized / covered / other-space window gets max 60 drawables a second. the game was drawing ~105 fps for nobody and eating almost a full extra core. `WINE_SILVER_HIDDEN_FPS`, 0 = off. arm64: own version, `arm64_hidden_pacing` (a6-beta3)

**silver_retina_refresh** (sp4) - winemac. in retina mode the start display mode and the same mode at another refresh rate count as the same. before this, switching 60/120hz trapped the mouse in the top left quarter. no switch. arm64: yes

**silver_tzpoll** (sp5) - ntdll. the official launcher has a thread reading the clock in a busy loop; once the game is started that thread sleeps between reads. `WINE_SILVER_TZPOLL=0` to turn off. arm64: yes (needs the peb fixup below)

**silver_launcher_dock** (sp7) - winemac. hidden official launcher only has a dock icon while one of its windows is actually visible. `WINE_SILVER_LAUNCHER_DOCK=1` turns it off. arm64: not ported

**silver_sdl + silver_pad_sdl** (sp10) - wine built with sdl2. dualsense, ds4, switch pro etc. reach the game as xinput (the game only reads xinput). undo with registry `WineBus\Devices\054C Hidraw=1`. arm64: yes, mach9 ships sdl

**silver_pad_deadzone** (sp11) - winebus. small stick/trigger dead zone and no report when nothing changed, otherwise the game keeps flipping prompts between pad and keyboard. `WINE_SILVER_PAD_DEADZONE`, 0 = off. arm64: yes

**silver_volume_root** (sp12) - kernelbase. `GetVolumeInformationW` accepts `Z:\Volumes\<disk>\`. the installer showed "Storage available: -1B" on external disks. no switch. arm64: yes

**silver_fullscreen_dock** (sp13) - winemac. while a fullscreen window is in front, dock and menu bar are hidden so screen edges don't pull them (and the mac cursor) up. `WINE_SILVER_FULLSCREEN_DOCK=1` turns it off. arm64: yes

**silver_fullscreen_corners** (sp14) - winemac. in a fullscreen game the pointer stays 2 pt inside the screen edges, so hot corners don't fire. `WINE_SILVER_EDGE_INSET` sets the points, 0 = off. arm64: not ported

**silver_audio_cushion** (sp14) - winecoreaudio. the shared audio buffer is at least 60 ms (wine gave the game 42.7) and fades out instead of clicking if it still runs dry. gaps show up as `silver-audio:` lines in the log. `WINE_SILVER_AUDIO_MIN_MS`, 0 = off, `WINE_SILVER_AUDIO_LOG=0` for no lines. arm64: yes (a6-beta3)

**silver_spawn** (sp14) - ntdll. new processes start with posix_spawn instead of a double fork. forking a game with several GB froze it for 0.1-0.25 s every time it started a web helper, which also made the sound pop. `WINE_SILVER_SPAWN=0` turns it off. arm64: not ported

**silver_yield** (sp15) - ntdll. a thread that has been calling yield without a break for 500 us naps 50 us per call until it does something else. the render thread was yielding 2.1 million times a second on dxmt. `WINE_SILVER_YIELD_SPIN_US` / `WINE_SILVER_YIELD_SLEEP_US`, sleep 0 = off. no change on d3dmetal. arm64: yes

## my dxmt edits

**silver_dxmt_timestamp** (sp6) - d3d11. a TIMESTAMP query is ready once an event issued after it is signalled. without this the game dies at start on dxmt. arm64: not ported, mach9's dxmt is different there

**silver_dxmt_getdata** (sp15) - d3d11. a thread that keeps asking for the same unfinished query waits on dxmt's metal event (1 ms at most per wait) instead of asking 5.6 million times a second. together with silver_yield the title screen went 325% -> 165% cpu, same 120 fps. `WINE_SILVER_DXMT_POLL_WAIT_MS=0` turns it off, `WINE_SILVER_DXMT_POLL_SPIN` is how many polls before it waits. arm64: yes

**silver_dxmt_vram** (sp8) - dxgi. on unified memory one number (a share of ram, capped at what metal recommends) is used for both adapter vram and local budget, non-local budget 0. arm64: yes

**silver_dxmt_encoder_hold** (sp16 / arm64 a6) - winemetal. keeps an extra ref on every metal command encoder until endEncoding. force quit kills the dxmt encode thread, pthread_exit drains its autorelease pool and an encoder that was still open got freed, metal then aborts the whole process ("Command encoder released without endEncoding", crash report on every 5-10th force quit). no switch, nothing changes in normal use. arm64: yes

## arm64 only

- **arm64_thunk_guard** - clang defines `__x86_64__` for ARM64EC too, so x86 asm behind `#ifdef __x86_64__` ends up in the arm assembler. ace-core/0014's thunk gets `!defined(__arm64ec__)`
- **arm64_tzpoll_peb** - unix-side `NtCurrentTeb()` is NULL while the very first process starts, silver_tzpoll read through it and wine segfaulted on wineboot. reads ntdll's `peb` instead
- **arm64_tpshell** - the int3 stub has to be real x86_64 code because fex runs it. moved to `dlls/kernel32/tpshell_x64.c` with `#pragma makedep arm64ec_x64`
- **arm64_ascii_keymap** (a5) - winemac. with a layout that has no latin letters on (korean, kana, zhuyin, russian, thai, arabic...) `MapVirtualKey` said the W key is ㅈ or て or Ц. the key map comes from the mac's ascii layout then. went through all 140 of macos's layouts like that, WASD is WASD on every one, the 122 ascii ones (azerty, qwertz, dvorak too) don't change. same rule as the base patch x86_64 gets. `WINE_MAC_NATIVE_KEYMAP=1` turns it off
- **arm64_layout_switch** (a5) - winemac. a windows program can't switch the mac's input source anymore, its request is refused. x86_64's base patch lets the program keep its layout, here imm32 looks at that layout to decide if the input method gets the keys, so they have to stay the same. `WINE_MAC_ALLOW_LAYOUT_SWITCH=1` turns it off
- **arm64_hidden_pacing** (a6-beta3) - winemac. silver_hidden_pacing for mach9's winemac, uses the window's occlusion state because there is no display link to ask
- **arm64_guard_above_stack** - ntdll. a guard page right above a thread's own stack raises its exception. the page after the end counted as stack, so the guard was dropped without a word. no switch
- **kosmickrisp-disk-cache** (a4) - mesa, the vulkan driver under vkd3d-proton. keeps the shaders it converted to metal on disk, before that it redid all of them at every start. off unless `MESA_SHADER_CACHE_DIR` is set, see [ARM64.md](ARM64.md). this one was a real patch file (`patches/arm64/mesa`), not an edit function. gone in a6-beta15: the newer upstream driver keeps a disk cache of its own, so the folder is empty now
- **patches/arm64/upstream** (a6) - fixes from other projects, applied before the edits, each file says where it's from and its license. list in [ARM64.md](ARM64.md)
- **patches/arm64/own**, **patches/arm64/fex** (a6-beta6) - our own fixes as patch files, applied last. what each one is for: the first lines of the file and [ARM64.md](ARM64.md). own/wine 0015 and 0016 (next candidate) are macos-only in effect: `longjmp` there resets the signal mask of every thread (sigprocmask), so the kill path and `__TRY` use `_setjmp`/`_longjmp`

## engine defaults

packages carry `wine/share/wine/azur-engine.env`, env vars every wine process picks up unless already set (`AZUR_NO_ENGINE_DEFAULTS=1` skips it). see `write_engine_env` in build-wine.sh.

## adding an edit

1. write the `silver_*` function in build-wine.sh, add its line to `SILVER_EDITS` (or `SILVER_DXMT_EDITS`)
2. `patch`, `build`, `bundle`, `package`, then try it with the launcher's `silverctl.sh install-runtime --from <tar.xz>`
3. re-export `patches/` and add it to this file. `runtime/check-patches.py` (CI runs it) tells you if you forgot
4. for arm64 add it to `ARM64_EDITS` (or `ARM64_DXMT_EDITS`) once `check` says it fits
