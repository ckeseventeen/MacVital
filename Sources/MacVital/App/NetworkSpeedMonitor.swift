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

    private var activeConsumers: Set<Consumer> = []
    let historyLimit = 30
    private var previous: Sample?
    private var previousTime: CFAbsoluteTime?
    @ObservationIgnored private let timerBox = TimerBox()
    @ObservationIgnored private let sampleProvider: () -> Sample?

    /// Exponential smoothing. Raw per-second deltas jitter enough to make the
    /// menu bar text flicker; this keeps it readable without lagging visibly.
    private let smoothing = 0.4

    var isRunning: Bool { timerBox.isScheduled }

    init(sampleProvider: (() -> Sample?)? = nil) {
        self.sampleProvider = sampleProvider ?? Self.read
    }

    func acquire(consumer: Consumer) {
        activeConsumers.insert(consumer)
        guard !timerBox.isScheduled else { return }
        previous = sampleProvider()
        previousTime = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // `.common` so the rate keeps updating while a menu is open or the
        // window is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        timerBox.set(timer)
    }

    func release(consumer: Consumer) {
        activeConsumers.remove(consumer)
        guard activeConsumers.isEmpty else { return }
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
        // A failed read skips the second and keeps the last good baseline.
        // It used to count as all-zero counters, and the next good read then
        // differenced every byte since boot into a single "second".
        guard let sample = sampleProvider() else { return }
        defer {
            previous = sample
            previousTime = now
        }
        guard let previous, let previousTime, now > previousTime else { return }

        let elapsed = now - previousTime
        // Counters are monotonic; a decrease means an interface went away or
        // was reset, so drop the interval rather than reporting a negative.
        let deltaIn = sample.bytesIn >= previous.bytesIn ? sample.bytesIn - previous.bytesIn : 0
        let deltaOut = sample.bytesOut >= previous.bytesOut ? sample.bytesOut - previous.bytesOut : 0

        let rawDown = Double(deltaIn) / elapsed
        let rawUp = Double(deltaOut) / elapsed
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
        step(at: CFAbsoluteTimeGetCurrent())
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
    private var timer: Timer?

    var isScheduled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timer != nil
    }

    func set(_ newTimer: Timer?) {
        lock.lock()
        let old = timer
        timer = newTimer
        lock.unlock()
        old?.invalidate()
    }

    func invalidate() {
        set(nil)
    }

    deinit {
        lock.lock()
        let old = timer
        timer = nil
        lock.unlock()
        old?.invalidate()
    }
}
