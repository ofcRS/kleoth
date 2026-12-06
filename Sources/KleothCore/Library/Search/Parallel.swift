import Foundation

enum Parallel {
    /// `transform` over `items` on every core, the results in order. Small
    /// inputs run on the calling thread.
    static func map<T: Sendable, R: Sendable>(_ items: [T], _ transform: @Sendable (T) -> R) -> [R] {
        guard items.count >= 16 else { return items.map(transform) }
        let results = Slots<R>(count: items.count)
        let stripes = min(items.count, ProcessInfo.processInfo.activeProcessorCount * 2)
        DispatchQueue.concurrentPerform(iterations: stripes) { stripe in
            var index = stripe
            while index < items.count {
                results.set(index, transform(items[index]))
                index += stripes
            }
        }
        return results.values()
    }
}

/// Fixed slots each written by one thread only, read after all writers are done.
private final class Slots<R>: @unchecked Sendable {
    private let buffer: UnsafeMutablePointer<R?>
    private let count: Int

    init(count: Int) {
        self.count = count
        buffer = .allocate(capacity: count)
        buffer.initialize(repeating: nil, count: count)
    }

    deinit {
        buffer.deinitialize(count: count)
        buffer.deallocate()
    }

    func set(_ index: Int, _ value: R) { buffer[index] = value }

    func values() -> [R] { (0..<count).map { buffer[$0]! } }
}
