import CoreImage
import SwiftUI
import UIKit

/// 滑专辑省 GPU：模糊 / 阴影这类每帧都要离屏重算的效果，事先烤成一张静态图，屏上只贴图
@MainActor
enum GPUBake {
    private static let ci = CIContext(options: [.cacheIntermediates: false])
    private static var blurMemo: [String: UIImage] = [:]
    private static var capMemo: [String: (CGImage, CGFloat)] = [:]
    private static var cardShadowImg: UIImage?

    /// 全屏底图：缩小后高斯模糊 + 提饱和度一次算好（原来 .blur(50) 每帧整屏重算）
    static func blurred(_ img: UIImage, radius: Double, key: String) -> UIImage {
        let k = "\(key)|\(Int(radius))"
        if let m = blurMemo[k] { return m }
        let edge: CGFloat = 240
        let src = img.preparingThumbnail(of: CGSize(width: edge, height: edge)) ?? img
        guard let cg = src.cgImage else { return img }
        // 原 radius 是相对屏幕（约 400pt 宽）的，缩到 240 像素后按比例换算
        let r = radius * Double(edge) / 400
        var out = CIImage(cgImage: cg).clampedToExtent()
        if r > 0.3 { out = out.applyingGaussianBlur(sigma: r / 2) }
        out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.1])
            .cropped(to: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let res = ci.createCGImage(out, from: out.extent) else { return img }
        let ui = UIImage(cgImage: res)
        if blurMemo.count > 24 { blurMemo.removeAll() }
        blurMemo[k] = ui
        return ui
    }

    /// 字幕图带上阴影（radius 6、下移 2，同原 .shadow），返回新图 + 四周多出的边（点）
    static func captionShadowed(_ cap: CGImage, key: String, scale: CGFloat = 3) -> (CGImage, CGFloat) {
        if let m = capMemo[key] { return m }
        let pad: CGFloat = 10
        let w = CGFloat(cap.width) / scale, h = CGFloat(cap.height) / scale
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = scale; fmt.opaque = false
        let r = UIGraphicsImageRenderer(size: CGSize(width: w + pad * 2, height: h + pad * 2), format: fmt)
        let img = r.image { ctx in
            let c = ctx.cgContext
            c.setShadow(offset: CGSize(width: 0, height: 2), blur: 12, color: UIColor.black.withAlphaComponent(0.5).cgColor)
            UIImage(cgImage: cap, scale: scale, orientation: .up).draw(in: CGRect(x: pad, y: pad, width: w, height: h))
        }
        let res = (img.cgImage ?? cap, img.cgImage == nil ? 0 : pad)
        if capMemo.count > 80 { capMemo.removeAll() }
        capMemo[key] = res
        return res
    }

    /// 卡片投影：一张软阴影贴图垫在卡片下面（原 .shadow(radius 8, y 5) 在 3D 变换的卡片上每帧离屏算）
    /// 贴图按 100pt 卡片画，四周各留 24pt
    static var cardShadow: UIImage {
        if let s = cardShadowImg { return s }
        let side: CGFloat = 100, pad: CGFloat = 24
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 2; fmt.opaque = false
        let img = UIGraphicsImageRenderer(size: CGSize(width: side + pad * 2, height: side + pad * 2), format: fmt).image { ctx in
            let c = ctx.cgContext
            c.setShadow(offset: CGSize(width: 0, height: 5), blur: 16, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            // 卡片本体画在可见区外，只留下影子
            c.translateBy(x: -1000, y: 0)
            c.setShadow(offset: CGSize(width: 1000, height: 5), blur: 16, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            UIColor.black.setFill()
            c.addPath(UIBezierPath(roundedRect: CGRect(x: pad, y: pad, width: side, height: side), cornerRadius: 2).cgPath)
            c.fillPath()
        }
        cardShadowImg = img
        return img
    }
}
