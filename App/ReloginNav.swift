import SwiftUI

/// 登录失效弹窗 →「重新登录」：拉开面板到「我的」，展开那家的登录块。
@MainActor
final class ReloginNav: ObservableObject {
    static let shared = ReloginNav()
    /// 面板拉开的信号（每次 +1）
    @Published var openToken = 0
    /// 「我的」页要展开登录块的平台，用完置 nil
    @Published var pending: String?

    func open(_ provider: String?) {
        pending = provider
        openToken += 1
    }

    static func title(_ ps: [String]) -> String {
        let names = ps.map { CoreSlots.platformName($0) }.joined(separator: "、")
        return names.isEmpty ? "登录已失效" : "\(names)登录已失效"
    }
}
