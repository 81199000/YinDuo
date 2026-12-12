import Foundation

/// 一个可选音质档位（音质面板 / 底栏角标只认这些字段）。
struct CoreGear: Sendable, Identifiable, Equatable {
    var id: String { key }
    let key: String
    let title: String
    let subtitle: String
    let codec: String
    let bitrate: Int
    /// 会员档（标金色 + SVIP 角标）。
    let isPremium: Bool
}
