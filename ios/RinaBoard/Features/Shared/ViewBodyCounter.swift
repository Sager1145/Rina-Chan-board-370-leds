import Foundation

#if DEBUG
/// Debug-only count of `body` evaluations per view type, for tests that
/// measure how much of the tree a state change re-evaluates. Off unless a
/// test turns it on, so a hit costs one branch.
enum ViewBodyCounter {
    nonisolated(unsafe) static var isEnabled = false
    nonisolated(unsafe) private static var counts: [ObjectIdentifier: (name: String, count: Int)] = [:]

    @inline(__always)
    static func hit<T>(_ type: T.Type) {
        guard isEnabled else { return }
        let key = ObjectIdentifier(type)
        if let entry = counts[key] {
            counts[key] = (entry.name, entry.count + 1)
        } else {
            counts[key] = (String(describing: type), 1)
        }
    }

    static func reset() { counts.removeAll() }

    /// Every type hit since `reset()`, most hits first.
    static var snapshot: [(name: String, count: Int)] {
        counts.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    static var total: Int { counts.values.reduce(0) { $0 + $1.count } }

    static func count(_ name: String) -> Int {
        counts.values.filter { $0.name == name || $0.name.hasPrefix(name + "<") }.reduce(0) { $0 + $1.count }
    }
}
#endif
