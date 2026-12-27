#!/bin/bash
# 汽水安全验证：唯一窗口接线 + 页面脚本在模拟页面上的行为。不联网、不发短信。
set -euo pipefail
cd "$(dirname "$0")/.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fail() { echo "✗ $1"; exit 1; }
! grep -rqE '\.sheet\(.*verificationView' App Cores --include=*.swift || fail "验证又挂回了 sheet，会和已弹出的页面抢弹层"
[ "$(grep -rl 'QishuiVerifyWindow.shared.start()' App Cores --include=*.swift | wc -l | tr -d ' ')" = 1 ] || fail "验证窗口必须只启动一处"
cp Cores/YinDuo/QishuiVerifyScript.swift "$TMP/script.swift"
cat > "$TMP/main.swift" <<'EOF'
import AppKit
import WebKit
typealias S = QishuiVerifyScript
@MainActor func run() async throws {
    var n = 0
    func check(_ ok: Bool, _ m: String) { n += 1; if !ok { print("✗ \(m)"); exit(1) } }
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
    func page(_ html: String) async throws {
        web.loadHTMLString("<body>\(html)</body>", baseURL: nil)
        try await Task.sleep(for: .milliseconds(700))
    }
    func snap() async throws -> S.Snapshot {
        let t = try await web.evaluateJavaScript(S.snapshot) as! String
        return try JSONDecoder().decode(S.Snapshot.self, from: Data(t.utf8))
    }
    func submit(_ code: String) async throws -> Bool {
        try await web.callAsyncJavaScript(S.submit, arguments: ["code": code], in: nil, contentWorld: .page) as? Bool ?? false
    }
    func js(_ s: String) async throws -> String { try await web.evaluateJavaScript("String(\(s))") as! String }

    try await page("")
    check(try await snap().step == .loading, "空页 = 加载中")
    try await page("<p>为了保护你的账号安全，请验证 138****8000</p><div onclick='window.hit=(window.hit||0)+1'><span>发送短信验证</span></div>")
    var s = try await snap()
    check(s.step == .send && s.hint.contains("138****8000"), "选择页 → 发码")
    check(try await js("window.hit") == "undefined", "读页面不会自己发码")
    check(try await web.evaluateJavaScript(S.send) as? Bool == true, "发码按钮能点")
    check(try await js("window.hit") == "1", "只点一次")
    try await page("<p>验证码已发送至你的手机</p><input placeholder='请输入验证码' maxlength=6 oninput='window.got=this.value'><span>58s后重新发送</span><button onclick='window.ok=1'>验证</button><p>验证码错误</p>")
    s = try await snap()
    check(s.step == .code && s.length == 6, "单框 → 填码（实际 \(s)）")
    check(s.error == "验证码错误" && !s.canResend && !s.resend.isEmpty, "错误与倒计时（实际 \(s)）")
    check(try await submit("123456"), "单框提交")
    check(try await js("window.got+':'+window.ok") == "123456:1", "单框值和确认键")
    try await page("<p>输入验证码</p>" + String(repeating: "<input maxlength=1 oninput='window.sum=(window.sum||\"\")+this.value'>", count: 6))
    s = try await snap()
    check(s.step == .code && s.length == 6, "六格 → 填码")
    _ = try await submit("654321")
    check(try await js("window.sum") == "654321", "六格逐位")
    try await page("<div class='captcha_box' style='width:300px;height:200px'>拖动滑块完成拼图</div><button>获取验证码</button>")
    check(try await snap().step == .web, "滑块 → 官方页面")
    try await page("<p>请编辑短信 YZ 发送至 10690000</p><button>我已发送短信验证</button>")
    check(try await snap().step == .web, "上行短信 → 官方页面")
    print("汽水验证：\(n) 项通过"); exit(0)
}
Task { @MainActor in do { try await run() } catch { print("✗ \(error)"); exit(1) } }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
EOF
swiftc "$TMP/script.swift" "$TMP/main.swift" -o "$TMP/t"
"$TMP/t"
