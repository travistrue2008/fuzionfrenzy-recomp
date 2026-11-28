# Apple port plan: macOS `.app` and tvOS `.ipa` from one command

Status (2026-11-28):

- Phase 0: GO, with the Extended Virtual Addressing entitlement. On the Apple TV 4K (2nd gen, tvOS
  26.5, 2.9 GB RAM, 2094 MB available to the app) the default address space is about 9.4 GB
  (0x100000000-0x358000000) with the shared libraries in the middle: no 4 GB reservation fits, nor a
  sparse layout. Signed with a development profile that grants the entitlement, the space is 59 GB
  (to 0xFC0000000) and the runtime's layout passes unchanged. Sideloadly drops the entitlement (and
  appends the team id to the app identifier), so tvOS builds are signed on the Mac and installed with
  devicectl: `tools/tvos_probe/signed.sh` does this for the probe (Xcode automatic signing with
  the team of the "Apple Development" certificate), `tools/tvos_probe/build.sh run` launches it and prints the results.
- Phase 1: done. `./build_apple.sh <iso> --macos` builds a bundled, signed `.app` that boots the game
  from anywhere. The game folder mounted as `D:` is read-only on Apple, so the game's own writes
  there (`debugLog.txt`, `_T_E_S_T.___`) no longer land in the bundle. Linux rebuilt in the Ubuntu
  container, generated code byte-identical.
- Phase 2: macOS (`.icns` in the bundle) and Linux (window icon built into the executable, `.desktop`
  in the tarball) done. The Windows `.ico` is generated, but `XBE_WINDOWS_ICON` stays off until a
  Windows build has been tried with it. The tvOS asset catalog is generated; compiling it with
  `actool` needs the tvOS Simulator runtime installed (`xcodebuild -downloadPlatform tvOS`).
- Phase 3: done. `./build_apple.sh <iso> --tvos` builds MoltenVK 1.4.2 for tvOS from source once
  (out/deps), has `sdk/tools/apple/provision.sh` make the game's profile once (Xcode automatic signing,
  "tvOS Team Provisioning Profile: org.xbe-recomp.FuzionFrenzy", Extended Virtual Addressing), builds the
  `tvos` preset, signs, writes `out/package/FuzionFrenzy-tvOS.app` and `FuzionFrenzy.ipa` (1.7 GB), and
  installs on the paired Apple TV with devicectl (`--no-install` skips that). On the Apple TV the game boots
  from its bundle, MoltenVK runs on the A12 GPU at 1080p, and the scripted pad reaches a minigame; the log
  has no errors. The `tvos-sim` preset (needs MoltenVK's simulator slice) is not done.
- Phase 4: started. tvOS entry point (SDL_main) and data folder (Library/Caches) are in. Still open:
  saves surviving a Caches purge, background and resume, the Menu button, controller-only overlay,
  measured frame rate on the A12.
- Phase 5: not started.

The macOS arm64 port itself already builds and runs (`macos-*` presets, `XBE_APPLE_APP` in the SDK);
this plan finishes it as a self-contained app and adds tvOS.

## Goal

```
./build_apple.sh <path/to/game.iso> [--macos] [--tvos]     # neither flag: both
```

takes the user's own disc image and produces:

- `out/package/FuzionFrenzy.app`: macOS arm64, the game bundled inside, signed, double-click to play.
- `out/package/FuzionFrenzy.ipa`: tvOS arm64, the game bundled inside, signed with a development
  profile that grants Extended Virtual Addressing and installed on the Apple TV with `devicectl`.

## Decisions already made

| Topic | Decision |
| --- | --- |
| Distribution | Personal sideload only. No App Store, no TestFlight, so App Review rules (Siri Remote support, size limits, game data rights) do not apply. |
| Game data | Bundled into both apps. The macOS app stops needing a separate `assets` folder; the external lookups (beside the exe, Application Support) stay for development builds. |
| Installing on Apple TV | The build signs with a tvOS development profile that grants Extended Virtual Addressing (Xcode automatic signing with the team of the "Apple Development" certificate) and installs with `devicectl` over the network. Not Sideloadly: it re-signs without the entitlement, and the game cannot run without it (phase 0). |
| Signing on macOS | Ad hoc (`-`) stays the default; `XBE_APPLE_SIGN_IDENTITY` can take the "Apple Development" identity already in the keychain. |
| Toolchain | Xcode 26 must be installed (tvOS SDK, `actool`, `devicectl`), but the build is CMake + Ninja; the Xcode IDE is used only for one-time device pairing. |
| Icon | `icon-1024.png` (repo root, rounded macOS shape, tracked in git) is the base for macOS, Windows and Linux. tvOS gets full-bleed 5:3 layers built by `tools/make_icon.py` from the same artwork, with no rounded corners: tvOS rounds icons itself. |
| Shaders | HLSL to SPIR-V cannot be fully done at build time (shaders depend on game state). A seed cache harvested from play on the Mac is shipped; glslang stays linked as the fallback. |
| Other platforms | Windows and Linux must not change: every new CMake option defaults off, and generated code on Linux stays byte-identical to the baseline. |

## Phases

Each phase ends in something that can be checked on its own. Phase 0 comes first because it can rule
out tvOS entirely before any other tvOS work is spent.

### Phase 0: tvOS memory probe (go or no-go for tvOS)

The runtime reserves a 4 GB+ guest address space and maps the 64 MB physical window twice with
`vm_remap` (`sdk/runtime/kernel/memory.cpp:70-104`). tvOS limits per-process virtual memory and the
Simulator does not enforce it, so this must be tried on the device.

- A tiny tvOS app (no game, no SDL) that runs the exact `mmap` / `vm_remap` sequence from
  `memory.cpp`, writes through one view and reads through the other, and logs the result.
- Install with Sideloadly, read the result from the device log.
- **Done when:** the reservation succeeds on the Apple TV, or we know which entitlement it needs
  (`com.apple.developer.kernel.extended-virtual-addressing` or similar, if tvOS offers one) and whether
  Sideloadly keeps custom entitlements. If neither works, stop and rethink tvOS (for example a smaller
  guest window), before phases 3 and 4.

### Phase 1: macOS self-contained `.app` and the script (`--macos`)

SDK (`sdk/`, branch `macos-arm64`):
- `XBE_ASSETS_DIR` cache variable: where `add_xbe_image` reads `<xbe>` from. Default `assets/`, so
  Linux and Windows are unchanged.
- `XBE_BUNDLE_ASSETS` option (off by default): after the build and before signing, copy the game into
  `FuzionFrenzy.app/Contents/Resources/assets` with `cp -c` (APFS clone: instant, no extra disk).
  Excluded: `XDemos/` (unreachable, relaunch is unsupported on Apple), `debugLog.txt`,
  `_T_E_S_T.___`. Not into `Contents/MacOS`, which codesign treats as code.
- `FindAssets()` (`sdk/runtime/app/game_files.cpp:98-113`): also look in `<exe>/../Resources/assets`
  on macOS.
- Shared arm64 generated code: macOS and tvOS both generate into one folder
  (`out/generated-arm64/`) so `xbe_recomp` runs once for both.

Game repo:
- `build_apple.sh`:
  1. Check the toolchain (Xcode, cmake, ninja, python3).
  2. Extract the ISO with `tools/xiso_extract.py` into `out/game/` and check `default.xbe`'s SHA-1
     against `c6fb6082900532cde5fa8dbb7de8dfa202f0fdad`; reuse an existing good extraction. Never
     writes to the `assets` symlink.
  3. Write `config/game.toml` with `xbe_symbols` if it is missing (as `build.sh` does).
  4. Build the host tools (`macos-host-tools`).
  5. Build `macos-app` with `XBE_ASSETS_DIR=out/game`, `XBE_BUNDLE_ASSETS=ON`; copy the result to
     `out/package/FuzionFrenzy.app`.
- **Done when:** a fresh clone plus `./build_apple.sh game.iso --macos` gives an `.app` that boots the
  game from anywhere on disk with no `assets` folder beside it, and `codesign --verify --deep --strict`
  passes.

### Phase 2: icons for every platform

`tools/make_icon.py` already builds `icon-1024.png` from the logo. Add generation of:

| Platform | Output | Wired in by |
| --- | --- | --- |
| macOS | `FuzionFrenzy.icns` (16 to 1024 px) via `iconutil` | `CFBundleIconFile` in `sdk/cmake/AppleInfo.plist.in`, file in `Contents/Resources` |
| Windows | `FuzionFrenzy.ico` (16, 24, 32, 48, 64, 256 px) | an `.rc` with `1 ICON "FuzionFrenzy.ico"`, which the existing `LoadIconW(inst, MAKEINTRESOURCEW(1))` in `main.cpp` and `splash.cpp` already asks for; `llvm-rc` in `windows-cross`, `rc.exe` in `build.bat` |
| Linux | 256 px PNG embedded in the binary, `.desktop` file | `SDL_SetWindowIcon` (decoded by `image_decode.cpp`); `.desktop` + PNG added to the `release.sh` tarball |
| tvOS | `Assets.xcassets`: App Icon (400x240 @1x/@2x, 1280x768) as layers (back: dark backdrop extended to 5:3; middle: white logo and gold F; front: green pip and its glow), Top Shelf (1920x720, 2320x720 wide) | `actool` compiles `Assets.car`; `CFBundleIcons` in the tvOS plist |

All icon wiring sits behind options that are off by default. `icon-1024.png` and the derived icon
files are tracked in git. The artwork is adapted from a fan-made logo (malikwatkins on DeviantArt) of
the game's mark, recoloured here.

- **Done when:** each platform shows the icon (Finder and Dock, Explorer and taskbar, the Linux
  window, the Apple TV home screen with parallax).

### Phase 3: tvOS build system (`--tvos`)

- Dependencies cross-built for `appletvos` arm64:
  - SDL3: `CMAKE_SYSTEM_NAME=tvOS`, already supported by SDL.
  - MoltenVK: the tvOS slice of `MoltenVK.xcframework` (LunarG Vulkan SDK) or built from source with
    `fetchDependencies --tvos`. Homebrew's `libMoltenVK.a` is macOS-only.
  - glslang: the static build in `sdk/cmake/XbeRecomp.cmake:133-160` passes the tvOS toolchain
    settings through, not only `CMAKE_OSX_ARCHITECTURES`.
  - zlib from the SDK; toml++, imgui header or source only.
- `tvos` configure preset: `CMAKE_SYSTEM_NAME=tvOS`, `CMAKE_OSX_SYSROOT=appletvos`, arm64, deployment
  target 17.0, `XBE_HOST_TOOLS_DIR` pointing at `macos-host-tools`, `XBE_APPLE_APP=ON`,
  `XBE_BUNDLE_ASSETS=ON`. Plus `tvos-sim` (`appletvsimulator`) for fast iteration.
- Link set: drop `AppKit` and `IOKit`; add `UIKit`, `GameController`, `AVFoundation`,
  `AudioToolbox`, `CoreHaptics` and whatever else static SDL3 needs on tvOS.
- Bundle: flat (`FuzionFrenzy.app/FuzionFrenzy`), game in `FuzionFrenzy.app/assets` (found by the
  existing `FindAssets()` walk), tvOS Info.plist template (`MinimumOSVersion`, `UIDeviceFamily` 3,
  `UIRequiredDeviceCapabilities` arm64 + metal, launch screen, `CFBundleIcons`, the existing
  `GCSupportsControllerUserInteraction` and `ExtendedGamepad`).
- Bundle ID: `XBE_APPLE_BUNDLE_ID` set to a fixed ID under the user's own reverse domain, so
  reinstalls keep the app's data container (saves).
- Packaging: `Payload/FuzionFrenzy.app` zipped with `zip -0` (the data is already compressed) to
  `out/package/FuzionFrenzy.ipa`.
- **Done when:** the app installs with `devicectl` and launches to the splash or the first
  frame on the Apple TV.

### Phase 4: tvOS runtime

- **Entry point:** `#include <SDL3/SDL_main.h>` in `main_sdl.cpp` so SDL runs `main` from inside
  UIKit. Guest code already runs on spawned 64 MB-stack threads, and the main thread already owns
  event pumping.
- **Data directory:** `apple::DataDir()` (`sdk/runtime/app/apple_host.h:55-67`) keys off
  `Contents/MacOS`; on tvOS it would fall back to the read-only bundle. tvOS branch:
  - logs and `shadercache/`: `Library/Caches` (fine if purged).
  - emulated HDD (saves): recommended to keep it in `Library/Caches` and mirror the save files into
    `NSUserDefaults` (about a 500 KB limit) after each save, restoring them at launch if Caches was
    purged. Check the size of Fuzion Frenzy's saves first; if they are larger, use iCloud key-value
    storage or CloudKit instead.
- **Lifecycle:** on `SDL_EVENT_WILL_ENTER_BACKGROUND` pause the guest, stop Metal submission and
  flush saves; resume on `SDL_EVENT_DID_ENTER_FOREGROUND`. Submitting GPU work in the background gets
  the app killed.
- **Menu button:** set `SDL_HINT_APPLE_TV_CONTROLLER_UI_EVENTS` so a controller's Menu/B does not
  drop to the home screen during play.
- **Launch watchdog:** make sure nothing slow (first-run shader compiles) blocks the main thread
  before the first frame.
- **Input:** keyboard and mouse paths (`input_kbm`, F-key hotkeys, mouse caching) compile out or do
  nothing; a gamepad chord opens the overlay (imgui gamepad navigation is already on). A real
  controller is required; the Siri Remote is not supported.
- **Display:** the swapchain follows the `CAMetalLayer` size (1080p or 4K output).
- **Done when:** a full play session on the Apple TV: menus, a few minigames, save and reload,
  background and resume with the Home button, controller disconnect and reconnect.

### Phase 5: shader seed cache

- SPIR-V cache files go in a folder that does not include the per-device key (vendor, device,
  driver: `sdk/runtime/gpu/vulkan.cpp:922-931`); only `pipeline.bin` keeps the device key.
- Lookup order: read-only seed folder inside the bundle, then the writable cache.
- `build_apple.sh` copies a harvested seed set (from Mac play sessions) into both bundles when one is
  present.
- MoltenVK's SPIR-V to Metal conversion and Metal's own compile still happen on first sight per
  device; that part cannot be shipped.
- **Done when:** first-run hitches on the Apple TV are visibly reduced, and a shader missing from the
  seed set still compiles through glslang.

## Development loop

- macOS: the existing `macos-relwithdebinfo` / `macos-verbose` presets, running from the build
  folder with the Homebrew Vulkan loader and validation layer, no bundling. Unchanged.
- tvOS Simulator: `tvos-sim` preset, ad hoc signed, game files copied once into the app's data
  container (`xcrun simctl get_app_container booted <bundle id> data`) instead of bundling 2 GB on
  every build. Good for build and UI work; does not test the memory limits of phase 0.
- tvOS device: full app (about 2 GB) through `devicectl`. Each install may resend everything, so
  device installs are for milestones, not every edit. The Apple TV also gets paired with Xcode once
  so that `xcrun devicectl device copy from --domain-type appDataContainer` can pull logs.

## Risks

| Risk | Where it bites | Mitigation |
| --- | --- | --- |
| 4 GB guest reservation refused on tvOS | phase 0 | probe first; entitlement if one exists; otherwise redesign the guest window before further tvOS work |
| Saves lost when tvOS purges Caches | phase 4 | NSUserDefaults or iCloud mirror of the save files |
| `devicectl` install of a 2 GB app over the network | phase 3 | untested at this size; leave out `XDemos` and junk |
| First-sight shader compiles stutter on A-series GPUs | phase 5 | seed cache; measure frame times on device |
| CPU headroom on Apple TV (arm64 memory ordering costs about 8% CPU on Mac) | phase 4 | measure on device; the Mac runs at full speed with room to spare |
| Windows or Linux regressions | all phases | options off by default; Linux generated code byte-identical check (Ubuntu 24.04 container, as for the macOS commit); `windows-cross` build |
