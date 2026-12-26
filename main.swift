// Halfswipe: faster space switching that keeps finger tracking.
// While your fingers move, macOS handles the swipe as usual (peek works).
// When you commit, this app finishes the slide in the time you choose.
// macOS 26 only. Uses undocumented event fields, so an OS update can break it.
import AppKit

// MARK: settings (menu bar sliders, or `defaults write io.github.looseendslab.halfswipe <key> <value>`)
let prefs = UserDefaults.standard
let stockMs = 410.0                       // finishMs at or above this: leave macOS alone
func num(_ key: String, _ fallback: Double) -> Double {
    prefs.object(forKey: key) == nil ? fallback : prefs.double(forKey: key)
}
var finishMs: Double { num("finishMs", 80) }   // time to finish the slide after commit
var snapAt: Double { num("snapAt", 1.0) }      // 1.0 = wait for finger lift
var commitAt: Double { num("commitAt", 0.5) }  // share of screen that counts as committed
var flickAt: Double { num("flickAt", 1.0) }    // release speed that counts as a flick
var instant: Bool { prefs.bool(forKey: "instant") } // no tracking, switch at first movement

// MARK: event layout (undocumented macOS values)
func field(_ n: UInt32) -> CGEventField { unsafeBitCast(n, to: CGEventField.self) }
let fType = field(55), fHID = field(110), fMotion = field(123)
let fProgress = field(124), fVelX = field(129), fPhase = field(132)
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
func hasNeighbor(_ direction: Double) -> Bool {
    guard let conn = symbol("CGSMainConnectionID", MainConn.self),
          let copy = symbol("CGSCopyManagedDisplaySpaces", CopySpaces.self),
          let displays = copy(conn())?.takeRetainedValue() as? [[String: Any]] else { return false }
    var id = CGMainDisplayID(), count: UInt32 = 0
    if let here = CGEvent(source: nil)?.location { CGGetDisplaysWithPoint(here, 1, &id, &count) }
    let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    let display = displays.first { $0["Display Identifier"] as? String == uuid } ?? displays.first
    guard let spaces = display?["Spaces"] as? [[String: Any]],
          let current = (display?["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int,
          let i = spaces.firstIndex(where: { $0["ManagedSpaceID"] as? Int == current }) else { return false }
    return direction > 0 ? i < spaces.count - 1 : i > 0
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
    e.setIntegerValueField(.eventSourceUserData, value: ourTag)
    e.post(tap: .cgSessionEventTap)
}

// MARK: gesture handling
final class Engine {
    enum State { case idle, tracking, swallowing, instantArmed }
    var state = State.idle
    var last = 0.0
    var glide: Timer?
    var finishGlide: (() -> Void)?

    // Carry the slide from p0 to the next space, then end the gesture.
    func finish(from p0: Double) {
        let sign: Double = p0 > 0 ? 1 : -1
        let duration = finishMs / 1000
        if duration <= 0 { post(ended, p0, velocity: sign * instantVelocity); return }
        let start = CACurrentMediaTime()
        finishGlide = { [weak self] in
            self?.glide?.invalidate(); self?.glide = nil; self?.finishGlide = nil
            post(ended, sign, velocity: sign * glideVelocity)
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
    func handle(phase: Int64, progress: Double, velocity: Double) -> Bool {
        if phase == began {
            finishGlide?()                          // a new swipe ends any running glide
            last = 0
            state = instant ? .instantArmed : .tracking
            return !instant
        }
        switch state {
        case .idle:
            return true
        case .instantArmed:
            let p = progress != 0 ? progress : velocity
            if p != 0 && hasNeighbor(p) {
                let e = p > 0 ? 0.0001 : -0.0001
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
            let fast = finishMs < stockMs
            if phase == changed && fast && snapAt < 1 && abs(progress) >= snapAt && hasNeighbor(progress) {
                state = .swallowing
                finish(from: progress)
                return false
            }
            if phase == ended {
                state = .idle
                if fast && isCommit(progress: last, velocity: velocity, commitAt: commitAt, flickAt: flickAt)
                    && hasNeighbor(last) {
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
let verbose = CommandLine.arguments.contains("--log")
var tap: CFMachPort?

let callback: CGEventTapCallBack = { _, type, event, _ in
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        engine.finishGlide?(); engine.state = .idle
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
        return pass
    }
    if event.getIntegerValueField(.eventSourceUserData) == ourTag { return pass }
    let kind = event.getIntegerValueField(fType)
    if kind == gesture {
        return engine.state == .swallowing || engine.state == .instantArmed ? nil : pass
    }
    guard kind == dockControl, event.getIntegerValueField(fHID) == dockSwipe,
          event.getIntegerValueField(fMotion) == horizontal else { return pass } // Mission Control untouched
    let phase = event.getIntegerValueField(fPhase)
    let p = event.getDoubleValueField(fProgress), v = event.getDoubleValueField(fVelX)
    if verbose { FileHandle.standardError.write("phase=\(phase) progress=\(p) velocity=\(v)\n".data(using: .utf8)!) }
    return engine.handle(phase: phase, progress: p, velocity: v) ? pass : nil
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
    check(symbol("CGSMainConnectionID", MainConn.self) != nil
          && symbol("CGSCopyManagedDisplaySpaces", CopySpaces.self) != nil, "space lookup available")
    exit(failed == 0 ? 0 : 1)
}

// MARK: menu bar app
final class App: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    let speedLabel = NSTextField(labelWithString: ""), snapLabel = NSTextField(labelWithString: "")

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
        menu.addItem(row(speedLabel, NSSlider(value: finishMs, minValue: 0, maxValue: stockMs,
                                              target: self, action: #selector(speed(_:)))))
        menu.addItem(row(snapLabel, NSSlider(value: snapAt, minValue: 0.2, maxValue: 1,
                                             target: self, action: #selector(snap(_:)))))
        let toggle = NSMenuItem(title: "Instant (no finger tracking)", action: #selector(toggleInstant(_:)), keyEquivalent: "")
        toggle.target = self; toggle.state = instant ? .on : .off
        menu.addItem(toggle)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Halfswipe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        refresh()
    }
    func applicationWillTerminate(_ n: Notification) { engine.finishGlide?() }
    @objc func speed(_ s: NSSlider) { prefs.set((s.doubleValue / 10).rounded() * 10, forKey: "finishMs"); refresh() }
    @objc func snap(_ s: NSSlider) { prefs.set((s.doubleValue * 20).rounded() / 20, forKey: "snapAt"); refresh() }
    @objc func toggleInstant(_ m: NSMenuItem) { prefs.set(!instant, forKey: "instant"); m.state = instant ? .on : .off }
}

guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 else {
    print("Halfswipe only supports macOS 26."); exit(1)
}
let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) {
    print("Turn on Halfswipe under Privacy & Security > Accessibility, then open it again."); exit(1)
}
let mask = (CGEventMask(1) << gesture) | (CGEventMask(1) << dockControl) // gestures only, no keys
tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                        eventsOfInterest: mask, callback: callback, userInfo: nil)
guard let port = tap else { print("Could not watch gestures."); exit(1) }
CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
