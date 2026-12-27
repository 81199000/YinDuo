import CryptoKit
import Foundation
import Security

/// 音多 Mac 版自动更新：下载 → 校验 → 等用户点「重启更新」→ 换掉旧版并重新打开。
/// 新版必须同时满足：大小和 sha256 与版本清单一致、是同一开发者的 Developer ID 签名、版本号比现在高。
/// 换的时候先把新版放到旧版旁边再原子交换，任何一步失败旧版都原样不动。
final class YDMacUpdater: NSObject, URLSessionDownloadDelegate {
    struct Failure: Error { let msg: String; init(_ m: String) { msg = m } }
    struct Package { let version: String, url: URL, size: Int64, sha256: String }

    let app: URL
    let current: String
    let dir: URL
    /// 新版要满足的签名要求；nil = 当前这份没有开发者签名（自己编的），不自动更新
    let requirement: String?
    private(set) var ready: (version: String, app: URL)?
    private var busy = false
    private var onProgress: ((Double) -> Void)?
    private var onFile: ((Result<URL, Error>) -> Void)?
    private let work = DispatchQueue(label: "yinduo.updater", qos: .utility)

    init(app: URL, current: String, dir: URL, requirement: String?) {
        self.app = app; self.current = current; self.dir = dir; self.requirement = requirement
    }

    static func forRunningApp() -> YDMacUpdater {
        let b = Bundle.main
        let id = b.bundleIdentifier ?? ""
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return YDMacUpdater(app: b.bundleURL, current: b.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
                            dir: caches.appendingPathComponent(id).appendingPathComponent("MacUpdate"),
                            requirement: ownTeam().map { developerID(id, team: $0) })
    }

    static func developerID(_ id: String, team: String) -> String {
        "identifier \"\(id)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
    }

    private static func ownTeam() -> String? {
        var code: SecCode?, st: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st,
              SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// 1.2.10 > 1.2.9：按段比数字
    static func newer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending && a != b }

    // MARK: 下载和校验

    /// 回调都在后台队列；stage：download（带 p）/ verify / ready / error（带 msg）/ unsupported（带 msg）
    func prepare(_ p: Package, auto: Bool, reply: @escaping ([String: Any]) -> Void) {
        work.async { [self] in
            if let r = ready, r.version == p.version { reply(["stage": "ready", "version": r.version]); return }
            guard !busy else { return }
            if let why = blocked() { reply(["stage": "unsupported", "msg": why]); return }
            busy = true
            let done: ([String: Any]) -> Void = { [self] r in busy = false; reply(r) }
            let home = dir.appendingPathComponent(p.version)
            // 上次下好还没装的，验过直接用；其余旧文件清掉
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent != p.version { try? FileManager.default.removeItem(at: f) }
            if let a = Self.findApp(home), (try? check(a, version: p.version)) != nil {
                ready = (p.version, a); done(["stage": "ready", "version": p.version]); return
            }
            reply(["stage": "download", "p": 0.0])
            download(p.url, auto: auto, progress: { reply(["stage": "download", "p": $0]) }) { [self] res in
                work.async { [self] in
                    do {
                        let zip = try res.get()
                        defer { try? FileManager.default.removeItem(at: zip) }
                        reply(["stage": "verify"])
                        let a = try unpack(zip, p, into: home)
                        ready = (p.version, a)
                        done(["stage": "ready", "version": p.version])
                    } catch {
                        try? FileManager.default.removeItem(at: home)
                        done(["stage": "error", "msg": (error as? Failure)?.msg ?? "下载没成功，检查网络后再试"])
                    }
                }
            }
        }
    }

    /// 不能自己替换自己的几种情况
    func blocked() -> String? {
        if requirement == nil { return "这一份是自己编译的，请手动更新" }
        if app.path.contains("/AppTranslocation/") { return "先把音多拖进「应用程序」再打开，才能自动更新" }
        if access(app.deletingLastPathComponent().path, W_OK) != 0 || access(app.path, W_OK) != 0 { return "没有权限替换这个位置的音多，请手动更新" }
        return nil
    }

    private func unpack(_ zip: URL, _ p: Package, into home: URL) throws -> URL {
        let size = (try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size == p.size, try Self.sha256(zip) == p.sha256.lowercased() else { throw Failure("安装包不完整，请重试") }
        try? FileManager.default.removeItem(at: home)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, home.path])
        guard let a = Self.findApp(home) else { throw Failure("安装包里没有音多") }
        try check(a, version: p.version)
        return a
    }

    func check(_ a: URL, version: String) throws {
        let info = NSDictionary(contentsOf: a.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version, Self.newer(version, than: current) else { throw Failure("安装包的版本不对，没有更新") }
        var code: SecStaticCode?, req: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard let requirement,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
              SecStaticCodeCreateWithPath(a as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, req) == errSecSuccess else { throw Failure("新版的签名没通过校验，没有更新") }
    }

    // MARK: 替换

    /// 换成新版，并留一个等本进程退出后重新打开的小脚本。成功后调用方要马上退出。
    func install() throws {
        guard let r = ready else { throw Failure("新版还没准备好") }
        if let why = blocked() { throw Failure(why) }
        let side = app.deletingLastPathComponent().appendingPathComponent(".yinduo-update-\(UUID().uuidString).app")
        do {
            do { try FileManager.default.copyItem(at: r.app, to: side) } catch { throw Failure("磁盘空间不够或没有权限，没有更新") }
            try check(side, version: r.version)
            try Self.swap(side, app)
        } catch {
            try? FileManager.default.removeItem(at: side)
            throw error
        }
        // 交换之后 side 里是旧版：新版打不开就换回去
        do { try Self.spawnRelaunch(pid: getpid(), app: app, old: side) } catch {
            try? Self.swap(side, app)
            try? FileManager.default.removeItem(at: side)
            throw Failure("没法重新打开音多，没有更新")
        }
        try? FileManager.default.removeItem(at: dir)
    }

    static func swap(_ a: URL, _ b: URL) throws {
        if renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 { return }
        guard errno == ENOTSUP else { throw Failure("没有权限替换音多，请手动更新") }
        let tmp = a.path + ".old"   // 不支持原子交换的磁盘格式
        guard rename(b.path, tmp) == 0 else { throw Failure("没有权限替换音多，请手动更新") }
        guard rename(a.path, b.path) == 0 else { rename(tmp, b.path); throw Failure("替换没成功，还是原来的版本") }
        rename(tmp, a.path)
    }

    static let relaunchScript = """
    i=0; while kill -0 "$1" 2>/dev/null && [ $i -lt 120 ]; do sleep 0.25; i=$((i+1)); done
    if "$4" "$2"; then rm -rf "$3"
    else mv "$2" "$3.bad" && mv "$3" "$2"; rm -rf "$3.bad"; "$4" "$2"; fi
    """

    static func spawnRelaunch(pid: Int32, app: URL, old: URL, opener: String = "/usr/bin/open") throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", relaunchScript, "yinduo-update", "\(pid)", app.path, old.path, opener]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
    }

    // MARK: 小工具

    private static func findApp(_ d: URL) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "app" }
    }

    static func sha256(_ f: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: f)
        defer { try? h.close() }
        var s = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { s.update(data: d) }
        return s.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("安装包解不开，请重试") }
    }

    private func download(_ url: URL, auto: Bool, progress: @escaping (Double) -> Void, done: @escaping (Result<URL, Error>) -> Void) {
        onProgress = progress; onFile = done
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        // 后台自动下载不用手机热点和低数据模式的流量；用户自己点的不限
        cfg.allowsExpensiveNetworkAccess = !auto
        cfg.allowsConstrainedNetworkAccess = !auto
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        s.downloadTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)).resume()
        s.finishTasksAndInvalidate()
    }

    private var lastPercent = -1
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData n: Int64, totalBytesWritten got: Int64, totalBytesExpectedToWrite total: Int64) {
        guard total > 0 else { return }
        let pc = Int(got * 100 / total)
        if pc != lastPercent { lastPercent = pc; onProgress?(Double(pc) / 100) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        // 系统在这个回调返回后就删临时文件，先挪走
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("yinduo-\(UUID().uuidString).zip")
        let code = (t.response as? HTTPURLResponse)?.statusCode ?? 200
        if code == 200, (try? FileManager.default.moveItem(at: loc, to: keep)) != nil { finish(.success(keep)) }
        else { finish(.failure(Failure("下载没成功，稍后再试"))) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e { finish(.failure(e)) } }

    private func finish(_ r: Result<URL, Error>) { let f = onFile; onFile = nil; onProgress = nil; lastPercent = -1; f?(r) }
}
