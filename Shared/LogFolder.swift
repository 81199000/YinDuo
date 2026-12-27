import Foundation

/// 日志放哪：iOS 在 App 自己的 Documents（「文件」App 里可见）；
/// Mac 版没有沙盒，Documents 就是用户的「文稿」，一碰系统就弹授权、没点之前读写会卡住，所以放 ~/Library/Logs。
enum LogFolder {
    static let url: URL = {
        #if targetEnvironment(macCatalyst)
        let d = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs").appendingPathComponent(Bundle.main.bundleIdentifier ?? "YinDuo")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
        #else
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
    }()
}
