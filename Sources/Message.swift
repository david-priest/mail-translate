import Foundation

struct MailMessage: Equatable {
    let id: Int
    let subject: String
    let body: String

    init(id: Int, subject: String, body: String) {
        self.id = id
        self.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        self.body = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{fffc}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var containsKanaOrKanji: Bool { subject.containsKanaOrKanji || body.containsKanaOrKanji }

    static func sample(_ index: Int = 1) -> Self {
        if index == 2 {
            return Self(id: -2, subject: "会議の日程変更のお知らせ",
                        body: "明日の会議は午後三時から始まります。\n\n資料を持参してください。")
        }
        return Self(id: -1, subject: "Fwd: ご注文の商品を発送しました",
                    body: "ご注文ありがとうございます。商品は本日発送されました。\n\nお荷物は明日の午後に到着する予定です。ご不明な点があれば、担当窓口までお問い合わせください。")
    }
}

extension String {
    var containsKanaOrKanji: Bool {
        unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3041...0x309f, 0x30a1...0x30ff, 0x31f0...0x31ff, 0xff66...0xff9f, 0x1b000...0x1b16f:
                return true
            default:
                return scalar.properties.isIdeographic
            }
        }
    }
}

struct TranslationPart {
    let text: String
    let separator: String

    static func split(_ text: String, limit: Int = 1500) -> [Self] {
        var parts: [Self] = []
        var start = text.startIndex
        while let limitIndex = text.index(start, offsetBy: limit, limitedBy: text.endIndex),
              limitIndex < text.endIndex {
            let midpoint = text.index(start, offsetBy: limit / 2)
            let tail = text[midpoint..<limitIndex]
            let boundary = tail.range(of: "\n", options: .backwards)?.lowerBound
                ?? tail.lastIndex(where: { "。！？!?".contains($0) }).map { text.index(after: $0) }
                ?? tail.lastIndex(where: \.isWhitespace)
                ?? limitIndex
            let next = text[boundary...].firstIndex(where: { !$0.isWhitespace }) ?? text.endIndex
            let piece = Self(text: String(text[start..<boundary]), separator: String(text[boundary..<next]))
            parts.append(piece)
            start = next
        }
        if start < text.endIndex {
            parts.append(Self(text: String(text[start...]), separator: ""))
        }
        return parts
    }
}
