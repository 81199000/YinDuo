import Combine
import Foundation
import Security

/// 钥匙串里存 / 取服务器密码。密码不进 UserDefaults，不上传。
enum Keychain {
    private static let service = "me.rrmm.pondplayer.server"

    static func set(_ password: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }
}

/// 所有音源的注册表。界面和播放器通过它找到「这首歌该问谁要」。
@MainActor
final class SourceStore: ObservableObject {
    static let shared = SourceStore()

    let local = LocalFilesSource()
    @Published private(set) var servers: [SubsonicSource] = []
    /// 内置演示源（审核员 / 新用户没有 NAS 时也能体验）
    let demo = DemoSource()
    /// Apple Music（MusicKit）。用户授权后才可用。
    let appleMusic = AppleMusicSource()

    private static let configsKey = "subsonicConfigs"

    private init() { reload() }

    var all: [any MusicSource] { [local as any MusicSource] + servers.map { $0 as any MusicSource } + [appleMusic as any MusicSource, demo as any MusicSource] }

    func source(id: String) -> (any MusicSource)? { all.first { $0.id == id } }

    private func reload() {
        let data = UserDefaults.standard.data(forKey: Self.configsKey) ?? Data()
        let configs = (try? JSONDecoder().decode([SubsonicConfig].self, from: data)) ?? []
        servers = configs.map { SubsonicSource(config: $0, password: Keychain.get(account: $0.id) ?? "") }
    }

    func addServer(_ config: SubsonicConfig, password: String) {
        var configs = servers.map(\.config).filter { $0.id != config.id }
        configs.append(config)
        Keychain.set(password, account: config.id)
        UserDefaults.standard.set(try? JSONEncoder().encode(configs), forKey: Self.configsKey)
        reload()
    }

    func removeServer(_ config: SubsonicConfig) {
        Keychain.delete(account: config.id)
        let configs = servers.map(\.config).filter { $0.id != config.id }
        UserDefaults.standard.set(try? JSONEncoder().encode(configs), forKey: Self.configsKey)
        reload()
    }

    /// 没有任何真实音源（没服务器、本机也没歌）= 首次使用，界面引导用户添加。
    var hasRealSource: Bool { !servers.isEmpty }
}
