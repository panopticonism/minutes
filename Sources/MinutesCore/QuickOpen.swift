import Foundation

/// Finds meetings, folders and chats by a few letters of their name, for ⌘K.
public enum QuickOpen {
    public enum Kind: String, Sendable { case meeting, folder, chat }

    public struct Item: Identifiable, Sendable, Equatable {
        public var kind: Kind
        public var id: String
        public var title: String
        public var detail: String
        /// For sorting: newer first.
        public var date: Date
        /// Extra words that find it, like the meeting's date ("14 Dec") or folder.
        public var keywords: String

        public init(kind: Kind, id: String, title: String, detail: String, date: Date, keywords: String = "") {
            self.kind = kind
            self.id = id
            self.title = title
            self.detail = detail
            self.date = date
            self.keywords = keywords
        }
    }

    /// The items that match, best first: the title starting with the query, then every word of the query
    /// starting a word of the title, then appearing anywhere in the title or keywords. Ties go to the newest.
    /// An empty query gives the newest items.
    public static func results(_ items: [Item], query: String, limit: Int = 30) -> [Item] {
        let q = MeetingStore.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return Array(items.sorted { $0.date > $1.date }.prefix(limit)) }
        let words = q.split(whereSeparator: \.isWhitespace).map(String.init)
        let scored: [(Item, Int)] = items.compactMap { item in
            let title = MeetingStore.fold(item.title)
            let titleWords = title.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let everything = title + " " + MeetingStore.fold(item.keywords)
            if title.hasPrefix(q) { return (item, 0) }
            if words.allSatisfy({ w in titleWords.contains { $0.hasPrefix(w) } }) { return (item, 1) }
            if words.allSatisfy({ everything.contains($0) }) { return (item, 2) }
            return nil
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.date > $1.0.date }.prefix(limit).map(\.0)
    }
}
