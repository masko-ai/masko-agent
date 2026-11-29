import AppKit
import Foundation
import IOKit.ps

/// System health observer: power, thermal, memory, CPU.
///
/// Paired states:
///   - `system::isCharging`    / `system::justPluggedIn`       / `system::justUnplugged`
///   - `system::lowPowerMode`  / `system::enteredLowPower`     / `system::exitedLowPower`
///   - `system::memoryPressure`/ `system::memoryPressureStart` / `system::memoryPressureEnd`
///
/// Pure number inputs (no pair; canvas uses comparison operators):
///   - `system::battery` (0..100)
///   - `system::thermalState` (0..3)
///   - `system::cpuLoad` (0..100, 5 s smoothed)
@MainActor
final class SystemObserver: EnvironmentObserver {
    var onInputChanged: ((String, ConditionValue) -> Void)?

    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var thermalObserver: NSObjectProtocol?
    private var lowPowerObserver: NSObjectProtocol?
    private var cpuTimer: Timer?

    private var prevCPUTicks: (user: Double, system: Double, idle: Double)?
    private var lastBattery: Int?
    private var lastCharging: Bool?
    private var lastThermal: Int?
    private var lastLowPower: Bool?
    private var lastMemoryPressure: Bool?

    func start() {
        startBatteryObserver()
        startThermalObserver()
        startLowPowerObserver()
        startMemoryPressureObserver()
        startCPUTimer()
    }

    func stop() {
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        powerSourceRunLoopSource = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        if let o = thermalObserver { NotificationCenter.default.removeObserver(o) }
        if let o = lowPowerObserver { NotificationCenter.default.removeObserver(o) }
        thermalObserver = nil
        lowPowerObserver = nil
        cpuTimer?.invalidate()
        cpuTimer = nil
    }

    // MARK: - Battery

    private func startBatteryObserver() {
        pollBattery()
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let this = Unmanaged<SystemObserver>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in this.pollBattery() }
        }
        if let src = IOPSNotificationCreateRunLoopSource(callback, userInfo)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSourceRunLoopSource = src
        }
    }

    private func pollBattery() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              let first = sources.first,
              let desc = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any]
        else { return }

        if let pct = desc[kIOPSCurrentCapacityKey] as? Int, pct != lastBattery {
            lastBattery = pct
            emit("system::battery", .number(Double(pct)))
        }
        let isCharging = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        emitPaired(
            state: "system::isCharging",
            entered: "system::justPluggedIn",
            exited: "system::justUnplugged",
            value: isCharging,
            last: &lastCharging
        )
    }

    // MARK: - Thermal

    private func startThermalObserver() {
        emitThermal()
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitThermal() }
        }
    }

    private func emitThermal() {
        let state = ProcessInfo.processInfo.thermalState
        let value: Int
        switch state {
        case .nominal:  value = 0
        case .fair:     value = 1
        case .serious:  value = 2
        case .critical: value = 3
        @unknown default: value = 0
        }
        if value != lastThermal {
            lastThermal = value
            emit("system::thermalState", .number(Double(value)))
        }
    }

    // MARK: - Low power mode

    private func startLowPowerObserver() {
        emitLowPower()
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitLowPower() }
        }
    }

    private func emitLowPower() {
        emitPaired(
            state: "system::lowPowerMode",
            entered: "system::enteredLowPower",
            exited: "system::exitedLowPower",
            value: ProcessInfo.processInfo.isLowPowerModeEnabled,
            last: &lastLowPower
        )
    }

    // MARK: - Memory pressure

    private func startMemoryPressureObserver() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            Task { @MainActor in
                let data = src.data
                let pressured = data.contains(.warning) || data.contains(.critical)
                self?.emitPaired(
                    state: "system::memoryPressure",
                    entered: "system::memoryPressureStart",
                    exited: "system::memoryPressureEnd",
                    value: pressured,
                    last: &(self!.lastMemoryPressure)
                )
            }
        }
        src.resume()
        memoryPressureSource = src
        // Initial value: false (no pressure)
        emitPaired(
            state: "system::memoryPressure",
            entered: "system::memoryPressureStart",
            exited: "system::memoryPressureEnd",
            value: false,
            last: &lastMemoryPressure
        )
    }

    // MARK: - CPU load (5 s smoothed)

    private func startCPUTimer() {
        cpuTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollCPU() }
        }
        pollCPU()
    }

    private func pollCPU() {
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        var info = host_cpu_load_info()
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { ptr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, ptr, &size)
            }
        }
        guard kr == KERN_SUCCESS else { return }

        let user = Double(info.cpu_ticks.0)
        let sys  = Double(info.cpu_ticks.1)
        let idle = Double(info.cpu_ticks.2)
        guard let prev = prevCPUTicks else {
            prevCPUTicks = (user, sys, idle)
            return
        }
        let dUser = user - prev.user
        let dSys  = sys  - prev.system
        let dIdle = idle - prev.idle
        let dTotal = dUser + dSys + dIdle
        prevCPUTicks = (user, sys, idle)
        guard dTotal > 0 else { return }

        let pct = (1 - dIdle / dTotal) * 100.0
        emit("system::cpuLoad", .number(pct))
    }
}
