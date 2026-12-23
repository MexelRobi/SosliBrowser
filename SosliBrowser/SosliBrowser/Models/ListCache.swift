import Foundation

/// One-entry memo for a derived list.
///
/// The browser re-derives its filtered/sorted rows on every `body` evaluation,
/// which SwiftUI performs far more often than the underlying data changes.
/// Sorting a 5000-entry folder is O(n log n) with string comparisons, so doing
/// it per render is visible as scroll jank.
///
/// Deliberately not `@State`: writing observable state while computing `body`
/// schedules another update from inside a render. This box holds no view
/// state — if the key changes the value is simply recomputed.
final class ListCache {
    private var key: String?
    private var value: [SosliFileItem] = []
    private let lock = NSLock()

    func get(_ candidate: String) -> [SosliFileItem]? {
        lock.lock(); defer { lock.unlock() }
        return key == candidate ? value : nil
    }

    func set(_ newKey: String, _ items: [SosliFileItem]) {
        lock.lock(); defer { lock.unlock() }
        key = newKey
        value = items
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        key = nil
        value = []
    }
}
