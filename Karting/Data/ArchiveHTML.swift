import Foundation

enum ArchiveHTML {
    static func firstCapture(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first.flatMap { group(1, of: $0, in: text) }
    }

    static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    static func group(_ index: Int, of match: NSTextCheckingResult, in text: String) -> String? {
        guard (0..<match.numberOfRanges).contains(index) else { return nil }
        let range = match.range(at: index)
        return range.location == NSNotFound ? nil : (text as NSString).substring(with: range)
    }

    static func plainText(_ html: String) -> String {
        let text = html.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        return decodedEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func decodedEntities(_ text: String) -> String {
        let namedEntities = ["nbsp": " ", "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"]
        var decoded = text

        for match in matches(#"&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[a-zA-Z]+);"#, in: text).reversed() {
            guard let entity = group(1, of: match, in: text) else { continue }
            let replacement: String?
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                replacement = UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map(String.init)
            } else if entity.hasPrefix("#") {
                replacement = UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map(String.init)
            } else {
                replacement = namedEntities[entity]
            }
            if let replacement, let range = Range(match.range, in: decoded) {
                decoded.replaceSubrange(range, with: replacement)
            }
        }
        return decoded
    }
}

func unbrandedRaceText(_ text: String?) -> String? {
    guard let text, !text.isEmpty else { return nil }
    let brand = #"(?i)\b(?:pit[\s\p{Pd}]*stop|пит[\s\p{Pd}]*стоп)\b"#
    let stripped = text.replacingOccurrences(of: brand, with: " ", options: .regularExpression)
    guard stripped != text else { return text }
    let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·:"))
    let result = stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: separators)
    return result.isEmpty ? nil : result
}
