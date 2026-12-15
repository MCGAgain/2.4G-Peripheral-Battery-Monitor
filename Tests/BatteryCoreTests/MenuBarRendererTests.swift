import AppKit
import XCTest
@testable import BatteryCore
@testable import BatteryUI

final class MenuBarRendererTests: XCTestCase {
    private let keyboard = DeviceDescriptor(
        id: "rongyuan:38ee:0004:kb",
        name: "Akko Air 01",
        kind: .keyboard,
        powerSource: .rechargeable,
        vendorID: 0x38EE,
        productID: 0x0004
    )

    private let mouse = DeviceDescriptor(
        id: "xiaomi:2717:50fc",
        name: "Mi Mouse 4 Pro",
        kind: .mouse,
        powerSource: .replaceableBattery,
        vendorID: 0x2717,
        productID: 0x50FC
    )

    private let headset = DeviceDescriptor(
        id: "mock:0001:0001:hs",
        name: "Wireless Headset",
        kind: .headset,
        powerSource: .rechargeable,
        vendorID: 0x0001,
        productID: 0x0001
    )

    private func rasterizeAlphaStats(_ image: NSImage) -> (cornerAlphas: [UInt8], nonZeroPixels: Int, totalAlphaSum: Int) {
        let scale = 2
        let width = max(1, Int(ceil(image.size.width)) * scale)
        let height = max(1, Int(ceil(image.size.height)) * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        ) else {
            XCTFail("Failed to allocate bitmap")
            return ([], 0, 0)
        }
        rep.size = image.size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        image.draw(
            in: NSRect(origin: .zero, size: image.size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else {
            XCTFail("No bitmap data")
            return ([], 0, 0)
        }

        func alphaAt(_ x: Int, _ y: Int) -> UInt8 {
            data[(y * rep.bytesPerRow) + (x * 4) + 3]
        }

        let corners = [
            alphaAt(0, 0),
            alphaAt(width - 1, 0),
            alphaAt(0, height - 1),
            alphaAt(width - 1, height - 1),
        ]

        var nonZero = 0
        var sum = 0
        for y in 0..<height {
            let row = y * rep.bytesPerRow
            for x in 0..<width {
                let a = data[row + x * 4 + 3]
                if a > 0 {
                    nonZero += 1
                    sum += Int(a)
                }
            }
        }
        return (corners, nonZero, sum)
    }

    func testAllLayoutsAcross0To3DevicesAreTemplateAndZeroBackground() {
        let kbSnap = DeviceSnapshot(descriptor: keyboard, state: .online, level: 64, lastUpdated: Date(), history: [])
        let msSnap = DeviceSnapshot(descriptor: mouse, state: .online, level: 88, lastUpdated: Date(), history: [])
        let hsSnap = DeviceSnapshot(descriptor: headset, state: .online, level: 100, lastUpdated: Date(), history: [])

        let groups: [[DeviceSnapshot]] = [
            [],
            [kbSnap],
            [kbSnap, msSnap],
            [kbSnap, msSnap, hsSnap],
        ]

        for layout in MenuBarLayout.allCases {
            for devices in groups {
                let image = MenuBarRenderer.renderImage(devices: devices, layout: layout)
                XCTAssertTrue(image.isTemplate, "Layout \(layout) with \(devices.count) devices must be template")
                XCTAssertEqual(image.size.height, 22, accuracy: 0.1)
                XCTAssertGreaterThan(image.size.width, 16)

                let stats = rasterizeAlphaStats(image)
                XCTAssertEqual(stats.cornerAlphas, [0, 0, 0, 0], "Background corners must be 100% transparent for \(layout) (\(devices.count) devices)")
                XCTAssertGreaterThan(stats.nonZeroPixels, 20, "Rendered image must contain visible monochrome ink")
            }
        }
    }

    func testAsleepAndDisconnectedRenderDimmedComparedToOnline() {
        let online = [
            DeviceSnapshot(descriptor: keyboard, state: .online, level: 64, lastUpdated: Date(), history: []),
            DeviceSnapshot(descriptor: mouse, state: .online, level: 88, lastUpdated: Date(), history: []),
        ]
        let asleep = [
            DeviceSnapshot(descriptor: keyboard, state: .asleep, level: 64, lastUpdated: Date(), history: []),
            DeviceSnapshot(descriptor: mouse, state: .asleep, level: 88, lastUpdated: Date(), history: []),
        ]
        let disconnected = [
            DeviceSnapshot(descriptor: keyboard, state: .disconnected, level: nil, lastUpdated: nil, history: []),
            DeviceSnapshot(descriptor: mouse, state: .disconnected, level: nil, lastUpdated: nil, history: []),
        ]

        let onlineStats = rasterizeAlphaStats(MenuBarRenderer.renderImage(devices: online, layout: .ringWithIconAndPercent))
        let asleepStats = rasterizeAlphaStats(MenuBarRenderer.renderImage(devices: asleep, layout: .ringWithIconAndPercent))
        let discStats = rasterizeAlphaStats(MenuBarRenderer.renderImage(devices: disconnected, layout: .ringWithIconAndPercent))

        XCTAssertLessThan(asleepStats.totalAlphaSum, onlineStats.totalAlphaSum)
        XCTAssertGreaterThan(discStats.nonZeroPixels, 20)
        XCTAssertEqual(discStats.cornerAlphas, [0, 0, 0, 0])
    }

    func testRenderKeyIgnoresTimestampChangesOnly() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(120)

        let a = [DeviceSnapshot(descriptor: keyboard, state: .online, level: 64, lastUpdated: t1, history: [])]
        let b = [DeviceSnapshot(descriptor: keyboard, state: .online, level: 64, lastUpdated: t2, history: [])]
        let c = [DeviceSnapshot(descriptor: keyboard, state: .online, level: 63, lastUpdated: t2, history: [])]

        XCTAssertEqual(
            MenuBarRenderer.renderKey(devices: a, layout: .ringWithIconAndPercent),
            MenuBarRenderer.renderKey(devices: b, layout: .ringWithIconAndPercent)
        )
        XCTAssertNotEqual(
            MenuBarRenderer.renderKey(devices: a, layout: .ringWithIconAndPercent),
            MenuBarRenderer.renderKey(devices: c, layout: .ringWithIconAndPercent)
        )
        XCTAssertNotEqual(
            MenuBarRenderer.renderKey(devices: a, layout: .ringWithIconAndPercent),
            MenuBarRenderer.renderKey(devices: a, layout: .compactStacked)
        )

        let charging = [DeviceSnapshot(descriptor: keyboard, state: .online, level: nil, lastUpdated: t2, history: [], isCharging: true, isWired: true)]
        XCTAssertNotEqual(
            MenuBarRenderer.renderKey(devices: a, layout: .ringWithIconAndPercent),
            MenuBarRenderer.renderKey(devices: charging, layout: .ringWithIconAndPercent)
        )

        // Wired USB charging state renders bright zero-background template images across all 3 layouts
        for layout in MenuBarLayout.allCases {
            let img = MenuBarRenderer.renderImage(devices: charging, layout: layout)
            XCTAssertTrue(img.isTemplate)
            let stats = rasterizeAlphaStats(img)
            XCTAssertEqual(stats.cornerAlphas, [0, 0, 0, 0])
            XCTAssertGreaterThan(stats.nonZeroPixels, 20)
        }
    }

    func testEmptyDeviceListRendersStaticQuickDropPaperplaneInsteadOfEmptyRing() {
        let emptyImage = MenuBarRenderer.renderImage(devices: [], layout: .ringWithIconAndPercent)
        XCTAssertTrue(emptyImage.isTemplate)
        XCTAssertEqual(emptyImage.size.height, MenuBarRenderer.barHeight, accuracy: 0.1)
        // Compact static paperplane icon (~24pt), no longer the 38pt empty-ring + "--" placeholder
        XCTAssertLessThanOrEqual(emptyImage.size.width, 28)
        XCTAssertGreaterThanOrEqual(emptyImage.size.width, 20)

        let stats = rasterizeAlphaStats(emptyImage)
        XCTAssertEqual(stats.cornerAlphas, [0, 0, 0, 0])
        XCTAssertGreaterThan(stats.nonZeroPixels, 40)

        // All layouts share the exact same static paperplane when 0 devices are shown
        for layout in MenuBarLayout.allCases {
            let img = MenuBarRenderer.renderImage(devices: [], layout: layout)
            XCTAssertEqual(img.size, emptyImage.size)
        }
    }
}
