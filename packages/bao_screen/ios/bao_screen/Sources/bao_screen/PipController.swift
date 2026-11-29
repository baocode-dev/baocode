import AVFoundation
import AVKit
import CoreMedia
import Foundation
import UIKit

/// Invisible 1x1 host view backed by `AVSampleBufferDisplayLayer` required by
/// `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)`.
private final class SampleBufferDisplayView: UIView {
    override class var layerClass: AnyClass {
        return AVSampleBufferDisplayLayer.self
    }

    var displayLayer: AVSampleBufferDisplayLayer {
        return layer as! AVSampleBufferDisplayLayer
    }
}

/// Manages iOS 15.0+ Picture-in-Picture (`AVPictureInPictureController`) for a live H.264
/// remote desktop viewer stream, backed by `AVSampleBufferDisplayLayer`.
final class PipController: NSObject,
    AVPictureInPictureControllerDelegate,
    AVPictureInPictureSampleBufferPlaybackDelegate
{
    typealias EventCallback = (_ viewerId: Int, _ state: String, _ error: String?) -> Void

    let viewerId: Int
    private let onEvent: EventCallback

    private let stateLock = NSLock()
    private var _isPipActive: Bool = false
    private var _autoOnBackground: Bool = false
    private var _pendingStart: Bool = false
    private var _isDisposed: Bool = false
    private var _needsIdr: Bool = true
    private var _lastFormatDescription: CMVideoFormatDescription?
    private var _audioSessionActive: Bool = false

    // Main-thread owned UIKit / AVKit objects.
    private var hostView: SampleBufferDisplayView?
    private var pipController: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var pendingStartWorkItem: DispatchWorkItem?

    /// Cached IDR snapshot provided by `H264VideoDecoder` so PiP can start instantaneously
    /// even while the remote desktop is static (0 fps).
    var cachedIdrProvider: (() -> (formatDescription: CMVideoFormatDescription, avccData: Data)?)?

    init(viewerId: Int, onEvent: @escaping EventCallback) {
        self.viewerId = viewerId
        self.onEvent = onEvent
        super.init()
    }

    deinit {
        dispose()
    }

    static var isSupported: Bool {
        return AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// True whenever `H264VideoDecoder` should mirror incoming H.264 frames into
    /// `AVSampleBufferDisplayLayer`.
    var shouldEnqueueFrames: Bool {
        stateLock.lock()
        let active = !_isDisposed && (_isPipActive || _autoOnBackground || _pendingStart)
        stateLock.unlock()
        return active
    }

    // MARK: - Public Controls (called on main thread from MethodChannel)

    func startPip(autoOnBackground: Bool?) -> Bool {
        guard Self.isSupported else { return false }

        stateLock.lock()
        if _isDisposed {
            stateLock.unlock()
            return false
        }
        if let auto = autoOnBackground {
            _autoOnBackground = auto
        }
        let effectiveAuto = _autoOnBackground
        let alreadyActive = _isPipActive
        stateLock.unlock()

        if alreadyActive {
            runOnMain { [weak self] in
                self?.pipController?.canStartPictureInPictureAutomaticallyFromInline = effectiveAuto
            }
            return true
        }

        let startBlock = { [weak self] in
            guard let self = self else { return }
            self.activateAudioSession()
            guard let pip = self.ensurePipSetupOnMain(autoOnBackground: effectiveAuto) else {
                self.emitEvent(state: "failed", error: "pip_setup_failed")
                return
            }

            pip.canStartPictureInPictureAutomaticallyFromInline = effectiveAuto
            self.primeWithCachedIdrOnMain()
            pip.invalidatePlaybackState()

            if pip.isPictureInPictureActive {
                return
            }

            if pip.isPictureInPicturePossible {
                self.setPendingStart(false)
                pip.startPictureInPicture()
            } else {
                self.armPendingStartOnMain(pip: pip)
            }
        }

        if Thread.isMainThread {
            startBlock()
        } else {
            DispatchQueue.main.async(execute: startBlock)
        }
        return true
    }

    func stopPip() {
        runOnMain { [weak self] in
            guard let self = self else { return }
            self.cancelPendingStartOnMain()
            if let pip = self.pipController, pip.isPictureInPictureActive {
                pip.stopPictureInPicture()
            } else {
                self.stateLock.lock()
                let shouldDeactivate = !self._autoOnBackground
                self._isPipActive = false
                self.stateLock.unlock()
                if shouldDeactivate {
                    self.deactivateAudioSession()
                }
            }
        }
    }

    func setAutoOnBackground(_ enabled: Bool) {
        guard Self.isSupported else { return }

        stateLock.lock()
        if _isDisposed {
            stateLock.unlock()
            return
        }
        _autoOnBackground = enabled
        let active = _isPipActive
        stateLock.unlock()

        runOnMain { [weak self] in
            guard let self = self else { return }
            if enabled {
                self.activateAudioSession()
                if let pip = self.ensurePipSetupOnMain(autoOnBackground: true) {
                    pip.canStartPictureInPictureAutomaticallyFromInline = true
                    self.primeWithCachedIdrOnMain()
                    pip.invalidatePlaybackState()
                }
            } else {
                self.pipController?.canStartPictureInPictureAutomaticallyFromInline = false
                if !active {
                    self.deactivateAudioSession()
                }
            }
        }
    }

    /// Mirrors an incoming AVCC H.264 frame into `AVSampleBufferDisplayLayer`.
    /// Safe to call from `H264VideoDecoder`'s background decode queue.
    func enqueueFrame(
        formatDescription: CMVideoFormatDescription,
        avccData: Data,
        isIdr: Bool
    ) {
        guard shouldEnqueueFrames else { return }

        guard let sampleBuffer = H264SampleBufferBuilder.makeSampleBuffer(
            avccData: avccData,
            formatDescription: formatDescription,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            displayImmediately: true,
            isSync: isIdr
        ) else {
            return
        }

        runOnMain { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let disposed = self._isDisposed
            let lastDesc = self._lastFormatDescription
            var needsIdr = self._needsIdr
            self.stateLock.unlock()
            if disposed { return }

            guard let layer = self.hostView?.displayLayer else { return }

            if self.isDisplayLayerFailed(layer) {
                self.flushDisplayLayer(layer, removeImage: false)
                needsIdr = true
                self.stateLock.lock()
                self._needsIdr = true
                self.stateLock.unlock()
            }

            let formatChanged: Bool
            if let prev = lastDesc {
                formatChanged = !CMFormatDescriptionEqual(prev, otherFormatDescription: formatDescription)
            } else {
                formatChanged = true
            }

            if formatChanged {
                self.flushDisplayLayer(layer, removeImage: false)
                self.stateLock.lock()
                self._lastFormatDescription = formatDescription
                self._needsIdr = !isIdr
                self.stateLock.unlock()
                if !isIdr {
                    return
                }
                self.enqueueOnDisplayLayer(layer, sampleBuffer: sampleBuffer)
                self.pipController?.invalidatePlaybackState()
                return
            }

            if needsIdr {
                if !isIdr {
                    return
                }
                self.stateLock.lock()
                self._needsIdr = false
                self.stateLock.unlock()
            }

            self.enqueueOnDisplayLayer(layer, sampleBuffer: sampleBuffer)
        }
    }

    func dispose() {
        stateLock.lock()
        if _isDisposed {
            stateLock.unlock()
            return
        }
        _isDisposed = true
        _isPipActive = false
        _autoOnBackground = false
        _pendingStart = false
        _lastFormatDescription = nil
        let wasAudioActive = _audioSessionActive
        _audioSessionActive = false
        cachedIdrProvider = nil

        let work = pendingStartWorkItem
        pendingStartWorkItem = nil
        let obs = possibleObservation
        possibleObservation = nil
        let pip = pipController
        pipController = nil
        let view = hostView
        hostView = nil
        stateLock.unlock()

        work?.cancel()
        obs?.invalidate()

        let cleanup = {
            if let pip = pip {
                pip.canStartPictureInPictureAutomaticallyFromInline = false
                if pip.isPictureInPictureActive {
                    pip.stopPictureInPicture()
                }
                pip.delegate = nil
            }
            if let view = view {
                view.displayLayer.flushAndRemoveImage()
                view.removeFromSuperview()
            }
            if wasAudioActive {
                PipController.deactivateAudioSessionIfOwned()
            }
        }

        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    // MARK: - Setup & Priming (Main Thread)

    private func ensurePipSetupOnMain(autoOnBackground: Bool) -> AVPictureInPictureController? {
        assert(Thread.isMainThread)

        if let existing = pipController {
            ensureHostViewAttachedOnMain()
            return existing
        }

        let view = SampleBufferDisplayView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.backgroundColor = .clear
        view.alpha = 0.01
        view.isHidden = false
        view.isUserInteractionEnabled = false

        let layer = view.displayLayer
        layer.videoGravity = .resizeAspect
        configureTimebase(on: layer)

        stateLock.lock()
        if _isDisposed {
            stateLock.unlock()
            return nil
        }
        self.hostView = view
        stateLock.unlock()
        guard ensureHostViewAttachedOnMain() else {
            stateLock.lock()
            self.hostView = nil
            stateLock.unlock()
            return nil
        }

        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = autoOnBackground

        let observation = controller.observe(
            \.isPictureInPicturePossible,
            options: [.new]
        ) { [weak self] pip, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.stateLock.lock()
                let pending = self._pendingStart && !self._isDisposed
                self.stateLock.unlock()
                if pending && pip.isPictureInPicturePossible && !pip.isPictureInPictureActive {
                    self.cancelPendingStartOnMain()
                    pip.startPictureInPicture()
                }
            }
        }

        stateLock.lock()
        if _isDisposed {
            stateLock.unlock()
            observation.invalidate()
            controller.delegate = nil
            view.displayLayer.flushAndRemoveImage()
            view.removeFromSuperview()
            return nil
        }
        self.possibleObservation = observation
        self.pipController = controller
        stateLock.unlock()
        return controller
    }

    @discardableResult
    private func ensureHostViewAttachedOnMain() -> Bool {
        assert(Thread.isMainThread)
        guard let view = hostView else { return false }
        if view.window != nil {
            return true
        }
        guard let window = activeKeyWindowOnMain() else { return false }
        // Insert behind Flutter's view so it is in the live window hierarchy yet never intercepts touches.
        window.insertSubview(view, at: 0)
        view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        return true
    }

    private func activeKeyWindowOnMain() -> UIWindow? {
        assert(Thread.isMainThread)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foregroundScenes = scenes.filter {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }
        for scene in foregroundScenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) {
                return key
            }
            if let first = scene.windows.first {
                return first
            }
        }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) {
                return key
            }
            if let first = scene.windows.first {
                return first
            }
        }
        return nil
    }

    private func configureTimebase(on layer: AVSampleBufferDisplayLayer) {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )
        if status == noErr, let tb = timebase {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(tb, rate: 1.0)
            layer.controlTimebase = tb
        }
    }

    private func primeWithCachedIdrOnMain() {
        assert(Thread.isMainThread)
        guard let layer = hostView?.displayLayer else { return }
        guard let cached = cachedIdrProvider?() else { return }

        guard let sampleBuffer = H264SampleBufferBuilder.makeSampleBuffer(
            avccData: cached.avccData,
            formatDescription: cached.formatDescription,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            displayImmediately: true,
            isSync: true
        ) else {
            return
        }

        flushDisplayLayer(layer, removeImage: false)
        enqueueOnDisplayLayer(layer, sampleBuffer: sampleBuffer)

        stateLock.lock()
        _lastFormatDescription = cached.formatDescription
        _needsIdr = false
        stateLock.unlock()
    }

    private func armPendingStartOnMain(pip: AVPictureInPictureController) {
        assert(Thread.isMainThread)
        setPendingStart(true)
        pendingStartWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let stillPending = self._pendingStart && !self._isDisposed
            self._pendingStart = false
            self.stateLock.unlock()

            guard stillPending else { return }
            if pip.isPictureInPicturePossible && !pip.isPictureInPictureActive {
                pip.startPictureInPicture()
            } else if !pip.isPictureInPictureActive {
                self.emitEvent(state: "failed", error: "pip_not_possible")
            }
        }
        stateLock.lock()
        pendingStartWorkItem = workItem
        stateLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }

    private func cancelPendingStartOnMain() {
        assert(Thread.isMainThread)
        stateLock.lock()
        _pendingStart = false
        let work = pendingStartWorkItem
        pendingStartWorkItem = nil
        stateLock.unlock()
        work?.cancel()
    }

    private func setPendingStart(_ value: Bool) {
        stateLock.lock()
        _pendingStart = value
        stateLock.unlock()
    }

    private func isDisplayLayerFailed(_ layer: AVSampleBufferDisplayLayer) -> Bool {
        if #available(iOS 17.0, *) {
            return layer.sampleBufferRenderer.status == .failed
        } else {
            return layer.status == .failed
        }
    }

    private func enqueueOnDisplayLayer(_ layer: AVSampleBufferDisplayLayer, sampleBuffer: CMSampleBuffer) {
        if #available(iOS 17.0, *) {
            layer.sampleBufferRenderer.enqueue(sampleBuffer)
        } else {
            layer.enqueue(sampleBuffer)
        }
    }

    private func flushDisplayLayer(_ layer: AVSampleBufferDisplayLayer, removeImage: Bool) {
        if removeImage {
            layer.flushAndRemoveImage()
        } else {
            if #available(iOS 17.0, *) {
                layer.sampleBufferRenderer.flush()
            } else {
                layer.flush()
            }
        }
    }

    // MARK: - Audio Session

    private func activateAudioSession() {
        stateLock.lock()
        let alreadyActive = _audioSessionActive
        stateLock.unlock()
        if alreadyActive { return }

        let session = AVAudioSession.sharedInstance()
        // Do not clobber an active recording/speech audio session (e.g. speech_player / just_audio);
        // .playAndRecord and .playback/.spokenAudio already support PiP background playback.
        if session.category == .playAndRecord ||
            (session.category == .playback && session.mode == .spokenAudio) {
            return
        }

        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
            stateLock.lock()
            _audioSessionActive = true
            stateLock.unlock()
        } catch {
            // Non-fatal; PiP may still succeed if another audio session is active.
        }
    }

    private func deactivateAudioSession() {
        stateLock.lock()
        let wasActive = _audioSessionActive
        _audioSessionActive = false
        stateLock.unlock()
        guard wasActive else { return }

        Self.deactivateAudioSessionIfOwned()
    }

    private static func deactivateAudioSessionIfOwned() {
        let session = AVAudioSession.sharedInstance()
        guard session.category == .playback && session.mode == .moviePlayback else {
            return
        }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func emitEvent(state: String, error: String? = nil) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            self.onEvent(self.viewerId, state, error)
        }
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        // Live desktop stream stays playing.
        pictureInPictureController.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        return CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        return false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // No-op; AVSampleBufferDisplayLayer scales frames via resizeAspect.
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        cancelPendingStartOnMain()
        stateLock.lock()
        _isPipActive = true
        stateLock.unlock()
        primeWithCachedIdrOnMain()
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        stateLock.lock()
        _isPipActive = true
        stateLock.unlock()
        emitEvent(state: "started")
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        cancelPendingStartOnMain()
        stateLock.lock()
        _isPipActive = false
        let shouldDeactivate = !_autoOnBackground
        stateLock.unlock()
        if shouldDeactivate {
            deactivateAudioSession()
        }
        emitEvent(state: "failed", error: error.localizedDescription)
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        stateLock.lock()
        _isPipActive = false
        let shouldDeactivate = !_autoOnBackground
        stateLock.unlock()
        if shouldDeactivate {
            deactivateAudioSession()
        }
        emitEvent(state: "stopped")
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        emitEvent(state: "restored")
        completionHandler(true)
    }
}
