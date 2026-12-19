# Releases

x86_64 packages, published as prereleases `wine-spN` (and `wine-spN-lite` since sp4) in
[silver-palace-launcher](https://github.com/SELCORE/silver-palace-launcher/releases). Base of all:
CrossOver 26.3.0 source, DXMT 0.80.

| Rev | Date | What changed |
|---|---|---|
| sp1 | 2026-12-11 | First Silver Wine: base patches, Endfield_FineWine patches (ACE support built in), tpshell workaround |
| sp2 | 2026-12-11 | tpshell workaround opt-in (`WINE_SILVER_TPSHELL=1`) |
| sp3 | 2026-12-12 | Hidden game window capped at 60 FPS (`silver_hidden_pacing`) |
| sp4 | 2026-12-12 | Mouse no longer held in a screen quarter after a 60/120 Hz change (`silver_retina_refresh`); first lite package |
| sp5 | 2026-12-12 | Official launcher's busy clock loop slowed once the game starts (`silver_tzpoll`) |
| sp6 | 2026-12-12 | The game starts with DXMT (`silver_dxmt_timestamp`) |
| sp7 | 2026-12-12 | No second Dock icon for the hidden official launcher (`silver_launcher_dock`) |
| sp8 | 2026-12-13 | DXMT reports one graphics memory value on unified memory (`silver_dxmt_vram`) |
| sp9 | 2026-12-13 | sp8 plus the license texts in `share/licenses/`; package as a whole under GPL 3.0 |
| sp10 | 2026-12-14 | SDL2 built in: DualSense, DualShock 4, Switch Pro as XInput pads |
| sp11 | 2026-12-14 | Stick and trigger dead zone (`silver_pad_deadzone`) |
| sp12 | 2026-12-15 | Installer sees free space on an external disk (`silver_volume_root`) |
| sp13 | 2026-12-18 | Dock and menu bar stay hidden under a full-screen game (`silver_fullscreen_dock`) |

Each package's `wine/SOURCES.txt` lists its exact sources and patches, and its `.sha256` file is
published next to it.

## arm64

Not released. Local builds so far (docs/ARM64.md): a1 (first that starts), a2 (tpshell as x86_64
code; first game run), a3 (adds `silver_fullscreen_dock`; not built yet).
