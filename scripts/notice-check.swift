// 统一通知：音多按 apps / versions（按 App 分）过滤。
// 跑法：见 scripts/test-notices.sh
import Foundation

func check(_ ok: Bool, _ name: String) { if !ok { print("FAIL " + name); exit(1) } }

@main struct NoticeCheck {
    static func main() {
        let json = """
        {"notices":[
         {"id":"a","title":"全体","body":"x"},
         {"id":"b","title":"只给抖多","body":"x","apps":["douduo"]},
         {"id":"c","title":"音多旧版","body":"x","apps":["yinduo"],"versions":{"yinduo":"<0.11.0"}},
         {"id":"d","title":"不弹","body":"x","popup":false},
         {"id":"e","title":"旧格式 versions 是字符串","body":"x","versions":"<0.11.0"}
        ]}
        """.data(using: .utf8)!
        let all = YinDuoNotices.parse(json)
        check(all.count == 4, "解析 4 条（旧格式那条跳过不拖垮整份）实际 \(all.count)")
        func ids(_ v: String) -> String { all.filter { YinDuoNotices.applies($0, app: "yinduo", version: v) }.map(\.id).joined() }
        check(ids("0.10.0") == "acd", "音多 0.10 看到 a c d，实际 " + ids("0.10.0"))
        check(ids("0.11.0") == "ad", "音多 0.11 不看 c")
        print("notice check passed")
    }
}
