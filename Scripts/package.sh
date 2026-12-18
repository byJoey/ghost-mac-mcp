#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:-dist}
binary=${2:-.build/arm64-apple-macosx/release/ghost-mac-mcp}
archive=ghost-mac-mcp-macos-arm64.tar.gz
codesign --verify "$binary"
lipo "$binary" -verify_arch arm64
mkdir -p "$out"
# 显式列出随包文件，避免把构建目录、用户配置或 Finder 的元数据一起发出去。
COPYFILE_DISABLE=1 tar -czf "$out/$archive" README.md README.en.md LICENSE \
  docs/images/{note,tasks,paused,install,card,connected}-{zh,en}.png \
  chrome-extension/{manifest.json,background.js,page.js,upload.js,popup.js,popup.html} \
  chrome-extension/_locales/{en,zh_CN,zh_TW}/messages.json \
  chrome-extension/icons/{icon16.png,icon48.png,icon128.png} \
  -C "$(dirname "$binary")" ghost-mac-mcp
cd "$out"
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
