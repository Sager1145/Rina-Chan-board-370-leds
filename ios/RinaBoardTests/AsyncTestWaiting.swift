import Foundation
import XCTest

/// Waits until `condition` holds, polling against a wall-clock deadline, and
/// fails the test if it never does.
///
/// `await Task.yield()` only offers the current task's turn back to the
/// scheduler once; it is *not* a guarantee that some other consumer task ran,
/// and it advances no wall-clock time at all. Tests that emit an event, yield,
/// and then assert on the published result are therefore flaky whenever the
/// machine is loaded (this Mac routinely runs several simulators and builds at
/// once, which starves main-actor work). Wait on the condition the assertion
/// actually depends on instead of on scheduling.
///
/// This only applies to *positive* waits — "X must become true". A yield used
/// before a negative assertion ("this late reply must be ignored") is a settle
/// window, not a wait, and cannot be replaced by polling.
@MainActor
func waitUntilTrue(
    _ message: String = "Condition never became true",
    timeout: TimeInterval = 3,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try? await Task.sleep(for: .milliseconds(1))
    }
    XCTAssertTrue(condition(), message, file: file, line: line)
}

/// A fresh persistent domain per fixture, removed after each test even when
/// an assertion fails. Never falls back to the app's shared preferences.
extension XCTestCase {
    func makeIsolatedDefaults(prefix: String = "RinaBoardTests") -> UserDefaults {
        let suite = "\(prefix).\(UUID().uuidString)"
        guard let defaults = CountingUserDefaults(suiteName: suite) else {
            preconditionFailure("Could not create isolated defaults suite \(suite)")
        }
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}

/// Defaults that record every write: the key and whether it ran on the main
/// thread, so a test can say which saves an action caused and where.
final class CountingUserDefaults: UserDefaults, @unchecked Sendable {
    struct Write: Equatable {
        let key: String
        let onMain: Bool
    }

    private let lock = NSLock()
    private var recorded: [Write] = []

    /// Every write since the suite was made, oldest first.
    var writes: [Write] { lock.withLock { recorded } }

    private func record(_ key: String) {
        let write = Write(key: key, onMain: Thread.isMainThread)
        lock.withLock { recorded.append(write) }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        record(defaultName)
        super.set(value, forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        record(defaultName)
        super.removeObject(forKey: defaultName)
    }
}
