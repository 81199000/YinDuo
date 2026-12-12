import Foundation

/// 省电模式：手动打开，或系统「低电量模式」开着时自动生效。
/// 只省画面和后台预取，不动音质和音效（听感不变）。
enum PowerSaver {
    static let key = "powerSaver"
    static var manual: Bool { UserDefaults.standard.bool(forKey: key) }
    static var on: Bool { manual || ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// 鱼池帧率上限
    static let pondFPS = 30
    /// 歌词动画最小帧间隔
    static func lyricInterval(_ normal: Double) -> Double { on ? max(normal, 1.0 / 30) : normal }
}
