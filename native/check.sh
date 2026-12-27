#!/bin/zsh
# Type-check of the whole Swift app in seconds, before a full build.
cd "$(dirname "$0")"; nice -n 10 swiftc -typecheck -swift-version 5 -target arm64-apple-macosx14.0 -import-objc-header core/LucentCore.h app/*.swift 2>&1 | /usr/bin/grep -E "^/.*(error|warning):|^app.*(error|warning):" | sort -u
