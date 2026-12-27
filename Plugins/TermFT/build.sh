#!/usr/bin/env bash
set -euo pipefail
frameworks="$(cd "${1:?Pass the built TypeWhisper app}/Contents/Frameworks" && pwd)"
test -d "$frameworks/TypeWhisperPluginSDK.framework"
cd "$(dirname "$0")"
bundle=.build/TermFT.bundle
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
compiler=(xcrun swiftc -swift-version 6 -target arm64-apple-macosx14.0 -parse-as-library)
# Embedded frameworks may omit the compile-time Swift modules. Use sources from the same checkout.
"${compiler[@]}" -emit-module -module-name TypeWhisperPluginSDK \
    ../../TypeWhisperPluginSDK/Sources/TypeWhisperPluginSDK/*.swift \
    -emit-module-path .build/TypeWhisperPluginSDK.swiftmodule
"${compiler[@]}" -O -module-name TermFT -I .build -F "$frameworks" -framework TypeWhisperPluginSDK \
    -Xlinker -bundle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    *.swift -o "$bundle/Contents/MacOS/TermFT"
cp manifest.json "$bundle/Contents/Resources/"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.soraliu.termft</string>
    <key>CFBundleExecutable</key><string>TermFT</string>
    <key>CFBundlePackageType</key><string>BNDL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>NSPrincipalClass</key><string>TermFTPlugin</string>
</dict></plist>
PLIST
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
