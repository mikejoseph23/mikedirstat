import Darwin

/// A fixed-capacity column in one large anonymous virtual reservation (P1-01).
///
/// The whole capacity is reserved up front with `mmap`; pages are committed by the kernel on
/// first touch, so appending never reallocates, never copies and the base address never moves.
/// Untouched capacity costs address space only. The owner must call `release()` exactly once.
struct MappedColumn<T> {
    let base: UnsafeMutablePointer<T>
    let capacity: Int
    let reservedBytes: Int

    init(capacity: Int) {
        precondition(capacity > 0)
        let page = Int(getpagesize())
        let bytes = (capacity * MemoryLayout<T>.stride + page - 1) / page * page
        guard let raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED else {
            fatalError("FileTree: cannot reserve \(bytes) bytes of address space (errno \(errno))")
        }
        base = raw.bindMemory(to: T.self, capacity: capacity)
        self.capacity = capacity
        reservedBytes = bytes
    }

    func release() {
        munmap(UnsafeMutableRawPointer(base), reservedBytes)
    }
}

/// Read-only view of the first `count` elements of a store column.
///
/// Views are cheap value types over the column's stable base pointer. They are only valid
/// while the owning `FileTree` is alive, and must not be read concurrently with a mutation
/// (the store's ownership rules and `MutationGate` guarantee that).
public struct ColumnView<Element>: RandomAccessCollection, @unchecked Sendable {
    @usableFromInline let base: UnsafeMutablePointer<Element>
    public let count: Int

    @inlinable init(_ base: UnsafeMutablePointer<Element>, _ count: Int) {
        self.base = base
        self.count = count
    }

    @inlinable public var startIndex: Int { 0 }
    @inlinable public var endIndex: Int { count }

    @inlinable public subscript(i: Int) -> Element {
        precondition(i >= 0 && i < count, "node index out of range")
        return base[i]
    }

    @inlinable public func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<Element>) throws -> R) rethrows -> R {
        try body(UnsafeBufferPointer(start: base, count: count))
    }
}
