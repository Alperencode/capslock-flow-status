// FlowLED: lights the built-in Caps Lock LED while the Flow timer is running.
//   --test        blink the LED three times, then quit
//   --work-only   light only for focus sessions, not for breaks
import AppKit
import IOKit.hid

let flowBundleID = "design.yugen.Flow"
let pollInterval: TimeInterval = 2       // while the Mac is in use
let idlePollInterval: TimeInterval = 10  // without input, only a phone or a script can change the timer
let testMode = CommandLine.arguments.contains("--test")
let workOnly = CommandLine.arguments.contains("--work-only")

// MARK: - Log (state changes only)

let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/FlowLED.log")
var lastMessage: [String: String] = [:]

/// Writes a message only when it differs from the previous one on the same topic.
func log(_ topic: String, _ message: String) {
    guard lastMessage[topic] != message else { return }
    lastMessage[topic] = message
    let line = Data("\(Date().formatted(.iso8601)) \(topic): \(message)\n".utf8)
    if let handle = try? FileHandle(forWritingTo: logURL) {
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
        try? handle.close()
    } else {
        try? line.write(to: logURL)
    }
}

// MARK: - Caps Lock LED

final class CapsLockLED {
    private var manager: IOHIDManager?
    private var target: (device: IOHIDDevice, element: IOHIDElement)?
    private var isOn = false
    var isConnected: Bool { target != nil }

    private func connect() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ] as CFDictionary)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        var failure = "no built-in keyboard with a Caps Lock LED found"
        for device in devices {
            guard (IOHIDDeviceGetProperty(device, "Built-In" as CFString) as? NSNumber)?.boolValue == true
            else { continue }
            let opened = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard opened == kIOReturnSuccess else {
                failure = opened == kIOReturnNotPermitted
                    ? "waiting for the Input Monitoring permission"
                    : "cannot open keyboard (0x\(String(UInt32(bitPattern: opened), radix: 16)))"
                continue
            }
            let match = [
                kIOHIDElementUsagePageKey: kHIDPage_LEDs,
                kIOHIDElementUsageKey: kHIDUsage_LED_CapsLock,
            ] as CFDictionary
            if let element = (IOHIDDeviceCopyMatchingElements(device, match, 0) as? [IOHIDElement])?.first {
                self.manager = manager
                target = (device, element)
                watchCapsLockKey(on: device)
                log("keyboard", "connected")
                return
            }
            IOHIDDeviceClose(device, 0)
        }
        log("keyboard", failure)
    }

    /// macOS changes the LED when Caps Lock is pressed, so write our value again right after.
    /// The filter limits the callback to that one key.
    private func watchCapsLockKey(on device: IOHIDDevice) {
        IOHIDDeviceSetInputValueMatching(device, [
            kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad,
            kIOHIDElementUsageKey: kHIDUsage_KeyboardCapsLock,
        ] as CFDictionary)
        IOHIDDeviceRegisterInputValueCallback(device, { context, _, _, _ in
            let led = Unmanaged<CapsLockLED>.fromOpaque(context!).takeUnretainedValue()
            for delay in [0.1, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { led.set(led.isOn) }
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    @discardableResult
    func set(_ on: Bool) -> Bool {
        isOn = on
        if target == nil { connect() }
        guard let (device, element) = target else { return false }
        let value = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, on ? 1 : 0)
        let result = IOHIDDeviceSetValue(device, element, value)
        guard result == kIOReturnSuccess else {
            log("keyboard", "write failed (0x\(String(UInt32(bitPattern: result), radix: 16))), reconnecting")
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(device, 0)
            target = nil
            return false
        }
        log("led", on ? "on" : "off")
        return true
    }

    /// Hands the LED back to its normal meaning.
    func restore() {
        set(CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift))
    }
}

// MARK: - Flow

func fourCC(_ code: String) -> UInt32 { code.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

/// Sends one of Flow's AppleScript commands, given its 8-character code from Flow.sdef.
func askFlow(_ code: String) -> String? {
    let event = NSAppleEventDescriptor(
        eventClass: fourCC(String(code.prefix(4))), eventID: fourCC(String(code.suffix(4))),
        targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: flowBundleID),
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    do {
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3)
        return reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue
    } catch {
        let code = (error as NSError).code
        log("flow", code == Int(errAEEventNotPermitted)
            ? "waiting for the Automation permission" : "not answering (\(code))")
        return nil
    }
}

/// The part of Flow's timerStatusJSON reply that matters here.
struct FlowStatus: Decodable {
    let state: String           // pending, running, paused
    let phase: String           // flow, shortBreak, longBreak
    let willCompleteAt: Date?   // only while running

    var lightsLED: Bool { state == "running" && (!workOnly || phase == "flow") }
}

let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}()

func flowStatus() -> FlowStatus? {
    guard let json = askFlow("GetTmJSN") else { return nil }
    guard let status = try? decoder.decode(FlowStatus.self, from: Data(json.utf8)) else {
        log("flow", "sent an unexpected reply")
        return nil
    }
    log("flow", "\(status.state) (\(status.phase))")
    return status
}

// MARK: - Monitor

/// Flow announces nothing when its timer changes, so it has to be asked. This asks only while
/// Flow is open, and rarely while nobody is using the Mac.
final class Monitor {
    private let led: CapsLockLED
    private var timer: Timer?
    private var flowIsOpen = false
    private var status: FlowStatus?
    private var lastCheck = Date.distantPast

    init(led: CapsLockLED) { self.led = led }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == flowBundleID else { return }
                self?.flowIsOpen = name == NSWorkspace.didLaunchApplicationNotification
                self?.check()
            }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.check()
        }
        flowIsOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: flowBundleID).isEmpty
        check()
    }

    private func check() {
        lastCheck = Date()
        // Never ask a closed Flow: the event would launch it.
        status = flowIsOpen ? flowStatus() : nil
        if !flowIsOpen { log("flow", "not open") }
        led.set(status?.lightsLED ?? false)
        updateTimer()
    }

    /// With Flow closed and the keyboard connected, there is nothing to poll.
    private func updateTimer() {
        guard flowIsOpen || !led.isConnected else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = pollInterval / 4   // lets macOS combine wake-ups
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        if canSkipCheck { return }
        check()
    }

    private var canSkipCheck: Bool {
        guard led.isConnected, let status else { return false }
        let sinceCheck = Date().timeIntervalSince(lastCheck)
        if sinceCheck >= idlePollInterval { return false }
        if let end = status.willCompleteAt, Date() >= end { return false }
        let anyInput = CGEventType(rawValue: ~0)!
        let sinceInput = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return sinceInput > sinceCheck + 0.5   // the margin catches a click handled just after a check
    }
}

// MARK: - Main

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let me = NSRunningApplication.current
if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != me }) {
    log("app", "another copy is already running")
    exit(0)
}

log("app", "started")
let led = CapsLockLED()
IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)   // shows the system prompt the first time

if testMode {
    for step in 0..<6 {
        led.set(step % 2 == 0)
        Thread.sleep(forTimeInterval: 0.6)
    }
    led.restore()
    exit(0)
}

// Give the LED back on logout, `kill` and Ctrl-C.
var signalSources: [DispatchSourceSignal] = []
for number in [SIGTERM, SIGINT] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { led.restore(); exit(0) }
    source.resume()
    signalSources.append(source)
}
NotificationCenter.default.addObserver(
    forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in led.restore() }

let monitor = Monitor(led: led)
monitor.start()
app.run()
