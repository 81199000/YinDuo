import UIKit

/// iPad 屏幕大：歌词字号上限按屏幕短边放大（手机 = 1，不变）。
enum LyricScale {
    static let k: CGFloat = {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 1 }
        let s = UIScreen.main.bounds.size
        return max(1, min(1.8, min(s.width, s.height) / 560))
    }()
}

/// iPad 上封面放得大：按平台规则换高清图，解码上限也放大。手机原样。
enum CoverHD {
    static let on = UIDevice.current.userInterfaceIdiom == .pad

    static func decodeEdge(_ phone: CGFloat) -> CGFloat { on ? phone * 2 : phone }

    /// 只改尺寸参数，地址其余部分原样（抖音系 CDN 带签名，不动）。
    static func url(_ url: URL) -> URL {
        guard on, !url.isFileURL, let host = url.host?.lowercased() else { return url }
        var s = url.absoluteString
        if host == "y.gtimg.cn" || host.hasSuffix(".qpic.cn") {
            // QQ：T002R300x300M000 → 800x800
            s = s.replacingOccurrences(of: #"(T00[12])R\d+x\d+(M000)"#, with: "$1R800x800$2", options: .regularExpression)
        } else if host.hasSuffix("music.126.net") {
            // 网易云：param=300y300 → 1000y1000（原图小于这个就给原图）
            if s.range(of: #"param=\d+y\d+"#, options: .regularExpression) != nil {
                s = s.replacingOccurrences(of: #"param=\d+y\d+"#, with: "param=1000y1000", options: .regularExpression)
            } else if url.query == nil {
                s += "?param=1000y1000"
            }
        } else if host.hasSuffix("kugou.com") {
            // 酷狗：/stdmusic/240/ → 最大档 480
            s = s.replacingOccurrences(of: #"/stdmusic/\d+/"#, with: "/stdmusic/480/", options: .regularExpression)
        }
        return URL(string: s) ?? url
    }
}
