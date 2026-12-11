#!/bin/bash
# 统一通知过滤单测：从 YinDuoServices.swift 抠出通知模型和解析，配 scripts/notice-check.swift 跑（不起模拟器）
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
python3 - "$T" <<'EOF'
import re, sys
t = sys.argv[1]
src = open('App/Settings/YinDuoServices.swift', encoding='utf-8').read()
newer = re.search(r'    nonisolated static func newer\(.*?\n    }\n', src, re.S).group(0)
block = src[src.index('struct YinDuoNotice: Codable'):src.index('// MARK: - 启动挂点')]
model = block[:block.index('@MainActor\nfinal class YinDuoNotices')]
funcs = re.search(r'    /// notices.json.*?(?=\n}\n)', block, re.S).group(0)
open(f'{t}/lib.swift', 'w').write(f"import Foundation\nenum YinDuoUpdate {{\n{newer}}}\n{model}\nenum YinDuoNotices {{\n{funcs}\n}}\n")
m = open('scripts/notice-check.swift', encoding='utf-8').read().replace('@main struct NoticeCheck {', 'struct NoticeCheck {')
open(f'{t}/main.swift', 'w').write(m + '\nNoticeCheck.main()\n')
EOF
swiftc "$T/lib.swift" "$T/main.swift" -o "$T/t"
"$T/t"
