import SwiftUI

// 展开面板骨架与通用行组件（从 MusicDock.swift 拆出）

enum PanelTab: String, CaseIterable { case today = "今天", search = "搜索", artist = "歌手", mine = "我的", settings = "设置" }

/// 面板摆法（按屏幕宽度分）：外屏窄 → 一列；内屏（竖屏、横屏同一套底部上拉）→ 内容两列。
/// 半折叠按下半屏鱼池的宽度：够宽两列，否则一列。
enum PanelPose: Equatable {
    case outer, inner
    init(size: CGSize, area: CGRect) { self = area.width >= 560 ? .inner : .outer }
}

private struct PanelColumnsKey: EnvironmentKey { static let defaultValue = 1 }
extension EnvironmentValues {
    /// 面板页的列数：内屏竖屏 2，其余 1。各页自己决定怎么分两列。
    var panelColumns: Int {
        get { self[PanelColumnsKey.self] }
        set { self[PanelColumnsKey.self] = newValue }
    }
}

/// 两列时左右并排、顶对齐；一列时上下叠。页面只给出左右两块内容，不用各写两套。
struct PanelColumns<L: View, R: View>: View {
    @Environment(\.panelColumns) private var columns
    @ViewBuilder var left: L
    @ViewBuilder var right: R
    var body: some View {
        if columns >= 2 {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 0) { left }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) { right }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            left
            right
        }
    }
}

/// 展开面板主页：四个 Tab 的内容由核心提供（音多核心 = 聚合页 / 旧版汽水页，见 CoreSlots.panelContent）。
struct MusicPanel: View {
    @ObservedObject var player: SongPlayer
    let onClose: () -> Void
    let onPalette: () -> Void

    var body: some View {
        CoreSlots.panelContent(player: player, onClose: onClose, onPalette: onPalette)
    }
}

struct TabStrip: View {
    @Binding var tab: PanelTab
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 4) {
            ForEach(PanelTab.allCases, id: \.self) { t in
                Button { withAnimation(.snappy) { tab = t } } label: {
                    Text(t.rawValue).font(.system(size: 15, weight: tab == t ? .bold : .medium))
                        .foregroundStyle(tab == t ? .white : .white.opacity(0.6))
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background {
                            if tab == t {
                                Capsule().fill(.white.opacity(0.18)).matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlass(Capsule())
    }
}

struct SectionHeader: View {
    let title: String
    var action: String?
    var onAction: (() -> Void)?
    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .bold))
            Spacer()
            if let action, let onAction {
                Button(action, action: onAction).font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
            }
        }
        .padding(.top, 16).padding(.bottom, 8)
    }
}
