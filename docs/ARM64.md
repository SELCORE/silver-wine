# Silver Wine for arm64 (no Rosetta)

Status: experimental. It builds, starts and opens the game window on the maintainer's Mac
(M5 Pro, macOS 27). It is not released and the launcher does not use it.

## What changes and what does not

The game is an x86_64 Windows program, so its code is always translated on an Apple silicon Mac.
The question is who translates it and what else gets translated with it.

```
x86_64 Silver Wine (released)            arm64 Silver Wine (this)
-----------------------------            ------------------------
game code (x86_64)                       game code (x86_64)
Wine + DXMT/D3DMetal (x86_64)            ............ FEX translates only the game's code
............ Rosetta 2 translates all    Wine + DXMT + vkd3d-proton (arm64, native)
macOS, Metal (arm64)                     macOS, Metal (arm64)
```

- x86_64 programs run as **ARM64EC** processes: Wine's DLLs are ARM64X (native code that x86_64
  code can call), and FEX (`libarm64ecfex`) runs the program's own x86_64 code. 32-bit programs
  (the official launcher's installers) go through FEX's WoW64 half.
- Direct3D to Metal translation stays. D3D10/11 is DXMT, D3D12 is vkd3d-proton on Mach9's Vulkan
  driver. **D3DMetal cannot be used**: Apple ships it as x86_64 PE files only.
- Rosetta 2 is not needed. Apple has said it will be largely discontinued with macOS 28.

## Base: Mach9

The arm64 build stands on [Mach9](https://github.com/athei/mach9) (zlib license), an arm64 Wine made
to be embedded in launchers: Wine 12.0-rc2 with its macOS arm64 series, FEX, DXMT, vkd3d-proton,
msync, SDL. Pinned: Mach9 v0.8.0, Wine fork tag `mach9-v0.8.0`, runtime bundle by sha256.

Why Silver Wine does not build its own loader: the Wine loader needs the entitlement
`com.apple.developer.cross-architecture-support` (4K pages, the low reserved area, hardware x86
memory ordering for FEX). macOS honours it only through a provisioning profile of the signing team.
So the package is Mach9's signed, notarized bundle with the Wine modules that Silver Palace's
patches change put in: `kernel32`, `kernelbase`, `ntdll`, `ntoskrnl.exe`, `winebus.sys`,
`winemac.drv`, `wineserver`. They are built from the same Wine commit with Mach9's own build
scripts, and the loader loads them because it is signed with library validation off. After that
`codesign --verify` on `wine.app` fails (a sealed resource changed); Wine still starts, since
macOS checks each binary against its own signature.

## Building

On an Apple silicon Mac with macOS 27 and Xcode:

```bash
export WORK=~/silver-wine-build/work-arm64     # its own folder, about 15 GB
runtime/build-wine-arm64.sh fetch              # Mach9 bundle, Mach9 scripts, Wine source
runtime/build-wine-arm64.sh tools              # llvm-mingw (no sudo), Homebrew formulae, checks
runtime/build-wine-arm64.sh patch
runtime/build-wine-arm64.sh build              # about 20 minutes on an M5 Pro
runtime/build-wine-arm64.sh install
runtime/build-wine-arm64.sh package            # $WORK/arm64/out/silver-wine-arm64-mach9-<ver>-<rev>.tar.xz
```

`build` runs Mach9's `build-wine.sh`. That script stops at FEX staging on a Mac where `/usr/local`
belongs to root (FEX installs its data folder by absolute path); the step accepts a stop there,
because the package takes FEX, DXMT and vkd3d-proton from Mach9's bundle anyway.

`runtime/build-wine-arm64.sh check` needs only git, curl and patch (any OS) and reports which of
the Silver patches and edits fit the arm64 Wine.

## What was tested (2026-12-19, M5 Pro, macOS 27)

| Check | Result |
|---|---|
| `wineboot -i`, `cmd /c ver`, `reg query` | work (Windows 10.0.19045) |
| x86_64 and i686 test programs (threads, GetProcAddress, floating point) | correct; native machine reported as ARM64 |
| winebus | SDL loop starts, libSDL2/libSDL3 loaded from the bundle (no pad plugged in) |
| tpshell | client name with `WINE_SILVER_TPSHELL=1` gets the `cc cc cc cc` stub in kernel32's X64 range; with `0`, or another program, the real ntdll address |
| a window (winemine) | opens and closes |
| the game, 80 s, tpshell off | window after 24.3 s (x86_64 build: 15.4 s), 3600x2338, no crash, about 113-120 FPS (120 cap) on a loading or title screen, CPU 308-338 %, memory 2.2 GB. Rendered through D3D12 (vkd3d-proton) with `dx=auto` |

Not known yet: whether the title screen is reached and login works, in-game speed against the
x86_64 build, DXMT (D3D11) with this game, and how ACE treats a game that runs under FEX. The one
run was stopped after 80 seconds; treat the numbers as a first look, not a benchmark.

## Open work

- Port to this Wine: `silver_hidden_pacing`, `silver_launcher_dock`, stage1-macos/0004, misc/0011,
  the remaining ace-core patches (docs/PATCHES.md).
- DXMT: port `silver_dxmt_timestamp` and build DXMT here instead of taking Mach9's.
- PE signatures: Mach9 signs its PE files with a build key; the replaced modules are unsigned.
- Launcher side: an arm64 runtime needs its own Windows prefix handling (an arm64 Wine updates the
  prefix it runs in), no D3DMetal engine, and no Rosetta check.

## Trying a package

Never point it at the prefix you play in. With the launcher's `silverctl.sh`, use a copy of the data
folder (`cp -cR` makes an APFS clone) and `SILVER_HOME=<copy> silverctl.sh install-runtime --from
<tar.xz>`, engine `dxmt`.
