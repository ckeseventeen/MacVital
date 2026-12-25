import Foundation

/// Tracks active XPC operations and triggers `onIdle` after the helper has
/// been quiet for `timeout` seconds so launchd does not keep a root daemon
/// resident indefinitely.
public final class IdleShutdownMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private let onIdle: @Sendable () -> Void

    private var activeOperations = 0
    private var timer: DispatchSourceTimer?
    private var timerGeneration: UInt64 = 0
    private var fired = false
    private var cancelled = false

    public init(
        timeout: TimeInterval = 30,
        queue: DispatchQueue = DispatchQueue(label: "com.macvital.helper.idle"),
        onIdle: @escaping @Sendable () -> Void
    ) {
        self.timeout = max(0, timeout)
        self.queue = queue
        self.onIdle = onIdle
    }

    deinit {
        lock.lock()
        let activeTimer = timer
        timer = nil
        cancelled = true
        lock.unlock()
        activeTimer?.cancel()
    }

    public func arm() {
        lock.lock()
        defer { lock.unlock() }
        guard activeOperations == 0, !fired, !cancelled else { return }
        scheduleLocked()
    }

    public func touch() {
        lock.lock()
        defer { lock.unlock() }
        guard activeOperations == 0, !fired, !cancelled else { return }
        scheduleLocked()
    }

    public func beginActivity() {
        lock.lock()
        defer { lock.unlock() }
        activeOperations += 1
        timerGeneration &+= 1
        timer?.cancel()
        timer = nil
    }

    public func endActivity() {
        lock.lock()
        defer { lock.unlock() }
        activeOperations = max(0, activeOperations - 1)
        guard activeOperations == 0, !fired, !cancelled else { return }
        scheduleLocked()
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        timerGeneration &+= 1
        let activeTimer = timer
        timer = nil
        lock.unlock()
        activeTimer?.cancel()
    }

    private func scheduleLocked() {
        timer?.cancel()
        timer = nil
        timerGeneration &+= 1
        let expected = timerGeneration

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + timeout)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let shouldFire: Bool
            self.lock.lock()
            if expected == self.timerGeneration,
               self.activeOperations == 0,
               !self.fired,
               !self.cancelled {
                self.fired = true
                self.timer = nil
                shouldFire = true
            } else {
                shouldFire = false
            }
            self.lock.unlock()

            if shouldFire {
                self.onIdle()
            }
        }
        timer = source
        source.resume()
    }
}
