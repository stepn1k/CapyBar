/// Keep a running app's row under the pointer while the panel is open.
/// On the next opening, the normal scan decides which rows to show.
public struct ShownRows: Sendable {
    private var ids: Set<String> = []

    public init() {}

    public mutating func update(from hidden: Set<String>, to next: Set<String>) {
        ids.formUnion(hidden)
        ids.subtract(next)
    }

    public mutating func panelClosed() { ids.removeAll() }
    public func contains(_ id: String) -> Bool { ids.contains(id) }
}
