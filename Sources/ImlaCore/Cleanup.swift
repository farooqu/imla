import Foundation

/// Rule-based cleanup applied to every transcript, with or without the LLM.
public enum TextRules {
    public static func apply(_ text: String, vocabulary: [VocabularyEntry]) -> String {
        var s = text
        // Longest variants first so "em are" wins over a shorter overlapping variant.
        let pairs = vocabulary.flatMap { entry in entry.soundsLike.map { ($0, entry.term) } }
            .filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.0.count > $1.0.count }
        for (heard, term) in pairs {
            let words = heard.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            s = replace(s, #"(?<![\p{L}\p{N}])"# + words.joined(separator: #"[\s-]+"#) + #"(?![\p{L}\p{N}])"#,
                        with: NSRegularExpression.escapedTemplate(for: term))
        }
        // Fillers, with the comma that usually follows them.
        s = replace(s, #"(?<![\p{L}'])(?:u+h+m*|u+m+|e+r+m+|h+m{2,}|m{2,})(?![\p{L}'])[,.]?\s*"#, with: "")
        // Immediately repeated words: "the the", "I, I".
        s = replace(s, #"(?<![\p{L}'])([\p{L}']+)(?:,?\s+\1)+(?![\p{L}'])"#, with: "$1")
        s = replace(s, #"\s+([,.;:!?])"#, with: "$1")
        s = replace(s, #"([,;:])(?=[,.;:!?])"#, with: "")
        s = replace(s, #"[ \t]{2,}"#, with: " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ",;: "))
        if let first = s.first, first.isLowercase { s = first.uppercased() + s.dropFirst() }
        return s
    }

    static func replace(_ s: String, _ pattern: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}

public enum CleanupPrompt {
    /// Strips wrappers the model sometimes adds and rejects outputs that are
    /// clearly not a cleanup of the input, such as an answer to a question.
    public static func accept(_ output: String, input: String) -> String? {
        var s = output.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in ["<dictation>", "</dictation>"] { s = s.replacingOccurrences(of: tag, with: "") }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, let f = s.first, let l = s.last, (f == "\"" && l == "\"") || (f == "“" && l == "”"),
           !input.hasPrefix("\"") {
            s = String(s.dropFirst().dropLast())
        }
        guard !s.isEmpty, s.count <= input.count * 3 / 2 + 40 else { return nil }
        return s
    }
}
