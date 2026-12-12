import Foundation
import XCTest
@testable import BatteryCore

private final class MockHIDSession: HIDSession {
    var sentFeatures: [(reportID: Int, data: [UInt8])] = []
    var featureReplies: [[UInt8]?] = []
    var sentOutputs: [(reportID: Int, data: [UInt8])] = []
    var inputReply: [UInt8]? = nil

    func sendFeatureReport(_ data: [UInt8], reportID: Int) -> Bool {
        sentFeatures.append((reportID, data))
        return true
    }

    func getFeatureReport(reportID: Int, length: Int) -> [UInt8]? {
        guard !featureReplies.isEmpty else { return nil }
        return featureReplies.removeFirst()
    }

    func sendOutputReport(_ data: [UInt8], reportID: Int) -> Bool {
        sentOutputs.append((reportID, data))
        return true
    }

    func readInputReport(timeoutSeconds: TimeInterval, matcher: ([UInt8]) -> Bool) -> [UInt8]? {
        guard let reply = inputReply, matcher(reply) else { return nil }
        return reply
    }
}

final class ProtocolDriverTests: XCTestCase {
    func testRongyuanStatusRequestFrame() {
        let req = RongyuanDriver.makeStatusRequest()
        XCTAssertEqual(req.count, 64)
        XCTAssertEqual(req[0], 0xF7)
        XCTAssertTrue(req.dropFirst().allSatisfy { $0 == 0x00 })
    }

    func testRongyuanParseLiveAkkoOnlineFrame() {
        // Verified live macOS IOKit response: 00 40 00 00 01 01 01 00 ...
        let frame: [UInt8] = [0x00, 0x40, 0x00, 0x00, 0x01, 0x01, 0x01, 0x00]
        let parsed = RongyuanDriver.parseStatus(frame)
        XCTAssertEqual(parsed?.keyboard, .online(level: 64))
        XCTAssertEqual(parsed?.mouse, .asleep)
    }

    func testRongyuanParseDualSlotAndEdgeCases() {
        // Both keyboard (80%) and mouse (75%) online
        let both = RongyuanDriver.parseStatus([0x01, 0x50, 0x4B, 0x00, 0x00, 0x01])
        XCTAssertEqual(both?.keyboard, .online(level: 80))
        XCTAssertEqual(both?.mouse, .online(level: 75))

        // Keyboard online but level not yet reported (0%), mouse offline
        let pending = RongyuanDriver.parseStatus([0x01, 0x00, 0x00, 0x00, 0x01, 0x01])
        XCTAssertEqual(pending?.keyboard, .onlinePendingLevel)
        XCTAssertEqual(pending?.mouse, .asleep)

        // All zero => not ready
        XCTAssertNil(RongyuanDriver.parseStatus([0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
        // Too short => not ready
        XCTAssertNil(RongyuanDriver.parseStatus([0x00, 0x40, 0x00]))
        // Boundary levels 1 and 100 valid; 101 invalid
        let minMax = RongyuanDriver.parseStatus([0x01, 0x01, 0x64, 0x00, 0x00, 0x01])
        XCTAssertEqual(minMax?.keyboard, .online(level: 1))
        XCTAssertEqual(minMax?.mouse, .online(level: 100))

        let overflow = RongyuanDriver.parseStatus([0x01, 0x65, 0x00, 0x00, 0x01, 0x01])
        XCTAssertEqual(overflow?.keyboard, .onlinePendingLevel)
    }

    func testRongyuanUniversalReceiversAndNaming() {
        let driver = RongyuanDriver()
        XCTAssertGreaterThanOrEqual(driver.matchCriteria.count, 80)

        let akkoInfo = HIDInterfaceInfo(
            vendorID: 0x38EE,
            productID: 0x0004,
            usagePage: 0xFFFF,
            usage: 0x0002,
            productName: "Akko 2.4G Wireless Keyboard",
            maxFeatureReportSize: 64,
            maxInputReportSize: 0,
            maxOutputReportSize: 0
        )
        XCTAssertTrue(driver.matches(akkoInfo))

        let attackSharkInfo = HIDInterfaceInfo(
            vendorID: 0x3151,
            productID: 0x402D,
            usagePage: 0xFFFF,
            usage: 0x0002,
            productName: "AJAZZ 2.4G 8K",
            maxFeatureReportSize: 64,
            maxInputReportSize: 0,
            maxOutputReportSize: 0
        )
        XCTAssertTrue(driver.matches(attackSharkInfo))

        let session = MockHIDSession()
        session.featureReplies = [[0x00, 0x40, 0x00, 0x00, 0x01, 0x01, 0x01]]
        let results = driver.poll(info: akkoInfo, session: session)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].descriptor.id, "rongyuan:38ee:0004:kb")
        XCTAssertEqual(results[0].descriptor.name, "Akko Air 01")
        XCTAssertEqual(results[0].descriptor.kind, .keyboard)
        XCTAssertEqual(results[0].descriptor.powerSource, .rechargeable)
        XCTAssertEqual(results[0].descriptor.usbIdentifier, "38EE:0004")
        XCTAssertEqual(results[0].reading, .online(level: 64))

        let msSession = MockHIDSession()
        msSession.featureReplies = [[0x01, 0x00, 0x4B, 0x01, 0x00, 0x01]]
        let msResults = driver.poll(info: attackSharkInfo, session: msSession)
        XCTAssertEqual(msResults.count, 1)
        XCTAssertEqual(msResults[0].descriptor.id, "rongyuan:3151:402d:ms")
        XCTAssertEqual(msResults[0].descriptor.name, "AJAZZ Wireless Mouse")
        XCTAssertEqual(msResults[0].descriptor.kind, .mouse)
        XCTAssertEqual(msResults[0].reading, .online(level: 75))
    }

    func testXiaomiRequestAndLiveResponseParsing() {
        let req = XiaomiMouseDriver.makeBatteryRequest()
        XCTAssertEqual(req.count, 32)
        XCTAssertEqual(req[0], 0x00)
        XCTAssertEqual(req[1], 0x16)
        XCTAssertTrue(req.dropFirst(2).allSatisfy { $0 == 0x00 })

        // Verified live macOS IOKit response: 00 16 02 01 58 00 ...
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x00, 0x16, 0x02, 0x01, 0x58, 0x00]), .online(level: 88))
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x01, 0x16, 0x02, 0x01, 0x01]), .online(level: 1))
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x00, 0x16, 0x02, 0x01, 0x64]), .online(level: 100))
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x02, 0x16, 0x02, 0x01, 0x58]), .asleep)
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x00, 0x16, 0x02, 0x01, 0x00]), .ignored)
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x00, 0x16, 0x02, 0x01, 0x65]), .ignored)
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x00, 0x12, 0x02, 0x01, 0x58]), .ignored)
        XCTAssertEqual(XiaomiMouseDriver.parseBatteryReport([0x00, 0x16, 0x02]), .ignored)
    }

    func testXiaomiDriverPollOnlineAndTimeoutAsleep() {
        let driver = XiaomiMouseDriver()
        let info = HIDInterfaceInfo(
            vendorID: 0x2717,
            productID: 0x50FC,
            usagePage: 0xFF03,
            usage: 0x0000,
            productName: "Mi Mouse 4 Pro Receiver",
            maxFeatureReportSize: 0,
            maxInputReportSize: 32,
            maxOutputReportSize: 32
        )
        XCTAssertTrue(driver.matches(info))

        let onlineSession = MockHIDSession()
        onlineSession.inputReply = [0x00, 0x16, 0x02, 0x01, 0x58, 0x00]
        let onlineResults = driver.poll(info: info, session: onlineSession)
        XCTAssertEqual(onlineResults.count, 1)
        XCTAssertEqual(onlineResults[0].descriptor.id, "xiaomi:2717:50fc")
        XCTAssertEqual(onlineResults[0].descriptor.name, "Mi Mouse 4 Pro")
        XCTAssertEqual(onlineResults[0].descriptor.kind, .mouse)
        XCTAssertEqual(onlineResults[0].descriptor.powerSource, .replaceableBattery)
        XCTAssertEqual(onlineResults[0].descriptor.usbIdentifier, "2717:50FC")
        XCTAssertEqual(onlineResults[0].reading, .online(level: 88))

        let asleepSession = MockHIDSession()
        asleepSession.inputReply = nil
        let asleepResults = driver.poll(info: info, session: asleepSession)
        XCTAssertEqual(asleepResults.count, 1)
        XCTAssertEqual(asleepResults[0].reading, .asleep)

        // Awake zero-battery glitch [00 16 02 01 00] must return .ignored (NOT misclassify awake mouse as .asleep)
        let glitchSession = MockHIDSession()
        glitchSession.inputReply = [0x00, 0x16, 0x02, 0x01, 0x00, 0x00]
        let glitchResults = driver.poll(info: info, session: glitchSession)
        XCTAssertEqual(glitchResults.count, 1)
        XCTAssertEqual(glitchResults[0].reading, .ignored)
    }

    func testXiaomiUnsolicited0x0ASleepAndWakePushReports() {
        let driver = XiaomiMouseDriver()
        let info = HIDInterfaceInfo(
            vendorID: 0x2717,
            productID: 0x50FC,
            usagePage: 0xFF03,
            usage: 0x0000,
            productName: "Mi Mouse 4 Pro Receiver",
            maxFeatureReportSize: 0,
            maxInputReportSize: 32,
            maxOutputReportSize: 32
        )

        XCTAssertTrue(driver.supportsUnsolicitedInputEvents)
        XCTAssertFalse(driver.prefersFastDongleStatusCheck)
        XCTAssertFalse(RongyuanDriver().supportsUnsolicitedInputEvents)
        XCTAssertTrue(RongyuanDriver().prefersFastDongleStatusCheck)

        // Unsolicited sleep notification: bytes[1]=0x0A, bytes[2]=0x02, bytes[3]=0x00
        let sleepPush = driver.parseUnsolicitedInputReport([0x00, 0x0A, 0x02, 0x00, 0x00], info: info)
        XCTAssertEqual(sleepPush.count, 1)
        XCTAssertEqual(sleepPush[0].descriptor.id, "xiaomi:2717:50fc")
        XCTAssertEqual(sleepPush[0].reading, .asleep)

        // Unsolicited wake notification: bytes[1]=0x0A, bytes[2]=0x02, bytes[3]=0x01
        let wakePush = driver.parseUnsolicitedInputReport([0x00, 0x0A, 0x02, 0x01, 0x00], info: info)
        XCTAssertEqual(wakePush.count, 1)
        XCTAssertEqual(wakePush[0].reading, .onlinePendingLevel)

        // Unrelated 0x0A sub-event (bytes[2] != 0x02) ignored
        let otherPush = driver.parseUnsolicitedInputReport([0x00, 0x0A, 0x01, 0x00, 0x00], info: info)
        XCTAssertTrue(otherPush.isEmpty)

        // Opportunistic 0x16 battery report also parsed cleanly
        let batteryPush = driver.parseUnsolicitedInputReport([0x00, 0x16, 0x02, 0x01, 0x57], info: info)
        XCTAssertEqual(batteryPush.count, 1)
        XCTAssertEqual(batteryPush[0].reading, .online(level: 87))
    }

    func testDriverRegistryFindsCorrectDriver() {
        let registry = DriverRegistry.default
        let akkoInfo = HIDInterfaceInfo(
            vendorID: 0x38EE, productID: 0x0004, usagePage: 0xFFFF, usage: 0x0002,
            productName: "Akko 2.4G Wireless Keyboard",
            maxFeatureReportSize: 64, maxInputReportSize: 0, maxOutputReportSize: 0
        )
        let xiaomiInfo = HIDInterfaceInfo(
            vendorID: 0x2717, productID: 0x50FC, usagePage: 0xFF03, usage: 0x0000,
            productName: "Mi Mouse 4 Pro Receiver",
            maxFeatureReportSize: 0, maxInputReportSize: 32, maxOutputReportSize: 32
        )
        let unknownInfo = HIDInterfaceInfo(
            vendorID: 0x1234, productID: 0x5678, usagePage: 0xFF00, usage: 0x0001,
            productName: "Unknown",
            maxFeatureReportSize: 64, maxInputReportSize: 0, maxOutputReportSize: 0
        )

        XCTAssertEqual(registry.driver(for: akkoInfo)?.driverID, "rongyuan")
        XCTAssertEqual(registry.driver(for: xiaomiInfo)?.driverID, "xiaomi-mouse")
        XCTAssertNil(registry.driver(for: unknownInfo))

        let akkoWiredInfo = HIDInterfaceInfo(
            vendorID: 0x38EE, productID: 0x0005, usagePage: 0xFFFF, usage: 0x0002,
            productName: "Akko Keyboard",
            maxFeatureReportSize: 64, maxInputReportSize: 0, maxOutputReportSize: 0
        )
        XCTAssertEqual(registry.driver(for: akkoWiredInfo)?.driverID, "rongyuan-wired")
    }

    func testRongyuanWiredDriverMatchesAndIdentifiesAkkoAir01WithoutOverlap() {
        let wiredDriver = RongyuanWiredDriver()
        XCTAssertFalse(wiredDriver.prefersFastDongleStatusCheck)
        XCTAssertFalse(wiredDriver.supportsUnsolicitedInputEvents)
        XCTAssertTrue(
            Set(RongyuanDriver.receiverIDs).isDisjoint(with: Set(RongyuanWiredDriver.wiredKeyboardIDs)),
            "Wired keyboard VID/PIDs must never overlap with 2.4G dongle VID/PIDs"
        )

        let info = HIDInterfaceInfo(
            vendorID: 0x38EE,
            productID: 0x0005,
            usagePage: 0xFFFF,
            usage: 0x0002,
            productName: "Akko Keyboard",
            maxFeatureReportSize: 64,
            maxInputReportSize: 0,
            maxOutputReportSize: 0
        )
        XCTAssertTrue(wiredDriver.matches(info))

        let session = MockHIDSession()
        // Live verified 0x8F response from Akko Air 01 wired: 8F AA 0F 00 00 00 00 07 01 ...
        session.featureReplies = [[0x8F, 0xAA, 0x0F, 0x00, 0x00, 0x00, 0x00, 0x07, 0x01]]
        let results = wiredDriver.poll(info: info, session: session)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].descriptor.name, "Akko Air 01")
        XCTAssertEqual(results[0].descriptor.kind, .keyboard)
        XCTAssertEqual(results[0].descriptor.vendorID, 0x38EE)
        XCTAssertEqual(results[0].descriptor.productID, 0x0005)
        XCTAssertEqual(results[0].reading, .wiredCharging(level: nil))
    }
}
