import MusicKit
import UniformTypeIdentifiers
import SwiftUI

// 官方核心的音乐来源设置（NAS / Apple Music / 本机文件），从池音 SettingsPages 搬来。

enum MusicAuthorizationStatusText {
    static func current() -> String {
        switch MusicAuthorization.currentStatus {
        case .authorized: "已连接"
        case .denied: "已拒绝（到系统设置里允许）"
        case .restricted: "受限制"
        default: "未连接"
        }
    }
}

struct SourcesSettingsPage: View {
    @ObservedObject private var store = SourceStore.shared
    @State private var adding = false
    @State private var pickingFolder = false
    @State private var folderCount = LocalFilesSource.folders().count - 1
    @State private var appleStatus = MusicAuthorizationStatusText.current()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("NAS / 服务器") {
                    if store.servers.isEmpty {
                        Text("还没有添加。支持 Navidrome、Airsonic、Gonic 以及开启了 Subsonic 接口的服务器。")
                            .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).padding(15)
                    }
                    ForEach(store.servers, id: \.id) { s in
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "server.rack", tint: .blue, size: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.displayName).font(.system(size: 15, weight: .semibold))
                                Text("\(s.config.username) · \(s.config.baseURL)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) { store.removeServer(s.config) } label: {
                                Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(.red.opacity(0.85))
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 15).padding(.vertical, 10)
                    }
                    Button { adding = true } label: {
                        Label("添加服务器", systemImage: "plus.circle.fill").font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(15).contentShape(Rectangle())
                    }.buttonStyle(.plain).tint(.cyan)
                }
                section("Apple Music") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("连接你自己的 Apple Music 订阅，搜索、播放你的资料库和歌单。Apple Music 的歌由系统播放器播放：没有均衡器，鱼池用固定律动；歌词来自开放歌词库 LRCLIB，部分歌曲没有。")
                            .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                        Text("状态：\(appleStatus)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                    }.padding(15)
                    Divider().overlay(.white.opacity(0.08))
                    Button {
                        Task { _ = await AppleMusicSource.authorize(); appleStatus = MusicAuthorizationStatusText.current() }
                    } label: {
                        Label("连接 Apple Music", systemImage: "music.note").font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(15).contentShape(Rectangle())
                    }.buttonStyle(.plain).tint(.cyan)
                }
                section("本机文件") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("「文件」App → 我的 iPhone → 池音 文件夹里放的音乐会自动出现在「音乐库 → 本机」。同名 .lrc 文件会当作歌词。")
                            .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                    }.padding(15)
                    Divider().overlay(.white.opacity(0.08))
                    Button { pickingFolder = true } label: {
                        Label("选择其他文件夹（\(max(0, folderCount)) 个）", systemImage: "folder.badge.plus").font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(15).contentShape(Rectangle())
                    }.buttonStyle(.plain).tint(.cyan)
                }
                Text("你的服务器地址和密码只保存在这台手机上（密码存钥匙串），池音不会上传到任何地方。播放的是你自己服务器或文件里的音乐，池音本身不提供、不下载任何音乐内容。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).padding(.horizontal, 6)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .sheet(isPresented: $adding) { AddServerSheet() }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let url) = r {
                LocalFilesSource.addFolder(url)
                folderCount = LocalFilesSource.folders().count - 1
                Task { await store.local.rescan() }
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            VStack(spacing: 0) { content() }.liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

struct AddServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = "http://"
    @State private var user = ""
    @State private var pass = ""
    @State private var testing = false
    @State private var message: String?
    @State private var ok = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称（可不填）", text: $name)
                    TextField("地址，如 http://nas.local:4533", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("用户名", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码", text: $pass)
                } footer: {
                    Text("连接的是你自己的 Subsonic 兼容服务器（如 Navidrome）。局域网地址可以用 http://，走公网请用 https://。")
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack { Text("测试连接"); if testing { Spacer(); ProgressView() } }
                    }.disabled(testing || user.isEmpty || url.count < 8)
                    if let message { Text(message).font(.footnote).foregroundStyle(ok ? .green : .orange) }
                }
            }
            .navigationTitle("添加服务器").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        SourceStore.shared.addServer(SubsonicConfig(name: name, baseURL: url.trimmingCharacters(in: .whitespaces), username: user), password: pass)
                        dismiss()
                    }.disabled(!ok)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.cyan)
    }

    private func test() async {
        testing = true; defer { testing = false }
        let probe = SubsonicSource(config: SubsonicConfig(name: name, baseURL: url.trimmingCharacters(in: .whitespaces), username: user), password: pass)
        do { try await probe.ping(); ok = true; message = "连接成功，可以保存" }
        catch { ok = false; message = error.localizedDescription }
    }
}

// MARK: - 关于页

