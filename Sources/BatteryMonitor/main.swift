import AppKit
import BatteryCore
import Foundation

if CommandLine.arguments.contains("--probe") {
    let scanner = IOKitHIDScanner()
    let scan = scanner.scanAndPoll(registry: .default)
    print("Attached receivers: \(scan.attachedReceiverKeys.sorted())")
    for item in scan.results {
        print("  [\(item.descriptor.id)] \(item.descriptor.name) (\(item.descriptor.usbIdentifier)) -> \(item.reading)")
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
