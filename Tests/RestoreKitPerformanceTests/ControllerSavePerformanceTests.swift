// XCTMetric, measure(metrics:) and Task(name:) exist only in Apple's XCTest
// and newer toolchains; the numbers only mean something on Apple hardware.
#if canImport(Darwin)
import Foundation
import RestoreKit
import XCTest

/// A saving target: slots around full histories.
@MainActor
private final class SlotsEditor: Restorable {
    let slots = StateSlots(initial: BenchmarkState.make(0), count: 4, capacity: .fixed(50))

    func snapshotForPersistence() -> PersistedSlots<BenchmarkState> { slots.persistedSlots() }
    func restore(from saved: consuming PersistedSlots<BenchmarkState>) { slots.restore(from: saved) }
}

/// Saving through `RestorableController`: snapshot, change stamps per slot,
/// merging with the file, and the atomic write.
final class ControllerSavePerformanceTests: XCTestCase {
    private let metrics: [any XCTMetric] = [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()]

    /// Ten saves of four live slots with 50 states each (20 blocks per state),
    /// one slot changed before every save.
    @MainActor
    func testControllerSave() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitPerformance-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let editor = SlotsEditor()
        let states = BenchmarkState.pool(200, blocks: 20)
        for slot in 0..<4 {
            for state in states[(slot * 50)..<((slot + 1) * 50)] {
                editor.slots.machine(at: slot).apply(state)
            }
        }
        let controller = RestorableController(target: editor, fileURL: directory.appendingPathComponent("slots.json"))
        let restored = expectation(description: "restore")
        Task(name: "Controller restore", priority: .userInitiated) { @MainActor in
            await controller.restoreIfAvailable()
            restored.fulfill()
        }
        wait(for: [restored], timeout: 60)

        measure(metrics: metrics) {
            let done = expectation(description: "saves")
            Task(name: "Controller saves", priority: .userInitiated) { @MainActor in
                defer { done.fulfill() }
                for round in 0..<10 {
                    editor.slots.machine(at: round % 4).apply(states[round])
                    await controller.save()
                    XCTAssertNil(controller.lastError)
                }
            }
            wait(for: [done], timeout: 60)
        }
    }
}
#endif
