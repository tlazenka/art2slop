#if canImport(Combine)
import Combine
import Foundation

extension Publisher where Failure == Never {
    /// Subscribes before returning, so initial KVO values and events emitted
    /// before the consuming task starts are retained. Use bufferingNewest(1)
    /// for replaceable state; use the default for events that must not be lost.
    /// Cancel the consuming task to release the upstream subscription.
    public func bufferedValues(
        bufferingPolicy: AsyncStream<Output>.Continuation.BufferingPolicy = .unbounded
    ) -> AsyncStream<Output> {
        AsyncStream(bufferingPolicy: bufferingPolicy) { continuation in
            let subscription = StreamSubscription()
            continuation.onTermination = { _ in subscription.cancel() }
            subscription.install(sink(
                receiveCompletion: { _ in continuation.finish() },
                receiveValue: { continuation.yield($0) }
            ))
        }
    }
}

/// Cancellation can race subscription installation, including a synchronous
/// upstream completion. Never invoke Combine while holding the lock.
private final class StreamSubscription: @unchecked Sendable {
    private let lock = NSLock()
    private var subscription: AnyCancellable?
    private var terminated = false

    func install(_ subscription: AnyCancellable) {
        lock.lock()
        let shouldCancel = terminated
        if !shouldCancel { self.subscription = subscription }
        lock.unlock()
        if shouldCancel { subscription.cancel() }
    }

    func cancel() {
        lock.lock()
        terminated = true
        let subscription = self.subscription
        self.subscription = nil
        lock.unlock()
        subscription?.cancel()
    }

    deinit { cancel() }
}
#endif
