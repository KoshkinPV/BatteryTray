import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.hid

enum RefreshReason: Sendable {
    case initial
    case periodic
    case manual
    case wake

    var forcesHeavySources: Bool {
        switch self {
        case .initial, .manual, .wake: return true
        case .periodic: return false
        }
    }
}

@MainActor
final class BatteryMonitor: ObservableObject {
    @Published private(set) var devices: [DeviceBattery] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isRefreshing: Bool = false
    @Published private(set) var isManualRefreshing: Bool = false

    @Published var displayStyle: TrayDisplayStyle {
        didSet {
            UserDefaults.standard.set(displayStyle.rawValue, forKey: "trayDisplayStyle")
            onChange?()
        }
    }

    @Published var refreshInterval: RefreshInterval {
        didSet {
            UserDefaults.standard.set(refreshInterval.rawValue, forKey: "refreshInterval")
            restartTimer()
        }
    }

    @Published var isDemoMode: Bool {
        didSet {
            UserDefaults.standard.set(isDemoMode, forKey: "isDemoMode")
            Task { await refresh(reason: .manual) }
        }
    }

    var onChange: (() -> Void)?
    var isPopoverVisible: Bool = false

    private var timer: Timer?
    private var isSystemAsleep: Bool = false
    private var wakeRefreshTask: Task<Void, Never>?
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    init() {
        let savedStyle = UserDefaults.standard.string(forKey: "trayDisplayStyle")
            .flatMap(TrayDisplayStyle.init(rawValue:)) ?? .iconsAndPercent
        let savedInterval = RefreshInterval(rawValue: UserDefaults.standard.integer(forKey: "refreshInterval")) ?? .twoMinutes
        let savedDemo = UserDefaults.standard.bool(forKey: "isDemoMode")

        self.displayStyle = savedStyle
        self.refreshInterval = savedInterval
        self.isDemoMode = savedDemo

        installWorkspaceObservers()
        restartTimer()
        Task { await refresh(reason: .initial) }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification
        ]
        for name in sleepNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSleep()
                }
            }
            workspaceObservers.append(token)
        }

        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification
        ]
        for name in wakeNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleWake()
                }
            }
            workspaceObservers.append(token)
        }
    }

    private func handleSleep() {
        isSystemAsleep = true
        wakeRefreshTask?.cancel()
        wakeRefreshTask = nil
        timer?.invalidate()
        timer = nil
    }

    private func handleWake() {
        isSystemAsleep = false
        restartTimer()
        wakeRefreshTask?.cancel()
        wakeRefreshTask = Task { @MainActor [weak self] in
            // Allow Bluetooth and USB controllers a moment to reconnect after wake.
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, !self.isSystemAsleep else { return }
            await self.refresh(reason: .wake)
        }
    }

    func restartTimer() {
        timer?.invalidate()
        guard !isSystemAsleep else {
            timer = nil
            return
        }
        let interval = TimeInterval(refreshInterval.rawValue)
        let newTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refresh(reason: .periodic)
            }
        }
        // Coalesce wakeups with system timers to minimize CPU energy impact.
        newTimer.tolerance = max(5.0, interval * 0.25)
        timer = newTimer
    }

    func refresh(reason: RefreshReason = .manual) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        isManualRefreshing = (reason == .manual)
        defer {
            isRefreshing = false
            isManualRefreshing = false
        }

        if isDemoMode {
            let changed = self.devices != Self.demoDevices
            if changed {
                self.devices = Self.demoDevices
                self.onChange?()
            }
            if changed || isPopoverVisible || reason == .manual {
                self.lastUpdated = Date()
            }
            return
        }

        let forceHeavy = reason.forcesHeavySources
        let fetched = await Task.detached(priority: .utility) {
            Self.collectAllDevices(forceHeavy: forceHeavy)
        }.value

        let changed = self.devices != fetched
        if changed {
            self.devices = fetched
            self.onChange?()
        }
        // Avoid triggering SwiftUI view updates on closed popovers when nothing changed.
        if changed || isPopoverVisible || reason == .manual || self.lastUpdated == nil {
            self.lastUpdated = Date()
        }
    }

    // MARK: - Collection

    private enum CompxMethod: Sendable {
        case cx52850
        case feature83
    }

    private struct CompxEndpoint: Sendable {
        let usagePage: Int
        let usage: Int
        let method: CompxMethod
    }

    private final class CollectorCache: @unchecked Sendable {
        static let shared = CollectorCache()
        private let lock = NSLock()

        private var bleDevices: [DeviceBattery] = []
        private var bleConnectedIDs: Set<UUID> = []
        private var bleLastFetch: Date = .distantPast

        private var btProfilerDevices: [DeviceBattery] = []
        private var btProfilerLastFetch: Date = .distantPast
        private var lastFastSignature: Set<String> = []

        private var compxEndpoints: [Int: CompxEndpoint] = [:]

        func cachedBLEIfValid(currentIDs: Set<UUID>, maxAge: TimeInterval, now: Date) -> [DeviceBattery]? {
            lock.lock()
            defer { lock.unlock() }
            guard currentIDs == bleConnectedIDs,
                  now.timeIntervalSince(bleLastFetch) < maxAge else {
                return nil
            }
            return bleDevices
        }

        func updateBLE(devices: [DeviceBattery], connectedIDs: Set<UUID>, now: Date) {
            lock.lock()
            defer { lock.unlock() }
            bleDevices = devices
            bleConnectedIDs = connectedIDs
            bleLastFetch = now
        }

        func cachedProfilerIfValid(fastSignature: Set<String>, maxAge: TimeInterval, now: Date) -> [DeviceBattery]? {
            lock.lock()
            defer { lock.unlock() }
            guard fastSignature == lastFastSignature,
                  now.timeIntervalSince(btProfilerLastFetch) < maxAge else {
                return nil
            }
            return btProfilerDevices
        }

        func updateProfiler(devices: [DeviceBattery], fastSignature: Set<String>, now: Date) {
            lock.lock()
            defer { lock.unlock() }
            btProfilerDevices = devices
            lastFastSignature = fastSignature
            btProfilerLastFetch = now
        }

        func updateFastSignature(_ fastSignature: Set<String>) {
            lock.lock()
            defer { lock.unlock() }
            lastFastSignature = fastSignature
        }

        func compxEndpoint(for pid: Int) -> CompxEndpoint? {
            lock.lock()
            defer { lock.unlock() }
            return compxEndpoints[pid]
        }

        func setCompxEndpoint(_ endpoint: CompxEndpoint?, for pid: Int) {
            lock.lock()
            defer { lock.unlock() }
            compxEndpoints[pid] = endpoint
        }
    }

    nonisolated private static let bleBackgroundRefreshInterval: TimeInterval = 300
    nonisolated private static let profilerBackgroundRefreshInterval: TimeInterval = 300

    nonisolated private static func collectAllDevices(forceHeavy: Bool) -> [DeviceBattery] {
        let now = Date()
        let cache = CollectorCache.shared

        let (iokitDevices, nuphyCandidates) = fetchIOKitDevicesAndNuPhyCandidates()
        let compxDevices = fetchCompxHIDDevices(useCache: !forceHeavy)
        let powerSources = fetchIOPowerSources()

        let existingNames = Set((iokitDevices + compxDevices + powerSources).map { normalizedName($0.name) })

        // Check currently connected BLE 0x180F peripherals without waking the radio.
        let currentBLEIDs = BluetoothBatteryReader.connectedPeripheralIDs()
        let bleDevices: [DeviceBattery]
        if currentBLEIDs.isEmpty {
            cache.updateBLE(devices: [], connectedIDs: [], now: now)
            bleDevices = []
        } else if !forceHeavy,
                  let cachedBLE = cache.cachedBLEIfValid(
                      currentIDs: currentBLEIDs,
                      maxAge: bleBackgroundRefreshInterval,
                      now: now
                  ) {
            bleDevices = cachedBLE.filter { !existingNames.contains(normalizedName($0.name)) }
        } else {
            let fetchedBLE = BluetoothBatteryReader.fetchDevices(skipNormalizedNames: existingNames)
            cache.updateBLE(devices: fetchedBLE, connectedIDs: currentBLEIDs, now: now)
            bleDevices = fetchedBLE
        }

        // Only spawn `system_profiler` on forced refresh, when connected devices change, or every 5 minutes.
        let fastSignature = Set(
            (iokitDevices + compxDevices + powerSources).map(\.id)
                + currentBLEIDs.map { "ble-\($0.uuidString)" }
        )
        let btDevices: [DeviceBattery]
        if !forceHeavy,
           let cachedProfiler = cache.cachedProfilerIfValid(
               fastSignature: fastSignature,
               maxAge: profilerBackgroundRefreshInterval,
               now: now
           ) {
            btDevices = cachedProfiler
        } else {
            let fetchedProfiler = fetchSystemProfilerBluetoothDevices()
            cache.updateProfiler(devices: fetchedProfiler, fastSignature: fastSignature, now: now)
            btDevices = fetchedProfiler
        }

        var mergedByKey: [String: DeviceBattery] = [:]

        for dev in iokitDevices + compxDevices + powerSources + bleDevices + btDevices {
            if let existingKey = findMatchingKey(for: dev, in: mergedByKey),
               let existing = mergedByKey[existingKey] {
                let merged = DeviceBattery(
                    id: existing.id,
                    name: existing.name.count >= dev.name.count ? existing.name : dev.name,
                    category: existing.category != .other ? existing.category : dev.category,
                    percentage: dev.percentage > 0 ? dev.percentage : existing.percentage,
                    transport: existing.transport ?? dev.transport,
                    subLevels: dev.subLevels.hasAny ? dev.subLevels : existing.subLevels,
                    isCharging: existing.isCharging || dev.isCharging,
                    customSymbol: dev.customSymbol ?? existing.customSymbol
                )
                mergedByKey[existingKey] = merged
            } else {
                mergedByKey[dev.id] = dev
            }
        }

        // NuPhy keyboards do not expose battery over 2.4GHz/USB, so show them
        // with an explanation instead of silently omitting the device.
        let knownNames = Set(mergedByKey.values.map { normalizedName($0.name) })
        for dev in buildNuPhyFallbackDevices(from: nuphyCandidates, knownNames: knownNames) {
            mergedByKey[dev.id] = dev
        }

        return mergedByKey.values.sorted {
            if $0.category.sortOrder != $1.category.sortOrder {
                return $0.category.sortOrder < $1.category.sortOrder
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private static func findMatchingKey(for candidate: DeviceBattery, in dict: [String: DeviceBattery]) -> String? {
        if dict[candidate.id] != nil { return candidate.id }
        let normCandidate = normalizedName(candidate.name)
        for (key, value) in dict {
            if normalizedName(value.name) == normCandidate {
                return key
            }
        }
        return nil
    }

    // MARK: - IOKit HID Battery Reader

    nonisolated private static func fetchIOKitDevicesAndNuPhyCandidates() -> ([DeviceBattery], [String]) {
        let nuphyVendorID = 0x19F5
        var results: [DeviceBattery] = []
        var nuphyProducts: [String] = []
        var seenIDs = Set<String>()

        let matchingClasses = [
            "AppleDeviceManagementHIDEventService",
            "IOHIDDevice",
            "IOBluetoothHIDDriver"
        ]
        for className in matchingClasses {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            guard kr == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }

                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let props = propsRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }

                if className == "IOHIDDevice",
                   (props["VendorID"] as? Int) == nuphyVendorID,
                   let nuphyProduct = (props["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !nuphyProduct.isEmpty {
                    nuphyProducts.append(nuphyProduct)
                }

                guard let batteryPercent = extractBatteryPercent(from: props) else {
                    continue
                }

                let clampedPercent = max(0, min(100, batteryPercent))
                let product = (props["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Устройство"
                let address = (props["DeviceAddress"] as? String)
                    ?? (props["SerialNumber"] as? String)
                    ?? (props["LocationID"].map { "\($0)" })
                let id = normalizeAddress(address) ?? "iokit-\(product.lowercased())"

                guard !seenIDs.contains(id) else { continue }
                seenIDs.insert(id)

                let transport = props["Transport"] as? String
                let usagePage = props["PrimaryUsagePage"] as? Int
                let usage = props["PrimaryUsage"] as? Int
                let isCharging = (props["BatteryStatus"] as? Int == 1)
                    || ((props["IsCharging"] as? Bool) ?? false)
                    || ((props["ExternalConnected"] as? Bool) ?? false)

                let category = classifyDevice(name: product, minorType: nil, usagePage: usagePage, usage: usage)
                let customSymbol = resolveCustomSymbol(name: product, category: category)

                results.append(DeviceBattery(
                    id: id,
                    name: product,
                    category: category,
                    percentage: clampedPercent,
                    transport: transport,
                    subLevels: BatterySubLevels(),
                    isCharging: isCharging,
                    customSymbol: customSymbol
                ))
            }
        }

        return (results, nuphyProducts)
    }

    // MARK: - CompX / Lamzu HID Reader (VID 0x3554)

    private final class InputReportBox {
        var bytes: [UInt8]?
    }

    nonisolated private static func fetchCompxHIDDevices(useCache: Bool) -> [DeviceBattery] {
        let (devices, _) = queryCompxHIDDevicesWithTrace(useCache: useCache)
        return devices
    }

    nonisolated private static func queryCompxHIDDevicesWithTrace(useCache: Bool) -> ([DeviceBattery], [String]) {
        var trace: [String] = []
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matchDict: [String: Any] = [
            kIOHIDVendorIDKey: 0x3554
        ]
        IOHIDManagerSetDeviceMatching(manager, matchDict as CFDictionary)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            trace.append("IOHIDManagerCopyDevices returned nil")
            return ([], trace)
        }

        let cache = CollectorCache.shared
        var results: [DeviceBattery] = []
        var seenIDs = Set<String>()

        for device in deviceSet {
            let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
            let usage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
            let maxIn = (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? Int) ?? 0
            let maxOut = (IOHIDDeviceGetProperty(device, kIOHIDMaxOutputReportSizeKey as CFString) as? Int) ?? 0
            let maxFeat = (IOHIDDeviceGetProperty(device, kIOHIDMaxFeatureReportSizeKey as CFString) as? Int) ?? 0

            guard usagePage >= 0xFF00 else { continue }

            let product = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "LAMZU Mouse"
            let pid = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int) ?? 0
            let id = String(format: "compx-3554-%04x", pid)
            guard !seenIDs.contains(id) else { continue }

            let cachedEndpoint = useCache ? cache.compxEndpoint(for: pid) : nil
            if let cachedEndpoint,
               cachedEndpoint.usagePage != usagePage || cachedEndpoint.usage != usage {
                continue
            }

            let canTryCX52850 = (maxOut == 0 || maxOut >= 16)
            let canTryFeature83 = (maxFeat == 0 || maxFeat >= 64)
            guard canTryCX52850 || canTryFeature83 else { continue }

            trace.append(String(format: "Probing %@ (PID=0x%04X, usage=0x%04X/0x%02X, maxIn=%d, maxOut=%d, maxFeat=%d)", product, pid, usagePage, usage, maxIn, maxOut, maxFeat))

            let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard openResult == kIOReturnSuccess else {
                trace.append(String(format: "  IOHIDDeviceOpen failed: 0x%08X", openResult))
                continue
            }
            defer { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }

            let cleanName = product.replacingOccurrences(of: " Receiver", with: "")

            // Method 1: CX52850 17-byte Output/Input Report (0x08, 0x04, ..., 0x49)
            if canTryCX52850 && (cachedEndpoint == nil || cachedEndpoint?.method == .cx52850) {
                if let (battery, isCharging, info) = queryCompxCX52850(device: device, maxIn: maxIn) {
                    trace.append("  CX52850 OK: \(battery)% charging=\(isCharging) (\(info))")
                    seenIDs.insert(id)
                    cache.setCompxEndpoint(CompxEndpoint(usagePage: usagePage, usage: usage, method: .cx52850), for: pid)
                    results.append(DeviceBattery(
                        id: id,
                        name: cleanName,
                        category: .mouse,
                        percentage: battery,
                        transport: "2.4GHz USB",
                        subLevels: BatterySubLevels(),
                        isCharging: isCharging,
                        customSymbol: nil
                    ))
                    continue
                } else {
                    trace.append("  CX52850 no valid battery response")
                }
            }

            // Method 2: Aurora 64-byte Feature Report (00 00 02 02 00 83 ...)
            if canTryFeature83 && (cachedEndpoint == nil || cachedEndpoint?.method == .feature83) {
                if let (battery, isCharging, info) = queryCompxFeature83(device: device) {
                    trace.append("  Feature83 OK: \(battery)% charging=\(isCharging) (\(info))")
                    seenIDs.insert(id)
                    cache.setCompxEndpoint(CompxEndpoint(usagePage: usagePage, usage: usage, method: .feature83), for: pid)
                    results.append(DeviceBattery(
                        id: id,
                        name: cleanName,
                        category: .mouse,
                        percentage: battery,
                        transport: "2.4GHz USB",
                        subLevels: BatterySubLevels(),
                        isCharging: isCharging,
                        customSymbol: nil
                    ))
                } else {
                    trace.append("  Feature83 no valid battery response")
                }
            }
        }

        return (results, trace)
    }

    nonisolated private static func queryCompxCX52850(device: IOHIDDevice, maxIn: Int) -> (Int, Bool, String)? {
        let box = InputReportBox()
        let bufferSize = max(64, maxIn)
        var inputBuffer = [UInt8](repeating: 0, count: bufferSize)

        guard let runLoop = CFRunLoopGetCurrent() else { return nil }
        IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
        defer {
            IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
        }

        let ctx = Unmanaged.passUnretained(box).toOpaque()
        inputBuffer.withUnsafeMutableBufferPointer { buf in
            IOHIDDeviceRegisterInputReportCallback(
                device,
                buf.baseAddress!,
                buf.count,
                { context, _, _, _, reportID, report, reportLength in
                    guard let context, reportLength >= 8 else { return }
                    let target = Unmanaged<InputReportBox>.fromOpaque(context).takeUnretainedValue()
                    let slice = Array(UnsafeBufferPointer(start: report, count: reportLength))
                    if reportID == 0x08 || slice.first == 0x08 {
                        if slice.count >= 2 && (slice[1] == 0x04 || (slice[0] == 0x04 && reportID == 0x08)) {
                            target.bytes = slice
                            CFRunLoopStop(CFRunLoopGetCurrent())
                        }
                    }
                },
                ctx
            )
        }

        var request = [UInt8](repeating: 0, count: 17)
        request[0] = 0x08
        request[1] = 0x04
        request[16] = 0x49

        let setRes = request.withUnsafeBufferPointer { buf in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x08, buf.baseAddress!, buf.count)
        }
        guard setRes == kIOReturnSuccess else {
            return nil
        }

        CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.12, false)

        if let bytes = box.bytes {
            // Check if reportID 0x08 is included at byte 0 or stripped
            let offset = (bytes.first == 0x08) ? 0 : -1
            let batIdx = 6 + offset
            let chgIdx = 7 + offset
            if batIdx >= 0, chgIdx < bytes.count {
                let battery = Int(bytes[batIdx])
                let charging = bytes[chgIdx] != 0
                if (0...100).contains(battery), battery > 0 || charging {
                    return (battery, charging, "input-cb len=\(bytes.count)")
                }
            }
        }

        // Fallback: try synchronous GetReport(Input, 0x08)
        var syncResp = [UInt8](repeating: 0, count: 17)
        var syncLen: CFIndex = syncResp.count
        let getRes = syncResp.withUnsafeMutableBufferPointer { buf in
            IOHIDDeviceGetReport(device, kIOHIDReportTypeInput, 0x08, buf.baseAddress!, &syncLen)
        }
        if getRes == kIOReturnSuccess, syncLen >= 8 {
            let offset = (syncResp.first == 0x08) ? 0 : -1
            let battery = Int(syncResp[6 + offset])
            let charging = syncResp[7 + offset] != 0
            if (0...100).contains(battery), battery > 0 || charging {
                return (battery, charging, "input-get len=\(syncLen)")
            }
        }

        return nil
    }

    nonisolated private static func queryCompxFeature83(device: IOHIDDevice) -> (Int, Bool, String)? {
        var request = [UInt8](repeating: 0, count: 64)
        request[0] = 0x00
        request[1] = 0x00
        request[2] = 0x02
        request[3] = 0x02
        request[4] = 0x00
        request[5] = 0x83

        let setRes = request.withUnsafeBufferPointer { buf in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0, buf.baseAddress!, buf.count)
        }
        guard setRes == kIOReturnSuccess else { return nil }

        usleep(20_000)

        var response = [UInt8](repeating: 0, count: 64)
        var responseLength: CFIndex = response.count
        let getRes = response.withUnsafeMutableBufferPointer { buf in
            IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0, buf.baseAddress!, &responseLength)
        }
        guard getRes == kIOReturnSuccess, responseLength >= 8 else { return nil }

        let isCharging = response[6] != 0
        let battery = Int(response[7])
        guard (0...100).contains(battery), battery > 0 || isCharging else { return nil }
        return (battery, isCharging, "feature-83")
    }

    nonisolated private static func extractBatteryPercent(from props: [String: Any]) -> Int? {
        let directKeys = ["BatteryPercent", "BatteryLevel", "BatteryPercentage", "DeviceBatteryPercent"]
        for key in directKeys {
            if let val = props[key] as? Int {
                return val
            }
            if let val = props[key] as? Double {
                return Int(val.rounded())
            }
        }
        if let current = props["CurrentCapacity"] as? Int,
           let maxCap = props["MaxCapacity"] as? Int,
           maxCap > 0 {
            return Int((Double(current) / Double(maxCap) * 100.0).rounded())
        }
        return nil
    }

    // MARK: - IOPowerSources Reader

    /// Uses `IOPSCopyPowerSourcesByType(kIOPSSourceAll = 0)` so Bluetooth and BLE
    /// accessories (headphones, keyboards, mice) are included alongside UPS devices.
    nonisolated private static func copyAllPowerSourcesBlob() -> CFTypeRef? {
        typealias CopyByTypeFn = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType") {
            let fn = unsafeBitCast(sym, to: CopyByTypeFn.self)
            if let blob = fn(0)?.takeRetainedValue() {
                return blob
            }
        }
        return IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
    }

    private struct PowerSourceGroup {
        let id: String
        var name: String
        var transport: String?
        var accessoryCategory: String?
        var isCharging: Bool = false
        var single: Int?
        var left: Int?
        var right: Int?
        var `case`: Int?
    }

    nonisolated private static func fetchIOPowerSources() -> [DeviceBattery] {
        guard let blob = copyAllPowerSourcesBlob(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return []
        }

        var groups: [String: PowerSourceGroup] = [:]
        var orderedKeys: [String] = []

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }

            let type = (desc[kIOPSTypeKey as String] as? String) ?? ""
            if type == kIOPSInternalBatteryType {
                continue // Skip MacBook internal battery
            }
            if let isPresent = desc[kIOPSIsPresentKey as String] as? Bool, !isPresent {
                continue
            }

            guard let current = desc[kIOPSCurrentCapacityKey as String] as? Int else { continue }
            let maxCap = (desc[kIOPSMaxCapacityKey as String] as? Int) ?? 100
            guard maxCap > 0 else { continue }

            let percentage = max(0, min(100, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
            let name = (desc[kIOPSNameKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Внешнее устройство"
            let transport = desc[kIOPSTransportTypeKey as String] as? String
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let accessoryCategory = desc["Accessory Category"] as? String
            let accessoryID = (desc["Accessory Identifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let partID = (desc["Part Identifier"] as? String)?.lowercased()

            let groupKey: String
            if let accessoryID, !accessoryID.isEmpty {
                groupKey = "acc-\(accessoryID.lowercased())"
            } else if partID == "left" || partID == "right" || partID == "case" {
                groupKey = "iops-name-\(normalizedName(name))"
            } else {
                groupKey = "iops-\((desc[kIOPSPowerSourceIDKey as String] as? Int).map(String.init) ?? normalizedName(name))"
            }

            if groups[groupKey] == nil {
                orderedKeys.append(groupKey)
                groups[groupKey] = PowerSourceGroup(
                    id: groupKey,
                    name: name,
                    transport: transport,
                    accessoryCategory: accessoryCategory
                )
            }

            var group = groups[groupKey]!
            if name.count > group.name.count {
                group.name = name
            }
            if group.transport == nil {
                group.transport = transport
            }
            if group.accessoryCategory == nil {
                group.accessoryCategory = accessoryCategory
            }
            group.isCharging = group.isCharging || isCharging

            switch partID {
            case "left":
                group.left = percentage
            case "right":
                group.right = percentage
            case "case":
                group.case = percentage
            default:
                group.single = percentage
            }
            groups[groupKey] = group
        }

        return orderedKeys.compactMap { key in
            guard let group = groups[key] else { return nil }
            let sub = BatterySubLevels(left: group.left, right: group.right, case: group.case)
            guard let percentage = group.single ?? [group.left, group.right].compactMap({ $0 }).min() ?? group.case else {
                return nil
            }
            let category = classifyDevice(name: group.name, minorType: group.accessoryCategory, usagePage: nil, usage: nil)
            let customSymbol = resolveCustomSymbol(name: group.name, category: category)

            return DeviceBattery(
                id: group.id,
                name: group.name,
                category: category,
                percentage: percentage,
                transport: group.transport,
                subLevels: sub,
                isCharging: group.isCharging,
                customSymbol: customSymbol
            )
        }
    }

    // MARK: - system_profiler SPBluetoothDataType

    nonisolated private static func fetchSystemProfilerBluetoothDevices() -> [DeviceBattery] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let btArray = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return []
        }

        var devices: [DeviceBattery] = []

        for controller in btArray {
            guard let connectedList = controller["device_connected"] as? [[String: Any]] else { continue }
            for entry in connectedList {
                for (deviceName, rawInfo) in entry {
                    guard let info = rawInfo as? [String: Any] else { continue }

                    let mainLevel = parsePercent(info["device_batteryLevelMain"] as? String)
                    let leftLevel = parsePercent(info["device_batteryLevelLeft"] as? String)
                    let rightLevel = parsePercent(info["device_batteryLevelRight"] as? String)
                    let caseLevel = parsePercent(info["device_batteryLevelCase"] as? String)

                    let sub = BatterySubLevels(left: leftLevel, right: rightLevel, case: caseLevel)
                    let effectivePercent: Int? = mainLevel ?? [leftLevel, rightLevel].compactMap { $0 }.min() ?? caseLevel

                    guard let percentage = effectivePercent else { continue }

                    let minorType = info["device_minorType"] as? String
                    let address = info["device_address"] as? String
                    let id = normalizeAddress(address) ?? "bt-\(deviceName.lowercased())"
                    let category = classifyDevice(name: deviceName, minorType: minorType, usagePage: nil, usage: nil)
                    let customSymbol = resolveCustomSymbol(name: deviceName, category: category)

                    devices.append(DeviceBattery(
                        id: id,
                        name: deviceName,
                        category: category,
                        percentage: max(0, min(100, percentage)),
                        transport: "Bluetooth",
                        subLevels: sub,
                        isCharging: false,
                        customSymbol: customSymbol
                    ))
                }
            }
        }

        return devices
    }

    // MARK: - NuPhy Fallback (no battery over 2.4GHz/USB)

    nonisolated private static func buildNuPhyFallbackDevices(from products: [String], knownNames: Set<String>) -> [DeviceBattery] {
        var results: [DeviceBattery] = []
        var seenNames = Set<String>()

        for product in products {
            let isDongle = product.lowercased().contains("dongle")
            let modelName = isDongle
                ? product.replacingOccurrences(of: " Dongle", with: "").trimmingCharacters(in: .whitespaces)
                : product
            let normalized = normalizedName(modelName)
            let isAlreadyKnown = knownNames.contains {
                $0 == normalized || $0.hasPrefix(normalized + "-") || $0.hasPrefix(normalized + " ")
            }
            guard !normalized.isEmpty, !isAlreadyKnown, !seenNames.contains(normalized) else {
                continue
            }
            seenNames.insert(normalized)

            let category = classifyDevice(name: modelName, minorType: nil, usagePage: nil, usage: nil)
            results.append(DeviceBattery(
                id: "nuphy-nobatt-\(normalized)",
                name: modelName,
                category: category == .other ? .keyboard : category,
                percentage: 0,
                transport: isDongle ? "2.4GHz USB" : "USB",
                subLevels: BatterySubLevels(),
                isCharging: false,
                customSymbol: nil,
                isPercentageKnown: false,
                statusNote: isDongle
                    ? "Заряд по 2,4 ГГц не передаётся. Включите Bluetooth (FN + 1/2/3) — появится процент."
                    : "Заряд по проводу не передаётся. Включите Bluetooth (FN + 1/2/3) — появится процент."
            ))
        }

        return results
    }

    // MARK: - Helpers

    nonisolated private static func normalizedName(_ name: String) -> String {
        name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func parsePercent(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let digits = raw.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(digits)
    }

    nonisolated private static func normalizeAddress(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.lowercased().replacingOccurrences(of: "-", with: ":")
    }

    nonisolated static func classifyDevice(
        name: String,
        minorType: String?,
        usagePage: Int?,
        usage: Int?
    ) -> DeviceCategory {
        let lowerName = name.lowercased()
        let lowerMinor = minorType?.lowercased() ?? ""

        if lowerMinor.contains("headphone") || lowerMinor.contains("headset") || lowerMinor.contains("earbud") || lowerMinor.contains("audio") {
            return .headphones
        }
        if lowerMinor.contains("mouse") { return .mouse }
        if lowerMinor.contains("keyboard") { return .keyboard }
        if lowerMinor.contains("trackpad") { return .trackpad }
        if lowerMinor.contains("gamepad") || lowerMinor.contains("joystick") || lowerMinor.contains("gamecontroller") { return .gamepad }

        // HID UsagePage 1 (Generic Desktop): 2 = Mouse, 6 = Keyboard, 5 = Gamepad
        if usagePage == 1 {
            if usage == 2 { return .mouse }
            if usage == 6 { return .keyboard }
            if usage == 5 || usage == 4 { return .gamepad }
        }

        if lowerName.contains("airpods") || lowerName.contains("beats") ||
            lowerName.contains("headphone") || lowerName.contains("headset") ||
            lowerName.contains("earbud") || lowerName.contains("earphone") ||
            lowerName.contains("buds") || lowerName.contains("nothing ear") ||
            lowerName.contains("wh-1000") || lowerName.contains("wf-1000") ||
            lowerName.contains("quietcomfort") || lowerName.contains("momentum") ||
            lowerName.contains("marshall") || lowerName.contains("major") ||
            lowerName.contains("soundcore") || lowerName.contains("jabra") {
            return .headphones
        }
        if lowerName.contains("trackpad") { return .trackpad }
        if lowerName.contains("mouse") || lowerName.contains("mx master") || lowerName.contains("mx anywhere") || lowerName.contains("deathadder") || lowerName.contains("viper") {
            return .mouse
        }
        if lowerName.contains("keyboard") || lowerName.contains("keychron") || lowerName.contains("mx keys") || lowerName.contains("hhkb") || lowerName.contains("nuphy") {
            return .keyboard
        }
        if lowerName.contains("controller") || lowerName.contains("dualsense") || lowerName.contains("xbox") {
            return .gamepad
        }

        return .other
    }

    nonisolated static func resolveCustomSymbol(name: String, category: DeviceCategory) -> String? {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods.gen3" }
        return nil
    }

    nonisolated static func generateDiagnosticsReport() -> String {
        var lines: [String] = ["=== BatteryTray Diagnostics ==="]

        // 1. IOHIDDevice list
        lines.append("\n[IOHIDDevice]")
        if let matching = IOServiceMatching("IOHIDDevice") {
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    defer {
                        IOObjectRelease(service)
                        service = IOIteratorNext(iterator)
                    }
                    var propsRef: Unmanaged<CFMutableDictionary>?
                    guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                          let props = propsRef?.takeRetainedValue() as? [String: Any] else { continue }

                    let product = (props["Product"] as? String) ?? "-"
                    let mfg = (props["Manufacturer"] as? String) ?? "-"
                    let vid = (props["VendorID"] as? Int).map { String(format: "0x%04X", $0) } ?? "-"
                    let pid = (props["ProductID"] as? Int).map { String(format: "0x%04X", $0) } ?? "-"
                    let transport = (props["Transport"] as? String) ?? "-"
                    let up = (props["PrimaryUsagePage"] as? Int).map { String(format: "0x%02X", $0) } ?? "-"
                    let u = (props["PrimaryUsage"] as? Int).map { String(format: "0x%02X", $0) } ?? "-"
                    let batteryKeys = props.keys.filter {
                        let l = $0.lowercased()
                        return l.contains("batt") || l.contains("power") || l.contains("charg") || l.contains("cap")
                    }.sorted()
                    let batterySummary = batteryKeys.map { "\($0)=\(props[$0] ?? "")" }.joined(separator: ", ")

                    lines.append("• \(product) | mfg=\(mfg) | VID=\(vid) PID=\(pid) | \(transport) | usage=\(up)/\(u)" + (batterySummary.isEmpty ? "" : " | {\(batterySummary)}"))
                }
            }
        }

        // 2. IOPowerSources
        lines.append("\n[IOPowerSources]")
        if let blob = copyAllPowerSourcesBlob(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] {
                    lines.append("• \(desc)")
                }
            }
        }

        // 3. Bluetooth GATT Battery
        lines.append("\n[Bluetooth GATT Battery]")
        let bleDevices = BluetoothBatteryReader.fetchDevices()
        lines.append(contentsOf: bleDevices.isEmpty
            ? ["• none"]
            : bleDevices.map { "• \($0.name): \($0.percentage)% (\($0.transport ?? "-"))" })

        // 4. CompX Probe Trace
        lines.append("\n[CompX 0x3554 Probe]")
        let (_, compxTrace) = queryCompxHIDDevicesWithTrace(useCache: false)
        lines.append(contentsOf: compxTrace.isEmpty ? ["• none"] : compxTrace.map { "• \($0)" })

        return lines.joined(separator: "\n")
    }

    static let demoDevices: [DeviceBattery] = [
        DeviceBattery(
            id: "demo-mouse",
            name: "Magic Mouse",
            category: .mouse,
            percentage: 84,
            transport: "Bluetooth",
            subLevels: BatterySubLevels(),
            isCharging: false,
            customSymbol: nil
        ),
        DeviceBattery(
            id: "demo-keyboard",
            name: "Magic Keyboard",
            category: .keyboard,
            percentage: 62,
            transport: "Bluetooth",
            subLevels: BatterySubLevels(),
            isCharging: false,
            customSymbol: nil
        ),
        DeviceBattery(
            id: "demo-airpods",
            name: "AirPods Pro",
            category: .headphones,
            percentage: 45,
            transport: "Bluetooth",
            subLevels: BatterySubLevels(left: 45, right: 50, case: 92),
            isCharging: false,
            customSymbol: "airpodspro"
        )
    ]
}
