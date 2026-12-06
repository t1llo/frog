#!/bin/bash
# Builds the Swift package and assembles mac/dist/<name>.app with the FrogInference XPC service inside.
#
# Settings (environment):
#   CONFIGURATION        release (default) or debug
#   FROG_BUILD_PATH      SwiftPM scratch path (default mac/.build)
#   FROG_UNIVERSAL=1     arm64 + x86_64
#   FROG_APP_NAME        bundle name, default "Frog"
#   FROG_BUNDLE_ID       default xyz.beffa.frog; the XPC service gets "<id>.inference"
#   FROG_SUPPORT_FOLDER  folder in Application Support, default the app name (FrogCore's AppDirectories reads it)
#   FROG_VERSION         marketing version, such as 1.2.3
#   FROG_BUILD_NUMBER    CFBundleVersion, digits only
#   FROG_SIGN_IDENTITY   a Developer ID identity: signs with the hardened runtime and a timestamp. Unset: ad-hoc.
#   FROG_APP_ONLY=1      skip the zip
set -euo pipefail
mac="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$mac/.." && pwd)"
cd "$mac"

configuration="${CONFIGURATION:-release}"
build_path="${FROG_BUILD_PATH:-$mac/.build}"
name="${FROG_APP_NAME:-Frog}"
bundle_id="${FROG_BUNDLE_ID:-xyz.beffa.frog}"
support_folder="${FROG_SUPPORT_FOLDER:-$name}"
identity="${FROG_SIGN_IDENTITY:--}"
[[ "$bundle_id" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "FROG_BUNDLE_ID must be a reverse-DNS identifier." >&2; exit 1; }

args=(-c "$configuration" --package-path "$mac" --scratch-path "$build_path" --disable-keychain)
if [[ "${FROG_UNIVERSAL:-0}" == "1" ]]; then args+=(--arch arm64 --arch x86_64); fi
swift build "${args[@]}" --product Frog
swift build "${args[@]}" --product FrogInference
bin="$(swift build "${args[@]}" --show-bin-path)"

dist="$mac/dist"
app="$dist/$name.app"
service="$app/Contents/XPCServices/FrogInference.xpc"
plist="$app/Contents/Info.plist"
service_plist="$service/Contents/Info.plist"
# Recreate only this generated bundle so removed resources cannot survive a rebuild.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$service/Contents/MacOS"

cp "$bin/Frog" "$app/Contents/MacOS/Frog"
cp "$mac/Resources/Info.plist" "$plist"
cp "$bin/FrogInference" "$service/Contents/MacOS/FrogInference"
cp "$mac/Resources/InferenceInfo.plist" "$service_plist"
# SwiftPM resource bundles (localizations, assets). Those of the model runtimes belong to FrogInference, which alone
# links them: MLX finds its Metal shaders through the service's own bundles, and the app stays small.
mkdir -p "$service/Contents/Resources"
for bundle in "$bin"/*.bundle; do
    [[ -d "$bundle" ]] || continue
    case "$(basename "$bundle")" in
        mlx-swift*|swift-transformers_*|swift-crypto_*|FluidAudio_*|swift-jinja_*|Jinja_*)
            ditto "$bundle" "$service/Contents/Resources/$(basename "$bundle")" ;;
        *)
            ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")" ;;
    esac
done
# Without its shaders MLX fails at the first local model load. The plain `swift build` command line skips them; Xcode's
# SwiftBuild toolchain compiles them.
metal_library="$service/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
if [[ ! -s "$metal_library" ]]; then
    echo 'MLX Metal resources are missing. Build with the Xcode SwiftBuild toolchain; do not distribute this bundle.' >&2
    exit 1
fi
if [[ -z "${CI:-}" ]] && ! swift "$mac/scripts/check-metal.swift" "$metal_library"; then
    echo 'MLX Metal resources do not load; do not distribute this bundle.' >&2
    exit 1
fi
ditto "$repo/LICENSE" "$app/Contents/Resources/LICENSE.txt"

# The icon, rendered from the same source image as the old app.
iconset="$build_path/Frog.iconset"
swift "$mac/scripts/make-icon.swift" "$repo/docs/images/frog_icon.png" "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/Frog.icns"

buddy() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
buddy "Set :CFBundleIdentifier $bundle_id" "$plist"
buddy "Set :CFBundleName $name" "$plist"
buddy "Set :CFBundleDisplayName $name" "$plist"
buddy "Set :FrogSupportFolder $support_folder" "$plist"
buddy "Set :CFBundleIdentifier $bundle_id.inference" "$service_plist"
if [[ -n "${FROG_VERSION:-}" ]]; then
    [[ "$FROG_VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || { echo 'FROG_VERSION must be a semantic version, such as 1.0.0.' >&2; exit 1; }
    buddy "Set :CFBundleShortVersionString $FROG_VERSION" "$plist"
    buddy "Set :CFBundleShortVersionString $FROG_VERSION" "$service_plist"
fi
if [[ -n "${FROG_BUILD_NUMBER:-}" ]]; then
    [[ "$FROG_BUILD_NUMBER" =~ ^[0-9]+$ ]] || { echo 'FROG_BUILD_NUMBER must be digits.' >&2; exit 1; }
    buddy "Set :CFBundleVersion $FROG_BUILD_NUMBER" "$plist"
    buddy "Set :CFBundleVersion $FROG_BUILD_NUMBER" "$service_plist"
fi
plutil -lint -s "$plist" "$service_plist"
chmod +x "$app/Contents/MacOS/Frog" "$service/Contents/MacOS/FrogInference"

# Embed Sparkle.framework from SwiftPM's resolved binary artifact.
sparkle_src="$build_path/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [[ ! -d "$sparkle_src" ]]; then
    echo "Sparkle.framework is missing at $sparkle_src" >&2
    exit 1
fi
mkdir -p "$app/Contents/Frameworks"
ditto "$sparkle_src" "$app/Contents/Frameworks/Sparkle.framework"

# Sign from the inside out: nested Sparkle helpers, Sparkle.framework, the XPC service, then the app.
# A Developer ID build gets the hardened runtime and a secure timestamp (needed for notarization);
# an ad-hoc build has no team, so it skips both.
sign=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then sign+=(--options runtime --timestamp); fi
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign "${sign[@]}" "$sparkle/XPCServices/Downloader.xpc"
codesign "${sign[@]}" "$sparkle/XPCServices/Installer.xpc"
codesign "${sign[@]}" "$sparkle/Autoupdate"
codesign "${sign[@]}" "$sparkle/Updater.app"
codesign "${sign[@]}" "$app/Contents/Frameworks/Sparkle.framework"
codesign "${sign[@]}" --identifier "$bundle_id.inference" --entitlements "$mac/Resources/FrogInference.entitlements" "$service"
codesign "${sign[@]}" --identifier "$bundle_id" --entitlements "$mac/Resources/Frog.entitlements" "$app"
codesign --verify --deep --strict "$app"

if [[ "${FROG_APP_ONLY:-0}" == "1" ]]; then
    echo "Built $app"
    exit 0
fi
zip="$dist/${name// /-}-macOS.zip"
rm -f "$zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
(cd "$dist" && shasum -a 256 "$(basename "$zip")" > SHA256SUMS)
echo "Built $app"
echo "Packaged $zip"
