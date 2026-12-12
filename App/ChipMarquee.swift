import SwiftUI

/// 单行文字：放得下就原样显示；放不下就在给的宽度里来回滚动（停 1.2 秒 → 滚过去 → 停 → 回头），绝不撑宽外层。
struct ChipMarquee: View {
    let text: String
    @State private var full: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 占位用不 fixedSize 的单行字：理想宽 = 文字宽，外面挤时能被压窄（fixedSize 会硬撑宽胶囊）
        Text(text)
            .lineLimit(1)
            .truncationMode(.tail)
            .hidden()
            .background(alignment: .leading) {
                Text(text).lineLimit(1).fixedSize().hidden()
                    .background(GeometryReader { g in Color.clear.onAppear { full = g.size.width }.onChange(of: g.size.width) { _, w in full = w } })
            }
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    let over = max(0, full - box.size.width)
                    if over < 1 || reduceMotion {
                        Text(text).lineLimit(1).fixedSize()
                    } else {
                        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                            Text(text).lineLimit(1).fixedSize()
                                .offset(x: -Self.shift(over, ctx.date))
                        }
                    }
                }
                .clipped()
            }
    }

    /// 停 1.2s → 30pt/s 滚到尾 → 停 1.2s → 滚回 → 循环
    static func shift(_ over: CGFloat, _ d: Date) -> CGFloat {
        let pause = 1.2, run = Double(over) / 30
        let cycle = 2 * (pause + run)
        let t = d.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        if t < pause { return 0 }
        if t < pause + run { return CGFloat((t - pause) / run) * over }
        if t < 2 * pause + run { return over }
        return over * CGFloat(1 - (t - 2 * pause - run) / run)
    }
}
