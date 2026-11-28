#!/usr/bin/env bash
# Build the tvOS memory probe signed with a real development profile, install it on the paired Apple TV and
# run it - for entitlements a re-signing installer (Sideloadly) drops, here Extended Virtual Addressing.
#
#   tools/tvos_probe/signed.sh [team id]      # default: the team of the "Apple Development" certificate
#
# Generates a minimal Xcode project in out/tvos_probe/xcode (main.m, probe.entitlements, automatic signing)
# and builds it with xcodebuild -allowProvisioningUpdates: Xcode, with the Apple ID signed in under
# Settings > Accounts, enables the entitlements' capabilities on the App ID, registers the device and makes
# the profile. Then devicectl installs it and tools/tvos_probe/build.sh run prints the results.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$ROOT/out/tvos_probe/xcode"
BUNDLE_ID="${PROBE_BUNDLE_ID:-org.xbe-recomp.memoryprobe}"
TEAM="${1:-$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null |
             sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p')}"
[ -n "$TEAM" ] || { echo "no Apple Development certificate: pass the team id" >&2; exit 1; }
DEVICE="${PROBE_DEVICE:-$(xcrun devicectl list devices 2>&1 | awk '/Apple TV/ && /available/ {for (i = 1; i <= NF; i++) if (length($i) == 36 && $i ~ /^[0-9A-F-]+$/) {print $i; exit}}')}"
[ -n "$DEVICE" ] || { echo "no paired Apple TV available (set PROBE_DEVICE)" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/MemoryProbe.xcodeproj"
cp "$HERE/main.m" "$HERE/probe.entitlements" "$OUT/"

cat > "$OUT/MemoryProbe.xcodeproj/project.pbxproj" <<EOF
// !\$*UTF8*\$!
{
	archiveVersion = 1;
	classes = {};
	objectVersion = 56;
	objects = {
		A10000000000000000000001 = {isa = PBXBuildFile; fileRef = A20000000000000000000001; };
		A10000000000000000000002 = {isa = PBXBuildFile; fileRef = A20000000000000000000004; };
		A10000000000000000000003 = {isa = PBXBuildFile; fileRef = A20000000000000000000005; };
		A20000000000000000000001 = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.objc; path = main.m; sourceTree = "<group>"; };
		A20000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = probe.entitlements; sourceTree = "<group>"; };
		A20000000000000000000003 = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = MemoryProbe.app; sourceTree = BUILT_PRODUCTS_DIR; };
		A20000000000000000000004 = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = UIKit.framework; path = System/Library/Frameworks/UIKit.framework; sourceTree = SDKROOT; };
		A20000000000000000000005 = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = CoreGraphics.framework; path = System/Library/Frameworks/CoreGraphics.framework; sourceTree = SDKROOT; };
		A30000000000000000000001 = {isa = PBXGroup; children = (A20000000000000000000001, A20000000000000000000002, A30000000000000000000002); sourceTree = "<group>"; };
		A30000000000000000000002 = {isa = PBXGroup; children = (A20000000000000000000003); name = Products; sourceTree = "<group>"; };
		A40000000000000000000001 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A10000000000000000000001); runOnlyForDeploymentPostprocessing = 0; };
		A40000000000000000000002 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (A10000000000000000000002, A10000000000000000000003); runOnlyForDeploymentPostprocessing = 0; };
		A50000000000000000000001 = {isa = PBXNativeTarget; buildConfigurationList = A60000000000000000000002; buildPhases = (A40000000000000000000001, A40000000000000000000002); buildRules = (); dependencies = (); name = MemoryProbe; productName = MemoryProbe; productReference = A20000000000000000000003; productType = "com.apple.product-type.application"; };
		A70000000000000000000001 = {isa = PBXProject; attributes = {LastUpgradeCheck = 2600; TargetAttributes = {A50000000000000000000001 = {DevelopmentTeam = $TEAM; ProvisioningStyle = Automatic; }; }; }; buildConfigurationList = A60000000000000000000001; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = A30000000000000000000001; productRefGroup = A30000000000000000000002; projectDirPath = ""; projectRoot = ""; targets = (A50000000000000000000001); };
		A80000000000000000000001 = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = appletvos; TVOS_DEPLOYMENT_TARGET = 17.0; CLANG_ENABLE_OBJC_ARC = YES; }; name = Release; };
		A80000000000000000000002 = {isa = XCBuildConfiguration; buildSettings = {
			PRODUCT_NAME = MemoryProbe;
			PRODUCT_BUNDLE_IDENTIFIER = $BUNDLE_ID;
			CODE_SIGN_STYLE = Automatic;
			CODE_SIGN_IDENTITY = "Apple Development";
			DEVELOPMENT_TEAM = $TEAM;
			CODE_SIGN_ENTITLEMENTS = probe.entitlements;
			GENERATE_INFOPLIST_FILE = YES;
			INFOPLIST_KEY_CFBundleDisplayName = "Memory Probe";
			INFOPLIST_KEY_UILaunchScreen_Generation = YES;
			MARKETING_VERSION = 1.0;
			CURRENT_PROJECT_VERSION = 4;
			TARGETED_DEVICE_FAMILY = 3;
			ARCHS = arm64;
		}; name = Release; };
		A60000000000000000000001 = {isa = XCConfigurationList; buildConfigurations = (A80000000000000000000001); defaultConfigurationName = Release; };
		A60000000000000000000002 = {isa = XCConfigurationList; buildConfigurations = (A80000000000000000000002); defaultConfigurationName = Release; };
	};
	rootObject = A70000000000000000000001;
}
EOF

echo "building, signing with team $TEAM (Xcode may enable capabilities and create a profile) ..."
xcodebuild -project "$OUT/MemoryProbe.xcodeproj" -target MemoryProbe -configuration Release -sdk appletvos \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration SYMROOT="$OUT/build" build 2>&1 |
    grep -E "error|warning: |Signing Identity|Provisioning Profile|BUILD (SUCCEEDED|FAILED)" || true
APP="$OUT/build/Release-appletvos/MemoryProbe.app"
[ -d "$APP" ] || { echo "build failed" >&2; exit 1; }
echo "signed with:"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -E "extended-virtual|application-identifier" -A1 | sed 's/^/  /'

# a copy installed another way (Sideloadly appends the team id to the application identifier) blocks the upgrade
if ! xcrun devicectl device install app --device "$DEVICE" "$APP" >"$OUT/install.log" 2>&1; then
    if grep -q "does not match installed application" "$OUT/install.log"; then
        echo "replacing the copy installed another way"
        xcrun devicectl device uninstall app --device "$DEVICE" "$BUNDLE_ID" >/dev/null 2>&1
        xcrun devicectl device install app --device "$DEVICE" "$APP" >"$OUT/install.log" 2>&1 ||
            { cat "$OUT/install.log" >&2; exit 1; }
    else
        cat "$OUT/install.log" >&2
        exit 1
    fi
fi
echo "installed on the Apple TV"
PROBE_DEVICE="$DEVICE" "$HERE/build.sh" run
