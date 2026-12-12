import Foundation

/// 一个音效（智能音效 / 360 环绕 …）。json = 交给音效内核的配置，界面不读。
struct CoreEffectPreset: Sendable, Identifiable, Equatable {
    var id: String { key }
    let key: String
    let title: String
    let subtitle: String
    let json: String?
}

/// 核心下发的全部音效 + 外放增强配置。
struct CoreEffectCatalog: Sendable, Equatable {
    /// 面板上按顺序展示的音效。
    let visible: [CoreEffectPreset]
    /// 外放增强（扬声器播放时叠加）的内核配置。
    let speakerJSON: String?
    func preset(_ key: String) -> CoreEffectPreset? { visible.first { $0.key == key } }
}
