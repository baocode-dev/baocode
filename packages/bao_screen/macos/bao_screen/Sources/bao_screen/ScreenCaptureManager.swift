import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import ScreenCaptureKit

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
    static func activeCGDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        return Array(ids.prefix(Int(count)))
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
        return CGMainDisplayID()
    }

    static func listDisplays() -> [DisplayInfo] {
        let ids = activeCGDisplayIDs()
        let mainId = CGMainDisplayID()

        var screensById: [CGDirectDisplayID: NSScreen] = [:]
        var activeAppDisplayId: CGDirectDisplayID? = nil

        let inspectScreens = {
            for screen in NSScreen.screens {
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    screensById[CGDirectDisplayID(num.uint32Value)] = screen
                }
            }
            if let window = NSApp.mainWindow ?? NSApp.keyWindow,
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
        } else {
            effectiveActiveId = mainId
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
            return DisplayInfo(
                index: index,
                cgDisplayID: cgId,
                name: name,
                width: max(1, Int(bounds.size.width.rounded())),
                height: max(1, Int(bounds.size.height.rounded())),
                scale: scale,
                x: Int(bounds.origin.x.rounded()),
                y: Int(bounds.origin.y.rounded()),
                primary: cgId == mainId,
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
        maxHeight: Int
    ) -> (width: Int, height: Int) {
        let bounds = CGDisplayBounds(cgDisplayID)
        let scale = Double(computeScaleFallback(cgId: cgDisplayID, bounds: bounds))
        let nativeW = max(2.0, Double(bounds.size.width) * scale)
        let nativeH = max(2.0, Double(bounds.size.height) * scale)

        let capW = max(2.0, Double(maxWidth))
        let capH = max(2.0, Double(maxHeight))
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

    private let stateLock = NSLock()
    private let captureQueue = DispatchQueue(label: "dev.baocode.bao_screen.capture", qos: .userInteractive)
    private var config: CaptureConfig?
    private var encoder: H264Encoder?
    private var onEncodedFrame: ((Data) -> Void)?
    private var backend: CaptureBackend?
    private var generation: UInt64 = 0

    deinit {
        stopCapture()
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

        stopCapture()

        let cgDisplayID = DisplayCatalog.resolveCGDisplayID(displayId)
        let clampedMaxW = max(64, maxWidth)
        let clampedMaxH = max(64, maxHeight)
        let clampedFps = max(1, min(60, fps))
        let clampedBitrate = max(100, bitrateKbps)
        let target = DisplayCatalog.computeTargetDimensions(
            cgDisplayID: cgDisplayID,
            maxWidth: clampedMaxW,
            maxHeight: clampedMaxH
        )

        guard let newEncoder = H264Encoder(
            width: target.width,
            height: target.height,
            fps: clampedFps,
            bitrateKbps: clampedBitrate,
            onEncodedFrame: onEncodedFrame
        ) else {
            completion(false, 0, 0, "encoder_init_failed")
            return
        }

        let newConfig = CaptureConfig(
            displayId: displayId,
            cgDisplayID: cgDisplayID,
            maxWidth: clampedMaxW,
            maxHeight: clampedMaxH,
            targetWidth: target.width,
            targetHeight: target.height,
            fps: clampedFps,
            bitrateKbps: clampedBitrate
        )

        stateLock.lock()
        generation &+= 1
        let activeGen = generation
        self.config = newConfig
        self.encoder = newEncoder
        self.onEncodedFrame = onEncodedFrame
        stateLock.unlock()

        let frameHandler: (CVPixelBuffer, CMTime) -> Void = { [weak self] pixelBuffer, pts in
            self?.handleCapturedPixelBuffer(pixelBuffer, pts: pts, generation: activeGen)
        }

        let createdBackend: CaptureBackend
        if #available(macOS 12.3, *) {
            createdBackend = SCKitCaptureBackend(queue: captureQueue, onPixelBuffer: frameHandler)
        } else {
            createdBackend = CGDisplayStreamCaptureBackend(queue: captureQueue, onPixelBuffer: frameHandler)
        }

        stateLock.lock()
        if self.generation != activeGen {
            stateLock.unlock()
            newEncoder.invalidate()
            completion(false, 0, 0, "cancelled")
            return
        }
        self.backend = createdBackend
        stateLock.unlock()

        createdBackend.start(
            cgDisplayID: cgDisplayID,
            width: target.width,
            height: target.height,
            fps: clampedFps
        ) { [weak self] error in
            if let error = error {
                self?.stopCaptureIfGeneration(activeGen)
                completion(false, 0, 0, error)
            } else {
                completion(true, target.width, target.height, nil)
            }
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
        stateLock.unlock()

        oldBackend?.stop()
        oldEncoder?.invalidate()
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
        stateLock.unlock()

        oldBackend?.stop()
        oldEncoder?.invalidate()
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
        width: Int,
        height: Int,
        fps: Int,
        completion: @escaping (_ error: String?) -> Void
    )
    func update(cgDisplayID: CGDirectDisplayID, width: Int, height: Int, fps: Int)
    func stop()
}

@available(macOS 12.3, *)
private final class SCKitCaptureBackend: NSObject, CaptureBackend, SCStreamOutput, SCStreamDelegate {
    private let queue: DispatchQueue
    private let onPixelBuffer: (CVPixelBuffer, CMTime) -> Void
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped: Bool = false

    init(queue: DispatchQueue, onPixelBuffer: @escaping (CVPixelBuffer, CMTime) -> Void) {
        self.queue = queue
        self.onPixelBuffer = onPixelBuffer
        super.init()
    }

    func start(
        cgDisplayID: CGDirectDisplayID,
        width: Int,
        height: Int,
        fps: Int,
        completion: @escaping (_ error: String?) -> Void
    ) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self = self else {
                completion("cancelled")
                return
            }

            self.lock.lock()
            let wasStopped = self.stopped
            self.lock.unlock()
            if wasStopped {
                completion("cancelled")
                return
            }

            if let error = error {
                completion("sckit_content_error: \(error.localizedDescription)")
                return
            }
            guard let content = content, !content.displays.isEmpty else {
                completion("no_displays_found")
                return
            }

            let scDisplay = content.displays.first(where: { $0.displayID == cgDisplayID }) ?? content.displays[0]
            let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
            let streamConfig = self.makeStreamConfiguration(width: width, height: height, fps: fps)

            let newStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
            do {
                try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
            } catch {
                completion("sckit_add_output_failed: \(error.localizedDescription)")
                return
            }

            self.lock.lock()
            if self.stopped {
                self.lock.unlock()
                completion("cancelled")
                return
            }
            self.stream = newStream
            self.lock.unlock()

            newStream.startCapture { startError in
                if let startError = startError {
                    completion("sckit_start_failed: \(startError.localizedDescription)")
                } else {
                    completion(nil)
                }
            }
        }
    }

    func update(cgDisplayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) {
        lock.lock()
        let activeStream = stream
        let wasStopped = stopped
        lock.unlock()
        guard !wasStopped, let activeStream = activeStream else { return }

        let newConfig = makeStreamConfiguration(width: width, height: height, fps: fps)
        activeStream.updateConfiguration(newConfig) { _ in }
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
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
        lock.lock()
        if self.stream === stream {
            self.stream = nil
        }
        lock.unlock()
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
        width: Int,
        height: Int,
        fps: Int,
        completion: @escaping (_ error: String?) -> Void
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
            completion("cgdisplaystream_create_failed")
            return
        }

        let startError = stream.start()
        guard startError == .success else {
            completion("cgdisplaystream_start_failed: \(startError.rawValue)")
            return
        }

        lock.lock()
        if stopped {
            lock.unlock()
            stream.stop()
            completion("cancelled")
            return
        }
        displayStream = stream
        lock.unlock()

        completion(nil)
    }

    func update(cgDisplayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) {
        start(cgDisplayID: cgDisplayID, width: width, height: height, fps: fps) { _ in }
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
