import CoreText
import SwiftUI
import UIKit

/// 歌词可选字体。三类：
/// - 随包：App 里带着的开源中文字体（SIL OFL），装好就能用；
/// - 系统：iOS 自带的苹方，直接能用；
/// - 苹果字库：iOS 系统字库里的中文字体，首次选用时由系统从苹果服务器下载（几 MB 到十几 MB），
///   下完存在系统里，以后每次启动只需「激活」一下（本地，瞬间完成）。
struct LyricFontOption: Identifiable, Hashable {
    enum Kind { case bundled, system, apple }
    let id: String        // PostScript 名，也是存进 AppStorage 的值
    let name: String
    let kind: Kind
}

enum LyricFonts {
    static let bundled: [LyricFontOption] = [
        .init(id: "MaShanZheng-Regular", name: "马善政 · 毛笔", kind: .bundled),
        .init(id: "ZCOOLXiaoWei-Regular", name: "站酷小薇 · 秀气", kind: .bundled),
        .init(id: "LXGWWenKaiLite-Regular", name: "霞鹜文楷 · 书卷", kind: .bundled),
        .init(id: "ZCOOLKuaiLe-Regular", name: "站酷快乐体 · 俏皮", kind: .bundled),
        .init(id: "ZCOOLQingKeHuangYou-Regular", name: "站酷庆科黄油 · 粗圆", kind: .bundled),
        .init(id: "LongCang-Regular", name: "龙藏体 · 手写", kind: .bundled),
        .init(id: "ZhiMangXing-Regular", name: "志莽行书 · 行书", kind: .bundled),
        .init(id: "LiuJianMaoCao-Regular", name: "刘建毛草 · 草书", kind: .bundled),
    ]

    static let system: [LyricFontOption] = [
        .init(id: "PingFangSC-Ultralight", name: "苹方 · 极细", kind: .system),
        .init(id: "PingFangSC-Thin", name: "苹方 · 纤细", kind: .system),
        .init(id: "PingFangSC-Light", name: "苹方 · 细", kind: .system),
        .init(id: "PingFangSC-Regular", name: "苹方 · 常规", kind: .system),
        .init(id: "PingFangSC-Medium", name: "苹方 · 中黑", kind: .system),
        .init(id: "PingFangSC-Semibold", name: "苹方 · 中粗", kind: .system),
    ]

    static let apple: [LyricFontOption] = [
        .init(id: "SimSong-Regular", name: "简宋", kind: .apple),
        .init(id: "STFangsong", name: "仿宋", kind: .apple),
        .init(id: "STKaitiSC-Regular", name: "楷体", kind: .apple),
        .init(id: "STKaitiSC-Bold", name: "楷体 · 粗", kind: .apple),
        .init(id: "STXingkaiSC-Light", name: "行楷 · 细", kind: .apple),
        .init(id: "STXingkaiSC-Bold", name: "行楷 · 粗", kind: .apple),
        .init(id: "STLibianSC-Regular", name: "隶变", kind: .apple),
        .init(id: "STBaoliSC-Regular", name: "报隶", kind: .apple),
        .init(id: "WeibeiSC-Bold", name: "魏碑", kind: .apple),
        .init(id: "STYuanti-SC-Light", name: "圆体 · 细", kind: .apple),
        .init(id: "STYuanti-SC-Regular", name: "圆体", kind: .apple),
        .init(id: "STYuanti-SC-Bold", name: "圆体 · 粗", kind: .apple),
        .init(id: "FZLTXHK--GBK1-0", name: "兰亭黑 · 纤黑", kind: .apple),
        .init(id: "FZLTZHK--GBK1-0", name: "兰亭黑 · 中黑", kind: .apple),
        .init(id: "FZLTTHK--GBK1-0", name: "兰亭黑 · 特黑", kind: .apple),
        .init(id: "HanziPenSC-W3", name: "翩翩体", kind: .apple),
        .init(id: "HanziPenSC-W5", name: "翩翩体 · 粗", kind: .apple),
        .init(id: "HannotateSC-W5", name: "手札体", kind: .apple),
        .init(id: "HannotateSC-W7", name: "手札体 · 粗", kind: .apple),
        .init(id: "DFWaWaSC-W5", name: "娃娃体", kind: .apple),
        .init(id: "YuppySC-Regular", name: "雅痞", kind: .apple),
        .init(id: "MLingWaiMedium-SC", name: "凌慧体", kind: .apple),
    ]

    static let all = bundled + system + apple
    /// 设置里只露这几款精选（都不用下载）；以前选过别的照样生效。
    static let picks: [LyricFontOption] = ["MaShanZheng-Regular", "LXGWWenKaiLite-Regular", "ZCOOLXiaoWei-Regular",
                                           "PingFangSC-Regular", "PingFangSC-Light"].compactMap { id in all.first { $0.id == id } }

    static func isReady(_ ps: String) -> Bool { UIFont(name: ps, size: 12) != nil }

    /// 启动时调用：当前选中的是苹果字库字体就激活（已下载过 = 本地瞬间完成；没下过会顺带下载）。
    static func activateSelected() {
        let ps = UserDefaults.standard.string(forKey: "lyricFont") ?? AppFonts.brush
        guard apple.contains(where: { $0.id == ps }), !isReady(ps) else { return }
        Task { @MainActor in _ = await FontDownloader.shared.fetch(ps) }
    }
}

/// 苹果字库下载（CTFontDescriptorMatchFontDescriptorsWithProgressHandler）。
@MainActor final class FontDownloader: ObservableObject {
    static let shared = FontDownloader()
    /// 下载中的进度 0…1
    @Published var progress: [String: Double] = [:]
    @Published var failed: Set<String> = []
    /// 字体就绪后 +1，让依赖字体的视图重排
    @Published var revision = 0

    func fetch(_ ps: String) async -> Bool {
        if LyricFonts.isReady(ps) { return true }
        if progress[ps] != nil { return false }
        progress[ps] = 0
        failed.remove(ps)
        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let desc = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: ps] as CFDictionary)
            var resumed = false
            CTFontDescriptorMatchFontDescriptorsWithProgressHandler([desc] as CFArray, nil) { state, info in
                let dict = info as NSDictionary
                switch state {
                case .didMatch, .didFinishDownloading:
                    break
                case .downloading:
                    if let p = dict[kCTFontDescriptorMatchingPercentage] as? Double {
                        Task { @MainActor in self.progress[ps] = p / 100 }
                    }
                case .didFailWithError:
                    if !resumed { resumed = true; cont.resume(returning: false) }
                    return false
                case .didFinish:
                    if !resumed { resumed = true; cont.resume(returning: true) }
                default: break
                }
                return true
            }
        }
        progress[ps] = nil
        let ready = ok && LyricFonts.isReady(ps)
        if ready { revision += 1 } else { failed.insert(ps) }
        return ready
    }
}

/// 设置里的「歌词字体」：按类分组，每行用该字体本身预览；苹果字库的首次点选先下载，下完再切过去。
struct LyricFontPicker: View {
    @Binding var selection: String
    @ObservedObject private var dl = FontDownloader.shared

    var body: some View {
        Section("歌词字体") {
            ForEach(LyricFonts.picks) { row($0) }
        }
    }

    private func row(_ f: LyricFontOption) -> some View {
        let _ = dl.revision
        let ready = LyricFonts.isReady(f.id)
        let busy = dl.progress[f.id]
        return Button {
            if ready { selection = f.id; return }
            Task {
                if await dl.fetch(f.id) { selection = f.id }
            }
        } label: {
            HStack(spacing: 10) {
                Text(f.name)
                    .font(ready ? .custom(f.id, size: 20) : .system(size: 17))
                    .foregroundStyle(ready ? Color.primary : Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let busy {
                    ProgressView(value: busy).frame(width: 60)
                } else if dl.failed.contains(f.id) {
                    Text("下载失败，点按重试").font(.caption).foregroundStyle(.orange)
                } else if !ready {
                    Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                }
                if selection == f.id {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
