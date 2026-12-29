// Records raw packets from a Wacom tablet (made for CTH-480, Intuos Pen & Touch S)
// into a text file, so they can be replayed later in tests.
//
// Run on the Mac with the tablet connected:
//   swift record.swift
// (needs Xcode Command Line Tools: xcode-select --install)
// The first time, macOS asks for "Input Monitoring" for Terminal:
// allow it in System Settings → Privacy & Security, then run again.
//
// File format, one record per line:
//   dev <i> vid=056a pid=0302 page=0x000d usage=0x0002 in=<max> feat=<max> product="..."
//   desc <i> <report descriptor in hex>
//   mode <t> <i> <result>
//   mark <t> <step text>
//   in <t> <i> <bytes in hex>

import Foundation
import IOKit
import IOKit.hid

let wacomVendor = 0x056A

struct Dev {
    let device: IOHIDDevice
    let index: Int
}

var devs: [Dev] = []
let t0 = ProcessInfo.processInfo.systemUptime
var lines: [String] = []

func now() -> String { String(format: "%.4f", ProcessInfo.processInfo.systemUptime - t0) }
func log(_ s: String) { lines.append(s) }
func hex(_ bytes: UnsafePointer<UInt8>, _ n: Int) -> String {
    (0..<n).map { String(format: "%02x", bytes[$0]) }.joined(separator: " ")
}
func intProp(_ d: IOHIDDevice, _ key: String) -> Int {
    (IOHIDDeviceGetProperty(d, key as CFString) as? NSNumber)?.intValue ?? -1
}
func strProp(_ d: IOHIDDevice, _ key: String) -> String {
    (IOHIDDeviceGetProperty(d, key as CFString) as? String) ?? "?"
}

// Puts the pen interface into "tablet" mode: feature report 2, value 2.
// This is what the Linux driver does for this model; until then the tablet acts as a plain mouse.
func setTabletMode(_ dev: Dev) {
    let featMax = max(intProp(dev.device, kIOHIDMaxFeatureReportSizeKey), 2)
    for len in Set([2, featMax]).sorted() {
        var buf = [UInt8](repeating: 0, count: len)
        buf[0] = 2
        buf[1] = 2
        let r = IOHIDDeviceSetReport(dev.device, kIOHIDReportTypeFeature, 2, &buf, len)
        log("mode \(now()) \(dev.index) set len=\(len) result=0x\(String(UInt32(bitPattern: r), radix: 16))")
        if r == kIOReturnSuccess {
            var back = [UInt8](repeating: 0, count: featMax)
            var backLen = CFIndex(featMax)
            let g = IOHIDDeviceGetReport(dev.device, kIOHIDReportTypeFeature, 2, &back, &backLen)
            log("mode \(now()) \(dev.index) get result=0x\(String(UInt32(bitPattern: g), radix: 16)) data=\(hex(back, Int(backLen)))")
            return
        }
    }
}

let steps = [
    "Сейчас планшет в обычном режиме (как мышь). Поводи пером и коснись пару раз.",
    // after this step the tablet is switched to tablet mode
    "Поднеси перо, подержи над планшетом, не касаясь, и убери.",
    "Проведи медленную линию, плавно усиливая нажим от нуля до максимума.",
    "Сделай несколько коротких касаний: лёгких и сильных.",
    "Держа перо над планшетом, нажми нижнюю кнопку пера, потом верхнюю.",
    "Переверни перо и проведи линию ластиком.",
    "Нажми по очереди каждую кнопку на корпусе планшета (сверху вниз или слева направо).",
    "Проведи одним пальцем по планшету.",
    "Двумя пальцами: прокрути вверх-вниз, потом сведи и разведи пальцы.",
    "Перо в левый верхний угол рабочей области, потом в правый нижний.",
]

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: wacomVendor] as CFDictionary)

if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
    print("Нет доступа «Мониторинг ввода». Разреши его для Терминала в Системных настройках → Конфиденциальность и безопасность, перезапусти Терминал и запусти снова.")
}

let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
if openResult != kIOReturnSuccess {
    print("Не удалось открыть HID (0x\(String(UInt32(bitPattern: openResult), radix: 16))). Скорее всего, нет разрешения «Мониторинг ввода».")
    exit(1)
}

let found = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
if found.isEmpty {
    print("Планшет Wacom не найден. Подключи его и запусти снова.")
    exit(1)
}

for (i, d) in found.sorted(by: { intProp($0, kIOHIDPrimaryUsagePageKey) < intProp($1, kIOHIDPrimaryUsagePageKey) }).enumerated() {
    let dev = Dev(device: d, index: i)
    devs.append(dev)
    log(String(format: "dev %d vid=%04x pid=%04x page=0x%04x usage=0x%04x in=%d feat=%d product=\"%@\"",
               i, intProp(d, kIOHIDVendorIDKey), intProp(d, kIOHIDProductIDKey),
               intProp(d, kIOHIDPrimaryUsagePageKey), intProp(d, kIOHIDPrimaryUsageKey),
               intProp(d, kIOHIDMaxInputReportSizeKey), intProp(d, kIOHIDMaxFeatureReportSizeKey),
               strProp(d, kIOHIDProductKey)))
    if let desc = IOHIDDeviceGetProperty(d, kIOHIDReportDescriptorKey as CFString) as? Data {
        log("desc \(i) " + desc.map { String(format: "%02x", $0) }.joined(separator: " "))
    }
    print("Найдено: \(strProp(d, kIOHIDProductKey)), интерфейс \(i)")
}

IOHIDManagerRegisterInputReportCallback(manager, { _, _, sender, _, _, report, length in
    guard let sender else { return }
    let idx = devs.first { Unmanaged.passUnretained($0.device).toOpaque() == sender }?.index ?? -1
    log("in \(now()) \(idx) \(hex(report, length))")
}, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

let outURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Desktop")
    .appendingPathComponent("cth480-samples-\(Int(Date().timeIntervalSince1970)).txt")

func finish() {
    let text = lines.joined(separator: "\n") + "\n"
    try? text.write(to: outURL, atomically: true, encoding: .utf8)
    let packets = lines.filter { $0.hasPrefix("in ") }.count
    print("\nГотово. Пакетов: \(packets). Файл: \(outURL.path)")
    print("Чтобы планшет снова работал как мышь, переподключи его.")
    exit(0)
}

Thread {
    for (n, step) in steps.enumerated() {
        DispatchQueue.main.sync { log("mark \(now()) \(step)") }
        print("\n[\(n + 1)/\(steps.count)] \(step)\n   Когда закончишь, нажми Enter.")
        _ = readLine()
        if n == 0 {
            DispatchQueue.main.sync { devs.forEach(setTabletMode) }
            print("Переключил планшет в режим планшета.")
        }
    }
    DispatchQueue.main.async { finish() }
}.start()

CFRunLoopRun()
