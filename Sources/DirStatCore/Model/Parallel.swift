import Dispatch

/// Wraps a non-Sendable value for code that guarantees disjoint access itself.
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
}

/// `DispatchQueue.concurrentPerform` for loops whose iterations write disjoint memory through
/// unsafe pointers. The caller is responsible for the absence of data races.
@inline(__always)
func parallelFor(_ iterations: Int, _ body: (Int) -> Void) {
    withoutActuallyEscaping(body) { escapable in
        let box = UncheckedSendable(value: escapable)
        DispatchQueue.concurrentPerform(iterations: iterations) { box.value($0) }
    }
}
