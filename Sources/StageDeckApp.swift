import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import SwiftUI

// Private Apple symbol used by yabai / AltTab / AeroSpace to map AXUIElement -> CGWindowID
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ idOut: UnsafeMutablePointer<CGWindowID>) -> AXError

@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

@_silgen_name("GetProcessForPID")
func _GetProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

// MARK: - Models

enum ScreenRole: String, Codable, Equatable {
    case top     // 最上面那块大屏
    case middle  // 中间这块苹果屏
    case bottom  // 第三块小屏（调度台所在屏）
    case other

    var badgeText: String {
        switch self {
        case .top: return "顶屏"
        case .middle: return "中屏"
        case .bottom: return "底屏"
        case .other: return "副屏"
        }
    }

    var accentColor: Color {
        switch self {
        case .top: return Color(red: 0.22, green: 0.74, blue: 0.97)     // Sky Blue
        case .middle: return Color(red: 0.20, green: 0.83, blue: 0.60)  // Emerald
        case .bottom: return Color(red: 0.65, green: 0.55, blue: 0.98)
        case .other: return Color(red: 0.98, green: 0.75, blue: 0.14)
        }
    }
}

enum SwitchMode: String {
    case stageExclusive = "A" // A模式：前台调度独占（只收起同屏其他窗口，不打扰另一块大屏）
    case raiseOnly = "B"      // B模式：普通原位弹回置顶
}

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let uuid: String
    let name: String
    let appKitFrame: CGRect
    let appKitVisibleFrame: CGRect
    let cgFrame: CGRect
    var role: ScreenRole
}

struct ManagedWindow: Identifiable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleID: String
    let title: String
    let homeScreenID: CGDirectDisplayID
    let homeRole: ScreenRole
    let homeFrame: CGRect
    let spaceLabel: String
    let spaceOrder: Int
    let isOtherSpace: Bool
    let isMinimized: Bool
    let isActiveOnHomeScreen: Bool
    let appIcon: NSImage
    let thumbnail: NSImage?
    let zOrder: Int
}

struct WindowMemory {
    var homeScreenID: CGDirectDisplayID
    var homeRole: ScreenRole
    var homeFrame: CGRect
    var lastTitle: String
    var lastSpaceLabel: String
    var lastSpaceOrder: Int
    var lastSeen: Date
}

// MARK: - AX & Screen Utilities

enum AXHelper {
    static func copyAttribute<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, attr as CFString, &value)
        guard err == .success, let v = value else { return nil }
        return v as? T
    }

    static func getWindowID(_ el: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        if _AXUIElementGetWindow(el, &wid) == .success, wid != 0 {
            return wid
        }
        return nil
    }

    static func getPosition(_ el: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &value) == .success,
              let axVal = value, CFGetTypeID(axVal) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(axVal as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    static func getSize(_ el: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &value) == .success,
              let axVal = value, CFGetTypeID(axVal) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(axVal as! AXValue, .cgSize, &sz) ? sz : nil
    }

    static func getFrame(_ el: AXUIElement) -> CGRect? {
        guard let pt = getPosition(el), let sz = getSize(el) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    static func setPosition(_ el: AXUIElement, _ point: CGPoint) {
        var pt = point
        if let val = AXValueCreate(.cgPoint, &pt) {
            AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, val)
        }
    }

    static func setSize(_ el: AXUIElement, _ size: CGSize) {
        var sz = size
        if let val = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, val)
        }
    }

    static func isMinimized(_ el: AXUIElement) -> Bool {
        if let num: NSNumber = copyAttribute(el, kAXMinimizedAttribute) {
            return num.boolValue
        }
        return false
    }

    static func setMinimized(_ el: AXUIElement, _ minimized: Bool) {
        AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
    }

    static func raise(_ el: AXUIElement) {
        AXUIElementPerformAction(el, kAXRaiseAction as CFString)
    }

    static func getSubrole(_ el: AXUIElement) -> String {
        return copyAttribute(el, kAXSubroleAttribute) ?? ""
    }

    static func getTitle(_ el: AXUIElement) -> String {
        return copyAttribute(el, kAXTitleAttribute) ?? ""
    }
}

enum DisplayHelper {
    static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(num.uint32Value)
        }
        return CGMainDisplayID()
    }

    static func cgRect(for appKitRect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? appKitRect.height
        return CGRect(
            x: appKitRect.origin.x,
            y: primaryHeight - (appKitRect.origin.y + appKitRect.height),
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    static func classifyDisplays(preferredDockID: CGDirectDisplayID?) -> [DisplayInfo] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }

        var infos = screens.map { s -> DisplayInfo in
            let did = displayID(for: s)
            let name = s.localizedName
            var uuidStr = ""
            if let u = CGDisplayCreateUUIDFromDisplayID(did)?.takeRetainedValue(),
               let cs = CFUUIDCreateString(nil, u) as String? {
                uuidStr = cs
            }
            return DisplayInfo(
                id: did,
                uuid: uuidStr,
                name: name,
                appKitFrame: s.frame,
                appKitVisibleFrame: s.visibleFrame,
                cgFrame: cgRect(for: s.frame),
                role: .other
            )
        }

        // Determine bottom dock screen: preferred override if present, otherwise lowest minY
        let dockIndex: Int
        if let pref = preferredDockID, let idx = infos.firstIndex(where: { $0.id == pref }) {
            dockIndex = idx
        } else {
            dockIndex = infos.indices.min(by: { infos[$0].appKitFrame.minY < infos[$1].appKitFrame.minY }) ?? 0
        }

        if infos.count == 1 {
            infos[0].role = .bottom
            return infos
        }

        infos[dockIndex].role = .bottom

        // Sort remaining screens top-to-bottom by AppKit midY descending
        let workIndices = infos.indices.filter { $0 != dockIndex }
            .sorted { infos[$0].appKitFrame.midY > infos[$1].appKitFrame.midY }

        if workIndices.count == 1 {
            infos[workIndices[0]].role = .top
        } else if workIndices.count >= 2 {
            infos[workIndices[0]].role = .top
            infos[workIndices[1]].role = .middle
            for extra in workIndices.dropFirst(2) {
                infos[extra].role = .other
            }
        }
        return infos
    }

    static func bestDisplay(for cgFrame: CGRect, in displays: [DisplayInfo], spaceDisplayUUID: String? = nil) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        // Priority 1: Authoritative SkyLight Space -> Display UUID binding (100% immune to macOS sliding off-screen Spaces to x = -6622!)
        if let su = spaceDisplayUUID, !su.isEmpty,
           let matched = displays.first(where: { !$0.uuid.isEmpty && $0.uuid.caseInsensitiveCompare(su) == .orderedSame }) {
            return matched
        }
        // Priority 2: Center containment
        let center = CGPoint(x: cgFrame.midX, y: cgFrame.midY)
        if let exact = displays.first(where: { $0.cgFrame.contains(center) }) {
            return exact
        }
        // Priority 3: Largest positive intersection area
        var bestOverlap: (DisplayInfo, CGFloat)? = nil
        for d in displays {
            let inter = d.cgFrame.intersection(cgFrame)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > 0, (bestOverlap == nil || area > bestOverlap!.1) {
                bestOverlap = (d, area)
            }
        }
        if let found = bestOverlap {
            return found.0
        }
        // Priority 4: Horizontal Space-slide fallback — match nearest Y band first (macOS slides Spaces horizontally on X while preserving Y!)
        return displays.min { a, b in
            let dyA: CGFloat = center.y < a.cgFrame.minY ? (a.cgFrame.minY - center.y) : (center.y > a.cgFrame.maxY ? (center.y - a.cgFrame.maxY) : 0)
            let dyB: CGFloat = center.y < b.cgFrame.minY ? (b.cgFrame.minY - center.y) : (center.y > b.cgFrame.maxY ? (center.y - b.cgFrame.maxY) : 0)
            if abs(dyA - dyB) > 1 { return dyA < dyB }
            return abs(center.x - a.cgFrame.midX) < abs(center.x - b.cgFrame.midX)
        }
    }
}

// MARK: - SkyLight Multi-Space Helper (Reads All Desktops & Switches Across Spaces, Zero SIP Disable!)

struct SpaceTag {
    let id: UInt64
    let displayUUID: String
    let label: String
    let order: Int
    let isCurrent: Bool
    let isFullscreen: Bool
}

final class SkyLightHelper {
    static let shared = SkyLightHelper()

    private typealias SLSMainConnectionIDFn = @convention(c) () -> Int32
    private typealias SLSCopyManagedDisplaySpacesFn = @convention(c) (Int32) -> CFArray
    private typealias SLSCopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> CFArray
    private typealias SLPSSetFrontProcessWithOptionsFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias SLPSPostEventRecordToFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError

    private let mainConn: Int32
    private let copyManagedDisplaySpaces: SLSCopyManagedDisplaySpacesFn?
    private let copySpacesForWindows: SLSCopySpacesForWindowsFn?
    private let setFrontProcessWithOptions: SLPSSetFrontProcessWithOptionsFn?
    private let postEventRecordTo: SLPSPostEventRecordToFn?

    private init() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            self.mainConn = 0
            self.copyManagedDisplaySpaces = nil
            self.copySpacesForWindows = nil
            self.setFrontProcessWithOptions = nil
            self.postEventRecordTo = nil
            return
        }
        if let sym = dlsym(handle, "SLSMainConnectionID") {
            let fn = unsafeBitCast(sym, to: SLSMainConnectionIDFn.self)
            self.mainConn = fn()
        } else {
            self.mainConn = 0
        }
        self.copyManagedDisplaySpaces = dlsym(handle, "SLSCopyManagedDisplaySpaces").map { unsafeBitCast($0, to: SLSCopyManagedDisplaySpacesFn.self) }
        self.copySpacesForWindows = dlsym(handle, "SLSCopySpacesForWindows").map { unsafeBitCast($0, to: SLSCopySpacesForWindowsFn.self) }
        self.setFrontProcessWithOptions = dlsym(handle, "_SLPSSetFrontProcessWithOptions").map { unsafeBitCast($0, to: SLPSSetFrontProcessWithOptionsFn.self) }
        self.postEventRecordTo = dlsym(handle, "SLPSPostEventRecordTo").map { unsafeBitCast($0, to: SLPSPostEventRecordToFn.self) }
    }

    func snapshotSpaces() -> [UInt64: SpaceTag] {
        guard mainConn != 0, let copyManaged = copyManagedDisplaySpaces else { return [:] }
        let managed = copyManaged(mainConn) as? [[String: Any]] ?? []
        var result: [UInt64: SpaceTag] = [:]

        for disp in managed {
            let dispUUID = disp["Display Identifier"] as? String ?? ""
            let curID = (disp["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? UInt64
                ?? (disp["Current Space"] as? [String: Any])?["id64"] as? UInt64 ?? 0
            let spaces = disp["Spaces"] as? [[String: Any]] ?? []
            var desktopNum = 0
            var fullNum = 0
            for sp in spaces {
                let sid = (sp["ManagedSpaceID"] as? UInt64) ?? (sp["id64"] as? UInt64) ?? 0
                guard sid != 0 else { continue }
                let stype = (sp["type"] as? Int) ?? 0
                let isCur = (sid == curID)
                if stype == 0 {
                    desktopNum += 1
                    result[sid] = SpaceTag(id: sid, displayUUID: dispUUID, label: "桌面\(desktopNum)", order: desktopNum, isCurrent: isCur, isFullscreen: false)
                } else {
                    fullNum += 1
                    result[sid] = SpaceTag(id: sid, displayUUID: dispUUID, label: "全屏", order: 100 + fullNum, isCurrent: isCur, isFullscreen: true)
                }
            }
        }
        return result
    }

    func spaceTag(for wid: CGWindowID, in map: [UInt64: SpaceTag]) -> SpaceTag? {
        guard mainConn != 0, let copyWin = copySpacesForWindows else { return nil }
        let sids = copyWin(mainConn, 7, [NSNumber(value: wid)] as CFArray) as? [UInt64] ?? []
        let tags = sids.compactMap { map[$0] }
        if let cur = tags.first(where: { $0.isCurrent }) {
            return cur
        }
        return tags.first
    }

    func isWindowOnCurrentSpace(_ wid: CGWindowID) -> Bool {
        let map = snapshotSpaces()
        return spaceTag(for: wid, in: map)?.isCurrent ?? false
    }

    /// AltTab brute-force remote AXUIElement lookup so we can invoke kAXRaiseAction on windows living on Desktop 2/3/Fullscreen!
    func findOffSpaceAXWindow(pid: pid_t, wid: CGWindowID) -> AXUIElement? {
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f636f)) { Data($0) })
        for eid: UInt64 in 0..<1000 {
            var e = eid
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: &e) { Data($0) })
            if let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() {
                var foundWid: CGWindowID = 0
                if _AXUIElementGetWindow(el, &foundWid) == .success, foundWid == wid {
                    return el
                }
            }
        }
        return nil
    }

    /// Layer 1: AltTab exact cross-Space focus sequence (NO generic running.activate that would snap back to Desktop 1!)
    func focusWindowViaSkyLightAndAX(pid: pid_t, wid: CGWindowID, axWin: AXUIElement?) {
        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        if _GetProcessForPID(pid, &psn) == noErr {
            // kCPSUserGenerated = 0x200
            _ = setFrontProcessWithOptions?(&psn, wid, 0x200)

            // AltTab makeKeyWindow SkyLight packet sequence
            var bytes1 = [UInt8](repeating: 0, count: 0xf8)
            bytes1[0x04] = 0xf8
            bytes1[0x08] = 0x01
            bytes1[0x3a] = 0x10
            var widCopy = wid
            memcpy(&bytes1[0x3c], &widCopy, MemoryLayout<CGWindowID>.size)
            memset(&bytes1[0x20], 0xff, 0x10)
            _ = postEventRecordTo?(&psn, &bytes1)

            var bytes2 = bytes1
            bytes2[0x08] = 0x02
            _ = postEventRecordTo?(&psn, &bytes2)
        }

        // kAXRaiseAction on the off-space AXUIElement is what triggers macOS Space swoosh even when app has another window on Desktop 1!
        if let el = axWin {
            AXHelper.raise(el)
        }
    }

    /// Computes how many Ctrl+Left/Right steps separate target window's Space from Current Space on its display
    func spaceStepDelta(forWindow wid: CGWindowID, onDisplay displayID: CGDirectDisplayID) -> Int? {
        guard mainConn != 0, let copyManaged = copyManagedDisplaySpaces, let copyWin = copySpacesForWindows else { return nil }
        guard let uuidRef = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let dispUUID = CFUUIDCreateString(nil, uuidRef) as String? else { return nil }

        let winSpaces = Set(copyWin(mainConn, 7, [NSNumber(value: wid)] as CFArray) as? [UInt64] ?? [])
        guard !winSpaces.isEmpty else { return nil }

        let managed = copyManaged(mainConn) as? [[String: Any]] ?? []
        for disp in managed {
            let uuid = disp["Display Identifier"] as? String ?? ""
            if uuid != dispUUID && managed.count > 1 { continue }
            let curID = (disp["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? UInt64
                ?? (disp["Current Space"] as? [String: Any])?["id64"] as? UInt64 ?? 0
            let spaces = disp["Spaces"] as? [[String: Any]] ?? []
            let ids = spaces.compactMap { ($0["ManagedSpaceID"] as? UInt64) ?? ($0["id64"] as? UInt64) }
            guard let curIdx = ids.firstIndex(of: curID),
                  let tgtIdx = ids.firstIndex(where: { winSpaces.contains($0) }) else { continue }
            return tgtIdx - curIdx
        }
        return nil
    }

    /// Layer 2 Fallback: Native Mission Control Ctrl+Left / Ctrl+Right on that exact monitor!
    func switchDisplaySpaceBySteps(_ steps: Int, displayCGFrame: CGRect, completion: @escaping () -> Void) {
        guard steps != 0 else {
            completion()
            return
        }
        let savedPos = CGEvent(source: nil)?.location ?? .zero
        let targetCenter = CGPoint(x: displayCGFrame.midX, y: displayCGFrame.midY)
        let keyCode: CGKeyCode = steps > 0 ? 124 : 123 // Right arrow / Left arrow
        let count = min(abs(steps), 8)

        // Place mouse briefly over target monitor so macOS switches THAT monitor's Space
        CGWarpMouseCursorPosition(targetCenter)

        let src = CGEventSource(stateID: .hidSystemState)
        for i in 0..<count {
            let delay = Double(i) * 0.14
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
                   let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
                    down.flags = [.maskControl]
                    up.flags = [.maskControl]
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
            }
        }

        // Restore cursor shortly after posting keystrokes
        let restoreDelay = Double(count) * 0.14 + 0.06
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            CGWarpMouseCursorPosition(savedPos)
        }
        // Fire completion after Space transition animation settles
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay + 0.36) {
            completion()
        }
    }
}

// MARK: - Thumbnail Capture (Async, Off-Main, Downscaled)

final class ThumbnailCache {
    private let queue = DispatchQueue(label: "com.stboss.stagedeck.thumbs", qos: .utility)
    private let lock = NSLock()
    private var images: [CGWindowID: NSImage] = [:]
    private var timestamps: [CGWindowID: Date] = [:]

    func get(_ wid: CGWindowID) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        return images[wid]
    }

    func captureSyncIfPossible(_ wid: CGWindowID) {
        guard CGPreflightScreenCaptureAccess() else { return }
        if let img = Self.grab(wid) {
            lock.lock()
            images[wid] = img
            timestamps[wid] = Date()
            lock.unlock()
        }
    }

    func refreshVisibleWindows(_ wids: [CGWindowID], completion: @escaping () -> Void) {
        guard CGPreflightScreenCaptureAccess() else { return }
        let now = Date()
        queue.async { [weak self] in
            guard let self = self else { return }
            var changed = false
            for wid in wids {
                self.lock.lock()
                let last = self.timestamps[wid]
                self.lock.unlock()
                if let last = last, now.timeIntervalSince(last) < 1.6 {
                    continue
                }
                if let img = Self.grab(wid) {
                    self.lock.lock()
                    self.images[wid] = img
                    self.timestamps[wid] = Date()
                    self.lock.unlock()
                    changed = true
                }
            }
            if changed {
                DispatchQueue.main.async { completion() }
            }
        }
    }

    func prune(keeping validIDs: Set<CGWindowID>) {
        lock.lock()
        defer { lock.unlock() }
        images = images.filter { validIDs.contains($0.key) }
        timestamps = timestamps.filter { validIDs.contains($0.key) }
    }

    private static func grab(_ wid: CGWindowID) -> NSImage? {
        guard let cgImg = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            wid,
            [.boundsIgnoreFraming, .nominalResolution]
        ) else { return nil }
        guard cgImg.width > 10, cgImg.height > 10 else { return nil }

        let maxW: CGFloat = 760
        let scale = min(1.0, maxW / CGFloat(cgImg.width))
        let targetW = max(1, Int(CGFloat(cgImg.width) * scale))
        let targetH = max(1, Int(CGFloat(cgImg.height) * scale))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let scaled = ctx.makeImage() else {
            return NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
        }
        return NSImage(cgImage: scaled, size: NSSize(width: targetW, height: targetH))
    }
}

// MARK: - StageDeck Engine (ObservableObject)

final class StageManagerEngine: ObservableObject {
    @Published var displays: [DisplayInfo] = []
    @Published var windows: [ManagedWindow] = []
    @Published var hasAccessibility: Bool = AXIsProcessTrusted()
    @Published var hasScreenRecording: Bool = CGPreflightScreenCaptureAccess()

    @Published var heightPct: Double {
        didSet { UserDefaults.standard.set(heightPct, forKey: "sd_heightPct_v2") }
    }
    @Published var blackBottom: Bool {
        didSet { UserDefaults.standard.set(blackBottom, forKey: "sd_blackBottom") }
    }
    @Published var switchMode: SwitchMode {
        didSet { UserDefaults.standard.set(switchMode.rawValue, forKey: "sd_switchMode") }
    }
    @Published var splitByScreen: Bool {
        didSet { UserDefaults.standard.set(splitByScreen, forKey: "sd_splitByScreen") }
    }
    @Published var compactMode: Bool {
        didSet { UserDefaults.standard.set(compactMode, forKey: "sd_compactMode_v2") }
    }
    @Published var showToolPanel: Bool {
        didSet { UserDefaults.standard.set(showToolPanel, forKey: "sd_showToolPanel") }
    }
    @Published var selectedToolTab: ToolTab {
        didSet { UserDefaults.standard.set(selectedToolTab.rawValue, forKey: "sd_toolTab") }
    }
    @Published var preferredDockID: CGDirectDisplayID? {
        didSet {
            if let v = preferredDockID {
                UserDefaults.standard.set(Int(v), forKey: "sd_dockDisplayID")
            } else {
                UserDefaults.standard.removeObject(forKey: "sd_dockDisplayID")
            }
            onDockScreenChanged?()
        }
    }
    @Published var hiddenWindowIDs: Set<CGWindowID> = []
    @Published var customNames: [CGWindowID: String] = [:]
    @Published var editingWindowID: CGWindowID? = nil
    @Published var editingDraft: String = ""
    @Published var statusToast: String = ""

    var onDockScreenChanged: (() -> Void)?

    private var memory: [CGWindowID: WindowMemory] = [:]
    private var axElementMap: [CGWindowID: (pid: pid_t, element: AXUIElement)] = [:]
    private var knownAXCache: [CGWindowID: AXUIElement] = [:]
    private var verifiedValidWIDs: Set<CGWindowID> = []
    private var lastLoggedSnapshotKey: String = ""
    private let thumbCache = ThumbnailCache()
    private var scanTimer: Timer?
    private var toastWorkItem: DispatchWorkItem?
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    private let ignoredBundleIDs: Set<String> = [
        "com.stboss.stagedeck",
        "com.selftalkboss.stagedeck",
        "com.apple.dock",
        "com.apple.WindowManager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.SystemUIServer"
    ]

    init() {
        let savedPct = UserDefaults.standard.double(forKey: "sd_heightPct_v2")
        self.heightPct = savedPct >= 25 && savedPct <= 100 ? savedPct : 70
        if UserDefaults.standard.object(forKey: "sd_blackBottom") != nil {
            self.blackBottom = UserDefaults.standard.bool(forKey: "sd_blackBottom")
        } else {
            self.blackBottom = true
        }
        let savedMode = UserDefaults.standard.string(forKey: "sd_switchMode") ?? "A"
        self.switchMode = SwitchMode(rawValue: savedMode) ?? .stageExclusive
        if UserDefaults.standard.object(forKey: "sd_splitByScreen") != nil {
            self.splitByScreen = UserDefaults.standard.bool(forKey: "sd_splitByScreen")
        } else {
            self.splitByScreen = true
        }
        if UserDefaults.standard.object(forKey: "sd_compactMode_v2") != nil {
            self.compactMode = UserDefaults.standard.bool(forKey: "sd_compactMode_v2")
        } else {
            self.compactMode = false
        }
        if UserDefaults.standard.object(forKey: "sd_showToolPanel") != nil {
            self.showToolPanel = UserDefaults.standard.bool(forKey: "sd_showToolPanel")
        } else {
            self.showToolPanel = true
        }
        let savedTab = UserDefaults.standard.string(forKey: "sd_toolTab") ?? ToolTab.translate.rawValue
        self.selectedToolTab = ToolTab(rawValue: savedTab) ?? .translate
        let savedDock = UserDefaults.standard.integer(forKey: "sd_dockDisplayID")
        self.preferredDockID = savedDock > 0 ? CGDirectDisplayID(savedDock) : nil
        loadCustomNames()

        refreshDisplays()
        startMonitoring()
    }

    private func loadCustomNames() {
        guard let raw = UserDefaults.standard.dictionary(forKey: "sd_customWindowNames_v1") as? [String: String] else { return }
        var mapped: [CGWindowID: String] = [:]
        for (k, v) in raw {
            if let num = UInt32(k), !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                mapped[CGWindowID(num)] = v
            }
        }
        customNames = mapped
    }

    private func saveCustomNames() {
        var raw: [String: String] = [:]
        for (k, v) in customNames {
            raw[String(k)] = v
        }
        UserDefaults.standard.set(raw, forKey: "sd_customWindowNames_v1")
    }

    func beginRename(_ w: ManagedWindow) {
        editingWindowID = w.id
        editingDraft = customNames[w.id] ?? ""
        StageDeckFocusHelper.activateForTyping()
    }

    func commitRename() {
        guard let wid = editingWindowID else { return }
        let trimmed = editingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            customNames.removeValue(forKey: wid)
            showToast("已恢复窗口默认名称")
        } else {
            customNames[wid] = trimmed
            showToast("已命名窗口：\(trimmed)")
        }
        saveCustomNames()
        editingWindowID = nil
        editingDraft = ""
    }

    func cancelRename() {
        editingWindowID = nil
        editingDraft = ""
    }

    func clearCustomName(_ wid: CGWindowID) {
        customNames.removeValue(forKey: wid)
        saveCustomNames()
        if editingWindowID == wid {
            editingWindowID = nil
            editingDraft = ""
        }
        showToast("已恢复默认名称")
    }

    func startMonitoring() {
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            self?.scanWindows()
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self?.scanWindows()
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scanWindows()
        }
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.scanWindows()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshDisplays()
            self?.onDockScreenChanged?()
            self?.scanWindows()
        }
        scanWindows()
    }

    func refreshDisplays() {
        displays = DisplayHelper.classifyDisplays(preferredDockID: preferredDockID)
    }

    var dockDisplay: DisplayInfo? {
        displays.first(where: { $0.role == .bottom }) ?? displays.first
    }

    var workDisplays: [DisplayInfo] {
        displays.filter { $0.role != .bottom }
    }

    func showToast(_ msg: String) {
        statusToast = msg
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.statusToast = ""
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Window Scanning

    func scanWindows() {
        hasAccessibility = AXIsProcessTrusted()
        hasScreenRecording = CGPreflightScreenCaptureAccess()

        if displays.isEmpty {
            refreshDisplays()
        }

        // Snapshot all Mission Control Spaces across all monitors
        let spaceMap = SkyLightHelper.shared.snapshotSpaces()

        // Gather z-order map from on-screen windows (front-to-back)
        var zOrderMap: [CGWindowID: Int] = [:]
        var onScreenSet: Set<CGWindowID> = []
        if let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for (idx, dict) in infoList.enumerated() {
                if let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
                   let wid = dict[kCGWindowNumber as String] as? CGWindowID {
                    zOrderMap[wid] = idx
                    onScreenSet.insert(wid)
                }
            }
        }

        let frontAppPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        let dockID = dockDisplay?.id
        let nonDockDisplays = workDisplays

        var found: [ManagedWindow] = []
        var newAXMap: [CGWindowID: (pid: pid_t, element: AXUIElement)] = [:]
        var visibleForThumbs: [CGWindowID] = []
        var seenIDs: Set<CGWindowID> = []

        if hasAccessibility {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular &&
                $0.processIdentifier != selfPID &&
                !ignoredBundleIDs.contains($0.bundleIdentifier ?? "")
            }
            let appsByPID: [pid_t: NSRunningApplication] = Dictionary(uniqueKeysWithValues: apps.map { ($0.processIdentifier, $0) })

            // Track frontmost visible window per screen (current space)
            var frontmostPerScreen: [CGDirectDisplayID: (wid: CGWindowID, z: Int)] = [:]

            struct RawWin {
                let wid: CGWindowID
                let pid: pid_t
                let appName: String
                let bundleID: String
                let title: String
                let homeScreenID: CGDirectDisplayID
                let homeRole: ScreenRole
                let homeFrame: CGRect
                let spaceLabel: String
                let spaceOrder: Int
                let isOtherSpace: Bool
                let isMinimized: Bool
                let appIcon: NSImage
                let z: Int
                let isFrontApp: Bool
            }

            var rawList: [RawWin] = []

            // PASS 1: Current Space & Minimized windows via AXUIElement (exact control + zero ghosts)
            for app in apps {
                let pid = app.processIdentifier
                let appAX = AXUIElementCreateApplication(pid)
                guard let axWindows: [AXUIElement] = AXHelper.copyAttribute(appAX, kAXWindowsAttribute) else {
                    continue
                }
                let appName = app.localizedName ?? "App"
                let bundleID = app.bundleIdentifier ?? ""
                let icon = app.icon ?? NSWorkspace.shared.icon(forFileType: "app")

                for axWin in axWindows {
                    let subrole = AXHelper.getSubrole(axWin)
                    if !subrole.isEmpty && subrole != (kAXStandardWindowSubrole as String) {
                        continue
                    }
                    guard let wid = AXHelper.getWindowID(axWin) else { continue }
                    guard !seenIDs.contains(wid) else { continue }
                    guard !hiddenWindowIDs.contains(wid) else { continue }

                    let isMin = AXHelper.isMinimized(axWin)
                    let curFrame = AXHelper.getFrame(axWin) ?? .zero
                    if !isMin && (curFrame.width < 180 || curFrame.height < 120) {
                        continue
                    }

                    let rawTitle = AXHelper.getTitle(axWin).trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = rawTitle.isEmpty ? (memory[wid]?.lastTitle ?? appName) : rawTitle

                    // Determine home display & home frame
                    var homeScreenID: CGDirectDisplayID
                    var homeRole: ScreenRole
                    var homeFrame: CGRect

                    let spTag = SkyLightHelper.shared.spaceTag(for: wid, in: spaceMap)
                    let spLabel = spTag?.label ?? memory[wid]?.lastSpaceLabel ?? "桌面1"
                    let spOrder = spTag?.order ?? memory[wid]?.lastSpaceOrder ?? 1

                    if !isMin, curFrame.width >= 180, curFrame.height >= 120,
                       let disp = DisplayHelper.bestDisplay(for: curFrame, in: displays, spaceDisplayUUID: spTag?.displayUUID) {
                        if displays.count > 1 && disp.id == dockID {
                            continue
                        }
                        homeScreenID = disp.id
                        homeRole = disp.role
                        // Only save homeFrame when window is physically inside disp.cgFrame (not slid off to x = -6622!)
                        let intersectsDisp = !disp.cgFrame.intersection(curFrame).isNull
                        homeFrame = intersectsDisp ? curFrame : (memory[wid]?.homeFrame ?? curFrame)
                        memory[wid] = WindowMemory(
                            homeScreenID: homeScreenID,
                            homeRole: homeRole,
                            homeFrame: homeFrame,
                            lastTitle: title,
                            lastSpaceLabel: spLabel,
                            lastSpaceOrder: spOrder,
                            lastSeen: Date()
                        )
                    } else if let mem = memory[wid] {
                        homeScreenID = mem.homeScreenID
                        homeRole = displays.first(where: { $0.id == mem.homeScreenID })?.role ?? mem.homeRole
                        homeFrame = mem.homeFrame
                        memory[wid]?.lastSeen = Date()
                        memory[wid]?.lastSpaceLabel = spLabel
                        memory[wid]?.lastSpaceOrder = spOrder
                        if !rawTitle.isEmpty { memory[wid]?.lastTitle = title }
                    } else if let fallback = nonDockDisplays.first ?? displays.first {
                        homeScreenID = fallback.id
                        homeRole = fallback.role
                        homeFrame = curFrame.width >= 180 ? curFrame : CGRect(
                            x: fallback.cgFrame.minX + 60,
                            y: fallback.cgFrame.minY + 40,
                            width: min(1280, fallback.cgFrame.width - 120),
                            height: min(820, fallback.cgFrame.height - 80)
                        )
                        memory[wid] = WindowMemory(
                            homeScreenID: homeScreenID,
                            homeRole: homeRole,
                            homeFrame: homeFrame,
                            lastTitle: title,
                            lastSpaceLabel: spLabel,
                            lastSpaceOrder: spOrder,
                            lastSeen: Date()
                        )
                    } else {
                        continue
                    }

                    seenIDs.insert(wid)
                    verifiedValidWIDs.insert(wid)
                    newAXMap[wid] = (pid: pid, element: axWin)
                    knownAXCache[wid] = axWin

                    let z = zOrderMap[wid] ?? 99999
                    if !isMin && onScreenSet.contains(wid) {
                        visibleForThumbs.append(wid)
                        if let existing = frontmostPerScreen[homeScreenID] {
                            if z < existing.z {
                                frontmostPerScreen[homeScreenID] = (wid, z)
                            }
                        } else {
                            frontmostPerScreen[homeScreenID] = (wid, z)
                        }
                    }

                    rawList.append(RawWin(
                        wid: wid,
                        pid: pid,
                        appName: appName,
                        bundleID: bundleID,
                        title: title,
                        homeScreenID: homeScreenID,
                        homeRole: homeRole,
                        homeFrame: homeFrame,
                        spaceLabel: spLabel,
                        spaceOrder: spOrder,
                        isOtherSpace: false,
                        isMinimized: isMin,
                        appIcon: icon,
                        z: z,
                        isFrontApp: pid == frontAppPID
                    ))
                }
            }

            // PASS 2: ALL OTHER DESKTOPS & FULLSCREEN SPACES via CGWindowList(.optionAll) + SkyLight!
            // Zero-flicker guarantee:
            //  - Any window ALREADY verified as a real AXStandardWindow (verifiedValidWIDs) is NEVER dropped during Space swipes
            //    even if spTag.isCurrent lags behind AXUIElement for a frame!
            //  - Any UNVISITED window on another Space must have !spTag.isCurrent + non-empty title + size >= 360x240 (kills Chrome empty ghosts like 43434).
            if let allList = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
                var allLiveWIDs = Set<CGWindowID>()
                for dict in allList {
                    if let wid = dict[kCGWindowNumber as String] as? CGWindowID {
                        allLiveWIDs.insert(wid)
                    }
                }
                // Only drop a verified window when macOS actually destroys/closes it
                verifiedValidWIDs = verifiedValidWIDs.intersection(allLiveWIDs)

                for (idx, dict) in allList.enumerated() {
                    guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
                          let wid = dict[kCGWindowNumber as String] as? CGWindowID,
                          !seenIDs.contains(wid),
                          !hiddenWindowIDs.contains(wid),
                          let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
                          let app = appsByPID[pid] else { continue }

                    let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1.0
                    guard alpha > 0.01 else { continue }

                    guard let bdict = dict[kCGWindowBounds as String] as? [String: Any],
                          let rect = CGRect(dictionaryRepresentation: bdict as CFDictionary),
                          rect.width >= 180, rect.height >= 120 else { continue }

                    let wasVerifiedByAX = verifiedValidWIDs.contains(wid)
                    let spTag = SkyLightHelper.shared.spaceTag(for: wid, in: spaceMap)
                    let cgTitle = (dict[kCGWindowName as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                    if !wasVerifiedByAX {
                        // Unvisited window: must genuinely live on another Space + have non-empty title + full size
                        guard let tag = spTag, !tag.isCurrent else { continue }
                        if cgTitle.isEmpty { continue }
                        if rect.width < 360 || rect.height < 240 { continue }
                    } else {
                        // Verified real window: keep it rock-solid even mid-swipe! Only skip if no space & no memory
                        guard spTag != nil || memory[wid] != nil else { continue }
                    }

                    guard let disp = DisplayHelper.bestDisplay(for: rect, in: displays, spaceDisplayUUID: spTag?.displayUUID) else { continue }
                    if displays.count > 1 && disp.id == dockID {
                        continue
                    }

                    let appName = app.localizedName ?? (dict[kCGWindowOwnerName as String] as? String ?? "App")
                    let bundleID = app.bundleIdentifier ?? ""
                    let icon = app.icon ?? NSWorkspace.shared.icon(forFileType: "app")
                    let title = cgTitle.isEmpty ? (memory[wid]?.lastTitle ?? appName) : cgTitle
                    let spLabel = spTag?.label ?? memory[wid]?.lastSpaceLabel ?? "桌面1"
                    let spOrder = spTag?.order ?? memory[wid]?.lastSpaceOrder ?? 1
                    let isOther = !(spTag?.isCurrent ?? false)
                    let intersectsDisp = !disp.cgFrame.intersection(rect).isNull
                    let safeFrame = intersectsDisp ? rect : (memory[wid]?.homeFrame ?? rect)

                    memory[wid] = WindowMemory(
                        homeScreenID: disp.id,
                        homeRole: disp.role,
                        homeFrame: safeFrame,
                        lastTitle: title,
                        lastSpaceLabel: spLabel,
                        lastSpaceOrder: spOrder,
                        lastSeen: Date()
                    )
                    seenIDs.insert(wid)
                    visibleForThumbs.append(wid)

                    rawList.append(RawWin(
                        wid: wid,
                        pid: pid,
                        appName: appName,
                        bundleID: bundleID,
                        title: title,
                        homeScreenID: disp.id,
                        homeRole: disp.role,
                        homeFrame: rect,
                        spaceLabel: spLabel,
                        spaceOrder: spOrder,
                        isOtherSpace: isOther,
                        isMinimized: false,
                        appIcon: icon,
                        z: 50000 + idx,
                        isFrontApp: false
                    ))
                }
            }

            // Build ManagedWindow list
            for r in rawList {
                let isTopOnScreen = !r.isOtherSpace && !r.isMinimized && (frontmostPerScreen[r.homeScreenID]?.wid == r.wid)
                found.append(ManagedWindow(
                    id: r.wid,
                    pid: r.pid,
                    appName: r.appName,
                    bundleID: r.bundleID,
                    title: r.title,
                    homeScreenID: r.homeScreenID,
                    homeRole: r.homeRole,
                    homeFrame: r.homeFrame,
                    spaceLabel: r.spaceLabel,
                    spaceOrder: r.spaceOrder,
                    isOtherSpace: r.isOtherSpace,
                    isMinimized: r.isMinimized,
                    isActiveOnHomeScreen: isTopOnScreen,
                    appIcon: r.appIcon,
                    thumbnail: thumbCache.get(r.wid),
                    zOrder: r.z
                ))
            }
        }

        // Stable sort: Screen role -> Space order (桌面1, 桌面2, 桌面3, 全屏) -> App name -> wid
        found.sort { a, b in
            if a.homeRole != b.homeRole {
                let order: [ScreenRole: Int] = [.top: 0, .middle: 1, .other: 2, .bottom: 3]
                return (order[a.homeRole] ?? 9) < (order[b.homeRole] ?? 9)
            }
            if a.spaceOrder != b.spaceOrder {
                return a.spaceOrder < b.spaceOrder
            }
            if a.appName != b.appName {
                return a.appName.localizedCaseInsensitiveCompare(b.appName) == .orderedAscending
            }
            return a.id < b.id
        }

        axElementMap = newAXMap
        windows = found

        // Write lightweight diagnostic snapshot whenever window set changes (for instant 0.1s debugging if ever needed)
        let snapKey = found.map { "\($0.id):\($0.homeRole.rawValue):\($0.spaceLabel):\($0.isOtherSpace ? 1 : 0):\($0.isMinimized ? 1 : 0)" }.joined(separator: ",")
        if snapKey != lastLoggedSnapshotKey {
            lastLoggedSnapshotKey = snapKey
            let lines = found.map { w in
                "wid=\(w.id) pid=\(w.pid) role=\(w.homeRole.badgeText) sp=\(w.spaceLabel) other=\(w.isOtherSpace ? 1 : 0) min=\(w.isMinimized ? 1 : 0) f=\(Int(w.homeFrame.width))x\(Int(w.homeFrame.height))@(\(Int(w.homeFrame.minX)),\(Int(w.homeFrame.minY))) app=\(w.appName) | \(w.title)"
            }.joined(separator: "\n")
            try? lines.write(toFile: "/tmp/stagedeck_snapshot.txt", atomically: true, encoding: .utf8)
        }

        // Prune closed windows from memory, AX cache & thumbnail cache
        let cutoff = Date().addingTimeInterval(-30)
        memory = memory.filter { seenIDs.contains($0.key) || $0.value.lastSeen > cutoff }
        knownAXCache = knownAXCache.filter { memory[$0.key] != nil }
        thumbCache.prune(keeping: Set(memory.keys))

        // Refresh live thumbnails in background (including off-space desktops!)
        if !visibleForThumbs.isEmpty {
            thumbCache.refreshVisibleWindows(visibleForThumbs) { [weak self] in
                guard let self = self else { return }
                self.windows = self.windows.map { w in
                    ManagedWindow(
                        id: w.id, pid: w.pid, appName: w.appName, bundleID: w.bundleID,
                        title: w.title, homeScreenID: w.homeScreenID, homeRole: w.homeRole,
                        homeFrame: w.homeFrame, spaceLabel: w.spaceLabel, spaceOrder: w.spaceOrder,
                        isOtherSpace: w.isOtherSpace, isMinimized: w.isMinimized,
                        isActiveOnHomeScreen: w.isActiveOnHomeScreen,
                        appIcon: w.appIcon, thumbnail: self.thumbCache.get(w.id), zOrder: w.zOrder
                    )
                }
            }
        }
    }

    // MARK: - Core Stage Manager Actions (Mode A Exclusive Per-Screen + Cross-Space Jump!)

    func handleCardClick(_ target: ManagedWindow) {
        guard hasAccessibility else {
            requestAccessibility()
            return
        }

        let displayLabel = customNames[target.id] ?? target.appName

        // Case 0: Window lives on ANOTHER Desktop / Fullscreen Space -> 2-Layer Bulletproof Cross-Space Jump!
        if target.isOtherSpace || axElementMap[target.id] == nil {
            showToast("正在切至 \(target.homeRole.badgeText)·\(target.spaceLabel)：\(displayLabel)")

            // Layer 1: Try cached AXUIElement or AltTab remote-token AXUIElement + SkyLight focus (NO premature running.activate!)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self = self else { return }
                let cachedEl = self.knownAXCache[target.id]
                let offSpaceAX = cachedEl ?? SkyLightHelper.shared.findOffSpaceAXWindow(pid: target.pid, wid: target.id)
                DispatchQueue.main.async {
                    if let el = offSpaceAX {
                        self.knownAXCache[target.id] = el
                    }
                    SkyLightHelper.shared.focusWindowViaSkyLightAndAX(pid: target.pid, wid: target.id, axWin: offSpaceAX)

                    // Verify 0.28s later if macOS actually switched to target's Space
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        if SkyLightHelper.shared.isWindowOnCurrentSpace(target.id) {
                            // Switched cleanly! Now finalize focus on the newly active Space
                            if let el = self.knownAXCache[target.id] {
                                AXHelper.raise(el)
                            }
                            if let running = NSRunningApplication(processIdentifier: target.pid) {
                                running.activate(options: [.activateIgnoringOtherApps])
                            }
                            self.showToast("已切至 \(target.homeRole.badgeText)·\(target.spaceLabel)：\(displayLabel)")
                            self.scanWindows()
                        } else if let steps = SkyLightHelper.shared.spaceStepDelta(forWindow: target.id, onDisplay: target.homeScreenID),
                                  steps != 0,
                                  let disp = self.displays.first(where: { $0.id == target.homeScreenID }) {
                            // Layer 2 Fallback: Native Mission Control Ctrl+Left/Right on that exact monitor!
                            SkyLightHelper.shared.switchDisplaySpaceBySteps(steps, displayCGFrame: disp.cgFrame) {
                                self.scanWindows()
                                if let entry = self.axElementMap[target.id] {
                                    AXHelper.raise(entry.element)
                                } else if let el = self.knownAXCache[target.id] {
                                    AXHelper.raise(el)
                                }
                                if let running = NSRunningApplication(processIdentifier: target.pid) {
                                    running.unhide()
                                    running.activate(options: [.activateIgnoringOtherApps])
                                }
                                self.showToast("已切至 \(target.homeRole.badgeText)·\(target.spaceLabel)：\(displayLabel)")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.scanWindows() }
                            }
                        } else {
                            // Final fallback: direct app activation
                            if let running = NSRunningApplication(processIdentifier: target.pid) {
                                running.unhide()
                                running.activate(options: [.activateIgnoringOtherApps])
                            }
                            self.scanWindows()
                        }
                    }
                }
            }
            return
        }

        guard let targetEntry = axElementMap[target.id] else {
            scanWindows()
            return
        }

        // Case 1: Already active on its home screen AND frontmost -> tuck it away!
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        if target.isActiveOnHomeScreen && !target.isMinimized && target.pid == frontPID {
            minimizeWindow(target)
            showToast("已收起：\(displayLabel)（\(target.homeRole.badgeText)）")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.scanWindows() }
            return
        }

        // Case 2: Bring target back to its EXACT home screen (Top -> Top, Middle -> Middle)
        // Mode A: Only minimize OTHER visible windows on the SAME homeScreenID & SAME current Space!
        if switchMode == .stageExclusive {
            let sameScreenPeers = windows.filter {
                $0.id != target.id &&
                $0.homeScreenID == target.homeScreenID &&
                !$0.isMinimized &&
                !$0.isOtherSpace
            }
            for peer in sameScreenPeers {
                minimizeWindow(peer)
            }
        }

        // Restore target window
        let axWin = targetEntry.element
        if AXHelper.isMinimized(axWin) {
            AXHelper.setMinimized(axWin, false)
        }

        // Ensure window returns to its remembered home screen & frame
        let targetFrame = memory[target.id]?.homeFrame ?? target.homeFrame
        if targetFrame.width >= 180, targetFrame.height >= 120 {
            let nowFrame = AXHelper.getFrame(axWin) ?? .zero
            let currentDisp = DisplayHelper.bestDisplay(for: nowFrame, in: displays)?.id
            if currentDisp != target.homeScreenID || nowFrame.width < 180 {
                AXHelper.setPosition(axWin, targetFrame.origin)
                AXHelper.setSize(axWin, targetFrame.size)
            }
        }

        // Raise & activate cleanly (double-raise fixes multi-window Chrome focus quirk!)
        AXHelper.raise(axWin)
        if let running = NSRunningApplication(processIdentifier: target.pid) {
            running.unhide()
            running.activate(options: [.activateIgnoringOtherApps])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            AXHelper.raise(axWin)
            if let mem = self.memory[target.id], mem.homeFrame.width >= 180 {
                let f = AXHelper.getFrame(axWin) ?? .zero
                if DisplayHelper.bestDisplay(for: f, in: self.displays)?.id != target.homeScreenID {
                    AXHelper.setPosition(axWin, mem.homeFrame.origin)
                    AXHelper.setSize(axWin, mem.homeFrame.size)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            self.scanWindows()
        }
        showToast("已弹回 \(target.homeRole.badgeText)：\(target.appName)")
    }

    func minimizeWindow(_ w: ManagedWindow) {
        guard let entry = axElementMap[w.id] else { return }
        // Grab one last crisp screenshot before minimizing!
        thumbCache.captureSyncIfPossible(w.id)
        if let f = AXHelper.getFrame(entry.element), f.width >= 180, f.height >= 120 {
            if let disp = DisplayHelper.bestDisplay(for: f, in: displays),
               displays.count == 1 || disp.id != dockDisplay?.id {
                memory[w.id] = WindowMemory(
                    homeScreenID: disp.id,
                    homeRole: disp.role,
                    homeFrame: f,
                    lastTitle: w.title,
                    lastSpaceLabel: w.spaceLabel,
                    lastSpaceOrder: w.spaceOrder,
                    lastSeen: Date()
                )
            }
        }
        AXHelper.setMinimized(entry.element, true)
    }

    func restoreAllMinimized() {
        for w in windows where w.isMinimized {
            if let entry = axElementMap[w.id] {
                AXHelper.setMinimized(entry.element, false)
                if let mem = memory[w.id], mem.homeFrame.width >= 180 {
                    AXHelper.setPosition(entry.element, mem.homeFrame.origin)
                    AXHelper.setSize(entry.element, mem.homeFrame.size)
                }
                AXHelper.raise(entry.element)
            }
        }
        showToast("已全部弹回原屏")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.scanWindows() }
    }

    func hideFromDeck(_ wid: CGWindowID) {
        hiddenWindowIDs.insert(wid)
        scanWindows()
    }

    func resetHidden() {
        hiddenWindowIDs.removeAll()
        scanWindows()
    }
}

// MARK: - Non-Activating Bottom-Screen Panel

final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class StageDeckPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.becomesKeyOnlyIfNeeded = true
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = .floating
        self.hidesOnDeactivate = false
        self.isMovable = false
        self.isMovableByWindowBackground = false
        self.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]
        self.ignoresMouseEvents = false
    }
}

// MARK: - SwiftUI Views

struct StageDeckRootView: View {
    @ObservedObject var engine: StageManagerEngine
    @ObservedObject var translateEngine: TranslateEngine
    @ObservedObject var notionEngine: NotionSyncEngine
    @State private var dragStartPct: Double? = nil

    var topWindows: [ManagedWindow] {
        engine.windows.filter { $0.homeRole == .top }
    }

    var middleWindows: [ManagedWindow] {
        engine.windows.filter { $0.homeRole == .middle || $0.homeRole == .other }
    }

    var body: some View {
        GeometryReader { geo in
            let exposedH = max(160, geo.size.height * (engine.heightPct / 100.0))
            let bottomH = max(0, geo.size.height - exposedH)
            let toolW: CGFloat = engine.showToolPanel ? min(375, max(300, geo.size.width * 0.27)) : 0

            VStack(spacing: 0) {
                // Exposed Top Active Stage Deck Area (Zero vertical dead space!)
                VStack(alignment: .leading, spacing: 0) {
                    headerBar
                    if !engine.hasAccessibility || !engine.hasScreenRecording {
                        permissionBanner
                    }

                    // Main Workspace: Left Multi-Row Window Grid + Right Command Tools (Translate / To-Do / Notes)
                    HStack(alignment: .top, spacing: 0) {
                        contentDeck
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                        if engine.showToolPanel {
                            Rectangle()
                                .fill(Color.white.opacity(0.14))
                                .frame(width: 1)
                            ToolPanelView(
                                translateEngine: translateEngine,
                                notionEngine: notionEngine,
                                selectedTab: $engine.selectedToolTab
                            )
                            .frame(width: toolW)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    // Interactive Bottom Resize Handle (drag up/down to align flush with keyboard!)
                    ZStack {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 1)
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: 54, height: 3)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 9)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { val in
                                if dragStartPct == nil { dragStartPct = engine.heightPct }
                                let deltaPct = (val.translation.height / max(200, geo.size.height)) * 100.0
                                let next = min(100, max(25, (dragStartPct ?? engine.heightPct) + deltaPct))
                                engine.heightPct = round(next)
                            }
                            .onEnded { _ in
                                dragStartPct = nil
                            }
                    )
                    .help("上下拖动调整调度台高度，精准贴合键盘上沿")
                }
                .frame(width: geo.size.width, height: exposedH, alignment: .topLeading)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.09, blue: 0.12),
                            Color(red: 0.05, green: 0.06, blue: 0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Lower Blackout Shield (behind physical keyboard)
                if bottomH > 0 {
                    Rectangle()
                        .fill(engine.blackBottom ? Color.black : Color.black.opacity(0.01))
                        .frame(width: geo.size.width, height: bottomH)
                }
            }
        }
        .edgesIgnoringSafeArea(.all)
    }

    private var headerBar: some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.35, green: 0.78, blue: 1.0))
                    Text("StageDeck")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.95))
                }

                // Mode badge toggle (A vs B)
                Button {
                    engine.switchMode = (engine.switchMode == .stageExclusive) ? .raiseOnly : .stageExclusive
                    engine.showToast(engine.switchMode == .stageExclusive ? "已切为 A 模式：同屏前台独占" : "已切为 B 模式：普通置顶")
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(engine.switchMode == .stageExclusive ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(engine.switchMode == .stageExclusive ? "A 前台独占" : "B 普通置顶")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10))
                    .foregroundColor(.white.opacity(0.9))
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)

                // Layout toggle (Split Left/Right vs Unified)
                Button {
                    engine.splitByScreen.toggle()
                } label: {
                    Text(engine.splitByScreen ? "左右分区" : "混排")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white.opacity(0.82))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                // Card density toggle (Full clear preview vs Ultra-dense)
                Button {
                    engine.compactMode.toggle()
                } label: {
                    Text(engine.compactMode ? "超密多排" : "完整大图")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white.opacity(0.82))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                if !engine.statusToast.isEmpty {
                    Text(engine.statusToast)
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(red: 0.45, green: 0.90, blue: 0.65))
                        .lineLimit(1)
                }
            }

            Spacer()

            HStack(spacing: 7) {
                // Expand all minimized windows
                Button {
                    engine.restoreAllMinimized()
                } label: {
                    Label("全部弹回", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.09))
                        .foregroundColor(.white.opacity(0.88))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                // Toggle Right Command Tool Panel (Translate / Notion To-Do / Notes)
                Button {
                    engine.showToolPanel.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("翻译·待办·记事")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(engine.showToolPanel ? Color(red: 0.22, green: 0.56, blue: 0.96).opacity(0.36) : Color.white.opacity(0.09))
                    .foregroundColor(engine.showToolPanel ? Color(red: 0.68, green: 0.90, blue: 1.0) : .white.opacity(0.85))
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)

                // Adjust exposed top height %
                HStack(spacing: 3) {
                    Button {
                        engine.heightPct = max(25, engine.heightPct - 4)
                    } label: {
                        Text("▲")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 20, height: 19)
                            .background(Color.white.opacity(0.09))
                            .foregroundColor(.white)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Text("\(Int(engine.heightPct))%")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 30)

                    Button {
                        engine.heightPct = min(100, engine.heightPct + 4)
                    } label: {
                        Text("▼")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 20, height: 19)
                            .background(Color.white.opacity(0.09))
                            .foregroundColor(.white)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }

                // Toggle black bottom
                Button {
                    engine.blackBottom.toggle()
                } label: {
                    Image(systemName: engine.blackBottom ? "rectangle.bottomhalf.filled" : "rectangle")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 19)
                        .background(Color.white.opacity(0.09))
                        .foregroundColor(.white.opacity(0.85))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .help("开关下半截黑底防键盘反光")

                // Direct Quit button on the bar
                Button {
                    NSApp.terminate(nil)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "power")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("退出")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.28))
                    .foregroundColor(.white.opacity(0.92))
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("退出 StageDeck")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.38))
    }

    private var permissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)
                .font(.system(size: 12))
            if !engine.hasAccessibility {
                Text("需要授权「辅助功能」才能控制窗口跨屏弹回与收起")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                Button("去授权辅助功能") {
                    engine.requestAccessibility()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            if !engine.hasScreenRecording {
                Text("授权「屏幕录制」后需重启一次即可显示高清实时窗口内容")
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.92))
                Button("去授权屏幕录制") {
                    engine.requestScreenRecording()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("🔄 我已开开关，点我重启生效") {
                    StageDeckLifecycle.relaunchSelf()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(0.22))
    }

    @ViewBuilder
    private var contentDeck: some View {
        let thumbW: CGFloat = engine.compactMode ? 170 : 230
        let thumbH: CGFloat = engine.compactMode ? 104 : 138
        let cardW: CGFloat = thumbW + 10

        if engine.windows.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 26))
                    .foregroundColor(.white.opacity(0.35))
                Text(engine.hasAccessibility ? "顶屏和中屏暂无打开的窗口（打开任意 App 即自动出现）" : "请先点击上方按钮授权「辅助功能」，授权后自动捕获所有窗口")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if engine.splitByScreen && engine.workDisplays.count >= 2 {
            HStack(alignment: .top, spacing: 0) {
                zoneColumn(
                    title: "⬆️ 顶屏窗口",
                    count: topWindows.count,
                    accent: ScreenRole.top.accentColor,
                    items: topWindows,
                    thumbW: thumbW,
                    thumbH: thumbH,
                    cardW: cardW
                )
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 1)
                    .padding(.vertical, 6)
                zoneColumn(
                    title: "🖥️ 中屏窗口",
                    count: middleWindows.count,
                    accent: ScreenRole.middle.accentColor,
                    items: middleWindows,
                    thumbW: thumbW,
                    thumbH: thumbH,
                    cardW: cardW
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: cardW, maximum: cardW + 24), spacing: 8, alignment: .top)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(engine.windows) { w in
                        WindowStageCard(
                            window: w,
                            customName: engine.customNames[w.id],
                            isEditing: engine.editingWindowID == w.id,
                            editingDraft: $engine.editingDraft,
                            thumbW: thumbW,
                            thumbH: thumbH,
                            onClick: {
                                if engine.editingWindowID != nil { engine.commitRename() }
                                engine.handleCardClick(w)
                            },
                            onMinimize: {
                                engine.minimizeWindow(w)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { engine.scanWindows() }
                            },
                            onBeginRename: { engine.beginRename(w) },
                            onCommitRename: { engine.commitRename() },
                            onCancelRename: { engine.cancelRename() },
                            onClearCustomName: { engine.clearCustomName(w.id) }
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func zoneColumn(title: String, count: Int, accent: Color, items: [ManagedWindow], thumbW: CGFloat, thumbH: CGFloat, cardW: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(accent)
                Text("\(count)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(accent.opacity(0.20))
                    .foregroundColor(accent)
                    .cornerRadius(4)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 5)

            if items.isEmpty {
                Text("暂无窗口")
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.32))
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: cardW, maximum: cardW + 24), spacing: 7, alignment: .top)],
                        alignment: .leading,
                        spacing: 7
                    ) {
                        ForEach(items) { w in
                            WindowStageCard(
                                window: w,
                                customName: engine.customNames[w.id],
                                isEditing: engine.editingWindowID == w.id,
                                editingDraft: $engine.editingDraft,
                                thumbW: thumbW,
                                thumbH: thumbH,
                                onClick: {
                                    if engine.editingWindowID != nil { engine.commitRename() }
                                    engine.handleCardClick(w)
                                },
                                onMinimize: {
                                    engine.minimizeWindow(w)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { engine.scanWindows() }
                                },
                                onBeginRename: { engine.beginRename(w) },
                                onCommitRename: { engine.commitRename() },
                                onCancelRename: { engine.cancelRename() },
                                onClearCustomName: { engine.clearCustomName(w.id) }
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct WindowStageCard: View {
    let window: ManagedWindow
    let customName: String?
    let isEditing: Bool
    @Binding var editingDraft: String
    let thumbW: CGFloat
    let thumbH: CGFloat
    let onClick: () -> Void
    let onMinimize: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onClearCustomName: () -> Void

    @State private var isHovering = false
    @FocusState private var renameFieldFocused: Bool

    private var cleanAutoTitle: String {
        var t = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [" - Google Chrome", " — Google Chrome", " - Safari", " - Notion"]
        for s in suffixes {
            if t.hasSuffix(s) && t.count > s.count {
                t = String(t.dropLast(s.count))
                break
            }
        }
        return t.isEmpty ? window.appName : t
    }

    private var hasCustomName: Bool {
        guard let c = customName else { return false }
        return !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayTitle: String {
        if let c = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            return c
        }
        return cleanAutoTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Thumbnail Preview Area (1-click instant window switch)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.black.opacity(0.45))

                if let thumb = window.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: thumbW, height: thumbH)
                        .cornerRadius(6)
                        .opacity(window.isMinimized ? 0.78 : 1.0)
                } else {
                    VStack(spacing: 4) {
                        Image(nsImage: window.appIcon)
                            .resizable()
                            .frame(width: 34, height: 34)
                        Text("授权录屏并重启后显示窗口实时画面")
                            .font(.system(size: 9.5))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                    .frame(width: thumbW, height: thumbH)
                }

                // Top overlay badges: screen origin + Desktop/Space label + active/minimized status
                HStack(spacing: 4) {
                    Text(window.homeRole.badgeText)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(window.homeRole.accentColor.opacity(0.88))
                        .foregroundColor(.black)
                        .cornerRadius(3.5)

                    Text(window.spaceLabel)
                        .font(.system(size: 8.5, weight: .bold))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(
                            window.isOtherSpace
                            ? Color(red: 0.62, green: 0.48, blue: 1.0).opacity(0.90)
                            : Color.black.opacity(0.60)
                        )
                        .foregroundColor(window.isOtherSpace ? .black : .white.opacity(0.88))
                        .cornerRadius(3.5)

                    if window.isActiveOnHomeScreen {
                        Text("活跃")
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(0.85))
                            .foregroundColor(.black)
                            .cornerRadius(3.5)
                    } else if window.isMinimized {
                        Text("收起")
                            .font(.system(size: 8.5, weight: .medium))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.black.opacity(0.68))
                            .foregroundColor(.white.opacity(0.85))
                            .cornerRadius(3.5)
                    }

                    Spacer()

                    if !window.isOtherSpace && !window.isMinimized && isHovering {
                        Button(action: onMinimize) {
                            Image(systemName: "minus")
                                .font(.system(size: 8.5, weight: .bold))
                                .frame(width: 16, height: 16)
                                .background(Color.black.opacity(0.78))
                                .foregroundColor(.white)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4.5)
            }
            .frame(width: thumbW, height: thumbH)
            .contentShape(Rectangle())
            .onTapGesture { onClick() }

            // Bottom Title Row: Inline rename editor OR [Icon + Custom/Auto Title + Pencil Button]
            if isEditing {
                HStack(spacing: 4) {
                    Image(nsImage: window.appIcon)
                        .resizable()
                        .frame(width: 14, height: 14)

                    TextField("输入名称，回车保存(留空恢复)", text: $editingDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.14))
                        .cornerRadius(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color(red: 0.98, green: 0.80, blue: 0.35), lineWidth: 1)
                        )
                        .focused($renameFieldFocused)
                        .onAppear {
                            StageDeckFocusHelper.activateForTyping()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                renameFieldFocused = true
                            }
                        }
                        .onSubmit {
                            onCommitRename()
                        }

                    Button(action: onCommitRename) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 18, height: 18)
                            .background(Color.green.opacity(0.85))
                            .foregroundColor(.black)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button(action: onCancelRename) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(0.14))
                            .foregroundColor(.white.opacity(0.85))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            } else {
                HStack(spacing: 5) {
                    Image(nsImage: window.appIcon)
                        .resizable()
                        .frame(width: 15, height: 15)

                    Text(displayTitle)
                        .font(.system(size: hasCustomName ? 11.5 : 11, weight: hasCustomName ? .bold : .semibold))
                        .foregroundColor(hasCustomName ? Color(red: 1.0, green: 0.88, blue: 0.45) : .white.opacity(0.95))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { onClick() }

                    Button(action: onBeginRename) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(isHovering ? 0.16 : 0.05))
                            .foregroundColor(isHovering ? Color(red: 1.0, green: 0.88, blue: 0.45) : .white.opacity(0.45))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("给此窗口自定义命名（切换标签页也不变）")
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(5)
        .frame(width: thumbW + 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(
                    window.isActiveOnHomeScreen
                    ? window.homeRole.accentColor.opacity(0.18)
                    : Color.white.opacity(isHovering ? 0.12 : 0.06)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isEditing
                    ? Color(red: 0.98, green: 0.80, blue: 0.35)
                    : (window.isActiveOnHomeScreen
                        ? window.homeRole.accentColor.opacity(0.9)
                        : (isHovering ? Color.white.opacity(0.35) : Color.white.opacity(0.10))),
                    lineWidth: (isEditing || window.isActiveOnHomeScreen) ? 1.6 : 1
                )
        )
        .scaleEffect(isHovering && !isEditing ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("✏️ 重命名此窗口") { onBeginRename() }
            if hasCustomName {
                Button("恢复默认名称（\(cleanAutoTitle)）") { onClearCustomName() }
            }
            Divider()
            Button(window.isMinimized ? "弹回原屏" : "收起窗口") {
                if window.isMinimized { onClick() } else { onMinimize() }
            }
        }
        .help(hasCustomName ? "\(displayTitle)（当前页：\(cleanAutoTitle)）" : cleanAutoTitle)
    }
}

enum StageDeckLifecycle {
    static func relaunchSelf() {
        let appPath = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.35 && open \"\(appPath)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

// MARK: - AppDelegate & StatusBar Controller

final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = StageManagerEngine()
    let translateEngine = TranslateEngine()
    let notionEngine = NotionSyncEngine()
    var panel: StageDeckPanel?
    var statusItem: NSStatusItem?
    var deckVisible = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMenuBar()
        setupPanel()
        engine.onDockScreenChanged = { [weak self] in
            self?.repositionPanel()
            self?.rebuildMenu()
        }
        registerGlobalShortcut()
    }

    private func setupPanel() {
        let frame = targetPanelFrame()
        let p = StageDeckPanel(frame: frame)
        let hosting = ClickThroughHostingView(
            rootView: StageDeckRootView(
                engine: engine,
                translateEngine: translateEngine,
                notionEngine: notionEngine
            )
        )
        hosting.frame = CGRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        p.contentView = hosting
        p.orderFrontRegardless()
        self.panel = p
    }

    private func targetPanelFrame() -> CGRect {
        engine.refreshDisplays()
        if let dock = engine.dockDisplay {
            // Start top strictly BELOW macOS menu bar so headerBar is 100% visible,
            // while extending bottom all the way to the physical bottom of the 3rd screen!
            let topY = dock.appKitVisibleFrame.maxY
            let bottomY = dock.appKitFrame.minY
            return CGRect(
                x: dock.appKitFrame.minX,
                y: bottomY,
                width: dock.appKitFrame.width,
                height: max(200, topY - bottomY)
            )
        }
        return NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 400)
    }

    private func repositionPanel() {
        guard let p = panel else { return }
        let frame = targetPanelFrame()
        p.setFrame(frame, display: true)
        if deckVisible {
            p.orderFrontRegardless()
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: "StageDeck")
            btn.image?.isTemplate = true
        }
        self.statusItem = item
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "StageDeck 三屏全局前台调度", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())

        let toggleItem = NSMenuItem(title: deckVisible ? "隐藏底屏调度台 (⌘⌥D)" : "显示底屏调度台 (⌘⌥D)", action: #selector(toggleDeck), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let modeA = NSMenuItem(title: "A 模式：同屏前台调度独占", action: #selector(setModeA), keyEquivalent: "")
        modeA.target = self
        modeA.state = engine.switchMode == .stageExclusive ? .on : .off
        menu.addItem(modeA)

        let modeB = NSMenuItem(title: "B 模式：普通原位弹回置顶", action: #selector(setModeB), keyEquivalent: "")
        modeB.target = self
        modeB.state = engine.switchMode == .raiseOnly ? .on : .off
        menu.addItem(modeB)

        menu.addItem(.separator())

        // Display picker submenu
        let dispMenu = NSMenu()
        let autoItem = NSMenuItem(title: "自动识别最下方屏幕（推荐）", action: #selector(selectAutoDisplay), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = engine.preferredDockID == nil ? .on : .off
        dispMenu.addItem(autoItem)
        dispMenu.addItem(.separator())
        for d in engine.displays {
            let label = "\(d.name) (\(Int(d.appKitFrame.width))×\(Int(d.appKitFrame.height))) [\(d.role.badgeText)]"
            let mi = NSMenuItem(title: label, action: #selector(selectDisplay(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = Int(d.id)
            mi.state = engine.preferredDockID == d.id ? .on : .off
            dispMenu.addItem(mi)
        }
        let dispParent = NSMenuItem(title: "指定调度台所在屏幕", action: nil, keyEquivalent: "")
        dispParent.submenu = dispMenu
        menu.addItem(dispParent)

        let restoreAll = NSMenuItem(title: "全部弹回已收起窗口", action: #selector(doRestoreAll), keyEquivalent: "")
        restoreAll.target = self
        menu.addItem(restoreAll)

        menu.addItem(.separator())

        let accItem = NSMenuItem(title: engine.hasAccessibility ? "✅ 辅助功能已授权" : "⚠️ 授权辅助功能...", action: #selector(openAcc), keyEquivalent: "")
        accItem.target = self
        menu.addItem(accItem)

        let scrItem = NSMenuItem(title: engine.hasScreenRecording ? "✅ 屏幕录制已授权（缩略图）" : "⚠️ 授权屏幕录制（开启缩略图）...", action: #selector(openScr), keyEquivalent: "")
        scrItem.target = self
        menu.addItem(scrItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 StageDeck", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func toggleDeck() {
        deckVisible.toggle()
        if deckVisible {
            repositionPanel()
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
        rebuildMenu()
    }

    @objc private func setModeA() {
        engine.switchMode = .stageExclusive
        rebuildMenu()
    }

    @objc private func setModeB() {
        engine.switchMode = .raiseOnly
        rebuildMenu()
    }

    @objc private func selectAutoDisplay() {
        engine.preferredDockID = nil
        repositionPanel()
        rebuildMenu()
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        engine.preferredDockID = CGDirectDisplayID(sender.tag)
        repositionPanel()
        rebuildMenu()
    }

    @objc private func doRestoreAll() {
        engine.restoreAllMinimized()
    }

    @objc private func openAcc() {
        engine.requestAccessibility()
    }

    @objc private func openScr() {
        engine.requestScreenRecording()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func registerGlobalShortcut() {
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == [.command, .option], ev.charactersIgnoringModifiers?.lowercased() == "d" {
                DispatchQueue.main.async { self?.toggleDeck() }
            }
        }
    }
}

@main
struct StageDeckMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
