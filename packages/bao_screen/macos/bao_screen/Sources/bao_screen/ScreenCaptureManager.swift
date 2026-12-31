import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import IOKit.pwr_mgt
import IOSurface
import ScreenCaptureKit

/// Manages macOS IOKit power assertions for remote screen capture:
/// - Wakes a sleeping display on demand via `IOPMAssertionDeclareUserActivity`.
/// - Prevents idle display sleep for the lifetime of an active capture session
///   via `kIOPMAssertPreventUserIdleDisplaySleep`.
private final class DisplayPowerController {
    private let stateLock = NSLock()
    private let powerQueue = DispatchQueue(label: "dev.baocode.bao_screen.power", qos: .userInitiated)
    private var desiredPreventSleep: Bool = false
    private var displaySleepAssertionID: IOPMAssertionID = 0
    private var hasDisplaySleepAssertion: Bool = false
    private var userActivityAssertionID: IOPMAssertionID = 0
    private var lastWakeUptimeNs: UInt64 = 0

    deinit {
        releaseDisplaySleepAssertionSync()
    }

    func setPreventDisplaySleep(_ enabled: Bool) {
        stateLock.lock()
        desiredPreventSleep = enabled
        stateLock.unlock()

        powerQueue.async { [weak self] in
            self?.syncDisplaySleepAssertion()
        }
    }

    /// Wakes a sleeping display (throttled when `minIntervalSec > 0` to avoid IPC floods).
    func wakeDisplay(minIntervalSec: Double = 0) {
        let now = DispatchTime.now().uptimeNanoseconds
        stateLock.lock()
        if minIntervalSec > 0 {
            let minNs = UInt64(minIntervalSec * 1_000_000_000)
            if lastWakeUptimeNs != 0 && now &- lastWakeUptimeNs < minNs {
                stateLock.unlock()
                return
            }
        }
        lastWakeUptimeNs = now
        stateLock.unlock()

        powerQueue.async { [weak self] in
            self?.declareUserActivitySync()
        }
    }

    private func syncDisplaySleepAssertion() {
        stateLock.lock()
        let shouldHold = desiredPreventSleep
        let currentlyHolding = hasDisplaySleepAssertion
        let existingID = displaySleepAssertionID
        if !shouldHold && currentlyHolding {
            hasDisplaySleepAssertion = false
            displaySleepAssertionID = 0
        }
        stateLock.unlock()

        if shouldHold && !currentlyHolding {
            var newID: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "BaoCode remote screen session" as CFString,
                &newID
            )
            guard status == kIOReturnSuccess else { return }

            var releaseImmediately = false
            stateLock.lock()
            if desiredPreventSleep && !hasDisplaySleepAssertion {
                displaySleepAssertionID = newID
                hasDisplaySleepAssertion = true
            } else {
                releaseImmediately = true
            }
            stateLock.unlock()

            if releaseImmediately {
                IOPMAssertionRelease(newID)
            }
        } else if !shouldHold && currentlyHolding {
            IOPMAssertionRelease(existingID)
        }
    }

    private func declareUserActivitySync() {
        stateLock.lock()
        var assertionID = userActivityAssertionID
        stateLock.unlock()

        // IOPMAssertionDeclareUserActivity powers on a sleeping display and is
        // managed by Power Management (must NOT be released with IOPMAssertionRelease).
        let status = IOPMAssertionDeclareUserActivity(
            "BaoCode remote screen session" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        if status == kIOReturnSuccess {
            stateLock.lock()
            userActivityAssertionID = assertionID
            stateLock.unlock()
        }
    }

    private func releaseDisplaySleepAssertionSync() {
        stateLock.lock()
        desiredPreventSleep = false
        let shouldRelease = hasDisplaySleepAssertion
        let assertionID = displaySleepAssertionID
        hasDisplaySleepAssertion = false
        displaySleepAssertionID = 0
        stateLock.unlock()

        if shouldRelease {
            IOPMAssertionRelease(assertionID)
        }
    }
}

struct DisplayInfo {
    let index: Int
    let cgDisplayID: CGDirectDisplayID
    let name: String
    let width: Int
    let height: Int
    let scale: Double
    let x: Int
    let y: Int
    let primary: Bool
    let active: Bool

    func toDictionary() -> [String: Any] {
        return [
            "id": index,
            "name": name,
            "width": width,
            "height": height,
            "scale": scale,
            "x": x,
            "y": y,
            "primary": primary,
            "active": active,
        ]
    }
}

enum DisplayCatalog {
    /// Strictly active (awake, drawable) display IDs reported by Quartz.
    static func rawActiveCGDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success, count > 0 else {
            return []
        }
        return Array(ids.prefix(Int(count))).filter { $0 != kCGNullDirectDisplay }
    }

    /// Online non-mirror-slave display IDs, including displays currently in display sleep.
    static func onlineCGDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success, count > 0 else {
            return []
        }
        return Array(ids.prefix(Int(count))).filter { id in
            id != kCGNullDirectDisplay && CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay
        }
    }

    static func activeCGDisplayIDs() -> [CGDirectDisplayID] {
        let active = rawActiveCGDisplayIDs()
        if !active.isEmpty {
            return active
        }
        return onlineCGDisplayIDs()
    }

    static func isDisplayAsleep(_ cgDisplayID: CGDirectDisplayID) -> Bool {
        if cgDisplayID == kCGNullDirectDisplay {
            return true
        }
        return CGDisplayIsAsleep(cgDisplayID) != 0
    }

    static func needsWake(for displayId: Int) -> Bool {
        let active = rawActiveCGDisplayIDs()
        if active.isEmpty {
            return true
        }
        let resolved = resolveCGDisplayID(displayId)
        return isDisplayAsleep(resolved)
    }

    static func resolveCGDisplayID(_ displayId: Int) -> CGDirectDisplayID {
        let ids = activeCGDisplayIDs()
        if displayId >= 0 && displayId < ids.count {
            return ids[displayId]
        }
        if displayId > 0 {
            let candidate = CGDirectDisplayID(truncatingIfNeeded: displayId)
            if ids.contains(candidate) {
                return candidate
            }
        }
        if let first = ids.first {
            return first
        }
        return CGMainDisplayID()
    }

    static func listDisplays() -> [DisplayInfo] {
        let ids = activeCGDisplayIDs()
        guard !ids.isEmpty else {
            return []
        }
        let mainId = CGMainDisplayID()
        let hasMainInIds = ids.contains(mainId)

        var screensById: [CGDirectDisplayID: NSScreen] = [:]
        var activeAppDisplayId: CGDirectDisplayID? = nil

        let inspectScreens = {
            for screen in NSScreen.screens {
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    screensById[CGDirectDisplayID(num.uint32Value)] = screen
                }
            }
            if let window = NSApp?.mainWindow ?? NSApp?.keyWindow,
               let screen = window.screen,
               let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                activeAppDisplayId = CGDirectDisplayID(num.uint32Value)
            }
        }

        if Thread.isMainThread {
            inspectScreens()
        } else {
            DispatchQueue.main.sync(execute: inspectScreens)
        }

        let effectiveActiveId: CGDirectDisplayID
        if let appId = activeAppDisplayId, ids.contains(appId) {
            effectiveActiveId = appId
        } else if hasMainInIds {
            effectiveActiveId = mainId
        } else {
            effectiveActiveId = ids[0]
        }

        return ids.enumerated().map { index, cgId in
            let bounds = CGDisplayBounds(cgId)
            let screen = screensById[cgId]
            let scale = Double(screen?.backingScaleFactor ?? computeScaleFallback(cgId: cgId, bounds: bounds))
            let name: String
            if let localized = screen?.localizedName, !localized.isEmpty {
                name = localized
            } else {
                name = "Display \(index + 1)"
            }
            let isPrimary = hasMainInIds ? (cgId == mainId) : (index == 0)
            return DisplayInfo(
                index: index,
                cgDisplayID: cgId,
                name: name,
                width: max(1, Int(bounds.size.width.rounded())),
                height: max(1, Int(bounds.size.height.rounded())),
                scale: scale,
                x: Int(bounds.origin.x.rounded()),
                y: Int(bounds.origin.y.rounded()),
                primary: isPrimary,
                active: cgId == effectiveActiveId
            )
        }
    }

    static func listDisplayModes(displayId: Int) -> [[String: Any]] {
        let cgId = resolveCGDisplayID(displayId)
        let currentMode = CGDisplayCopyDisplayMode(cgId)
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let allModes = CGDisplayCopyAllDisplayModes(cgId, options) as? [CGDisplayMode] else {
            return []
        }

        let preferHiDPI = currentMode.map { $0.pixelWidth > $0.width } ?? true
        struct Candidate {
            let mode: CGDisplayMode
            let isHiDPI: Bool
            let refreshHz: Int
            let scale: Double
        }

        var bySize: [String: Candidate] = [:]
        for mode in allModes {
            guard mode.isUsableForDesktopGUI() else { continue }
            guard mode.width >= 640 && mode.height >= 480 else { continue }
            let isHiDPI = mode.pixelWidth > mode.width
            let scale = mode.width > 0 ? Double(mode.pixelWidth) / Double(mode.width) : 1.0
            let refreshHz = max(0, Int(mode.refreshRate.rounded()))
            let key = "\(mode.width)x\(mode.height)"
            let cand = Candidate(mode: mode, isHiDPI: isHiDPI, refreshHz: refreshHz, scale: scale)

            if let prev = bySize[key] {
                let candMatchesHiDPI = (cand.isHiDPI == preferHiDPI)
                let prevMatchesHiDPI = (prev.isHiDPI == preferHiDPI)
                if candMatchesHiDPI != prevMatchesHiDPI {
                    if candMatchesHiDPI { bySize[key] = cand }
                } else if cand.refreshHz > prev.refreshHz {
                    bySize[key] = cand
                }
            } else {
                bySize[key] = cand
            }
        }

        let sorted = bySize.values.sorted { a, b in
            let areaA = a.mode.width * a.mode.height
            let areaB = b.mode.width * b.mode.height
            if areaA != areaB { return areaA > areaB }
            return a.mode.width > b.mode.width
        }

        return sorted.map { cand in
            let isCurrent = currentMode.map {
                $0.width == cand.mode.width && $0.height == cand.mode.height
            } ?? false
            return [
                "width": cand.mode.width,
                "height": cand.mode.height,
                "scale": cand.scale,
                "refreshHz": cand.refreshHz,
                "current": isCurrent,
            ]
        }
    }

    static func setDisplayResolution(displayId: Int, width: Int, height: Int) -> Bool {
        guard width >= 640 && height >= 480 else { return false }
        let cgId = resolveCGDisplayID(displayId)
        let currentMode = CGDisplayCopyDisplayMode(cgId)
        if let cur = currentMode, cur.width == width && cur.height == height {
            return true
        }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let allModes = CGDisplayCopyAllDisplayModes(cgId, options) as? [CGDisplayMode] else {
            return false
        }
        let preferHiDPI = currentMode.map { $0.pixelWidth > $0.width } ?? true
        let curRefresh = currentMode?.refreshRate ?? 60.0

        var bestMode: CGDisplayMode?
        var bestScore = -1
        for mode in allModes {
            guard mode.isUsableForDesktopGUI() else { continue }
            guard mode.width == width && mode.height == height else { continue }
            let isHiDPI = mode.pixelWidth > mode.width
            var score = 0
            if isHiDPI == preferHiDPI { score += 10000 }
            if abs(mode.refreshRate - curRefresh) < 1.0 {
                score += 5000
            } else {
                score += max(0, Int(mode.refreshRate.rounded()))
            }
            if score > bestScore {
                bestScore = score
                bestMode = mode
            }
        }
        guard let target = bestMode else { return false }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
            return false
        }
        guard CGConfigureDisplayWithDisplayMode(cfg, cgId, target, nil) == .success else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
    }

    static func computeScaleFallback(cgId: CGDirectDisplayID, bounds: CGRect) -> CGFloat {
        guard bounds.size.width > 0, let mode = CGDisplayCopyDisplayMode(cgId) else {
            return 1.0
        }
        let scale = CGFloat(mode.pixelWidth) / bounds.size.width
        return scale >= 1.0 ? scale : 1.0
    }

    static func computeTargetDimensions(
        cgDisplayID: CGDirectDisplayID,
        maxWidth: Int,
        maxHeight: Int,
        fallbackLogicalWidth: Int = 0,
        fallbackLogicalHeight: Int = 0
    ) -> (width: Int, height: Int) {
        let bounds = CGDisplayBounds(cgDisplayID)
        let capW = max(2.0, Double(maxWidth))
        let capH = max(2.0, Double(maxHeight))

        let logicalW: Double
        let logicalH: Double
        let scale: Double
        if bounds.size.width > 0 && bounds.size.height > 0 {
            logicalW = Double(bounds.size.width)
            logicalH = Double(bounds.size.height)
            scale = Double(computeScaleFallback(cgId: cgDisplayID, bounds: bounds))
        } else if fallbackLogicalWidth > 0 && fallbackLogicalHeight > 0 {
            logicalW = Double(fallbackLogicalWidth)
            logicalH = Double(fallbackLogicalHeight)
            scale = 1.0
        } else {
            return (max(2, Int(capW) & ~1), max(2, Int(capH) & ~1))
        }

        let nativeW = max(2.0, logicalW * scale)
        let nativeH = max(2.0, logicalH * scale)
        let ratio = min(1.0, min(capW / nativeW, capH / nativeH))

        let outW = max(2, Int(floor(nativeW * ratio)) & ~1)
        let outH = max(2, Int(floor(nativeH * ratio)) & ~1)
        return (outW, outH)
    }
}

/// Manages macOS screen capture (ScreenCaptureKit on macOS 12.3+, CGDisplayStream fallback on 12.0–12.2)
/// and feeds captured frames into `H264Encoder`.
final class ScreenCaptureManager {
    struct CaptureConfig {
        var displayId: Int
        var cgDisplayID: CGDirectDisplayID
        var maxWidth: Int
        var maxHeight: Int
        var targetWidth: Int
        var targetHeight: Int
        var fps: Int
        var bitrateKbps: Int
    }

    private static let displayWakeTimeoutSec: Double = 2.5
    private static let displayWakePollIntervalSec: Double = 0.15
    private static let displaySecondWakeDelaySec: Double = 1.0
    private static let scContentRetryTimeoutSec: Double = 3.5
    private static let recoveryRetryDelaysSec: [Double] = [0.4, 0.8, 1.5, 2.5]
    private static let inputWakeCheckIntervalNs: UInt64 = 1_000_000_000

    private let stateLock = NSLock()
    private let captureQueue = DispatchQueue(label: "dev.baocode.bao_screen.capture", qos: .userInteractive)
    private let powerController = DisplayPowerController()
    private var config: CaptureConfig?
    private var encoder: H264Encoder?
    private var onEncodedFrame: ((Data) -> Void)?
    private var backend: CaptureBackend?
    private var generation: UInt64 = 0
    private var needsRecovery: Bool = false
    private var recoveryInFlight: Bool = false
    private var recoveryAttempt: Int = 0
    private var pendingWakeRecovery: Bool = false
    private var lastInputWakeCheckUptimeNs: UInt64 = 0
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    /// Supplies `CGWindowID`s of local privacy overlay windows to exclude from
    /// ScreenCaptureKit capture.
    var excludedWindowIDsProvider: (() -> Set<CGWindowID>)?

    var isCapturing: Bool {
        stateLock.lock()
        let active = (backend != nil)
        stateLock.unlock()
        return active
    }

    func refreshExcludedWindows(completion: (() -> Void)? = nil) {
        stateLock.lock()
        let activeBackend = backend
        let cgId = config?.cgDisplayID
        stateLock.unlock()
        guard let activeBackend = activeBackend, let cgId = cgId else {
            completion?()
            return
        }
        activeBackend.updateExcludedWindows(cgDisplayID: cgId, completion: completion)
    }

    init() {
        registerPowerAndSessionObservers()
    }

    deinit {
        unregisterPowerAndSessionObservers()
        stopCapture()
    }

    func wakeDisplayIfCapturingAndAsleep() {
        let now = DispatchTime.now().uptimeNanoseconds
        stateLock.lock()
        let active = (config != nil || onEncodedFrame != nil)
        guard active else {
            stateLock.unlock()
            return
        }
        if lastInputWakeCheckUptimeNs != 0 && now &- lastInputWakeCheckUptimeNs < Self.inputWakeCheckIntervalNs {
            stateLock.unlock()
            return
        }
        lastInputWakeCheckUptimeNs = now
        let activeGen = generation
        stateLock.unlock()

        captureQueue.async { [weak self] in
            guard let self = self, self.isGenerationActive(activeGen) else { return }
            if DisplayCatalog.rawActiveCGDisplayIDs().isEmpty {
                self.powerController.wakeDisplay(minIntervalSec: 1.0)
            } else {
                self.triggerRecoveryIfNeeded(generation: activeGen)
            }
        }
    }

    func startCapture(
        displayId: Int,
        maxWidth: Int,
        maxHeight: Int,
        fps: Int,
        bitrateKbps: Int,
        onEncodedFrame: @escaping (Data) -> Void,
        completion: @escaping (_ ok: Bool, _ width: Int, _ height: Int, _ error: String?) -> Void
    ) {
        guard CGPreflightScreenCaptureAccess() else {
            completion(false, 0, 0, "screen_permission_denied")
            return
        }

        let clampedMaxW = max(64, maxWidth)
        let clampedMaxH = max(64, maxHeight)
        let clampedFps = max(1, min(60, fps))
        let clampedBitrate = max(100, bitrateKbps)

        let activeGen = beginSessionGeneration(onEncodedFrame: onEncodedFrame)

        let launch: () -> Void = { [weak self] in
            self?.launchBackendCapture(
                generation: activeGen,
                displayId: displayId,
                maxWidth: clampedMaxW,
                maxHeight: clampedMaxH,
                fps: clampedFps,
                bitrateKbps: clampedBitrate,
                onEncodedFrame: onEncodedFrame,
                completion: completion
            )
        }

        if DisplayCatalog.needsWake(for: displayId) {
            wakeAndAwaitActiveDisplay(
                generation: activeGen,
                displayId: displayId,
                timeout: Self.displayWakeTimeoutSec
            ) { [weak self] stillActive in
                guard self != nil, stillActive else {
                    completion(false, 0, 0, "cancelled")
                    return
                }
                launch()
            }
        } else {
            launch()
        }
    }

    func updateCapture(
        displayId: Int?,
        maxWidth: Int?,
        maxHeight: Int?,
        fps: Int?,
        bitrateKbps: Int?,
        forceIdr: Bool
    ) -> Bool {
        stateLock.lock()
        guard var current = config, let activeBackend = backend else {
            stateLock.unlock()
            return false
        }
        let activeGen = generation
        let frameCallback = onEncodedFrame

        let newDisplayId = displayId ?? current.displayId
        let newCGDisplayID = DisplayCatalog.resolveCGDisplayID(newDisplayId)
        let newMaxW = max(64, maxWidth ?? current.maxWidth)
        let newMaxH = max(64, maxHeight ?? current.maxHeight)
        let newFps = max(1, min(60, fps ?? current.fps))
        let newBitrate = max(100, bitrateKbps ?? current.bitrateKbps)
        let newTarget = DisplayCatalog.computeTargetDimensions(
            cgDisplayID: newCGDisplayID,
            maxWidth: newMaxW,
            maxHeight: newMaxH
        )

        let displayChanged = newCGDisplayID != current.cgDisplayID
        let sizeChanged = newTarget.width != current.targetWidth || newTarget.height != current.targetHeight
        let fpsChanged = newFps != current.fps
        let bitrateChanged = newBitrate != current.bitrateKbps

        current.displayId = newDisplayId
        current.cgDisplayID = newCGDisplayID
        current.maxWidth = newMaxW
        current.maxHeight = newMaxH
        current.targetWidth = newTarget.width
        current.targetHeight = newTarget.height
        current.fps = newFps
        current.bitrateKbps = newBitrate
        self.config = current

        let currentEncoder = self.encoder
        stateLock.unlock()

        if displayChanged {
            guard let cb = frameCallback else { return false }
            startCapture(
                displayId: newDisplayId,
                maxWidth: newMaxW,
                maxHeight: newMaxH,
                fps: newFps,
                bitrateKbps: newBitrate,
                onEncodedFrame: cb
            ) { _, _, _, _ in }
            return true
        }

        if sizeChanged || fpsChanged {
            activeBackend.update(
                cgDisplayID: newCGDisplayID,
                width: newTarget.width,
                height: newTarget.height,
                fps: newFps
            )
            if !sizeChanged {
                currentEncoder?.update(
                    bitrateKbps: bitrateChanged ? newBitrate : nil,
                    fps: fpsChanged ? newFps : nil,
                    forceIdr: forceIdr || fpsChanged
                )
            } else {
                // Force keyframe on next matching pixel buffer; handleCapturedPixelBuffer
                // will lazily recreate H264Encoder as soon as a buffer of the new dimensions arrives.
                stateLock.lock()
                if self.generation == activeGen && forceIdr {
                    self.encoder?.requestKeyFrame()
                }
                stateLock.unlock()
            }
            return true
        }

        if bitrateChanged || forceIdr {
            currentEncoder?.update(
                bitrateKbps: bitrateChanged ? newBitrate : nil,
                fps: nil,
                forceIdr: forceIdr
            )
        }
        return true
    }

    func stopCapture() {
        stateLock.lock()
        generation &+= 1
        let oldBackend = backend
        let oldEncoder = encoder
        backend = nil
        encoder = nil
        config = nil
        onEncodedFrame = nil
        needsRecovery = false
        recoveryInFlight = false
        recoveryAttempt = 0
        pendingWakeRecovery = false
        lastInputWakeCheckUptimeNs = 0
        powerController.setPreventDisplaySleep(false)
        stateLock.unlock()

        oldBackend?.stop()
        oldEncoder?.invalidate()
    }

    private func beginSessionGeneration(onEncodedFrame: @escaping (Data) -> Void) -> UInt64 {
        stateLock.lock()
        generation &+= 1
        let activeGen = generation
        let oldBackend = backend
        let oldEncoder = encoder
        backend = nil
        encoder = nil
        config = nil
        self.onEncodedFrame = onEncodedFrame
        needsRecovery = false
        recoveryInFlight = false
        recoveryAttempt = 0
        pendingWakeRecovery = false
        lastInputWakeCheckUptimeNs = 0
        powerController.setPreventDisplaySleep(true)
        stateLock.unlock()

        oldBackend?.stop()
        oldEncoder?.invalidate()
        return activeGen
    }

    private func isGenerationActive(_ gen: UInt64) -> Bool {
        stateLock.lock()
        let active = (generation == gen)
        stateLock.unlock()
        return active
    }

    private func wakeAndAwaitActiveDisplay(
        generation activeGen: UInt64,
        displayId: Int,
        timeout: Double,
        completion: @escaping (_ stillActive: Bool) -> Void
    ) {
        powerController.wakeDisplay()
        let start = DispatchTime.now()
        let deadline = start + timeout
        let secondWakeAt = start + Self.displaySecondWakeDelaySec

        captureQueue.asyncAfter(deadline: .now() + Self.displayWakePollIntervalSec) { [weak self] in
            self?.pollForActiveDisplay(
                generation: activeGen,
                displayId: displayId,
                deadline: deadline,
                secondWakeAt: secondWakeAt,
                sentSecondWake: false,
                completion: completion
            ) ?? completion(false)
        }
    }

    private func pollForActiveDisplay(
        generation activeGen: UInt64,
        displayId: Int,
        deadline: DispatchTime,
        secondWakeAt: DispatchTime,
        sentSecondWake: Bool,
        completion: @escaping (_ stillActive: Bool) -> Void
    ) {
        guard isGenerationActive(activeGen) else {
            completion(false)
            return
        }
        if !DisplayCatalog.needsWake(for: displayId) {
            completion(true)
            return
        }
        let now = DispatchTime.now()
        if now >= deadline {
            completion(true)
            return
        }
        var didSendSecondWake = sentSecondWake
        if !didSendSecondWake && now >= secondWakeAt {
            didSendSecondWake = true
            powerController.wakeDisplay()
        }
        captureQueue.asyncAfter(deadline: .now() + Self.displayWakePollIntervalSec) { [weak self] in
            self?.pollForActiveDisplay(
                generation: activeGen,
                displayId: displayId,
                deadline: deadline,
                secondWakeAt: secondWakeAt,
                sentSecondWake: didSendSecondWake,
                completion: completion
            ) ?? completion(false)
        }
    }

    private func launchBackendCapture(
        generation activeGen: UInt64,
        displayId: Int,
        maxWidth: Int,
        maxHeight: Int,
        fps: Int,
        bitrateKbps: Int,
        onEncodedFrame: @escaping (Data) -> Void,
        completion: @escaping (_ ok: Bool, _ width: Int, _ height: Int, _ error: String?) -> Void
    ) {
        guard isGenerationActive(activeGen) else {
            completion(false, 0, 0, "cancelled")
            return
        }

        let cgDisplayID = DisplayCatalog.resolveCGDisplayID(displayId)
        let target = DisplayCatalog.computeTargetDimensions(
            cgDisplayID: cgDisplayID,
            maxWidth: maxWidth,
            maxHeight: maxHeight
        )

        guard let newEncoder = H264Encoder(
            width: target.width,
            height: target.height,
            fps: fps,
            bitrateKbps: bitrateKbps,
            onEncodedFrame: onEncodedFrame
        ) else {
            stopCaptureIfGeneration(activeGen)
            completion(false, 0, 0, "encoder_init_failed")
            return
        }

        let newConfig = CaptureConfig(
            displayId: displayId,
            cgDisplayID: cgDisplayID,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            targetWidth: target.width,
            targetHeight: target.height,
            fps: fps,
            bitrateKbps: bitrateKbps
        )

        let createdBackend = makeBackend(
            generation: activeGen,
            allowWakeOnRetry: true,
            contentRetryTimeout: Self.scContentRetryTimeoutSec
        )

        stateLock.lock()
        if self.generation != activeGen {
            stateLock.unlock()
            newEncoder.invalidate()
            completion(false, 0, 0, "cancelled")
            return
        }
        self.config = newConfig
        self.encoder = newEncoder
        self.backend = createdBackend
        stateLock.unlock()

        createdBackend.start(
            cgDisplayID: cgDisplayID,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            width: target.width,
            height: target.height,
            fps: fps
        ) { [weak self] resolvedCGID, actualWidth, actualHeight, error in
            guard let self = self else {
                createdBackend.stop()
                completion(false, 0, 0, "cancelled")
                return
            }
            if let error = error {
                self.stopCaptureIfGeneration(activeGen)
                completion(false, 0, 0, error)
                return
            }

            var pendingUpdate: (cgID: CGDirectDisplayID, maxW: Int, maxH: Int, fps: Int)? = nil
            self.stateLock.lock()
            let stillActive = (self.generation == activeGen && self.backend === createdBackend)
            if stillActive, var cfg = self.config {
                cfg.cgDisplayID = resolvedCGID
                cfg.targetWidth = actualWidth
                cfg.targetHeight = actualHeight
                self.config = cfg
                if cfg.maxWidth != maxWidth || cfg.maxHeight != maxHeight || cfg.fps != fps {
                    pendingUpdate = (resolvedCGID, cfg.maxWidth, cfg.maxHeight, cfg.fps)
                }
            }
            self.stateLock.unlock()

            if !stillActive {
                createdBackend.stop()
                completion(false, 0, 0, "cancelled")
                return
            }
            var finalWidth = actualWidth
            var finalHeight = actualHeight
            if let upd = pendingUpdate,
               let applied = self.applyPendingBackendUpdate(
                   upd,
                   generation: activeGen,
                   backend: createdBackend
               ) {
                finalWidth = applied.width
                finalHeight = applied.height
            }
            completion(true, finalWidth, finalHeight, nil)
        }
    }

    private func makeBackend(
        generation activeGen: UInt64,
        allowWakeOnRetry: Bool,
        contentRetryTimeout: Double
    ) -> CaptureBackend {
        let frameHandler: (CVPixelBuffer, CMTime) -> Void = { [weak self] pixelBuffer, pts in
            self?.handleCapturedPixelBuffer(pixelBuffer, pts: pts, generation: activeGen)
        }

        if #available(macOS 12.3, *) {
            return SCKitCaptureBackend(
                queue: captureQueue,
                contentRetryTimeout: contentRetryTimeout,
                excludedWindowIDsProvider: { [weak self] in
                    self?.excludedWindowIDsProvider?() ?? []
                },
                onWakeDisplay: allowWakeOnRetry ? { [weak self] in
                    self?.powerController.wakeDisplay(minIntervalSec: 1.0)
                } : nil,
                onUnexpectedStop: { [weak self] error in
                    self?.handleBackendUnexpectedStop(error, generation: activeGen)
                },
                onPixelBuffer: frameHandler
            )
        } else {
            return CGDisplayStreamCaptureBackend(queue: captureQueue, onPixelBuffer: frameHandler)
        }
    }

    private func stopCaptureIfGeneration(_ gen: UInt64) {
        stateLock.lock()
        guard generation == gen else {
            stateLock.unlock()
            return
        }
        generation &+= 1
        let oldBackend = backend
        let oldEncoder = encoder
        backend = nil
        encoder = nil
        config = nil
        onEncodedFrame = nil
        needsRecovery = false
        recoveryInFlight = false
        recoveryAttempt = 0
        pendingWakeRecovery = false
        lastInputWakeCheckUptimeNs = 0
        powerController.setPreventDisplaySleep(false)
        stateLock.unlock()

        oldBackend?.stop()
        oldEncoder?.invalidate()
    }

    // MARK: - Stream Recovery & Power/Session Observers

    private func registerPowerAndSessionObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification,
        ]
        for name in wakeNames {
            let token = wsCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.handleSystemScreenAvailable()
            }
            workspaceObservers.append(token)
        }

        let distCenter = DistributedNotificationCenter.default()
        let unlockToken = distCenter.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleSystemScreenAvailable()
        }
        distributedObservers.append(unlockToken)
    }

    private func unregisterPowerAndSessionObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()

        let distCenter = DistributedNotificationCenter.default()
        for token in distributedObservers {
            distCenter.removeObserver(token)
        }
        distributedObservers.removeAll()
    }

    private func handleBackendUnexpectedStop(_ error: Error, generation activeGen: UInt64) {
        if #available(macOS 12.3, *) {
            let nsError = error as NSError
            if nsError.domain == SCStreamErrorDomain &&
                (nsError.code == SCStreamError.userStopped.rawValue ||
                 nsError.code == SCStreamError.userDeclined.rawValue) {
                return
            }
        }
        guard CGPreflightScreenCaptureAccess() else { return }

        stateLock.lock()
        guard self.generation == activeGen, let currentConfig = self.config, self.onEncodedFrame != nil else {
            stateLock.unlock()
            return
        }
        self.needsRecovery = true
        let displayId = currentConfig.displayId
        let canSchedule = !self.recoveryInFlight && self.recoveryAttempt < Self.recoveryRetryDelaysSec.count
        stateLock.unlock()

        guard canSchedule, !DisplayCatalog.needsWake(for: displayId) else { return }

        var scheduleDelay: Double? = nil
        stateLock.lock()
        if self.generation == activeGen &&
            self.needsRecovery &&
            !self.recoveryInFlight &&
            self.config != nil &&
            self.onEncodedFrame != nil &&
            self.recoveryAttempt < Self.recoveryRetryDelaysSec.count {
            scheduleDelay = Self.recoveryRetryDelaysSec[self.recoveryAttempt]
            self.recoveryAttempt += 1
            self.recoveryInFlight = true
        }
        stateLock.unlock()

        if let delay = scheduleDelay {
            captureQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.performRecovery(generation: activeGen)
            }
        }
    }

    private func handleSystemScreenAvailable() {
        stateLock.lock()
        guard self.needsRecovery, self.config != nil, self.onEncodedFrame != nil else {
            stateLock.unlock()
            return
        }
        self.recoveryAttempt = 0
        if self.recoveryInFlight {
            self.pendingWakeRecovery = true
            stateLock.unlock()
            return
        }
        let activeGen = self.generation
        self.pendingWakeRecovery = false
        self.recoveryInFlight = true
        stateLock.unlock()

        captureQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.performRecovery(generation: activeGen)
        }
    }

    private func triggerRecoveryIfNeeded(generation activeGen: UInt64) {
        stateLock.lock()
        guard self.generation == activeGen,
              self.needsRecovery,
              !self.recoveryInFlight,
              self.config != nil,
              self.onEncodedFrame != nil else {
            stateLock.unlock()
            return
        }
        self.recoveryAttempt = 0
        self.pendingWakeRecovery = false
        self.recoveryInFlight = true
        stateLock.unlock()

        performRecovery(generation: activeGen)
    }

    private func performRecovery(generation activeGen: UInt64) {
        guard CGPreflightScreenCaptureAccess() else {
            stateLock.lock()
            if self.generation == activeGen {
                self.recoveryInFlight = false
                self.pendingWakeRecovery = false
            }
            stateLock.unlock()
            return
        }

        stateLock.lock()
        guard self.generation == activeGen,
              self.needsRecovery,
              let startConfig = self.config,
              self.onEncodedFrame != nil else {
            if self.generation == activeGen {
                self.recoveryInFlight = false
                self.pendingWakeRecovery = false
            }
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let resolvedCGID = DisplayCatalog.resolveCGDisplayID(startConfig.displayId)
        let target = DisplayCatalog.computeTargetDimensions(
            cgDisplayID: resolvedCGID,
            maxWidth: startConfig.maxWidth,
            maxHeight: startConfig.maxHeight
        )
        let newBackend = makeBackend(
            generation: activeGen,
            allowWakeOnRetry: false,
            contentRetryTimeout: 2.5
        )

        stateLock.lock()
        guard self.generation == activeGen,
              self.needsRecovery,
              self.config != nil,
              self.onEncodedFrame != nil else {
            if self.generation == activeGen {
                self.recoveryInFlight = false
                self.pendingWakeRecovery = false
            }
            stateLock.unlock()
            return
        }
        let oldBackend = self.backend
        self.backend = newBackend
        stateLock.unlock()

        oldBackend?.stop()

        newBackend.start(
            cgDisplayID: resolvedCGID,
            maxWidth: startConfig.maxWidth,
            maxHeight: startConfig.maxHeight,
            width: target.width,
            height: target.height,
            fps: startConfig.fps
        ) { [weak self] finalCGID, actualWidth, actualHeight, error in
            guard let self = self else {
                newBackend.stop()
                return
            }

            var retryDelay: Double? = nil
            var pendingWakeRetry = false
            var displayIdToCheck: Int? = nil
            var encoderToKeyFrame: H264Encoder? = nil
            var shouldStopNewBackend = false
            var pendingUpdate: (cgID: CGDirectDisplayID, maxW: Int, maxH: Int, fps: Int)? = nil

            self.stateLock.lock()
            if self.generation != activeGen || self.backend !== newBackend {
                shouldStopNewBackend = true
            } else if error == nil {
                self.needsRecovery = false
                self.recoveryInFlight = false
                self.recoveryAttempt = 0
                self.pendingWakeRecovery = false
                if var cfg = self.config {
                    cfg.cgDisplayID = finalCGID
                    cfg.targetWidth = actualWidth
                    cfg.targetHeight = actualHeight
                    self.config = cfg
                    if cfg.maxWidth != startConfig.maxWidth ||
                        cfg.maxHeight != startConfig.maxHeight ||
                        cfg.fps != startConfig.fps {
                        pendingUpdate = (finalCGID, cfg.maxWidth, cfg.maxHeight, cfg.fps)
                    }
                }
                encoderToKeyFrame = self.encoder
            } else if self.needsRecovery && self.pendingWakeRecovery {
                self.pendingWakeRecovery = false
                pendingWakeRetry = true
            } else {
                self.recoveryInFlight = false
                if self.needsRecovery,
                   let cfg = self.config,
                   self.recoveryAttempt < Self.recoveryRetryDelaysSec.count {
                    displayIdToCheck = cfg.displayId
                }
            }
            self.stateLock.unlock()

            if shouldStopNewBackend {
                newBackend.stop()
                return
            }
            if let upd = pendingUpdate {
                _ = self.applyPendingBackendUpdate(
                    upd,
                    generation: activeGen,
                    backend: newBackend
                )
            }
            encoderToKeyFrame?.requestKeyFrame()
            if pendingWakeRetry {
                self.captureQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.performRecovery(generation: activeGen)
                }
                return
            }
            if let displayId = displayIdToCheck, !DisplayCatalog.needsWake(for: displayId) {
                self.stateLock.lock()
                if self.generation == activeGen &&
                    self.needsRecovery &&
                    !self.recoveryInFlight &&
                    self.config != nil &&
                    self.onEncodedFrame != nil &&
                    self.recoveryAttempt < Self.recoveryRetryDelaysSec.count {
                    retryDelay = Self.recoveryRetryDelaysSec[self.recoveryAttempt]
                    self.recoveryAttempt += 1
                    self.recoveryInFlight = true
                }
                self.stateLock.unlock()
            }
            if let delay = retryDelay {
                self.captureQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.performRecovery(generation: activeGen)
                }
            }
        }
    }

    private func applyPendingBackendUpdate(
        _ upd: (cgID: CGDirectDisplayID, maxW: Int, maxH: Int, fps: Int),
        generation activeGen: UInt64,
        backend targetBackend: CaptureBackend
    ) -> (width: Int, height: Int)? {
        let updatedTarget = DisplayCatalog.computeTargetDimensions(
            cgDisplayID: upd.cgID,
            maxWidth: upd.maxW,
            maxHeight: upd.maxH
        )
        stateLock.lock()
        let stillSame = (self.generation == activeGen && self.backend === targetBackend)
        if stillSame, var cfg = self.config {
            cfg.targetWidth = updatedTarget.width
            cfg.targetHeight = updatedTarget.height
            self.config = cfg
        }
        stateLock.unlock()
        guard stillSame else { return nil }
        targetBackend.update(
            cgDisplayID: upd.cgID,
            width: updatedTarget.width,
            height: updatedTarget.height,
            fps: upd.fps
        )
        return updatedTarget
    }

    private func handleCapturedPixelBuffer(_ pixelBuffer: CVPixelBuffer, pts: CMTime, generation activeGen: UInt64) {
        let pbWidth = max(2, CVPixelBufferGetWidth(pixelBuffer) & ~1)
        let pbHeight = max(2, CVPixelBufferGetHeight(pixelBuffer) & ~1)

        stateLock.lock()
        guard self.generation == activeGen, let currentConfig = self.config else {
            stateLock.unlock()
            return
        }

        var activeEncoder = self.encoder
        var oldEncoderToDispose: H264Encoder? = nil

        if activeEncoder == nil || activeEncoder!.width != pbWidth || activeEncoder!.height != pbHeight {
            if let cb = self.onEncodedFrame,
               let recreated = H264Encoder(
                   width: pbWidth,
                   height: pbHeight,
                   fps: currentConfig.fps,
                   bitrateKbps: currentConfig.bitrateKbps,
                   onEncodedFrame: cb
               ) {
                oldEncoderToDispose = activeEncoder
                self.encoder = recreated
                activeEncoder = recreated
            }
        }
        stateLock.unlock()

        oldEncoderToDispose?.invalidate()
        activeEncoder?.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
    }
}

// MARK: - Capture Backends

private protocol CaptureBackend: AnyObject {
    func start(
        cgDisplayID: CGDirectDisplayID,
        maxWidth: Int,
        maxHeight: Int,
        width: Int,
        height: Int,
        fps: Int,
        completion: @escaping (_ resolvedCGDisplayID: CGDirectDisplayID, _ actualWidth: Int, _ actualHeight: Int, _ error: String?) -> Void
    )
    func update(cgDisplayID: CGDirectDisplayID, width: Int, height: Int, fps: Int)
    func updateExcludedWindows(cgDisplayID: CGDirectDisplayID, completion: (() -> Void)?)
    func stop()
}

@available(macOS 12.3, *)
private final class SCKitCaptureBackend: NSObject, CaptureBackend, SCStreamOutput, SCStreamDelegate {
    private static let contentRetryIntervalSec: Double = 0.25
    private static let startRetryIntervalSec: Double = 0.30

    private let queue: DispatchQueue
    private let contentRetryTimeout: Double
    private let excludedWindowIDsProvider: (() -> Set<CGWindowID>)?
    private let onWakeDisplay: (() -> Void)?
    private let onUnexpectedStop: ((Error) -> Void)?
    private let onPixelBuffer: (CVPixelBuffer, CMTime) -> Void
    private let lock = NSLock()
    private var stream: SCStream?
    private var started: Bool = false
    private var stopped: Bool = false

    init(
        queue: DispatchQueue,
        contentRetryTimeout: Double,
        excludedWindowIDsProvider: (() -> Set<CGWindowID>)?,
        onWakeDisplay: (() -> Void)?,
        onUnexpectedStop: ((Error) -> Void)?,
        onPixelBuffer: @escaping (CVPixelBuffer, CMTime) -> Void
    ) {
        self.queue = queue
        self.contentRetryTimeout = contentRetryTimeout
        self.excludedWindowIDsProvider = excludedWindowIDsProvider
        self.onWakeDisplay = onWakeDisplay
        self.onUnexpectedStop = onUnexpectedStop
        self.onPixelBuffer = onPixelBuffer
        super.init()
    }

    func start(
        cgDisplayID: CGDirectDisplayID,
        maxWidth: Int,
        maxHeight: Int,
        width: Int,
        height: Int,
        fps: Int,
        completion: @escaping (_ resolvedCGDisplayID: CGDirectDisplayID, _ actualWidth: Int, _ actualHeight: Int, _ error: String?) -> Void
    ) {
        let completionLock = NSLock()
        var completed = false
        let completeOnce: (CGDirectDisplayID, Int, Int, String?) -> Void = { resolvedID, outW, outH, err in
            completionLock.lock()
            let shouldInvoke = !completed
            completed = true
            completionLock.unlock()
            if shouldInvoke {
                completion(resolvedID, outW, outH, err)
            }
        }

        let deadline = DispatchTime.now() + contentRetryTimeout
        attemptFetch(
            cgDisplayID: cgDisplayID,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            width: width,
            height: height,
            fps: fps,
            deadline: deadline,
            startRetriesRemaining: 2,
            completeOnce: completeOnce
        )
    }

    private func attemptFetch(
        cgDisplayID: CGDirectDisplayID,
        maxWidth: Int,
        maxHeight: Int,
        width: Int,
        height: Int,
        fps: Int,
        deadline: DispatchTime,
        startRetriesRemaining: Int,
        completeOnce: @escaping (CGDirectDisplayID, Int, Int, String?) -> Void
    ) {
        if isStopped() {
            completeOnce(cgDisplayID, width, height, "cancelled")
            return
        }

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            guard let self = self else {
                completeOnce(cgDisplayID, width, height, "cancelled")
                return
            }
            if self.isStopped() {
                completeOnce(cgDisplayID, width, height, "cancelled")
                return
            }

            if let error = error {
                if self.isRetryableContentError(error) && DispatchTime.now() < deadline {
                    self.onWakeDisplay?()
                    self.queue.asyncAfter(deadline: .now() + Self.contentRetryIntervalSec) { [weak self] in
                        guard let self = self else {
                            completeOnce(cgDisplayID, width, height, "cancelled")
                            return
                        }
                        self.attemptFetch(
                            cgDisplayID: cgDisplayID,
                            maxWidth: maxWidth,
                            maxHeight: maxHeight,
                            width: width,
                            height: height,
                            fps: fps,
                            deadline: deadline,
                            startRetriesRemaining: startRetriesRemaining,
                            completeOnce: completeOnce
                        )
                    }
                    return
                }
                completeOnce(cgDisplayID, width, height, "sckit_content_error: \(error.localizedDescription)")
                return
            }

            guard let content = content, !content.displays.isEmpty else {
                if DispatchTime.now() < deadline {
                    self.onWakeDisplay?()
                    self.queue.asyncAfter(deadline: .now() + Self.contentRetryIntervalSec) { [weak self] in
                        guard let self = self else {
                            completeOnce(cgDisplayID, width, height, "cancelled")
                            return
                        }
                        self.attemptFetch(
                            cgDisplayID: cgDisplayID,
                            maxWidth: maxWidth,
                            maxHeight: maxHeight,
                            width: width,
                            height: height,
                            fps: fps,
                            deadline: deadline,
                            startRetriesRemaining: startRetriesRemaining,
                            completeOnce: completeOnce
                        )
                    }
                    return
                }
                completeOnce(cgDisplayID, width, height, "no_displays_found")
                return
            }

            let scDisplay = content.displays.first(where: { $0.displayID == cgDisplayID }) ?? content.displays[0]
            let resolvedTarget = DisplayCatalog.computeTargetDimensions(
                cgDisplayID: scDisplay.displayID,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                fallbackLogicalWidth: scDisplay.width,
                fallbackLogicalHeight: scDisplay.height
            )

            let excludedIDs = self.excludedWindowIDsProvider?() ?? []
            let excludedWindows = excludedIDs.isEmpty
                ? []
                : content.windows.filter { excludedIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            let streamConfig = self.makeStreamConfiguration(
                width: resolvedTarget.width,
                height: resolvedTarget.height,
                fps: fps
            )

            let newStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
            do {
                try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
            } catch {
                completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "sckit_add_output_failed: \(error.localizedDescription)")
                return
            }

            self.lock.lock()
            if self.stopped {
                self.lock.unlock()
                completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "cancelled")
                return
            }
            self.stream = newStream
            self.started = false
            self.lock.unlock()

            newStream.startCapture { [weak self] startError in
                guard let self = self else {
                    if startError == nil {
                        newStream.stopCapture { _ in }
                    }
                    completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "cancelled")
                    return
                }
                if let startError = startError {
                    self.lock.lock()
                    let wasStopped = self.stopped
                    if self.stream === newStream {
                        self.stream = nil
                        self.started = false
                    }
                    self.lock.unlock()

                    if wasStopped {
                        completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "cancelled")
                        return
                    }
                    if startRetriesRemaining > 0 && self.isRetryableStartError(startError) && DispatchTime.now() < deadline {
                        self.onWakeDisplay?()
                        self.queue.asyncAfter(deadline: .now() + Self.startRetryIntervalSec) { [weak self] in
                            guard let self = self else {
                                completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "cancelled")
                                return
                            }
                            self.attemptFetch(
                                cgDisplayID: cgDisplayID,
                                maxWidth: maxWidth,
                                maxHeight: maxHeight,
                                width: width,
                                height: height,
                                fps: fps,
                                deadline: deadline,
                                startRetriesRemaining: startRetriesRemaining - 1,
                                completeOnce: completeOnce
                            )
                        }
                        return
                    }
                    completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "sckit_start_failed: \(startError.localizedDescription)")
                } else {
                    self.lock.lock()
                    let stillActive = !self.stopped && self.stream === newStream
                    if stillActive {
                        self.started = true
                    }
                    self.lock.unlock()

                    if !stillActive {
                        newStream.stopCapture { _ in }
                        completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, "cancelled")
                        return
                    }
                    completeOnce(scDisplay.displayID, resolvedTarget.width, resolvedTarget.height, nil)
                }
            }
        }
    }

    private func isStopped() -> Bool {
        lock.lock()
        let result = stopped
        lock.unlock()
        return result
    }

    private func isRetryableContentError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamErrorDomain else { return false }
        return nsError.code == SCStreamError.noDisplayList.rawValue ||
            nsError.code == SCStreamError.noCaptureSource.rawValue
    }

    private func isRetryableStartError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamErrorDomain else { return false }
        if nsError.code == SCStreamError.failedToStart.rawValue ||
            nsError.code == SCStreamError.noDisplayList.rawValue ||
            nsError.code == SCStreamError.noCaptureSource.rawValue {
            return true
        }
        if #available(macOS 15.0, *), nsError.code == SCStreamError.systemStoppedStream.rawValue {
            return true
        }
        return false
    }

    func update(cgDisplayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) {
        lock.lock()
        let activeStream = stream
        let wasStarted = started
        let wasStopped = stopped
        lock.unlock()
        guard !wasStopped, wasStarted, let activeStream = activeStream else { return }

        let newConfig = makeStreamConfiguration(width: width, height: height, fps: fps)
        activeStream.updateConfiguration(newConfig) { _ in }
    }

    func updateExcludedWindows(cgDisplayID: CGDirectDisplayID, completion: (() -> Void)?) {
        lock.lock()
        let activeStream = stream
        let wasStarted = started
        let wasStopped = stopped
        lock.unlock()
        guard !wasStopped, wasStarted, let activeStream = activeStream else {
            completion?()
            return
        }

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, _ in
            guard let self = self, !self.isStopped(), let content = content, !content.displays.isEmpty else {
                completion?()
                return
            }
            let scDisplay = content.displays.first(where: { $0.displayID == cgDisplayID }) ?? content.displays[0]
            let excludedIDs = self.excludedWindowIDsProvider?() ?? []
            let excludedWindows = excludedIDs.isEmpty
                ? []
                : content.windows.filter { excludedIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            activeStream.updateContentFilter(filter) { _ in
                completion?()
            }
        }
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        started = false
        let activeStream = stream
        stream = nil
        lock.unlock()

        activeStream?.stopCapture { _ in }
    }

    private func makeStreamConfiguration(width: Int, height: Int, fps: Int) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        cfg.width = max(2, width & ~1)
        cfg.height = max(2, height & ~1)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.showsCursor = true
        cfg.queueDepth = 3
        cfg.scalesToFit = true
        return cfg
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }

        // Only forward complete screen frames (skip idle/blank/suspended status notifications).
        if let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let attachments = attachmentsArray.first,
           let statusRaw = attachments[.status] as? Int,
           let frameStatus = SCFrameStatus(rawValue: statusRaw),
           frameStatus != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        onPixelBuffer(pixelBuffer, pts)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        var shouldNotify = false
        lock.lock()
        if self.stream === stream {
            self.stream = nil
            shouldNotify = !self.stopped && self.started
            self.started = false
        }
        lock.unlock()

        if shouldNotify {
            onUnexpectedStop?(error)
        }
    }
}

/// Fallback capture backend for macOS 12.0–12.2 using `CGDisplayStream`.
private final class CGDisplayStreamCaptureBackend: CaptureBackend {
    private let queue: DispatchQueue
    private let onPixelBuffer: (CVPixelBuffer, CMTime) -> Void
    private let lock = NSLock()
    private var displayStream: CGDisplayStream?
    private var stopped: Bool = false

    init(queue: DispatchQueue, onPixelBuffer: @escaping (CVPixelBuffer, CMTime) -> Void) {
        self.queue = queue
        self.onPixelBuffer = onPixelBuffer
    }

    func start(
        cgDisplayID: CGDirectDisplayID,
        maxWidth: Int,
        maxHeight: Int,
        width: Int,
        height: Int,
        fps: Int,
        completion: @escaping (_ resolvedCGDisplayID: CGDirectDisplayID, _ actualWidth: Int, _ actualHeight: Int, _ error: String?) -> Void
    ) {
        lock.lock()
        stopped = false
        let oldStream = displayStream
        displayStream = nil
        lock.unlock()
        oldStream?.stop()

        let evenW = max(2, width & ~1)
        let evenH = max(2, height & ~1)
        let props: [CFString: Any] = [
            CGDisplayStream.showCursor: kCFBooleanTrue!,
            CGDisplayStream.minimumFrameTime: 1.0 / Double(max(1, fps)),
            CGDisplayStream.queueDepth: 3,
        ]

        guard let stream = CGDisplayStream(
            dispatchQueueDisplay: cgDisplayID,
            outputWidth: evenW,
            outputHeight: evenH,
            pixelFormat: Int32(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            properties: props as CFDictionary,
            queue: queue,
            handler: { [weak self] status, displayTime, frameSurface, _ in
                guard let self = self, status == .frameComplete, let surface = frameSurface else { return }
                IOSurfaceIncrementUseCount(surface)
                var pbUnmanaged: Unmanaged<CVPixelBuffer>?
                let cvStatus = CVPixelBufferCreateWithIOSurface(
                    kCFAllocatorDefault,
                    surface,
                    nil,
                    &pbUnmanaged
                )
                IOSurfaceDecrementUseCount(surface)
                guard cvStatus == kCVReturnSuccess, let pb = pbUnmanaged?.takeRetainedValue() else {
                    return
                }
                let pts = CMTime(value: Int64(displayTime / 1_000_000), timescale: 1000)
                self.onPixelBuffer(pb, pts)
            }
        ) else {
            completion(cgDisplayID, evenW, evenH, "cgdisplaystream_create_failed")
            return
        }

        let startError = stream.start()
        guard startError == .success else {
            completion(cgDisplayID, evenW, evenH, "cgdisplaystream_start_failed: \(startError.rawValue)")
            return
        }

        lock.lock()
        if stopped {
            lock.unlock()
            stream.stop()
            completion(cgDisplayID, evenW, evenH, "cancelled")
            return
        }
        displayStream = stream
        lock.unlock()

        completion(cgDisplayID, evenW, evenH, nil)
    }

    func update(cgDisplayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) {
        start(
            cgDisplayID: cgDisplayID,
            maxWidth: width,
            maxHeight: height,
            width: width,
            height: height,
            fps: fps
        ) { _, _, _, _ in }
    }

    func updateExcludedWindows(cgDisplayID: CGDirectDisplayID, completion: (() -> Void)?) {
        completion?()
    }

    func stop() {
        lock.lock()
        stopped = true
        let active = displayStream
        displayStream = nil
        lock.unlock()
        active?.stop()
    }
}
