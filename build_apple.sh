#!/usr/bin/env bash
# Fuzion Frenzy - Apple builds from your own disc image, with the game bundled inside.
#
#   ./build_apple.sh <path/to/game.iso> [--macos] [--tvos] [--no-install]     # neither platform: both
#
#   out/package/FuzionFrenzy.app        macOS arm64, double-click to play
#   out/package/FuzionFrenzy-tvOS.app   tvOS arm64, installed on the paired Apple TV unless --no-install
#   out/package/FuzionFrenzy.ipa        the same tvOS app as an .ipa
#
# tvOS signs with a development profile that grants Extended Virtual Addressing, which the game needs there;
# sdk/tools/apple/provision.sh has Xcode make it once (the Apple ID signed in to Xcode). Installers that
# re-sign (Sideloadly) drop that entitlement, so the .ipa is not for them.
#
# Steps: extract the disc (tools/xiso_extract.py) into out/game and check its default.xbe is the release this
# port is made from; write config/game.toml if it is missing; recompile once into out/generated-arm64 (shared by
# both targets); build and bundle. A good extraction from an earlier run is reused. The assets folder is never
# read or written. See docs/apple-port-plan.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

GAME_XBE="default.xbe"
GAME_EXE="FuzionFrenzy"
XBE_SHA1="c6fb6082900532cde5fa8dbb7de8dfa202f0fdad"
GAME_DIR="out/game"
GEN_DIR="out/generated-arm64"
PACKAGE="out/package"

usage() { echo "usage: $0 <path/to/game.iso> [--macos] [--tvos] [--no-install]" >&2; exit 2; }
fail() { echo "  $*" >&2; exit 1; }

ISO=""
MACOS=0
TVOS=0
INSTALL=1
TVOS_BUNDLE_ID="org.xbe-recomp.$GAME_EXE"
MOLTENVK_TAG="v1.4.2"   # the Homebrew molten-vk release the macOS build links
for arg in "$@"; do
    case "$arg" in
        --macos) MACOS=1 ;;
        --tvos) TVOS=1 ;;
        --no-install) INSTALL=0 ;;
        -h|--help) usage ;;
        -*) echo "unknown option $arg" >&2; usage ;;
        *) [ -z "$ISO" ] || usage; ISO="$arg" ;;
    esac
done
[ -n "$ISO" ] || usage
[ "$MACOS$TVOS" = "00" ] && { MACOS=1; TVOS=1; }
[ -f "$ISO" ] || fail "no disc image at $ISO"
ISO="$(cd "$(dirname "$ISO")" && pwd -P)/$(basename "$ISO")"

echo
echo "  Fuzion Frenzy - Apple build"
echo "  ================================================"
echo

# 1. toolchain
echo "[1/4] Toolchain"
[ "$(uname -s)" = Darwin ] || fail "this script builds the Apple targets and runs on macOS only"
MISSING=""
for tool in xcrun clang clang++ cmake ninja python3 shasum; do
    command -v "$tool" >/dev/null 2>&1 || MISSING="$MISSING $tool"
done
[ -z "$MISSING" ] || fail "missing:$MISSING (Xcode, then: brew install cmake ninja)"
if [ "$TVOS" = 1 ]; then
    xcrun --sdk appletvos --show-sdk-path >/dev/null 2>&1 || fail "no tvOS SDK: install Xcode with the tvOS platform"
fi
echo "      $(clang --version | head -n 1)"

# 2. the game, extracted from the disc and checked
echo "[2/4] Game files"
stamp="$GAME_DIR/.extracted-from"
iso_id="$ISO $(stat -f '%z %m' "$ISO")"
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$iso_id" ] && [ -f "$GAME_DIR/$GAME_XBE" ]; then
    echo "      reusing $GAME_DIR (extracted from this image before)"
else
    rm -rf "$GAME_DIR"
    mkdir -p "$GAME_DIR"
    echo "      extracting $(basename "$ISO") to $GAME_DIR ..."
    python3 -I tools/xiso_extract.py extract "$ISO" "$GAME_DIR" --force >/dev/null ||
        fail "could not read $ISO as an Xbox disc image"
    [ -f "$GAME_DIR/$GAME_XBE" ] || fail "the disc has no $GAME_XBE - is this the Fuzion Frenzy disc?"
fi
sha="$(shasum "$GAME_DIR/$GAME_XBE" | cut -d' ' -f1)"
if [ "$sha" != "$XBE_SHA1" ]; then
    rm -f "$stamp"
    fail "$GAME_XBE on this disc is $sha, not the USA release this port is made from ($XBE_SHA1)"
fi
echo "$iso_id" > "$stamp"
echo "      $GAME_XBE matches the USA release"

# 3. symbols (once) and the host tools a cross build runs
echo "[3/4] Recompiler"
if [ ! -f config/game.toml ] || [ "$TVOS" = 1 ]; then
    cmake --preset macos-host-tools >/dev/null
    cmake --build --preset macos-host-tools >/dev/null
fi
if [ -f config/game.toml ]; then
    echo "      config/game.toml already present"
else
    mkdir -p config
    out/build/macos-host-tools/xbe_symbols "$GAME_DIR/$GAME_XBE" sdk/xdk --out config/game.toml
fi
echo "      code is generated into $GEN_DIR, shared by the macOS and tvOS builds"

# 4. the apps
echo "[4/4] Apps"
mkdir -p "$PACKAGE"
COMMON=(-DXBE_ASSETS_DIR="$ROOT/$GAME_DIR" -DXBE_GENERATED_DIR="$ROOT/$GEN_DIR")
if [ "$MACOS" = 1 ]; then
    echo "      macOS: first build recompiles $GAME_XBE, expect a long build ..."
    cmake --preset macos-app "${COMMON[@]}" >/dev/null
    cmake --build --preset macos-app
    rm -rf "$PACKAGE/$GAME_EXE.app"
    cp -cR "out/build/macos-app/$GAME_EXE.app" "$PACKAGE/"
    [ -f "$PACKAGE/$GAME_EXE.app/Contents/Resources/assets/$GAME_XBE" ] || fail "the .app holds no bundled game"
    codesign --verify --deep --strict "$PACKAGE/$GAME_EXE.app" || fail "the .app does not verify"
    echo "      wrote $PACKAGE/$GAME_EXE.app ($(du -sh "$PACKAGE/$GAME_EXE.app" | cut -f1))"
fi
if [ "$TVOS" = 1 ]; then
    # MoltenVK for tvOS: Homebrew's is macOS only, so it is built from source once (the same release)
    MVK="out/deps/MoltenVK"
    MVK_LIB="$MVK/Package/Release/MoltenVK/static/MoltenVK.xcframework/tvos-arm64_arm64e/libMoltenVK.a"
    if [ ! -f "$MVK_LIB" ]; then
        echo "      tvOS: building MoltenVK $MOLTENVK_TAG for tvOS once, expect a long build ..."
        mkdir -p out/deps
        [ -d "$MVK" ] || git clone --quiet --depth 1 --branch "$MOLTENVK_TAG" https://github.com/KhronosGroup/MoltenVK.git "$MVK"
        (cd "$MVK" && ./fetchDependencies --tvos >../moltenvk-deps.log 2>&1 && make tvos >../moltenvk-build.log 2>&1) ||
            fail "MoltenVK for tvOS did not build (see out/deps/moltenvk-*.log)"
    fi
    # a development profile granting Extended Virtual Addressing, which the 4 GB guest space needs on tvOS
    # (docs/apple-port-plan.md, phase 0); made once by Xcode's automatic signing and reused while valid
    PROV="out/provision/$GAME_EXE"
    sdk/tools/apple/provision.sh "$TVOS_BUNDLE_ID" sdk/cmake/tvos.entitlements "$PROV" || fail "no tvOS signing profile"
    echo "      tvOS: first build recompiles $GAME_XBE unless the macOS build already did ..."
    cmake --preset tvos "${COMMON[@]}" -DXBE_APPLE_BUNDLE_ID="$TVOS_BUNDLE_ID" \
        -DXBE_APPLE_PROFILE="$ROOT/$PROV/embedded.mobileprovision" -DXBE_APPLE_ENTITLEMENTS="$ROOT/$PROV/signing.entitlements" \
        -DXBE_APPLE_SIGN_IDENTITY="$(cat "$PROV/identity.txt")" >/dev/null
    cmake --build --preset tvos
    rm -rf "$PACKAGE/$GAME_EXE-tvOS.app"
    cp -cR "out/build/tvos/$GAME_EXE.app" "$PACKAGE/$GAME_EXE-tvOS.app"
    [ -f "$PACKAGE/$GAME_EXE-tvOS.app/assets/$GAME_XBE" ] || fail "the tvOS .app holds no bundled game"
    codesign --verify --strict "$PACKAGE/$GAME_EXE-tvOS.app" || fail "the tvOS .app does not verify"
    # the .ipa: the same signed app in Payload/, stored (the game data is already compressed)
    stage="out/package/ipa"
    rm -rf "$stage" "$PACKAGE/$GAME_EXE.ipa"
    mkdir -p "$stage/Payload"
    cp -cR "$PACKAGE/$GAME_EXE-tvOS.app" "$stage/Payload/$GAME_EXE.app"
    (cd "$stage" && zip -qry -0 "$ROOT/$PACKAGE/$GAME_EXE.ipa" Payload)
    rm -rf "$stage"
    echo "      wrote $PACKAGE/$GAME_EXE-tvOS.app and $PACKAGE/$GAME_EXE.ipa ($(du -sh "$PACKAGE/$GAME_EXE.ipa" | cut -f1))"

    # install on the paired Apple TV (APPLE_TV: its devicectl name or identifier; default the first available)
    if [ "$INSTALL" = 1 ]; then
        DEVICE="${APPLE_TV:-$(xcrun devicectl list devices 2>&1 | awk '/Apple TV/ && /available/ {for (i = 1; i <= NF; i++) if (length($i) == 36 && $i ~ /^[0-9A-F-]+$/) {print $i; exit}}')}"
        if [ -z "$DEVICE" ]; then
            echo "      no paired Apple TV available: install $PACKAGE/$GAME_EXE-tvOS.app with devicectl later"
        else
            echo "      installing on the Apple TV ($DEVICE), about 2 GB over the network ..."
            xcrun devicectl device install app --device "$DEVICE" "$PACKAGE/$GAME_EXE-tvOS.app" >out/package/install.log 2>&1 ||
                { cat out/package/install.log >&2; fail "install on the Apple TV failed"; }
            echo "      installed: open $GAME_EXE on the Apple TV, or: xcrun devicectl device process launch --device $DEVICE $TVOS_BUNDLE_ID"
        fi
    fi
fi

echo
echo "  Done."
echo
