import SwiftUI

/// 放不了时的醒目提示：胶囊底下那行小字被面板挡住、用户看不到原因，所以在屏幕最上面再弹一条。
@MainActor final class PlayFailBanner: ObservableObject {
    static let shared = PlayFailBanner()
    @Published var title = ""
    @Published var detail = ""
    @Published var on = false
    private var gen = 0

    func show(_ title: String, _ detail: String) {
        self.title = title; self.detail = detail
        withAnimation(.snappy) { on = true }
        gen &+= 1
        let g = gen
        Task { try? await Task.sleep(for: .seconds(6)); if g == gen { withAnimation(.snappy) { on = false } } }
    }
    func hide() { gen &+= 1; withAnimation(.snappy) { on = false } }
}

struct PlayFailBannerView: View {
    @ObservedObject private var b = PlayFailBanner.shared
    var body: some View {
        if b.on {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 18))
                VStack(alignment: .leading, spacing: 3) {
                    Text(b.title).font(.system(size: 15, weight: .bold))
                    Text(b.detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.black.opacity(0.78)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.orange.opacity(0.5), lineWidth: 0.8))
            .padding(.horizontal, 16).padding(.top, 8)
            .onTapGesture { b.hide() }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
