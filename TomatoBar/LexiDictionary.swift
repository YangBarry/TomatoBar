import CDictionary
import Foundation
import SwiftUI

// MARK: - Language Helpers

enum TBLexiLangUtil {
    /// True if the string contains any CJK ideographs.
    static func isChinese(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where isCJK(scalar.value) {
            return true
        }
        return false
    }

    static func isCJK(_ v: UInt32) -> Bool {
        (0x4E00...0x9FFF).contains(v)       // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v) // Extension A
            || (0xF900...0xFAFF).contains(v) // Compatibility Ideographs
    }

    /// Looks at a dictionary entry's leading headword and reports whether it is
    /// Chinese (true) or English (false). Returns nil if neither is found.
    /// Used to detect pinyin false-matches (English query -> Chinese headword).
    static func headwordIsChinese(_ definition: String) -> Bool? {
        for scalar in definition.unicodeScalars {
            let v = scalar.value
            if isCJK(v) { return true }
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) { return false }
        }
        return nil
    }

    /// Human-readable direction badge in English UI chrome.
    static func directionLabel(for text: String) -> String {
        isChinese(text) ? "ZH → EN" : "EN → ZH"
    }
}

// MARK: - Dictionary Service

enum TBDictionaryService {
    /// Whether the built-in Simplified Chinese – English bilingual dictionary is present.
    static var bilingualAvailable: Bool {
        cdict_bilingual_available()
    }

    /// Returns the raw dictionary definition of `term`, or nil if not found.
    static func lookup(_ term: String) -> String? {
        guard let ptr = cdict_lookup(term) else { return nil }
        defer { free(ptr) }
        let text = String(cString: ptr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // Guard against pinyin false-matches: an English query like "run" matches
        // the Chinese headword 闰 (pinyin "rùn"). Require the entry's headword to be
        // in the same script as the query.
        if let headwordIsZh = TBLexiLangUtil.headwordIsChinese(text),
           headwordIsZh != TBLexiLangUtil.isChinese(term) {
            return nil
        }
        return text
    }
}

// MARK: - Pinyin Detection & Stripping

/// Toned pinyin vowels (plus `ü` and script-`ɡ`). None of these occur in English
/// or IPA, so a token containing one is unambiguously pinyin.
private let tbPinyinSignal: Set<Character> = [
    "ā", "á", "ǎ", "à", "ē", "é", "ě", "è", "ī", "í", "ǐ", "ì",
    "ō", "ó", "ǒ", "ò", "ū", "ú", "ǔ", "ù", "ǖ", "ǘ", "ǚ", "ǜ",
    "ü", "Ü", "ń", "ň", "ǹ", "ḿ", "ɡ"
]

/// Neutral-tone particles that trail a pinyin word (`财政的 cáizhèng de`).
/// Removed only when they immediately follow a stripped pinyin word.
private let tbPinyinParticles: Set<String> = [
    "de", "le", "zhe", "guo", "men", "zi", "ne", "ma", "ba", "r"
]

private func tbIsPinyinChar(_ c: Character) -> Bool {
    if c.isASCII && c.isLetter { return true }
    if tbPinyinSignal.contains(c) { return true }
    return "'’·…/".contains(c)
}

private extension NSRegularExpression {
    func replacing(in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}

private let tbRegexMultiSpace = try! NSRegularExpression(pattern: " +")
private let tbRegexSpaceBeforeClose = try! NSRegularExpression(pattern: " +([,;:)）】」])")
private let tbRegexSpaceBeforeTriangle = try! NSRegularExpression(pattern: " *▸")
private let tbRegexCJKToLatin = try! NSRegularExpression(pattern: "([\\x{3400}-\\x{9fff}])([A-Za-z])")
private let tbRegexLatinToCJK = try! NSRegularExpression(pattern: "([A-Za-z])([\\x{3400}-\\x{9fff}])")
private let tbRegexSectionBreak = try! NSRegularExpression(pattern: " ([A-H])\\. (?=[a-z«‹])")

/// Removes pinyin romanisation from a dictionary body string.
func tbStripPinyin(_ input: String) -> String {
    let chars = Array(input)
    let n = chars.count

    struct Word {
        let start: Int
        let end: Int
        let hasSignal: Bool
        let text: String
    }

    var words: [Word] = []
    var i = 0
    while i < n {
        guard tbIsPinyinChar(chars[i]) else {
            i += 1
            continue
        }
        var j = i
        var signal = false
        while j < n && tbIsPinyinChar(chars[j]) {
            if tbPinyinSignal.contains(chars[j]) { signal = true }
            j += 1
        }
        words.append(Word(start: i, end: j, hasSignal: signal, text: String(chars[i..<j])))
        i = j
    }

    var remove = words.map(\.hasSignal)
    for k in words.indices where !remove[k] {
        guard k > 0, remove[k - 1], tbPinyinParticles.contains(words[k].text.lowercased()) else {
            continue
        }
        if chars[words[k - 1].end ..< words[k].start].allSatisfy({ $0 == " " }) {
            remove[k] = true
        }
    }

    var drop = Array(repeating: false, count: n)
    for k in words.indices where remove[k] {
        for idx in words[k].start ..< words[k].end {
            drop[idx] = true
        }
    }

    var out = ""
    out.reserveCapacity(n)
    for idx in 0 ..< n where !drop[idx] {
        out.append(chars[idx])
    }

    out = tbRegexMultiSpace.replacing(in: out, with: " ")
    out = tbRegexSpaceBeforeClose.replacing(in: out, with: "$1")
    out = tbRegexSpaceBeforeTriangle.replacing(in: out, with: "▸")
    return out.trimmingCharacters(in: .whitespaces)
}

// MARK: - Character Classes & Entry Formatting

private let tbCircledNumbers = "①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳"
private let tbOpenBrackets = "（(«‹[【「｢"
private let tbCloseBrackets = "）)»›]】」｣"

private func tbIsCJKIdeograph(_ c: Character) -> Bool {
    guard let v = c.unicodeScalars.first?.value, c.unicodeScalars.count == 1 else { return false }
    return (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
}

struct TBDictEntryLine: Identifiable {
    let id = UUID()
    let rawText: String
    let attributed: AttributedString
    let indent: CGFloat
    let topGap: CGFloat
}

struct TBDictEntry {
    let headword: String
    let pronunciation: String?
    let lines: [TBDictEntryLine]

    static func parse(raw: String, queryIsChinese: Bool) -> TBDictEntry {
        let answerIsChinese = !queryIsChinese
        var headword = ""
        var pronunciation: String?
        var body = ""

        if queryIsChinese {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex,
                  tbIsCJKIdeograph(trimmed[idx]) || "（）()·　 ".contains(trimmed[idx]) {
                idx = trimmed.index(after: idx)
            }
            headword = String(trimmed[..<idx]).trimmingCharacters(in: .whitespaces)
            body = String(trimmed[idx...])
        } else if let range = raw.range(of: " | ") {
            let parts = raw.components(separatedBy: " | ")
            headword = parts[0].trimmingCharacters(in: .whitespaces)
            if parts.count >= 3 {
                pronunciation = parts[1].trimmingCharacters(in: .whitespaces)
                body = parts[2...].joined(separator: " | ")
            } else {
                body = String(raw[range.upperBound...])
            }
        } else {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let sp = trimmed.firstIndex(of: " ") {
                headword = String(trimmed[..<sp])
                body = String(trimmed[trimmed.index(after: sp)...])
            } else {
                headword = trimmed
            }
        }

        body = tbStripPinyin(body)
        body = insertBreaks(body)

        let lines = body
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { TBDictEntryLine(rawLine: $0.element, isFirst: $0.offset == 0, answerIsChinese: answerIsChinese) }

        return TBDictEntry(headword: headword, pronunciation: pronunciation, lines: lines)
    }

    private static func insertBreaks(_ input: String) -> String {
        var s = input

        // Separate jammed CJK/Latin boundaries produced by flattening.
        s = tbRegexCJKToLatin.replacing(in: s, with: "$1 $2")
        s = tbRegexLatinToCJK.replacing(in: s, with: "$1 $2")

        s = s.replacingOccurrences(of: "PHRASAL VERBS", with: "\nPHRASAL VERBS\n")
        s = tbRegexSectionBreak.replacing(in: s, with: "\n$1. ")
        for marker in tbCircledNumbers {
            s = s.replacingOccurrences(of: String(marker), with: "\n" + String(marker))
        }
        s = s.replacingOccurrences(of: "▸", with: "\n▸")
        s = s.replacingOccurrences(of: "→", with: "\n→")
        return s
    }
}

private enum TBEntryRunClass {
    case answer, source, bracket, neutral
}

private extension TBDictEntryLine {
    init(rawLine: String, isFirst: Bool, answerIsChinese: Bool) {
        let chars = Array(rawLine)
        let first = chars.first
        let isSection = chars.count >= 2 && first.map { ("A"..."H").contains($0) } == true && chars[1] == "."
        let isPhrasalHeading = rawLine.hasPrefix("PHRASAL VERBS")

        var indent: CGFloat = 0
        var gap: CGFloat = isFirst ? 8 : 6
        if let f = first {
            if f == "▸" || f == "→" {
                indent = 15
                gap = 2
            } else if isPhrasalHeading {
                gap = 14
            } else if isSection {
                gap = 12
            } else if tbCircledNumbers.contains(f) {
                gap = 7
            }
        }

        self.init(
            rawText: rawLine,
            attributed: TBDictEntryLine.style(
                chars: chars,
                isSection: isSection,
                isPhrasalHeading: isPhrasalHeading,
                answerIsChinese: answerIsChinese
            ),
            indent: indent,
            topGap: gap
        )
    }

    static func style(
        chars: [Character],
        isSection: Bool,
        isPhrasalHeading: Bool,
        answerIsChinese: Bool
    ) -> AttributedString {
        if isPhrasalHeading {
            var a = AttributedString("PHRASAL VERBS")
            a.font = .system(size: 10, weight: .bold).width(.expanded)
            a.foregroundColor = .secondary
            return a
        }

        var result = AttributedString()

        var i = 0
        var markerLen = 0
        if let f = chars.first {
            if tbCircledNumbers.contains(f) || f == "▸" || f == "→" {
                markerLen = 1
            } else if isSection {
                markerLen = 2
            }
        }
        if markerLen > 0 {
            var m = AttributedString(String(chars[0..<markerLen]))
            m.font = .system(size: 12.5, weight: .semibold)
            m.foregroundColor = .accentColor
            result += m
            i = markerLen
        }

        var depth = 0
        var buffer = ""
        var bufferClass: TBEntryRunClass = .neutral

        func flush() {
            guard !buffer.isEmpty else { return }
            result += render(buffer, bufferClass, answerIsChinese: answerIsChinese)
            buffer = ""
        }

        while i < chars.count {
            let c = chars[i]
            i += 1
            if tbOpenBrackets.contains(c) {
                flush()
                depth += 1
                result += render(String(c), .bracket, answerIsChinese: answerIsChinese)
                continue
            }
            if tbCloseBrackets.contains(c) {
                flush()
                result += render(String(c), .bracket, answerIsChinese: answerIsChinese)
                depth = max(0, depth - 1)
                continue
            }
            let cls: TBEntryRunClass
            if depth > 0 {
                cls = .bracket
            } else if tbIsCJKIdeograph(c) {
                cls = answerIsChinese ? .answer : .source
            } else if c.isLetter {
                cls = answerIsChinese ? .source : .answer
            } else {
                cls = .neutral
            }
            if cls != bufferClass {
                flush()
                bufferClass = cls
            }
            buffer.append(c)
        }
        flush()
        return result
    }

    private static func render(_ s: String, _ cls: TBEntryRunClass, answerIsChinese: Bool) -> AttributedString {
        var a = AttributedString(s)
        switch cls {
        case .answer:
            a.font = answerIsChinese
                ? .system(size: 15, weight: .medium)
                : .system(size: 13.5, weight: .medium)
            a.foregroundColor = .primary
        case .source:
            a.font = .system(size: 12.5)
            a.foregroundColor = .secondary
        case .bracket:
            a.font = .system(size: 11.5)
            a.foregroundColor = Color.secondary.opacity(0.7)
        case .neutral:
            a.font = .system(size: 12.5)
            a.foregroundColor = .secondary
        }
        return a
    }
}

// MARK: - Formatted Entry View

struct TBDictEntryView: View {
    let entry: TBDictEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.headword)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
            if let pronunciation = entry.pronunciation, !pronunciation.isEmpty {
                Text(pronunciation)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }

            ForEach(entry.lines) { line in
                Text(line.attributed)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, line.indent)
                    .padding(.top, line.topGap)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Persistent Lookup Store

struct TBLexiLookupResult {
    let query: String
    let rawText: String
    let direction: String
    let queryIsChinese: Bool
    let entry: TBDictEntry
}

final class TBLexiStore: ObservableObject {
    @Published var query: String = ""
    @Published var result: TBLexiLookupResult? = nil
    @Published var errorText: String? = nil
    @Published var bilingualAvailable: Bool = true
    @Published var focusRequestToken: Int = 0

    private var checkedAvailability = false

    func ensureAvailabilityChecked() {
        guard !checkedAvailability else { return }
        checkedAvailability = true
        bilingualAvailable = TBDictionaryService.bilingualAvailable
    }

    func lookup() {
        errorText = nil
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            result = nil
            return
        }
        ensureAvailabilityChecked()
        let direction = TBLexiLangUtil.directionLabel(for: term)
        let queryIsChinese = TBLexiLangUtil.isChinese(term)

        if let def = TBDictionaryService.lookup(term) {
            let parsed = TBDictEntry.parse(raw: def, queryIsChinese: queryIsChinese)
            result = TBLexiLookupResult(
                query: term,
                rawText: def,
                direction: direction,
                queryIsChinese: queryIsChinese,
                entry: parsed
            )
            errorText = nil
            return
        }

        result = nil
        errorText = "No entry found for \"\(term)\"."
    }

    func clear() {
        query = ""
        result = nil
        errorText = nil
    }

    func requestFocus() {
        focusRequestToken &+= 1
    }
}
