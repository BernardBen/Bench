import Foundation
import IOKit

protocol BluetoothBatteryProbing: Sendable {
    func fetchDevices() async -> [BluetoothBatteryDevice]
}

final class LiveBluetoothBatteryProvider: BluetoothBatteryProbing, @unchecked Sendable {
    private let cacheLock = NSLock()
    private var lastPmset: (entries: [PmsetBatteryEntry], updatedAt: Date)?
    private var lastSystemProfiler: (entries: [SPBluetoothDeviceEntry], updatedAt: Date)?
    private let timeoutFallbackWindow: TimeInterval = 60

    func fetchDevices() async -> [BluetoothBatteryDevice] {
        async let pmsetRaw = Task.detached(priority: .utility) {
            Self.runCommand("/usr/bin/pmset", arguments: ["-g", "accps"], timeout: 3.0)
                .flatMap { String(data: $0, encoding: .utf8) }
        }.value

        async let spRaw = Task.detached(priority: .utility) {
            Self.runCommand("/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"], timeout: 4.5)
        }.value

        async let iokitEntries = Task.detached(priority: .utility) {
            Self.readIOKitBluetoothHIDEntries()
        }.value

        async let logitechDevices = Task.detached(priority: .utility) {
            LogitechHIDPPBatteryReader.shared.fetchDevices()
        }.value

        let (pmsetText, spData, iokit, logitech) = await (pmsetRaw, spRaw, iokitEntries, logitechDevices)
        let now = Date()

        let pmsetEntries: [PmsetBatteryEntry] = cacheLock.withLock {
            if let pmsetText {
                let parsed = PmsetAccessoryParser.parse(pmsetText)
                lastPmset = (parsed, now)
                return parsed
            }
            if let cached = lastPmset, now.timeIntervalSince(cached.updatedAt) <= timeoutFallbackWindow {
                return cached.entries
            }
            return []
        }

        let spEntries: [SPBluetoothDeviceEntry] = cacheLock.withLock {
            if let spData {
                let parsed = SystemProfilerBluetoothParser.parse(spData)
                lastSystemProfiler = (parsed, now)
                return parsed
            }
            if let cached = lastSystemProfiler, now.timeIntervalSince(cached.updatedAt) <= timeoutFallbackWindow {
                return cached.entries
            }
            return []
        }

        var merged = BluetoothBatteryMerger.merge(
            connectedBT: spEntries,
            pmset: pmsetEntries,
            iokit: iokit
        )

        // Append Logitech 2.4GHz Unifying/Bolt devices read via Vendor HID++ 2.0 (0xFF00).
        let existingNames = Set(merged.map { BluetoothBatteryMerger.normalizeName($0.name) })
        for dev in logitech {
            let norm = BluetoothBatteryMerger.normalizeName(dev.name)
            if !existingNames.contains(norm) {
                merged.append(dev)
            }
        }
        merged.sort {
            if $0.kind.sortOrder != $1.kind.sortOrder {
                return $0.kind.sortOrder < $1.kind.sortOrder
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return merged
    }

    private static func readIOKitBluetoothHIDEntries() -> [IOKitBluetoothEntry] {
        var entries: [IOKitBluetoothEntry] = []
        var seenKeys = Set<String>()

        for className in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
            var iterator: io_iterator_t = 0
            guard let matching = IOServiceMatching(className),
                  IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let props = propsRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }

                let transport = props["Transport"] as? String ?? ""
                // Strictly include Bluetooth / BLE transports; ignore USB, SPI, 2.4GHz dongles.
                guard transport.localizedCaseInsensitiveContains("bluetooth") else { continue }
                guard let percent = BatteryPercentageParser.read(props["BatteryPercent"]) else { continue }

                let rawName = (props["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !rawName.isEmpty else { continue }

                let address = props["DeviceAddress"] as? String
                let primaryUsage = (props["PrimaryUsage"] as? NSNumber)?.intValue
                let dedupKey = BluetoothBatteryMerger.normalizeAddress(address)
                    ?? BluetoothBatteryMerger.normalizeName(rawName)
                guard seenKeys.insert(dedupKey).inserted else { continue }

                entries.append(IOKitBluetoothEntry(
                    name: rawName,
                    address: address,
                    percent: percent,
                    primaryUsage: primaryUsage
                ))
            }
        }

        return entries
    }

    private static func runCommand(_ launchPath: String, arguments: [String], timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            done.signal()
        }

        do {
            try process.run()
        } catch {
            return nil
        }

        let readerHandle = pipe.fileHandleForReading
        var outputData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outputData = readerHandle.readDataToEndOfFile()
            readGroup.leave()
        }

        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return nil
        }
        _ = readGroup.wait(timeout: .now() + 1.0)
        return process.terminationStatus == 0 ? outputData : nil
    }
}
