// ScrollFix: small replacement for Logi Options+ on an MX Master, with a menu bar menu.
//
//  1. Reverses scroll direction for mouse wheels only, leaving the trackpad alone, and
//     turns wheel notches into smooth gliding scrolls (like Logi Options+ did).
//     Trackpads send "continuous" scroll events, mouse wheels send discrete ones.
//  2. Thumb (gesture) button: click and hold-and-move run Mission Control actions.
//     The mouse only reports this button when software asks it to, over Logitech's
//     HID++ protocol; we ask it ourselves (and again whenever the mouse reconnects).
//  3. MX Keys / MX Mechanical: top row as media keys or F1–F12 (also over HID++).
//  Works with devices paired over Bluetooth and through a Logitech USB receiver.
//
// Settings live in UserDefaults (domain local.scrollfix), changed from the menu bar,
// so changing them never needs a rebuild (a rebuild makes macOS drop the permission).

import AppKit
import ApplicationServices
import IOKit.hid

// MARK: - Settings

enum Action: String, CaseIterable {
    case missionControl, appWindows, spaceLeft, spaceRight, showDesktop, nothing
    var title: String {
        switch self {
        case .missionControl: "Mission Control"
        case .appWindows: "App Windows"
        case .spaceLeft: "Desktop to the Left"
        case .spaceRight: "Desktop to the Right"
        case .showDesktop: "Show Desktop"
        case .nothing: "Nothing"
        }
    }
}

enum Gesture: String, CaseIterable {
    case click, up, down, left, right
    var title: String {
        switch self {
        case .click: "Click"
        case .up: "Hold + Move Up"
        case .down: "Hold + Move Down"
        case .left: "Hold + Move Left"
        case .right: "Hold + Move Right"
        }
    }
    var defaultAction: Action {
        switch self {
        case .click, .up: .missionControl
        case .down: .appWindows
        case .left: .spaceLeft
        case .right: .spaceRight
        }
    }
}

let distances: [(String, Int)] = [("Short", 80), ("Medium", 150), ("Long", 250)]

let defaults = UserDefaults.standard
defaults.register(defaults: [
    "reverseVertical": true,
    "reverseHorizontal": true,
    "gestureDistance": 150,
    "actionGap": 0.4,         // seconds between thumb-button actions (desktop slide time)
    "topRowMediaKeys": true,  // keyboard: volume etc. by default, Fn + key for F1–F12
    "smoothScrolling": true,
    "scrollSpeed": 60,        // pixels per wheel step
    "sidewaysAsSwipe": true,  // thumb wheel scrolls like a trackpad swipe (for paging views)
    "swipeEndDelay": 0.05,    // seconds without thumb-wheel ticks before the swipe ends
    "swipeScale": 1.0,        // multiplier on thumb-wheel distance
    "swipeMomentum": false,   // coast after a swipe, like lifting fingers off a trackpad
    "swipeFriction": 0.95,    // coast slowdown per frame (higher = longer coast)
    "swipeAccelScale": 0.01,  // trackpad "accelerated delta" units per pixel (Calendar pages by these)
    // Fine-tuning, no menu (change with `defaults write local.scrollfix <key> <value>`):
    "scrollAccel": 2.0,       // extra speed for quick successive steps, 1 = none
    "scrollGlide": 0.14,      // share of the remaining distance scrolled per frame (higher = shorter glide)
    "scrollUseDelta": false,  // scale by macOS's step size (its own, very steep acceleration)
])

let scrollSpeeds: [(String, Int)] = [("Slow", 40), ("Medium", 60), ("Fast", 90), ("Very Fast", 130)]

// Cached copies: the scroll callback runs on every wheel tick.
nonisolated(unsafe) var reverseVertical = defaults.bool(forKey: "reverseVertical")
nonisolated(unsafe) var reverseHorizontal = defaults.bool(forKey: "reverseHorizontal")

func action(for g: Gesture) -> Action {
    defaults.string(forKey: "gesture." + g.rawValue).flatMap(Action.init) ?? g.defaultAction
}

// MARK: - Actions (the default macOS Mission Control keyboard shortcuts)

// macOS ignores a desktop/Mission Control shortcut while the previous one is still
// animating, so actions are queued at least `actionGap` seconds apart instead of dropped.
nonisolated(unsafe) var nextActionTime = 0.0

func perform(_ action: Action) {
    guard action != .nothing else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let gap = max(0, defaults.double(forKey: "actionGap"))
    let at = max(now, nextActionTime)
    nextActionTime = at + gap
    if at - now < 0.005 { send(action) }
    else { DispatchQueue.main.asyncAfter(deadline: .now() + (at - now)) { send(action) } }
}

/// Presses the shortcut like a hand would: Control down, key down, key up, Control up.
func send(_ action: Action) {
    let key: CGKeyCode
    var withControl = true
    switch action {
    case .missionControl: key = 126  // ↑
    case .appWindows: key = 125      // ↓
    case .spaceLeft: key = 123       // ←
    case .spaceRight: key = 124      // →
    case .showDesktop: key = 103; withControl = false  // F11
    case .nothing: return
    }
    let src = CGEventSource(stateID: .privateState)
    let arrowFlags: CGEventFlags = [.maskSecondaryFn, .maskNumericPad]  // what real arrow keys carry
    var events: [(CGKeyCode, Bool, CGEventFlags)] = []
    if withControl {
        events.append((59, true, [.maskControl]))
        events.append((key, true, arrowFlags.union(.maskControl)))
        events.append((key, false, arrowFlags.union(.maskControl)))
        events.append((59, false, []))
    } else {
        events.append((key, true, [.maskSecondaryFn]))
        events.append((key, false, [.maskSecondaryFn]))
    }
    for (code, down, flags) in events {
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }
}

// MARK: - Scroll reversal (event tap)

nonisolated(unsafe) var tap: CFMachPort?

func flip(_ e: CGEvent, delta: CGEventField, fixed: CGEventField, point: CGEventField) {
    // Read all three first: setting one can make macOS recompute the others.
    let d = e.getIntegerValueField(delta)
    let f = e.getDoubleValueField(fixed)
    let p = e.getIntegerValueField(point)
    e.setIntegerValueField(delta, value: -d)
    e.setDoubleValueField(fixed, value: -f)
    e.setIntegerValueField(point, value: -p)
}

// MARK: - Smooth scrolling
//
// Mouse wheels send one line-step per notch, which macOS scrolls in jerky jumps.
// Instead, each notch adds distance to a glide that is played out as small pixel
// scrolls at 120 Hz, easing out. Notches in quick succession (fast flicks, free-spin)
// travel further. Our own events carry a marker so the tap lets them through.

let syntheticMarker: Int64 = 0x5343_524C  // "SCRL"

final class SmoothScroller {
    var remainingX = 0.0, remainingY = 0.0  // pixels still to scroll
    var carryX = 0.0, carryY = 0.0          // sub-pixel leftovers
    var lastNotch = 0.0
    var flags: CGEventFlags = []
    var timer: Timer?
    let source = CGEventSource(stateID: .hidSystemState)

    func add(dx: Double, dy: Double, flags: CGEventFlags) {
        let now = ProcessInfo.processInfo.systemUptime
        let gap = now - lastNotch
        lastNotch = now
        // Optional extra speed for steps under 80 ms apart, scaling up to scrollAccel.
        let maxAccel = max(1, defaults.double(forKey: "scrollAccel"))
        let accel = 1 + (maxAccel - 1) * min(1, max(0, (0.08 - gap) / 0.08))
        let step = Double(defaults.integer(forKey: "scrollSpeed")) * accel
        // Turning the wheel the other way cancels what's left of the glide.
        if dy != 0 { if remainingY != 0 && (remainingY > 0) != (dy > 0) { remainingY = 0 }; remainingY += dy * step }
        if dx != 0 { if remainingX != 0 && (remainingX > 0) != (dx > 0) { remainingX = 0 }; remainingX += dx * step }
        self.flags = flags
        if timer == nil {
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func tick() {
        // Move a fraction of what's left each frame (ease-out); finish small remainders.
        let glide = min(1, max(0.02, defaults.double(forKey: "scrollGlide")))
        func stepOf(_ r: Double) -> Double { abs(r) < 1 ? r : r * glide }
        let mx = stepOf(remainingX), my = stepOf(remainingY)
        remainingX -= mx; remainingY -= my
        carryX += mx; carryY += my
        let ix = Int32(carryX.rounded(.towardZero)), iy = Int32(carryY.rounded(.towardZero))
        carryX -= Double(ix); carryY -= Double(iy)
        if ix != 0 || iy != 0,
           let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                           wheel1: iy, wheel2: ix, wheel3: 0) {
            e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            e.flags = flags  // keep ⌘/⇧/⌥ so zoom and sideways scrolling still work
            e.post(tap: .cghidEventTap)
        }
        if abs(remainingX) < 0.5 && abs(remainingY) < 0.5 && abs(carryX) < 1 && abs(carryY) < 1 {
            timer?.invalidate(); timer = nil
            remainingX = 0; remainingY = 0; carryX = 0; carryY = 0
        }
    }
}

nonisolated(unsafe) let smoother = SmoothScroller()

// MARK: - Thumb wheel as a trackpad swipe
//
// Paging views (Calendar's week view, browser sidebars with spaces) only react to
// trackpad-style scrolls, and decide where to settle from how the swipe ends.
// A trackpad sends: a gesture that begins, changes and ends (fingers on the pad), then
// "momentum" scrolls that coast and slow down (fingers lifted). A wheel sends loose
// ticks, which those views ignore or misread. So a burst of thumb-wheel ticks is sent
// as one such gesture: each tick becomes a "changed" step, the gesture ends right after
// the ticks stop, and a coast follows at the speed the wheel was turning.
// As apps expect from a trackpad, each finger-phase step is preceded by a matching
// gesture event (type 29, scroll subtype), set through raw field numbers. Field values
// copy a recorded real trackpad swipe.
// Tunable without a rebuild: swipeEndDelay, swipeScale, swipeAccelScale, swipeMomentum,
// swipeFriction.

final class SwipeScroller {
    enum Phase: Int64 { case began = 1, changed = 2, ended = 4, mayBegin = 128 }
    enum Momentum: Int64 { case none = 0, begin = 1, carry = 2, end = 3 }
    var active = false          // fingers "on the pad"
    var coasting = false        // momentum running
    var carry = 0.0             // sub-pixel leftovers
    var velocity = 0.0          // px/s, smoothed
    var lastTick = 0.0
    var coastVelocity = 0.0
    var endTimer: Timer?
    var coastTimer: Timer?
    var flags: CGEventFlags = []
    let source = CGEventSource(stateID: .hidSystemState)

    func field(_ raw: UInt32) -> CGEventField { CGEventField(rawValue: raw)! }

    func add(dx raw: Int32, flags: CGEventFlags) {
        self.flags = flags
        let now = ProcessInfo.processInfo.systemUptime
        if coasting { stopCoast() }  // touching the pad stops the coast
        let dx = Double(raw) * max(0.1, defaults.double(forKey: "swipeScale"))
        if !active {
            velocity = 0
            post(.mayBegin, dx: 0)  // fingers touch down
        } else {
            let instant = dx / max(0.008, now - lastTick)
            velocity = velocity == 0 ? instant : velocity * 0.4 + instant * 0.6
        }
        lastTick = now
        post(active ? .changed : .began, dx: dx)
        active = true
        endTimer?.invalidate()
        let t = Timer(timeInterval: max(0.02, defaults.double(forKey: "swipeEndDelay")),
                      repeats: false) { [weak self] _ in self?.end() }
        RunLoop.main.add(t, forMode: .common)
        endTimer = t
    }

    func end() {
        endTimer = nil
        guard active else { return }
        active = false
        post(.ended, dx: 0)
        let v = max(-8000, min(8000, velocity))
        guard defaults.bool(forKey: "swipeMomentum"), abs(v) > 100 else { return }
        coasting = true
        coastVelocity = v
        momentum(.begin, dx: v / 120)
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.coast() }
        RunLoop.main.add(t, forMode: .common)
        coastTimer = t
    }

    func coast() {
        let friction = min(0.995, max(0.5, defaults.double(forKey: "swipeFriction")))
        coastVelocity *= friction
        let step = coastVelocity / 120
        if abs(step) < 0.5 { stopCoast(); return }
        momentum(.carry, dx: step)
    }

    func stopCoast() {
        coastTimer?.invalidate(); coastTimer = nil
        guard coasting else { return }
        coasting = false
        momentum(.end, dx: 0)
    }

    /// Whole pixels to send now; the fraction is kept for the next event.
    func pixels(_ dx: Double) -> Int32 {
        carry += dx
        let i = carry.rounded(.towardZero)
        carry -= i
        return Int32(i)
    }

    /// Natural scrolling on: what apps see is the reverse of how the finger (or wheel) moved.
    var natural: Bool { defaults.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true }

    func post(_ phase: Phase, dx: Double) {
        let location = CGEvent(source: nil)?.location ?? .zero
        let px = pixels(dx)
        if let g = CGEvent(source: source) {
            g.setIntegerValueField(field(55), value: 29)   // event type: gesture
            g.setIntegerValueField(field(110), value: 6)   // gesture subtype: scroll
            g.setIntegerValueField(field(132), value: phase.rawValue)
            g.setIntegerValueField(field(134), value: phase.rawValue)
            g.setIntegerValueField(field(135), value: 1)
            // The gesture's own copy of the distance, as a trackpad fills it in.
            let negZero = Int64(Float(-0.0).bitPattern)
            if px != 0 {
                let bits = Int64(Float(px).bitPattern)
                for f: UInt32 in [113, 114, 118] { g.setDoubleValueField(field(f), value: Double(px)) }
                g.setIntegerValueField(field(116), value: Int64(px))
                for f: UInt32 in [115, 117, 164] { g.setIntegerValueField(field(f), value: bits) }
            } else {
                for f: UInt32 in [115, 117, 164] { g.setIntegerValueField(field(f), value: negZero) }
            }
            g.setIntegerValueField(field(165), value: negZero)
            g.setIntegerValueField(field(123), value: negZero)
            g.location = location
            g.flags = flags
            g.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            g.post(tap: .cgSessionEventTap)
        }
        scroll(dx: px, phase: phase.rawValue, momentum: 0, at: location)
    }

    func momentum(_ m: Momentum, dx: Double) {
        scroll(dx: pixels(dx), phase: 0, momentum: m.rawValue,
               at: CGEvent(source: nil)?.location ?? .zero)
    }

    func scroll(dx: Int32, phase: Int64, momentum: Int64, at location: CGPoint) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: 0, wheel2: dx, wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        // Accelerated and raw deltas (kCGScrollWheelEventAcceleratedDeltaAxis2 = 175,
        // kCGScrollWheelEventRawDeltaAxis2 = 177). Calendar's week view moves by these,
        // not by the pixel delta. They're in the device's direction, before natural
        // scrolling reverses it; field 137 says the pixel delta was reversed.
        let device = Double(dx) * (natural ? -1 : 1)
        let scale = defaults.double(forKey: "swipeAccelScale")
        e.setDoubleValueField(field(175), value: device * scale)
        e.setDoubleValueField(field(177), value: (device * scale * 43).rounded())
        e.setIntegerValueField(field(137), value: natural ? 1 : 0)
        e.location = location
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        e.post(tap: .cgSessionEventTap)
    }
}

nonisolated(unsafe) let swiper = SwipeScroller()

/// Wheel steps on one axis: macOS's line delta (which already includes its own
/// acceleration), or just its sign when scrollUseDelta is off.
func notches(_ e: CGEvent, _ delta: CGEventField, _ fixed: CGEventField) -> Double {
    let d = e.getIntegerValueField(delta)
    let f = e.getDoubleValueField(fixed)
    let sign: Double = d != 0 ? (d > 0 ? 1 : -1) : (f == 0 ? 0 : (f > 0 ? 1 : -1))
    guard defaults.bool(forKey: "scrollUseDelta") else { return sign }
    return d != 0 ? Double(d) : sign
}

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    // macOS switches the tap off if it is ever slow; switch it back on.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type == .scrollWheel,
          event.getIntegerValueField(.eventSourceUserData) != syntheticMarker,  // our own glide
          event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0  // trackpad: leave alone
    else { return Unmanaged.passUnretained(event) }

    // Thumb wheel (sideways only): send as a trackpad-style swipe.
    if defaults.bool(forKey: "sidewaysAsSwipe"),
       event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0,
       event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 0 {
        let p = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let f = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        var dx = p != 0 ? p : (f == 0 ? 0 : (f > 0 ? 1 : -1))
        if dx != 0 {
            if reverseHorizontal { dx = -dx }
            swiper.add(dx: Int32(clamping: dx), flags: event.flags)
            return nil
        }
    }

    if defaults.bool(forKey: "smoothScrolling") {
        var dy = notches(event, .scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        var dx = notches(event, .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
        if reverseVertical { dy = -dy }
        if reverseHorizontal { dx = -dx }
        smoother.add(dx: dx, dy: dy, flags: event.flags)
        return nil  // replaced by the glide
    }

    if reverseVertical {
        flip(event, delta: .scrollWheelEventDeltaAxis1,
             fixed: .scrollWheelEventFixedPtDeltaAxis1, point: .scrollWheelEventPointDeltaAxis1)
    }
    if reverseHorizontal {
        flip(event, delta: .scrollWheelEventDeltaAxis2,
             fixed: .scrollWheelEventFixedPtDeltaAxis2, point: .scrollWheelEventPointDeltaAxis2)
    }
    return Unmanaged.passUnretained(event)
}

func startScrollTap() -> Bool {
    let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
    guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                    options: .defaultTap, eventsOfInterest: mask,
                                    callback: tapCallback, userInfo: nil) else { return false }
    tap = t
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
    CGEvent.tapEnable(tap: t, enable: true)
    return true
}

// MARK: - Logitech devices (HID++ 2.0, direct Bluetooth or through a USB receiver)
//
// Message: [0x11][device index][featureIndex][function<<4 | swID][params…], 20 bytes.
//  * Direct Bluetooth: one device per channel, device index 0xFF.
//  * USB receiver (Bolt/Unifying): one channel for up to six devices, index 1…6.
//    Errors and connection notices (0x41) from the receiver come as short reports (0x10).
// What works on macOS (found by github.com/RRY/lazy-mouse, matches our tests):
//  * Send with IOHIDDeviceSetValue on the vendor collection's 19-byte output element.
//    IOHIDDeviceSetReport reports success but sends nothing over Bluetooth.
//  * Receive with IOHIDDeviceRegisterInputReportCallback. A Bluetooth keyboard also
//    delivers keystrokes through it: anything that isn't HID++ (0x10/0x11) is dropped on
//    the spot, never stored or logged.
//  * Devices forget their settings when they reconnect or wake, so we set them up again.

nonisolated(unsafe) var mouseStatus = "Mouse not connected"
nonisolated(unsafe) var keyboardStatus = "Keyboard not connected"
nonisolated(unsafe) var channels: [HIDPPChannel] = []
nonisolated(unsafe) var mice: [Mouse] = []
nonisolated(unsafe) var keyboards: [Keyboard] = []


final class HIDPPChannel {
    let device: IOHIDDevice
    let name: String
    let output: IOHIDElement
    let isReceiver: Bool
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    var onNotification: [UInt8: ([UInt8]) -> Void] = [:]  // by device index

    // Requests waiting for a reply, by software ID (1…15).
    private var pending: [UInt8: (body: [UInt8], tries: Int, done: ([UInt8]?) -> Void)] = [:]
    private var nextSW: UInt8 = 1

    init(device: IOHIDDevice, name: String, output: IOHIDElement, isReceiver: Bool) {
        self.device = device; self.name = name; self.output = output; self.isReceiver = isReceiver
    }

    /// Sends a request; `done` gets the reply's params, or nil on error / no answer.
    func request(_ index: UInt8, _ feature: UInt8, _ function: UInt8, _ params: [UInt8] = [],
                 done: @escaping ([UInt8]?) -> Void) {
        var sw = nextSW
        while pending[sw] != nil && pending.count < 15 { sw = sw % 15 + 1 }
        nextSW = sw % 15 + 1
        var body = [UInt8](repeating: 0, count: 19)
        body[0] = index; body[1] = feature; body[2] = function << 4 | sw
        for (i, p) in params.prefix(16).enumerated() { body[3 + i] = p }
        pending[sw] = (body, 0, done)
        transmit(sw)
    }

    private func transmit(_ sw: UInt8) {
        guard var p = pending[sw] else { return }
        guard p.tries < 4 else { pending[sw] = nil; p.done(nil); return }
        p.tries += 1
        pending[sw] = p
        _ = p.body.withUnsafeBufferPointer { buf -> IOReturn in
            guard let v = IOHIDValueCreateWithBytes(kCFAllocatorDefault, output, 0, buf.baseAddress!, buf.count)
            else { return kIOReturnError }
            return IOHIDDeviceSetValue(device, output, v)
        }
        // Resend if no answer within a second (e.g. the device is still waking up).
        Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.transmit(sw) }
    }

    func received(_ r: [UInt8]) {  // r[0] = 0x10 or 0x11
        guard r.count >= 5 else { return }
        if r[2] == 0xFF || r[2] == 0x8F {  // error (2.0 / 1.0): [id, dev, FF|8F, feature, fn|sw, code]
            let sw = r[4] & 0x0F
            if let p = pending.removeValue(forKey: sw) { p.done(nil) }
            return
        }
        if isReceiver, r[2] == 0x41 {  // a device on the receiver connected or woke up
            let index = r[1]
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                guard let self else { return }
                probe(self, index)
            }
            return
        }
        let sw = r[3] & 0x0F
        if sw == 0 { onNotification[r[1]]?(r); return }
        guard r[0] == 0x11, let p = pending.removeValue(forKey: sw) else { return }
        p.done(Array(r[4...]))
    }

    /// Looks up where a device keeps a feature; nil if it doesn't have it.
    func feature(_ index: UInt8, _ id: UInt16, done: @escaping (UInt8?) -> Void) {
        request(index, 0x00, 0, [UInt8(id >> 8), UInt8(id & 0xFF)]) { p in
            done(p.flatMap { $0[0] == 0 ? nil : $0[0] })
        }
    }
}

/// Finds out what sits at a receiver slot (name, mouse or keyboard) and sets it up.
func probe(_ ch: HIDPPChannel, _ index: UInt8) {
    // Forget whatever was set up for this slot before; the device has reset.
    mice.removeAll { $0.ch === ch && $0.index == index }
    keyboards.removeAll { $0.ch === ch && $0.index == index }
    ch.onNotification[index] = nil

    ch.feature(index, 0x0005) { fi in  // DEVICE_NAME: name and type
        guard let fi else { return }   // empty slot or device asleep
        ch.request(index, fi, 2) { typeReply in
            let type = typeReply?[0] ?? 0xFF  // 0 keyboard, 2 numpad, 3 mouse, 4 trackpad, 5 trackball
            readName(ch, index, fi) { name in
                if [3, 4, 5].contains(type) {
                    let m = Mouse(ch, index, name); mice.append(m); m.start()
                } else if [0, 2].contains(type) {
                    let k = Keyboard(ch, index, name); keyboards.append(k); k.start()
                }
            }
        }
    }
}

func readName(_ ch: HIDPPChannel, _ index: UInt8, _ fi: UInt8, done: @escaping (String) -> Void) {
    ch.request(index, fi, 0) { countReply in
        let count = Int(countReply?[0] ?? 0)
        var bytes: [UInt8] = []
        func next() {
            guard bytes.count < count else {
                done(String(decoding: bytes.prefix(count), as: UTF8.self)); return
            }
            ch.request(index, fi, 1, [UInt8(bytes.count)]) { part in
                guard let part, !part.isEmpty else { done(String(decoding: bytes, as: UTF8.self)); return }
                bytes += part.prefix(count - bytes.count)
                next()
            }
        }
        if count == 0 { done("Logitech device") } else { next() }
    }
}

// MARK: Mouse: thumb button
//
// Feature 0x1B04 (REPROG_CONTROLS_V4), function 3 = setCidReporting(cid, flags).
// Flags 0x33 = divert + raw XY: presses and movement-while-held come to us instead,
// as notifications: function 0 = buttons held, function 1 = raw dx/dy.

let gestureButtonCID: UInt16 = 0x00C3

final class Mouse {
    let ch: HIDPPChannel
    let index: UInt8
    let name: String
    var held = false, fired = false
    var dx = 0, dy = 0

    init(_ ch: HIDPPChannel, _ index: UInt8, _ name: String) { self.ch = ch; self.index = index; self.name = name }

    func start() {
        mouseStatus = "\(name): connecting…"
        ch.feature(index, 0x1B04) { [self] fi in
            guard let fi else { mouseStatus = "\(name): no thumb button support"; return }
            ch.request(index, fi, 3, [UInt8(gestureButtonCID >> 8), UInt8(gestureButtonCID & 0xFF), 0x33, 0, 0]) { [self] p in
                guard p != nil else { mouseStatus = "\(name): no thumb button"; return }
                mouseStatus = "\(name): thumb button ready"
                ch.onNotification[index] = { [weak self] r in if r[2] == fi { self?.notification(r) } }
            }
        }
    }

    func notification(_ r: [UInt8]) {
        guard r.count >= 8 else { return }
        let function = r[3] >> 4
        if function == 0 {  // diverted buttons currently held
            let pressed = stride(from: 4, to: 12, by: 2)
                .contains { $0 + 1 < r.count && UInt16(r[$0]) << 8 | UInt16(r[$0 + 1]) == gestureButtonCID }
            if pressed && !held {
                held = true; fired = false; dx = 0; dy = 0
            } else if !pressed && held {
                held = false
                if !fired { perform(action(for: .click)) }
            }
        } else if function == 1, held, !fired {  // movement while held
            dx += Int(Int16(bitPattern: UInt16(r[4]) << 8 | UInt16(r[5])))
            dy += Int(Int16(bitPattern: UInt16(r[6]) << 8 | UInt16(r[7])))
            if max(abs(dx), abs(dy)) >= defaults.integer(forKey: "gestureDistance") {
                fired = true
                let g: Gesture = abs(dx) > abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
                perform(action(for: g))
            }
        }
    }
}

// MARK: Keyboard: top row media keys vs F1–F12
//
// "Fn inversion" on = the top row does media functions (volume etc.), Fn + key gives F1–F12.
// Three feature variants exist (from Solaar):
//   0x40A2 NEW_FN_INVERSION, 0x40A0 FN_INVERSION: function 1, params [state]
//   0x40A3 (MX Keys S, MX Mechanical): function 1, params [host, state], host from 0x1815
// Fn + Esc on the keyboard still toggles it too; ScrollFix re-applies its setting on connect.

final class Keyboard {
    let ch: HIDPPChannel
    let index: UInt8
    let name: String
    var fnFeature: UInt8?
    var prefix: [UInt8] = []

    init(_ ch: HIDPPChannel, _ index: UInt8, _ name: String) { self.ch = ch; self.index = index; self.name = name }

    func start() {
        keyboardStatus = "\(name): connecting…"
        ch.feature(index, 0x40A2) { [self] i in
            if let i { found(i, prefix: []); return }
            ch.feature(index, 0x40A3) { [self] i in
                if let i {
                    ch.feature(index, 0x1815) { [self] hosts in
                        guard let hosts else { found(i, prefix: [0xFF]); return }
                        ch.request(index, hosts, 0) { [self] p in
                            found(i, prefix: [p.map { $0[3] } ?? 0xFF])
                        }
                    }
                    return
                }
                ch.feature(index, 0x40A0) { [self] i in
                    if let i { found(i, prefix: []) } else { keyboardStatus = "\(name): no Fn setting" }
                }
            }
        }
    }

    func found(_ fi: UInt8, prefix: [UInt8]) {
        fnFeature = fi; self.prefix = prefix
        apply()
    }

    func apply() {
        guard let fi = fnFeature else { return }
        let media = defaults.bool(forKey: "topRowMediaKeys")
        ch.request(index, fi, 1, prefix + [media ? 1 : 0]) { [self] p in
            keyboardStatus = p == nil ? "\(name): couldn’t set top row" : "\(name): ready"
        }
    }
}

let reportCallback: IOHIDReportCallback = { ctx, _, _, _, reportID, report, length in
    // Only HID++ (0x10 short, 0x11 long). Everything else (keystrokes!) is dropped here.
    guard reportID == 0x10 || reportID == 0x11, let ctx else { return }
    let ch = Unmanaged<HIDPPChannel>.fromOpaque(ctx).takeUnretainedValue()
    var bytes = Array(UnsafeBufferPointer(start: report, count: length))
    if bytes.first != UInt8(reportID) { bytes.insert(UInt8(reportID), at: 0) }
    ch.received(bytes)
}

nonisolated(unsafe) var needsInputMonitoring = false

// Talking to the devices directly needs Input Monitoring; ask for it, then wait for it.
func startLogitech() {
    if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted {
        openLogitech(); return
    }
    needsInputMonitoring = true
    mouseStatus = "Thumb button needs Input Monitoring"
    keyboardStatus = "Keyboard needs Input Monitoring"
    _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)  // asks once and adds ScrollFix to the list
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return }
        t.invalidate()
        needsInputMonitoring = false
        openLogitech()
    }
}

// Must outlive openLogitech(): freeing the manager closes every device it opened.
nonisolated(unsafe) var hidManager: IOHIDManager?

// Logitech receivers: Bolt, and the Unifying / Lightspeed family.
let receiverProductIDs: Set<Int> = [0xC548, 0xC52B, 0xC532, 0xC534, 0xC539, 0xC53A, 0xC53F, 0xC547]

func openLogitech() {
    mouseStatus = "Mouse not connected"
    keyboardStatus = "Keyboard not connected"
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    hidManager = manager
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x046D] as CFDictionary)  // Logitech

    IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "?"
        let pid = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        let isReceiver = receiverProductIDs.contains(pid) || name.contains("Receiver")
        let isMouse = name.contains("MX Master")
        let isKeyboard = name.contains("MX Keys") || name.contains("MX MCHNCL") || name.contains("MX Mechanical")
        guard isReceiver || isMouse || isKeyboard else { return }  // leave other Logitech devices (webcam…) alone
        guard !channels.contains(where: { $0.device === device }) else { return }

        // The HID++ output element: vendor page, 19 bytes. (A receiver has several
        // interfaces; only its HID++ one has this, the keyboard/mouse ones are skipped.)
        let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
        guard let output = elements.first(where: {
            IOHIDElementGetUsagePage($0) >= 0xFF00 && IOHIDElementGetType($0) == kIOHIDElementTypeOutput
                && IOHIDElementGetReportCount($0) == 19 && IOHIDElementGetReportSize($0) == 8
        }) else { return }

        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let res = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard res == kIOReturnSuccess else { return }
        let ch = HIDPPChannel(device: device, name: name, output: output, isReceiver: isReceiver)
        channels.append(ch)
        IOHIDDeviceRegisterInputReportCallback(device, ch.buffer, 64, reportCallback,
                                               Unmanaged.passUnretained(ch).toOpaque())
        if isReceiver {
            for index: UInt8 in 1...6 { probe(ch, index) }
        } else if isMouse {
            let m = Mouse(ch, 0xFF, name); mice.append(m); m.start()
        } else {
            let k = Keyboard(ch, 0xFF, name); keyboards.append(k); k.start()
        }
    }, nil)

    IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
        guard let ch = channels.first(where: { $0.device === device }) else { return }
        channels.removeAll { $0 === ch }
        mice.removeAll { $0.ch === ch }
        keyboards.removeAll { $0.ch === ch }
        if mice.isEmpty { mouseStatus = "Mouse not connected" }
        if keyboards.isEmpty { keyboardStatus = "Keyboard not connected" }
    }, nil)

    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    let res = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    if res != kIOReturnSuccess {
        mouseStatus = "Can’t reach Logitech devices"
    }
}

// MARK: - Menu bar

@MainActor final class Menu: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var running = false

    override init() {
        super.init()
        item.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "ScrollFix")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    // Rebuilt each time it opens, so it always shows current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if running {
            menu.addItem(info(mouseStatus))
            menu.addItem(info(keyboardStatus))
            if needsInputMonitoring {
                menu.addItem(button("Open Input Monitoring Settings…", #selector(openInputMonitoring)))
            }
        } else {
            menu.addItem(info("Needs permission"))
            menu.addItem(button("Open Privacy Settings…", #selector(openSettings)))
            menu.addItem(info("Allow ScrollFix under System & App Protection Override,"))
            menu.addItem(info("with “Control Your Entire Mac and All Apps” on."))
        }

        menu.addItem(.separator())
        menu.addItem(header("Mouse Scrolling"))
        menu.addItem(toggle("Reverse Vertical", "reverseVertical"))
        menu.addItem(toggle("Reverse Horizontal", "reverseHorizontal"))
        menu.addItem(toggle("Smooth Scrolling", "smoothScrolling"))
        menu.addItem(toggle("Thumb Wheel Scrolls Like Trackpad", "sidewaysAsSwipe"))
        let speeds = NSMenu()
        for (name, value) in scrollSpeeds {
            let i = button(name, #selector(setScrollSpeed(_:)))
            i.tag = value
            i.state = defaults.integer(forKey: "scrollSpeed") == value ? .on : .off
            speeds.addItem(i)
        }
        let sp = NSMenuItem(title: "Scroll Speed", action: nil, keyEquivalent: "")
        sp.submenu = speeds
        menu.addItem(sp)

        menu.addItem(.separator())
        menu.addItem(header("Thumb Button"))
        for g in Gesture.allCases {
            let sub = NSMenu()
            for a in Action.allCases {
                let i = button(a.title, #selector(setAction(_:)))
                i.representedObject = [g.rawValue, a.rawValue]
                i.state = action(for: g) == a ? .on : .off
                sub.addItem(i)
            }
            let i = NSMenuItem(title: "\(g.title): \(action(for: g).title)", action: nil, keyEquivalent: "")
            i.submenu = sub
            menu.addItem(i)
        }
        let sub = NSMenu()
        for (name, value) in distances {
            let i = button(name, #selector(setDistance(_:)))
            i.tag = value
            i.state = defaults.integer(forKey: "gestureDistance") == value ? .on : .off
            sub.addItem(i)
        }
        let d = NSMenuItem(title: "Gesture Distance", action: nil, keyEquivalent: "")
        d.submenu = sub
        menu.addItem(d)

        menu.addItem(.separator())
        menu.addItem(header("Keyboard"))
        let media = button("Top Row: Media Keys (Fn for F1–F12)", #selector(toggleTopRow))
        media.state = defaults.bool(forKey: "topRowMediaKeys") ? .on : .off
        menu.addItem(media)

        menu.addItem(.separator())
        menu.addItem(button("Quit ScrollFix", #selector(quit), key: "q"))
    }

    func header(_ t: String) -> NSMenuItem {
        if #available(macOS 14, *) { return .sectionHeader(title: t) }
        return info(t)
    }
    func info(_ t: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; return i
    }
    func button(_ t: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: t, action: sel, keyEquivalent: key); i.target = self; return i
    }
    func toggle(_ t: String, _ key: String) -> NSMenuItem {
        let i = button(t, #selector(toggle(_:)))
        i.representedObject = key
        i.state = defaults.bool(forKey: key) ? .on : .off
        return i
    }

    @objc func toggle(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        defaults.set(!defaults.bool(forKey: key), forKey: key)
        reverseVertical = defaults.bool(forKey: "reverseVertical")
        reverseHorizontal = defaults.bool(forKey: "reverseHorizontal")
    }
    @objc func setAction(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String] else { return }
        defaults.set(pair[1], forKey: "gesture." + pair[0])
    }
    @objc func toggleTopRow() {
        defaults.set(!defaults.bool(forKey: "topRowMediaKeys"), forKey: "topRowMediaKeys")
        keyboards.forEach { $0.apply() }
    }
    @objc func setScrollSpeed(_ sender: NSMenuItem) { defaults.set(sender.tag, forKey: "scrollSpeed") }
    @objc func setDistance(_ sender: NSMenuItem) { defaults.set(sender.tag, forKey: "gestureDistance") }
    @objc func openInputMonitoring() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
    @objc func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func quit() { NSApp.terminate(nil) }  // stays quit until next login
}

// MARK: - Start

@MainActor func main() {
    let me = ProcessInfo.processInfo.processIdentifier
    if NSRunningApplication.runningApplications(withBundleIdentifier: "local.scrollfix")
        .contains(where: { $0.processIdentifier != me }) {
        exit(0)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
    let menu = Menu()

    // Changing input events needs the System & App Protection Override permission.
    // Ask once, then check every 2 s until it's there.
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)

    func tryStart() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard startScrollTap() else { return false }
        startLogitech()
        menu.running = true
        return true
    }
    if !tryStart() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
            MainActor.assumeIsolated { if tryStart() { t.invalidate() } }
        }
    }
    app.run()
}

MainActor.assumeIsolated { main() }
