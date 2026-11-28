#!/usr/bin/env bash
# Build the tvOS memory probe (docs/apple-port-plan.md, phase 0) as an .ipa for Sideloadly.
#
#   tools/tvos_probe/build.sh [device|sim|run]      # default: device
#
# device: out/tvos_probe/device/MemoryProbe.ipa, ad hoc signed with probe.entitlements (Extended Virtual
#         Addressing) - Sideloadly re-signs it with your account.
# sim:    builds for the tvOS Simulator, installs and launches it on the booted simulator, prints the results.
#         The Simulator does not enforce the device's memory limits, so only the device run decides.
# run:    launches the probe already installed on the paired Apple TV (PROBE_DEVICE: its devicectl name or
#         identifier; default the first available Apple TV) and prints the results. Builds nothing.
set -euo pipefail

MODE="${1:-device}"
BUNDLE_ID="${PROBE_BUNDLE_ID:-org.xbe-recomp.memoryprobe}"
if [ "$MODE" = run ]; then
    DEVICE="${PROBE_DEVICE:-$(xcrun devicectl list devices 2>&1 | awk '/Apple TV/ && /available/ {for (i = 1; i <= NF; i++) if (length($i) == 36 && $i ~ /^[0-9A-F-]+$/) {print $i; exit}}')}"
    [ -n "$DEVICE" ] || { echo "no paired Apple TV available (set PROBE_DEVICE)" >&2; exit 1; }
    # --console waits for the app to exit, which it never does: stop waiting once the result is in
    perl -e 'alarm 30; exec @ARGV' xcrun devicectl device process launch --device "$DEVICE" --terminate-existing \
        --console "$BUNDLE_ID" 2>&1 | sed -nE 's/.*probe: //p; /RESULT:/q' || true
    exit 0
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$ROOT/out/tvos_probe/$MODE"
APP="$OUT/Payload/MemoryProbe.app"

case "$MODE" in
    device) SDK=appletvos; TARGET=arm64-apple-tvos17.0; PLATFORM=AppleTVOS ;;
    sim)    SDK=appletvsimulator; TARGET=arm64-apple-tvos17.0-simulator; PLATFORM=AppleTVSimulator ;;
    *) echo "usage: $0 [device|sim|run]" >&2; exit 2 ;;
esac

rm -rf "$OUT"
mkdir -p "$APP"
xcrun -sdk "$SDK" clang -target "$TARGET" -fobjc-arc -O2 -Wall \
    "$HERE/main.m" -framework UIKit -framework Foundation -framework CoreGraphics -o "$APP/MemoryProbe"

SDK_VERSION="$(xcrun -sdk "$SDK" --show-sdk-version)"
cat > "$APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>MemoryProbe</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>MemoryProbe</string>
    <key>CFBundleDisplayName</key><string>Memory Probe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$PLATFORM</string></array>
    <key>DTPlatformName</key><string>$SDK</string>
    <key>DTSDKName</key><string>$SDK$SDK_VERSION</string>
    <key>MinimumOSVersion</key><string>17.0</string>
    <key>UIDeviceFamily</key><array><integer>3</integer></array>
    <key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>
    <key>UILaunchScreen</key><dict/>
</dict>
</plist>
EOF

if [ "$MODE" = sim ]; then
    codesign --force --sign - "$APP"
    xcrun simctl install booted "$APP"
    xcrun simctl launch --terminate-running-process booted "$BUNDLE_ID" >/dev/null
    perl -e 'select(undef, undef, undef, 4)'   # let it run
    xcrun simctl spawn booted log show --last 1m --style compact \
        --predicate 'process == "MemoryProbe" AND eventMessage BEGINSWITH "probe:"' | grep "probe:" | sed -E 's/.*probe: //'
else
    # ad hoc, carrying the entitlement request: an installer that re-signs (Sideloadly) can see it and carry it over
    codesign --force --sign - --entitlements "$HERE/probe.entitlements" "$APP"
    (cd "$OUT" && rm -f MemoryProbe.ipa && zip -qry MemoryProbe.ipa Payload)
    echo "wrote $OUT/MemoryProbe.ipa - install it with Sideloadly"
fi
