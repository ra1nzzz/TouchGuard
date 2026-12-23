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
    let controller = Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue()
    controller.emergencyPause()
    return noErr
}
private func pointerTap(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    return Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue().filter(type, event)
}

final class ShieldPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class ShieldView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.035).setFill()
        dirtyRect.fill()
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
    override func rotate(with event: NSEvent) {}
    override func swipe(with event: NSEvent) {}
    @objc func absorb(_ recognizer: NSGestureRecognizer) {}
    func configure() {
        allowedTouchTypes = [.direct]
        let click = NSClickGestureRecognizer(target: self, action: #selector(absorb(_:)))
        click.buttonMask = 0
        click.allowedTouchTypes = [.direct]
        addGestureRecognizer(click)
        let pan = NSPanGestureRecognizer(target: self, action: #selector(absorb(_:)))
        pan.buttonMask = 0
        pan.allowedTouchTypes = [.direct]
        addGestureRecognizer(pan)
    }
}

private func digitizerValue(_ context: UnsafeMutableRawPointer?, _ result: IOReturn, _ sender: UnsafeMutableRawPointer?, _ value: IOHIDValue) {
    guard result == kIOReturnSuccess, let context else { return }
    let c = Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue()
    let element = IOHIDValueGetElement(value)
    let page = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)
    // Contact state only, not coordinates, names, typed text, or device data.
    if page == 13 && (usage == 0x42 || usage == 0x54) {
        c.digitizerActivity(value: IOHIDValueGetIntegerValue(value), usage: usage)
    }
}

final class BubbleView: NSView {
    var fallbackPointer: ((Input, Bool) -> Void)?
    var idleAvailable = true { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func inside(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseDown(with event: NSEvent) { fallbackPointer?(.down(0), inside(event)) }
    override func mouseDragged(with event: NSEvent) { fallbackPointer?(.drag(0), inside(event)) }
    override func mouseUp(with event: NSEvent) { fallbackPointer?(.up(0), inside(event)) }
    var phase: Phase = .paused { didSet { needsDisplay = true } }
    var progress: Double = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 1, dy: 1)
        let shape = NSBezierPath(roundedRect: inset, xRadius: 17, yRadius: 17)
        NSColor(calibratedWhite: 0.13, alpha: 0.96).setFill(); shape.fill()
        let accent = phase == .locked ? NSColor.systemOrange : NSColor.systemGreen
        accent.withAlphaComponent(0.7).setStroke(); shape.lineWidth = 1.4; shape.stroke()
        let config = NSImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
        let image = NSImage(systemSymbolName: phase == .locked ? "lock.fill" : "lock.open.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config)
        if let image {
            let icon = NSRect(x: 12, y: 13, width: 24, height: 24)
            accent.set()
            image.draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1)
        }
        let title = phase == .locked ? "长按 2 秒解锁" : "点击锁定"
        let subtitle = phase == .locked ? "⌃⇧U 紧急暂停" : idleAvailable ? "闲置 5 分钟自动锁" : "触屏监测待确认"
        (title as NSString).draw(at: NSPoint(x: 43, y: 8), withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
        (subtitle as NSString).draw(at: NSPoint(x: 43, y: 26), withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.lightGray])
        if progress > 0 {
            accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 9, y: bounds.height - 5, width: (bounds.width - 18) * progress, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

final class Controller: NSObject, NSApplicationDelegate {
    private var state = LockState()
    private var panel: NSPanel!
    private var shields: [ShieldPanel] = []
    private var directPress: NSPressGestureRecognizer!
    private var directClick: NSClickGestureRecognizer!
    private var directHeld = false
    private var directTouchScreen = false
    private var digitizer: IOHIDManager?
    private var digitizerOpen = false
    private var seenContact = false
    private var contactActive = false
    private var digitizerStatus: NSMenuItem!
    private var lastVisualPhase: Phase?
    private var lastIdleAvailable: Bool?
    private var bubble: BubbleView!
    private var ticker: Timer?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var status: NSStatusItem!
    private var statusLabel: NSMenuItem!
    private var toggleItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var lastPhase: Phase = .paused
    private let time = { ProcessInfo.processInfo.systemUptime }
    private var wakeObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if #available(macOS 27.0, *) {
            directTouchScreen = NSScreen.screens.contains { $0.touchCapabilities.contains(.multiTouch) }
        }
        makePanel()
        makeMenu()
        // Connecting digitizer input is deferred until the user starts protection.
        registerHotKey()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            wakeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.emergencyPause() })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        ticker = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker!, forMode: .common)
        refresh()
    }
    private func makePanel() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 183, height: 51),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        if #available(macOS 27.3, *) { panel.disablesDirectTouchSystemGestures = false }
        bubble = BubbleView(frame: NSRect(x: 0, y: 0, width: 183, height: 51))
        panel.contentView = bubble
        bubble.allowedTouchTypes = [.direct]
        bubble.fallbackPointer = { [weak self] event, inside in
            guard let self, !self.directHeld else { return }
            _ = self.state.input(event, inside: inside, now: self.time())
            self.refresh()
        }
        directPress = NSPressGestureRecognizer(target: self, action: #selector(screenLongPress(_:)))
        directPress.buttonMask = 0
        directPress.allowedTouchTypes = [.direct]
        directPress.minimumPressDuration = 2
        directPress.numberOfTouchesRequired = 1
        directPress.allowableMovement = 15
        bubble.addGestureRecognizer(directPress)
        directClick = NSClickGestureRecognizer(target: self, action: #selector(screenTap(_:)))
        directClick.buttonMask = 0
        directClick.allowedTouchTypes = [.direct]
        bubble.addGestureRecognizer(directClick)
        positionPanel()
    }
    private var idleAvailable: Bool { !directTouchScreen || (digitizerOpen && seenContact) }

    // Open the digitizer non-exclusively. Only tip/contact-count changes reset the idle clock.
    private func startDigitizer() {
        guard directTouchScreen, digitizer == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatchingMultiple(manager, [
            ["PrimaryUsagePage": 13, "PrimaryUsage": 4],
            ["PrimaryUsagePage": 13, "PrimaryUsage": 2],
            ["DeviceUsagePage": 13, "DeviceUsage": 4],
            ["DeviceUsagePage": 13, "DeviceUsage": 2]
        ] as CFArray)
        IOHIDManagerSetInputValueMatchingMultiple(manager, [
            ["UsagePage": 13, "Usage": 0x42],
            ["UsagePage": 13, "Usage": 0x54]
        ] as CFArray)
        IOHIDManagerRegisterInputValueCallback(manager, digitizerValue, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let result = IOHIDManagerOpen(manager, 0)
        digitizer = manager
        digitizerOpen = result == kIOReturnSuccess
    }
    func digitizerActivity(value: Int, usage: UInt32) {
        if value > 0 {
            seenContact = true
            contactActive = true
            state.noteTouch(now: time())
        } else if contactActive {
            contactActive = false
            state.noteTouch(now: time())
        }
    }
    private func stopDigitizer() {
        guard let manager = digitizer else { return }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, 0)
        digitizer = nil; digitizerOpen = false; seenContact = false; contactActive = false
    }
    @objc private func screenLongPress(_ recognizer: NSPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            if state.phase == .locked {
                directHeld = true
                bubble.progress = 1
            }
        case .ended:
            if directHeld && state.phase == .locked { state.unlock(now: time()) }
            directHeld = false; refresh()
        case .failed, .cancelled:
            directHeld = false; refresh()
        default: break
        }
    }
    @objc private func screenTap(_ recognizer: NSClickGestureRecognizer) {
        guard recognizer.state == .ended, state.phase == .ready else { return }
        state.enable(now: time()); refresh()
    }
    private func showShields() {
        guard shields.isEmpty else { return }
        for screen in NSScreen.screens {
            let shield = ShieldPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            shield.setFrame(screen.frame, display: false)
            shield.isOpaque = false; shield.backgroundColor = NSColor(white: 0, alpha: 0.035)
            shield.hasShadow = false; shield.level = .screenSaver
            shield.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            shield.hidesOnDeactivate = false; shield.ignoresMouseEvents = false
            if #available(macOS 27.3, *) { shield.disablesDirectTouchSystemGestures = true }
            let view = ShieldView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.configure(); shield.contentView = view
            shields.append(shield)
            shield.orderFrontRegardless()
        }
        panel.orderFrontRegardless()
    }
    private func hideShields() {
        for shield in shields { shield.orderOut(nil) }
        shields.removeAll()
    }
    private func positionPanel() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.maxX - panel.frame.width - 17, y: f.maxY - panel.frame.height - 25))
    }
    @objc private func screenChanged() {
        emergencyPause()
        positionPanel()
    }
    private func makeMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        statusLabel = NSMenuItem(title: "防误触未开启", action: nil, keyEquivalent: "")
        menu.addItem(statusLabel)
        digitizerStatus = NSMenuItem(title: "触屏监测：未开启", action: nil, keyEquivalent: "")
        menu.addItem(digitizerStatus)
        menu.addItem(.separator())
        toggleItem = NSMenuItem(title: "开启防误触", action: #selector(startLock), keyEquivalent: "")
        toggleItem.target = self; menu.addItem(toggleItem)
        pauseItem = NSMenuItem(title: "暂停防误触（关闭自动锁）", action: #selector(pauseFromMenu), keyEquivalent: "u")
        pauseItem.keyEquivalentModifierMask = [.control, .shift]
        pauseItem.target = self; menu.addItem(pauseItem)
        let help = NSMenuItem(title: "使用说明与权限", action: #selector(showHelp), keyEquivalent: "")
        help.target = self; menu.addItem(help)
        menu.addItem(.separator())
        let exit = NSMenuItem(title: "退出 TouchGuard", action: #selector(quit), keyEquivalent: "q")
        exit.target = self; menu.addItem(exit)
        status.menu = menu
    }
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), globalHotKeyHandler, 1, &spec, context, &handler)
        if installed == noErr {
            let result = RegisterEventHotKey(UInt32(kVK_ANSI_U), UInt32(controlKey | shiftKey), hotKeyID,
                                             GetApplicationEventTarget(), 0, &hotkey)
            if result != noErr { hotkey = nil }
        }
    }
    private func installTap() -> Bool {
        if let tap, CGEvent.tapIsEnabled(tap: tap) { return true }
        removeTap()
        let events: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
              .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
              .mouseMoved, .scrollWheel]
        // AppKit gesture event raw values for magnify/swipe/rotate may appear in a session tap.
        let gestureValues: [UInt32] = [18, 19, 20, 29, 30, 31, 32, 33, 34]
        var mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        for g in gestureValues { mask |= CGEventMask(1) << g }
        guard let newTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                  options: .defaultTap, eventsOfInterest: mask, callback: pointerTap,
                  userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else { return false }
        tap = newTap; source = newSource
        CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        return CGEvent.tapIsEnabled(tap: newTap)
    }
    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        self.tap = nil; self.source = nil
    }
    @objc private func startLock() {
        guard hotkey != nil else {
            alert("紧急解锁快捷键未能注册", "为避免锁住鼠标，TouchGuard 不会开启。请退出可能占用 Control+Shift+U 的软件后重试。")
            return
        }
        guard AXIsProcessTrusted() else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            alert("需要辅助功能权限", "在系统设置 → 隐私与安全性 → 辅助功能中允许 TouchGuard，然后重新选择菜单栏「开启防误触」。")
            return
        }
        guard installTap() else {
            alert("无法建立触控过滤", "请确认辅助功能已开启。如果仍失败，在输入监控中允许 TouchGuard 后重新打开。为安全起见，当前未锁定。")
            return
        }
        if directTouchScreen && digitizer == nil {
            if !CGPreflightListenEventAccess() {
                _ = CGRequestListenEventAccess()
            }
            startDigitizer()
        }
        positionPanel(); state.enable(now: time()); refresh()
    }
    @objc private func pauseFromMenu() { emergencyPause() }
    func emergencyPause() {
        state.pause(now: time()); directHeld = false; refresh(); stopDigitizer()
        // Keep the filter installed until matching releases are swallowed; it passes all other input.
    }
    @objc private func showHelp() {
        alert("TouchGuard 防误触", "菜单栏开启后，鼠标点击、拖动、滚动将被拦截；光标可以移动。悬浮图标长按 2 秒解锁（手指按够两秒后松开），5 分钟没有触屏或指针操作自动重新锁定；解锁时单击图标可立即锁定。\n\n紧急暂停：Control + Shift + U。键盘正常使用。若需要，也可用 Command + Option + Esc 强制退出。\n\n不读取或保存键盘输入，不联网。系统安全界面和部分系统级触控板手势可能不受过滤。若触屏监测尚未收到接触事件，自动锁定暂缓；请确认输入监控权限。")
    }
    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    private func tick() {
        if state.phase != .paused {
            if state.phase == .locked && (shields.count != NSScreen.screens.count || shields.contains(where: { !$0.isVisible })) {
                emergencyPause(); return
            }
            guard let tap, CGEvent.tapIsEnabled(tap: tap), panel.isVisible else {
                emergencyPause(); return
            }
            if contactActive { state.noteTouch(now: time()) }
            state.tick(now: time(), allowIdleLock: idleAvailable)
        }
        refresh()
    }
    private func refresh() {
        guard panel != nil, status != nil else { return }
        bubble.phase = state.phase
        bubble.progress = directHeld ? 1 : state.progress(now: time())
        bubble.idleAvailable = idleAvailable
        if state.phase == .locked { showShields() } else { hideShields() }
        if state.phase == .paused { panel.orderOut(nil) }
        else if !panel.isVisible { panel.orderFrontRegardless() }
        if state.phase != lastVisualPhase {
            directPress.isEnabled = state.phase == .locked
            directClick.isEnabled = state.phase == .ready
            lastVisualPhase = state.phase
        }
        if lastIdleAvailable != idleAvailable || state.phase != lastPhase {
            digitizerStatus.title = !directTouchScreen ? "触屏监测：无直接触屏" : state.phase == .paused ? "触屏监测：未开启" : idleAvailable ? "触屏监测：已收到接触" : "触屏监测：等待输入监控/触摸"
            lastIdleAvailable = idleAvailable
        }
        if state.phase != lastPhase || status.button?.image == nil {
            let symbol = state.phase == .locked ? "lock.fill" : "lock.open"
            status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "TouchGuard")
            status.button?.image?.isTemplate = true
            statusLabel.title = state.phase == .locked ? "防误触已锁定" : state.phase == .ready ? "已解锁 · 5 分钟自动锁" : "防误触未开启"
            toggleItem.title = state.phase == .ready ? "立即锁定" : "开启防误触"
            pauseItem.isEnabled = state.phase != .paused
            lastPhase = state.phase
        }
    }
    func filter(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            emergencyPause()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let input: Input
        switch type {
        case .mouseMoved: input = .move
        case .scrollWheel: input = .scroll
        case .leftMouseDown: input = .down(0)
        case .leftMouseUp: input = .up(0)
        case .leftMouseDragged: input = .drag(0)
        case .rightMouseDown: input = .down(1)
        case .rightMouseUp: input = .up(1)
        case .rightMouseDragged: input = .drag(1)
        case .otherMouseDown: input = .down(Int(event.getIntegerValueField(.mouseEventButtonNumber)))
        case .otherMouseUp: input = .up(Int(event.getIntegerValueField(.mouseEventButtonNumber)))
        case .otherMouseDragged: input = .drag(Int(event.getIntegerValueField(.mouseEventButtonNumber)))
        default: input = .gesture
        }
        let h = NSScreen.screens.first?.frame.maxY ?? 0
        let inside = panel.isVisible && panel.frame.contains(NSPoint(x: event.location.x, y: h - event.location.y))
        let old = state.phase
        let consume = state.input(input, inside: inside, now: time())
        if old != state.phase { refresh() }
        return consume ? nil : Unmanaged.passUnretained(event)
    }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        hideShields(); stopDigitizer(); removeTap(); ticker?.invalidate()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
        for observer in wakeObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

let app = NSApplication.shared
if CommandLine.arguments.contains("--check-hotkey") {
    var reference: EventHotKeyRef?
    let result = RegisterEventHotKey(UInt32(kVK_ANSI_U), UInt32(controlKey | shiftKey), hotKeyID, GetApplicationEventTarget(), 0, &reference)
    if let reference { UnregisterEventHotKey(reference) }
    print("Control + Shift + U registration: \(result == noErr ? "OK" : "FAILED (\(result))")")
    exit(result == noErr ? 0 : 1)
}
let controller = Controller()
app.delegate = controller
app.run()
