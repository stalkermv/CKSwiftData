import os

/// A process-local cache of type-level declarations, keyed by metatype.
///
/// Only macro-generated models opt in. Their identity and schema declarations
/// are deterministic, so record snapshots need not repeat identifier validation
/// and metadata parsing.
struct CloudModelTypeCache<Value: Sendable>: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Value]())

    func value(for modelType: ObjectIdentifier, build: () throws -> Value) rethrows -> Value {
        if let cached = values.withLock({ $0[modelType] }) {
            return cached
        }
        // Build outside the lock; concurrent first callers may do duplicate
        // pure work, while the commit below still publishes one canonical value.
        let built = try build()
        return values.withLock { cache in
            if let cached = cache[modelType] {
                return cached
            }
            cache[modelType] = built
            return built
        }
    }
}
