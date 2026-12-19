# releases

x86_64 packages, published as prereleases `wine-spN` (+ `wine-spN-lite` since sp4) over in [silver-palace-launcher](https://github.com/SELCORE/silver-palace-launcher/releases). all on crossover 26.3.0 source + dxmt 0.80.

- **sp1** (12-11) first one. base patches + Endfield_FineWine (ACE), tpshell workaround
- **sp2** (12-11) tpshell is opt-in now (`WINE_SILVER_TPSHELL=1`)
- **sp3** (12-12) hidden game window capped at 60 fps
- **sp4** (12-12) mouse stuck in a screen quarter after 60/120hz change fixed. first lite package
- **sp5** (12-12) official launcher's busy clock loop slowed down once the game starts
- **sp6** (12-12) game starts with dxmt
- **sp7** (12-12) no second dock icon for the hidden launcher
- **sp8** (12-13) dxmt reports one vram number on unified memory
- **sp9** (12-13) same as sp8 + license texts, package is GPL 3 as a whole
- **sp10** (12-14) sdl2 built in: dualsense, ds4, switch pro as xinput
- **sp11** (12-14) stick/trigger dead zone
- **sp12** (12-15) installer sees free space on external disks
- **sp13** (12-18) dock and menu bar stay hidden under a fullscreen game
- **sp14** (12-19) hot corners don't fire in fullscreen, new processes start without freezing the game, 60 ms audio buffer
- **sp15** (12-20) dxmt stops burning two cores on waiting (title 325% -> 165% cpu)

(all 2026.) exact sources of each package are in its `wine/SOURCES.txt`.

## arm64

prereleases `wine-arm64-aN`, same place. experimental, needs macos 27.

- **a1** local only, first one that starts
- **a2** (12-19) first public one. tpshell as x86_64 code, first game run
- **a3** local only. own dxmt build (getdata + vram), yield, fullscreen dock
- **a4** (12-20) a3 + shaders kept on disk for dx12
