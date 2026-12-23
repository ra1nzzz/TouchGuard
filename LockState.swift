import Foundation

enum Phase { case paused, ready, locked }
enum TouchAction { case none, lock, unlock }

struct Contact {
    let slot: Int
    let identifier: Int?
    let x: Double?
    let y: Double?
}

struct TouchRegion {
    let minX: Double, minY: Double, maxX: Double, maxY: Double
    func contains(_ c: Contact) -> Bool? {
        guard let x = c.x, let y = c.y else { return nil }
        return x >= minX && x <= maxX && y >= minY && y <= maxY
    }
}

/// Pure touch-only state. No mouse or keyboard input is observed.
struct LockState {
    static let holdSeconds: TimeInterval = 2
    static let idleSeconds: TimeInterval = 300
    private(set) var phase: Phase = .paused
    private(set) var lastTouch: TimeInterval = 0
    private(set) var contacts = 0
    private(set) var holdStart: TimeInterval?
    private var candidate: Contact?
    private var invalid = false

    mutating func enable(now: TimeInterval) {
        phase = .locked; lastTouch = now; contacts = 0
        resetHold()
    }
    mutating func unlock(now: TimeInterval) {
        guard phase != .paused else { return }
        phase = .ready; lastTouch = now; contacts = 0
        resetHold()
    }
    mutating func pause(now: TimeInterval) {
        phase = .paused; lastTouch = now; contacts = 0
        resetHold()
    }
    mutating func noteTouch(now: TimeInterval) {
        if phase == .ready { lastTouch = now }
    }
    private mutating func resetHold() {
        holdStart = nil; candidate = nil; invalid = false
    }
    mutating func receive(_ active: [Contact], region: TouchRegion, now: TimeInterval) -> TouchAction {
        let previous = contacts
        contacts = active.count
        if phase == .paused { return .none }
        if phase == .ready {
            if previous > 0 || contacts > 0 { lastTouch = now }
            return .none
        }
        if contacts == 0 {
            let shouldUnlock = previous > 0 && !invalid && holdStart.map { now - $0 >= Self.holdSeconds } == true
            resetHold()
            return shouldUnlock ? .unlock : .none
        }
        guard contacts == 1, let finger = active.first else {
            invalid = true; holdStart = nil
            return .none
        }
        if previous == 0 { resetHold() }
        if let candidate {
            if candidate.slot != finger.slot ||
                (candidate.identifier != nil && finger.identifier != nil && candidate.identifier != finger.identifier) {
                invalid = true; holdStart = nil
            }
        } else { candidate = finger }
        guard !invalid else { return .none }
        if let inside = region.contains(finger) {
            if inside {
                if holdStart == nil { holdStart = now }
            } else { invalid = true; holdStart = nil }
        }
        return .none
    }
    func tick(now: TimeInterval, monitorHealthy: Bool) -> TouchAction {
        phase == .ready && monitorHealthy && contacts == 0 && now - lastTouch >= Self.idleSeconds ? .lock : .none
    }
    func progress(now: TimeInterval) -> Double {
        guard let start = holdStart, !invalid else { return 0 }
        return min(1, max(0, (now - start) / Self.holdSeconds))
    }
}
