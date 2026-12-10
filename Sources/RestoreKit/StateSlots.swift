/// Parallel versions of one state, each with its own undo/redo history, one of
/// them active — an audio plugin's A/B comparison, a synth's scene slots.
///
/// Edits and undo go to the active slot only (`active`); switching slots
/// changes which state is current without touching any history, and is not
/// itself an undo step.
///
/// ```swift
/// let slots = StateSlots(initial: params, capacity: HistoryCapacity(initial: 50, maximum: 200))
/// slots.active.set(\.cutoff, to: 1_200)   // edits A
/// slots.toggle()                          // now hearing B
/// slots.active.undo()                     // undoes in B only
/// slots.copyActive(to: 0)                 // B → A, undoable in A
/// ```
///
/// Main actor, like `RestorableStateMachine`: this is the UI-side model. An
/// audio render thread must never read it directly; push the active state's
/// parameters to the audio side the way the plugin API wants (parameter tree,
/// atomics).
@MainActor
public final class StateSlots<State: Codable & Sendable> {
    /// One state machine per slot, in slot order (0 = A, 1 = B, …).
    public let machines: [RestorableStateMachine<State>]
    public private(set) var activeIndex: Int

    /// Set by `mirror(into:…)`: re-mirrors the newly active slot.
    private var onActivate: ((RestorableStateMachine<State>, Int) -> Void)?

    /// - Parameter count: number of slots, at least 1; 2 for A/B.
    public init(initial: State, count: Int = 2, capacity: HistoryCapacity) {
        precondition(count > 0, "count must be greater than zero")
        machines = (0..<count).map { _ in RestorableStateMachine(initial: initial, capacity: capacity) }
        activeIndex = 0
    }

    /// The slot being edited and heard.
    public var active: RestorableStateMachine<State> { machines[activeIndex] }

    /// Makes slot `index` active.
    public func activate(_ index: Int) {
        precondition(machines.indices.contains(index), "slot \(index) does not exist")
        guard index != activeIndex else { return }
        active.stopMirroring()
        activeIndex = index
        onActivate?(active, index)
    }

    /// Switches to the next slot, wrapping around: A ↔ B with two slots.
    public func toggle() {
        activate((activeIndex + 1) % machines.count)
    }

    /// Applies the active slot's state to slot `index` as a new step there, so
    /// undo in that slot takes the copy back. No-op for the active slot itself.
    public func copyActive(to index: Int) {
        precondition(machines.indices.contains(index), "slot \(index) does not exist")
        guard index != activeIndex else { return }
        machines[index].apply(active.current)
    }

    /// Keeps `owner`'s properties in step with whichever slot is active — the
    /// same as `RestorableStateMachine.mirror(into:…)`, following `toggle()` and
    /// `activate(_:)`. `activeIndex` mirrors the slot number, e.g. for an A/B
    /// switch.
    public func mirror<Owner: AnyObject>(
        into owner: Owner,
        state: ReferenceWritableKeyPath<Owner, State>,
        canUndo: ReferenceWritableKeyPath<Owner, Bool>? = nil,
        canRedo: ReferenceWritableKeyPath<Owner, Bool>? = nil,
        activeIndex activeIndexPath: ReferenceWritableKeyPath<Owner, Int>? = nil
    ) {
        onActivate = { [weak owner] machine, index in
            guard let owner else { return }
            if let activeIndexPath {
                owner[keyPath: activeIndexPath] = index
            }
            machine.mirror(into: owner, state: state, canUndo: canUndo, canRedo: canRedo)
        }
        onActivate?(active, activeIndex)
    }

    /// Every slot's history plus which one is active — for a plugin's
    /// saved state (`fullState`, a preset chunk) or a file.
    public func persistedSlots() -> PersistedSlots<State> {
        PersistedSlots(slots: machines.map { $0.persistedHistory() }, activeIndex: activeIndex)
    }

    /// Restores slots in order. Extra saved slots are ignored, missing ones
    /// keep their state; the active index is clamped to the slots there are.
    public func restore(from saved: PersistedSlots<State>) {
        for (machine, history) in zip(machines, saved.slots) {
            machine.restore(from: history)
        }
        active.stopMirroring()
        activeIndex = min(max(saved.activeIndex, 0), machines.count - 1)
        onActivate?(active, activeIndex)
    }
}

/// What `StateSlots` persists.
public struct PersistedSlots<State: Codable & Sendable>: Codable, Sendable {
    public var slots: [PersistedHistory<State>]
    public var activeIndex: Int

    public init(slots: [PersistedHistory<State>], activeIndex: Int) {
        self.slots = slots
        self.activeIndex = activeIndex
    }
}
