// Halfswipe: faster space switching that keeps finger tracking.
// While your fingers move, macOS handles the swipe as usual (peek works).
// When you commit, this app finishes the slide in the time you choose.
// macOS 26 only. Uses undocumented event fields, so an OS update can break it.
import AppKit

// MARK: settings (menu bar sliders, or `defaults write io.github.looseendslab.halfswipe <key> <value>`)
let prefs = UserDefaults.standard
let stockMs = 410.0                       // finishMs at or above this: leave macOS alone
func clamped(_ v: Double, _ range: ClosedRange<Double>, or fallback: Double) -> Double {
    v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : fallback
}
func num(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
    prefs.object(forKey: key) == nil ? fallback : clamped(prefs.double(forKey: key), range, or: fallback)
}
var finishMs: Double { num("finishMs", 80, 0...stockMs) }   // time to finish the slide after commit
var snapAt: Double { num("snapAt", 1.0, 0.2...1) }          // 1.0 = wait for finger lift
var commitAt: Double { num("commitAt", 0.5, 0.05...1) }     // share of screen that counts as committed
var flickAt: Double { num("flickAt", 1.0, 0.1...100) }      // release speed that counts as a flick
var instant: Bool { prefs.bool(forKey: "instant") } // no tracking, switch at first movement

// Puts swipes back to stock macOS: at stockMs nothing is intercepted.
func resetToStock(_ d: UserDefaults) {
    for key in ["snapAt", "instant", "commitAt", "flickAt"] { d.removeObject(forKey: key) }
    d.set(stockMs, forKey: "finishMs")
}

// MARK: event layout (undocumented macOS values)
func field(_ n: UInt32) -> CGEventField { unsafeBitCast(n, to: CGEventField.self) }
let fType = field(55), fHID = field(110), fMotion = field(123)
let fProgress = field(124), fVelX = field(129), fVelY = field(130), fPhase = field(132)
let gesture: Int64 = 29, dockControl: Int64 = 30, dockSwipe: Int64 = 23, horizontal: Int64 = 1
let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
let ourTag: Int64 = 0x53575350            // marks events we post
let instantVelocity = 2000.0, glideVelocity = 8.0

// MARK: pure decisions (covered by --selftest)
func isCommit(progress p: Double, velocity v: Double, commitAt: Double, flickAt: Double) -> Bool {
    if p == 0 || v * p < 0 { return false }      // swiping back: let macOS decide
    return abs(p) >= commitAt || abs(v) >= flickAt
}
func eased(from p0: Double, to target: Double, t: Double) -> Double {
    let x = min(max(t, 0), 1)
    return p0 + (target - p0) * (1 - (1 - x) * (1 - x))
}

// MARK: is there a space on that side? (never push past the first or last one)
typealias MainConn = @convention(c) () -> Int32
typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
func symbol<T>(_ name: String, _ type: T.Type) -> T? {
    guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
    return unsafeBitCast(s, to: type)
}
let mainConnection = symbol("CGSMainConnectionID", MainConn.self)
let copySpaces = symbol("CGSCopyManagedDisplaySpaces", CopySpaces.self)

struct Position {
    var point: CGPoint      // where the swipe started, to find the same display again
    var index: Int
    var count: Int
    // Never push past the first or last space.
    func canMove(_ direction: Double) -> Bool { direction > 0 ? index < count - 1 : index > 0 }
}

// nil means "not sure", and then macOS is left alone.
func position(at point: CGPoint) -> Position? {
    guard let conn = mainConnection, let copy = copySpaces,
          let displays = copy(conn())?.takeRetainedValue() as? [[String: Any]] else { return nil }
    var id = CGMainDisplayID(), found: UInt32 = 0
    CGGetDisplaysWithPoint(point, 1, &id, &found)
    let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    let match = displays.first { $0["Display Identifier"] as? String == uuid }
    guard let display = match ?? (displays.count == 1 ? displays.first : nil),
          let spaces = display["Spaces"] as? [[String: Any]],
          let current = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int,
          let i = spaces.firstIndex(where: { $0["ManagedSpaceID"] as? Int == current }) else { return nil }
    return Position(point: point, index: i, count: spaces.count)
}

// MARK: posting
func post(_ phase: Int64, _ progress: Double, velocity: Double = 0) {
    guard let e = CGEvent(source: nil) else { return }
    e.setIntegerValueField(fType, value: dockControl)
    e.setIntegerValueField(fHID, value: dockSwipe)
    e.setIntegerValueField(fMotion, value: horizontal)
    e.setIntegerValueField(fPhase, value: phase)
    e.setDoubleValueField(fProgress, value: progress)
    e.setDoubleValueField(fVelX, value: velocity)
    e.setDoubleValueField(fVelY, value: velocity)
    e.setIntegerValueField(.eventSourceUserData, value: ourTag)
    e.post(tap: .cgSessionEventTap)
}

// MARK: gesture handling
final class Engine {
    enum State { case idle, tracking, swallowing, instantArmed }
    var state = State.idle { didSet { if state != oldValue { watchCompanions() } } }
    var last = 0.0
    var glide: Timer?
    var finishGlide: (() -> Void)?
    var activity: NSObjectProtocol?
    var here: Position?                 // looked up once per swipe
    var expected: (Position, Date)?     // macOS can report the old space for a moment
    var seen = Date()                   // last dock swipe event
    var swipes = 0
    var broken = false                  // set if a finished swipe did not switch

    // Companion gesture events are only dropped while a swipe is live.
    var swallowing: Bool {
        if state != .swallowing && state != .instantArmed { return false }
        if Date().timeIntervalSince(seen) < 1 { return true }
        state = .idle
        return false
    }

    func reset() { finishGlide?(); state = .idle }

    // Remember where a switch should land, and stop touching swipes if it never does.
    func expect(_ direction: Double) {
        guard var target = here else { return }
        let from = target.index
        target.index += direction > 0 ? 1 : -1
        expected = (target, Date())
        let swipe = swipes
        DispatchQueue.main.asyncAfter(deadline: .now() + finishMs / 1000 + 1) { [weak self] in
            guard let self = self, self.swipes == swipe,
                  let now = position(at: target.point), now.index == from, now.count == target.count else { return }
            self.broken = true      // leave macOS in charge until reopened
        }
    }

    func lookUp(at point: CGPoint) -> Position? {
        guard let fresh = position(at: point) else { return nil }
        if let (target, when) = expected, Date().timeIntervalSince(when) < 0.5, target.count == fresh.count,
           abs(target.point.x - point.x) < 50, abs(target.point.y - point.y) < 50 { return target }
        return fresh
    }

    func canMove(_ direction: Double) -> Bool { here?.canMove(direction) ?? false }

    // Carry the slide from p0 to the next space, then end the gesture.
    func finish(from p0: Double) {
        let sign: Double = p0 > 0 ? 1 : -1
        let duration = finishMs / 1000
        expect(sign)
        if duration <= 0 { post(ended, p0, velocity: sign * instantVelocity); return }
        let start = CACurrentMediaTime()
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                         reason: "finishing a swipe")
        finishGlide = { [weak self] in
            self?.glide?.invalidate(); self?.glide = nil; self?.finishGlide = nil
            post(ended, sign, velocity: sign * glideVelocity)
            if let a = self?.activity { ProcessInfo.processInfo.endActivity(a); self?.activity = nil }
        }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            let t = (CACurrentMediaTime() - start) / duration
            post(changed, eased(from: p0, to: sign, t: t))
            if t >= 1 { self?.finishGlide?() }
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    // Returns true to let the real event through, false to swallow it.
    func handle(phase: Int64, progress: Double, velocity: Double, event: CGEvent) -> Bool {
        seen = Date()
        if phase == began {
            let interrupted = glide != nil
            finishGlide?()                          // a new swipe ends any running glide
            last = 0
            swipes += 1
            here = broken ? nil : lookUp(at: event.location)
            if instant && here != nil { state = .instantArmed; return false }
            state = .tracking
            // Re-post so this "began" arrives after the "ended" we just posted.
            if interrupted, let copy = event.copy() {
                copy.setIntegerValueField(.eventSourceUserData, value: ourTag)
                copy.post(tap: .cgSessionEventTap)
                return false
            }
            return true
        }
        switch state {
        case .idle:
            return true
        case .instantArmed:
            let p = progress != 0 ? progress : velocity
            if p != 0 && canMove(p) {
                let e = p > 0 ? 0.0001 : -0.0001
                expect(p)
                post(began, e); post(changed, e)
                post(ended, e, velocity: p > 0 ? instantVelocity : -instantVelocity)
                state = .swallowing
            }
            if phase == ended || phase == cancelled { state = .idle }
            return false
        case .swallowing:
            if phase == ended || phase == cancelled { state = .idle }
            return false
        case .tracking:
            if progress != 0 { last = progress }
            let fast = finishMs < stockMs && !broken
            if phase == changed && fast && snapAt < 1 && progress != 0 && abs(progress) >= snapAt
                && canMove(progress) {
                state = .swallowing
                finish(from: progress)
                return false
            }
            if phase == ended {
                state = .idle
                if fast && isCommit(progress: last, velocity: velocity, commitAt: commitAt, flickAt: flickAt)
                    && canMove(last) {
                    finish(from: last)
                    return false
                }
            }
            if phase == cancelled { state = .idle }
            return true
        }
    }
}

let engine = Engine()
var tap: CFMachPort?
// Ordinary trackpad gesture events arrive constantly, so they only come through
// this app while a swipe is being swallowed.
var gestureTap: CFMachPort?
func watchCompanions() {
    guard let t = gestureTap else { return }
    CGEvent.tapEnable(tap: t, enable: engine.state == .swallowing || engine.state == .instantArmed)
}
var timeouts = 0

let callback: CGEventTapCallBack = { _, type, event, _ in
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        // Turning the companion tap off ourselves also reports here: ignore that.
        if type == .tapDisabledByUserInput, let t = tap, CGEvent.tapIsEnabled(tap: t) { return pass }
        engine.reset()
        timeouts += 1
        // Off for good if something else disabled it, or it keeps timing out.
        if type == .tapDisabledByTimeout && timeouts <= 5, let t = tap { CGEvent.tapEnable(tap: t, enable: true); watchCompanions() }
        return pass
    }
    if event.getIntegerValueField(.eventSourceUserData) == ourTag { return pass }
    let kind = event.getIntegerValueField(fType)
    if kind == gesture {
        return engine.swallowing ? nil : pass
    }
    guard kind == dockControl, event.getIntegerValueField(fHID) == dockSwipe,
          event.getIntegerValueField(fMotion) == horizontal else { return pass } // Mission Control untouched
    let phase = event.getIntegerValueField(fPhase)
    let p = event.getDoubleValueField(fProgress), v = event.getDoubleValueField(fVelX)
    return engine.handle(phase: phase, progress: p, velocity: v, event: event) ? pass : nil
}

// MARK: self test (no permissions needed, posts nothing)
if CommandLine.arguments.contains("--selftest") {
    var failed = 0
    func check(_ ok: Bool, _ name: String) { print(ok ? "ok   " : "FAIL ", name); if !ok { failed += 1 } }
    check(!isCommit(progress: 0.2, velocity: 0.1, commitAt: 0.5, flickAt: 1), "small peek stays native")
    check(isCommit(progress: 0.6, velocity: 0, commitAt: 0.5, flickAt: 1), "past halfway commits")
    check(isCommit(progress: -0.2, velocity: -3, commitAt: 0.5, flickAt: 1), "flick commits")
    check(!isCommit(progress: 0.7, velocity: -2, commitAt: 0.5, flickAt: 1), "swiping back is left alone")
    check(eased(from: 0.4, to: 1, t: 0) == 0.4 && eased(from: 0.4, to: 1, t: 1) == 1, "glide endpoints")
    let e = CGEvent(source: nil)!
    e.setIntegerValueField(fType, value: dockControl); e.setIntegerValueField(fPhase, value: changed)
    e.setDoubleValueField(fProgress, value: -0.25)
    check(e.getIntegerValueField(fType) == dockControl && e.getIntegerValueField(fPhase) == changed
          && abs(e.getDoubleValueField(fProgress) + 0.25) < 0.001, "event fields read back")
    check(mainConnection != nil && copySpaces != nil, "space lookup available")
    let first = Position(point: .zero, index: 0, count: 2)
    check(first.canMove(1) && !first.canMove(-1), "stops at the first and last space")
    check(clamped(1e20, 0...410, or: 80) == 410 && clamped(.nan, 0...410, or: 80) == 80
          && clamped(-1, 0.2...1, or: 1) == 0.2, "bad settings are clamped")
    let suite = "halfswipe.selftest", d = UserDefaults(suiteName: "halfswipe.selftest")!
    d.set(0, forKey: "finishMs"); d.set(true, forKey: "instant"); d.set(0.5, forKey: "snapAt")
    resetToStock(d)
    check(d.double(forKey: "finishMs") >= stockMs && !d.bool(forKey: "instant")
          && d.object(forKey: "snapAt") == nil, "reset returns to macOS default")
    d.removePersistentDomain(forName: suite)
    exit(failed == 0 ? 0 : 1)
}

// MARK: menu bar app
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    let speedLabel = NSTextField(labelWithString: ""), snapLabel = NSTextField(labelWithString: "")
    var speedSlider: NSSlider!, snapSlider: NSSlider!, instantItem: NSMenuItem!
    var signals: [DispatchSourceSignal] = []

    func row(_ label: NSTextField, _ slider: NSSlider) -> NSMenuItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 48))
        label.frame = NSRect(x: 14, y: 26, width: 280, height: 18)
        slider.frame = NSRect(x: 14, y: 4, width: 272, height: 22)
        view.addSubview(label); view.addSubview(slider)
        let m = NSMenuItem(); m.view = view; return m
    }
    func refresh() {
        let ms = Int(finishMs)
        speedLabel.stringValue = finishMs >= stockMs ? "Finish time: macOS default" : "Finish time: \(ms) ms"
        snapLabel.stringValue = snapAt >= 1 ? "Snap: when fingers lift" : "Snap: at \(Int(snapAt * 100))% of the way"
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "⇆"
        let menu = NSMenu()
        speedSlider = NSSlider(value: finishMs, minValue: 0, maxValue: stockMs, target: self, action: #selector(speed(_:)))
        snapSlider = NSSlider(value: snapAt, minValue: 0.2, maxValue: 1, target: self, action: #selector(snap(_:)))
        menu.addItem(row(speedLabel, speedSlider))
        menu.addItem(row(snapLabel, snapSlider))
        instantItem = NSMenuItem(title: "Instant (no finger tracking)", action: #selector(toggleInstant(_:)), keyEquivalent: "")
        instantItem.target = self
        menu.addItem(instantItem)
        let resetItem = NSMenuItem(title: "Reset to macOS Default", action: #selector(resetAll(_:)), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Halfswipe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        item.menu = menu
        refresh()
        // Finish any running glide before being killed.
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { engine.reset(); exit(0) }
            source.resume()
            signals.append(source)
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in engine.reset() }
        }
    }
    func menuWillOpen(_ menu: NSMenu) {   // pick up `defaults write` changes
        speedSlider.doubleValue = finishMs; snapSlider.doubleValue = snapAt
        instantItem.state = instant ? .on : .off
        refresh()
    }
    @objc func resetAll(_ m: NSMenuItem) {
        engine.reset()
        resetToStock(prefs)
        menuWillOpen(m.menu!)
    }
    func applicationWillTerminate(_ n: Notification) { engine.reset() }
    @objc func speed(_ s: NSSlider) { prefs.set((s.doubleValue / 10).rounded() * 10, forKey: "finishMs"); refresh() }
    @objc func snap(_ s: NSSlider) { prefs.set((s.doubleValue * 20).rounded() / 20, forKey: "snapAt"); refresh() }
    @objc func toggleInstant(_ m: NSMenuItem) { prefs.set(!instant, forKey: "instant"); m.state = instant ? .on : .off }
}

guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 else {
    print("Halfswipe only supports macOS 26."); exit(1)
}
// Two copies would fight over the same events.
if NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.looseendslab.halfswipe")
    .contains(where: { $0.processIdentifier != getpid() }) {
    print("Halfswipe is already running."); exit(1)
}
let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) {
    print("Turn on Halfswipe under Privacy & Security > Accessibility, then open it again."); exit(1)
}
func makeTap(_ type: Int64) -> CFMachPort? {
    CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                      eventsOfInterest: CGEventMask(1) << type, callback: callback, userInfo: nil)
}
tap = makeTap(dockControl)              // gestures only, no keys
gestureTap = makeTap(gesture)
guard let port = tap, let companions = gestureTap else { print("Could not watch gestures."); exit(1) }
watchCompanions()                       // off until a swipe needs it
for p in [port, companions] {
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, p, 0), .commonModes)
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
