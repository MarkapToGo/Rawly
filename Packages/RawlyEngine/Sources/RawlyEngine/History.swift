/// Undo and redo for one photo. A slider drag counts as one step.
public struct History<Value: Equatable> {
    public struct Step {
        public fileprivate(set) var value: Value
        /// Says what the step was when the values alone do not tell, such as Auto.
        public fileprivate(set) var label: String?
    }

    private var step: Step
    private var past: [Step] = []
    private var future: [Step] = []
    private var dragStart: Step?
    private let limit = 200

    public init(_ value: Value) { step = Step(value: value) }

    public var current: Value { step.value }
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// All steps from the oldest to the newest, including the undone ones.
    public var steps: [Step] { past + [step] + future.reversed() }
    /// Position of the current step in `steps`.
    public var index: Int { past.count }

    /// Changes the value without closing the step. Call `commit()` when the gesture ends.
    public mutating func update(_ value: Value) {
        if dragStart == nil { dragStart = step }
        step = Step(value: value)
    }

    public mutating func commit(label: String? = nil) {
        guard let start = dragStart else { return }
        dragStart = nil
        guard start.value != step.value else { step = start; return }
        step.label = label
        past.append(start)
        if past.count > limit { past.removeFirst() }
        future.removeAll()
    }

    public mutating func set(_ value: Value, label: String? = nil) {
        commit()
        update(value)
        commit(label: label)
    }

    public mutating func undo() {
        commit()
        guard let last = past.popLast() else { return }
        future.append(step)
        step = last
    }

    public mutating func redo() {
        commit()
        guard let next = future.popLast() else { return }
        past.append(step)
        step = next
    }

    /// Goes to any step. Nothing is lost until the next change.
    public mutating func jump(to target: Int) {
        commit()
        guard steps.indices.contains(target) else { return }
        while index > target { undo() }
        while index < target { redo() }
    }
}
