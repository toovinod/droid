#!/bin/sh
set -eu

bridge=$1
source=$2
include=$3
arch=$4
bundle=$5
shift 5

case "$arch" in
    aarch64) arch=arm64 ;;
    x86_64) ;;
    *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$source/Info.plist" "$bundle/Contents/Info.plist"
cp "$source/Resources/Droid.icns" "$bundle/Contents/Resources/Droid.icns"
themes="$bundle/Contents/Resources/Themes"
mkdir -p "$themes"
tar -xzf "$source/Resources/Themes/ghostty-themes.tgz" -C "$themes"
cp "$source/Resources/Themes/LICENSE" "$themes/LICENSE"

xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos14.0" \
    -import-objc-header "$include/droid.h" -module-cache-path "$bundle/../swift-cache" \
    -framework CoreFoundation "$@" "$bridge" -o "$bundle/Contents/MacOS/Droid"
if ! signature=$(codesign --force --sign - "$bundle" 2>&1); then
    printf '%s\n' "$signature" >&2
    exit 1
fi
