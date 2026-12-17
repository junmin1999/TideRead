#!/bin/bash
# Builds the native SwiftUI app on this Mac without Homebrew, Git, a developer account or external packages.
set -euo pipefail
cd "$(dirname "$0")"
root="$(pwd -P)"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "此脚本需要在 Mac 上运行。"
    exit 1
fi
host_version="$(sw_vers -productVersion)"
if (( ${host_version%%.*} < 15 )); then
    echo "汐读需要 macOS 15 或更高版本。当前版本为 $host_version。"
    exit 1
fi
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    echo "本机未找到 Apple 命令行工具。请在系统对话框中选择安装，完成后重新打开本脚本。"
    /usr/bin/xcode-select --install || true
    exit 1
fi
if ! sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)" || ! /usr/bin/xcrun --find swiftc >/dev/null; then
    echo "无法找到 macOS SDK。请更新 Apple 命令行工具，或在 Xcode 设置的 Locations 中选择工具链。"
    exit 1
fi
if [[ ! -d "$sdk/System/Library/Frameworks/Translation.framework" ]] || [[ ! -f "$sdk/usr/include/libxml2/libxml/parser.h" ]]; then
    echo "当前 SDK 缺少 Translation 或 libxml2。请安装与本机兼容的 Xcode 16 或更高版本及组件后重试。"
    exit 1
fi
arch="$(uname -m)"
dest="$HOME/Applications/汐读.app"
if [[ -e "$dest" ]]; then
    existing="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$dest/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$existing" != "app.tideread.local.reader" ]]; then
        echo "目标位置已有同名的其他应用，未作更改。请先移动该应用。"
        exit 1
    fi
    if pgrep -x TideRead >/dev/null 2>&1; then
        echo "请先退出正在运行的汐读，再重新打开此脚本。"
        exit 1
    fi
fi
mkdir -p "$HOME/Applications"
stage="$(mktemp -d "$HOME/Applications/.tideread.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
src="$root/TideRead"
app="$stage/汐读.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/zh-Hans.lproj"
echo "正在本机构建汐读，首次编译可能需要几分钟…"
/usr/bin/xcrun --sdk macosx clang -arch "$arch" -mmacosx-version-min=15.0 -isysroot "$sdk" \
    -O2 -I"$sdk/usr/include/libxml2" -c "$src/Core/Markup.c" -o "$stage/Markup.o"
/usr/bin/xcrun --sdk macosx swiftc -sdk "$sdk" -target "$arch-apple-macosx15.0" \
    -module-name TideRead -swift-version 5 -parse-as-library -O -whole-module-optimization \
    -import-objc-header "$src/Core/Markup.h" \
    "$src"/Core/*.swift "$src"/App/*.swift "$stage/Markup.o" -lxml2 \
    -framework SwiftUI -framework AppKit -framework Translation -framework NaturalLanguage -framework WebKit -framework ImageIO -framework CoreText -framework Security \
    -o "$app/Contents/MacOS/TideRead"
cp "$root/BuildSupport/Info.plist" "$app/Contents/Info.plist"
cp "$root/BuildSupport/TideRead.icns" "$app/Contents/Resources/"
cp "$src"/Resources/*.jpg "$src"/Resources/*.json "$src"/Resources/*.ttf "$src"/Resources/*.txt "$app/Contents/Resources/"
cp "$root/Photos.md" "$app/Contents/Resources/"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
if [[ -e "$dest" ]]; then
    prior="$HOME/Applications/汐读-旧版-$(date +%Y%m%d-%H%M%S).app"
    mv "$dest" "$prior"
    echo "旧版已保留在 $prior"
fi
if ! mv "$app" "$dest"; then
    if [[ -n "${prior:-}" ]]; then mv "$prior" "$dest"; fi
    exit 1
fi
echo "已安装到 $dest"
open "$dest"
