import Foundation

/// The user's own account order: a list of keys, earliest first. Keys are
/// account ids, or `provider:<id>` for rows that stand for a whole provider.
public enum AccountOrder {
    public static func providerKey(_ providerID: String) -> String { "provider:\(providerID)" }
    /// A local profile's row; its accounts' ids are hashed, so the app maps them.
    public static func profileKey(_ profileID: String) -> String { "profile:\(profileID)" }

    /// Stable sort: items the order names come first, in its order (by their
    /// first key it knows); the rest follow in their existing relative order,
    /// so a new account lands at the end.
    public static func apply<T>(_ order: [String], to items: [T], keys: (T) -> [String]) -> [T] {
        guard !order.isEmpty else { return items }
        var rank: [String: Int] = [:]
        for (index, key) in order.enumerated() where rank[key] == nil { rank[key] = index }
        let ranked = items.enumerated().map { offset, item in
            (offset: offset, rank: keys(item).lazy.compactMap { rank[$0] }.first, item: item)
        }
        return ranked.sorted { a, b in
            switch (a.rank, b.rank) {
            case let (x?, y?) where x != y: x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.item)
    }

    /// `keys` after moving the rows at `offsets` to before `destination`, as
    /// a list's drag-to-reorder reports it (destination counts the moved rows).
    public static func moving(_ keys: [String], fromOffsets offsets: IndexSet, toOffset destination: Int) -> [String] {
        let valid = offsets.filter { keys.indices.contains($0) }
        let moved = valid.map { keys[$0] }
        var remaining = keys.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let insertAt = min(destination - valid.filter { $0 < destination }.count, remaining.count)
        remaining.insert(contentsOf: moved, at: max(insertAt, 0))
        return remaining
    }

    /// The order to save after a reorder: every shown key in its new place,
    /// then saved keys not shown right now (an account that is briefly
    /// missing keeps its slot relative to other missing ones).
    public static func merged(shown: [String], previous: [String]) -> [String] {
        var seen: Set<String> = []
        let shownUnique = shown.filter { seen.insert($0).inserted }
        return shownUnique + previous.filter { seen.insert($0).inserted }
    }
}
