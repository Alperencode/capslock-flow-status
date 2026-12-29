// FlowLED: lights the built-in Caps Lock LED while the Flow timer is running.
//   --test        blink the LED three times, then quit
//   --work-only   light only for focus sessions, not for breaks
import AppKit
import IOKit.hid

let flowBundleID = "design.yugen.Flow"
let pollInterval: TimeInterval = 2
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
                log("keyboard", "connected")
                return
            }
            IOHIDDeviceClose(device, 0)
        }
        log("keyboard", failure)
    }

    @discardableResult
    func set(_ on: Bool) -> Bool {
        if target == nil { connect() }
        guard let (device, element) = target else { return false }
        let value = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, on ? 1 : 0)
        let result = IOHIDDeviceSetValue(device, element, value)
        guard result == kIOReturnSuccess else {
            log("keyboard", "write failed (0x\(String(UInt32(bitPattern: result), radix: 16))), reconnecting")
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

func isSessionRunning() -> Bool {
    // Checked first because sending an event to a closed app would launch it.
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: flowBundleID).isEmpty else {
        log("flow", "not open")
        return false
    }
    guard let state = askFlow("StateCom") else { return false }   // pending, running, paused
    guard state == "running", workOnly else {
        log("flow", state)
        return state == "running"
    }
    let phase = askFlow("PhaseCom") ?? "unknown"                  // flow, shortBreak, longBreak
    log("flow", "running (\(phase))")
    return phase == "flow"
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

// Rewritten on every tick, since macOS resets the LED when Caps Lock is pressed or the Mac wakes.
let timer = Timer(timeInterval: pollInterval, repeats: true) { _ in led.set(isSessionRunning()) }
RunLoop.main.add(timer, forMode: .common)
timer.fire()
app.run()
