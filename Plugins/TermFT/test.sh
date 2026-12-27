#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
mkdir -p .build
sdk=../../TypeWhisperPluginSDK/Sources
compiler=(xcrun swiftc -swift-version 6 -target arm64-apple-macosx14.0 -parse-as-library)
"${compiler[@]}" -emit-module -emit-library -module-name TypeWhisperPluginSDK \
    "$sdk"/TypeWhisperPluginSDK/*.swift -o .build/libTypeWhisperPluginSDK.dylib
"${compiler[@]}" -I .build -L .build -lTypeWhisperPluginSDK \
    "$sdk"/TypeWhisperPluginSDKTesting/PluginTestSupport.swift Tests/Contract.swift *.swift -o .build/contract
openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=Fixture \
    -keyout .build/ca.key -out .build/ca.pem 2>/dev/null
openssl x509 -in .build/ca.pem -outform DER -out .build/ca.der
openssl req -new -newkey rsa:2048 -nodes -subj /CN=localhost \
    -keyout .build/server.key -out .build/server.csr 2>/dev/null
printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1' > .build/extensions
openssl x509 -req -in .build/server.csr -CA .build/ca.pem -CAkey .build/ca.key \
    -set_serial 10 -days 1 -extfile .build/extensions -out .build/server.pem
python3 Tests/server.py
