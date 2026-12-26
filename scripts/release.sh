#!/usr/bin/env bash
# Build a downloadable Parley.dmg for Apple silicon Macs running macOS 15 or later.
#
#   scripts/release.sh 0.1.0        -> dist/Parley-0.1.0.dmg
#
# It builds from a clean copy of the committed code in /tmp/parley-release, so:
#   - native libraries are rebuilt for macOS 15 (MACOSX_DEPLOYMENT_TARGET), not
#     for whatever macOS the build machine runs;
#   - no path from the build machine's home folder ends up in the binaries.
# The app is ad-hoc signed, not notarized: on first launch macOS asks the user to
# allow it in System Settings > Privacy & Security.

set -euo pipefail

version="${1:?usage: scripts/release.sh <version, e.g. 0.1.0>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work=/tmp/parley-release
src="$work/src"

if [[ -n "$(git -C "$root" status --porcelain)" ]]; then
  echo "error: commit your changes first; the release is built from HEAD" >&2
  exit 1
fi

rm -rf "$src"; mkdir -p "$src"
git -C "$root" archive HEAD | tar -x -C "$src"

export MACOSX_DEPLOYMENT_TARGET=15.0
export GOFLAGS=-trimpath
export GOMODCACHE="$work/gomod" GOCACHE="$work/gocache"
export PARLEY_VERSION="$version" PARLEY_BUILD="$(git -C "$root" rev-list --count HEAD)"

make -C "$src/backend" build-server
(cd "$src/mac" && ./scripts/build-app.sh --release)

app="$src/mac/build/Parley.app"
codesign --verify --deep --strict "$app"

# Refuse to ship if the build machine's home folder leaked into a binary.
if grep -rlaF "$HOME" "$app" >/dev/null; then
  echo "error: $HOME appears in:" >&2; grep -rlaF "$HOME" "$app" >&2; exit 1
fi

stage="$work/dmg"; rm -rf "$stage"; mkdir -p "$stage" "$root/dist"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
dmg="$root/dist/Parley-$version.dmg"
rm -f "$dmg"
hdiutil create -quiet -volname "Parley $version" -srcfolder "$stage" -fs HFS+ -format UDZO "$dmg"
shasum -a 256 "$dmg"
echo "==> $dmg"
