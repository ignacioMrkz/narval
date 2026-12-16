import Foundation

public enum Pinyin {
    private static let neutral = Set("吗吧呢的了着过啊呀嘛们子地得么")
    private static let fixed = ["这个": "zhège", "那个": "nàge", "哪个": "nǎge", "名字": "míngzi", "谢谢": "xièxie", "不": "bù"]

    /// "我想去银行" -> "Wǒ xiǎng qù yínháng". Por palabras y no letra a letra, para acertar con los caracteres de varias lecturas.
    public static func of(_ text: String) -> String {
        let s = text as NSString
        guard let t = CFStringTokenizerCreate(nil, s as CFString, CFRange(location: 0, length: s.length), kCFStringTokenizerUnitWordBoundary, Locale(identifier: "zh-Hans") as CFLocale) else { return "" }
        let closing = ["，": ",", "。": ".", "？": "?", "！": "!", "、": ",", "；": ";", "：": ":", "｡": "."]
        var out = ""
        while !CFStringTokenizerAdvanceToNextToken(t).isEmpty {
            let r = CFStringTokenizerGetCurrentTokenRange(t), w = s.substring(with: NSRange(location: r.location, length: r.length)).trimmingCharacters(in: .whitespacesAndNewlines)
            if w.isEmpty { continue }
            if let p = closing[w] ?? (w.count == 1 && ",.?!;:".contains(w) ? w : nil) { out += p; continue }
            let p = word(w, CFStringTokenizerCopyCurrentTokenAttribute(t, kCFStringTokenizerAttributeLatinTranscription) as? String)
            // 不 pasa a "bú" solo delante de un cuarto tono.
            let tone = p.decomposedStringWithCanonicalMapping.unicodeScalars.first { [0x300, 0x301, 0x304, 0x30C].contains($0.value) }
            if tone?.value == 0x300, out == "bù" || out.hasSuffix(" bù") { out = out.dropLast(2) + "bú" }
            out += (out.isEmpty ? "" : " ") + p
        }
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    private static func word(_ w: String, _ latin: String?) -> String {
        guard w.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }) else { return w }
        if let f = fixed[w] { return f }
        var p = latin ?? ""
        // A veces deja sin tono una palabra de una sola silaba: "qian" por "qián".
        if p.isEmpty || w.count == 1 && !neutral.contains(w) && p == p.folding(options: .diacriticInsensitive, locale: nil) {
            p = w.applyingTransform(.mandarinToLatin, reverse: false) ?? p
        }
        return p.decomposedStringWithCanonicalMapping.replacingOccurrences(of: "v", with: "u\u{308}", options: .literal).precomposedStringWithCanonicalMapping  // nv̌ -> nǚ
    }
}
