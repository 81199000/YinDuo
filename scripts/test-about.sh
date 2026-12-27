#!/bin/bash
# 关于页官网内容的过滤规则单测（只编数据部分，不联网）
set -e
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed -e '/^\/\/ MARK: - 拉取与缓存/,$d' -e 's/^import SwiftUI/import Foundation/' -e '/^import UIKit/d' App/Settings/YinDuoAboutContent.swift > "$T/about.swift"
swiftc -parse-as-library "$T/about.swift" scripts/about-check.swift -o "$T/about"
"$T/about"
