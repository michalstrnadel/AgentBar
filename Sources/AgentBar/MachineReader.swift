import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Reads what `MachineLoad` reckons with, and the Mac's memory, power and heat: one `sysctl`
/// for the process table, one `proc_pid_rusage` for each of the person's own processes.
/// Nothing is started, no password, no permission. Used from one queue at a time, and only
/// while a paired phone has the page open.
final class MachineReader {
    private struct Known { let start: UInt64, comm: SIMD2<UInt64>, name: String, kind: MachineLoad.Kind, cwd: String? }
    /// Where a program lies is asked once. A shell that turns into another program keeps its pid
    /// and its start, but not the short name in the table.
    private var known: [Int32: Known] = [:]
    private var last: MachineLoad.Look?

    /// Nil when macOS would not say. The first takes a second: a share needs two looks.
    func read(owners: [MachineLoad.Owner]) -> LinkMachine? {
        if last == nil { last = look(); usleep(1_000_000) }
        guard let a = last, let b = look() else { return nil }
        last = b
        let cores = ProcessInfo.processInfo.processorCount
        var m = LinkMachine(ts: Date().timeIntervalSince1970)
        m.cores = cores
        if let r = MachineLoad.shares(from: a, to: b, owners: owners, cores: cores) {
            m.cpu = r.cpu; m.agents = r.agents; m.apps = r.apps; m.more = r.more; m.rest = r.rest
        }
        m.memory = Self.memory()
        if let c = Rewind.counted() { m.backups = c.bytes; m.backupsAt = c.at }
        m.power = Self.power()
        m.heat = Self.heat(ProcessInfo.processInfo.thermalState)
        return m
    }

    /// The phone looked away: the next look is not an average since then.
    func rest() { last = nil; known = [:] }

    // MARK: - Processes

    private static let clock: (Double) = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom)
    }()
    private static func ns(_ ticks: UInt64) -> UInt64 { UInt64(Double(ticks) * clock) }

    func look() -> MachineLoad.Look? {
        guard let ticks = CPULoad.ticks() else { return nil }
        let at = Self.ns(mach_absolute_time())
        let table = Self.table(), me = getuid()
        guard !table.isEmpty else { return nil }
        var procs: [Int32: MachineLoad.Proc] = [:], parents: [Int32: Int32] = [:]
        parents.reserveCapacity(table.count)
        for p in table {
            let pid = p.kp_proc.p_pid
            parents[pid] = p.kp_eproc.e_ppid
            guard pid > 0, p.kp_eproc.e_ucred.cr_uid == me, let u = Self.usage(pid) else { continue }
            let comm = withUnsafeBytes(of: p.kp_proc.p_comm) { $0.loadUnaligned(as: SIMD2<UInt64>.self) }
            let k = known[pid].flatMap { $0.start == u.ri_proc_start_abstime && $0.comm == comm ? $0 : nil } ?? Self.meet(p, u.ri_proc_start_abstime, comm)
            known[pid] = k
            procs[pid] = .init(pid: pid, start: Self.ns(k.start), name: k.name, kind: k.kind,
                               used: Self.ns(u.ri_user_time + u.ri_system_time),
                               ended: Self.ns(u.ri_child_user_time + u.ri_child_system_time),
                               memory: u.ri_phys_footprint, cwd: k.cwd)
        }
        known = known.filter { procs[$0.key] != nil }
        return .init(at: at, ticks: ticks, procs: procs, parents: parents)
    }

    private static func meet(_ p: kinfo_proc, _ start: UInt64, _ comm: SIMD2<UInt64>) -> Known {
        let pid = p.kp_proc.p_pid
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        // Its file may be gone since it began, as after an update: the table still has a name.
        let short = withUnsafeBytes(of: p.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let (name, kind) = MachineLoad.named(n > 0 ? String(cString: buffer) : short)
        return Known(start: start, comm: comm, name: PhoneSnapshot.cut(PhoneSnapshot.plain(name), 40), kind: kind,
                     cwd: kind == .tool ? ListeningSockets.cwd(of: pid) : nil)
    }

    private static func table() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // It can grow between the two calls.
        size += size / 8
        var l = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 3, &l, &size, nil, 0) == 0 else { return [] }
        return Array(l.prefix(size / MemoryLayout<kinfo_proc>.stride))
    }

    private static func usage(_ pid: Int32) -> rusage_info_v4? {
        var u = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &u) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? u : nil
    }

    // MARK: - The rest of the machine

    static func memory() -> LinkMachine.Memory? {
        guard let v = PhoneMachine.pages() else { return nil }
        var m = LinkMachine.Memory(size: Double(ProcessInfo.processInfo.physicalMemory), used: v.used)
        m.compressed = v.compressed
        var swap = xsw_usage(), n = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &n, nil, 0) == 0 { m.swap = Double(swap.xsu_used) }
        var level: Int32 = 0
        n = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &n, nil, 0) == 0 { m.pressure = pressure(level) }
        return m
    }
    /// The three levels macOS tells every app about (`DISPATCH_MEMORYPRESSURE_*`).
    static func pressure(_ level: Int32) -> LinkMachine.Memory.Pressure? {
        switch level { case 1: .normal; case 2: .high; case 4: .critical; default: nil }
    }

    static func power() -> LinkMachine.Power? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let d = list.lazy.compactMap({ IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
                .first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) else { return nil }
        var p = power(from: d)
        p.saving = ProcessInfo.processInfo.isLowPowerModeEnabled
        if !p.onBattery, let a = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let w = (a[kIOPSPowerAdapterWattsKey] as? NSNumber)?.doubleValue, w > 0 { p.watts = w }
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if battery != 0 {
            defer { IOObjectRelease(battery) }
            p.cycles = (IORegistryEntryCreateCFProperty(battery, "CycleCount" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
        }
        return p
    }
    static func power(from d: [String: Any]) -> LinkMachine.Power {
        var p = LinkMachine.Power()
        p.onBattery = d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
        p.charging = d[kIOPSIsChargingKey] as? Bool ?? false
        // −1 while macOS works it out, and 0 where there is nothing to wait for.
        let left = d[p.onBattery ? kIOPSTimeToEmptyKey : kIOPSTimeToFullChargeKey] as? Int ?? -1
        if left > 0, p.onBattery || p.charging { p.seconds = Double(left) * 60 }
        return p
    }

    static func heat(_ s: ProcessInfo.ThermalState) -> LinkMachine.Heat? {
        switch s { case .nominal: .normal; case .fair: .warm; case .serious: .hot; case .critical: .critical; @unknown default: nil }
    }
}
