// 关于页分组：官网 about.json 按 App 过滤、坏内容不覆盖、内置那份不带抖音号。
// 跑法：见 scripts/test-about.sh
import Foundation

func check(_ ok: Bool, _ name: String) { if !ok { print("FAIL " + name); exit(1) } }

@main struct AboutCheck {
    static func main() {
        let b = YinDuoAboutContent.builtin.groups(for: "yinduo")
        check(b.map(\.id) == ["family"] && b[0].items.count == 5, "内置只有其他 App")
        let json = """
        {"schema":1,"sections":[
         {"id":"a","only":["guoduo"],"items":[{"id":"l","kind":"link","title":"t","url":"https://a.b"}]},
         {"id":"b","title":"新分组","extra":1,"items":[
          {"id":"yinduo","kind":"app","title":"自己","url":"https://a.b"},
          {"id":"m","kind":"link","title":"藏","url":"https://a.b","hide":["yinduo"]},
          {"id":"n","kind":"link","title":"明文","url":"http://a.b"},
          {"id":"o","kind":"banner","title":"不认识","url":"https://a.b"},
          {"id":"p","kind":"app","title":"新 App","icon":"x.png","url":"https://a.b"}]}]}
        """
        let c = YinDuoAboutContent.parse(Data(json.utf8))
        check(c?.groups(for: "yinduo").map(\.id) == ["b"], "only 过滤")
        check(c?.groups(for: "yinduo").first?.items.map(\.id) == ["p"], "自己 / hide / 明文 / 不认识的都不显示")
        check(YinDuoAboutContent.iconURL("x.png")?.absoluteString == "https://oneduo.app/about/x.png", "图标地址")
        check(YinDuoAboutContent.parse(Data("<html>".utf8)) == nil, "坏内容")
        check(YinDuoAboutContent.parse(Data(#"{"sections":[]}"#.utf8)) == nil, "删空了不覆盖")
        print("about passed")
    }
}
