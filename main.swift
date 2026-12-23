import AppKit
import ApplicationServices
import Carbon
import IOKit.hid

private let hotKeyID = EventHotKeyID(signature: 0x54475541, id: 1)
private func globalHotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
          id.signature == hotKeyID.signature, id.id == hotKeyID.id else { return OSStatus(eventNotHandledErr) }
    Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue().emergencyPause()
    return noErr
}

private func inputValue(_ context: UnsafeMutableRawPointer?, _ result: IOReturn, _ sender: UnsafeMutableRawPointer?, _ value: IOHIDValue) {
    guard result == kIOReturnSuccess, let context else { return }
    Unmanaged<TouchDevice>.fromOpaque(context).takeUnretainedValue().received(value)
}

private func deviceRemoved(_ context: UnsafeMutableRawPointer?, _ result: IOReturn, _ sender: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<TouchDevice>.fromOpaque(context).takeUnretainedValue().removed()
}

/// Only accept an independent digitizer whose primary application collection is Touch Screen.
/// Never seize a composite HID containing a mouse, keyboard, trackpad or pen collection.
final class TouchDevice {
    enum Access { case closed, monitor, exclusive }
    struct Slot {
        var down = false
        var identifier: Int?
        var x: Double?
        var y: Double?
    }
    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private(set) var access: Access = .closed
    private var invalidated = false
    private var generation = 0
    private var queued = false
    private var slots: [Int: Slot] = [:]
    var onContacts: (([Contact]) -> Void)?
    var onActivity: (() -> Void)?
    var onRemoval: (() -> Void)?

    init?() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, ["PrimaryUsagePage": 13, "PrimaryUsage": 4] as CFDictionary)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, devices.count == 1,
              let device = devices.first,
              IOHIDDeviceConformsTo(device, 13, 4),
              !IOHIDDeviceConformsTo(device, 1, 2),
              !IOHIDDeviceConformsTo(device, 1, 6),
              !IOHIDDeviceConformsTo(device, 13, 5),
              !IOHIDDeviceConformsTo(device, 13, 2),
              let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] else { return nil }
        // Require an absolute X/Y pair and a tip switch inside a single contact collection.
        var fields: [Int: Set<Int>] = [:]
        for element in elements {
            guard let parent = IOHIDElementGetParent(element) else { continue }
            let page = IOHIDElementGetUsagePage(element), usage = IOHIDElementGetUsage(element)
            let kind = page == 13 && usage == 0x42 ? 1 : page == 1 && usage == 0x30 ? 2 : page == 1 && usage == 0x31 ? 3 : 0
            if kind != 0 { fields[Int(IOHIDElementGetCookie(parent)), default: []].insert(kind) }
        }
        guard fields.values.contains(where: { $0 == [1,2,3] }) else { return nil }
        self.device = device
    }

    @discardableResult func open(_ desired: Access) -> IOReturn {
        guard !invalidated else { return kIOReturnNoDevice }
        close()
        guard desired != .closed else { return kIOReturnSuccess }
        let options = desired == .exclusive ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice) : 0
        let code = IOHIDDeviceOpen(device, options)
        guard code == kIOReturnSuccess else { return code }
        access = desired
        let context = Unmanaged.passUnretained(self).toOpaque()
        // During unlocked monitoring, no X/Y or contact identifiers are read.
        var matches: [[String:Int]] = [["UsagePage": 13, "Usage": 0x42]]
        if desired == .exclusive {
            matches += [["UsagePage": 13, "Usage": 0x51], ["UsagePage": 1, "Usage": 0x30], ["UsagePage": 1, "Usage": 0x31]]
        }
        IOHIDDeviceSetInputValueMatchingMultiple(device, matches as CFArray)
        IOHIDDeviceRegisterInputValueCallback(device, inputValue, context)
        IOHIDDeviceRegisterRemovalCallback(device, deviceRemoved, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        return kIOReturnSuccess
    }

    func close() {
        generation += 1; queued = false
        if access != .closed {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            let flags = access == .exclusive ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice) : 0
            let result = IOHIDDeviceClose(device, flags)
            // A failed exclusive close is unsafe: terminating this process releases its HID client.
            if result != kIOReturnSuccess && access == .exclusive && !invalidated {
                fputs("TouchGuard: exclusive close failed; exiting to release device.\n", stderr)
                exit(2)
            }
        }
        access = .closed; slots.removeAll()
    }

    func received(_ value: IOHIDValue) {
        guard access != .closed else { return }
        let element = IOHIDValueGetElement(value)
        guard let parent = IOHIDElementGetParent(element) else { return }
        let id = Int(IOHIDElementGetCookie(parent))
        let usage = IOHIDElementGetUsage(element), page = IOHIDElementGetUsagePage(element)
        let raw = IOHIDValueGetIntegerValue(value)
        var slot = slots[id] ?? Slot()
        if page == 13 && usage == 0x42 {
            let down = raw != 0
            if down || slot.down { onActivity?() }
            slot.down = down
        } else if access == .exclusive {
            if page == 13 && usage == 0x51 { slot.identifier = raw }
            else if page == 1 && (usage == 0x30 || usage == 0x31) {
                let lo = IOHIDElementGetLogicalMin(element), hi = IOHIDElementGetLogicalMax(element)
                guard hi > lo else { return }
                let number = min(1, max(0, Double(raw - lo) / Double(hi - lo)))
                if usage == 0x30 { slot.x = number } else { slot.y = number }
            } else { return }
        } else { return }
        slots[id] = slot
        // Coalesce the fields of a digitizer report; do not interpret incomplete coordinates.
        guard !queued else { return }
        queued = true
        let version = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == version, self.access != .closed else { return }
            self.queued = false
            let active = self.slots.compactMap { id, slot -> Contact? in
                guard slot.down else { return nil }
                return Contact(slot: id, identifier: slot.identifier, x: slot.x, y: slot.y)
            }
            self.onContacts?(active)
        }
    }
    func removed() {
        invalidated = true
        onRemoval?()
    }
    deinit { close() }
}

final class PassthroughPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
final class BubbleView: NSView {
    var progress: Double = 0 { didSet { if progress != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 17, yRadius: 17)
        NSColor(white: 0.13, alpha: 0.94).setFill(); shape.fill()
        let color = NSColor.systemOrange
        color.withAlphaComponent(0.8).setStroke(); shape.lineWidth = 1.4; shape.stroke()
        let icon = NSImage(systemSymbolName: "hand.tap.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 21, weight: .semibold))
        icon?.draw(in: NSRect(x: 12, y: 14, width: 24, height: 24), from: .zero, operation: .sourceOver, fraction: 1)
        let title = progress >= 1 ? "松手解锁" : "长按 2 秒解锁"
        (title as NSString).draw(at: NSPoint(x: 44, y: 9), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
        ("仅触屏 · ⌃⇧U 暂停" as NSString).draw(at: NSPoint(x: 44, y: 30), withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.lightGray])
        if progress > 0 {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: 8, y: bounds.height - 5, width: (bounds.width - 16) * progress, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

final class Controller: NSObject, NSApplicationDelegate {
    private var state = LockState()
    private var device: TouchDevice?
    private var panel: PassthroughPanel!
    private var bubble: BubbleView!
    private var status: NSStatusItem!
    private var statusLabel: NSMenuItem!
    private var lockItem: NSMenuItem!
    private var unlockItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var ticker: Timer?
    private var screen: NSScreen?
    private var region = TouchRegion(minX: 0, minY: 0, maxX: 0, maxY: 0)
    private var observers: [NSObjectProtocol] = []
    private var lastPhase: Phase?
    private let time = { ProcessInfo.processInfo.systemUptime }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        makePanel(); makeMenu(); registerHotKey()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.emergencyPause() })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        ticker = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker!, forMode: .common)
        refresh()
    }
    private func makePanel() {
        panel = PassthroughPanel(contentRect: NSRect(x: 0, y: 0, width: 198, height: 55),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        // Physical mouse and trackpad go through even the visible floating control.
        panel.ignoresMouseEvents = true
        bubble = BubbleView(frame: NSRect(x: 0, y: 0, width: 198, height: 55))
        panel.contentView = bubble
    }
    private func locateScreen() -> Bool {
        guard #available(macOS 27.0, *) else { return false }
        let candidates = NSScreen.screens.filter { $0.touchCapabilities.contains(.multiTouch) }
        guard candidates.count == 1, let screen = candidates.first,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              abs(CGDisplayRotation(CGDirectDisplayID(number.uint32Value))) < 0.01 else { return false }
        self.screen = screen
        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.maxX - panel.frame.width - 17, y: f.maxY - panel.frame.height - 25))
        let frame = screen.frame, p = panel.frame
        region = TouchRegion(minX: (p.minX-frame.minX)/frame.width, minY: (frame.maxY-p.maxY)/frame.height,
                             maxX: (p.maxX-frame.minX)/frame.width, maxY: (frame.maxY-p.minY)/frame.height)
        return true
    }
    private func makeMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        statusLabel = NSMenuItem(title: "仅触屏 · 未开启", action: nil, keyEquivalent: "")
        menu.addItem(statusLabel); menu.addItem(.separator())
        lockItem = NSMenuItem(title: "开启触屏防误触", action: #selector(startLock), keyEquivalent: "")
        lockItem.target = self; menu.addItem(lockItem)
        unlockItem = NSMenuItem(title: "解锁触屏（保留自动锁定）", action: #selector(unlockTouch), keyEquivalent: "")
        unlockItem.target = self; menu.addItem(unlockItem)
        pauseItem = NSMenuItem(title: "暂停保护（关闭自动锁）", action: #selector(pauseMenu), keyEquivalent: "u")
        pauseItem.keyEquivalentModifierMask = [.control, .shift]
        pauseItem.target = self; menu.addItem(pauseItem)
        let help = NSMenuItem(title: "使用说明与权限", action: #selector(showHelp), keyEquivalent: "")
        help.target = self; menu.addItem(help)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 TouchGuard", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self; menu.addItem(quitItem); status.menu = menu
    }
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        if InstallEventHandler(GetApplicationEventTarget(), globalHotKeyHandler, 1, &spec, context, &handler) == noErr {
            if RegisterEventHotKey(UInt32(kVK_ANSI_U), UInt32(controlKey | shiftKey), hotKeyID, GetApplicationEventTarget(), 0, &hotkey) != noErr {
                hotkey = nil
            }
        }
    }
    @objc private func startLock() {
        guard state.phase != .locked else { return }
        guard hotkey != nil else { alert("无法注册紧急暂停快捷键", "TouchGuard 不会锁定。请释放 Control + Shift + U 后重试。"); return }
        guard locateScreen() else { emergencyPause(); alert("无法识别唯一的直接触屏", "目前支持一个未旋转的多点触屏；不会影响任何鼠标或键盘。"); return }
        if device == nil {
            guard let fresh = TouchDevice() else { alert("无法识别独立触屏设备", "为防止误锁鼠标或键盘，TouchGuard 仅操作独立触屏数字化器。"); return }
            fresh.onActivity = { [weak self] in guard let self else { return }; self.state.noteTouch(now: self.time()) }
            fresh.onContacts = { [weak self] contacts in self?.contactChanged(contacts) }
            fresh.onRemoval = { [weak self] in self?.emergencyPause() }
            device = fresh
        }
        guard let device else { return }
        let result = device.open(.exclusive)
        guard result == kIOReturnSuccess else {
            emergencyPause()
            if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
            alert("系统不允许单独锁定触屏", "请在隐私与安全性 → 输入监控中允许 TouchGuard，重启后尝试。错误码：0x\(String(UInt32(bitPattern: result), radix: 16))。未自动降级为全屏鼠标拦截。")
            return
        }
        state.enable(now: time()); refresh()
    }
    private func contactChanged(_ contacts: [Contact]) {
        let action = state.receive(contacts, region: region, now: time())
        if action == .unlock { unlockTouch() }
    }
    @objc private func unlockTouch() {
        guard state.phase == .locked, let device else { return }
        // Release exclusive access before starting nonexclusive inactivity monitoring.
        let status = device.open(.monitor)
        if status == kIOReturnSuccess { state.unlock(now: time()) }
        else {
            emergencyPause()
            alert("触屏已释放", "无法启动接触状态监测，自动锁定已暂停。")
        }
        refresh()
    }
    func emergencyPause() {
        state.pause(now: time())
        device?.close(); device = nil; screen = nil
        refresh()
    }
    @objc private func pauseMenu() { emergencyPause() }
    @objc private func screenChanged() { emergencyPause() }
    private func tick() {
        if state.phase == .locked && (device?.access != .exclusive || !panel.isVisible) {
            emergencyPause(); return
        }
        if state.phase == .ready {
            guard device?.access == .monitor else { emergencyPause(); return }
            if state.contacts > 0 { state.noteTouch(now: time()) }
            if state.tick(now: time(), monitorHealthy: true) == .lock { startLock() }
        }
        if state.phase == .locked { bubble.progress = state.progress(now: time()) }
    }
    private func refresh() {
        guard status != nil, panel != nil else { return }
        if state.phase == .locked {
            bubble.progress = state.progress(now: time())
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else { panel.orderOut(nil) }
        guard state.phase != lastPhase else { return }
        let symbol = state.phase == .locked ? "lock.fill" : "lock.open"
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "TouchGuard")
        status.button?.image?.isTemplate = true
        statusLabel.title = state.phase == .locked ? "触屏已锁 · 鼠标正常" : state.phase == .ready ? "已解锁 · 5 分钟无触屏自动锁" : "仅触屏 · 未开启"
        lockItem.isEnabled = state.phase != .locked
        lockItem.title = state.phase == .ready ? "立即锁定触屏" : "开启触屏防误触"
        unlockItem.isEnabled = state.phase == .locked
        pauseItem.isEnabled = state.phase != .paused
        lastPhase = state.phase
    }
    @objc private func showHelp() {
        alert("TouchGuard · 仅触屏", "只锁定独立手指触屏，鼠标、触控板、键盘及独立手写笔均不受影响。\n长按浮动图标两秒后松手解锁；也可用鼠标点击菜单栏选择「解锁触屏」。五分钟无触屏活动自动锁定。\n紧急暂停：Control + Shift + U；也可用鼠标从菜单栏退出。\n需要输入监控权限。仅在锁定时临时计算触点位置，不保存输入或联网。")
    }
    private func alert(_ title: String, _ description: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = description; a.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true); a.runModal()
    }
    @objc private func quit() { emergencyPause(); NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        emergencyPause(); ticker?.invalidate()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

let app = NSApplication.shared
if CommandLine.arguments.contains("--check-touch-device") {
    guard let touch = TouchDevice() else { print("No unique independent absolute-coordinate touchscreen"); exit(1) }
    let result = touch.open(.exclusive)
    if result == kIOReturnSuccess {
        touch.close()
        print("Independent touchscreen exclusive open-and-close: OK")
        exit(0)
    }
    print("Touchscreen exclusive open failed: 0x\(String(UInt32(bitPattern: result), radix: 16))")
    exit(1)
}
let controller = Controller()
app.delegate = controller
app.run()
