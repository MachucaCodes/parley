#!/usr/bin/env bash
# Regenerate Swift bindings for parley.proto.
#
# Requires:
#   - protoc on PATH (Homebrew: `brew install protobuf`)
#   - swift toolchain (for building protoc-gen-swift and protoc-gen-grpc-swift-2)
#
# Output:
#   Sources/Parley/Proto/parley.pb.swift
#   Sources/Parley/Proto/parley.grpc.swift

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"

proto_dir="$root/../proto"
out_dir="$root/Sources/Parley/Proto"
mkdir -p "$out_dir"

if ! command -v protoc >/dev/null 2>&1; then
  echo "error: protoc not found on PATH (try: brew install protobuf)" >&2
  exit 1
fi

# Build the plugins from the SwiftPM dependency graph the package already
# resolves. This avoids requiring a separate plugin install.
cd "$root"
# Same toolchain workarounds as build-app.sh: Command Line Tools can't
# initialize the swiftbuild system, so default to the native one.
swift_args=(--build-system "${SWIFT_BUILD_SYSTEM:-native}")
clt_sdk26="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
if [[ -z "${SDKROOT:-}" && -d "$clt_sdk26" ]]; then
  export SDKROOT="$clt_sdk26"
fi
swift build "${swift_args[@]}" --product protoc-gen-swift     >/dev/null
swift build "${swift_args[@]}" --product protoc-gen-grpc-swift-2 >/dev/null
bin_path="$(swift build "${swift_args[@]}" --show-bin-path)"

protoc \
  --plugin="protoc-gen-swift=$bin_path/protoc-gen-swift" \
  --plugin="protoc-gen-grpc-swift-2=$bin_path/protoc-gen-grpc-swift-2" \
  --proto_path="$proto_dir" \
  --swift_out="$out_dir" \
  --swift_opt=Visibility=Public \
  --grpc-swift-2_out="$out_dir" \
  --grpc-swift-2_opt=Visibility=Public \
  --grpc-swift-2_opt=Client=true \
  --grpc-swift-2_opt=Server=false \
  "$proto_dir/parley.proto"

echo "Generated:"
ls -1 "$out_dir"
