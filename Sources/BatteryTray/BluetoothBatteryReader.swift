import Foundation
import CoreBluetooth

/// Reads the GATT Battery Level (0x2A19) from peripherals already connected to macOS.
/// `system_profiler` does not expose battery for every third-party BLE keyboard
/// (e.g. NuPhy Air75 V2), so this acts as an additional data source.
final class BluetoothBatteryReader: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private static let shared = BluetoothBatteryReader()
    private static var batteryServiceUUID: CBUUID { CBUUID(string: "180F") }
    private static var batteryLevelUUID: CBUUID { CBUUID(string: "2A19") }

    private let operationLock = NSLock()
    private let queue = DispatchQueue(label: "local.pavel.BatteryTray.bluetooth", qos: .utility)

    private var central: CBCentralManager?
    private var stateReadySemaphore: DispatchSemaphore?
    private var readSemaphore: DispatchSemaphore?
    private var pendingPeripherals: [CBPeripheral] = []
    private var names: [UUID: String] = [:]
    private var levels: [UUID: Int] = [:]
    private var readFinished = true

    private override init() {
        super.init()
    }

    /// Returns UUIDs of currently system-connected BLE peripherals exposing Battery Service (0x180F)
    /// without initiating any GATT connection or waking the radio.
    nonisolated static func connectedPeripheralIDs() -> Set<UUID> {
        shared.queryConnectedIDs()
    }

    nonisolated static func fetchDevices(
        skipNormalizedNames: Set<String> = [],
        timeout: TimeInterval = 1.5
    ) -> [DeviceBattery] {
        shared.runFetch(skipNormalizedNames: skipNormalizedNames, timeout: timeout)
    }

    private func ensureCentralReady() -> CBCentralManager? {
        var waitSemaphore: DispatchSemaphore?
        let manager: CBCentralManager = queue.sync {
            if let existing = central {
                if existing.state == .unknown {
                    let sem = DispatchSemaphore(value: 0)
                    stateReadySemaphore = sem
                    waitSemaphore = sem
                }
                return existing
            }
            let sem = DispatchSemaphore(value: 0)
            stateReadySemaphore = sem
            waitSemaphore = sem
            let created = CBCentralManager(
                delegate: self,
                queue: queue,
                options: [CBCentralManagerOptionShowPowerAlertKey: false]
            )
            central = created
            return created
        }

        if let waitSemaphore {
            _ = waitSemaphore.wait(timeout: .now() + 1.5)
            queue.sync {
                if stateReadySemaphore === waitSemaphore {
                    stateReadySemaphore = nil
                }
            }
        }

        let isPoweredOn = queue.sync { manager.state == .poweredOn }
        return isPoweredOn ? manager : nil
    }

    private func queryConnectedIDs() -> Set<UUID> {
        operationLock.lock()
        defer { operationLock.unlock() }

        guard let central = ensureCentralReady() else { return [] }
        return queue.sync {
            let retrieved = central.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID])
            return Set(retrieved.map(\.identifier))
        }
    }

    private func runFetch(skipNormalizedNames: Set<String>, timeout: TimeInterval) -> [DeviceBattery] {
        operationLock.lock()
        defer { operationLock.unlock() }

        guard let central = ensureCentralReady() else { return [] }

        let semaphore: DispatchSemaphore? = queue.sync {
            // System-connected BLE peripherals report state == .disconnected to a CBCentralManager
            // until we explicitly call central.connect(_:).
            let retrieved = central.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID])
            let candidates = retrieved.filter { peripheral in
                let rawName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !rawName.isEmpty else { return true }
                return !skipNormalizedNames.contains(rawName.lowercased())
            }

            guard !candidates.isEmpty else {
                return nil
            }

            names.removeAll(keepingCapacity: true)
            levels.removeAll(keepingCapacity: true)
            pendingPeripherals = candidates
            readFinished = false

            let sem = DispatchSemaphore(value: 0)
            readSemaphore = sem

            for peripheral in candidates {
                let name = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                names[peripheral.identifier] = name.isEmpty ? "Bluetooth устройство" : name
                peripheral.delegate = self
                if peripheral.state == .connected {
                    peripheral.discoverServices([Self.batteryServiceUUID])
                } else {
                    central.connect(peripheral, options: nil)
                }
            }
            return sem
        }

        guard let semaphore else {
            return []
        }

        _ = semaphore.wait(timeout: .now() + timeout)

        let snapshot: [(UUID, String, Int)] = queue.sync {
            // Cancel any remaining temporary peripheral links if timeout elapsed.
            for peripheral in pendingPeripherals {
                if peripheral.state == .connected || peripheral.state == .connecting {
                    central.cancelPeripheralConnection(peripheral)
                }
            }
            pendingPeripherals.removeAll()
            readFinished = true
            readSemaphore = nil

            return names.compactMap { identifier, name in
                levels[identifier].map { (identifier, name, $0) }
            }
        }

        return snapshot.map { identifier, name, level in
            let category = BatteryMonitor.classifyDevice(name: name, minorType: nil, usagePage: nil, usage: nil)
            return DeviceBattery(
                id: "ble-\(identifier.uuidString)",
                name: name,
                category: category,
                percentage: max(0, min(100, level)),
                transport: "Bluetooth LE",
                subLevels: BatterySubLevels(),
                isCharging: false,
                customSymbol: BatteryMonitor.resolveCustomSymbol(name: name, category: category)
            )
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .unknown {
            stateReadySemaphore?.signal()
            stateReadySemaphore = nil
        }
        if central.state != .poweredOn && !readFinished {
            finishRead()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !readFinished else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverServices([Self.batteryServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        peripheralFinished(peripheral)
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !readFinished,
              error == nil,
              let service = peripheral.services?.first(where: { $0.uuid == Self.batteryServiceUUID }) else {
            peripheralFinished(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.batteryLevelUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard !readFinished,
              error == nil,
              let characteristic = service.characteristics?.first(where: { $0.uuid == Self.batteryLevelUUID }) else {
            peripheralFinished(peripheral)
            return
        }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if !readFinished,
           characteristic.uuid == Self.batteryLevelUUID,
           error == nil,
           let value = characteristic.value?.first {
            levels[peripheral.identifier] = Int(value)
        }
        peripheralFinished(peripheral)
    }

    // MARK: - Completion

    private func peripheralFinished(_ peripheral: CBPeripheral) {
        if peripheral.state == .connected || peripheral.state == .connecting {
            central?.cancelPeripheralConnection(peripheral)
        }
        pendingPeripherals.removeAll { $0 == peripheral }
        if pendingPeripherals.isEmpty {
            finishRead()
        }
    }

    private func finishRead() {
        guard !readFinished else { return }
        readFinished = true
        readSemaphore?.signal()
        readSemaphore = nil
    }
}
