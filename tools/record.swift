// Records raw packets from the Wacom CTH-480 (Intuos Pen & Touch S) into a text
// file, so they can be replayed in tests as sample recordings.
//
// Run on the Mac with the tablet connected:
//   swift tools/record.swift
// (needs Xcode Command Line Tools: xcode-select --install)
// The first time, macOS asks for "Input Monitoring" for Terminal:
// allow it in System Settings → Privacy & Security, restart Terminal, run again.
//
// File format, one record per line (t = seconds since start):
//   dev <i> vid=056a pid=0302 page=0x0001 usage=0x0002 in=<max> feat=<max> product="..."
//   desc <i> <report descriptor in hex>
//   gone <t> <i>
//   mode <t> <i> <what happened>
//   mark <t> <step text>
//   note <t> <what the developer typed at that step>
//   in <t> <i> id=<report id> len=<n> <bytes in hex>
//
// The tablet starts in mouse mode. After the first step the recorder switches the
// pen interface into tablet mode (feature report 2 = [0x02, 0x02], as the Linux
// driver does), and again whenever the tablet is plugged back in.

import Foundation
import IOKit
import IOKit.hid

let wacomVendor = 0x056A
let penPacketLength = 10   // largest input report of the pen interface, report ID included
let modeRounds = 6         // the Linux driver tries this many set/get rounds

final class Dev {
    let device: IOHIDDevice
    let index: Int
    init(device: IOHIDDevice, index: Int) {
        self.device = device
        self.index = index
    }
}

var devs: [Dev] = []
var nextIndex = 0
var tabletModeWanted = false
let t0 = ProcessInfo.processInfo.systemUptime
var lines: [String] = []

func now() -> String { String(format: "%.4f", ProcessInfo.processInfo.systemUptime - t0) }
func log(_ s: String) { lines.append(s) }
func hex(_ bytes: UnsafePointer<UInt8>, _ n: Int) -> String {
    (0..<n).map { String(format: "%02x", bytes[$0]) }.joined(separator: " ")
}
func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }
func code(_ r: IOReturn) -> String { "0x" + String(UInt32(bitPattern: r), radix: 16) }
func intProp(_ d: IOHIDDevice, _ key: String) -> Int {
    (IOHIDDeviceGetProperty(d, key as CFString) as? NSNumber)?.intValue ?? -1
}
func strProp(_ d: IOHIDDevice, _ key: String) -> String {
    (IOHIDDeviceGetProperty(d, key as CFString) as? String) ?? "?"
}

// Elements of feature report 2, if the interface declares it.
func featureReport2Elements(_ d: IOHIDDevice) -> [IOHIDElement] {
    let matching = [
        kIOHIDElementTypeKey: kIOHIDElementTypeFeature.rawValue,
        kIOHIDElementReportIDKey: 2,
    ] as CFDictionary
    return (IOHIDDeviceCopyMatchingElements(d, matching, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
}

// The pen interface: largest input report of 10 bytes, or it declares feature report 2.
func isPenInterface(_ d: IOHIDDevice) -> Bool {
    intProp(d, kIOHIDMaxInputReportSizeKey) == penPacketLength || !featureReport2Elements(d).isEmpty
}

// Length of feature report 2 with its report-ID byte; 2 when the descriptor says nothing.
func featureReport2Length(_ d: IOHIDDevice) -> Int {
    var bits = 0
    for element in featureReport2Elements(d) where IOHIDElementGetType(element) == kIOHIDElementTypeFeature {
        bits += Int(IOHIDElementGetReportSize(element)) * Int(IOHIDElementGetReportCount(element))
    }
    return bits == 0 ? 2 : 1 + (bits + 7) / 8
}

// Puts the pen interface into tablet mode: set [0x02, 0x02], read it back, up to 6 rounds.
func setTabletMode(_ dev: Dev) {
    guard isPenInterface(dev.device) else {
        log("mode \(now()) \(dev.index) skipped: not the pen interface")
        return
    }
    let len = featureReport2Length(dev.device)
    for round in 1...modeRounds {
        var buf = [UInt8](repeating: 0, count: len)
        buf[0] = 2
        buf[1] = 2
        let set = IOHIDDeviceSetReport(dev.device, kIOHIDReportTypeFeature, 2, &buf, len)
        var back = [UInt8](repeating: 0, count: len)
        var backLen = CFIndex(len)
        let get = IOHIDDeviceGetReport(dev.device, kIOHIDReportTypeFeature, 2, &back, &backLen)
        let read = Array(back.prefix(Int(backLen)))
        log("mode \(now()) \(dev.index) round=\(round) len=\(len) set=\(code(set)) get=\(code(get)) back=\(hex(read))")
        // With the report ID in byte 0 the mode is byte 1; without it, byte 0.
        let mode = read.first == 2 && read.count >= 2 ? read[1] : read.first
        if set == kIOReturnSuccess && get == kIOReturnSuccess && mode == 2 {
            log("mode \(now()) \(dev.index) tablet mode on")
            print("Интерфейс пера \(dev.index) переключён в режим планшета.")
            return
        }
    }
    log("mode \(now()) \(dev.index) failed after \(modeRounds) rounds")
    print("Не удалось переключить интерфейс \(dev.index) в режим планшета (подробности в файле).")
}

func describe(_ dev: Dev) {
    let d = dev.device
    log(String(format: "dev %d vid=%04x pid=%04x page=0x%04x usage=0x%04x in=%d feat=%d product=\"%@\"",
               dev.index, intProp(d, kIOHIDVendorIDKey), intProp(d, kIOHIDProductIDKey),
               intProp(d, kIOHIDPrimaryUsagePageKey), intProp(d, kIOHIDPrimaryUsageKey),
               intProp(d, kIOHIDMaxInputReportSizeKey), intProp(d, kIOHIDMaxFeatureReportSizeKey),
               strProp(d, kIOHIDProductKey)))
    if let desc = IOHIDDeviceGetProperty(d, kIOHIDReportDescriptorKey as CFString) as? Data {
        log("desc \(dev.index) " + desc.map { String(format: "%02x", $0) }.joined(separator: " "))
    }
    print(String(format: "Найдено: %@ (%04x:%04x), интерфейс %d, макс. пакет %d байт",
                 strProp(d, kIOHIDProductKey), intProp(d, kIOHIDVendorIDKey), intProp(d, kIOHIDProductIDKey),
                 dev.index, intProp(d, kIOHIDMaxInputReportSizeKey)))
}

let steps = [
    "Сейчас планшет в обычном режиме (как мышь). Поводи пером и коснись пару раз.",
    // after this step the pen interface is switched to tablet mode
    "Поводи пером над планшетом. Двигается ли системный курсор? Напиши «да» или «нет».",
    "Поднеси перо, подержи над планшетом, не касаясь, и убери.",
    "Проведи медленную линию, плавно усиливая нажим от нуля до максимума.",
    "Сделай несколько коротких касаний: лёгких и сильных.",
    "Держа перо над планшетом, нажми и отпусти НИЖНЮЮ кнопку пера (ближе к кончику).",
    "Теперь нажми и отпусти ВЕРХНЮЮ кнопку пера.",
    "Переверни перо и проведи линию ластиком.",
    "Нажми и отпусти кнопки на корпусе по одной, слева направо (как они стоят, если кабель сверху). Напиши, в каком порядке нажимал.",
    "Проведи одним пальцем по планшету.",
    "Двумя пальцами: прокрути вверх-вниз, потом сведи и разведи пальцы.",
    "Перо в левый верхний угол рабочей области, потом в правый нижний.",
    "Отключи планшет (или приёмник), подожди пару секунд, подключи снова. Потом проведи линию пером.",
    "Необязательно: переведи Mac в сон (Apple-меню → Режим сна), разбуди, проведи линию пером. Иначе просто Enter.",
]

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: wacomVendor] as CFDictionary)

if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
    print("Нет доступа «Мониторинг ввода». Разреши его для Терминала в Системных настройках → Конфиденциальность и безопасность, перезапусти Терминал и запусти снова.")
}

IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
    let dev = Dev(device: device, index: nextIndex)
    nextIndex += 1
    devs.append(dev)
    describe(dev)
    if tabletModeWanted {
        // The tablet comes back in mouse mode; Linux waits 1 s after it appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { setTabletMode(dev) }
    }
}, nil)

IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
    guard let gone = devs.first(where: { $0.device == device }) else { return }
    devs.removeAll { $0.device == device }
    log("gone \(now()) \(gone.index)")
    print("Интерфейс \(gone.index) отключён.")
}, nil)

IOHIDManagerRegisterInputReportCallback(manager, { _, _, sender, _, reportID, report, length in
    guard let sender else { return }
    let idx = devs.first { Unmanaged.passUnretained($0.device).toOpaque() == sender }?.index ?? -1
    log("in \(now()) \(idx) id=\(reportID) len=\(length) \(hex(report, length))")
}, nil)

IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
if openResult != kIOReturnSuccess {
    print("Не удалось открыть HID (\(code(openResult))). Скорее всего, нет разрешения «Мониторинг ввода».")
    exit(1)
}

let outURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Desktop")
    .appendingPathComponent("cth480-samples-\(Int(Date().timeIntervalSince1970)).txt")

func finish() {
    let text = lines.joined(separator: "\n") + "\n"
    do {
        try text.write(to: outURL, atomically: true, encoding: .utf8)
    } catch {
        print("Не удалось записать файл: \(error)")
        exit(1)
    }
    let packets = lines.filter { $0.hasPrefix("in ") }.count
    print("\nГотово. Пакетов: \(packets). Файл: \(outURL.path)")
    print("Чтобы планшет снова работал как мышь, переподключи его.")
    exit(0)
}

Thread {
    Thread.sleep(forTimeInterval: 1.5)
    let found = DispatchQueue.main.sync { !devs.isEmpty }
    guard found else {
        print("Планшет Wacom не найден. Подключи его и запусти снова.")
        exit(1)
    }
    for (n, step) in steps.enumerated() {
        DispatchQueue.main.sync { log("mark \(now()) \(step)") }
        print("\n[\(n + 1)/\(steps.count)] \(step)\n   Когда закончишь, нажми Enter (если нужно что-то написать — напиши перед Enter).")
        let typed = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty {
            DispatchQueue.main.sync { log("note \(now()) \(typed)") }
        }
        if n == 0 {
            DispatchQueue.main.sync {
                tabletModeWanted = true
                devs.forEach(setTabletMode)
            }
        }
    }
    DispatchQueue.main.async { finish() }
}.start()

CFRunLoopRun()
