import Foundation
import Darwin
import Observation

/// Live throughput for the menu bar and dashboard telemetry card.
///
/// Reads the kernel's per-interface byte counters and differences them over
/// time. Uses `sysctl(NET_RT_IFLIST2)` rather than the more obvious
/// `getifaddrs`: the latter reports `if_data`, whose counters are 32-bit and
/// wrap every 4 GB — minutes apart on a fast link, and every wrap shows up as a
/// bogus spike or a dead second. `if_msghdr2` carries `if_data64`.
@MainActor
@Observable
final class NetworkSpeedMonitor {
    typealias Sample = NetworkByteCounters

    enum Consumer: Hashable, Sendable {
        case menuBar
        case dashboard
        case legacyDefault
    }

    /// Bytes per second, smoothed.
    private(set) var downloadRate: Double = 0
    private(set) var uploadRate: Double = 0
    private(set) var downloadHistory: [Double] = []
    private(set) var uploadHistory: [Double] = []

    var peakDownloadRate: Double { max(downloadHistory.max() ?? 0, downloadRate) }
    var peakUploadRate: Double { max(uploadHistory.max() ?? 0, uploadRate) }

    /// Called after every sample with the new rates.
    ///
    /// SwiftUI views read the two properties above and are tracked
    /// automatically. The menu bar readout is an `NSStatusItem`, which
    /// Observation knows nothing about, so it gets told explicitly. This
    /// replaced a Combine `combineLatest` over the two `@Published` projections
    /// — the same push, minus a framework.
    @ObservationIgnored var onSample: ((_ download: Double, _ upload: Double) -> Void)?

    @ObservationIgnored private var activeConsumers: Set<Consumer> = []
    private var isActive = false
    let historyLimit = 30
    @ObservationIgnored private var previous: Sample?
    @ObservationIgnored private var previousTime: CFAbsoluteTime?
    @ObservationIgnored private let timerBox = TimerBox()
    @ObservationIgnored private let sampleProvider: () -> Sample?
    @ObservationIgnored private let nowProvider: () -> CFAbsoluteTime
    @ObservationIgnored private let schedulesTimer: Bool

    /// Exponential smoothing. Raw per-second deltas jitter enough to make the
    /// menu bar text flicker; this keeps it readable without lagging visibly.
    private let smoothing = 0.4

    var isRunning: Bool { isActive }

    init(
        sampleProvider: (() -> Sample?)? = nil,
        nowProvider: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
        schedulesTimer: Bool = true
    ) {
        self.sampleProvider = sampleProvider ?? Self.read
        self.nowProvider = nowProvider
        self.schedulesTimer = schedulesTimer
    }

    func acquire(consumer: Consumer) {
        activeConsumers.insert(consumer)
        guard !isActive else { return }
        isActive = true
        previous = sampleProvider()
        previousTime = nowProvider()
        guard schedulesTimer else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.tick() }
        }
        timerBox.set(source)
        source.resume()
    }

    func release(consumer: Consumer) {
        activeConsumers.remove(consumer)
        guard activeConsumers.isEmpty else { return }
        isActive = false
        timerBox.invalidate()
        previous = nil
        previousTime = nil
        downloadRate = 0
        uploadRate = 0
        downloadHistory = []
        uploadHistory = []
    }

    func start() {
        acquire(consumer: .legacyDefault)
    }

    func stop() {
        release(consumer: .legacyDefault)
    }

    func step(at now: CFAbsoluteTime) {
        guard now.isFinite else { return }
        // A failed read skips the second and keeps the last good baseline.
        // It used to count as all-zero counters, and the next good read then
        // differenced every byte since boot into a single "second".
        guard let sample = sampleProvider() else { return }
        guard let previous, let previousTime else {
            self.previous = sample
            self.previousTime = now
            return
        }
        guard now > previousTime else { return }

        let elapsed = now - previousTime
        guard elapsed > 0, elapsed.isFinite else { return }
        self.previous = sample
        self.previousTime = now

        // Counters are monotonic; a decrease means an interface went away or
        // was reset, so drop the interval rather than reporting a negative.
        let deltaIn = sample.bytesIn >= previous.bytesIn ? sample.bytesIn - previous.bytesIn : 0
        let deltaOut = sample.bytesOut >= previous.bytesOut ? sample.bytesOut - previous.bytesOut : 0

        let rawDown = Double(deltaIn) / elapsed
        let rawUp = Double(deltaOut) / elapsed
        guard rawDown.isFinite, rawUp.isFinite else { return }
        downloadRate += (rawDown - downloadRate) * smoothing
        uploadRate += (rawUp - uploadRate) * smoothing

        downloadHistory.append(downloadRate)
        if downloadHistory.count > historyLimit {
            downloadHistory.removeFirst(downloadHistory.count - historyLimit)
        }
        uploadHistory.append(uploadRate)
        if uploadHistory.count > historyLimit {
            uploadHistory.removeFirst(uploadHistory.count - historyLimit)
        }

        onSample?(downloadRate, uploadRate)
    }

    private func tick() {
        guard isActive else { return }
        step(at: nowProvider())
    }

    // MARK: - Kernel counters

    /// `nil` when the kernel would not hand over the table — most often
    /// ENOMEM, because an interface (a VPN coming up) appeared between the
    /// size query and the read.
    private static func read() -> Sample? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0, length > 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else {
            return nil
        }

        return buffer.withUnsafeBytes { raw in
            NetworkRouteParser.parse(
                UnsafeRawBufferPointer(rebasing: raw.prefix(min(length, raw.count)))
            )
        }
    }
}

enum SpeedFormat {
    /// Compact and fixed-width-ish, so the menu bar item does not resize on
    /// every sample. Decimal units, matching how link speeds are quoted.
    static func string(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite else { return "0 B/s" }
        let value = max(bytesPerSecond, 0)
        if value < 1_000 { return String(format: "%.0f B/s", value) }
        if value < 1_000_000 { return String(format: "%.0f KB/s", value / 1_000) }
        if value < 10_000_000 { return String(format: "%.1f MB/s", value / 1_000_000) }
        if value < 1_000_000_000 { return String(format: "%.0f MB/s", value / 1_000_000) }
        return String(format: "%.1f GB/s", value / 1_000_000_000)
    }
}

private final class TimerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var source: DispatchSourceTimer?

    func set(_ newSource: DispatchSourceTimer?) {
        lock.lock()
        let old = source
        source = newSource
        lock.unlock()
        old?.cancel()
    }

    func invalidate() {
        set(nil)
    }

    deinit {
        lock.lock()
        let old = source
        source = nil
        lock.unlock()
        old?.cancel()
    }
}
