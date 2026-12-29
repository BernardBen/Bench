import Foundation
import IOKit
import IOKit.hid

// MARK: - Pure Logitech HID++ 2.0 Codec (Testable, Zero I/O)

struct LogitechHIDPPEnvelope: Equatable, Sendable {
    let slot: UInt8
    let feature: UInt8
    let subID: UInt8
    let payload: [UInt8]
}

struct LogitechHIDPPBatteryReading: Equatable, Sendable {
    let percent: Int?
    let isCharging: Bool
    let isFull: Bool
}

enum LogitechHIDPPCodec {
    static let vendorID = 0x046D
    static let hidppUsagePage = 0xFF00
    static let shortReportID: UInt8 = 0x10
    static let longReportID: UInt8 = 0x11
    static let errorFeature: UInt8 = 0x8F

    static func subID(function: UInt8) -> UInt8 {
        (function << 4) | 0x0D
    }

    static func shortQuery(slot: UInt8, feature: UInt8, function: UInt8, params: [UInt8] = []) -> [UInt8] {
        var packet: [UInt8] = [shortReportID, slot, feature, subID(function: function), 0, 0, 0]
        for (idx, value) in params.prefix(3).enumerated() {
            packet[4 + idx] = value
        }
        return packet
    }

    static func parseEnvelope(reportID: UInt32, bytes raw: [UInt8]) -> LogitechHIDPPEnvelope? {
        guard reportID == UInt32(shortReportID) || reportID == UInt32(longReportID) else { return nil }
        var data = raw
        if let first = data.first, UInt32(first) == reportID {
            data.removeFirst()
        }
        let minPayload = reportID == UInt32(shortReportID) ? 6 : 19
        guard data.count >= minPayload else { return nil }
        return LogitechHIDPPEnvelope(
            slot: data[0],
            feature: data[1],
            subID: data[2],
            payload: Array(data.dropFirst(3))
        )
    }

    static func isErrorFrame(_ envelope: LogitechHIDPPEnvelope, slot: UInt8, subID: UInt8) -> Bool {
        envelope.slot == slot && envelope.feature == errorFeature && envelope.payload.first == subID
    }

    /// Decodes HID++ 2.0 feature `0x1000` (Battery Status) or `0x1004` (Unified Battery).
    /// Status codes: 0 discharging, 1 charging, 2 charging nearly full, 3 full, 4 slow charging, 5..7 error.
    static func decodeBattery(payload: [UInt8], featureID: UInt16) -> LogitechHIDPPBatteryReading? {
        guard payload.count >= 3, featureID == 0x1000 || featureID == 0x1004 else { return nil }
        let level = payload[0]
        let status = payload[2]
        guard level <= 100, status < 5 else { return nil }

        let charging = (status == 1 || status == 2 || status == 4)
        let full = (status == 3)

        if featureID == 0x1000 && level == 0 {
            // 0x1000 firmware (e.g. MX Anywhere 2S) reports level=0 while plugged in and charging.
            guard charging || full else { return nil }
            return LogitechHIDPPBatteryReading(percent: full ? 100 : nil, isCharging: charging, isFull: full)
        }
        if featureID == 0x1004 && level == 0 && payload[1] != 0 {
            guard charging || full else { return nil }
            return LogitechHIDPPBatteryReading(percent: full ? 100 : nil, isCharging: charging, isFull: full)
        }
        return LogitechHIDPPBatteryReading(percent: Int(level), isCharging: charging, isFull: full)
    }

    static func deviceKind(forHIDPPType type: UInt8, fallbackName: String) -> BluetoothDeviceKind {
        switch type {
        case 0, 2: return .keyboard // keyboard, numpad
        case 3, 5: return .mouse    // mouse, trackball
        case 4: return .trackpad
        default: return BluetoothDeviceKind.infer(minorType: nil, hidUsage: nil, name: fallbackName)
        }
    }

    /// Strips verbose Logitech firmware marketing prefixes (e.g. "Wireless Mobile Mouse MX Anywhere 2S" -> "MX Anywhere 2S").
    static func shortDisplayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = [
            "Wireless Mobile Mouse ",
            "Wireless Touch Keyboard ",
            "Wireless Solar Keyboard ",
            "Wireless Illuminated Keyboard ",
            "Wireless Gaming Mouse ",
            "Wireless Gaming Keyboard ",
            "Wireless Trackball ",
            "Wireless Mouse ",
            "Wireless Keyboard ",
            "Bluetooth Mouse ",
            "Bluetooth Keyboard ",
            "Logitech "
        ]
        var result = trimmed
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes {
                if result.lowercased().hasPrefix(prefix.lowercased()) {
                    let candidate = String(result.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !candidate.isEmpty {
                        result = candidate
                        changed = true
                        break
                    }
                }
            }
        }
        return result
    }
}

/// Receiver-scoped grace cache so a wireless Logitech mouse/keyboard that briefly enters
/// sleep mode (causing a single HID++ query timeout) does not flicker out of the menu while
/// its USB receiver remains physically attached.
struct LogitechHIDPPDeviceCache {
    struct Entry {
        let device: BluetoothBatteryDevice
        let lastSeenAt: Date
    }

    private(set) var entriesByReceiver: [String: [String: Entry]] = [:]
    let graceInterval: TimeInterval

    init(graceInterval: TimeInterval = 1200) {
        self.graceInterval = graceInterval
    }

    mutating func reconcile(
        activeReceiverKeys: Set<String>,
        liveByReceiver: [String: [BluetoothBatteryDevice]],
        now: Date
    ) -> [BluetoothBatteryDevice] {
        // Immediately drop entries for unplugged receivers.
        entriesByReceiver = entriesByReceiver.filter { activeReceiverKeys.contains($0.key) }

        var resolved: [BluetoothBatteryDevice] = []
        for receiverKey in activeReceiverKeys.sorted() {
            var receiverMap = entriesByReceiver[receiverKey] ?? [:]
            let liveDevices = liveByReceiver[receiverKey] ?? []
            var liveIDs = Set<String>()

            for device in liveDevices {
                receiverMap[device.id] = Entry(device: device, lastSeenAt: now)
                liveIDs.insert(device.id)
                resolved.append(device)
            }

            // Retain recently seen sleeping devices on the same attached receiver within graceInterval.
            for (deviceID, entry) in receiverMap where !liveIDs.contains(deviceID) {
                if now.timeIntervalSince(entry.lastSeenAt) <= graceInterval {
                    resolved.append(entry.device)
                } else {
                    receiverMap.removeValue(forKey: deviceID)
                }
            }

            if receiverMap.isEmpty {
                entriesByReceiver.removeValue(forKey: receiverKey)
            } else {
                entriesByReceiver[receiverKey] = receiverMap
            }
        }
        return resolved
    }
}

// MARK: - Live Reader (Direct IOService 0xFF00 Vendor Interface — Zero Input Monitoring)

final class LogitechHIDPPBatteryReader: @unchecked Sendable {
    static let shared = LogitechHIDPPBatteryReader()

    private let lock = NSLock()
    private var lastKnownPercentByID: [String: Int] = [:]
    private var deviceCache = LogitechHIDPPDeviceCache()

    private final class ReplyCollector {
        var frames: [LogitechHIDPPEnvelope] = []
    }

    func fetchDevices() -> [BluetoothBatteryDevice] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching(kIOHIDDeviceKey),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var liveByReceiver: [String: [BluetoothBatteryDevice]] = [:]
        var seenReceiverKeys = Set<String>()

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else { continue }
            let vid = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? 0
            let usagePage = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
            // Strictly open only Logitech's Vendor-Defined HID++ interface (0xFF00).
            // Never opens Keyboard/Mouse usage page 0x01, requiring zero Input Monitoring permission.
            guard vid == LogitechHIDPPCodec.vendorID, usagePage == LogitechHIDPPCodec.hidppUsagePage else {
                continue
            }

            let pid = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
            let locationID = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int ?? 0
            let receiverKey = String(format: "%04x:%04x:%x", vid, pid, locationID)
            guard seenReceiverKeys.insert(receiverKey).inserted else { continue }

            liveByReceiver[receiverKey] = probeReceiver(device, receiverKey: receiverKey)
        }

        return lock.withLock {
            deviceCache.reconcile(
                activeReceiverKeys: seenReceiverKeys,
                liveByReceiver: liveByReceiver,
                now: Date()
            )
        }
    }

    private func probeReceiver(_ device: IOHIDDevice, receiverKey: String) -> [BluetoothBatteryDevice] {
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return []
        }
        defer { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }

        let collector = ReplyCollector()
        let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        defer { reportBuffer.deallocate() }

        let context = Unmanaged.passUnretained(collector).toOpaque()
        guard let runLoop = CFRunLoopGetCurrent() else { return [] }
        let mode = CFRunLoopMode("com.ben.bench.hidpp" as CFString)

        IOHIDDeviceRegisterInputReportCallback(
            device,
            reportBuffer,
            64,
            { ctx, _, _, _, reportID, report, reportLength in
                guard let ctx, reportLength > 0 else { return }
                let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                if let env = LogitechHIDPPCodec.parseEnvelope(reportID: reportID, bytes: bytes) {
                    Unmanaged<ReplyCollector>.fromOpaque(ctx).takeUnretainedValue().frames.append(env)
                }
            },
            context
        )
        IOHIDDeviceScheduleWithRunLoop(device, runLoop, mode.rawValue)
        defer {
            IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, nil, nil)
            IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, mode.rawValue)
        }

        func exchange(slot: UInt8, feature: UInt8, function: UInt8, params: [UInt8] = [], timeout: TimeInterval = 0.24) -> [UInt8]? {
            collector.frames.removeAll(keepingCapacity: true)
            let sub = LogitechHIDPPCodec.subID(function: function)
            let packet = LogitechHIDPPCodec.shortQuery(slot: slot, feature: feature, function: function, params: params)
            let ret = packet.withUnsafeBufferPointer { buf in
                IOHIDDeviceSetReport(
                    device,
                    kIOHIDReportTypeOutput,
                    CFIndex(LogitechHIDPPCodec.shortReportID),
                    buf.baseAddress!,
                    buf.count
                )
            }
            guard ret == kIOReturnSuccess else { return nil }

            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                CFRunLoopRunInMode(mode, 0.015, false)
                for env in collector.frames {
                    if LogitechHIDPPCodec.isErrorFrame(env, slot: slot, subID: sub) {
                        return nil
                    }
                    if env.slot == slot && env.feature == feature && env.subID == sub {
                        return env.payload
                    }
                }
            }
            return nil
        }

        func featureIndex(slot: UInt8, featureID: UInt16) -> UInt8? {
            let params: [UInt8] = [UInt8(featureID >> 8), UInt8(featureID & 0xFF), 0]
            guard let resp = exchange(slot: slot, feature: 0, function: 0, params: params),
                  let idx = resp.first, idx != 0 else {
                return nil
            }
            return idx
        }

        var devices: [BluetoothBatteryDevice] = []
        for slot: UInt8 in 1...6 {
            // Query battery feature first (0x1004 Unified Battery, then 0x1000 Battery Status).
            // Retry once if the wireless device briefly missed the first packet due to sleep/report collision.
            var batteryReading: LogitechHIDPPBatteryReading?
            for _ in 0..<2 where batteryReading == nil {
                if let idx1004 = featureIndex(slot: slot, featureID: 0x1004),
                   let payload = exchange(slot: slot, feature: idx1004, function: 1),
                   let decoded = LogitechHIDPPCodec.decodeBattery(payload: payload, featureID: 0x1004) {
                    batteryReading = decoded
                } else if let idx1000 = featureIndex(slot: slot, featureID: 0x1000),
                          let payload = exchange(slot: slot, feature: idx1000, function: 0),
                          let decoded = LogitechHIDPPCodec.decodeBattery(payload: payload, featureID: 0x1000) {
                    batteryReading = decoded
                }
            }

            guard let batteryReading else { continue }

            // Resolve device name and type via feature 0x0005.
            var name = "Logitech 2.4G (\(slot))"
            var kind: BluetoothDeviceKind = .mouse
            if let nameIdx = featureIndex(slot: slot, featureID: 0x0005) {
                if let lenResp = exchange(slot: slot, feature: nameIdx, function: 0),
                   let totalLen = lenResp.first, totalLen > 0, totalLen <= 64 {
                    var bytes: [UInt8] = []
                    while bytes.count < Int(totalLen) {
                        guard let chunk = exchange(slot: slot, feature: nameIdx, function: 1, params: [UInt8(bytes.count)]) else {
                            break
                        }
                        let remaining = Int(totalLen) - bytes.count
                        bytes.append(contentsOf: chunk.prefix(remaining))
                        if chunk.isEmpty { break }
                    }
                    if let decodedName = String(bytes: bytes, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !decodedName.isEmpty {
                        name = LogitechHIDPPCodec.shortDisplayName(decodedName)
                    }
                }
                if let typeResp = exchange(slot: slot, feature: nameIdx, function: 2),
                   let rawType = typeResp.first {
                    kind = LogitechHIDPPCodec.deviceKind(forHIDPPType: rawType, fallbackName: name)
                } else {
                    kind = BluetoothDeviceKind.infer(minorType: nil, hidUsage: nil, name: name)
                }
            }

            let deviceID = "hidpp:\(receiverKey):\(slot)"
            let resolvedPercent: Int? = lock.withLock {
                if let p = batteryReading.percent {
                    lastKnownPercentByID[deviceID] = p
                    return p
                }
                return lastKnownPercentByID[deviceID]
            }

            let reading = BluetoothBatteryReading(
                main: resolvedPercent,
                isCharging: batteryReading.isCharging
            )
            devices.append(BluetoothBatteryDevice(
                id: deviceID,
                name: name,
                address: nil,
                kind: kind,
                reading: reading
            ))
        }

        return devices
    }
}
