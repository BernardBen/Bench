import Foundation
import CoreFoundation

/// Accepts only whole numbers in 0...100 (rejects Booleans, floats, strings, and out-of-range values).
enum BatteryPercentageParser {
    static func read(_ property: Any?) -> Int? {
        guard let number = property as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(exactly: number.doubleValue),
              (0...100).contains(value) else { return nil }
        return value
    }
}

enum BluetoothDeviceKind: String, Codable, Equatable, CaseIterable {
    case headphones
    case keyboard
    case mouse
    case trackpad
    case gamepad
    case speaker
    case other

    var title: String {
        switch self {
        case .headphones: return "蓝牙耳机"
        case .keyboard: return "蓝牙键盘"
        case .mouse: return "蓝牙鼠标"
        case .trackpad: return "触控板"
        case .gamepad: return "游戏手柄"
        case .speaker: return "蓝牙音箱"
        case .other: return "蓝牙设备"
        }
    }

    var sortOrder: Int {
        switch self {
        case .headphones: return 0
        case .keyboard: return 1
        case .mouse: return 2
        case .trackpad: return 3
        case .gamepad: return 4
        case .speaker: return 5
        case .other: return 6
        }
    }

    func symbol(hasEarbudParts: Bool) -> String {
        switch self {
        case .headphones: return hasEarbudParts ? "airpodspro" : "headphones"
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .trackpad: return "rectangle.dashed"
        case .gamepad: return "gamecontroller"
        case .speaker: return "hifispeaker"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }

    static func infer(minorType: String?, hidUsage: Int?, name: String) -> BluetoothDeviceKind {
        if let minor = minorType?.lowercased(), !minor.isEmpty {
            if minor.contains("headphone") || minor.contains("headset") || minor.contains("earbud") {
                return .headphones
            }
            if minor.contains("speaker") || minor.contains("audio") {
                return .speaker
            }
            if minor.contains("keyboard") {
                return .keyboard
            }
            if minor.contains("mouse") {
                return .mouse
            }
            if minor.contains("trackpad") {
                return .trackpad
            }
            if minor.contains("gamepad") || minor.contains("joystick") || minor.contains("game") {
                return .gamepad
            }
        }

        if let usage = hidUsage {
            switch usage {
            case 6: return .keyboard
            case 2: return .mouse
            case 11, 13: return .trackpad
            case 4, 5: return .gamepad
            default: break
            }
        }

        let lower = name.lowercased()
        if lower.contains("airpods") || lower.contains("buds") || lower.contains("headphone")
            || lower.contains("earbud") || lower.contains("wh-") || lower.contains("qc") {
            return .headphones
        }
        if lower.contains("trackpad") || lower.contains("触控板") {
            return .trackpad
        }
        if lower.contains("keyboard") || lower.contains("v98") || lower.contains("k380")
            || lower.contains("keychron") || lower.contains("hhkb") || lower.contains("nuphy") || lower.contains("键盘") {
            return .keyboard
        }
        if lower.contains("mouse") || lower.contains("anywhere") || lower.contains("master")
            || lower.contains("viper") || lower.contains("superlight") || lower.contains("鼠标") {
            return .mouse
        }
        if lower.contains("controller") || lower.contains("gamepad") || lower.contains("xbox")
            || lower.contains("dualsense") || lower.contains("手柄") {
            return .gamepad
        }
        if lower.contains("homepod") || lower.contains("speaker") || lower.contains("soundlink")
            || lower.contains("音箱") {
            return .speaker
        }
        return .other
    }
}

struct BluetoothBatteryReading: Equatable, Codable {
    var main: Int?
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var isCharging: Bool = false

    var hasEarbudParts: Bool {
        left != nil || right != nil || caseLevel != nil
    }

    var hasAnyLevel: Bool {
        main != nil || left != nil || right != nil || caseLevel != nil
    }

    var lowestLevel: Int? {
        if hasEarbudParts {
            // Case can be 0 when buds are out and case battery isn't actively connected, or empty.
            let budLevels = [left, right].compactMap { $0 }
            let all = budLevels.isEmpty ? [caseLevel].compactMap { $0 } : budLevels + ([caseLevel].compactMap { $0 })
            return all.min() ?? main
        }
        return main
    }

    var primaryPercentage: Int? {
        if let main { return main }
        let parts = [left, right].compactMap { $0 }
        if !parts.isEmpty {
            return parts.min()
        }
        return caseLevel
    }

    var compactMenuLabel: String {
        if hasEarbudParts {
            var pieces: [String] = []
            if let left { pieces.append("左 \(left)%") }
            if let right { pieces.append("右 \(right)%") }
            if let caseLevel { pieces.append("盒 \(caseLevel)%") }
            return pieces.joined(separator: " · ")
        }
        if let main {
            return "\(main)%"
        }
        if isCharging {
            return "充电中"
        }
        return ""
    }
}

struct BluetoothBatteryDevice: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let address: String?
    let kind: BluetoothDeviceKind
    let reading: BluetoothBatteryReading

    func isLowBattery(threshold: Int) -> Bool {
        guard let level = reading.lowestLevel else { return false }
        return !reading.isCharging && level <= threshold
    }
}

struct PmsetBatteryEntry: Equatable {
    let name: String
    let percent: Int
    let isCharging: Bool
}

enum PmsetAccessoryParser {
    static func parse(_ output: String) -> [PmsetBatteryEntry] {
        var result: [PmsetBatteryEntry] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("-") else { continue }

            let afterDash = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            let nameEnd = afterDash.range(of: " (id=")?.lowerBound
                ?? afterDash.firstIndex(of: "\t")
                ?? afterDash.endIndex
            let name = afterDash[..<nameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let lowerName = name.lowercased()
            if lowerName.contains("internalbattery") || lowerName.hasPrefix("ups") || lowerName.contains("ac power") {
                continue
            }

            guard let percent = extractPercent(from: afterDash) else { continue }
            let lowerLine = afterDash.lowercased()
            let isCharging = lowerLine.contains("charging")
                && !lowerLine.contains("discharging")
                && !lowerLine.contains("not charging")

            result.append(PmsetBatteryEntry(name: name, percent: percent, isCharging: isCharging))
        }
        return result
    }

    private static func extractPercent(from line: String) -> Int? {
        guard let percentIdx = line.firstIndex(of: "%") else { return nil }
        var start = percentIdx
        while start > line.startIndex {
            let prev = line.index(before: start)
            if line[prev].isNumber {
                start = prev
            } else {
                break
            }
        }
        guard start < percentIdx, let value = Int(line[start..<percentIdx]), (0...100).contains(value) else {
            return nil
        }
        return value
    }
}

struct SPBluetoothDeviceEntry: Equatable {
    let name: String
    let address: String?
    let minorType: String?
    let main: Int?
    let left: Int?
    let right: Int?
    let caseLevel: Int?
}

enum SystemProfilerBluetoothParser {
    static func parse(_ data: Data) -> [SPBluetoothDeviceEntry] {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return []
        }

        var entries: [SPBluetoothDeviceEntry] = []
        for controller in controllers {
            guard let connected = controller["device_connected"] as? [[String: Any]] else { continue }
            for wrapper in connected {
                for (name, rawInfo) in wrapper {
                    guard let info = rawInfo as? [String: Any] else { continue }
                    let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanedName.isEmpty else { continue }
                    let address = info["device_address"] as? String
                    let minorType = info["device_minorType"] as? String
                    let main = parsePercent(info["device_batteryLevelMain"])
                    let left = parsePercent(info["device_batteryLevelLeft"])
                    let right = parsePercent(info["device_batteryLevelRight"])
                    let caseLevel = parsePercent(info["device_batteryLevelCase"])
                    entries.append(SPBluetoothDeviceEntry(
                        name: cleanedName,
                        address: address,
                        minorType: minorType,
                        main: main,
                        left: left,
                        right: right,
                        caseLevel: caseLevel
                    ))
                }
            }
        }
        return entries
    }

    static func parsePercent(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let intVal = Int(exactly: number.doubleValue),
                  (0...100).contains(intVal) else {
                return nil
            }
            return intVal
        }
        if let raw = value as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "%", with: "")
            if let intVal = Int(trimmed), (0...100).contains(intVal) {
                return intVal
            }
        }
        return nil
    }
}

struct IOKitBluetoothEntry: Equatable {
    let name: String
    let address: String?
    let percent: Int
    let primaryUsage: Int?
}

enum BluetoothBatteryMerger {
    private struct MutableRecord {
        var id: String
        var name: String
        var address: String?
        var minorType: String?
        var hidUsage: Int?
        var reading: BluetoothBatteryReading
    }

    static func normalizeName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizeAddress(_ address: String?) -> String? {
        guard let address else { return nil }
        let stripped = address
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        return stripped.isEmpty ? nil : stripped
    }

    static func merge(
        connectedBT: [SPBluetoothDeviceEntry],
        pmset: [PmsetBatteryEntry],
        iokit: [IOKitBluetoothEntry]
    ) -> [BluetoothBatteryDevice] {
        var order: [String] = []
        var records: [String: MutableRecord] = [:]
        var keyByAddress: [String: String] = [:]

        func stableID(name: String, address: String?) -> String {
            if let normAddr = normalizeAddress(address) {
                return "addr:\(normAddr)"
            }
            return "name:\(normalizeName(name))"
        }

        for item in connectedBT {
            let key = normalizeName(item.name)
            guard !key.isEmpty else { continue }
            let reading = BluetoothBatteryReading(
                main: item.main,
                left: item.left,
                right: item.right,
                caseLevel: item.caseLevel,
                isCharging: false
            )
            if records[key] == nil {
                order.append(key)
                records[key] = MutableRecord(
                    id: stableID(name: item.name, address: item.address),
                    name: item.name,
                    address: item.address,
                    minorType: item.minorType,
                    hidUsage: nil,
                    reading: reading
                )
            } else {
                if records[key]?.address == nil { records[key]?.address = item.address }
                if records[key]?.minorType == nil { records[key]?.minorType = item.minorType }
                if records[key]?.reading.main == nil { records[key]?.reading.main = item.main }
                if records[key]?.reading.left == nil { records[key]?.reading.left = item.left }
                if records[key]?.reading.right == nil { records[key]?.reading.right = item.right }
                if records[key]?.reading.caseLevel == nil { records[key]?.reading.caseLevel = item.caseLevel }
            }
            if let normAddr = normalizeAddress(item.address) {
                keyByAddress[normAddr] = key
            }
        }

        for entry in pmset {
            let normEntry = normalizeName(entry.name)
            guard !normEntry.isEmpty else { continue }

            if records[normEntry] != nil {
                if !(records[normEntry]?.reading.hasEarbudParts ?? false) && records[normEntry]?.reading.main == nil {
                    records[normEntry]?.reading.main = entry.percent
                }
                if entry.isCharging {
                    records[normEntry]?.reading.isCharging = true
                }
            } else if let prefixKey = order.first(where: { key in
                normEntry.hasPrefix(key + " ") || key.hasPrefix(normEntry + " ")
            }) {
                if !(records[prefixKey]?.reading.hasEarbudParts ?? false) && records[prefixKey]?.reading.main == nil {
                    records[prefixKey]?.reading.main = entry.percent
                }
                if entry.isCharging {
                    records[prefixKey]?.reading.isCharging = true
                }
            } else {
                order.append(normEntry)
                records[normEntry] = MutableRecord(
                    id: stableID(name: entry.name, address: nil),
                    name: entry.name,
                    address: nil,
                    minorType: nil,
                    hidUsage: nil,
                    reading: BluetoothBatteryReading(
                        main: entry.percent,
                        left: nil,
                        right: nil,
                        caseLevel: nil,
                        isCharging: entry.isCharging
                    )
                )
            }
        }

        for entry in iokit {
            let normAddr = normalizeAddress(entry.address)
            let normEntry = normalizeName(entry.name)
            let existingKey = (normAddr.flatMap { keyByAddress[$0] }) ?? (records[normEntry] != nil ? normEntry : nil)

            if let key = existingKey {
                if records[key]?.hidUsage == nil { records[key]?.hidUsage = entry.primaryUsage }
                if !(records[key]?.reading.hasEarbudParts ?? false) && records[key]?.reading.main == nil {
                    records[key]?.reading.main = entry.percent
                }
            } else if !normEntry.isEmpty {
                order.append(normEntry)
                if let normAddr {
                    keyByAddress[normAddr] = normEntry
                }
                records[normEntry] = MutableRecord(
                    id: stableID(name: entry.name, address: entry.address),
                    name: entry.name,
                    address: entry.address,
                    minorType: nil,
                    hidUsage: entry.primaryUsage,
                    reading: BluetoothBatteryReading(
                        main: entry.percent,
                        left: nil,
                        right: nil,
                        caseLevel: nil,
                        isCharging: false
                    )
                )
            }
        }

        let devices: [BluetoothBatteryDevice] = order.compactMap { key in
            guard let record = records[key], record.reading.hasAnyLevel else { return nil }
            let kind = BluetoothDeviceKind.infer(
                minorType: record.minorType,
                hidUsage: record.hidUsage,
                name: record.name
            )
            return BluetoothBatteryDevice(
                id: record.id,
                name: LogitechHIDPPCodec.shortDisplayName(record.name),
                address: record.address,
                kind: kind,
                reading: record.reading
            )
        }

        return devices.sorted {
            if $0.kind.sortOrder != $1.kind.sortOrder {
                return $0.kind.sortOrder < $1.kind.sortOrder
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
