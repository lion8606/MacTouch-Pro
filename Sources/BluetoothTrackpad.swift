import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hid
import IOKit.pwr_mgt
import QuartzCore

// MARK: - Adaptive One-Euro Filter (eliminates sensor quantization noise without adding swipe lag)

struct OneEuroFilter1D {
    let minCutoff: Double
    let beta: Double
    let dCutoff: Double
    private var hasPrev = false
    private var prevX = 0.0
    private var prevDX = 0.0

    init(minCutoff: Double = 3.2, beta: Double = 0.08, dCutoff: Double = 1.5) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    mutating func reset(to x: Double? = nil) {
        if let x {
            hasPrev = true
            prevX = x
            prevDX = 0.0
        } else {
            hasPrev = false
            prevX = 0.0
            prevDX = 0.0
        }
    }

    private func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * .pi * cutoff)
        return 1.0 / (1.0 + tau / max(dt, 1e-4))
    }

    mutating func filter(_ x: Double, dt: Double) -> Double {
        guard hasPrev else {
            hasPrev = true
            prevX = x
            prevDX = 0.0
            return x
        }
        let safeDT = max(0.004, min(0.05, dt))
        let dx = (x - prevX) / safeDT
        let aD = alpha(cutoff: dCutoff, dt: safeDT)
        let smoothDX = prevDX + aD * (dx - prevDX)
        let cutoff = minCutoff + beta * abs(smoothDX)
        let aX = alpha(cutoff: cutoff, dt: safeDT)
        let out = prevX + aX * (x - prevX)
        prevX = out
        prevDX = smoothDX
        return out
    }
}

struct OneEuroFilter2D {
    private var fx: OneEuroFilter1D
    private var fy: OneEuroFilter1D

    init(minCutoff: Double = 3.2, beta: Double = 0.08, dCutoff: Double = 1.5) {
        fx = OneEuroFilter1D(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        fy = OneEuroFilter1D(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
    }

    mutating func reset(to p: (x: Double, y: Double)? = nil) {
        fx.reset(to: p?.x)
        fy.reset(to: p?.y)
    }

    mutating func filter(x: Double, y: Double, dt: Double) -> (x: Double, y: Double) {
        (fx.filter(x, dt: dt), fy.filter(y, dt: dt))
    }
}

// MARK: - Bluetooth Trackpad (SMARTDEVIL / Hailuck BLE HID Touchpad)

struct BTFingerContact {
    let slot: Int
    let id: Int
    let x: Double
    let y: Double
    let mmX: Double
    let mmY: Double
}

struct BTTouchFrame {
    let fingers: [BTFingerContact]
    let btn1: Bool
    let btn2: Bool
    let scanTime: UInt16
}

struct BTTrackpadConfig {
    var enabled: Bool = true
    var tapToClick: Bool = true
    var cornerRightClick: Bool = true       // Bottom-right physical clickpad press -> right-click
    var naturalScroll: Bool = true
    var pinchToZoom: Bool = true
    var rotateGesture: Bool = true
    var smartZoom: Bool = true              // Two-finger double-tap -> Smart Zoom
    var rightEdgeNC: Bool = true            // Two-finger swipe inward from right edge -> Notification Center
    var threeFingerTap: Bool = true         // Three-finger tap -> Look Up (Ctrl+Cmd+D)
    var threeFingerDrag: Bool = false       // Three-finger drag (moves Space/Mission Control swipes to 4 fingers)
    var multiFingerGestures: Bool = true    // 3/4-finger Mission Control / App Exposé / Spaces / Launchpad / Show Desktop
    var palmRejection: Bool = true
    var invertX: Bool = false
    var invertY: Bool = true                // Hailuck SMARTDEVIL hardware reports Y=0 at bottom, Y=896 at top
    var pointerSpeed: Double = 1.0          // 0.7, 1.0, 1.35, 1.75
    var scrollSpeed: Double = 1.0           // 0.7, 1.0, 1.45
    var momentum: Double = 0.9978           // 0.9978 Apple UIScrollView smooth glide, 0.9945 short stop, 0.0 off
    var basePointerGain: Double = 9.8
    var baseScrollGain: Double = 11.8
    var pinchDivisor: Double = 52.0
    var swipeThresholdMM: Double = 12.0
    var touchdownDeadzoneMM: Double = 0.38  // Feather-light tap-wobble guard (was 1.55mm)
    var clickFreezeSec: Double = 0.105      // Crisp release spring-back guard (was 0.19s)
    var rightClickZoneX: Double = 0.56      // Right 44% of trackpad width
    var rightClickZoneY: Double = 0.62      // Bottom 38% of trackpad height

    static func load() -> BTTrackpadConfig {
        let d = defaults
        var c = BTTrackpadConfig()
        func rdBool(_ k: String, _ kp: WritableKeyPath<BTTrackpadConfig, Bool>) {
            if d.object(forKey: k) != nil { c[keyPath: kp] = d.bool(forKey: k) }
        }
        func rdDbl(_ k: String, _ kp: WritableKeyPath<BTTrackpadConfig, Double>, min lo: Double, max hi: Double = 1e6) {
            if d.object(forKey: k) != nil {
                let v = d.double(forKey: k)
                if v >= lo && v <= hi { c[keyPath: kp] = v }
            }
        }
        rdBool("bt_enabled", \.enabled)
        rdBool("bt_tapToClick", \.tapToClick)
        rdBool("bt_cornerRightClick", \.cornerRightClick)
        rdBool("bt_naturalScroll", \.naturalScroll)
        rdBool("bt_pinchToZoom", \.pinchToZoom)
        rdBool("bt_rotateGesture", \.rotateGesture)
        rdBool("bt_smartZoom", \.smartZoom)
        rdBool("bt_rightEdgeNC", \.rightEdgeNC)
        rdBool("bt_threeFingerTap", \.threeFingerTap)
        rdBool("bt_threeFingerDrag", \.threeFingerDrag)
        rdBool("bt_multiFingerGestures", \.multiFingerGestures)
        rdBool("bt_palmRejection", \.palmRejection)
        rdBool("bt_invertX", \.invertX)
        rdBool("bt_invertY", \.invertY)
        rdDbl("bt_pointerSpeed", \.pointerSpeed, min: 0.2, max: 5.0)
        rdDbl("bt_scrollSpeed", \.scrollSpeed, min: 0.2, max: 5.0)
        rdDbl("bt_momentum", \.momentum, min: 0.0, max: 0.999)
        rdDbl("bt_basePointerGain", \.basePointerGain, min: 1.0, max: 40.0)
        rdDbl("bt_baseScrollGain", \.baseScrollGain, min: 1.0, max: 40.0)
        rdDbl("bt_pinchDivisor", \.pinchDivisor, min: 10.0, max: 200.0)
        rdDbl("bt_swipeThresholdMM", \.swipeThresholdMM, min: 4.0, max: 40.0)
        rdDbl("bt_touchdownDeadzoneMM", \.touchdownDeadzoneMM, min: 0.0, max: 5.0)
        rdDbl("bt_clickFreezeSec", \.clickFreezeSec, min: 0.0, max: 0.4)
        rdDbl("bt_rightClickZoneX", \.rightClickZoneX, min: 0.1, max: 0.95)
        rdDbl("bt_rightClickZoneY", \.rightClickZoneY, min: 0.1, max: 0.95)
        return c
    }

    func save() {
        let d = defaults
        d.set(enabled, forKey: "bt_enabled")
        d.set(tapToClick, forKey: "bt_tapToClick")
        d.set(cornerRightClick, forKey: "bt_cornerRightClick")
        d.set(naturalScroll, forKey: "bt_naturalScroll")
        d.set(pinchToZoom, forKey: "bt_pinchToZoom")
        d.set(rotateGesture, forKey: "bt_rotateGesture")
        d.set(smartZoom, forKey: "bt_smartZoom")
        d.set(rightEdgeNC, forKey: "bt_rightEdgeNC")
        d.set(threeFingerTap, forKey: "bt_threeFingerTap")
        d.set(threeFingerDrag, forKey: "bt_threeFingerDrag")
        d.set(multiFingerGestures, forKey: "bt_multiFingerGestures")
        d.set(palmRejection, forKey: "bt_palmRejection")
        d.set(invertX, forKey: "bt_invertX")
        d.set(invertY, forKey: "bt_invertY")
        d.set(pointerSpeed, forKey: "bt_pointerSpeed")
        d.set(scrollSpeed, forKey: "bt_scrollSpeed")
        d.set(momentum, forKey: "bt_momentum")
    }

    static func appleDefaults() -> BTTrackpadConfig { BTTrackpadConfig() }
}

private enum BTTwoFingerMode {
    case none
    case undecided
    case scrolling
    case pinching
    case rotating
    case rightEdge
}

/// Runs SMARTDEVIL Bluetooth HID touchpad capture and gesture synthesis on a dedicated
/// high-priority CFRunLoop thread so opening MacTouch's own NSMenu (NSEventTrackingRunLoopMode)
/// or any main-thread modal UI NEVER stalls or freezes the trackpad.
///
/// Smoothness pipeline:
///   Raw BLE frames (100Hz, bunched by BLE connection interval)
///     -> One-Euro Adaptive Filter (kills 0.07mm sensor staircase noise at low speed, 0 lag on flicks)
///     -> C∞ Apple-matched acceleration curve (feather-light precision + swift cross-screen sweep)
///     -> Shadow float cursor (fixes BLE multi-packet WindowServer clobbering)
///     -> 120Hz frame-paced output drain (converts choppy BLE bursts into silky liquid motion)
///     -> Pre-click squish rollback ring buffer (zero stickiness while aiming + zero drift on physical clicks)
final class BluetoothTrackpadEngine {
    static let vendorID = 0x05AC
    static let productID = 0x024F
    static let productName = "SMARTDEVIL"
    static let maxLogicalX = 1616.0
    static let maxLogicalY = 896.0
    static let physWidthMM = 104.0
    static let physHeightMM = 68.0
    static let mmPerUnitX = physWidthMM / maxLogicalX
    static let mmPerUnitY = physHeightMM / maxLogicalY

    // Thread-safe shared state between main thread (UI/settings) and HID thread
    private let stateLock = NSLock()
    private var _config = BTTrackpadConfig.load()
    private var _isConnected = false
    private var _touchPacketCount = 0
    private var _axTrusted = false
    private var _doubleClickInterval: TimeInterval = 0.45
    private var _zoomMode: String = "gesture"
    private var _zoomScale: Double = 1.0
    private var _zoomKeyApps: Set<String> = []
    private var _displayBounds: [CGRect] = []
    private var _lastExternalTypingTime: TimeInterval = 0

    var onStatusChanged: (() -> Void)?

    var config: BTTrackpadConfig {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _config }
        set { stateLock.lock(); _config = newValue; stateLock.unlock() }
    }
    var isConnected: Bool { stateLock.lock(); defer { stateLock.unlock() }; return _isConnected }
    var touchPacketCount: Int { stateLock.lock(); defer { stateLock.unlock() }; return _touchPacketCount }

    // Dedicated HID worker thread + CFRunLoop
    private var hidThread: Thread?
    private var hidRunLoop: CFRunLoop?
    private var isStarted = false
    private var manager: IOHIDManager?
    private var attachedDevice: IOHIDDevice?
    private let reportBufSize = 64
    private let reportBuf: UnsafeMutablePointer<UInt8>

    // Event posting & shadow cursor tracking (HID-thread-only)
    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private var lastActivityDeclare: TimeInterval = 0
    private var btActivityID: IOPMAssertionID = 0
    private var notifiedHandMovedThisSession = false
    private var shadowCursorPos: CGPoint?
    private var lastCursorPostTime: TimeInterval = 0
    private var cursorFracX: Double = 0
    private var cursorFracY: Double = 0
    private var recentCursorHistory: [(t: TimeInterval, pos: CGPoint, travelMM: Double)] = []

    // 120Hz BLE de-jittering output pacer (HID-thread-only, runs ONLY while draining)
    private var pacerTimer: Timer?
    private var pacerLastTick: TimeInterval = 0
    private var pendingCursorX: Double = 0
    private var pendingCursorY: Double = 0
    private var pendingCursorForceDrag = false
    private var pendingScrollX: Double = 0
    private var pendingScrollY: Double = 0
    private var scrollPhaseActive = false

    // Adaptive One-Euro filters for pointer, drag & two-finger scroll centroid
    private var singleFilter = OneEuroFilter2D(minCutoff: 3.2, beta: 0.08, dCutoff: 1.5)
    private var singleFilterFingerID: Int?
    private var prevFilteredSingleMM: (x: Double, y: Double)?
    private var dragFilter = OneEuroFilter2D(minCutoff: 3.2, beta: 0.08, dCutoff: 1.5)
    private var dragFilterFingerID: Int?
    private var prevFilteredDragMM: (x: Double, y: Double)?
    private var twoCentroidFilter = OneEuroFilter2D(minCutoff: 4.0, beta: 0.06, dCutoff: 1.5)
    private var prevFilteredTwoCentroidMM: (x: Double, y: Double)?

    // Timing (hardware 100Hz scanTime in 0.1ms ticks removes BLE packet-batching jitter)
    private var prevWallTime: TimeInterval = 0
    private var prevScanTime: UInt16?
    private var smoothedSpeedMMPerSec: Double = 0

    // Per-frame finger tracking by transducer ID
    private var prevFingersByID: [Int: BTFingerContact] = [:]
    private var prevFingerCount = 0
    private var prevCentroidMM: (x: Double, y: Double)?
    private var lastSingleFingerPos: (x: Double, y: Double, time: TimeInterval)?

    // Session state (0 -> N fingers until all fingers lift)
    private var sessionStartTime: TimeInterval = 0
    private var sessionMaxFingers = 0
    private var sessionTravelMM: Double = 0
    private var sessionHadPhysicalClick = false
    private var sessionMultiGestureFired = false
    private var sessionLockoutSingleMove = false
    private var sessionCaughtMomentum = false

    // Two-finger scroll, pinch, rotate, smart zoom & right-edge state
    private var twoFingerMode: BTTwoFingerMode = .none
    private var scrollMayBeginSent = false
    private var twoFingerAnchorSpanMM: Double = 0
    private var twoFingerPrevSpanMM: Double = 0
    private var twoFingerAnchorAngleDeg: Double = 0
    private var twoFingerPrevAngleDeg: Double = 0
    private var twoFingerStartCentroidX: Double = 0
    private var twoFingerStartMaxX: Double = 0
    private var twoFingerCentroidAccum: (x: Double, y: Double) = (0, 0)
    private var scrollFracX: Double = 0
    private var scrollFracY: Double = 0
    private var scrollSamples: [(t: TimeInterval, dx: Double, dy: Double)] = []
    private var momentumTimer: Timer?
    private var momentumActive = false
    private var momentumVel: (x: Double, y: Double) = (0, 0)
    private var momentumLastTick: TimeInterval = 0
    private var momentumFirstTick = true
    private var momentumRate: Double = 0.9978
    private var momentumNaturalScroll = true
    private var pinchUsesKeys = false
    private var pinchKeyAcc: Double = 0

    // Two-finger double-tap Smart Zoom disambiguation (with locked tap position)
    private var lastTwoTapTime: TimeInterval = 0
    private var pendingTwoTapTimer: Timer?
    private var pendingTwoTapPos: CGPoint = .zero

    // 3-finger drag (with 0.35s Apple relay window) & 3/4-finger gesture anchors
    private var threeFingerDragging = false
    private var threeFingerDragReleasing = false
    private var threeFingerDragReleaseTimer: Timer?
    private var multiSwipeAnchorMM: (x: Double, y: Double)?
    private var fourFingerAnchorRadiusMM: Double?

    // Touchdown guard & physical button state
    private var singleTouchAnchorMM: (x: Double, y: Double)?
    private var physicalLeftDown = false
    private var physicalRightDown = false
    private var prevBtn1 = false
    private var prevBtn2 = false
    private var postClickTravelMM: Double = 0
    private var clickFreezeUntil: TimeInterval = 0
    private var postReleaseFreezeUntil: TimeInterval = 0

    // Multi-click tracking (double-click / triple-click)
    private var lastClickTime: TimeInterval = 0
    private var lastClickPos: CGPoint = .zero
    private var clickStreak: Int64 = 1

    // Typing palm rejection
    private var lastTypingTime: TimeInterval = 0

    init() {
        reportBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: reportBufSize)
        reportBuf.initialize(repeating: 0, count: reportBufSize)
    }

    deinit {
        stop()
        reportBuf.deallocate()
    }

    // MARK: - Pure math helpers (unit-tested in SelfTest.swift)

    /// Smooth C∞ Apple-style pointer acceleration factor (zero elbows, low-speed micro-precision, fast cross-screen sweep).
    static func appleAccelerationFactor(speedMMPerSec v: Double) -> Double {
        let clamped = max(0.0, v)
        let normV = clamped / 55.0
        let p = pow(normV, 1.18)
        return 0.40 + 3.15 * (p / (1.0 + p * 0.85))
    }

    static func parseTouchFrame(bytes: UnsafePointer<UInt8>, length: Int, invertX: Bool, invertY: Bool) -> BTTouchFrame? {
        guard length >= 20, bytes[0] == 5 else { return nil }
        var active: [BTFingerContact] = []
        active.reserveCapacity(4)
        for i in 0..<4 {
            let base = 1 + i * 4
            let flags = bytes[base]
            let tip = (flags & 0x01) != 0
            let conf = ((flags >> 1) & 0x01) != 0
            let tid = Int((flags >> 2) & 0x3F)
            if tip && conf {
                let b1 = UInt16(bytes[base + 1])
                let b2 = UInt16(bytes[base + 2])
                let b3 = UInt16(bytes[base + 3])
                let rawX = Double(b1 | ((b2 & 0x0F) << 8))
                let rawY = Double((b2 >> 4) | (b3 << 4))
                let x = invertX ? (maxLogicalX - rawX) : rawX
                let y = invertY ? (maxLogicalY - rawY) : rawY
                active.append(BTFingerContact(
                    slot: i,
                    id: tid,
                    x: x,
                    y: y,
                    mmX: x * mmPerUnitX,
                    mmY: y * mmPerUnitY
                ))
            }
        }
        let scanTime = UInt16(bytes[17]) | (UInt16(bytes[18]) << 8)
        let btns = bytes[19]
        return BTTouchFrame(
            fingers: active,
            btn1: (btns & 0x01) != 0,
            btn2: ((btns >> 1) & 0x01) != 0,
            scanTime: scanTime
        )
    }

    static func parseTouchFrame(array: [UInt8], invertX: Bool = false, invertY: Bool = true) -> BTTouchFrame? {
        array.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return parseTouchFrame(bytes: base, length: buf.count, invertX: invertX, invertY: invertY)
        }
    }

    static func isBottomRightClickZone(x: Double, y: Double, zoneX: Double = 0.56, zoneY: Double = 0.62) -> Bool {
        return x > (maxLogicalX * zoneX) && y > (maxLogicalY * zoneY)
    }

    static func isOuterEdgeZone(mmX: Double) -> Bool {
        return mmX < 7.5 || mmX > (physWidthMM - 7.5)
    }

    static func hardwareDeltaSeconds(prevScanTime: UInt16?, scanTime: UInt16, wallDT: TimeInterval) -> TimeInterval {
        if wallDT > 0.12 { return 0.01 }
        if let prevST = prevScanTime {
            let deltaTicks = scanTime &- prevST
            if deltaTicks > 0 && deltaTicks <= 1200 {
                return Double(deltaTicks) * 0.0001
            }
        }
        return max(0.006, min(0.04, wallDT))
    }

    // MARK: - Main-thread sync helpers

    func syncEnvironmentFromMain() {
        let trusted = AXIsProcessTrusted()
        let dbl = min(0.50, max(0.25, NSEvent.doubleClickInterval))
        let zMode = cfg.zoom
        let zScale = cfg.zoomScale
        let zApps = Set(cfg.zoomKeyApps)

        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        var bounds: [CGRect] = []
        if displayCount > 0 {
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            CGGetActiveDisplayList(displayCount, &displays, &displayCount)
            bounds = displays.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
        }

        stateLock.lock()
        _axTrusted = trusted
        _doubleClickInterval = dbl
        _zoomMode = zMode
        _zoomScale = zScale
        _zoomKeyApps = zApps
        if !bounds.isEmpty { _displayBounds = bounds }
        stateLock.unlock()
    }

    func notifyExternalKeyPress() {
        stateLock.lock()
        _lastExternalTypingTime = CACurrentMediaTime()
        stateLock.unlock()
    }

    /// Detects stale IOHIDDevice handles left behind after BLE deep sleep / wake and auto-recovers.
    func checkDeviceHealth() {
        performOnHIDThread { [weak self] in
            guard let self, let rl = CFRunLoopGetCurrent() else { return }
            if let dev = self.attachedDevice {
                let svc = IOHIDDeviceGetService(dev)
                let alive = svc != 0 && IORegistryEntryInPlane(svc, kIOServicePlane) != 0
                if !alive {
                    log("bt trackpad: stale HID handle after sleep/wake; rebuilding manager")
                    self.handleDeviceRemoved()
                    self.teardownHIDManagerOnCurrentRunLoop(rl)
                    _ = self.setupHIDManagerOnCurrentRunLoop(rl)
                }
            } else if self.manager == nil {
                _ = self.setupHIDManagerOnCurrentRunLoop(rl)
            }
        }
    }

    func updateConfig(_ transform: (inout BTTrackpadConfig) -> Void) {
        stateLock.lock()
        transform(&_config)
        let saved = _config
        stateLock.unlock()
        saved.save()
        if !saved.enabled { cancelActiveState() }
        DispatchQueue.main.async { self.onStatusChanged?() }
    }

    func resetToAppleDefaults() {
        let def = BTTrackpadConfig.appleDefaults()
        stateLock.lock()
        _config = def
        stateLock.unlock()
        def.save()
        cancelActiveState()
        DispatchQueue.main.async { self.onStatusChanged?() }
    }

    func cancelActiveState() {
        performOnHIDThread { [weak self] in
            guard let self else { return }
            self.stopPacer(clearPending: true)
            self.cancelPendingTwoTap()
            self.cancelMomentum(sendEndEvent: true)
            self.endPinchIfActive()
            self.endRotateIfActive()
            self.endScrollIfActive(withMomentum: false)
            self.endThreeFingerDragImmediately()
            self.releaseHeldButtons()
            self.resetGestureState()
        }
    }

    func start() {
        guard !isStarted else { return }
        syncEnvironmentFromMain()
        isStarted = true

        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let rl = CFRunLoopGetCurrent()
            self.stateLock.lock()
            self.hidRunLoop = rl
            self.stateLock.unlock()

            let opened = self.setupHIDManagerOnCurrentRunLoop(rl!)
            ready.signal()
            guard opened else {
                self.stateLock.lock()
                self.hidRunLoop = nil
                self.stateLock.unlock()
                return
            }

            let keepAlive = Timer(fire: Date.distantFuture, interval: 86400, repeats: true) { _ in }
            RunLoop.current.add(keepAlive, forMode: .common)
            CFRunLoopRun()
            keepAlive.invalidate()
            self.teardownHIDManagerOnCurrentRunLoop(rl!)
        }
        t.name = "local.mactouch.bt-trackpad"
        t.qualityOfService = .userInteractive
        hidThread = t
        t.start()
        _ = ready.wait(timeout: .now() + 2.0)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        stateLock.lock()
        let rl = hidRunLoop
        hidRunLoop = nil
        stateLock.unlock()
        if let rl {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self else { return }
                self.stopPacer(clearPending: true)
                self.cancelPendingTwoTap()
                self.cancelMomentum(sendEndEvent: true)
                self.endPinchIfActive()
                self.endRotateIfActive()
                self.endScrollIfActive(withMomentum: false)
                self.endThreeFingerDragImmediately()
                self.releaseHeldButtons()
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }
        hidThread = nil
    }

    private func performOnHIDThread(_ block: @escaping () -> Void) {
        stateLock.lock()
        let rl = hidRunLoop
        stateLock.unlock()
        guard let rl else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(rl)
    }

    // MARK: - HID Manager lifecycle (HID thread only)

    private func setupHIDManagerOnCurrentRunLoop(_ rl: CFRunLoop) -> Bool {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.vendorID,
            kIOHIDProductIDKey as String: Self.productID,
            kIOHIDProductKey as String: Self.productName,
        ]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let matchCB: IOHIDDeviceCallback = { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<BluetoothTrackpadEngine>.fromOpaque(ctx).takeUnretainedValue().handleDeviceMatched(device)
        }
        let removeCB: IOHIDDeviceCallback = { ctx, _, _, _ in
            guard let ctx else { return }
            Unmanaged<BluetoothTrackpadEngine>.fromOpaque(ctx).takeUnretainedValue().handleDeviceRemoved()
        }

        IOHIDManagerRegisterDeviceMatchingCallback(mgr, matchCB, selfPtr)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, removeCB, selfPtr)
        IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.commonModes.rawValue)

        let ret = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        let accessGranted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        if ret != kIOReturnSuccess && !accessGranted {
            log("bt trackpad: HID manager open failed (\(hex(UInt32(bitPattern: ret))))")
            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.commonModes.rawValue)
            return false
        }
        if ret != kIOReturnSuccess {
            log("bt trackpad: HID manager open returned \(hex(UInt32(bitPattern: ret))) with Input Monitoring granted; carrying on")
        } else {
            log("bt trackpad: HID manager open on dedicated thread (matching \(Self.productName))")
        }
        manager = mgr
        return true
    }

    private func teardownHIDManagerOnCurrentRunLoop(_ rl: CFRunLoop) {
        if let mgr = manager {
            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        stateLock.lock()
        _isConnected = false
        stateLock.unlock()
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let reportCB: IOHIDReportCallback = { ctx, _, _, _, reportID, report, reportLength in
            guard let ctx else { return }
            Unmanaged<BluetoothTrackpadEngine>.fromOpaque(ctx).takeUnretainedValue()
                .handleRawReport(reportID: reportID, report: report, length: reportLength)
        }
        IOHIDDeviceRegisterInputReportCallback(device, reportBuf, reportBufSize, reportCB, selfPtr)
        attachedDevice = device
        resetGestureState()
        stateLock.lock()
        _isConnected = true
        stateLock.unlock()
        log("bt trackpad: attached \(Self.productName) (\(String(format: "%04x:%04x", Self.vendorID, Self.productID)))")
        DispatchQueue.main.async { self.onStatusChanged?() }
    }

    private func handleDeviceRemoved() {
        attachedDevice = nil
        stopPacer(clearPending: true)
        cancelPendingTwoTap()
        cancelMomentum(sendEndEvent: true)
        endPinchIfActive()
        endRotateIfActive()
        endScrollIfActive(withMomentum: false)
        endThreeFingerDragImmediately()
        releaseHeldButtons()
        resetGestureState()
        stateLock.lock()
        _isConnected = false
        stateLock.unlock()
        log("bt trackpad: detached \(Self.productName)")
        DispatchQueue.main.async { self.onStatusChanged?() }
    }

    private func resetGestureState() {
        prevFingersByID.removeAll()
        prevFingerCount = 0
        prevCentroidMM = nil
        lastSingleFingerPos = nil
        prevWallTime = 0
        prevScanTime = nil
        smoothedSpeedMMPerSec = 0
        singleFilter.reset()
        singleFilterFingerID = nil
        prevFilteredSingleMM = nil
        dragFilter.reset()
        dragFilterFingerID = nil
        prevFilteredDragMM = nil
        twoCentroidFilter.reset()
        prevFilteredTwoCentroidMM = nil
        shadowCursorPos = nil
        recentCursorHistory.removeAll()
        sessionMaxFingers = 0
        sessionTravelMM = 0
        sessionHadPhysicalClick = false
        sessionMultiGestureFired = false
        sessionLockoutSingleMove = false
        sessionCaughtMomentum = false
        notifiedHandMovedThisSession = false
        twoFingerMode = .none
        scrollPhaseActive = false
        scrollMayBeginSent = false
        twoFingerCentroidAccum = (0, 0)
        scrollFracX = 0
        scrollFracY = 0
        scrollSamples.removeAll()
        cursorFracX = 0
        cursorFracY = 0
        pendingCursorX = 0
        pendingCursorY = 0
        pendingScrollX = 0
        pendingScrollY = 0
        singleTouchAnchorMM = nil
        threeFingerDragging = false
        threeFingerDragReleasing = false
        threeFingerDragReleaseTimer?.invalidate()
        threeFingerDragReleaseTimer = nil
        multiSwipeAnchorMM = nil
        fourFingerAnchorRadiusMM = nil
        prevBtn1 = false
        prevBtn2 = false
        postClickTravelMM = 0
        clickFreezeUntil = 0
        postReleaseFreezeUntil = 0
    }

    // MARK: - HID Report Handling (HID thread only)

    private func handleRawReport(reportID: UInt32, report: UnsafeMutablePointer<UInt8>, length: Int) {
        if reportID == 1 && length >= 9 {
            let hasRegularKey = (report[3] | report[4] | report[5] | report[6] | report[7] | report[8]) != 0
            if hasRegularKey { lastTypingTime = CACurrentMediaTime() }
            return
        }

        guard reportID == 5, length >= 20 else { return }

        stateLock.lock()
        _touchPacketCount += 1
        let pkt = _touchPacketCount
        let c = _config
        let trusted = _axTrusted
        stateLock.unlock()

        if pkt == 1 {
            log("bt trackpad: first touch frame received")
            DispatchQueue.main.async { self.onStatusChanged?() }
        }

        guard c.enabled, trusted, !probe else { return }
        guard let frame = Self.parseTouchFrame(bytes: report, length: length, invertX: c.invertX, invertY: c.invertY) else { return }
        processTouchFrame(frame, cfg: c)
    }

    private func computeHardwareDT(scanTime: UInt16, now: TimeInterval) -> TimeInterval {
        let wallDT = prevWallTime > 0 ? (now - prevWallTime) : 0.01
        defer {
            prevWallTime = now
            prevScanTime = scanTime
        }
        return Self.hardwareDeltaSeconds(prevScanTime: prevScanTime, scanTime: scanTime, wallDT: wallDT)
    }

    private func declareBTUserActivity(now: TimeInterval) {
        guard now - lastActivityDeclare >= 2.0 else { return }
        lastActivityDeclare = now
        _ = IOPMAssertionDeclareUserActivity("MacTouch Bluetooth Trackpad" as CFString, kIOPMUserActiveLocal, &btActivityID)
    }

    private func notifyMainHandMoved() {
        guard !notifiedHandMovedThisSession else { return }
        notifiedHandMovedThisSession = true
        DispatchQueue.main.async { handMoved() }
    }

    // MARK: - Core Gesture State Machine (HID thread only)

    private func processTouchFrame(_ frame: BTTouchFrame, cfg c: BTTrackpadConfig) {
        let now = CACurrentMediaTime()
        let dt = computeHardwareDT(scanTime: frame.scanTime, now: now)
        let count = frame.fingers.count
        let centroid = computeCentroid(frame.fingers)

        if count > 0 || frame.btn1 || frame.btn2 {
            declareBTUserActivity(now: now)
        }

        if count == 1, let f = frame.fingers.first {
            lastSingleFingerPos = (f.x, f.y, now)
        }

        let caughtMomentumNow = count > 0 && momentumActive
        if caughtMomentumNow {
            cancelMomentum(sendEndEvent: true)
            sessionCaughtMomentum = true
        }

        // Start of a new touch session
        if prevFingerCount == 0 && count > 0 {
            sessionStartTime = now
            sessionMaxFingers = count
            sessionTravelMM = 0
            sessionHadPhysicalClick = false
            sessionMultiGestureFired = false
            sessionLockoutSingleMove = false
            notifiedHandMovedThisSession = false
            sessionCaughtMomentum = caughtMomentumNow
            twoFingerMode = .none
            scrollPhaseActive = false
            scrollMayBeginSent = false
            twoFingerCentroidAccum = (0, 0)
            scrollFracX = 0
            scrollFracY = 0
            scrollSamples.removeAll()
            multiSwipeAnchorMM = nil
            fourFingerAnchorRadiusMM = nil
            smoothedSpeedMMPerSec = 0
            singleFilter.reset()
            singleFilterFingerID = nil
            prevFilteredSingleMM = nil
            twoCentroidFilter.reset()
            prevFilteredTwoCentroidMM = nil
            singleTouchAnchorMM = frame.fingers.first.map { ($0.mmX, $0.mmY) }
            recentCursorHistory.removeAll()
            syncShadowCursor(now: now, force: true)
            if let cur = shadowCursorPos {
                recentCursorHistory.append((now, cur, 0))
            }
        }

        if count > sessionMaxFingers {
            sessionMaxFingers = count
        }

        // Handle physical clickpad microswitch first
        handlePhysicalButtons(frame: frame, now: now, cfg: c)

        // While physical click button is held: 1€-filtered single-finger drag OR thumb-hold + 2nd-finger drag
        if physicalLeftDown || physicalRightDown {
            endPinchIfActive()
            endRotateIfActive()
            endScrollIfActive(withMomentum: false)
            endThreeFingerDragImmediately()
            if count >= 1 {
                var bestFinger: BTFingerContact?
                var bestPrev: BTFingerContact?
                var bestDist = 0.0
                for f in frame.fingers {
                    if let prev = prevFingersByID[f.id] {
                        let d = hypot(f.mmX - prev.mmX, f.mmY - prev.mmY)
                        if d < 25.0 && d > bestDist {
                            bestDist = d
                            bestFinger = f
                            bestPrev = prev
                        }
                    }
                }
                if let bf = bestFinger, let bp = bestPrev, bestDist > 0.001 {
                    if dragFilterFingerID != bf.id {
                        dragFilterFingerID = bf.id
                        dragFilter.reset(to: (bp.mmX, bp.mmY))
                        prevFilteredDragMM = (bp.mmX, bp.mmY)
                    }
                    let filt = dragFilter.filter(x: bf.mmX, y: bf.mmY, dt: dt)
                    let prevFilt = prevFilteredDragMM ?? (bp.mmX, bp.mmY)
                    prevFilteredDragMM = filt
                    let dxMM = filt.x - prevFilt.x
                    let dyMM = filt.y - prevFilt.y

                    sessionTravelMM += bestDist
                    postClickTravelMM += bestDist
                    let inFreeze = now < clickFreezeUntil && postClickTravelMM < 1.35
                    if !inFreeze && hypot(dxMM, dyMM) > 0.0005 {
                        queueCursorMovement(dxMM: dxMM, dyMM: dyMM, dt: dt, now: now, cfg: c, ramp: 1.0, forceDrag: false)
                    }
                }
            }
            updatePreviousFingers(frame.fingers, centroid: centroid)
            return
        }

        // Apple 0.35s Three-Finger Drag Relay:
        // When lifting 3 fingers at the edge of the compact pad, hold leftMouseDown for 0.35s so repositioning
        // 3 fingers continues dragging smoothly without dropping windows or text selections.
        if threeFingerDragging {
            if count == 3 {
                if threeFingerDragReleasing {
                    cancelThreeFingerDragReleaseTimer()
                    threeFingerDragReleasing = false
                    multiSwipeAnchorMM = centroid
                    dragFilterFingerID = -3
                    dragFilter.reset(to: centroid)
                    prevFilteredDragMM = centroid
                }
            } else if count == 0 {
                if !threeFingerDragReleasing {
                    scheduleThreeFingerDragRelease()
                }
            } else if prevFingerCount == 3 || threeFingerDragReleasing {
                // Lifting 3 fingers often passes through 2->1->0 for 10-20ms; arm relay instead of leaking 2-finger scroll
                if !threeFingerDragReleasing && sessionMultiGestureFired {
                    scheduleThreeFingerDragRelease()
                    updatePreviousFingers(frame.fingers, centroid: centroid)
                    return
                }
                // A brand-new 1/2/4-finger touch while in relay cancels relay immediately and handles the new touch
                if prevFingerCount == 0 {
                    endThreeFingerDragImmediately()
                } else {
                    updatePreviousFingers(frame.fingers, centroid: centroid)
                    return
                }
            } else {
                endThreeFingerDragImmediately()
            }
        }

        if count != 2 {
            endPinchIfActive()
            endRotateIfActive()
            if twoFingerMode == .scrolling {
                endScrollIfActive(withMomentum: true)
            } else if scrollMayBeginSent {
                postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 8, momentumPhase: 0, natural: c.naturalScroll)
                scrollMayBeginSent = false
            }
            twoFingerMode = .none
            twoCentroidFilter.reset()
            prevFilteredTwoCentroidMM = nil
        }

        if count >= 2 {
            sessionLockoutSingleMove = true
            clearPendingCursor()
        }

        // Combined typing palm rejection: SMARTDEVIL keyboard + MacBook built-in / external keyboards + outer-edge palm guard
        stateLock.lock()
        let extTyping = _lastExternalTypingTime
        stateLock.unlock()
        let latestTypingTime = max(lastTypingTime, extTyping)
        let sinceTyping = now - latestTypingTime
        let inEdgePalmZone = singleTouchAnchorMM.map { Self.isOuterEdgeZone(mmX: $0.x) } ?? false
        let suppressForPalm: Bool = {
            guard c.palmRejection && count == 1 else { return false }
            if sinceTyping < 0.25 && sessionTravelMM < 5.0 { return true }
            if inEdgePalmZone && sinceTyping < 0.55 && sessionTravelMM < 4.5 { return true }
            return false
        }()

        switch count {
        case 1:
            let f = frame.fingers[0]
            if singleTouchAnchorMM == nil {
                singleTouchAnchorMM = (f.mmX, f.mmY)
            }
            if singleFilterFingerID != f.id {
                singleFilterFingerID = f.id
                singleFilter.reset(to: (f.mmX, f.mmY))
                prevFilteredSingleMM = (f.mmX, f.mmY)
            }

            if !sessionLockoutSingleMove, let prevRaw = prevFingersByID[f.id], let prevFilt = prevFilteredSingleMM {
                let rawDist = hypot(f.mmX - prevRaw.mmX, f.mmY - prevRaw.mmY)
                if rawDist < 25.0 {
                    let filt = singleFilter.filter(x: f.mmX, y: f.mmY, dt: dt)
                    prevFilteredSingleMM = filt
                    let dxMM = filt.x - prevFilt.x
                    let dyMM = filt.y - prevFilt.y
                    let distMM = hypot(dxMM, dyMM)
                    sessionTravelMM += rawDist

                    // Brief post-click-release spring-back guard (~105ms, breaks out smoothly at 1.0mm)
                    if now < postReleaseFreezeUntil {
                        if let anchor = singleTouchAnchorMM, hypot(f.mmX - anchor.x, f.mmY - anchor.y) >= 1.0 {
                            postReleaseFreezeUntil = 0
                        } else {
                            break
                        }
                    }

                    // Feather-light touchdown tap-wobble guard (0.38mm) with smooth ramp-in to 1.0mm
                    var ramp = 1.0
                    if let anchor = singleTouchAnchorMM {
                        let dAnchor = hypot(f.mmX - anchor.x, f.mmY - anchor.y)
                        if dAnchor < c.touchdownDeadzoneMM {
                            break
                        }
                        if c.touchdownDeadzoneMM > 0 && dAnchor < (c.touchdownDeadzoneMM + 0.62) {
                            ramp = (dAnchor - c.touchdownDeadzoneMM) / 0.62
                        }
                    }

                    if !suppressForPalm && distMM > 0.0005 {
                        // If a 2-finger tap right-click was waiting for a possible Smart Zoom double-tap,
                        // moving away with 1 finger proves it was a single right-click -> fire immediately at locked pos!
                        flushPendingTwoTapImmediately()
                        queueCursorMovement(dxMM: dxMM, dyMM: dyMM, dt: dt, now: now, cfg: c, ramp: ramp, forceDrag: false)
                    }
                }
            }

        case 2:
            if let rawCent = centroid {
                let f0 = frame.fingers[0]
                let f1 = frame.fingers[1]
                let spanMM = hypot(f0.mmX - f1.mmX, f0.mmY - f1.mmY)
                let angDeg = atan2(f1.mmY - f0.mmY, f1.mmX - f0.mmX) * 180.0 / .pi

                if twoFingerMode == .none {
                    twoFingerMode = .undecided
                    twoFingerAnchorSpanMM = spanMM
                    twoFingerPrevSpanMM = spanMM
                    twoFingerAnchorAngleDeg = angDeg
                    twoFingerPrevAngleDeg = angDeg
                    twoFingerStartCentroidX = rawCent.x
                    twoFingerStartMaxX = max(f0.mmX, f1.mmX)
                    twoFingerCentroidAccum = (0, 0)
                    scrollSamples.removeAll()
                    twoCentroidFilter.reset(to: rawCent)
                    prevFilteredTwoCentroidMM = rawCent
                    postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 128, momentumPhase: 0, natural: c.naturalScroll)
                    scrollMayBeginSent = true
                } else if let prevRawC = prevCentroidMM, let prevFiltC = prevFilteredTwoCentroidMM {
                    let rawMoveMM = hypot(rawCent.x - prevRawC.x, rawCent.y - prevRawC.y)
                    let dSpanMM = spanMM - twoFingerPrevSpanMM
                    let dAngDeg = wrapAngleDeg(angDeg - twoFingerPrevAngleDeg)
                    twoFingerPrevSpanMM = spanMM
                    twoFingerPrevAngleDeg = angDeg

                    if rawMoveMM < 25.0 && abs(dSpanMM) < 25.0 {
                        let filtC = twoCentroidFilter.filter(x: rawCent.x, y: rawCent.y, dt: dt)
                        prevFilteredTwoCentroidMM = filtC
                        let dxMM = filtC.x - prevFiltC.x
                        let dyMM = filtC.y - prevFiltC.y
                        let moveMM = hypot(dxMM, dyMM)
                        sessionTravelMM += max(rawMoveMM, abs(dSpanMM) * 0.5)

                        switch twoFingerMode {
                        case .undecided:
                            twoFingerCentroidAccum.x += dxMM
                            twoFingerCentroidAccum.y += dyMM
                            let totalCentroid = hypot(twoFingerCentroidAccum.x, twoFingerCentroidAccum.y)
                            let totalSpanChange = spanMM - twoFingerAnchorSpanMM
                            let totalAngleChange = abs(wrapAngleDeg(angDeg - twoFingerAnchorAngleDeg))

                            if c.rightEdgeNC
                                && twoFingerStartCentroidX > Self.physWidthMM * 0.84
                                && twoFingerStartMaxX > Self.physWidthMM * 0.90
                                && twoFingerCentroidAccum.x < -11.0
                                && abs(twoFingerCentroidAccum.x) > abs(twoFingerCentroidAccum.y) * 2.2 {
                                if scrollMayBeginSent {
                                    postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 8, momentumPhase: 0, natural: c.naturalScroll)
                                    scrollMayBeginSent = false
                                }
                                twoFingerMode = .rightEdge
                                sessionMultiGestureFired = true
                                DispatchQueue.main.async { toggleNotificationCenter() }
                            } else if c.rotateGesture && spanMM > 16.0
                                && totalAngleChange > 11.0
                                && (totalAngleChange * 0.45) > abs(totalSpanChange)
                                && (totalAngleChange * 0.35) > totalCentroid {
                                if scrollMayBeginSent {
                                    postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 8, momentumPhase: 0, natural: c.naturalScroll)
                                    scrollMayBeginSent = false
                                }
                                twoFingerMode = .rotating
                                postRotate(deg: 0, phase: 1)
                            } else if c.pinchToZoom
                                && abs(totalSpanChange) > 3.5
                                && abs(totalSpanChange) > totalCentroid * 1.45 {
                                if scrollMayBeginSent {
                                    postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 8, momentumPhase: 0, natural: c.naturalScroll)
                                    scrollMayBeginSent = false
                                }
                                beginPinch(initialSpanDeltaMM: totalSpanChange, cfg: c)
                            } else if totalCentroid > 0.95 {
                                twoFingerMode = .scrolling
                                scrollMayBeginSent = false
                                scrollPhaseActive = true
                                momentumRate = c.momentum
                                momentumNaturalScroll = c.naturalScroll
                                // Emit Began phase immediately, then pace smooth deltas at 120Hz
                                postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 1, momentumPhase: 0, natural: c.naturalScroll)
                                queueTwoFingerScroll(dxMM: twoFingerCentroidAccum.x, dyMM: twoFingerCentroidAccum.y, now: now, cfg: c)
                                twoFingerCentroidAccum = (0, 0)
                            }

                        case .scrolling:
                            if moveMM > 0.0005 {
                                queueTwoFingerScroll(dxMM: dxMM, dyMM: dyMM, now: now, cfg: c)
                            }

                        case .pinching:
                            if abs(dSpanMM) > 0.02 {
                                updatePinch(dSpanMM: dSpanMM, prevSpanMM: max(5.0, spanMM - dSpanMM), curSpanMM: max(5.0, spanMM), cfg: c)
                            }

                        case .rotating:
                            let cocoaDeg = -dAngDeg
                            if abs(cocoaDeg) > 0.05 && abs(cocoaDeg) < 45.0 {
                                postRotate(deg: cocoaDeg, phase: 2)
                            }

                        case .rightEdge, .none:
                            break
                        }
                    }
                }
            }

        case 3:
            if let cent = centroid {
                if c.threeFingerDrag {
                    if threeFingerDragging {
                        if dragFilterFingerID != -3 {
                            dragFilterFingerID = -3
                            dragFilter.reset(to: cent)
                            prevFilteredDragMM = cent
                        }
                        if let prevRawC = prevCentroidMM, let prevFiltC = prevFilteredDragMM {
                            let rawD = hypot(cent.x - prevRawC.x, cent.y - prevRawC.y)
                            if rawD < 25.0 {
                                let filt = dragFilter.filter(x: cent.x, y: cent.y, dt: dt)
                                prevFilteredDragMM = filt
                                let dxMM = filt.x - prevFiltC.x
                                let dyMM = filt.y - prevFiltC.y
                                sessionTravelMM += rawD
                                if hypot(dxMM, dyMM) > 0.0005 {
                                    queueCursorMovement(dxMM: dxMM, dyMM: dyMM, dt: dt, now: now, cfg: c, ramp: 1.0, forceDrag: true)
                                }
                            }
                        }
                    } else if multiSwipeAnchorMM == nil {
                        multiSwipeAnchorMM = cent
                    } else if let anchor = multiSwipeAnchorMM {
                        let d = hypot(cent.x - anchor.x, cent.y - anchor.y)
                        sessionTravelMM = max(sessionTravelMM, d)
                        if d > 2.2 {
                            flushPendingTwoTapImmediately()
                            threeFingerDragging = true
                            threeFingerDragReleasing = false
                            sessionMultiGestureFired = true
                            clearPendingCursor()
                            dragFilterFingerID = -3
                            dragFilter.reset(to: cent)
                            prevFilteredDragMM = cent
                            postMouseButton(type: .leftMouseDown, button: .left, clickState: 1)
                            queueCursorMovement(dxMM: cent.x - anchor.x, dyMM: cent.y - anchor.y, dt: dt, now: now, cfg: c, ramp: 1.0, forceDrag: true)
                        }
                    }
                } else if c.multiFingerGestures {
                    if multiSwipeAnchorMM == nil {
                        multiSwipeAnchorMM = cent
                    } else if !sessionMultiGestureFired, let anchor = multiSwipeAnchorMM {
                        let dx = cent.x - anchor.x
                        let dy = cent.y - anchor.y
                        sessionTravelMM = max(sessionTravelMM, hypot(dx, dy))
                        if abs(dx) > c.swipeThresholdMM || abs(dy) > c.swipeThresholdMM {
                            sessionMultiGestureFired = true
                            triggerSwipeGesture(dx: dx, dy: dy, naturalScroll: c.naturalScroll)
                        }
                    }
                }
            }

        case 4:
            if c.multiFingerGestures, let cent = centroid {
                let radius = computeMeanRadius(frame.fingers, centroid: cent)
                if multiSwipeAnchorMM == nil {
                    multiSwipeAnchorMM = cent
                    fourFingerAnchorRadiusMM = radius
                } else if !sessionMultiGestureFired, let anchor = multiSwipeAnchorMM, let anchorR = fourFingerAnchorRadiusMM {
                    let dx = cent.x - anchor.x
                    let dy = cent.y - anchor.y
                    let dRadius = radius - anchorR
                    let moveDist = hypot(dx, dy)
                    sessionTravelMM = max(sessionTravelMM, max(moveDist, abs(dRadius)))

                    if abs(dRadius) > 5.5 && abs(dRadius) > moveDist * 0.75 {
                        sessionMultiGestureFired = true
                        if dRadius < 0 { triggerLaunchpad() } else { triggerShowDesktop() }
                    } else if abs(dx) > c.swipeThresholdMM || abs(dy) > c.swipeThresholdMM {
                        sessionMultiGestureFired = true
                        triggerSwipeGesture(dx: dx, dy: dy, naturalScroll: c.naturalScroll)
                    }
                }
            }

        case 0:
            if prevFingerCount > 0 {
                let duration = now - sessionStartTime
                let isQuickTap = duration < 0.26 && sessionTravelMM < 3.2 && !sessionHadPhysicalClick && !sessionMultiGestureFired && !sessionCaughtMomentum
                let palmBlocked = c.palmRejection && (sinceTyping < 0.30 || (inEdgePalmZone && sinceTyping < 0.55))
                if isQuickTap && !palmBlocked {
                    clearPendingCursor()
                    if sessionMaxFingers == 1 && c.tapToClick {
                        endThreeFingerDragImmediately()
                        flushPendingTwoTapImmediately()
                        performTapClick(button: .left, now: now)
                    } else if sessionMaxFingers == 2 {
                        endThreeFingerDragImmediately()
                        handleTwoFingerTap(now: now, cfg: c)
                    } else if sessionMaxFingers == 3 && c.threeFingerTap {
                        endThreeFingerDragImmediately()
                        postLookUp()
                    }
                }
            }
            multiSwipeAnchorMM = nil
            fourFingerAnchorRadiusMM = nil
            sessionMaxFingers = 0
            sessionTravelMM = 0
            sessionLockoutSingleMove = false
            sessionCaughtMomentum = false
            singleTouchAnchorMM = nil
            singleFilterFingerID = nil
            prevFilteredSingleMM = nil

        default:
            break
        }

        updatePreviousFingers(frame.fingers, centroid: centroid)
    }

    // MARK: - 120Hz BLE De-Jittering Output Pacer & Shadow Cursor

    private func syncShadowCursor(now: TimeInterval, force: Bool) {
        if force || shadowCursorPos == nil || (now - lastCursorPostTime) > 0.045 {
            shadowCursorPos = CGEvent(source: nil)?.location ?? .zero
            cursorFracX = 0
            cursorFracY = 0
        }
    }

    private func currentEffectiveCursorLocation() -> CGPoint {
        if let s = shadowCursorPos, (CACurrentMediaTime() - lastCursorPostTime) <= 0.06 {
            return s
        }
        let loc = CGEvent(source: nil)?.location ?? .zero
        shadowCursorPos = loc
        return loc
    }

    private func recordCursorHistory(now: TimeInterval, pos: CGPoint) {
        recentCursorHistory.removeAll { (now - $0.t) > 0.14 }
        recentCursorHistory.append((now, pos, sessionTravelMM))
    }

    /// Rewinds minor pre-click dome-press squish (~85ms lookback) when finger was aimed nearly still (<1.8mm).
    private func applyPreClickSquishRollback(now: TimeInterval) {
        clearPendingCursor()
        guard let latest = recentCursorHistory.last else { return }
        let targetTime = now - 0.085
        // Pick the sample closest to 85ms ago
        guard let pre = recentCursorHistory.first(where: { $0.t >= targetTime }) ?? recentCursorHistory.first else { return }
        let recentTravel = latest.travelMM - pre.travelMM
        let shiftPx = hypot(latest.pos.x - pre.pos.x, latest.pos.y - pre.pos.y)
        if recentTravel < 1.8 && shiftPx > 0.5 && shiftPx < 40.0 {
            let snapped = clampToDisplays(pre.pos)
            shadowCursorPos = snapped
            cursorFracX = 0
            cursorFracY = 0
            lastCursorPostTime = now
            if let mv = CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: snapped, mouseButton: .left) {
                mv.flags = currentModifierFlags()
                mv.post(tap: .cghidEventTap)
            }
        }
    }

    private func queueCursorMovement(dxMM: Double, dyMM: Double, dt: TimeInterval, now: TimeInterval, cfg c: BTTrackpadConfig, ramp: Double, forceDrag: Bool) {
        let distMM = hypot(dxMM, dyMM)
        let instSpeed = distMM / max(dt, 0.004)
        // Smooth exponential velocity filter (~25ms time constant) eliminates frame-to-frame speed chatter
        let alphaV = 1.0 - exp(-dt / 0.025)
        smoothedSpeedMMPerSec += alphaV * (instSpeed - smoothedSpeedMMPerSec)

        let baseGain = c.basePointerGain * c.pointerSpeed
        let accelFactor = Self.appleAccelerationFactor(speedMMPerSec: smoothedSpeedMMPerSec)
        let gain = baseGain * accelFactor * ramp

        pendingCursorX += dxMM * gain
        pendingCursorY += dyMM * gain
        pendingCursorForceDrag = forceDrag

        // Immediate low-latency emit if pacer is idle, then let 120Hz pacer smoothly drain the rest across BLE gaps
        if pacerTimer == nil {
            pacerLastTick = now
            emitPacedCursorSlice(fraction: 0.62, now: now)
            startPacerIfNeeded(now: now)
        }
    }

    private func queueTwoFingerScroll(dxMM: Double, dyMM: Double, now: TimeInterval, cfg c: BTTrackpadConfig) {
        let sign = c.naturalScroll ? 1.0 : -1.0
        let gain = c.baseScrollGain * c.scrollSpeed

        var adjX = dxMM
        var adjY = dyMM
        // Clean dominant-axis stabilization: keeps vertical web/doc scrolling razor-straight while allowing 360° diagonal pan
        if abs(adjY) > abs(adjX) * 2.5 { adjX = 0 }
        else if abs(adjX) > abs(adjY) * 2.5 { adjY = 0 }

        let deltaX = adjX * gain * sign
        let deltaY = adjY * gain * sign

        scrollSamples.removeAll { now - $0.t > 0.10 }
        scrollSamples.append((now, deltaX, deltaY))

        pendingScrollX += deltaX
        pendingScrollY += deltaY

        if pacerTimer == nil {
            pacerLastTick = now
            emitPacedScrollSlice(fraction: 0.62)
            startPacerIfNeeded(now: now)
        }
    }

    private func startPacerIfNeeded(now: TimeInterval) {
        guard pacerTimer == nil else { return }
        guard hypot(pendingCursorX, pendingCursorY) >= 0.08 || (scrollPhaseActive && hypot(pendingScrollX, pendingScrollY) >= 0.08) else { return }
        pacerLastTick = now
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            self?.pacerTick()
        }
        RunLoop.current.add(t, forMode: .common)
        pacerTimer = t
    }

    private func pacerTick() {
        let now = CACurrentMediaTime()
        let dt = min(0.025, max(0.002, now - pacerLastTick))
        pacerLastTick = now
        // Exponential drain with 8.5ms time constant -> ~62% per 8.33ms tick (<8.5ms avg latency, zero BLE stutter)
        let frac = 1.0 - exp(-dt / 0.0085)

        var active = false
        if hypot(pendingCursorX, pendingCursorY) >= 0.08 {
            emitPacedCursorSlice(fraction: frac, now: now)
            if hypot(pendingCursorX, pendingCursorY) >= 0.08 { active = true }
        }
        if scrollPhaseActive && hypot(pendingScrollX, pendingScrollY) >= 0.08 {
            emitPacedScrollSlice(fraction: frac)
            if hypot(pendingScrollX, pendingScrollY) >= 0.08 { active = true }
        }
        if !active {
            stopPacer(clearPending: false)
        }
    }

    private func emitPacedCursorSlice(fraction: Double, now: TimeInterval) {
        let sliceX: Double
        let sliceY: Double
        if hypot(pendingCursorX, pendingCursorY) < 0.75 {
            sliceX = pendingCursorX; sliceY = pendingCursorY
            pendingCursorX = 0; pendingCursorY = 0
        } else {
            sliceX = pendingCursorX * fraction; sliceY = pendingCursorY * fraction
            pendingCursorX -= sliceX; pendingCursorY -= sliceY
        }

        let pxX = sliceX + cursorFracX
        let pxY = sliceY + cursorFracY
        let stepX = pxX.rounded(.towardZero)
        let stepY = pxY.rounded(.towardZero)
        cursorFracX = pxX - stepX
        cursorFracY = pxY - stepY

        if stepX == 0 && stepY == 0 { return }

        syncShadowCursor(now: now, force: false)
        let cur = shadowCursorPos ?? .zero
        let next = clampToDisplays(CGPoint(x: cur.x + stepX, y: cur.y + stepY))
        shadowCursorPos = next
        lastCursorPostTime = now
        recordCursorHistory(now: now, pos: next)

        let eventType: CGEventType
        let btn: CGMouseButton
        if physicalLeftDown || pendingCursorForceDrag {
            eventType = .leftMouseDragged
            btn = .left
        } else if physicalRightDown {
            eventType = .rightMouseDragged
            btn = .right
        } else {
            eventType = .mouseMoved
            btn = .left
        }

        if let ev = CGEvent(mouseEventSource: eventSource, mouseType: eventType, mouseCursorPosition: next, mouseButton: btn) {
            ev.flags = currentModifierFlags()
            ev.setIntegerValueField(.mouseEventDeltaX, value: Int64(stepX))
            ev.setIntegerValueField(.mouseEventDeltaY, value: Int64(stepY))
            ev.post(tap: .cghidEventTap)
            notifyMainHandMoved()
        }
    }

    private func emitPacedScrollSlice(fraction: Double) {
        guard scrollPhaseActive else {
            pendingScrollX = 0; pendingScrollY = 0
            return
        }
        let sliceX: Double
        let sliceY: Double
        if hypot(pendingScrollX, pendingScrollY) < 0.75 {
            sliceX = pendingScrollX; sliceY = pendingScrollY
            pendingScrollX = 0; pendingScrollY = 0
        } else {
            sliceX = pendingScrollX * fraction; sliceY = pendingScrollY * fraction
            pendingScrollX -= sliceX; pendingScrollY -= sliceY
        }

        let rawX = sliceX + scrollFracX
        let rawY = sliceY + scrollFracY
        let pxX = rawX.rounded(.towardZero)
        let pxY = rawY.rounded(.towardZero)
        scrollFracX = rawX - pxX
        scrollFracY = rawY - pxY

        if pxX == 0 && pxY == 0 { return }
        postPixelScroll(pxX: Int32(pxX), pxY: Int32(pxY), scrollPhase: 2, momentumPhase: 0, natural: momentumNaturalScroll)
    }

    private func flushPendingScrollBeforeEnd() {
        guard scrollPhaseActive else { return }
        let rawX = pendingScrollX + scrollFracX
        let rawY = pendingScrollY + scrollFracY
        pendingScrollX = 0; pendingScrollY = 0
        scrollFracX = 0; scrollFracY = 0
        let pxX = rawX.rounded(.towardZero)
        let pxY = rawY.rounded(.towardZero)
        if pxX != 0 || pxY != 0 {
            postPixelScroll(pxX: Int32(pxX), pxY: Int32(pxY), scrollPhase: 2, momentumPhase: 0, natural: momentumNaturalScroll)
        }
    }

    private func clearPendingCursor() {
        pendingCursorX = 0
        pendingCursorY = 0
        cursorFracX = 0
        cursorFracY = 0
        if !scrollPhaseActive {
            stopPacer(clearPending: false)
        }
    }

    private func stopPacer(clearPending: Bool) {
        pacerTimer?.invalidate()
        pacerTimer = nil
        if clearPending {
            pendingCursorX = 0; pendingCursorY = 0
            pendingScrollX = 0; pendingScrollY = 0
        }
    }

    // MARK: - Geometry Helpers

    private func updatePreviousFingers(_ fingers: [BTFingerContact], centroid: (x: Double, y: Double)?) {
        prevFingersByID.removeAll(keepingCapacity: true)
        for f in fingers { prevFingersByID[f.id] = f }
        prevFingerCount = fingers.count
        prevCentroidMM = centroid
    }

    private func computeCentroid(_ fingers: [BTFingerContact]) -> (x: Double, y: Double)? {
        guard !fingers.isEmpty else { return nil }
        var sx = 0.0, sy = 0.0
        for f in fingers { sx += f.mmX; sy += f.mmY }
        let n = Double(fingers.count)
        return (sx / n, sy / n)
    }

    private func computeMeanRadius(_ fingers: [BTFingerContact], centroid: (x: Double, y: Double)) -> Double {
        guard !fingers.isEmpty else { return 0 }
        var sum = 0.0
        for f in fingers { sum += hypot(f.mmX - centroid.x, f.mmY - centroid.y) }
        return sum / Double(fingers.count)
    }

    private func wrapAngleDeg(_ deg: Double) -> Double {
        var d = deg
        while d > 180 { d -= 360 }
        while d < -180 { d += 360 }
        return d
    }

    private func currentModifierFlags() -> CGEventFlags {
        let raw = CGEventSource.flagsState(.combinedSessionState)
        let allowed: CGEventFlags = [.maskAlphaShift, .maskShift, .maskControl, .maskAlternate, .maskCommand]
        return raw.intersection(allowed)
    }

    private func clampToDisplays(_ pt: CGPoint) -> CGPoint {
        stateLock.lock()
        let boundsList = _displayBounds
        stateLock.unlock()
        guard !boundsList.isEmpty else { return pt }

        for b in boundsList {
            if pt.x >= b.minX && pt.x <= b.maxX - 1 && pt.y >= b.minY && pt.y <= b.maxY - 1 {
                return pt
            }
        }
        var bestPt = pt
        var bestDist = Double.greatestFiniteMagnitude
        for b in boundsList {
            let cx = min(max(pt.x, b.minX), b.maxX - 1)
            let cy = min(max(pt.y, b.minY), b.maxY - 1)
            let d = hypot(pt.x - cx, pt.y - cy)
            if d < bestDist {
                bestDist = d
                bestPt = CGPoint(x: cx, y: cy)
            }
        }
        return bestPt
    }

    // MARK: - Physical Clickpad, Tap-to-Click & Two-Finger Smart Zoom

    private func handlePhysicalButtons(frame: BTTouchFrame, now: TimeInterval, cfg c: BTTrackpadConfig) {
        if frame.btn1 && !prevBtn1 {
            cancelPendingTwoTap()
            applyPreClickSquishRollback(now: now)
            sessionHadPhysicalClick = true
            postClickTravelMM = 0
            clickFreezeUntil = now + c.clickFreezeSec

            let twoFingerTransition = prevFingerCount >= 2 && frame.fingers.count == 1
                && twoFingerMode != .scrolling && twoFingerMode != .pinching && twoFingerMode != .rotating
            let isTwoFinger = frame.fingers.count >= 2 || twoFingerTransition

            let isCornerRight: Bool = {
                guard c.cornerRightClick else { return false }
                if frame.fingers.count == 1, let f = frame.fingers.first {
                    return Self.isBottomRightClickZone(x: f.x, y: f.y, zoneX: c.rightClickZoneX, zoneY: c.rightClickZoneY)
                }
                if frame.fingers.isEmpty, let recent = lastSingleFingerPos, (now - recent.time) < 0.12 {
                    return Self.isBottomRightClickZone(x: recent.x, y: recent.y, zoneX: c.rightClickZoneX, zoneY: c.rightClickZoneY)
                }
                return false
            }()

            if isTwoFinger || isCornerRight {
                postMouseButton(type: .rightMouseDown, button: .right, clickState: 1)
                physicalRightDown = true
            } else {
                let cs = nextClickState(now: now, pos: currentEffectiveCursorLocation())
                postMouseButton(type: .leftMouseDown, button: .left, clickState: cs)
                physicalLeftDown = true
            }
        } else if !frame.btn1 && prevBtn1 {
            clearPendingCursor()
            if physicalLeftDown {
                postMouseButton(type: .leftMouseUp, button: .left, clickState: clickStreak)
                physicalLeftDown = false
            }
            if physicalRightDown {
                postMouseButton(type: .rightMouseUp, button: .right, clickState: 1)
                physicalRightDown = false
            }
            postReleaseFreezeUntil = now + c.clickFreezeSec
            singleTouchAnchorMM = frame.fingers.first.map { ($0.mmX, $0.mmY) }
            singleFilter.reset(to: singleTouchAnchorMM)
            prevFilteredSingleMM = singleTouchAnchorMM
            dragFilter.reset()
            dragFilterFingerID = nil
            prevFilteredDragMM = nil
        }

        if frame.btn2 && !prevBtn2 {
            cancelPendingTwoTap()
            applyPreClickSquishRollback(now: now)
            sessionHadPhysicalClick = true
            postClickTravelMM = 0
            clickFreezeUntil = now + c.clickFreezeSec
            postMouseButton(type: .rightMouseDown, button: .right, clickState: 1)
            physicalRightDown = true
        } else if !frame.btn2 && prevBtn2 {
            clearPendingCursor()
            if physicalRightDown {
                postMouseButton(type: .rightMouseUp, button: .right, clickState: 1)
                physicalRightDown = false
            }
            postReleaseFreezeUntil = now + c.clickFreezeSec
            singleTouchAnchorMM = frame.fingers.first.map { ($0.mmX, $0.mmY) }
            singleFilter.reset(to: singleTouchAnchorMM)
            prevFilteredSingleMM = singleTouchAnchorMM
            dragFilter.reset()
            dragFilterFingerID = nil
            prevFilteredDragMM = nil
        }

        prevBtn1 = frame.btn1
        prevBtn2 = frame.btn2
    }

    private func releaseHeldButtons() {
        if physicalLeftDown {
            postMouseButton(type: .leftMouseUp, button: .left, clickState: 1)
            physicalLeftDown = false
        }
        if physicalRightDown {
            postMouseButton(type: .rightMouseUp, button: .right, clickState: 1)
            physicalRightDown = false
        }
    }

    private func scheduleThreeFingerDragRelease() {
        guard threeFingerDragging else { return }
        threeFingerDragReleasing = true
        cancelThreeFingerDragReleaseTimer()
        let t = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.endThreeFingerDragImmediately()
        }
        RunLoop.current.add(t, forMode: .common)
        threeFingerDragReleaseTimer = t
    }

    private func cancelThreeFingerDragReleaseTimer() {
        threeFingerDragReleaseTimer?.invalidate()
        threeFingerDragReleaseTimer = nil
    }

    private func endThreeFingerDragImmediately() {
        cancelThreeFingerDragReleaseTimer()
        threeFingerDragReleasing = false
        guard threeFingerDragging else { return }
        clearPendingCursor()
        threeFingerDragging = false
        dragFilter.reset()
        dragFilterFingerID = nil
        prevFilteredDragMM = nil
        postMouseButton(type: .leftMouseUp, button: .left, clickState: 1)
    }

    private func nextClickState(now: TimeInterval, pos: CGPoint) -> Int64 {
        stateLock.lock()
        let interval = _doubleClickInterval
        stateLock.unlock()
        if (now - lastClickTime) <= interval && hypot(pos.x - lastClickPos.x, pos.y - lastClickPos.y) <= 8.0 {
            clickStreak = min(3, clickStreak + 1)
        } else {
            clickStreak = 1
        }
        lastClickTime = now
        lastClickPos = pos
        return clickStreak
    }

    private func performTapClick(button: CGMouseButton, now: TimeInterval, at explicitPos: CGPoint? = nil) {
        let pos = explicitPos ?? currentEffectiveCursorLocation()
        switch button {
        case .left:
            let cs = nextClickState(now: now, pos: pos)
            postMouseButton(type: .leftMouseDown, button: .left, clickState: cs, at: pos)
            usleep(8_000)
            postMouseButton(type: .leftMouseUp, button: .left, clickState: cs, at: pos)
        case .right:
            postMouseButton(type: .rightMouseDown, button: .right, clickState: 1, at: pos)
            usleep(8_000)
            postMouseButton(type: .rightMouseUp, button: .right, clickState: 1, at: pos)
        default:
            break
        }
    }

    private func handleTwoFingerTap(now: TimeInterval, cfg c: BTTrackpadConfig) {
        stateLock.lock()
        let dbl = _doubleClickInterval
        stateLock.unlock()

        if c.smartZoom && (now - lastTwoTapTime) < min(0.36, dbl) {
            cancelPendingTwoTap()
            lastTwoTapTime = 0
            postSmartZoom()
            return
        }

        let lockedPos = currentEffectiveCursorLocation()
        if c.smartZoom && c.tapToClick {
            lastTwoTapTime = now
            pendingTwoTapPos = lockedPos
            cancelPendingTwoTap()
            let t = Timer(timeInterval: 0.18, repeats: false) { [weak self] _ in
                guard let self else { return }
                let pos = self.pendingTwoTapPos
                self.pendingTwoTapTimer = nil
                self.lastTwoTapTime = 0
                self.performTapClick(button: .right, now: CACurrentMediaTime(), at: pos)
            }
            RunLoop.current.add(t, forMode: .common)
            pendingTwoTapTimer = t
        } else if c.tapToClick {
            performTapClick(button: .right, now: now, at: lockedPos)
        } else if c.smartZoom {
            lastTwoTapTime = now
        }
    }

    /// Fires a queued two-finger right-click immediately at its locked position if the user starts moving away.
    private func flushPendingTwoTapImmediately() {
        guard pendingTwoTapTimer != nil else { return }
        let pos = pendingTwoTapPos
        cancelPendingTwoTap()
        lastTwoTapTime = 0
        performTapClick(button: .right, now: CACurrentMediaTime(), at: pos)
    }

    private func cancelPendingTwoTap() {
        pendingTwoTapTimer?.invalidate()
        pendingTwoTapTimer = nil
    }

    private func postMouseButton(type: CGEventType, button: CGMouseButton, clickState: Int64, at explicitPos: CGPoint? = nil) {
        let pos = explicitPos ?? currentEffectiveCursorLocation()
        if let ev = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: pos, mouseButton: button) {
            ev.flags = currentModifierFlags()
            ev.setIntegerValueField(.mouseEventClickState, value: clickState)
            ev.post(tap: .cghidEventTap)
        }
    }

    // MARK: - 120Hz Apple Scroll Momentum

    private func computeScrollReleaseVelocity(now: TimeInterval) -> (x: Double, y: Double)? {
        guard scrollSamples.count >= 3, let last = scrollSamples.last, (now - last.t) < 0.06 else { return nil }
        let trimmed = scrollSamples.dropLast()
        guard let first = trimmed.first, let end = trimmed.last else { return nil }
        let span = end.t - first.t
        guard span > 0.008 else { return nil }
        let counted = trimmed.dropFirst()
        let sumX = counted.reduce(0.0) { $0 + $1.dx }
        let sumY = counted.reduce(0.0) { $0 + $1.dy }
        return (sumX / span, sumY / span)
    }

    private func endScrollIfActive(withMomentum: Bool) {
        guard twoFingerMode == .scrolling else { return }
        flushPendingScrollBeforeEnd()
        scrollPhaseActive = false
        twoFingerMode = .none
        postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 4, momentumPhase: 0, natural: momentumNaturalScroll)

        let now = CACurrentMediaTime()
        defer { scrollSamples.removeAll() }

        guard withMomentum, momentumRate > 0, let v0 = computeScrollReleaseVelocity(now: now) else { return }
        let speed = hypot(v0.x, v0.y)
        guard speed > 150.0 else { return }
        let cap = min(1.0, 5600.0 / max(speed, 1.0))

        momentumVel = (v0.x * cap, v0.y * cap)
        momentumLastTick = now
        momentumFirstTick = true
        momentumActive = true
        scrollFracX = 0
        scrollFracY = 0

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            self?.momentumTick()
        }
        RunLoop.current.add(timer, forMode: .common)
        momentumTimer = timer
    }

    private func momentumTick() {
        guard momentumActive else { return }
        let now = CACurrentMediaTime()
        let dt = min(0.03, max(0.002, now - momentumLastTick))
        momentumLastTick = now

        let decay = pow(momentumRate, dt * 1000.0)
        momentumVel = (momentumVel.x * decay, momentumVel.y * decay)
        if hypot(momentumVel.x, momentumVel.y) < 16.0 {
            cancelMomentum(sendEndEvent: true)
            return
        }

        let rawX = momentumVel.x * dt + scrollFracX
        let rawY = momentumVel.y * dt + scrollFracY
        let pxX = rawX.rounded(.towardZero)
        let pxY = rawY.rounded(.towardZero)
        scrollFracX = rawX - pxX
        scrollFracY = rawY - pxY

        let mPhase: Int64 = momentumFirstTick ? 1 : 2
        momentumFirstTick = false
        if mPhase == 2 && pxX == 0 && pxY == 0 { return }
        postPixelScroll(pxX: Int32(pxX), pxY: Int32(pxY), scrollPhase: 0, momentumPhase: mPhase, natural: momentumNaturalScroll)
    }

    private func cancelMomentum(sendEndEvent: Bool) {
        let wasActive = momentumActive
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumActive = false
        momentumVel = (0, 0)
        scrollFracX = 0
        scrollFracY = 0
        if sendEndEvent && wasActive {
            postPixelScroll(pxX: 0, pxY: 0, scrollPhase: 0, momentumPhase: 3, natural: momentumNaturalScroll)
        }
    }

    private func postPixelScroll(pxX: Int32, pxY: Int32, scrollPhase: Int64, momentumPhase: Int64, natural: Bool) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: pxY,
            wheel2: pxX,
            wheel3: 0
        ) else { return }
        ev.flags = currentModifierFlags()
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(CGEventField(rawValue: 137)!, value: natural ? 1 : 0)
        if scrollPhase != 0 { ev.setIntegerValueField(CGEventField(rawValue: 99)!, value: scrollPhase) }
        if momentumPhase != 0 { ev.setIntegerValueField(CGEventField(rawValue: 123)!, value: momentumPhase) }
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Pinch-to-Zoom (Native Magnify + MacTouch zoomKeyApps compatibility)

    private func windowOwnerAt(_ p: CGPoint) -> String {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return ""
        }
        stateLock.lock()
        let boundsList = _displayBounds
        stateLock.unlock()
        for w in list {
            guard let bd = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: bd as! CFDictionary) else { continue }
            if (w[kCGWindowAlpha as String] as? Double ?? 1) == 0 { continue }
            if boundsList.contains(where: { r.contains($0) }) { continue }
            if r.contains(p) {
                return w[kCGWindowOwnerName as String] as? String ?? ""
            }
        }
        return ""
    }

    private func beginPinch(initialSpanDeltaMM: Double, cfg c: BTTrackpadConfig) {
        stateLock.lock()
        let zMode = _zoomMode
        let zApps = _zoomKeyApps
        stateLock.unlock()

        let owner = windowOwnerAt(currentEffectiveCursorLocation())
        pinchUsesKeys = (zMode == "keys") || zApps.contains(owner)
        pinchKeyAcc = 0
        twoFingerMode = .pinching

        if !pinchUsesKeys {
            postMagnify(delta: initialSpanDeltaMM / c.pinchDivisor, phase: 1)
        }
    }

    private func updatePinch(dSpanMM: Double, prevSpanMM: Double, curSpanMM: Double, cfg c: BTTrackpadConfig) {
        if pinchUsesKeys {
            stateLock.lock()
            let zScale = _zoomScale
            stateLock.unlock()
            pinchKeyAcc += log(curSpanMM / prevSpanMM) * zScale
            while pinchKeyAcc > zoomKeyStep {
                postKeyCombo(code: 24, flags: .maskCommand)
                pinchKeyAcc -= zoomKeyStep
            }
            while pinchKeyAcc < -zoomKeyStep {
                postKeyCombo(code: 27, flags: .maskCommand)
                pinchKeyAcc += zoomKeyStep
            }
        } else {
            postMagnify(delta: dSpanMM / c.pinchDivisor, phase: 2)
        }
    }

    private func endPinchIfActive() {
        guard twoFingerMode == .pinching else { return }
        twoFingerMode = .none
        if !pinchUsesKeys { postMagnify(delta: 0.0, phase: 4) }
        pinchUsesKeys = false
        pinchKeyAcc = 0
    }

    private func postMagnify(delta: Double, phase: Int64) {
        guard let ev = CGEvent(source: eventSource) else { return }
        ev.type = CGEventType(rawValue: 29)!
        ev.location = currentEffectiveCursorLocation()
        ev.flags = currentModifierFlags()
        ev.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)
        ev.setDoubleValueField(CGEventField(rawValue: 113)!, value: delta)
        ev.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Native Rotate & Smart Zoom

    private func endRotateIfActive() {
        guard twoFingerMode == .rotating else { return }
        twoFingerMode = .none
        postRotate(deg: 0.0, phase: 4)
    }

    private func postRotate(deg: Double, phase: Int64) {
        guard let ev = CGEvent(source: eventSource) else { return }
        ev.type = CGEventType(rawValue: 29)!
        ev.location = currentEffectiveCursorLocation()
        ev.flags = currentModifierFlags()
        ev.setIntegerValueField(CGEventField(rawValue: 110)!, value: 5)
        ev.setDoubleValueField(CGEventField(rawValue: 114)!, value: deg)
        ev.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
        ev.post(tap: .cghidEventTap)
    }

    private func postSmartZoom() {
        let p = currentEffectiveCursorLocation()
        for ph: Int64 in [1, 4] {
            guard let ev = CGEvent(source: eventSource) else { continue }
            ev.type = CGEventType(rawValue: 29)!
            ev.location = p
            ev.setIntegerValueField(CGEventField(rawValue: 110)!, value: 22)
            ev.setIntegerValueField(CGEventField(rawValue: 132)!, value: ph)
            ev.post(tap: .cghidEventTap)
        }
    }

    // MARK: - 3-Finger / 4-Finger Native macOS Gestures

    private func triggerSwipeGesture(dx: Double, dy: Double, naturalScroll: Bool) {
        if abs(dy) >= abs(dx) {
            if dy < 0 {
                if !dockNotification("com.apple.expose.awake") {
                    postKeyCombo(code: 126, flags: [.maskControl, .maskSecondaryFn])
                }
            } else {
                if !dockNotification("com.apple.expose.front.awake") {
                    postKeyCombo(code: 125, flags: [.maskControl, .maskSecondaryFn])
                }
            }
        } else {
            let goRightSpace = naturalScroll ? (dx < 0) : (dx > 0)
            postKeyCombo(code: goRightSpace ? 124 : 123, flags: [.maskControl, .maskSecondaryFn])
        }
    }

    private func triggerShowDesktop() {
        _ = dockNotification("com.apple.showdesktop.awake")
    }

    private func triggerLaunchpad() {
        if !dockNotification("com.apple.launchpad.toggle") {
            DispatchQueue.main.async { toggleLaunchpad() }
        }
    }

    private func postLookUp() {
        postKeyCombo(code: 2, flags: [.maskControl, .maskCommand])
    }

    private func postKeyCombo(code: CGKeyCode, flags: CGEventFlags) {
        func send(_ c: CGKeyCode, _ down: Bool, _ f: CGEventFlags) {
            guard let e = CGEvent(keyboardEventSource: eventSource, virtualKey: c, keyDown: down) else { return }
            if c == 59 || c == 55 { e.type = .flagsChanged }
            e.flags = f
            e.post(tap: .cghidEventTap)
        }
        let mods: [(CGKeyCode, CGEventFlags)] = [(59, .maskControl), (55, .maskCommand)].filter { flags.contains($0.1) }
        var held: CGEventFlags = []
        for (m, f) in mods { held.insert(f); send(m, true, held) }
        send(code, true, flags)
        send(code, false, flags)
        for (m, f) in mods.reversed() { held.remove(f); send(m, false, held) }
    }
}

let btTrackpad = BluetoothTrackpadEngine()
