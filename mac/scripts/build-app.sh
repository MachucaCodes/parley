#!/usr/bin/env bash
# Build Parley as a proper macOS .app bundle.
#
# `swift run` ships the binary inside `.build/...` with no Info.plist, which
# is fine for most things but causes `UNUserNotificationCenter.current()` to
# assert (`bundleProxyForCurrentProcess is nil`). Wrapping the binary in a
# `.app` gives the OS the metadata it needs for notifications, the dock
# badge, the about panel, and double-clickable launch.
#
# Output: build/Parley.app
# Open with: open build/Parley.app
#
# Re-run after every code change. Pass `--release` to build optimized.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"

config="debug"
# Command Line Tools 27's default `swiftbuild` system fails to initialize
# ("Unknown error parsing property list") even for an empty package, so use
# the native build system unless overridden.
swift_args=(--build-system "${SWIFT_BUILD_SYSTEM:-native}")

# The macOS 27 SDK turns `@State` into a macro whose SwiftUIMacros plugin
# ships only with Xcode, so Command Line Tools-only builds fail. Fall back to
# the macOS 26 SDK when it is installed and no SDKROOT was chosen.
clt_sdk26="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
if [[ -z "${SDKROOT:-}" && -d "$clt_sdk26" ]]; then
  export SDKROOT="$clt_sdk26"
fi
if [[ "${1:-}" == "--release" ]]; then
  config="release"
  swift_args+=(-c release)
fi

cd "$root"
echo "==> swift build ${swift_args[*]:-}"
swift build ${swift_args[@]+"${swift_args[@]}"} --product Parley

bin_dir="$(swift build ${swift_args[@]+"${swift_args[@]}"} --show-bin-path)"
exe="$bin_dir/Parley"
if [[ ! -x "$exe" ]]; then
  echo "error: built executable not found at $exe" >&2
  exit 1
fi

app_root="$root/build/Parley.app"
contents="$app_root/Contents"
macos="$contents/MacOS"
resources="$contents/Resources"

echo "==> staging $app_root"
rm -rf "$app_root"
mkdir -p "$macos" "$resources"

cp "$exe" "$macos/Parley"
chmod +x "$macos/Parley"

# Copy SwiftPM resource bundle if present, so SwiftUI assets / Resources work.
bundle="$bin_dir/Parley_Parley.bundle"
if [[ -d "$bundle" ]]; then
  cp -R "$bundle" "$resources/"
fi

# Generate the complete macOS icon family from the checked-in source image.
icon_source="$root/Sources/Parley/Resources/AppIcon.png"
if [[ -f "$icon_source" ]]; then
  icon_work="$(mktemp -d)"
  iconset="$icon_work/AppIcon.iconset"
  mkdir -p "$iconset"
  sips -z 16 16 "$icon_source" --out "$iconset/icon_16x16.png" >/dev/null
  sips -z 32 32 "$icon_source" --out "$iconset/icon_16x16@2x.png" >/dev/null
  sips -z 32 32 "$icon_source" --out "$iconset/icon_32x32.png" >/dev/null
  sips -z 64 64 "$icon_source" --out "$iconset/icon_32x32@2x.png" >/dev/null
  sips -z 128 128 "$icon_source" --out "$iconset/icon_128x128.png" >/dev/null
  sips -z 256 256 "$icon_source" --out "$iconset/icon_128x128@2x.png" >/dev/null
  sips -z 256 256 "$icon_source" --out "$iconset/icon_256x256.png" >/dev/null
  sips -z 512 512 "$icon_source" --out "$iconset/icon_256x256@2x.png" >/dev/null
  sips -z 512 512 "$icon_source" --out "$iconset/icon_512x512.png" >/dev/null
  sips -z 1024 1024 "$icon_source" --out "$iconset/icon_512x512@2x.png" >/dev/null
  iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
  rm -rf "$icon_work"
fi

# Bundle the Go backend binary into Contents/Resources, where the supervisor
# looks for it: backend/parley-server from this repository (`make
# build-server`), or set PARLEY_SERVER to another binary.
backend_bin="${PARLEY_SERVER:-$root/../backend/parley-server}"
if [[ -x "$backend_bin" ]]; then
  cp "$backend_bin" "$resources/parley-server"
else
  echo "warning: no backend at $backend_bin; set PARLEY_SERVER or the path in Settings" >&2
fi

cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>                 <string>Parley</string>
  <key>CFBundleDisplayName</key>          <string>Parley</string>
  <key>CFBundleIdentifier</key>           <string>io.github.machucacodes.parley</string>
  <key>CFBundleVersion</key>              <string>${PARLEY_BUILD:-1}</string>
  <key>CFBundleShortVersionString</key>   <string>${PARLEY_VERSION:-0.0.0-dev}</string>
  <key>CFBundleExecutable</key>           <string>Parley</string>
  <key>CFBundleIconFile</key>             <string>AppIcon</string>
  <key>CFBundlePackageType</key>          <string>APPL</string>
  <key>LSMinimumSystemVersion</key>       <string>15.0</string>
  <key>NSHighResolutionCapable</key>      <true/>
  <key>NSPrincipalClass</key>             <string>NSApplication</string>
  <key>LSApplicationCategoryType</key>    <string>public.app-category.social-networking</string>
  <key>NSUserNotificationAlertStyle</key> <string>banner</string>
  <key>NSMicrophoneUsageDescription</key> <string>Record and send voice messages.</string>
</dict>
</plist>
PLIST

# Swift 6.2+ links libswiftCompatibilitySpan.dylib. macOS 26 ships it, but on
# macOS 15 it exists only inside Apple's developer tools, so bundle a copy for
# machines without them. /usr/lib/swift stays first in the search path, so newer
# systems keep using their own.
span_lib="$(ls "$(dirname "$(xcrun --find swift)")"/../lib/swift-*/macosx/libswiftCompatibilitySpan.dylib 2>/dev/null | tail -1)"
if otool -L "$macos/Parley" | grep -q libswiftCompatibilitySpan && [[ -f "$span_lib" ]]; then
  mkdir -p "$contents/Frameworks"
  cp "$span_lib" "$contents/Frameworks/"
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$macos/Parley"
fi

# Ad-hoc codesign so launchservices accepts the bundle on first run.
codesign --force --deep --sign - "$app_root" >/dev/null 2>&1 || true

echo "==> built $app_root"
echo "    open $app_root"
