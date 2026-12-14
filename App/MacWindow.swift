#if targetEnvironment(macCatalyst)
import UIKit

/// Mac 窗口：可自由拉伸，最小 800×560，不设上限。
/// （曾试过首次启动钉死 1180×820 再放开——放开不生效，窗口会永远锁住，已删。）
enum MacWindow {
    static func configure() {
        for s in UIApplication.shared.connectedScenes {
            guard let ws = s as? UIWindowScene else { continue }
            ws.sizeRestrictions?.minimumSize = CGSize(width: 800, height: 560)
            ws.sizeRestrictions?.maximumSize = CGSize(width: 10_000, height: 10_000)
        }
    }
}
#endif
