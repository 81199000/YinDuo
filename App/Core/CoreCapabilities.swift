import Foundation

/// 核心能做什么。界面一律按能力显示 / 隐藏，不写「是不是音多」。
struct CoreCapabilities: OptionSet, Sendable {
    let rawValue: Int
    static let comments        = Self(rawValue: 1 << 0)
    static let like            = Self(rawValue: 1 << 1)
    static let likeOnePlatform = Self(rawValue: 1 << 2)
    static let download        = Self(rawValue: 1 << 3)
    static let borrow          = Self(rawValue: 1 << 4)
    static let streaming       = Self(rawValue: 1 << 5)
    static let login           = Self(rawValue: 1 << 6)
    static let aggregateToday  = Self(rawValue: 1 << 7)
    static let feed            = Self(rawValue: 1 << 8)
    static let gears           = Self(rawValue: 1 << 9)
    static let qishuiEffects   = Self(rawValue: 1 << 10)
    static let platformBadge   = Self(rawValue: 1 << 11)
    static let explore         = Self(rawValue: 1 << 12)
    static let lanLogin        = Self(rawValue: 1 << 13)
}
