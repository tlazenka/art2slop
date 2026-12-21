import Foundation

/// Typed search input for queries/search_suggestions.sql. User text never
/// reaches FTS5 or LIKE syntax directly: tokens are letters and digits only,
/// each quoted as an FTS5 string with a prefix star, and LIKE wildcards are
/// escaped with a backslash.
public struct SearchQuery: Equatable, Sendable {
    /// For example `"rain"* "sou"*`; nil when the input has no letters or digits.
    public let ftsExpression: String?
    /// The lowercased input with \, % and _ escaped, followed by %.
    public let likePrefix: String
    /// The word being typed: the input's last word when the input ends in a
    /// letter or digit, folded as the full-text indexes fold their words
    /// (lowercase, without accents); nil when the input ends otherwise.
    public let wordPrefix: String?

    public init(_ input: String) {
        let lowered = input.lowercased()
        var tokens: [String] = []
        var current = ""
        for character in lowered {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        wordPrefix = current.isEmpty ? nil : current.folding(options: .diacriticInsensitive, locale: nil).lowercased()
        if !current.isEmpty { tokens.append(current) }
        ftsExpression = tokens.isEmpty ? nil : tokens.map { "\"\($0)\"*" }.joined(separator: " ")
        var escaped = ""
        for character in lowered.trimmingCharacters(in: .whitespacesAndNewlines) {
            if character == "\\" || character == "%" || character == "_" { escaped.append("\\") }
            escaped.append(character)
        }
        likePrefix = escaped + "%"
    }
}
