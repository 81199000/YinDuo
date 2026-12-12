import Foundation

/// 诊断日志：追加写到 Documents/pond.log（文件 App 里可见），同时打到控制台。只记错误与关键步骤，不含账号信息。
enum PondLog {
    private static let q = DispatchQueue(label: "pond.log")
    static func w(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        print("[pond] " + s)
        q.async {
            let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pond.log")
            if let h = try? FileHandle(forWritingTo: d) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? line.write(to: d, atomically: true, encoding: .utf8) }
        }
    }
}
