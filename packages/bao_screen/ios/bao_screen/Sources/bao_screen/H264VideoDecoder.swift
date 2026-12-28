import CoreMedia
import CoreVideo
import Flutter
import Foundation
import VideoToolbox

/// Shared AVCC `CMSampleBuffer` builder used by both `VTDecompressionSession` and
/// `AVSampleBufferDisplayLayer` (iOS PiP).
enum H264SampleBufferBuilder {
    static func packAVCC(sliceNals: [Data]) -> Data? {
        var totalSize = 0
        for nal in sliceNals {
            totalSize += 4 + nal.count
        }
        guard totalSize > 4 else { return nil }

        var avccData = Data(capacity: totalSize)
        for nal in sliceNals {
            var beLen = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &beLen) { avccData.append(contentsOf: $0) }
            avccData.append(nal)
        }
        return avccData
    }

    static func makeSampleBuffer(
        avccData: Data,
        formatDescription: CMVideoFormatDescription,
        presentationTimeStamp: CMTime,
        displayImmediately: Bool,
        isSync: Bool
    ) -> CMSampleBuffer? {
        let totalSize = avccData.count
        guard totalSize > 4 else { return nil }

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalSize,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalSize,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let block = blockBuffer else { return nil }

        let replaceStatus = avccData.withUnsafeBytes { rawBuf -> OSStatus in
            guard let src = rawBuf.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: src,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: totalSize
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        var sampleSize = totalSize
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else { return nil }

        if displayImmediately,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0,
           let rawDict = CFArrayGetValueAtIndex(attachments, 0) {
            let dict = Unmanaged<CFMutableDictionary>.fromOpaque(rawDict).takeUnretainedValue()
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            let notSyncValue: CFBoolean = isSync ? kCFBooleanFalse : kCFBooleanTrue
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(notSyncValue).toOpaque()
            )
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DependsOnOthers).toOpaque(),
                Unmanaged.passUnretained(notSyncValue).toOpaque()
            )
        }

        return sb
    }
}

/// Hardware-accelerated VideoToolbox H.264 decoder backed by a zero-copy Metal `FlutterTexture` (iOS),
/// with integrated live Picture-in-Picture (`PipController`) support.
///
/// Preserves the same `textureId` across SPS/PPS resolution changes (e.g. preview -> control upgrade)
/// and automatically recovers from iOS background session invalidation (`kVTInvalidSessionErr`).
final class H264VideoDecoder: NSObject, FlutterTexture {
    fileprivate final class CallbackBox {
        weak var owner: H264VideoDecoder?
        init(_ owner: H264VideoDecoder) {
            self.owner = owner
        }
    }

    let viewerId: Int
    private(set) var textureId: Int64 = -1
    let pipController: PipController

    private static let maxPendingFrames = 2

    private struct PendingFrame {
        let annexBData: Data
        let tsMs: UInt32
        let isIdr: Bool
    }

    private weak var textureRegistry: FlutterTextureRegistry?
    private let onNeedIdr: (() -> Void)?
    private let decodeQueue: DispatchQueue
    private let queueLock = NSLock()
    private var pendingFrames: [PendingFrame] = []
    private var drainScheduled: Bool = false
    private var droppedSinceKeyFrame: Bool = false

    private let pixelLock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var isDisposed: Bool = false

    private let idrCacheLock = NSLock()
    private var cachedIdrFormatDescription: CMVideoFormatDescription?
    private var cachedIdrAvccData: Data?

    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?
    private var callbackRefcon: Unmanaged<CallbackBox>?
    private var currentSps: Data?
    private var currentPps: Data?
    private var waitingForIdr: Bool = true

    init(
        viewerId: Int,
        textureRegistry: FlutterTextureRegistry,
        onPipEvent: @escaping PipController.EventCallback,
        onNeedIdr: (() -> Void)? = nil
    ) {
        self.viewerId = viewerId
        self.textureRegistry = textureRegistry
        self.onNeedIdr = onNeedIdr
        self.decodeQueue = DispatchQueue(
            label: "dev.baocode.bao_screen.decoder.\(viewerId)",
            qos: .userInteractive
        )
        self.pipController = PipController(viewerId: viewerId, onEvent: onPipEvent)
        super.init()

        self.pipController.cachedIdrProvider = { [weak self] in
            self?.snapshotCachedIdr()
        }
        self.textureId = textureRegistry.register(self)
    }

    deinit {
        tearDownSync()
    }

    // MARK: - FlutterTexture

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        pixelLock.lock()
        let buffer = latestPixelBuffer
        pixelLock.unlock()
        guard let pb = buffer else { return nil }
        return Unmanaged.passRetained(pb)
    }

    func onTextureUnregistered(_ texture: FlutterTexture) {
        pixelLock.lock()
        latestPixelBuffer = nil
        pixelLock.unlock()
    }

    // MARK: - PiP Controls

    func startPip(autoOnBackground: Bool?) -> Bool {
        return pipController.startPip(autoOnBackground: autoOnBackground)
    }

    func stopPip() {
        pipController.stopPip()
    }

    func setPipAutoOnBackground(_ enabled: Bool) {
        pipController.setAutoOnBackground(enabled)
    }

    private func snapshotCachedIdr() -> (formatDescription: CMVideoFormatDescription, avccData: Data)? {
        idrCacheLock.lock()
        let desc = cachedIdrFormatDescription
        let data = cachedIdrAvccData
        idrCacheLock.unlock()
        guard let d = desc, let bytes = data else { return nil }
        return (d, bytes)
    }

    // MARK: - Decode

    func decode(annexBData: Data, tsMs: UInt32) {
        pixelLock.lock()
        let disposed = isDisposed
        pixelLock.unlock()
        if disposed || annexBData.isEmpty { return }

        let isIdr = Self.containsIdrNal(annexBData)
        var shouldScheduleDrain = false

        queueLock.lock()
        if isIdr {
            // A fresh keyframe supersedes stale queued frames and resets drop gating.
            pendingFrames.removeAll(keepingCapacity: true)
            droppedSinceKeyFrame = false
            pendingFrames.append(PendingFrame(annexBData: annexBData, tsMs: tsMs, isIdr: true))
        } else if droppedSinceKeyFrame {
            queueLock.unlock()
            return
        } else if pendingFrames.count >= Self.maxPendingFrames {
            // Drop incoming non-keyframe when bounded queue is full and request IDR once.
            droppedSinceKeyFrame = true
            queueLock.unlock()
            onNeedIdr?()
            return
        } else {
            pendingFrames.append(PendingFrame(annexBData: annexBData, tsMs: tsMs, isIdr: false))
        }

        if !drainScheduled && !pendingFrames.isEmpty {
            drainScheduled = true
            shouldScheduleDrain = true
        }
        queueLock.unlock()

        if shouldScheduleDrain {
            decodeQueue.async { [weak self] in
                self?.drainPendingFramesOnQueue()
            }
        }
    }

    private func drainPendingFramesOnQueue() {
        while true {
            pixelLock.lock()
            let disposed = isDisposed
            pixelLock.unlock()
            if disposed {
                queueLock.lock()
                pendingFrames.removeAll()
                drainScheduled = false
                queueLock.unlock()
                return
            }

            queueLock.lock()
            if pendingFrames.isEmpty {
                drainScheduled = false
                queueLock.unlock()
                return
            }
            let frame = pendingFrames.removeFirst()
            queueLock.unlock()

            decodeOnQueue(annexBData: frame.annexBData, tsMs: frame.tsMs)
        }
    }

    private func clearPendingFrames() {
        queueLock.lock()
        pendingFrames.removeAll()
        droppedSinceKeyFrame = false
        drainScheduled = false
        queueLock.unlock()
    }

    /// Scans Annex-B start codes (`00 00 00 01` or `00 00 01`) to detect an IDR slice (NAL type 5)
    /// without allocating NAL unit copies on the caller thread.
    static func containsIdrNal(_ data: Data) -> Bool {
        let count = data.count
        guard count >= 4 else { return false }
        return data.withUnsafeBytes { rawBuf in
            guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return false }
            var i = 0
            while i + 3 < count {
                if bytes[i] == 0x00 && bytes[i + 1] == 0x00 {
                    if bytes[i + 2] == 0x01 {
                        if (bytes[i + 3] & 0x1F) == 5 { return true }
                        i += 4
                        continue
                    } else if i + 4 < count && bytes[i + 2] == 0x00 && bytes[i + 3] == 0x01 {
                        if (bytes[i + 4] & 0x1F) == 5 { return true }
                        i += 5
                        continue
                    }
                }
                i += 1
            }
            return false
        }
    }

    func dispose() {
        pixelLock.lock()
        if isDisposed {
            pixelLock.unlock()
            return
        }
        isDisposed = true
        latestPixelBuffer = nil
        pixelLock.unlock()

        clearPendingFrames()

        idrCacheLock.lock()
        cachedIdrFormatDescription = nil
        cachedIdrAvccData = nil
        idrCacheLock.unlock()

        pipController.dispose()

        let tid = textureId
        let registry = textureRegistry
        if tid >= 0 {
            if Thread.isMainThread {
                registry?.unregisterTexture(tid)
            } else {
                DispatchQueue.main.async {
                    registry?.unregisterTexture(tid)
                }
            }
        }

        decodeQueue.async { [weak self] in
            self?.invalidateSessionOnQueue(clearParams: true)
        }
    }

    private func tearDownSync() {
        pixelLock.lock()
        isDisposed = true
        latestPixelBuffer = nil
        pixelLock.unlock()

        clearPendingFrames()

        idrCacheLock.lock()
        cachedIdrFormatDescription = nil
        cachedIdrAvccData = nil
        idrCacheLock.unlock()

        pipController.dispose()
        invalidateSessionOnQueue(clearParams: true)
    }

    private func decodeOnQueue(annexBData: Data, tsMs: UInt32) {
        pixelLock.lock()
        let disposed = isDisposed
        pixelLock.unlock()
        if disposed || annexBData.isEmpty { return }

        let nalUnits = parseAnnexBNALUnits(annexBData)
        if nalUnits.isEmpty { return }

        var newSps: Data?
        var newPps: Data?
        var sliceNals: [Data] = []
        var hasIdr = false

        for nal in nalUnits {
            guard let firstByte = nal.first else { continue }
            let nalType = firstByte & 0x1F
            switch nalType {
            case 7:
                newSps = nal
            case 8:
                newPps = nal
            case 5:
                hasIdr = true
                sliceNals.append(nal)
            case 1:
                sliceNals.append(nal)
            default:
                break
            }
        }

        if let sps = newSps, let pps = newPps {
            let paramsChanged = (sps != currentSps) || (pps != currentPps)
            if paramsChanged || decompressionSession == nil || formatDescription == nil {
                reconfigureSessionOnQueue(sps: sps, pps: pps)
            }
        } else if decompressionSession == nil, let cachedSps = currentSps, let cachedPps = currentPps, hasIdr {
            reconfigureSessionOnQueue(sps: cachedSps, pps: cachedPps)
        }

        guard !sliceNals.isEmpty,
              let formatDesc = formatDescription,
              let avccData = H264SampleBufferBuilder.packAVCC(sliceNals: sliceNals) else {
            return
        }

        // Cache latest IDR frame so PiP can be primed immediately on demand (even when desktop is static).
        if hasIdr {
            idrCacheLock.lock()
            cachedIdrFormatDescription = formatDesc
            cachedIdrAvccData = avccData
            idrCacheLock.unlock()
        }

        // Feed live PiP display layer whenever PiP is active or armed for auto-PiP on background.
        if pipController.shouldEnqueueFrames {
            pipController.enqueueFrame(
                formatDescription: formatDesc,
                avccData: avccData,
                isIdr: hasIdr
            )
        }

        guard let session = decompressionSession else {
            return
        }

        if waitingForIdr {
            guard hasIdr else { return }
            waitingForIdr = false
        }

        let pts = CMTime(value: Int64(tsMs), timescale: 1000)
        guard let sampleBuffer = H264SampleBufferBuilder.makeSampleBuffer(
            avccData: avccData,
            formatDescription: formatDesc,
            presentationTimeStamp: pts,
            displayImmediately: false,
            isSync: hasIdr
        ) else {
            return
        }

        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &infoFlags
        )

        if decodeStatus == kVTInvalidSessionErr || decodeStatus == kVTVideoDecoderMalfunctionErr {
            // iOS invalidates hardware VideoToolbox sessions when the app backgrounds.
            // Recreate immediately if this frame is an IDR and we have SPS/PPS.
            let savedSps = currentSps
            let savedPps = currentPps
            invalidateSessionOnQueue(clearParams: false)
            if hasIdr, let sps = savedSps, let pps = savedPps {
                reconfigureSessionOnQueue(sps: sps, pps: pps)
                if let retrySession = decompressionSession, let retryDesc = formatDescription,
                   let retryBuffer = H264SampleBufferBuilder.makeSampleBuffer(
                       avccData: avccData,
                       formatDescription: retryDesc,
                       presentationTimeStamp: pts,
                       displayImmediately: false,
                       isSync: true
                   ) {
                    waitingForIdr = false
                    var retryFlags = VTDecodeInfoFlags()
                    _ = VTDecompressionSessionDecodeFrame(
                        retrySession,
                        sampleBuffer: retryBuffer,
                        flags: [._EnableAsynchronousDecompression],
                        frameRefcon: nil,
                        infoFlagsOut: &retryFlags
                    )
                }
            } else {
                onNeedIdr?()
            }
        }
    }

    private func reconfigureSessionOnQueue(sps: Data, pps: Data) {
        var newFormatDesc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return OSStatus(kCMFormatDescriptionError_InvalidParameter)
                }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { ptrBuf in
                    sizes.withUnsafeBufferPointer { sizeBuf in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: ptrBuf.baseAddress!,
                            parameterSetSizes: sizeBuf.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &newFormatDesc
                        )
                    }
                }
            }
        }
        guard status == noErr, let formatDesc = newFormatDesc else { return }

        if let existing = decompressionSession,
           VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: formatDesc) {
            formatDescription = formatDesc
            currentSps = sps
            currentPps = pps
            return
        }

        invalidateSessionOnQueue(clearParams: false)

        let destAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: kCFBooleanTrue!,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]

        let box = CallbackBox(self)
        let retained = Unmanaged.passRetained(box)
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: iosH264DecoderOutputCallback,
            decompressionOutputRefCon: retained.toOpaque()
        )

        var newSession: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: nil,
            imageBufferAttributes: destAttrs as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &newSession
        )

        guard createStatus == noErr, let vtSession = newSession else {
            retained.release()
            // Still keep formatDescription & SPS/PPS so PiP (AVSampleBufferDisplayLayer)
            // continues receiving frames even while VTDecompressionSession is unavailable in background!
            self.formatDescription = formatDesc
            self.currentSps = sps
            self.currentPps = pps
            return
        }

        VTSessionSetProperty(vtSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)

        self.formatDescription = formatDesc
        self.decompressionSession = vtSession
        self.callbackRefcon = retained
        self.currentSps = sps
        self.currentPps = pps
        self.waitingForIdr = true
    }

    private func invalidateSessionOnQueue(clearParams: Bool) {
        if let vtSession = decompressionSession {
            VTDecompressionSessionWaitForAsynchronousFrames(vtSession)
            VTDecompressionSessionInvalidate(vtSession)
            decompressionSession = nil
        }
        callbackRefcon?.release()
        callbackRefcon = nil
        if clearParams {
            formatDescription = nil
            currentSps = nil
            currentPps = nil
        }
        waitingForIdr = true
    }

    fileprivate func handleDecodedPixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        pixelLock.lock()
        if isDisposed {
            pixelLock.unlock()
            return
        }
        latestPixelBuffer = pixelBuffer
        pixelLock.unlock()

        let tid = textureId
        guard tid >= 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pixelLock.lock()
            let disposed = self.isDisposed
            self.pixelLock.unlock()
            if !disposed {
                self.textureRegistry?.textureFrameAvailable(tid)
            }
        }
    }
}

private func iosH264DecoderOutputCallback(
    decompressionOutputRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTDecodeInfoFlags,
    imageBuffer: CVImageBuffer?,
    presentationTimeStamp: CMTime,
    presentationDuration: CMTime
) {
    guard status == noErr,
          !infoFlags.contains(.frameDropped),
          let refcon = decompressionOutputRefCon,
          let pixelBuffer = imageBuffer else {
        return
    }
    let box = Unmanaged<H264VideoDecoder.CallbackBox>.fromOpaque(refcon).takeUnretainedValue()
    box.owner?.handleDecodedPixelBuffer(pixelBuffer)
}

/// Splits an Annex-B byte stream (`00 00 00 01` or `00 00 01` start codes) into raw NAL unit payloads.
func parseAnnexBNALUnits(_ data: Data) -> [Data] {
    let count = data.count
    guard count >= 4 else { return [] }

    var nalRanges: [(start: Int, end: Int)] = []
    data.withUnsafeBytes { rawBuf in
        guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
        var i = 0
        var currentNalStart: Int? = nil

        while i < count {
            if i + 3 < count && bytes[i] == 0x00 && bytes[i + 1] == 0x00 && bytes[i + 2] == 0x00 && bytes[i + 3] == 0x01 {
                if let start = currentNalStart, i > start {
                    nalRanges.append((start, i))
                }
                i += 4
                currentNalStart = i
            } else if i + 2 < count && bytes[i] == 0x00 && bytes[i + 1] == 0x00 && bytes[i + 2] == 0x01 {
                if let start = currentNalStart, i > start {
                    nalRanges.append((start, i))
                }
                i += 3
                currentNalStart = i
            } else {
                i += 1
            }
        }

        if let start = currentNalStart, count > start {
            nalRanges.append((start, count))
        }
    }

    return nalRanges.compactMap { range in
        guard range.end > range.start else { return nil }
        return data.subdata(in: range.start..<range.end)
    }
}
