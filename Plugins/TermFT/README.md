# TermFT for TypeWhisper Dev

This arm64 macOS plugin sends speech and dictionary terms to one configured HTTPS origin. Dictation sends 16 kHz mono PCM in 20 ms frames over a chunked HTTP/1.1 request, including the last partial frame. The server returns one final transcript, so there is no live text preview. File transcription uses multipart WAV. Both paths omit the language for automatic Chinese/English recognition and keep whole terms within 1,024 UTF-8 bytes. The server accepts up to 60 seconds per request.

## Build and install

Use the direct-distribution Debug app built from this checkout, Xcode 26.4 and Swift 6.3. Run these commands from the repository root with the app closed. Tests use the SDK test host, Python 3 and OpenSSL to exercise a temporary loopback HTTPS server.

```bash
app="$HOME/Applications/TypeWhisper-Dev.app"
support="$HOME/Library/Application Support/TypeWhisper-Dev"
config="$support/PluginData/com.soraliu.termft"
bash scripts/seed_onnxruntime_artifacts.sh
xcodebuild build -project TypeWhisper.xcodeproj -scheme TypeWhisper -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/TermFTDev \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
# On updates, first move the existing Dev app and plugin aside.
test ! -e "$app" || exit 1
ditto ".build/TermFTDev/Build/Products/Debug/TypeWhisper Dev.app" "$app"
codesign --force --deep --sign - "$app"
codesign --verify --strict --deep "$app"
Plugins/TermFT/test.sh
Plugins/TermFT/build.sh "$app"
mkdir -p "$support/Plugins" "$config"
chmod 700 "$config"
ditto Plugins/TermFT/.build/TermFT.bundle "$support/Plugins/TermFT.bundle"
defaults write com.typewhisper.mac.dev plugin.com.soraliu.termft.enabled -bool true
```

Put the server's HTTPS origin (scheme, host and optional port only) in `$config/endpoint.txt` and the private CA's **public certificate** in DER format in `$config/ca.der`. Keep both outside the repository. Use a dedicated CA for this endpoint. The plugin checks the hostname against the certificate, trusts only this anchor and refuses redirects. System trust settings stay unchanged.

For the first launch or key rotation, pipe one line from a trusted secret reader to the app. Set `secret_file` to the path of your SOPS-encrypted YAML file containing `api_key`. Do not pass the key as a command-line argument or environment variable.

```bash
set -o pipefail
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")
sops -d --extract '["api_key"]' "$secret_file" | TERMFT_IMPORT_KEY=1 "$app/Contents/MacOS/$executable"
```

Select TermFT and `termft-1.7b` in TypeWhisper. The plugin settings show **Ready** when local settings and the Keychain entry are available. This does not test connectivity. Quit and reopen normally to reuse the key.

## Dictation

Allow microphone and Local Network for Dev. On macOS 27.3, choose the apps TypeWhisper can control under System & App Protection Override. TermFT uses the standard TypeWhisper shortcut, cancellation and insertion settings. With clipboard preservation enabled, the host can temporarily use the clipboard to paste into terminals such as iTerm2, then restore it.

Use the overlay indicator, clipboard preservation and automatic language. Leave preview, silence stop, automatic submission, post-processing, history, recovery audio, fallback transcription, credential sync and correction collection off. Select this Mac for API keys. TermFT streams even with the preview hidden. A failed stream reports an error. It does not retry with another engine.

## Verification

Run `scripts/pr-preflight.sh` and the host tests in the main README. On Swift 6.3 the CLI package build may copy the GigaAM string catalog without generating localized resources. If the GigaAM localization test reports a missing development language or localization, compile its source catalog into the SwiftPM build directory and rerun preflight.

```bash
bundle=TypeWhisperPluginSDK/.build/debug/TypeWhisperPluginSDK_GigaAMPlugin.bundle
catalog=TypeWhisperPluginSDK/Plugins/GigaAMPlugin/Localizable.xcstrings
xcrun xcstringstool compile "$catalog" -o "$bundle"
test -e "$bundle/Info.plist" || plutil -create xml1 "$bundle/Info.plist"
plutil -replace CFBundleDevelopmentRegion -string "$(plutil -extract sourceLanguage raw "$catalog")" "$bundle/Info.plist"
bash scripts/pr-preflight.sh
```

Test your configured dictation shortcut in a disposable TextEdit document. Check cancellation, clipboard preservation, one insertion per result and persistence after restarting. Disconnecting the server should show a failure and leave the document unchanged.

## Update, recovery and removal

After updating the app, quit it and rebuild the plugin against the matching checkout. Keep a copy of the previous bundle and app together until transcription works. Check macOS permissions again after signing. If setup fails, check that the plugin is enabled, the login Keychain is unlocked and both files are readable. For TLS errors check the origin, certificate validity, CA and subject alternative name. For HTTP errors check server availability and credentials. Retry after recovery. No alternate endpoint is used.

To uninstall, quit Dev, move the dedicated Dev app to Trash, remove only `$support/Plugins/TermFT.bundle` and `$config`, remove the preference `plugin.com.soraliu.termft.enabled` from `com.typewhisper.mac.dev`, and delete only the service `com.typewhisper.mac.dev.apikey.com.soraliu.termft.api-key` in Keychain Access. Restore your previous engine if keeping Dev.
