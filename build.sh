#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p TouchGuard.app/Contents/MacOS
cp Info.plist TouchGuard.app/Contents/Info.plist
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 LockState.swift main.swift -framework AppKit -framework ApplicationServices -framework Carbon -framework IOKit -o TouchGuard.app/Contents/MacOS/TouchGuard
codesign --force --sign - TouchGuard.app
codesign --verify --strict --verbose=2 TouchGuard.app
