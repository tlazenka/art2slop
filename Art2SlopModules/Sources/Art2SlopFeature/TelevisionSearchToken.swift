import Foundation

/// Identifiable values consumed by SwiftUI's native token search field on iOS
/// 16+. Keep the value model independent of SwiftUI for deterministic tests.
enum TelevisionSearchToken: Sendable, Identifiable, Hashable {
    case series(String)
    case season(Int)
    case episode(series: String, season: Int, episode: Int)

    var id: String {
        switch self {
        case .series(let name): return "series:\(TelevisionSearchText.normalize(name))"
        case .season(let number): return "season:\(number)"
        case let .episode(name, season, episode):
            return "episode:\(TelevisionSearchText.normalize(name))|\(season)|\(episode)"
        }
    }

    var label: String {
        switch self {
        case .series(let name): return name
        case .season(let number): return "Season \(number)"
        case let .episode(name, season, episode):
            return "\(name) \(String(format: "S%02dE%02d", season, episode))"
        }
    }

    var hasEpisodeConstraint: Bool {
        switch self {
        case .series: return false
        case .season, .episode: return true
        }
    }

    /// Tokens are exact field constraints, combined with AND. Conflicting
    /// tokens produce no matches rather than silently dropping a restriction.
    func matches(_ document: TelevisionSearchDocument) -> Bool {
        switch self {
        case .series(let name):
            let key = TelevisionSearchText.normalize(name)
            return !key.isEmpty && TelevisionSearchText.normalize(document.series) == key
        case .season(let number):
            return number >= 0 && document.season == number
        case let .episode(name, season, episode):
            return season >= 0 && episode >= 0 && document.season == season && document.episode == episode &&
                TelevisionSearchToken.series(name).matches(document)
        }
    }

    // Native token identity and value equality use the same normalized key.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct TelevisionSearchRequest: Hashable, Sendable {
    let query: String
    let local: [TelevisionSearchDocument]
    var tokens: [TelevisionSearchToken] = []
    var historyRevision = 0

    var isSearching: Bool {
        !tokens.isEmpty || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Human-readable text for local search history, not serialized token
    /// authority. A history completion replaces text; it never restores chips.
    /// Avoid repeating the same series/season when an episode token includes it.
    var historyText: String {
        var names: [String: String] = [:]
        var seasons = Set<Int>()
        var codes = Set<String>()
        for token in tokens.sorted(by: { $0.id < $1.id }) {
            switch token {
            case .series(let name):
                names[TelevisionSearchText.normalize(name)] = name
            case .season(let number): seasons.insert(number)
            case let .episode(name, season, episode):
                names[TelevisionSearchText.normalize(name)] = name
                codes.insert(String(format: "S%02dE%02d", season, episode))
            }
        }
        let numbers = codes.isEmpty ? seasons.sorted().map { "season \($0)" } : codes.sorted()
        let parts = names.sorted { $0.key < $1.key }.map(\.value) + numbers + [query]
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
