#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
target=standalone-apps/macos
build="$target/build"
app="$build/NiimBlue.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

node_version=24.23.0
case "$(uname -m)" in
    arm64)
        node_arch=arm64
        node_sha256=fceeebf57c1f4f18aa6aa92114e60e3a55fa8a31210fffac52a2886b24a957c6 ;;
    x86_64)
        node_arch=x64
        node_sha256=fea7684ed898b204119a840a8283e7062eb61c5a185c1965996d2ebfc36ef666 ;;
    *) echo "Unsupported macOS architecture: $(uname -m)" >&2; exit 1 ;;
esac
node_dist="node-v$node_version-darwin-$node_arch"
if [[ ! -d "$build/$node_dist" ]]; then
    (
        staging=$(mktemp -d "$PWD/$build/node-download.XXXXXXXX")
        trap 'rm -rf "$staging"' EXIT
        cd "$staging"
        curl --fail --location --silent --show-error --retry 3 \
            "https://nodejs.org/dist/v$node_version/$node_dist.tar.gz" -o node.tar.gz
        echo "$node_sha256  node.tar.gz" | shasum -a 256 --check
        tar -xzf node.tar.gz
        mv "$node_dist" .. || [[ -d "../$node_dist" ]]
    )
fi
export PATH="$PWD/$build/$node_dist/bin:$PATH"
if [[ ! -x node_modules/.bin/vite ]]; then npm ci --include=dev; fi
node_modules/.bin/vite build --outDir "$app/Contents/Resources/web" --emptyOutDir
xcrun swiftc -O -swift-version 5 -module-cache-path "$build/module-cache" \
    -target "$(uname -m)-apple-macos14.0" "$target"/Sources/*.swift -o "$app/Contents/MacOS/NiimBlue"
cp "$target/Info.plist" "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources/ru.lproj"
cp "$target/ru.lproj/Localizable.strings" "$app/Contents/Resources/ru.lproj/"
iconset="$build/NiimBlue.iconset"
artwork=standalone-apps/capacitor/ios/App/App/Assets.xcassets/AppIcon.appiconset
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    cp "$artwork/$size.png" "$iconset/icon_${size}x${size}.png"
    cp "$artwork/$((size * 2)).png" "$iconset/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/NiimBlue.icns"
codesign --force --sign - "$app"
case "${1:-run}" in
    --build) ;;
    run) open -a "$PWD/$app" ;;
    --verify|--verify-document-files)
        result=$(mktemp)
        trap 'rm -f "$result"' EXIT
        verify_flag="--verify-editor"
        if [[ "$1" == "--verify-document-files" ]]; then verify_flag="$1"; fi
        open -n --stdout "$result" "$app" --args "$verify_flag"
        for ((i=0; i<80; i++)); do
            if grep -q '^Editor and bridge ready$' "$result"; then cat "$result"; exit 0; fi
            if grep -q '^Editor check failed' "$result"; then break; fi
            sleep 0.25
        done
        cat "$result" >&2
        echo "Editor verification failed" >&2
        exit 1 ;;
    *) echo "Usage: $0 [--build|--verify|--verify-document-files]" >&2; exit 2 ;;
esac
