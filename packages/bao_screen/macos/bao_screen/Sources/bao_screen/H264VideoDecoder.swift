import CoreMedia
import CoreVideo
import FlutterMacOS
import Foundation
import VideoToolbox

/// Hardware-accelerated VideoToolbox H.264 decoder backed by a zero-copy `FlutterTexture` (macOS viewer).
///
/// Preserves the same `textureId` across SPS/PPS resolution changes (e.g. preview -> control upgrade).
final class H264VideoDecoder: NSObject, FlutterTexture {
    fileprivate final class CallbackBox {
        weak var owner: H264VideoDecoder?
        init(_ owner: H264VideoDecoder) {
            self.owner = owner
        }
    }

    let viewerId: Int
    private(set) var textureId: Int64 = -1

    private weak var textureRegistry: FlutterTextureRegistry?
    private let decodeQueue: DispatchQueue
    private let pixelLock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var isDisposed: Bool = false

    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?
    private var callbackRefcon: Unmanaged<CallbackBox>?
    private var currentSps: Data?
    private var currentPps: Data?
    private var waitingForIdr: Bool = true

    init(viewerId: Int, textureRegistry: FlutterTextureRegistry) {
        self.viewerId = viewerId
        self.textureRegistry = textureRegistry
        self.decodeQueue = DispatchQueue(
            label: "dev.baocode.bao_screen.decoder.\(viewerId)",
            qos: .userInteractive
        )
        super.init()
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

    // MARK: - Decode

    func decode(annexBData: Data, tsMs: UInt32) {
        decodeQueue.async { [weak self] in
            self?.decodeOnQueue(annexBData: annexBData, tsMs: tsMs)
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
            self?.invalidateSessionOnQueue()
        }
    }

    private func tearDownSync() {
        pixelLock.lock()
        isDisposed = true
        latestPixelBuffer = nil
        pixelLock.unlock()
        invalidateSessionOnQueue()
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
                // Skip SEI (6), AUD (9), filler, etc.
                break
            }
        }

        if let sps = newSps, let pps = newPps {
            let paramsChanged = (sps != currentSps) || (pps != currentPps)
            if paramsChanged || decompressionSession == nil || formatDescription == nil {
                reconfigureSessionOnQueue(sps: sps, pps: pps)
            }
        }

        guard !sliceNals.isEmpty,
              let session = decompressionSession,
              let formatDesc = formatDescription else {
            return
        }

        if waitingForIdr {
            guard hasIdr else { return }
            waitingForIdr = false
        }

        // Convert slice NAL units to 4-byte big-endian length-prefixed AVCC format.
        var totalSize = 0
        for nal in sliceNals {
            totalSize += 4 + nal.count
        }
        guard totalSize > 4 else { return }

        var avccData = Data(capacity: totalSize)
        for nal in sliceNals {
            var beLen = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &beLen) { avccData.append(contentsOf: $0) }
            avccData.append(nal)
        }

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
        guard createStatus == kCMBlockBufferNoErr, let block = blockBuffer else { return }

        let replaceStatus = avccData.withUnsafeBytes { rawBuf -> OSStatus in
            guard let src = rawBuf.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: src,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: totalSize
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return }

        var sampleSize = totalSize
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(tsMs), timescale: 1000),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else { return }

        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sb,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &infoFlags
        )
        if decodeStatus == kVTInvalidSessionErr || decodeStatus == kVTVideoDecoderMalfunctionErr {
            // Recreate cleanly on next SPS/PPS + IDR.
            invalidateSessionOnQueue()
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

        invalidateSessionOnQueue()

        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: kCFBooleanTrue!
        ]
        let destAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: kCFBooleanTrue!,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]

        let box = CallbackBox(self)
        let retained = Unmanaged.passRetained(box)
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: macH264DecoderOutputCallback,
            decompressionOutputRefCon: retained.toOpaque()
        )

        var newSession: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: destAttrs as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &newSession
        )

        guard createStatus == noErr, let vtSession = newSession else {
            retained.release()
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

    private func invalidateSessionOnQueue() {
        if let vtSession = decompressionSession {
            VTDecompressionSessionWaitForAsynchronousFrames(vtSession)
            VTDecompressionSessionInvalidate(vtSession)
            decompressionSession = nil
        }
        callbackRefcon?.release()
        callbackRefcon = nil
        formatDescription = nil
        currentSps = nil
        currentPps = nil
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

private func macH264DecoderOutputCallback(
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
