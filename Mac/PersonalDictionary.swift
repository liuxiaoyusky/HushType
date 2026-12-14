import Foundation

struct PersonalDictionary: Codable, Equatable {
    struct Entry: Codable, Identifiable, Equatable {
        let preferred: String
        let heard: String
        var id: String { (heard.isEmpty ? preferred : heard).lowercased() }
    }

    enum Issue: LocalizedError {
        case invalid, needsAlias, duplicate
        var errorDescription: String? {
            switch self {
            case .invalid: return "请输入单行词语，匹配内容不能只有数字或符号。"
            case .needsAlias: return "请在「常听成」填入要改正的错词。"
            case .duplicate: return "已有相同的匹配写法，请编辑原词条。"
            }
        }
    }

    private(set) var entries: [Entry] = []

    mutating func set(_ preferred: String, heard: String = "", replacing id: String? = nil) throws {
        let item = Entry(preferred: preferred.trimmingCharacters(in: .whitespacesAndNewlines),
                         heard: heard.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !item.preferred.isEmpty, item.id.rangeOfCharacter(from: .letters) != nil,
              (item.heard + item.preferred).rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { throw Issue.invalid }
        if item.id == item.preferred && item.preferred.uppercased() == item.preferred {
            throw Issue.needsAlias
        }
        guard !entries.contains(where: { $0.id != id && $0.id == item.id }) else { throw Issue.duplicate }
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index] = item }
        else { entries.insert(item, at: 0) }
    }

    mutating func remove(id: String) {
        entries.removeAll { $0.id == id }
    }

    func applying(to text: String) -> String {
        guard !entries.isEmpty, !text.isEmpty else { return text }
        let targets = Dictionary(entries.map { ($0.id, $0.preferred) }, uniquingKeysWith: { a, _ in a })
        let alternatives = targets.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        // Consume links, email addresses and inline code without capturing a term.
        let protected = #"(?:https?://|www\.)[^\s，。！？；]+|[\w.+%'-]+@[\w.-]+\.[a-z]{2,}"#
                      + #"|(?:[\w-]+\.)+[a-z]{2,}(?:/[^\s，。！？；]*)?|\x60[^\x60]*\x60"#
        let pattern = protected + #"|(?<![a-z0-9_])("# + alternatives + #")(?![a-z0-9_])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        var output = ""
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text),
                  let word = targets[text[range].lowercased()] else { continue }
            output += text[cursor..<range.lowerBound]
            if needsSpace(output.last, word.first) { output += " " }
            output += word
            cursor = range.upperBound
            if needsSpace(word.last, text[cursor...].first) { output += " " }
        }
        return output + text[cursor...]
    }

    private func needsSpace(_ a: Character?, _ b: Character?) -> Bool {
        guard let a, let b else { return false }
        func han(_ c: Character) -> Bool { ("\u{3400}"..."\u{9fff}").contains(c) }
        return (han(a) && b.isASCII && b.isLetter) || (han(b) && a.isASCII && a.isLetter)
    }
}

extension HistoryArchive {
    func dictionary() throws -> PersonalDictionary {
        guard let data = try dictionaryData() else { return PersonalDictionary() }
        return try JSONDecoder().decode(PersonalDictionary.self, from: data)
    }

    func saveDictionary(_ words: PersonalDictionary) throws {
        try writeDictionaryData(JSONEncoder().encode(words))
    }

    func applyingDictionary(to text: String) -> String {
        (try? dictionary().applying(to: text)) ?? text
    }
}
