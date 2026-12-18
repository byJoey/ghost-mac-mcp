#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# 只装命令行工具时，SwiftPM 不会自动找到随工具链附带的 Testing.framework。
root=$(xcode-select -p)
frameworks="$root/Library/Developer/Frameworks"
plugins="$root/usr/lib/swift/host/plugins/testing"
args=(--disable-xctest)
if [[ -d "$frameworks/Testing.framework" && -d "$plugins" ]]; then
  args+=(-Xswiftc -F -Xswiftc "$frameworks" -Xswiftc -plugin-path -Xswiftc "$plugins"
         -Xlinker -F -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
         -Xlinker -rpath -Xlinker "$root/Library/Developer/usr/lib")
fi
exec swift test "${args[@]}" "$@"
