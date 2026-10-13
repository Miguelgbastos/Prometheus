import Foundation
import Observation
import UIKit
import Darwin
import Network

@MainActor
@Observable
final class ResourceMonitor {
    private(set) var batteryLevel: Float = -1
    private(set) var batteryState: UIDevice.BatteryState = .unknown
    private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    private(set) var lowPowerModeEnabled = false
    private(set) var isOnWiFi = false
    private(set) var freeStorage: Int64 = 0
    private(set) var processResidentMemoryBytes: Int64 = 0
    private(set) var processCPUPercent: Double = 0
    private var previousCPUSeconds: Double?
    private var previousCPUDate: Date?
    private let networkMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let networkQueue = DispatchQueue(label: "com.prometheus.resource-monitor.network")

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        networkMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                self?.isOnWiFi = path.status == .satisfied
            }
        }
        networkMonitor.start(queue: networkQueue)
        refresh()
    }

    deinit { networkMonitor.cancel() }

    func refresh() {
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
        thermalState = ProcessInfo.processInfo.thermalState
        lowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        freeStorage = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        processResidentMemoryBytes = currentResidentMemoryBytes()
        refreshCPUUsage()
    }

    var shouldDeferProcessing: Bool {
        thermalState == .serious || thermalState == .critical || lowPowerModeEnabled
    }

    var isOnExternalPower: Bool {
        batteryState == .charging || batteryState == .full
    }

    var processingSnapshot: ProcessingResourceSnapshot {
        ProcessingResourceSnapshot(
            batteryLevel: batteryLevel,
            isOnExternalPower: isOnExternalPower,
            isOnWiFi: isOnWiFi,
            lowPowerModeEnabled: lowPowerModeEnabled,
            thermalState: processingThermalState
        )
    }

    private var processingThermalState: ProcessingThermalState {
        switch thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .fair
        }
    }

    private func refreshCPUUsage() {
        let now = Date.now
        let cpuSeconds = currentCPUSeconds()
        defer {
            previousCPUDate = now
            previousCPUSeconds = cpuSeconds
        }
        guard let previousCPUDate, let previousCPUSeconds else {
            processCPUPercent = 0
            return
        }
        let elapsed = now.timeIntervalSince(previousCPUDate)
        guard elapsed > 0 else { return }
        processCPUPercent = max(0, ((cpuSeconds - previousCPUSeconds) / elapsed) * 100)
    }

    private func currentCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private func currentResidentMemoryBytes() -> Int64 {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.resident_size) : 0
    }

    private func seconds(_ value: timeval) -> Double {
        Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
    }
}
