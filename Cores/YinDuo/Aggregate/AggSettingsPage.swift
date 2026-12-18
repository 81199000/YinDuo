import CodaCore
import SwiftUI
import UIKit

// 面板第五个 Tab「设置」：顶部一张音多名片（版本 / 有无更新），下面按用途分组的卡片，彩色方块图标。
// 点一行在同一块玻璃里左推进去（复用 MusicDock 外观页的推入 / 右滑返回）：
// 播放 / 鱼池 / 歌词 = PondPickerForm 按分类过滤；下载管理 = AggDownloadsPage；通知 / 关于 = 本文件里的页。
// 问题反馈 / 我的反馈 用全屏表单（FCFeedback.swift，和抖多 / 果多共用），浏览器登录弹 LanLoginPage。

/// 设置 Tab 根页。
struct AggSettingsPage: View {
    let onOpen: () -> Void
    @ObservedObject private var downloads = YDDownload.shared
    @ObservedObject private var update = YinDuoUpdate.shared
    @ObservedObject private var notices = YinDuoNotices.shared
    @ObservedObject private var core = YDAggCore.shared
    private var feedback: FCFeedbackStore { FCFeedbackStore.shared }

    private var downloadSummary: String {
        let n = downloads.tasks.count
        return n > 0 ? "下载中 \(n) 首" : downloads.downloadedCount > 0 ? "\(downloads.downloadedCount) 首 · \(YDDownload.sizeText(downloads.totalBytes))" : "没有下载"
    }

    @State private var cacheText: String?

    private var loggedCount: Int { YDAggCore.allPlatforms.filter(core.isLoggedIn).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                group("听歌") {
                    row(.play)
                    divider
                    row(.lyrics)
                    divider
                    row(.pond)
                }
                group("其他") {
                    row(.storage, value: cacheText)
                    divider
                    row(.notices, badge: notices.unread, value: notices.items.isEmpty ? "暂无" : nil)
                    divider
                    action(symbol: "exclamationmark.bubble.fill", tint: Color(red: 0.95, green: 0.3, blue: 0.3), title: "反馈",
                           sub: "", value: feedback.records.isEmpty ? nil : "\(feedback.records.count) 条",
                           badge: feedback.unreadCount, id: "settings.feedback") {
                        SettingsNav.shared.feedback = feedback.records.isEmpty ? .new : .mine
                    }
                    divider
                    row(.about, badge: update.hasUpdate ? 1 : 0, value: update.hasUpdate ? "有新版" : "v\(YinDuoAbout.version)")
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .task {
            let b = await Task.detached(priority: .utility) { CacheLimit.cacheBytes() }.value
            cacheText = ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
        }
    }

    // MARK: 分组 / 行

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            VStack(spacing: 0) { content() }
                .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var divider: some View { Divider().overlay(.white.opacity(0.08)).padding(.leading, 60) }

    private func open(_ c: SettingsCategory) {
        SettingsNav.shared.category = c
        onOpen()
    }

    private func row(_ c: SettingsCategory, badge: Int = 0, value: String? = nil) -> some View {
        Button { open(c) } label: {
            cell(icon: SettingsIcon(symbol: c.icon, tint: c.tint), title: c.title, sub: c.detail, value: value, badge: badge)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.\(c.rawValue)")
    }

    private func action(symbol: String, tint: Color, title: String, sub: String = "", value: String? = nil, badge: Int = 0,
                        id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            cell(icon: SettingsIcon(symbol: symbol, tint: tint), title: title, sub: sub, value: value, badge: badge)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func cell(icon: SettingsIcon, title: String, sub: String, value: String?, badge: Int) -> some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15.5, weight: .semibold))
                if !sub.isEmpty {
                    Text(sub).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(.system(size: 13)).foregroundStyle(.white.opacity(0.45)).lineLimit(1) }
            if badge > 0 {
                Text("\(badge)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(minWidth: 18, minHeight: 18).padding(.horizontal, badge > 9 ? 4 : 0)
                    .background(Color.red, in: Capsule())
            }
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.3))
        }
        .padding(.horizontal, 15).frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}
