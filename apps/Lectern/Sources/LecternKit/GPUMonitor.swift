import Foundation
import IOKit
import Observation

/// The last `capacity` samples, oldest first, each clamped to 0…100 (a sparkline's data).
public struct SampleBuffer: Sendable, Equatable {
    public let capacity: Int
    public private(set) var values: [Double] = []

    public init(capacity: Int, values: [Double] = []) {
        self.capacity = max(1, capacity)
        for v in values { append(v) }
    }

    public mutating func append(_ value: Double) {
        values.append(min(100, max(0, value.isFinite ? value : 0)))
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    public var latest: Double? { values.last }
    public var average: Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
    public var peak: Double? { values.max() }
}

/// Where GPU utilization comes from (IOKit in the app; fixed values in tests and `--demo`).
public protocol GPUUtilizationSource: Sendable {
    /// Percent busy now (0…100), nil when it can't be read.
    func utilization() -> Double?
}

/// Apple silicon's GPU utilization: `IOAccelerator` → `PerformanceStatistics` →
/// "Device Utilization %". Reads one registry property per accelerator; no root needed.
public struct IOKitGPUSource: GPUUtilizationSource {
    public init() {}

    public func utilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let value = stats["Device Utilization %"] as? NSNumber else { continue }
            busiest = max(busiest ?? 0, value.doubleValue)
        }
        return busiest
    }
}

/// Returns its values in turn, then nil (tests).
public final class FixedGPUSource: GPUUtilizationSource, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double]

    public init(values: [Double]) {
        self.values = values
    }

    public func utilization() -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return values.isEmpty ? nil : values.removeFirst()
    }
}

/// The Studio's GPU utilization as its status reports it (`gpu_percent`): the app on another Mac can't read the
/// Studio's IOKit, so the status stream feeds this and the monitor samples it like any other source.
public final class StatusGPUSource: GPUUtilizationSource, @unchecked Sendable {
    private let lock = NSLock()
    private var last: Double?

    public init() {}

    /// The newest `gpu_percent` (nil: the Studio couldn't read it, or there is no status).
    public func update(_ percent: Double?) {
        lock.withLock { last = percent }
    }

    public func utilization() -> Double? {
        lock.withLock { last }
    }
}

/// GPU utilization now and over the last 10 minutes, sampled every 2 s while the app runs (one
/// registry read off the main thread each time).
@MainActor @Observable
public final class GPUMonitor {
    public nonisolated static let interval: Duration = .seconds(2)
    /// 10 minutes of samples.
    public nonisolated static let historyLength = 300

    public private(set) var history: SampleBuffer
    /// False once a read failed (no accelerator found): the page says so instead of a 0 %.
    public private(set) var isAvailable = true

    @ObservationIgnored private var source: any GPUUtilizationSource
    /// Bumped by `setSource`: a reading from the source before is dropped.
    @ObservationIgnored private var sourceGeneration = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    /// `history`: samples to start with (demo and snapshots).
    public init(source: any GPUUtilizationSource, history: [Double] = []) {
        self.source = source
        self.history = SampleBuffer(capacity: Self.historyLength, values: history)
    }

    public var current: Double? { isAvailable ? history.latest : nil }

    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sampleNow()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// Reads from another source from now on (the app switched between this Mac and the Studio); the history of the
    /// old one is cleared.
    public func setSource(_ source: any GPUUtilizationSource) {
        self.source = source
        sourceGeneration += 1
        history = SampleBuffer(capacity: Self.historyLength)
        isAvailable = true
    }

    /// Reads the source once and records it.
    public func sampleNow() async {
        let source = self.source
        let generation = sourceGeneration
        let value = await Task.detached(priority: .utility) { source.utilization() }.value
        guard generation == sourceGeneration else { return }
        if let value {
            isAvailable = true
            history.append(value)
        } else {
            isAvailable = false
        }
    }
}
