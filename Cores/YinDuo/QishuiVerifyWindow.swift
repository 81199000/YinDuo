import Combine
import CodaCore
import SwiftUI
import WebKit

/// 汽水安全验证窗口。全 App 只有这一个，独立 UIWindow 盖在最上层：
/// 不走 SwiftUI sheet，就不会和「浏览器登录」等已弹出的页面抢弹层；也只有点「取消」才会取消验证。
@MainActor
final class QishuiVerifyWindow {
    static let shared = QishuiVerifyWindow()
    private var watch: AnyCancellable?
    private var window: UIWindow?
    private weak var previousKey: UIWindow?
    private weak var web: WKWebView?

    func start() {
        guard watch == nil else { return }
        watch = YDQishui.shared.$verificationView.receive(on: DispatchQueue.main).sink { [weak self] web in
            MainActor.assumeIsolated { self?.update(web) }
        }
        #if DEBUG
        // 订阅启动时会先异步送来一个 nil 把窗口关掉，假页面要等它过去再弹。
        if let mode = ProcessInfo.processInfo.environment["YD_VERIFY"] {
            Task { try? await Task.sleep(for: .seconds(3)); self.update(QishuiVerifyMock.make(code: mode == "code")) }
        }
        #endif
    }

    private func update(_ next: WKWebView?) {
        guard let next else { dismiss(); return }
        guard next !== web || window == nil else { return }
        dismiss()
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        previousKey = scene.keyWindow
        web = next
        let host = UIHostingController(rootView: QishuiVerifyView(web: next) { [weak self] in
            YDQishui.shared.cancelVerification()
            self?.dismiss()
        })
        host.view.backgroundColor = .clear
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert - 1
        w.backgroundColor = .clear
        w.rootViewController = host
        w.makeKeyAndVisible()
        window = w
    }

    private func dismiss() {
        guard let w = window else { return }
        w.endEditing(true)
        w.isHidden = true
        w.rootViewController = nil
        window = nil
        web = nil
        previousKey?.makeKey()
    }
}

/// 原生验证界面：发码、填码是原生控件，官方组件在底下照常运行；滑块等没法原生化的步骤自动露出官方页面。
struct QishuiVerifyView: View {
    let web: WKWebView
    let cancel: () -> Void
    @State private var snap = QishuiVerifyScript.Snapshot()
    @State private var code = ""
    @State private var showWeb = false
    @State private var busy = false
    @State private var notice = ""
    @FocusState private var focused: Bool

    private var webShown: Bool { showWeb || snap.step == .web }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                HStack {
                    Button("取消", action: cancel)
                    Spacer()
                    Text("汽水音乐安全验证").font(.headline)
                    Spacer()
                    Button(webShown ? "验证码" : "官方页面") { showWeb.toggle() }
                        .disabled(snap.step == .web || snap.step == .loading)
                        .opacity(snap.step == .web || snap.step == .loading ? 0 : 1)
                }
                .font(.subheadline)
                ZStack {
                    // 官方组件一直留在视图树里保持运行，原生表单只是盖在上面。
                    WebHost(webView: web).clipShape(RoundedRectangle(cornerRadius: 14))
                        .allowsHitTesting(webShown).accessibilityHidden(!webShown)
                    if !webShown { form.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.11)) }
                }
            }
            .padding(18)
            .frame(maxWidth: 440, maxHeight: webShown ? 620 : 360)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(white: 0.11)))
            .padding(16)
        }
        .preferredColorScheme(.dark)
        .tint(.cyan)
        .task { await poll() }
        .onChange(of: snap.step) { _, step in
            notice = ""
            if step == .code { focused = true } else { focused = false; code = "" }
        }
    }

    @ViewBuilder private var form: some View {
        VStack(spacing: 16) {
            switch snap.step {
            case .loading, .web:
                ProgressView()
                Text("正在打开验证…").font(.footnote).foregroundStyle(.secondary)
            case .send:
                Text(snap.hint.isEmpty ? "汽水要求短信验证后才能登录" : snap.hint)
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                mainButton("发送短信验证码", enabled: !busy) { await send() }
                message
            case .code:
                Text(snap.hint.isEmpty ? "输入收到的短信验证码" : snap.hint)
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                TextField("短信验证码", text: $code)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .font(.system(size: 26, weight: .semibold).monospacedDigit()).multilineTextAlignment(.center)
                    .focused($focused)
                    .padding(.horizontal, 14).frame(height: 54)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.08)))
                    .onChange(of: code) { _, v in
                        let d = String(v.filter(\.isNumber).prefix(snap.length)); if d != v { code = d }
                    }
                    .onSubmit { Task { await submit() } }
                mainButton(busy ? "正在验证…" : "验证", enabled: !busy && code.count >= 4) { await submit() }
                if !snap.resend.isEmpty {
                    Button(snap.resend) { Task { await send() } }.font(.footnote).disabled(busy || !snap.canResend)
                }
                message
            }
        }
    }

    @ViewBuilder private var message: some View {
        let text = snap.error.isEmpty ? notice : snap.error
        if !text.isEmpty { Text(text).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
    }

    private func mainButton(_ title: String, enabled: Bool, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Text(title).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 40)
        }
        .buttonStyle(.borderedProminent).disabled(!enabled)
    }

    private func poll() async {
        while !Task.isCancelled {
            if let text = try? await web.evaluateJavaScript(QishuiVerifyScript.snapshot) as? String,
               let next = try? JSONDecoder().decode(QishuiVerifyScript.Snapshot.self, from: Data(text.utf8)), next != snap { snap = next }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    private func send() async {
        busy = true; notice = ""
        defer { busy = false }
        let before = snap
        let ok = (try? await web.evaluateJavaScript(QishuiVerifyScript.send) as? Bool) ?? false
        try? await Task.sleep(for: .seconds(2))
        if !ok || snap == before { notice = "没有反应的话，点右上角「官方页面」操作" }
    }

    private func submit() async {
        guard !busy, code.count >= 4 else { return }
        busy = true; notice = ""
        defer { busy = false }
        let ok = (try? await web.callAsyncJavaScript(QishuiVerifyScript.submit, arguments: ["code": code], in: nil, contentWorld: .page) as? Bool) ?? false
        try? await Task.sleep(for: .seconds(3))   // 通过时整个窗口会自动关掉
        if !ok || snap.error.isEmpty { notice = "还没通过的话，点右上角「官方页面」看提示" }
    }
}

#if DEBUG
/// YD_VERIFY=mock（发码页）/ code（填码页）：不联网、不发短信，用假页面看界面。
@MainActor enum QishuiVerifyMock {
    static func make(code: Bool) -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
        web.loadHTMLString("""
        <meta name=viewport content="width=device-width"><body><p>为了保护你的账号安全，请验证 138****8000</p><div id=a><button onclick="go()">发送短信验证</button></div>
        <script>function go(){document.getElementById('a').innerHTML='<input placeholder="请输入验证码" maxlength=6><span>58s后重新发送</span><button onclick="bad()">验证</button><p id=e></p>'}
        function bad(){document.getElementById('e').innerText='验证码错误'}\(code ? "go()" : "")</script>
        """, baseURL: nil)
        return web
    }
}
#endif
