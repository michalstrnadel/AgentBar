import Darwin
import Foundation

/// How busy the processors are, for the "while the CPU is busy" trigger: a
/// build, a render or a model running locally that no agent row describes.
///
/// macOS counts ticks per state since boot (`HOST_CPU_LOAD_INFO`, all cores
/// summed); the load is the busy share of the ticks between two readings. No
/// process list, no root, one call.
enum CPULoad {
    struct Ticks: Equatable {
        var busy: UInt64
        var total: UInt64
        /// Of `busy`, what macOS itself took.
        var system: UInt64 = 0
    }

    private static let host = mach_host_self()

    static func ticks() -> Ticks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride
                                           / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        return Ticks(busy: user + system + nice, total: user + system + idle + nice, system: system)
    }

    /// The busy percent between two readings; nil when no time passed between them.
    static func percent(from a: Ticks, to b: Ticks) -> Double? {
        guard b.total > a.total, b.busy >= a.busy else { return nil }
        return min(100, Double(b.busy - a.busy) / Double(b.total - a.total) * 100)
    }
}

/// Busy with a delay both ways: a compile that spikes for twenty seconds is not a
/// reason to keep a Mac up, and a pause between two steps of a long job is not a
/// reason to let it sleep. The load has to stay on the other side of the
/// threshold for `settle` before the answer flips.
struct CPUBusyMeter: Equatable {
    static let settle: TimeInterval = 120
    /// How often the watch samples.
    static let interval: TimeInterval = 30

    private(set) var busy = false
    /// When the load first crossed to the other side of `busy`, while it stays there.
    private var crossedAt: Date?

    @discardableResult
    mutating func step(percent: Double, threshold: Int, now: Date) -> Bool {
        let above = percent >= Double(threshold)
        guard above != busy else {
            crossedAt = nil
            return busy
        }
        if let at = crossedAt {
            if now.timeIntervalSince(at) >= Self.settle {
                busy = above
                crossedAt = nil
            }
        } else {
            crossedAt = now
        }
        return busy
    }

    mutating func reset() { self = CPUBusyMeter() }
}
