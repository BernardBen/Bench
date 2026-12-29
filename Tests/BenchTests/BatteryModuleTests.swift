import Foundation
import Testing
@testable import Bench

private actor MockBatteryProvider: BluetoothBatteryProbing {
    var batches: [[BluetoothBatteryDevice]]
    private var index = 0

    init(batches: [[BluetoothBatteryDevice]]) {
        self.batches = batches
    }

    func fetchDevices() async -> [BluetoothBatteryDevice] {
        guard !batches.isEmpty else { return [] }
        let current = batches[min(index, batches.count - 1)]
        if index < batches.count - 1 {
            index += 1
        }
        return current
    }
}

struct BatteryModuleTests {
    @Test func pmsetParserExtractsWirelessAccessoriesAndIgnoresInternalAndUPS() {
        let sample = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=7995491)\t95%; charging; 0:26 remaining present: true
         -VGN V98pro BT1 (id=22352820)\t73%; 
         -MX Anywhere 2S (id=911024)\t45%; discharging; 0:00 remaining
         -Bear (id=441122)\t88%; charging
         -UPS Back-UPS (id=100)\t100%; AC attached; not charging
        """

        let entries = PmsetAccessoryParser.parse(sample)
        #expect(entries == [
            PmsetBatteryEntry(name: "VGN V98pro BT1", percent: 73, isCharging: false),
            PmsetBatteryEntry(name: "MX Anywhere 2S", percent: 45, isCharging: false),
            PmsetBatteryEntry(name: "Bear", percent: 88, isCharging: true)
        ])
    }

    @Test func systemProfilerParserReadsOnlyConnectedDevices() throws {
        let json: [String: Any] = [
            "SPBluetoothDataType": [
                [
                    "device_connected": [
                        [
                            "VGN V98pro BT1": [
                                "device_address": "D1:07:D1:E0:6B:CF",
                                "device_minorType": "Keyboard"
                            ]
                        ],
                        [
                            "Bear": [
                                "device_address": "F8:D3:F0:4C:F5:6D",
                                "device_minorType": "Headphones",
                                "device_batteryLevelLeft": "100%",
                                "device_batteryLevelRight": "95%",
                                "device_batteryLevelCase": 68
                            ]
                        ]
                    ],
                    "device_not_connected": [
                        [
                            "MX Anywhere 2S": [
                                "device_address": "E2:42:04:D3:9A:95",
                                "device_minorType": "Mouse",
                                "device_batteryLevelMain": "80%"
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let data = try JSONSerialization.data(withJSONObject: json)
        let parsed = SystemProfilerBluetoothParser.parse(data)

        #expect(parsed == [
            SPBluetoothDeviceEntry(
                name: "VGN V98pro BT1",
                address: "D1:07:D1:E0:6B:CF",
                minorType: "Keyboard",
                main: nil, left: nil, right: nil, caseLevel: nil
            ),
            SPBluetoothDeviceEntry(
                name: "Bear",
                address: "F8:D3:F0:4C:F5:6D",
                minorType: "Headphones",
                main: nil, left: 100, right: 95, caseLevel: 68
            )
        ])
    }

    @Test func mergerCombinesSourcesAndFiltersDevicesWithoutBattery() {
        let connected = [
            SPBluetoothDeviceEntry(
                name: "VGN V98pro BT1",
                address: "D1:07:D1:E0:6B:CF",
                minorType: "Keyboard",
                main: nil, left: nil, right: nil, caseLevel: nil
            ),
            SPBluetoothDeviceEntry(
                name: "Bear",
                address: "F8:D3:F0:4C:F5:6D",
                minorType: "Headphones",
                main: nil, left: 100, right: 95, caseLevel: 68
            ),
            SPBluetoothDeviceEntry(
                name: "Unknown BT Audio",
                address: "AA:BB:CC:DD:EE:FF",
                minorType: "Speaker",
                main: nil, left: nil, right: nil, caseLevel: nil
            )
        ]

        let pmset = [
            PmsetBatteryEntry(name: "VGN V98pro BT1", percent: 73, isCharging: false),
            PmsetBatteryEntry(name: "Bear", percent: 98, isCharging: false)
        ]

        let iokit = [
            IOKitBluetoothEntry(
                name: "MX Anywhere 2S",
                address: "e2-42-04-d3-9a-95",
                percent: 62,
                primaryUsage: 2
            ),
            // Same address in hyphen format already matched by VGN should enrich without duplicating.
            IOKitBluetoothEntry(
                name: "VGN V98pro BT1",
                address: "d1-07-d1-e0-6b-cf",
                percent: 73,
                primaryUsage: 6
            )
        ]

        let merged = BluetoothBatteryMerger.merge(connectedBT: connected, pmset: pmset, iokit: iokit)
        #expect(merged.count == 3)

        // Sorted: headphones -> keyboard -> mouse
        #expect(merged[0].name == "Bear")
        #expect(merged[0].kind == .headphones)
        #expect(merged[0].kind.symbol(hasEarbudParts: merged[0].reading.hasEarbudParts) == "airpodspro")
        #expect(merged[0].reading.compactMenuLabel == "左 100% · 右 95% · 盒 68%")

        #expect(merged[1].name == "VGN V98pro BT1")
        #expect(merged[1].kind == .keyboard)
        #expect(merged[1].reading.compactMenuLabel == "73%")

        #expect(merged[2].name == "MX Anywhere 2S")
        #expect(merged[2].kind == .mouse)
        #expect(merged[2].reading.compactMenuLabel == "62%")
    }

    @Test @MainActor func moduleNotificationIsOptionalAndThrottled() async {
        let lowMouse = BluetoothBatteryDevice(
            id: "addr:mouse",
            name: "MX Anywhere 2S",
            address: "E2:42:04:D3:9A:95",
            kind: .mouse,
            reading: BluetoothBatteryReading(main: 15, isCharging: false)
        )
        let rechargedMouse = BluetoothBatteryDevice(
            id: "addr:mouse",
            name: "MX Anywhere 2S",
            address: "E2:42:04:D3:9A:95",
            kind: .mouse,
            reading: BluetoothBatteryReading(main: 85, isCharging: false)
        )
        let lowAgainMouse = BluetoothBatteryDevice(
            id: "addr:mouse",
            name: "MX Anywhere 2S",
            address: "E2:42:04:D3:9A:95",
            kind: .mouse,
            reading: BluetoothBatteryReading(main: 18, isCharging: false)
        )

        var notificationsAllowed = false
        var currentDate = Date(timeIntervalSince1970: 1_000_000)
        var sent: [(String, Int)] = []

        let provider = MockBatteryProvider(batches: [
            [lowMouse],
            [lowMouse],
            [lowMouse],
            [rechargedMouse],
            [lowAgainMouse]
        ])

        let module = BatteryModule(
            provider: provider,
            initiallyEnabled: true,
            threshold: 20,
            notificationsAllowed: { notificationsAllowed },
            sendLowBatteryNotification: { device, level in
                sent.append((device.name, level))
            },
            now: { currentDate }
        )

        // Batch 1: Notifications off -> devices still appear, 0 notifications sent.
        await module.performRefreshNowForTesting()
        #expect(module.devices == [lowMouse])
        #expect(sent.isEmpty)

        // Batch 2: Notifications enabled -> sends once.
        notificationsAllowed = true
        await module.performRefreshNowForTesting()
        #expect(sent.count == 1)
        #expect(sent[0].1 == 15)

        // Batch 3: 1 hour later, still low -> throttled within 24h quiet window.
        currentDate.addTimeInterval(3600)
        await module.performRefreshNowForTesting()
        #expect(sent.count == 1)

        // Batch 4 & 5: Recharged above threshold+10 clears throttle -> dropping low again notifies once.
        await module.performRefreshNowForTesting()
        await module.performRefreshNowForTesting()
        #expect(sent.count == 2)
        #expect(sent[1].1 == 18)
    }

    @Test func batteryPercentageParserAcceptsOnlyWholeZeroToHundred() {
        for (property, level) in [(0, 0), (20, 20), (100, 100)] {
            #expect(BatteryPercentageParser.read(NSNumber(value: property)) == level)
        }
        for property: Any? in [nil, NSNumber(value: false), NSNumber(value: true), -1, 101, 20.7,
                               Double.nan, Double.infinity, "10 mAh", "", NSNull()] {
            #expect(BatteryPercentageParser.read(property) == nil)
        }
    }

    @Test func logitechHIDPPCodecDecodesBatteryEnvelopesAndDeviceTypes() {
        // 0x1000 discharging at 50%
        let d1 = LogitechHIDPPCodec.decodeBattery(payload: [50, 20, 0], featureID: 0x1000)
        #expect(d1 == LogitechHIDPPBatteryReading(percent: 50, isCharging: false, isFull: false))

        // 0x1000 charging with level=0 (MX Anywhere 2S behavior while plugged in)
        let d2 = LogitechHIDPPCodec.decodeBattery(payload: [0, 0, 1], featureID: 0x1000)
        #expect(d2 == LogitechHIDPPBatteryReading(percent: nil, isCharging: true, isFull: false))

        // 0x1000 unavailable (level=0, status=0) rejected
        #expect(LogitechHIDPPCodec.decodeBattery(payload: [0, 0, 0], featureID: 0x1000) == nil)

        // 0x1004 Unified Battery 85% charging
        let d3 = LogitechHIDPPCodec.decodeBattery(payload: [85, 0, 1], featureID: 0x1004)
        #expect(d3 == LogitechHIDPPBatteryReading(percent: 85, isCharging: true, isFull: false))

        // Error status >= 5 rejected
        #expect(LogitechHIDPPCodec.decodeBattery(payload: [50, 0, 5], featureID: 0x1004) == nil)

        // Envelope & error frame parsing
        let env = LogitechHIDPPCodec.parseEnvelope(reportID: 0x10, bytes: [0x10, 1, 6, 0x0D, 50, 20, 0])
        #expect(env?.slot == 1 && env?.feature == 6 && env?.payload == [50, 20, 0])

        let errEnv = LogitechHIDPPCodec.parseEnvelope(reportID: 0x10, bytes: [0x10, 2, 0x8F, 0x00, 0x0D, 0x09, 0x00])
        #expect(errEnv != nil && LogitechHIDPPCodec.isErrorFrame(errEnv!, slot: 2, subID: 0x0D))

        // Device type mapping & concise display name
        #expect(LogitechHIDPPCodec.deviceKind(forHIDPPType: 3, fallbackName: "MX Anywhere 2S") == .mouse)
        #expect(LogitechHIDPPCodec.deviceKind(forHIDPPType: 0, fallbackName: "MX Keys") == .keyboard)
        #expect(LogitechHIDPPCodec.deviceKind(forHIDPPType: 4, fallbackName: "T651") == .trackpad)
        #expect(LogitechHIDPPCodec.shortDisplayName("Wireless Mobile Mouse MX Anywhere 2S") == "MX Anywhere 2S")
        #expect(LogitechHIDPPCodec.shortDisplayName("Logitech Wireless Keyboard MX Keys") == "MX Keys")
    }

    @Test func logitechHIDPPDeviceCacheRetainsSleepingMouseUntilUnpluggedOrExpired() {
        var cache = LogitechHIDPPDeviceCache(graceInterval: 600)
        let receiver = "046d:c52b:14100000"
        let t0 = Date(timeIntervalSince1970: 1000)
        let mouse65 = BluetoothBatteryDevice(
            id: "hidpp:\(receiver):1",
            name: "MX Anywhere 2S",
            address: nil,
            kind: .mouse,
            reading: BluetoothBatteryReading(main: 65, isCharging: false)
        )

        // 1. Live reading populates cache.
        let initial = cache.reconcile(activeReceiverKeys: [receiver], liveByReceiver: [receiver: [mouse65]], now: t0)
        #expect(initial == [mouse65])

        // 2. Mouse sleeps (times out) 5 minutes later while receiver is still attached -> retained.
        let sleeping = cache.reconcile(
            activeReceiverKeys: [receiver],
            liveByReceiver: [receiver: []],
            now: t0.addingTimeInterval(300)
        )
        #expect(sleeping == [mouse65])

        // 3. Mouse wakes up with updated level -> replaces cached level.
        let mouse60 = BluetoothBatteryDevice(
            id: "hidpp:\(receiver):1",
            name: "MX Anywhere 2S",
            address: nil,
            kind: .mouse,
            reading: BluetoothBatteryReading(main: 60, isCharging: false)
        )
        let woke = cache.reconcile(
            activeReceiverKeys: [receiver],
            liveByReceiver: [receiver: [mouse60]],
            now: t0.addingTimeInterval(360)
        )
        #expect(woke == [mouse60])

        // 4. Grace window expires -> pruned.
        let expired = cache.reconcile(
            activeReceiverKeys: [receiver],
            liveByReceiver: [receiver: []],
            now: t0.addingTimeInterval(1000)
        )
        #expect(expired.isEmpty)

        // 5. Receiver unplugged -> immediately purged even within grace window.
        _ = cache.reconcile(activeReceiverKeys: [receiver], liveByReceiver: [receiver: [mouse60]], now: t0)
        let unplugged = cache.reconcile(
            activeReceiverKeys: [],
            liveByReceiver: [:],
            now: t0.addingTimeInterval(10)
        )
        #expect(unplugged.isEmpty)
    }
}
