import AppKit
import IOKit.hid

// MARK: menu bar app

/// Redraws the menu bar icon and tooltip after the touchscreens or permissions changed.
func refreshStatusIcon() { (NSApp.delegate as? AppDelegate)?.updateIcon() }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    var statusMenu: NSMenu!
    var lastApp: NSRunningApplication?   // the app in front before the menu opened
    var axTimer: Timer?
    var appNapActivity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ n: Notification) {
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Active HID touchscreen and Bluetooth trackpad driver"
        )
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusMenu = menu
        if let btn = item.button {
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        startHID()
        // Put the keyboard back after display changes settle, after wake and unlock (which re-centre it),
        // and at launch. Later passes catch late moves.
        CGDisplayRegisterReconfigurationCallback({ _, _, _ in
            scheduleRestore([3, 8], "display change")
            DispatchQueue.main.async { btTrackpad.syncEnvironmentFromMain() }
        }, nil)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            screenLocked = true; endGesture(); btTrackpad.cancelActiveState(); log("screen locked")
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            screenLocked = false; btTrackpad.syncEnvironmentFromMain(); btTrackpad.checkDeviceHealth(); log("screen unlocked"); scheduleRestore([1, 3, 8], "unlock")
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            endGesture(); btTrackpad.cancelActiveState()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            btTrackpad.syncEnvironmentFromMain(); btTrackpad.checkDeviceHealth(); scheduleRestore([3, 8], "wake")
        }
        scheduleRestore([2], "launch")
        // Panels move when dragged (remembered right after each drag); this catches anything else.
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in rememberKeyboard() }.tolerance = 5
        updateIcon()
    }

    @objc func statusItemClicked(_ sender: NSStatusBarButton) {
        let ev = NSApp.currentEvent
        let isQuickToggle = ev?.type == .rightMouseDown || (ev?.modifierFlags.contains(.option) ?? false)
        if isQuickToggle {
            btTrackpad.updateConfig { $0.enabled.toggle() }
            log("bt trackpad: quick toggled enabled=\(btTrackpad.config.enabled)")
            updateIcon()
            return
        }
        item.menu = statusMenu
        item.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        item.menu = nil
    }

    func startHID() {
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { _, _, _, dev in
            attached(dev)
            refreshStatusIcon()
        }, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { _, _, _, dev in
            detached(dev)
            DispatchQueue.main.async { refreshStatusIcon() }
        }, nil)
        IOHIDManagerRegisterInputValueCallback(mgr, valueCB, nil)
        watchRawDigitizers()
        // A touchscreen's display can arrive after the touchscreen, and the notice can be missed.
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            if !flags.contains(.beginConfigurationFlag) { DispatchQueue.main.async { refreshDisplays() } }
        }, nil)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            let before = devices.values.map { $0.display }
            refreshDisplays()
            btTrackpad.syncEnvironmentFromMain()
            btTrackpad.checkDeviceHealth()
            if devices.values.map({ $0.display }) != before { self?.updateIcon() }
            keyboardFollowTouchscreens()
        }.tolerance = 1
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        log("start \(Bundle.main.bundleIdentifier ?? "unbundled") probe=\(probe) settings: \(cfg)")
        // Check TCC Input Monitoring explicitly BEFORE trusting IOHIDManagerOpen:
        // On a fresh Mac with no USB touchscreen attached, IOHIDManagerOpen on the touchscreen manager
        // can return kIOReturnSuccess even without Input Monitoring, which would skip registration
        // and silently break SMARTDEVIL (which includes a protected keyboard HID collection).
        let imAccess = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let cgListen = CGPreflightListenEventAccess()
        let imGranted = (imAccess == kIOHIDAccessTypeGranted) || cgListen
        guard imGranted else {
            log("Input Monitoring missing (iohid=\(imAccess.rawValue) cg=\(cgListen)); enable MacTouch in System Settings > Privacy & Security > Input Monitoring")
            if !args.contains("--no-im-prompt") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self.requestInputMonitoringRegistration()
                    // Also register Accessibility right away on a fresh Mac so the user can toggle both in one visit.
                    if !probe && !AXIsProcessTrusted() {
                        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
                    }
                }
            }
            Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { _ in restartProcess(noIMPrompt: true) }
            return
        }
        let opened = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if opened != kIOReturnSuccess {
            log("HID manager open returned \(hex(UInt32(bitPattern: opened))) with Input Monitoring granted; carrying on")
        }
        hidOpen = true
        log("Input Monitoring granted; HID manager open")
        btTrackpad.onStatusChanged = { [weak self] in self?.updateIcon() }
        btTrackpad.start()
        // Accessibility applies to the running process.
        if !probe && !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) {
            log("Accessibility missing; enable MacTouch in System Settings > Privacy & Security > Accessibility")
            axTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate(); log("Accessibility granted"); startEventTap(); btTrackpad.syncEnvironmentFromMain(); self?.updateIcon()
            }
        } else if !probe {
            startEventTap()
            btTrackpad.syncEnvironmentFromMain()
        }
        log("ready; touchscreens: " + (touchDevices().map { "\($0.label) (\($0.role.label))" }.joined(separator: ", ")).ifEmpty("none")
            + "; bt trackpad: " + (btTrackpad.isConnected ? BluetoothTrackpadEngine.productName : "waiting"))
    }

    // Concise one-line status per device (Bluetooth trackpad + touchscreens).
    var statusLines: [String] {
        if !hidOpen { return ["正在等待“输入监控”权限（点击前往系统设置开启…）"] }
        if !probe && !AXIsProcessTrusted() { return ["正在等待“辅助功能”权限（点击前往系统设置开启…）"] }
        var lines: [String] = []
        if btTrackpad.isConnected {
            if !btTrackpad.config.enabled {
                lines.append("⏸ 蓝牙触控板：\(BluetoothTrackpadEngine.productName)（已暂停）")
            } else if probe {
                lines.append("● 蓝牙触控板：\(BluetoothTrackpadEngine.productName)（探测模式）")
            } else {
                lines.append("● 蓝牙触控板：\(BluetoothTrackpadEngine.productName)（已就绪）")
            }
        } else {
            lines.append("○ 蓝牙触控板：未连接")
        }
        if touchDevices().isEmpty {
            lines.append("○ 外接触摸屏：未连接")
        } else if cfg.paused {
            lines.append("⏸ 外接触摸屏：已暂停")
        } else if probe {
            lines.append("● 外接触摸屏：探测模式")
        } else {
            lines += touchDevices().map { t in
                if let d = t.display {
                    let hint = t.couldBeMultiTouch ? "（单点模式，重插电源可恢复多点）" : ""
                    return "● 触摸屏：\(t.name) → \(displayName(d))" + hint
                }
                if pairing.device === t { return "○ 触摸屏：\(t.name)（请点击橙色靶心配对）" }
                return t.role == .singleTouch ? "○ 触摸屏：\(t.name)（尚未配对显示器）"
                                              : "● 触摸屏：\(t.name) → 主屏幕"
            }
        }
        return lines
    }
    var status: String { statusLines.joined(separator: "；") }

    // The screen the top-level screen settings act on: the one touched last, else the only one connected.
    var menuProfile: String? {
        if let t = activeDevice, touchDevices().contains(where: { $0 === t }) { return t.profile }
        return touchDevices().first?.profile ?? (screens.count == 1 ? screens.keys.first : nil)
    }

    func updateIcon() {
        let ok = statusLines.contains { $0.hasPrefix("● ") }
        let img = NSImage(systemSymbolName: ok ? "hand.point.up.left" : "hand.raised.slash", accessibilityDescription: "MacTouch")
        img?.isTemplate = true
        item?.button?.image = img
        item?.button?.toolTip = "MacTouch：" + status + "（⌥+点击或右键图标可快速开关蓝牙触控板）"
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) {
        let front = NSWorkspace.shared.frontmostApplication
        lastApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        updateIcon()

        // 1. Device status header
        if !hidOpen {
            add(menu, "⚠️ 正在等待“输入监控”权限（点击申请并打开设置…）", #selector(openInputMonitoringSettings(_:)))
            add(menu, "提示：如列表未出现，点左下角“+”添加 MacTouch.app", nil)
        } else if !probe && !AXIsProcessTrusted() {
            add(menu, "⚠️ 正在等待“辅助功能”权限（点击打开系统设置…）", #selector(openAccessibilitySettings(_:)))
        } else {
            for line in statusLines { add(menu, line, nil) }
        }

        // 2. Bluetooth Trackpad section
        menu.addItem(.separator())
        add(menu, "启用蓝牙触控板", #selector(toggleBT(_:)), on: btTrackpad.config.enabled, obj: "enabled")
        bluetoothTrackpadItems(menu)

        // 3. External Touchscreen section (compact when unplugged, quick actions surface when connected)
        menu.addItem(.separator())
        let hasTouch = hidOpen && !touchDevices().isEmpty
        if hasTouch {
            add(menu, "启用外接触摸屏", #selector(toggle(_:)), on: !cfg.paused, obj: "paused")
            touchToolsMenu(menu)
        }
        touchscreenSettingsMenu(menu, hasTouch: hasTouch)

        // 4. Shared app rule (applies to both trackpad & touchscreen pinch-zoom)
        appList(menu, "使用快捷键缩放的应用", "zoomKeyApps", cfg.zoomKeyApps, "在这些应用中，双指捏合发送 ⌘+ / ⌘− 缩放：")

        // 5. System & exit footer
        menu.addItem(.separator())
        startAtLoginItem(menu)
        moreItems(menu)
        add(menu, "退出 MacTouch", #selector(quit(_:)), key: "q")
    }

    func touchToolsMenu(_ menu: NSMenu) {
        let sub = NSMenu(); sub.autoenablesItems = false
        add(sub, sketch.active && !sketch.overlay ? "关闭全屏白板" : "全屏白板…", #selector(toggleBoard(_:)))
        add(sub, sketch.active && sketch.overlay ? "停止屏幕批注" : "屏幕画笔批注…", #selector(toggleOverlay(_:)))
        add(sub, piano.active ? "关闭触控乐器" : "触控乐器…", #selector(togglePiano(_:)))
        menu.addItem(withTitle: "触控工具（白板 / 批注 / 乐器）", action: nil, keyEquivalent: "").submenu = sub
    }

    func touchscreenSettingsMenu(_ menu: NSMenu, hasTouch: Bool) {
        let mp = menuProfile, p = mp.flatMap { screens[$0] } ?? [:]
        let suffix = touchDevices().count > 1 ? "（\(mp.map(profileName) ?? "?")）" : ""
        let multi = touchDevices().contains { $0.role == .multiTouch && $0.mode != .single } || touchDevices().isEmpty
        let curHiDPI = p["hidpi"] as? String ?? cfg.hidpi

        let sub = NSMenu(); sub.autoenablesItems = false
        if !hasTouch {
            add(sub, "启用外接触摸屏", #selector(toggle(_:)), on: !cfg.paused, obj: "paused")
            sub.addItem(.separator())
        }
        touchscreens(sub)
        calibrationSubmenu(sub, mp, suffix)
        choices(sub, "Retina 高清缩放 (HiDPI)" + suffix, "hidpi", curHiDPI, hiDPIPresets.map { ($0.label, $0.key) }, profile: mp)
        sub.addItem(.separator())
        touchscreenGesturesMenu(sub, mp, p, suffix, multi: multi)
        keyboardItems(sub)
        sub.addItem(.separator())
        add(sub, "触控后归位鼠标指针", #selector(toggle(_:)), on: cfg.returnPointer, obj: ["returnPointer"])
        add(sub, "窗口边缘触控缩放", #selector(toggleEdge(_:)), on: cfg.edge > 0)
        ringColors(sub)
        appList(sub, "单指直接拖拽的应用", "dragApps", cfg.dragApps, "在这些应用中，单指移动始终执行拖拽而非滚屏：")

        menu.addItem(withTitle: "外接触摸屏设置", action: nil, keyEquivalent: "").submenu = sub
    }

    func calibrationSubmenu(_ menu: NSMenu, _ id: String?, _ suffix: String) {
        let sub = NSMenu(); sub.autoenablesItems = false
        calibrationItems(sub, id, suffix)
        menu.addItem(withTitle: "触控校准" + suffix, action: nil, keyEquivalent: "").submenu = sub
    }

    func moreItems(_ menu: NSMenu) {
        let sub = NSMenu(); sub.autoenablesItems = false
        add(sub, "查看运行日志", #selector(openLog(_:)))
        add(sub, "GitHub 项目主页", #selector(openRepo(_:)))
        menu.addItem(withTitle: "日志与关于", action: nil, keyEquivalent: "").submenu = sub
    }

    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ action: Selector?, on: Bool = false, obj: Any? = nil,
             enabled: Bool = true, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        i.state = on ? .on : .off
        i.representedObject = obj
        i.isEnabled = enabled && action != nil
        menu.addItem(i)
        return i
    }

    @discardableResult
    func choices<T: Equatable>(_ menu: NSMenu, _ title: String, _ key: String, _ current: T, _ opts: [(String, T)],
                               profile: String? = nil) -> NSMenuItem {
        let sub = NSMenu(); sub.autoenablesItems = false
        for (label, v) in opts { add(sub, label, #selector(choose(_:)), on: v == current, obj: [key, v, profile as Any] as [Any]) }
        let i = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        i.submenu = sub
        return i
    }

    func calibrationItems(_ menu: NSMenu, _ id: String?, _ suffix: String) {
        let connected = touchDevices().contains { $0.profile == id && ($0.role == .multiTouch || $0.driven && $0.display != nil) }
        let cal = calibration(id)
        add(menu, "开始触控校准…" + suffix, #selector(calibrate(_:)), obj: id as Any, enabled: hidOpen && connected)
        add(menu, "撤销上次校准", #selector(undoCalibration(_:)), obj: id as Any, enabled: previousCal(id).map { $0 != cal } ?? false)
        add(menu, "重置校准数据", #selector(resetCalibration(_:)), obj: id as Any, enabled: cal != identityCal)
    }

    // One submenu per touchscreen MacTouch knows, connected or not.
    func touchscreens(_ menu: NSMenu) {
        let sub = NSMenu(); sub.autoenablesItems = false
        for (id, p) in screens.sorted(by: { profileName($0.key) < profileName($1.key) }) {
            let dev = touchDevices().first { $0.profile == id } ?? devices.values.first { $0.profile == id }
            let mode = profileMode(id), spec = p["display"] as? String ?? ""
            let place = dev?.display.map(displayName) ?? (spec.isEmpty ? "尚未配对显示器" : "显示器未连接")
            let what = dev == nil ? "未连接" : mode == .ignore ? "已忽略（非触摸屏）" : dev!.role.label
            let s = NSMenu(); s.autoenablesItems = false
            add(s, what + " · " + place, nil)
            s.addItem(.separator())
            add(s, "配对显示器…", #selector(pairScreen(_:)), obj: id, enabled: dev != nil && mode != .ignore && hidOpen)
            calibrationItems(s, id, "")
            choices(s, "Retina 高清缩放 (HiDPI)", "hidpi", p["hidpi"] as? String ?? "off", hiDPIPresets.map { ($0.label, $0.key) }, profile: id)
            add(s, "单指滑动滚屏", #selector(toggle(_:)), on: p["oneFingerScroll"] as? Bool ?? cfg.oneFingerScroll, obj: ["oneFingerScroll", id])
            var modes: [(String, String)] = [("自动识别" + (dev.map { "（\($0.kind.label)）" } ?? ""), ScreenMode.auto.rawValue)]
            if dev?.kind != .singleTouch { modes.append(("多点触控模式", ScreenMode.multi.rawValue)) }
            modes += [("单点鼠标模式", ScreenMode.single.rawValue), ("忽略此设备（非触摸屏）", ScreenMode.ignore.rawValue)]
            choices(s, "驱动模式", "mode", mode.rawValue, modes, profile: id)
            s.addItem(.separator())
            add(s, "移除此触摸屏记录", #selector(forgetScreen(_:)), obj: id)
            let title = (p["name"] as? String ?? id) + (dev == nil ? "（未连接）" : "")
            sub.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = s
        }
        if screens.isEmpty { add(sub, "（暂无设备：请连接触摸屏）", nil) }
        menu.addItem(withTitle: "设备与显示器配对管理", action: nil, keyEquivalent: "").submenu = sub
    }

    func touchscreenGesturesMenu(_ menu: NSMenu, _ mp: String?, _ p: [String: Any], _ suffix: String, multi: Bool) {
        let sub = NSMenu(); sub.autoenablesItems = false
        add(sub, "单指滑动滚屏（自然方向）" + suffix, #selector(toggle(_:)), on: p["oneFingerScroll"] as? Bool ?? cfg.oneFingerScroll,
            obj: ["oneFingerScroll", mp as Any])
        add(sub, "双指轻点辅助点按（右键）", #selector(toggle(_:)), on: cfg.twoFingerTap, obj: ["twoFingerTap"], enabled: multi)
        add(sub, "三指轻点查询与数据检测器 (⌃⌘D)", #selector(toggle(_:)), on: cfg.threeFingerTap, obj: ["threeFingerTap"], enabled: multi)
        add(sub, "三指拖移窗口与选区（开启后切桌面用四指）", #selector(toggle(_:)), on: cfg.threeFingerDrag, obj: ["threeFingerDrag"], enabled: multi)
        choices(sub, "单指长按触发右键时间" + suffix, "hold", p["hold"] as? Double ?? cfg.hold,
                [0.4, 0.5, 0.6, 0.8, 1.0].map { (String(format: "%.1f 秒", $0), $0) }, profile: mp)

        sub.addItem(.separator())
        add(sub, "反转滚动方向（传统滚轮方向）", #selector(toggle(_:)), on: cfg.invertScroll, obj: ["invertScroll"])
        choices(sub, "双指捏合放大或缩小", "zoom", cfg.zoom, [("触控板原生无级缩放", "gesture"), ("快捷键 ⌘+ / ⌘−", "keys"), ("关闭", "off")]).isEnabled = multi
        add(sub, "双指轻点两下智能缩放 (Smart Zoom)", #selector(toggle(_:)), on: cfg.smartZoom, obj: ["smartZoom"], enabled: multi)
        add(sub, "双指旋转手势 (Rotate)", #selector(toggle(_:)), on: cfg.rotateGesture, obj: ["rotateGesture"], enabled: multi)
        choices(sub, "滚动速度", "scrollScale", cfg.scrollScale, [0.5, 0.75, 1.0, 1.5, 2.0].map { ("\($0)×", $0) })
        choices(sub, "滚动惯性", "momentum", cfg.momentum, [("默认顺滑 (iOS/触控板级)", 0.998), ("较短收停", 0.995), ("关闭惯性", 0.0)])

        sub.addItem(.separator())
        choices(sub, "调度中心 / App Exposé / 切换桌面空间", "swipes", cfg.swipes,
                [("三指或四指滑动", "3"), ("仅四指滑动", "4"), ("关闭", "off")]).isEnabled = multi
        add(sub, "四指/五指张开显示桌面 · 捏合打开启动台", #selector(toggle(_:)), on: cfg.fourFingerPinch, obj: ["fourFingerPinch"], enabled: multi)
        add(sub, "双指从屏幕右边缘向左轻扫打开通知中心", #selector(toggle(_:)), on: cfg.rightEdgeNC, obj: ["rightEdgeNC"], enabled: multi)

        menu.addItem(withTitle: "触摸屏手势设置", action: nil, keyEquivalent: "").submenu = sub
    }

    func bluetoothTrackpadItems(_ menu: NSMenu) {
        let c = btTrackpad.config
        let sub = NSMenu(); sub.autoenablesItems = false

        add(sub, "轻点来点按（单指左键 / 双指右键）", #selector(toggleBT(_:)), on: c.tapToClick, obj: "tapToClick")
        add(sub, "右下角物理按压触发右键", #selector(toggleBT(_:)), on: c.cornerRightClick, obj: "cornerRightClick")
        add(sub, "自然滚动方向", #selector(toggleBT(_:)), on: c.naturalScroll, obj: "naturalScroll")
        add(sub, "打字防误触", #selector(toggleBT(_:)), on: c.palmRejection, obj: "palmRejection")

        sub.addItem(.separator())
        let gestures = NSMenu(); gestures.autoenablesItems = false
        add(gestures, "双指捏合缩放", #selector(toggleBT(_:)), on: c.pinchToZoom, obj: "pinchToZoom")
        add(gestures, "双指轻点两下智能缩放 (Smart Zoom)", #selector(toggleBT(_:)), on: c.smartZoom, obj: "smartZoom")
        add(gestures, "双指旋转手势 (Rotate)", #selector(toggleBT(_:)), on: c.rotateGesture, obj: "rotateGesture")
        add(gestures, "右边缘双指轻扫打开通知中心", #selector(toggleBT(_:)), on: c.rightEdgeNC, obj: "rightEdgeNC")
        gestures.addItem(.separator())
        add(gestures, "三指轻点查询与数据检测器 (⌃⌘D)", #selector(toggleBT(_:)), on: c.threeFingerTap, obj: "threeFingerTap")
        add(gestures, "三指拖移窗口与选区（开启后切桌面用四指）", #selector(toggleBT(_:)), on: c.threeFingerDrag, obj: "threeFingerDrag")
        add(gestures, "三指/四指桌面与调度中心手势", #selector(toggleBT(_:)), on: c.multiFingerGestures, obj: "multiFingerGestures")
        sub.addItem(withTitle: "多指手势开关", action: nil, keyEquivalent: "").submenu = gestures

        btChoices(sub, "指针移动速度", "pointerSpeed", c.pointerSpeed,
                  [("较慢 (0.7×)", 0.7), ("标准 (1.0×)", 1.0), ("较快 (1.35×)", 1.35), ("极快 (1.75×)", 1.75)])
        btChoices(sub, "滚动速度", "scrollSpeed", c.scrollSpeed,
                  [("较慢 (0.7×)", 0.7), ("标准 (1.0×)", 1.0), ("较快 (1.45×)", 1.45)])
        btChoices(sub, "滚动惯性", "momentum", c.momentum,
                  [("苹果原生顺滑", 0.9978), ("较短收停", 0.9945), ("关闭惯性", 0.0)])

        sub.addItem(.separator())
        add(sub, "恢复苹果触控板默认设置", #selector(resetBTDefaults(_:)))
        add(sub, "硬件开关提示：按键盘 Fn + 空格", nil)

        menu.addItem(withTitle: "蓝牙触控板设置", action: nil, keyEquivalent: "").submenu = sub
    }

    func btChoices(_ menu: NSMenu, _ title: String, _ key: String, _ current: Double, _ opts: [(String, Double)]) {
        let sub = NSMenu(); sub.autoenablesItems = false
        for (label, v) in opts {
            add(sub, label, #selector(chooseBT(_:)), on: abs(current - v) < 0.002, obj: [key, v] as [Any])
        }
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
    }

    @objc func toggleBT(_ s: NSMenuItem) {
        guard let key = s.representedObject as? String else { return }
        btTrackpad.updateConfig { c in
            switch key {
            case "enabled": c.enabled.toggle()
            case "tapToClick": c.tapToClick.toggle()
            case "cornerRightClick": c.cornerRightClick.toggle()
            case "naturalScroll": c.naturalScroll.toggle()
            case "pinchToZoom": c.pinchToZoom.toggle()
            case "rotateGesture": c.rotateGesture.toggle()
            case "smartZoom": c.smartZoom.toggle()
            case "rightEdgeNC": c.rightEdgeNC.toggle()
            case "threeFingerTap": c.threeFingerTap.toggle()
            case "threeFingerDrag": c.threeFingerDrag.toggle()
            case "multiFingerGestures": c.multiFingerGestures.toggle()
            case "palmRejection": c.palmRejection.toggle()
            default: break
            }
        }
        log("bt trackpad: toggled \(key)")
    }

    @objc func chooseBT(_ s: NSMenuItem) {
        guard let kv = s.representedObject as? [Any], let key = kv[0] as? String, let val = kv[1] as? Double else { return }
        btTrackpad.updateConfig { c in
            switch key {
            case "pointerSpeed": c.pointerSpeed = val
            case "scrollSpeed": c.scrollSpeed = val
            case "momentum": c.momentum = val
            default: break
            }
        }
        log("bt trackpad: set \(key) = \(val)")
    }

    @objc func resetBTDefaults(_ s: NSMenuItem) {
        btTrackpad.resetToAppleDefaults()
        log("bt trackpad: reset to Apple defaults")
    }

    func keyboardItems(_ menu: NSMenu) {
        let sub = NSMenu(); sub.autoenablesItems = false
        add(sub, "显示屏幕键盘", #selector(toggleKeyboard(_:)), on: keyboardOn() == true, enabled: keyboardOn() != nil)
        sub.addItem(.separator())
        add(sub, "拔出触摸屏时自动隐藏键盘", #selector(toggle(_:)), on: cfg.keyboardFollowsTouch, obj: ["keyboardFollowsTouch"],
            enabled: keyboardOn() != nil)
        add(sub, "记住屏幕键盘位置", #selector(toggle(_:)), on: cfg.keepKeyboard, obj: ["keepKeyboard"])
        add(sub, "点击输入框自动弹出键盘", #selector(toggle(_:)), on: cfg.autoKeyboard, obj: ["autoKeyboard"])
        add(sub, "接入物理键盘时智能免弹", #selector(toggle(_:)), on: cfg.smartKeyboard, obj: ["smartKeyboard"])
        menu.addItem(withTitle: "屏幕虚拟键盘", action: nil, keyEquivalent: "").submenu = sub
    }

    func startAtLoginItem(_ menu: NSMenu) {
        if let other = startedByOther { add(menu, "开机自动启动（已由 \(other) 配置守护）", nil, on: true); return }
        let status = loginAgent.status
        add(menu, status == .requiresApproval ? "开机自动启动（需在“系统设置 ▸ 登录项”中允许）" : "开机自动启动",
            #selector(toggleStartAtLogin(_:)), on: status == .enabled || status == .requiresApproval)
    }

    func ringColors(_ menu: NSMenu) {
        let presets = [("仪表橙", "#FF6A00"), ("琥珀黄", "#FFB000"), ("纯白", "#FFFFFF"),
                       ("翠绿", "#34C759"), ("亮红", "#FF3B30"), ("跟随系统强调色", "accent")]
        let sub = NSMenu(); sub.autoenablesItems = false
        for (label, v) in presets {
            let i = add(sub, label, #selector(choose(_:)), on: v == cfg.ringColor, obj: ["ringColor", v] as [Any])
            i.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
                color(v).setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill(); return true
            }
        }
        if !presets.contains(where: { $0.1 == cfg.ringColor }) { add(sub, "自定义 \(cfg.ringColor)", nil, on: true) }
        menu.addItem(withTitle: "长按圆环颜色", action: nil, keyEquivalent: "").submenu = sub
    }

    func appList(_ menu: NSMenu, _ title: String, _ key: String, _ apps: [String], _ hint: String) {
        let sub = NSMenu(); sub.autoenablesItems = false
        add(sub, hint, nil)
        for a in apps { add(sub, a, #selector(removeApp(_:)), on: true, obj: [key, a]) }
        if apps.isEmpty { add(sub, "（无）", nil) }
        sub.addItem(.separator())
        if let app = lastApp {
            let name = ownerName(of: app)
            add(sub, "添加“\(name)”", #selector(addApp(_:)), obj: [key, name], enabled: !apps.contains(name))
        } else {
            add(sub, "添加方法：先切换到目标应用，再打开此菜单", nil)
        }
        sub.addItem(.separator())
        add(sub, "点击已勾选的应用即可移除", nil)
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
    }

    func value(_ key: String, _ profile: String?) -> Bool {
        if profileKeys.contains(key), let id = profile, let v = screens[id]?[key] as? Bool { return v }
        switch key {
        case "paused": return cfg.paused
        case "oneFingerScroll": return cfg.oneFingerScroll
        case "twoFingerTap": return cfg.twoFingerTap
        case "rotateGesture": return cfg.rotateGesture
        case "smartZoom": return cfg.smartZoom
        case "rightEdgeNC": return cfg.rightEdgeNC
        case "threeFingerTap": return cfg.threeFingerTap
        case "threeFingerDrag": return cfg.threeFingerDrag
        case "fourFingerPinch": return cfg.fourFingerPinch
        case "returnPointer": return cfg.returnPointer
        case "invertScroll": return cfg.invertScroll
        case "keepKeyboard": return cfg.keepKeyboard
        case "autoKeyboard": return cfg.autoKeyboard
        case "smartKeyboard": return cfg.smartKeyboard
        case "keyboardFollowsTouch": return cfg.keyboardFollowsTouch
        default: return false
        }
    }

    // representedObject: the key, or [key] / [key, profile]
    @objc func toggle(_ s: NSMenuItem) {
        let kv = s.representedObject as? [Any] ?? [s.representedObject as Any]
        guard let key = kv.first as? String else { return }
        let id = kv.count > 1 ? kv[1] as? String : nil
        if key == "paused" { endGesture() }
        if key == "keyboardFollowsTouch" { defaults.removeObject(forKey: keyboardOffForNoTouchscreen) }
        setSetting(key, !value(key, id), profile: id)
        if key == "paused" { updateSeizes() }   // paused screens go back to macOS
        updateIcon()
    }
    @objc func toggleKeyboard(_ s: NSMenuItem) {   // by hand: no longer MacTouch's to turn on or off
        defaults.removeObject(forKey: keyboardOffForNoTouchscreen); keyboardHandedBack = true
        setKeyboard(!(keyboardOn() ?? true), "from the menu")
    }
    @objc func toggleStartAtLogin(_ s: NSMenuItem) { setStartAtLogin(s.state != .on) }
    @objc func toggleEdge(_ s: NSMenuItem) { setSetting("edge", cfg.edge > 0 ? 0.0 : 12.0) }
    @objc func choose(_ s: NSMenuItem) {
        guard let kv = s.representedObject as? [Any], let key = kv[0] as? String else { return }
        let id = kv.count > 2 ? kv[2] as? String : nil
        if key == "mode", let id {   // a screen's mode lives only in its profile
            setProfile(id, "mode", kv[1]); log("set mode = \(kv[1]) for \(profileName(id))")
            if activeDevice?.profile == id { endGesture() }
            refreshDisplays(); updateIcon(); return
        }
        setSetting(key, kv[1], profile: id)
        if key == "hidpi" { hidpi.reconcile(explicitChange: true) }
        if key.hasPrefix("piano") { piano.settingsChanged() }
        if key == "zoom" || key == "zoomScale" { btTrackpad.syncEnvironmentFromMain() }
    }
    @objc func pairScreen(_ s: NSMenuItem) {
        guard let id = s.representedObject as? String, let t = devices.values.first(where: { $0.profile == id }) else { return }
        pairing.request(t)
    }
    @objc func forgetScreen(_ s: NSMenuItem) {
        guard let id = s.representedObject as? String else { return }
        var all = screens; all[id] = nil; screens = all
        log("forgot touchscreen profile \(id)")
        for t in allDevices() where t.profile == id {   // a connected one starts over as new
            if activeDevice === t { endGesture(); activeDevice = nil; activeProfile = nil; cfg = loadConfig() }
            if t.raw != nil { t.profile = nil; register(t); continue }
            for d in t.services { devices[ObjectIdentifier(d)] = nil }
            for d in t.services { attached(d) }
        }
        updateIcon()
    }
    @objc func togglePiano(_ s: NSMenuItem) {
        if piano.active { piano.close() } else { if sketch.active { sketch.close() }; piano.open() }
    }
    @objc func toggleBoard(_ s: NSMenuItem) { toggleSketch(overlay: false) }
    @objc func toggleOverlay(_ s: NSMenuItem) { toggleSketch(overlay: true) }
    func toggleSketch(overlay: Bool) {
        let same = sketch.active && sketch.overlay == overlay
        if sketch.active { sketch.close() }
        if same { return }
        if piano.active { piano.close() }
        sketch.open(overlay: overlay)
    }
    @objc func addApp(_ s: NSMenuItem) {
        guard let kv = s.representedObject as? [String] else { return }
        let list = kv[0] == "dragApps" ? cfg.dragApps : cfg.zoomKeyApps
        setSetting(kv[0], list + [kv[1]])
        if kv[0] == "zoomKeyApps" { btTrackpad.syncEnvironmentFromMain() }
    }
    @objc func removeApp(_ s: NSMenuItem) {
        guard let kv = s.representedObject as? [String] else { return }
        let list = kv[0] == "dragApps" ? cfg.dragApps : cfg.zoomKeyApps
        setSetting(kv[0], list.filter { $0 != kv[1] })
        if kv[0] == "zoomKeyApps" { btTrackpad.syncEnvironmentFromMain() }
    }
    @objc func calibrate(_ s: NSMenuItem) {   // on the screen whose profile the item belongs to
        if let id = s.representedObject as? String, let t = touchDevices().first(where: { $0.profile == id }) { activate(t) }
        calibrator.start()
    }
    @objc func resetCalibration(_ s: NSMenuItem) { setCalibration(identityCal, profile: s.representedObject as? String) }
    @objc func undoCalibration(_ s: NSMenuItem) {   // a second undo redoes
        let id = s.representedObject as? String
        if let p = previousCal(id) { setCalibration(p, profile: id) }
    }
    /// Explicitly triggers TCC kTCCServiceListenEvent registration via CoreGraphics + IOKit + live probes
    /// so macOS 15/26/27 populates MacTouch in System Settings > Privacy & Security > Input Monitoring.
    func requestInputMonitoringRegistration() {
        _ = CGRequestListenEventAccess()
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)

        // Probe a listenOnly keyDown CGEventTap (forces WindowServer -> tccd ListenEvent registration).
        let keyMask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let dummyTapCB: CGEventTapCallBack = { _, _, event, _ in Unmanaged.passUnretained(event) }
        if let probeTap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                            eventsOfInterest: keyMask, callback: dummyTapCB, userInfo: nil) {
            CGEvent.tapEnable(tap: probeTap, enable: false)
            CFMachPortInvalidate(probeTap)
        }

        // Probe a keyboard-matching IOHIDManager open (forces IOKit -> tccd ListenEvent registration even with no USB touchscreen).
        let kbMgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(kbMgr, [
            kIOHIDDeviceUsagePageKey as String: 0x01,
            kIOHIDDeviceUsageKey as String: 0x06,
        ] as CFDictionary)
        let r = IOHIDManagerOpen(kbMgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if r == kIOReturnSuccess {
            IOHIDManagerClose(kbMgr, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    @objc func openInputMonitoringSettings(_ s: NSMenuItem) {
        requestInputMonitoringRegistration()
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") { NSWorkspace.shared.open(u) }
    }
    @objc func openAccessibilitySettings(_ s: NSMenuItem) {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
    }
    @objc func openLog(_ s: NSMenuItem) {
        let url = URL(fileURLWithPath: logPath)
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: logPath) ? url : url.deletingLastPathComponent())
    }
    @objc func openRepo(_ s: NSMenuItem) { NSWorkspace.shared.open(URL(string: repoURL)!) }
    @objc func quit(_ s: NSMenuItem) { endGesture(); btTrackpad.stop(); hidpi.tearDown(); log("quit from menu"); NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { btTrackpad.stop(); hidpi.tearDown() }
}
