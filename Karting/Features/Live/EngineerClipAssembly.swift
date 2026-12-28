extension EngineerClip {
    struct Fragment: Equatable {
        let key: String
        let pause: Double
    }

    // The preview and the race use the same cuts. Prefer complete groups such as
    // "восемьдесят пять", but fall back to smaller words while the voice is warming up.
    static func fragments(_ text: String, available: (String) -> Bool) -> [Fragment]? {
        var result: [Fragment] = []
        var pause = 0.0
        for sentence in text.split(separator: ".") {
            for clause in sentence.split(separator: ",") {
                var words = clause.split(separator: " ")[...]
                while let word = words.first {
                    if let (key, count) = longestPrefix(words, available: available) {
                        result.append(Fragment(key: key, pause: pause))
                        words = words.dropFirst(count)
                        pause = 0.018
                    } else {
                        // The English voice can speak uncached whole seconds one digit at a time.
                        guard word.allSatisfy(\.isNumber) else { return nil }
                        for digit in word {
                            let key = String(digit)
                            guard available(key) else { return nil }
                            result.append(Fragment(key: key, pause: pause))
                            pause = 0.045
                        }
                        words = words.dropFirst()
                    }
                }
                pause = 0.042
            }
            pause = 0.138
        }
        return result.isEmpty ? nil : result
    }

    private static func longestPrefix(_ words: ArraySlice<Substring>, available: (String) -> Bool) -> (String, Int)? {
        for count in (1...words.count).reversed() {
            let key = words.prefix(count).joined(separator: " ")
            if available(key) { return (key, count) }
            let lower = key.lowercased()
            if lower != key, available(lower) { return (lower, count) }
        }
        return nil
    }

    static func assemble(_ text: String, from clips: [String: Self]) -> Self? {
        guard let parts = fragments(text, available: { clips[$0] != nil }),
              let first = parts.first, let rate = clips[first.key]?.rate else { return nil }
        var result = Self(rate: rate, samples: [])
        for part in parts {
            guard let clip = clips[part.key], clip.rate == rate, !clip.samples.isEmpty else { return nil }
            result.samples.append(contentsOf: repeatElement(0, count: Int(rate * part.pause)))
            result.samples += clip.samples
        }
        return result
    }
}
