import Foundation
import os

/// Minimal thread-safe value box backed by Apple's `OSAllocatedUnfairLock` (iOS 16+ / macOS 13+).
///
/// Centralizes lock-protected cross-queue state into one audited `@unchecked Sendable` primitive
/// so hardware/audio/preview controllers never scatter unchecked mutable fields.
public final class LockedState<Value>: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var storage: Value

    public init(_ initialValue: Value) {
        self.storage = initialValue
    }

    /// Executes `body` with exclusive mutable access to the protected value.
    @discardableResult
    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&storage)
    }

    /// Executes `body` with synchronized read-only access to the protected value.
    public func read<R>(_ body: (Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(storage)
    }
}

public extension LockedState where Value: Sendable {
    /// Synchronized convenience getter/setter for `Sendable` values.
    var value: Value {
        get { read { $0 } }
        set { withLock { $0 = newValue } }
    }
}
