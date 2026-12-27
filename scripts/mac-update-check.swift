// Mac 自动更新：下载校验、拒绝坏包、替换和回滚。用临时签名的假 App，不联网、不碰已安装的音多。
// 跑法：scripts/test-mac-update.sh
import Foundation

var fails = 0
func check(_ ok: Bool, _ name: String) { print((ok ? "PASS " : "FAIL ") + name); if !ok { fails += 1 } }
@discardableResult func sh(_ c: String) -> Int32 {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", c]
    p.standardError = FileHandle.nullDevice; try! p.run(); p.waitUntilExit(); return p.terminationStatus
}
let root = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
let id = "test.yinduo.update"

func makeApp(_ path: String, _ v: String, id: String = id) {
    sh("""
    rm -rf '\(path)'; mkdir -p '\(path)/Contents/MacOS'; cp /usr/bin/true '\(path)/Contents/MacOS/t'
    cat > '\(path)/Contents/Info.plist' <<X
    <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>\(id)</string><key>CFBundleExecutable</key><string>t</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>\(v)</string></dict></plist>
    X
    codesign --force -s - '\(path)'
    """)
}
func version(_ a: URL) -> String { NSDictionary(contentsOf: a.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? "" }

let app = root.appendingPathComponent("安装 位置/音多.app")
func fresh(_ req: String? = "identifier \"\(id)\"") -> YDMacUpdater {
    makeApp(app.path, "2.3")
    let d = root.appendingPathComponent("cache"); try? fm.removeItem(at: d)
    return YDMacUpdater(app: app, current: "2.3", dir: d, requirement: req)
}
func pack(_ v: String, claim: String? = nil, id: String = id, tamper: Bool = false, sha: String? = nil) -> YDMacUpdater.Package {
    let a = root.appendingPathComponent("src/音多.app"), z = root.appendingPathComponent("p-\(UUID().uuidString).zip")
    makeApp(a.path, v, id: id)
    if tamper { sh("echo x > '\(a.path)/Contents/extra'") }
    sh("ditto -c -k --sequesterRsrc --keepParent '\(a.path)' '\(z.path)'")
    let n = (try! fm.attributesOfItem(atPath: z.path)[.size] as! NSNumber).int64Value
    return .init(version: claim ?? v, url: z, size: n, sha256: try! sha ?? YDMacUpdater.sha256(z))
}
func prepare(_ u: YDMacUpdater, _ p: YDMacUpdater.Package) -> [String] {
    let s = DispatchSemaphore(value: 0); var log: [String] = []
    u.prepare(p, auto: true) { r in
        let k = r["stage"] as! String; log.append(k)
        if ["ready", "error", "unsupported"].contains(k) { s.signal() }
    }
    return s.wait(timeout: .now() + 30) == .success ? log : log + ["timeout"]
}

check(YDMacUpdater.newer("2.10", than: "2.9") && !YDMacUpdater.newer("2.3", than: "2.3") && !YDMacUpdater.newer("2.2", than: "2.3"), "版本比较")
var u = fresh()
check(prepare(u, pack("2.4", sha: String(repeating: "0", count: 64))).last == "error" && u.ready == nil, "sha256 不对：拒绝")
check(prepare(u, pack("2.4", tamper: true)).last == "error" && u.ready == nil, "签名后被改过：拒绝")
check(prepare(u, pack("2.4", id: "other.app")).last == "error" && u.ready == nil, "不是同一个 App：拒绝")
check(prepare(u, pack("2.2")).last == "error" && u.ready == nil, "版本更低：拒绝")
check(prepare(u, pack("2.2", claim: "2.4")).last == "error" && u.ready == nil, "清单和安装包版本不一致：拒绝")
u = fresh(YDMacUpdater.developerID(id, team: "ABCDE12345"))
check(prepare(u, pack("2.4")).last == "error" && u.ready == nil, "不是 Developer ID 签名：拒绝")
check(prepare(fresh(nil), pack("2.4")) == ["unsupported"], "自己编译的不自动更新")
check(version(app) == "2.3", "以上都没动旧版")

u = fresh()
let good = pack("2.4")
let log = prepare(u, good)
check(log.first == "download" && log.last == "ready" && u.ready?.version == "2.4", "正常下载并校验")
let again = YDMacUpdater(app: app, current: "2.3", dir: u.dir, requirement: u.requirement)
check(prepare(again, good) == ["ready"], "下过的重开后直接可用，不重下")

// 交换 + 回滚（用假的打开命令）
let parent = app.deletingLastPathComponent(), side = parent.appendingPathComponent(".side.app")
try! fm.copyItem(at: u.ready!.app, to: side)
try! YDMacUpdater.swap(side, app)
check(version(app) == "2.4" && version(side) == "2.3", "原子交换")
func settle(_ ok: () -> Bool) { for _ in 0..<50 where !ok() { usleep(100_000) } }
try! YDMacUpdater.spawnRelaunch(pid: 999_999, app: app, old: side, opener: "/usr/bin/false")
settle { version(app) == "2.3" && !fm.fileExists(atPath: side.path) }
check(version(app) == "2.3" && !fm.fileExists(atPath: side.path), "新版打不开：换回旧版")
try! fm.copyItem(at: u.ready!.app, to: side); try! YDMacUpdater.swap(side, app)
try! YDMacUpdater.spawnRelaunch(pid: 999_999, app: app, old: side, opener: "/usr/bin/true")
settle { !fm.fileExists(atPath: side.path) }
check(version(app) == "2.4" && !fm.fileExists(atPath: side.path), "新版打开后清掉旧版")
sh("chmod 555 '\(parent.path)'")
check(u.blocked() != nil && (try? u.install()) == nil, "没有写权限：不更新")
sh("chmod 755 '\(parent.path)'")
check(try! fm.contentsOfDirectory(atPath: parent.path) == ["音多.app"], "没留下临时文件")
print(fails == 0 ? "mac update passed" : "失败 \(fails)"); exit(fails == 0 ? 0 : 1)
