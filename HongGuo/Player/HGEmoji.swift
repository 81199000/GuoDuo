import UIKit

/// 弹幕里的 [捂脸] 这类表情记号 → 表情图（对照表和图片同安卓版）
/// 记着自己原来是哪个记号，输入框里的图才能还原成文字
final class HGEmojiAttachment: NSTextAttachment { var token = "" }

@MainActor
enum HGEmoji {
    /// 第 n 个（从 1 数）对应图片 comment_emoji_n.webp
    static let names = [
        "微笑", "偷笑", "笑", "什么", "害羞", "爱慕", "飞吻", "奸笑", "尬笑", "思考",
        "撇嘴", "做鬼脸", "酷", "翻白眼", "惊呆", "震惊", "送心", "委屈", "快哭了", "笑哭",
        "哭", "大笑", "舔屏", "怒", "捂脸", "吐", "恐惧", "抓狂", "敬礼", "石化",
        "OK", "赞", "爱心", "伤心", "KISS", "懂了", "探究", "重拳出击", "吃瓜", "盯",
        "你细品", "赶稿中", "注意", "饱了", "码住", "学会了", "顶帖", "求爆更", "求关注", "爽",
        "鼓掌", "没看够", "送花",
    ]
    private static let numbers: [String: Int] = Dictionary(names.enumerated().map { ($0.element, $0.offset + 1) }) { a, _ in a }
    private static let token = try? NSRegularExpression(pattern: #"\[([^\[\]\r\n]{1,16})\]"#)
    private static var cache: [Int: UIImage] = [:]

    static func image(named name: String) -> UIImage? {
        guard let n = numbers[name] else { return nil }
        if let i = cache[n] { return i }
        guard let url = Bundle.main.url(forResource: "comment_emoji_\(n)", withExtension: "webp"),
              let i = UIImage(contentsOfFile: url.path) else { return nil }
        cache[n] = i
        return i
    }

    /// attributed 的反过程：图还原成 [捂脸] 记号
    static func plain(_ s: NSAttributedString) -> String {
        var out = ""
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            if let a = v as? HGEmojiAttachment { out += String(repeating: a.token, count: r.length) }
            else if v == nil { out += s.attributedSubstring(from: r).string }
        }
        return out
    }

    /// 把认识的表情记号换成图，图比字略大、跟字居中对齐；不认识的记号照原样留着
    static func attributed(_ text: String, font: UIFont, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let ns = text as NSString
        let hits = token?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        guard !hits.isEmpty else { return NSAttributedString(string: text, attributes: attributes) }
        let out = NSMutableAttributedString()
        let side = ceil(font.pointSize * 1.15)
        var cursor = 0
        for m in hits {
            guard let img = image(named: ns.substring(with: m.range(at: 1))) else { continue }
            out.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), attributes: attributes))
            let a = HGEmojiAttachment()
            a.token = ns.substring(with: m.range)
            a.image = img
            a.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
            let s = NSMutableAttributedString(attachment: a)
            s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
            out.append(s)
            cursor = m.range.location + m.range.length
        }
        out.append(NSAttributedString(string: ns.substring(from: cursor), attributes: attributes))
        return out
    }
}
