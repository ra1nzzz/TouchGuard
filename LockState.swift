import Foundation

enum Phase { case paused, ready, locked }
enum Input { case move, scroll, down(Int), up(Int), drag(Int), gesture }

struct LockState {
    static let holdSeconds: TimeInterval = 2
    static let idleSeconds: TimeInterval = 300
    private(set) var phase: Phase = .paused
    private(set) var lastActivity: TimeInterval = 0
    private(set) var holdStart: TimeInterval?
    private var consumed: Set<Int> = []
    private var passed: Set<Int> = []
    private var lockOnRelease = false

    mutating func enable(now: TimeInterval) {
        phase = .locked; lastActivity = now
        holdStart = nil; lockOnRelease = false
    }
    mutating func pause(now: TimeInterval) {
        phase = .paused; lastActivity = now
        holdStart = nil; lockOnRelease = false
    }
    mutating func unlock(now: TimeInterval) {
        if phase != .paused { phase = .ready }
        lastActivity = now; holdStart = nil; lockOnRelease = false
    }
    mutating func input(_ event: Input, inside: Bool, now: TimeInterval) -> Bool {
        // A suppressed down must always have its matching up suppressed too.
        switch event {
        case .up(let button) where consumed.contains(button):
            consumed.remove(button)
            if button == 0 {
                if lockOnRelease && inside && phase == .ready { enable(now: now) }
                else if phase == .locked && inside, let start = holdStart,
                        now - start >= Self.holdSeconds { unlock(now: now) }
                holdStart = nil; lockOnRelease = false
            }
            return true
        case .drag(let button) where consumed.contains(button):
            if button == 0 && !inside { holdStart = nil; lockOnRelease = false }
            return true
        case .up(let button) where passed.contains(button):
            passed.remove(button); lastActivity = now
            return false
        case .drag(let button) where passed.contains(button):
            lastActivity = now
            return false
        default: break
        }
        if phase == .paused { return false }
        if phase == .ready {
            lastActivity = now
            if case .down(0) = event, inside {
                consumed.insert(0); lockOnRelease = true
                return true
            }
            if case .down(let button) = event { passed.insert(button) }
            return false
        }
        switch event {
        case .move:
            if !inside { holdStart = nil }
            return false // cursor can still reach the unlock icon
        case .down(let button):
            consumed.insert(button)
            if button == 0 && inside { holdStart = now }
            return true
        case .up, .drag, .scroll, .gesture:
            return true
        }
    }
    mutating func noteTouch(now: TimeInterval) {
        if phase == .ready { lastActivity = now }
    }
    mutating func tick(now: TimeInterval, allowIdleLock: Bool = true) {
        if allowIdleLock && phase == .ready && passed.isEmpty && consumed.isEmpty && now - lastActivity >= Self.idleSeconds {
            enable(now: now)
        }
        if phase == .locked, let start = holdStart, now - start >= Self.holdSeconds {
            unlock(now: now)
        }
    }
    func progress(now: TimeInterval) -> Double {
        guard let start = holdStart else { return 0 }
        return min(1, max(0, (now - start) / Self.holdSeconds))
    }
}
