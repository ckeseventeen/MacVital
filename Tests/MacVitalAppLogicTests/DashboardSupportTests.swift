import CoreGraphics
import Foundation
import XCTest

final class DashboardSupportTests: XCTestCase {
    func testStorageBarLayoutEnforcesMinimumWidthWithoutOverflow() {
        let totalWidth: CGFloat = 200
        let spacing: CGFloat = 2
        let minWidth: CGFloat = 4
        let values: [Int64] = [100_000, 1, 2, 3]
        let denominator = values.reduce(0, +)

        let widths = StorageBarLayout.widths(
            values: values,
            denominator: denominator,
            totalWidth: totalWidth,
            spacing: spacing,
            minWidth: minWidth
        )

        XCTAssertEqual(widths.count, 4)
        for width in widths {
            XCTAssertGreaterThanOrEqual(width, minWidth - 0.001)
        }
        let gaps = CGFloat(values.count - 1) * spacing
        XCTAssertEqual(widths.reduce(0, +) + gaps, totalWidth, accuracy: 0.01)

        // When totalWidth is smaller than gaps, every segment collapses cleanly to 0.
        let collapsed = StorageBarLayout.widths(
            values: [10, 20],
            denominator: 30,
            totalWidth: 1,
            spacing: 2,
            minWidth: 4
        )
        XCTAssertEqual(collapsed, [0, 0])

        // Empty input returns empty widths.
        XCTAssertEqual(
            StorageBarLayout.widths(
                values: [],
                denominator: 100,
                totalWidth: 100,
                spacing: 2,
                minWidth: 4
            ),
            []
        )
    }

    func testStorageBarLayoutClampsInvalidDenominatorAndNegativeParams() {
        let widths = StorageBarLayout.widths(
            values: [60, 60],
            denominator: 10,
            totalWidth: 120,
            spacing: -5,
            minWidth: -2
        )
        XCTAssertEqual(widths.count, 2)
        XCTAssertEqual(widths[0], 60, accuracy: 0.01)
        XCTAssertEqual(widths[1], 60, accuracy: 0.01)
        XCTAssertLessThanOrEqual(widths.reduce(0, +), 120.01)
    }

    func testDiskSpaceSnapshotClampsUsedFractionAndBreakdown() {
        let zeroTotal = DiskSpace.Snapshot(total: 0, free: 0)
        XCTAssertEqual(zeroTotal.used, 0)
        XCTAssertEqual(zeroTotal.usedFraction, 0)

        let negativeFree = DiskSpace.Snapshot(total: 100, free: -50)
        XCTAssertEqual(negativeFree.usedFraction, 1)
        let negativeBreakdown = negativeFree.breakdown(reclaimable: -10, quarantined: 500)
        XCTAssertEqual(negativeBreakdown.reclaimable, 0)
        XCTAssertEqual(negativeBreakdown.quarantined, negativeFree.used)
        XCTAssertEqual(negativeBreakdown.systemUsed, 0)
        XCTAssertEqual(negativeBreakdown.free, 0)

        let overFree = DiskSpace.Snapshot(total: 100, free: 140)
        XCTAssertEqual(overFree.used, 0)
        XCTAssertEqual(overFree.usedFraction, 0)

        let normal = DiskSpace.Snapshot(total: 1_000, free: 250)
        XCTAssertEqual(normal.used, 750)
        XCTAssertEqual(normal.usedFraction, 0.75, accuracy: 0.0001)
        let breakdown = normal.breakdown(reclaimable: 400, quarantined: 500)
        XCTAssertEqual(breakdown.reclaimable, 400)
        XCTAssertEqual(breakdown.quarantined, 350)
        XCTAssertEqual(breakdown.systemUsed, 0)
        XCTAssertEqual(breakdown.free, 250)
    }

    @MainActor
    func testNetworkSpeedMonitorConsumerRefCountingAndHistoryLimit() {
        var currentSample: NetworkByteCounters? = NetworkByteCounters(bytesIn: 0, bytesOut: 0)
        let baseTime: CFAbsoluteTime = 1_000
        let monitor = NetworkSpeedMonitor(
            sampleProvider: { currentSample },
            nowProvider: { baseTime },
            schedulesTimer: false
        )
        var callbackCount = 0
        var lastCallback: (download: Double, upload: Double)?
        monitor.onSample = { down, up in
            callbackCount += 1
            lastCallback = (down, up)
        }

        monitor.acquire(consumer: .dashboard)
        XCTAssertTrue(monitor.isRunning)

        // Duplicate acquire for the same consumer stays idempotent.
        monitor.acquire(consumer: .dashboard)
        monitor.acquire(consumer: .menuBar)
        monitor.start()

        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0
        let totalSteps = monitor.historyLimit + 5
        for stepIndex in 1...totalSteps {
            bytesIn += 10_000
            bytesOut += 2_000
            currentSample = NetworkByteCounters(bytesIn: bytesIn, bytesOut: bytesOut)
            monitor.step(at: baseTime + Double(stepIndex))
        }

        XCTAssertEqual(callbackCount, totalSteps)
        XCTAssertEqual(monitor.downloadHistory.count, monitor.historyLimit)
        XCTAssertEqual(monitor.uploadHistory.count, monitor.historyLimit)
        XCTAssertGreaterThan(monitor.downloadRate, 0)
        XCTAssertGreaterThan(monitor.uploadRate, 0)
        XCTAssertGreaterThanOrEqual(monitor.peakDownloadRate, monitor.downloadRate)
        XCTAssertGreaterThanOrEqual(monitor.peakUploadRate, monitor.uploadRate)
        XCTAssertEqual(lastCallback?.download ?? -1, monitor.downloadRate, accuracy: 0.0001)
        XCTAssertEqual(lastCallback?.upload ?? -1, monitor.uploadRate, accuracy: 0.0001)

        // A failed kernel read skips the sample without wiping existing state.
        let steadyDown = monitor.downloadRate
        let steadyUp = monitor.uploadRate
        let previousCount = callbackCount
        currentSample = nil
        monitor.step(at: baseTime + Double(totalSteps + 1))
        XCTAssertEqual(callbackCount, previousCount)
        XCTAssertEqual(monitor.downloadHistory.count, monitor.historyLimit)

        // Duplicate, backward, and non-finite timestamps must skip without
        // overwriting the baseline or rewinding `previousTime`.
        currentSample = NetworkByteCounters(bytesIn: bytesIn + 5_000, bytesOut: bytesOut + 1_000)
        monitor.step(at: baseTime + Double(totalSteps))
        monitor.step(at: baseTime + 1)
        monitor.step(at: .nan)
        monitor.step(at: .infinity)
        XCTAssertEqual(callbackCount, previousCount)

        // A valid next tick uses the intact baseline and keeps the steady rate
        // (a rewound `previousTime` would drop the rate by thousands of B/s).
        bytesIn += 10_000
        bytesOut += 2_000
        currentSample = NetworkByteCounters(bytesIn: bytesIn, bytesOut: bytesOut)
        monitor.step(at: baseTime + Double(totalSteps + 1))
        XCTAssertEqual(callbackCount, previousCount + 1)
        XCTAssertEqual(monitor.downloadRate, steadyDown, accuracy: 1.0)
        XCTAssertEqual(monitor.uploadRate, steadyUp, accuracy: 1.0)

        // Releasing one consumer keeps polling alive while others remain.
        monitor.release(consumer: .dashboard)
        XCTAssertTrue(monitor.isRunning)
        XCTAssertEqual(monitor.downloadHistory.count, monitor.historyLimit)

        monitor.stop()
        XCTAssertTrue(monitor.isRunning)

        // Final release stops polling and clears telemetry state.
        monitor.release(consumer: .menuBar)
        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(monitor.downloadRate, 0)
        XCTAssertEqual(monitor.uploadRate, 0)
        XCTAssertTrue(monitor.downloadHistory.isEmpty)
        XCTAssertTrue(monitor.uploadHistory.isEmpty)
    }

    @MainActor
    func testNetworkSpeedMonitorHandlesCounterResetGracefully() {
        var currentSample: NetworkByteCounters? = NetworkByteCounters(bytesIn: 50_000, bytesOut: 20_000)
        let baseTime: CFAbsoluteTime = 2_000
        let monitor = NetworkSpeedMonitor(
            sampleProvider: { currentSample },
            nowProvider: { baseTime },
            schedulesTimer: false
        )

        monitor.acquire(consumer: .dashboard)
        currentSample = NetworkByteCounters(bytesIn: 60_000, bytesOut: 24_000)
        monitor.step(at: baseTime + 1)
        let priorDown = monitor.downloadRate
        let priorUp = monitor.uploadRate
        XCTAssertGreaterThan(priorDown, 0)
        XCTAssertGreaterThan(priorUp, 0)

        // Interface reset drops counters below baseline: delta clamps to 0 so rate decays downward.
        currentSample = NetworkByteCounters(bytesIn: 100, bytesOut: 50)
        monitor.step(at: baseTime + 2)
        XCTAssertGreaterThanOrEqual(monitor.downloadRate, 0)
        XCTAssertGreaterThanOrEqual(monitor.uploadRate, 0)
        XCTAssertLessThan(monitor.downloadRate, priorDown)
        XCTAssertLessThan(monitor.uploadRate, priorUp)
    }

    func testSpeedFormatRanges() {
        XCTAssertEqual(SpeedFormat.string(.infinity), "0 B/s")
        XCTAssertEqual(SpeedFormat.string(.nan), "0 B/s")
        XCTAssertEqual(SpeedFormat.string(-42), "0 B/s")
        XCTAssertEqual(SpeedFormat.string(512), "512 B/s")
        XCTAssertEqual(SpeedFormat.string(1_500), "2 KB/s")
        XCTAssertEqual(SpeedFormat.string(2_500_000), "2.5 MB/s")
        XCTAssertEqual(SpeedFormat.string(25_000_000), "25 MB/s")
        XCTAssertEqual(SpeedFormat.string(2_400_000_000), "2.4 GB/s")
    }
}
