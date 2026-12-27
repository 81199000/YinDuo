#!/bin/bash
# Mac 自动更新单测：下载校验、拒绝坏包、替换和回滚（假 App，不联网）
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'chmod -R u+w "$T"; rm -rf "$T"' EXIT
cp scripts/mac-update-check.swift "$T/main.swift"
swiftc MacBridge/YDMacUpdater.swift "$T/main.swift" -o "$T/t"
"$T/t" "$T"
