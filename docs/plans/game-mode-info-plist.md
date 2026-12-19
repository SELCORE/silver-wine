# game mode via an embedded Info.plist (plan, next spN)

macOS turns Game Mode on for a fullscreen app it thinks is a game. it decides that from the app's own
Info.plist (LSApplicationCategoryType = public.app-category.games, LSSupportsGameMode). the game window
belongs to the wine loader process, which has no bundle, so it never qualifies. the launcher app has the
games category but child processes don't inherit Info.plist keys (Apple DTS:
https://developer.apple.com/forums/thread/787774). right now the launcher only has the opt-in
gamepolicyctl switch, which needs Xcode.

idea: link an Info.plist into the loader binaries as a `__TEXT,__info_plist` section
(`-Wl,-sectcreate,__TEXT,__info_plist,<file>`), the standard way an unbundled Mach-O carries one.

```xml
<key>CFBundleIdentifier</key><string>io.github.selcore.silverwine</string>
<key>CFBundleName</key><string>Silver Palace</string>
<key>LSApplicationCategoryType</key><string>public.app-category.games</string>
<key>LSSupportsGameMode</key><true/>
```

todo
- find which binary owns the game window in sp14 (`lsappinfo info -only bundlepath,executablepath` on the game pid) and add the section only there (loader / preloader)
- check `otool -s __TEXT __info_plist` after the build
- test on the mac with gamepolicyctl off: fullscreen game, look for the Game Mode menu bar icon and `log stream --predicate 'subsystem == "com.apple.gamepolicy"'`
- also check the official launcher (same binary) doesn't trigger game mode while it sits hidden
- side effects: Dock name/icon of the game process, the silver-launcher-dock winemac edit, notarization of the runtime
- no game files touched, ACE only sees a different host binary section, low risk

status: script part in (12/20), not built yet.
- `silver_game_mode` (in SILVER_EDITS, x86_64 only) adds `LSApplicationCategoryType` games + `LSSupportsGameMode` to
  `loader/*info.plist.in`. wine already links that plist into the loader on macos (configure has
  `-sectcreate,__TEXT,__info_plist,loader/wine_info.plist`), so no new link flag. the edit stops the build if the
  template or the `__info_plist` flag isn't there, or if the plist already has one of the keys.
- `runtime/build-wine.sh game-mode-check` after bundle: lists every mach-o under bin/ and lib/wine/ that carries a
  plist and whether it has the keys. compare with `lsappinfo info -only executablepath` of the game pid (if the
  preloader is the main executable and has no plist, add the sectcreate there too).
- arm64 (mach9) not touched: its loader is mach9's signed binary.
- next: `patch` on an sp15 tree, build, bundle, game-mode-check, then the mac test above with the launcher's
  game_mode_force off. bump SILVER_REV when it ships. export-patches again so patches/ has it.
if it doesn't trigger game mode, drop it and keep the gamepolicyctl switch.
