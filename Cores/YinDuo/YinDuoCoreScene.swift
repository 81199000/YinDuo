import CodaCore
import SwiftUI

/// 音多核心挂在根视图上的东西（从 App/YinDuoApp.swift 收进来）：汽水验证弹层、浏览器登录页、
/// 汽水登录后起融合推荐、登录失效弹窗、回前台核对各家登录 / 续下载。官方核心给一个空 modifier。
/// App/ 里按 `CoreScene` 挂；官方核心有同名的空 modifier。
typealias CoreScene = YinDuoCoreScene

struct YinDuoCoreScene: ViewModifier {
    @ObservedObject var player: SongPlayer
    @Environment(\.scenePhase) private var scenePhase
    @State private var reloginAsk: [String] = []

    func body(content: Content) -> some View {
        content
            .onAppear { QishuiVerifyWindow.shared.start() }   // 汽水要二次验证（2046）时弹出的唯一窗口
            #if !targetEnvironment(macCatalyst)   // Mac 本身就是电脑，手机直接扫码，不要浏览器登录
            .modifier(LanLoginHost())   // 浏览器登录页（入口在「我的」账号区和设置；首次启动五家都没登录时自动弹）
            #endif
            .onReceive(YDQishui.shared.$isLoggedIn) { if $0 { player.startFusionIfIdle() } }
            // 登录失效：核心已自动退出这家，这里弹窗提醒重新登录
            .onReceive(YDPlatforms.shared.$expired) { ps in
                guard !ps.isEmpty else { return }
                reloginAsk = ps
            }
            .alert(ReloginNav.title(reloginAsk), isPresented: Binding(get: { !reloginAsk.isEmpty }, set: { if !$0 { reloginAsk = []; YDPlatforms.shared.ackExpired() } })) {
                Button("重新登录") {
                    let p = reloginAsk.first
                    reloginAsk = []
                    YDPlatforms.shared.ackExpired()
                    ReloginNav.shared.open(p)
                }
                Button("稍后", role: .cancel) { reloginAsk = []; YDPlatforms.shared.ackExpired() }
            } message: {
                Text("已自动退出登录。会员歌要重新登录后才能用官方音源播放，没登录时会借别家音源放。")
            }
            .onChange(of: scenePhase) { _, ph in
                if ph == .active { Task { await YDPlatforms.shared.checkLogins() } }   // 回前台核对各家登录还在不在
                if ph == .active { YDDownload.shared.resumeAfterForeground() }   // 下载：回前台补回被挂起的传输
            }
    }
}
