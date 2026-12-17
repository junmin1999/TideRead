import Foundation

// The field, Return key and recommendation rows all perform the same action.
enum SubscriptionInput: Equatable {
    case empty
    case invalid
    case open(UUID, String)
    case add(URL)

    init(_ raw: String, feeds: [Feed]) {
        let text = raw.trimmed
        guard !text.isEmpty else { self = .empty; return }
        guard !text.contains(where: \.isNewline), let address = try? Address.fromInput(text) else {
            self = .invalid
            return
        }
        let key = Address.key(address)
        if let feed = feeds.first(where: { $0.url.map(Address.key) == key }) {
            self = .open(feed.id, feed.title)
        } else { self = .add(address) }
    }

    var button: String {
        if case .open = self { return "打开" }
        return "订阅"
    }
}
