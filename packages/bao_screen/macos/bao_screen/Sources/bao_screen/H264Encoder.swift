import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Zero-latency VideoToolbox H.264 hardware encoder (macOS).
///
/// Outputs little-endian framed packets matching `dev.baocode.bao_screen/encoded_frames`:
/// `[flags:u8][width:u16][height:u16][tsMs:u32][annexBH264Bytes...]`
/// - `flags`: bit0 (`0x01`) = IDR keyframe, bit1 (`0x02`) = includes SPS/PPS
final class H264Encoder {
    typealias FrameCallback = (_ packet: Data) -> Void

    fileprivate final class CallbackBox {
        private let lock = NSLock()
        private var callback: FrameCallback?
        let width: UInt16
        let height: UInt16
        let startUptimeNs: UInt64

        init(width: UInt16, height: UInt16, startUptimeNs: UInt64, callback: @escaping FrameCallback) {
            self.width = width
            self.height = height
            self.startUptimeNs = startUptimeNs
            self.callback = callback
        }

        func clear() {
            lock.lock()
            callback = nil
            lock.unlock()
        }

        func emit(_ packet: Data) {
            lock.lock()
            let cb = callback
            lock.unlock()
            cb?(packet)
        }
    }

    let width: Int
    let height: Int

    private let queue = DispatchQueue(label: "dev.baocode.bao_screen.h264_encoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var callbackBox: CallbackBox?
    private var callbackRefcon: Unmanaged<CallbackBox>?
    private var pendingKeyFrame: Bool = true
    private var invalidated: Bool = false
    private var currentFps: Int
    private var currentBitrateKbps: Int

    init?(
        width: Int,
        height: Int,
        fps: Int,
        bitrateKbps: Int,
        onEncodedFrame: @escaping FrameCallback
    ) {
        let evenW = max(2, width & ~1)
        let evenH = max(2, height & ~1)
        self.width = evenW
        self.height = evenH
        self.currentFps = max(1, fps)
        self.currentBitrateKbps = max(100, bitrateKbps)

        let box = CallbackBox(
            width: UInt16(clamping: evenW),
            height: UInt16(clamping: evenH),
            startUptimeNs: DispatchTime.now().uptimeNanoseconds,
            callback: onEncodedFrame
        )
        let retained = Unmanaged.passRetained(box)

        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue!
        ]
        let sourceAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]

        var createdSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(evenW),
            height: Int32(evenH),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: sourceAttrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: h264EncoderOutputCallback,
            refcon: retained.toOpaque(),
            compressionSessionOut: &createdSession
        )

        guard status == noErr, let vtSession = createdSession else {
            retained.release()
            return nil
        }

        self.session = vtSession
        self.callbackBox = box
        self.callbackRefcon = retained

        configureSession(vtSession, fps: self.currentFps, bitrateKbps: self.currentBitrateKbps)
        VTCompressionSessionPrepareToEncodeFrames(vtSession)
    }

    deinit {
        invalidate()
    }

    private func configureSession(_ vtSession: VTCompressionSession, fps: Int, bitrateKbps: Int) {
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vtSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: kVTProfileLevel_H264_Main_AutoLevel
        )
        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_H264EntropyMode,
            value: kVTH264EntropyMode_CABAC
        )

        applyRateProperties(vtSession, fps: fps, bitrateKbps: bitrateKbps)
    }

    private func applyRateProperties(_ vtSession: VTCompressionSession, fps: Int, bitrateKbps: Int) {
        let clampedFps = max(1, fps)
        let clampedKbps = max(100, bitrateKbps)
        let bitrateBps = clampedKbps * 1000
        let maxKeyInterval = max(30, min(240, clampedFps * 4))

        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
            value: NSNumber(value: maxKeyInterval)
        )
        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration,
            value: NSNumber(value: 4.0)
        )
        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_ExpectedFrameRate,
            value: NSNumber(value: clampedFps)
        )
        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_AverageBitRate,
            value: NSNumber(value: bitrateBps)
        )
        // Soft ceiling at 1.5x target bitrate per second to avoid burst spikes over relay links.
        let bytesPerSec = max(16_384, Int(Double(bitrateBps / 8) * 1.5))
        let dataRateLimits: [NSNumber] = [NSNumber(value: bytesPerSec), NSNumber(value: 1)]
        VTSessionSetProperty(
            vtSession,
            key: kVTCompressionPropertyKey_DataRateLimits,
            value: dataRateLimits as CFArray
        )
    }

    func update(bitrateKbps: Int?, fps: Int?, forceIdr: Bool) {
        queue.async { [weak self] in
            guard let self = self, !self.invalidated, let vtSession = self.session else { return }
            if let newFps = fps {
                self.currentFps = max(1, newFps)
            }
            if let newBitrate = bitrateKbps {
                self.currentBitrateKbps = max(100, newBitrate)
            }
            if bitrateKbps != nil || fps != nil {
                self.applyRateProperties(vtSession, fps: self.currentFps, bitrateKbps: self.currentBitrateKbps)
            }
            if forceIdr {
                self.pendingKeyFrame = true
            }
        }
    }

    func requestKeyFrame() {
        queue.async { [weak self] in
            self?.pendingKeyFrame = true
        }
    }

    func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) {
        queue.async { [weak self] in
            guard let self = self, !self.invalidated, let vtSession = self.session else { return }

            var frameProperties: CFDictionary? = nil
            if self.pendingKeyFrame {
                self.pendingKeyFrame = false
                frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
            }

            let pts: CMTime
            if presentationTimeStamp.isValid && presentationTimeStamp.isNumeric {
                pts = presentationTimeStamp
            } else {
                pts = CMTime(value: Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000), timescale: 1000)
            }

            let duration = CMTime(value: 1, timescale: CMTimeScale(max(1, self.currentFps)))
            VTCompressionSessionEncodeFrame(
                vtSession,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: frameProperties,
                sourceFrameRefcon: nil,
                infoFlagsOut: nil
            )
        }
    }

    func invalidate() {
        queue.sync {
            guard !invalidated else { return }
            invalidated = true
            callbackBox?.clear()
            if let vtSession = session {
                VTCompressionSessionCompleteFrames(vtSession, untilPresentationTimeStamp: .invalid)
                VTCompressionSessionInvalidate(vtSession)
                session = nil
            }
            callbackRefcon?.release()
            callbackRefcon = nil
            callbackBox = nil
        }
    }
}

private let h264StartCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

private func h264EncoderOutputCallback(
    outputCallbackRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTEncodeInfoFlags,
    sampleBuffer: CMSampleBuffer?
) {
    guard status == noErr,
          !infoFlags.contains(.frameDropped),
          let refcon = outputCallbackRefCon,
          let sampleBuffer = sampleBuffer,
          CMSampleBufferDataIsReady(sampleBuffer) else {
        return
    }

    let box = Unmanaged<H264Encoder.CallbackBox>.fromOpaque(refcon).takeUnretainedValue()

    var isKeyFrame = true
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
       let first = attachments.first {
        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let dependsOnOthers = (first[kCMSampleAttachmentKey_DependsOnOthers] as? Bool) ?? false
        isKeyFrame = !notSync && !dependsOnOthers
    }

    guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
          let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
        return
    }

    var nalLengthSize: Int32 = 4
    var parameterSetCount: Int = 0
    _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        formatDesc,
        parameterSetIndex: 0,
        parameterSetPointerOut: nil,
        parameterSetSizeOut: nil,
        parameterSetCountOut: &parameterSetCount,
        nalUnitHeaderLengthOut: &nalLengthSize
    )
    let lengthFieldBytes = max(1, min(4, Int(nalLengthSize)))

    let totalBlockLength = CMBlockBufferGetDataLength(blockBuffer)
    guard totalBlockLength > lengthFieldBytes else { return }

    var contiguousData = Data(count: totalBlockLength)
    let copyStatus = contiguousData.withUnsafeMutableBytes { rawBuf -> OSStatus in
        guard let dst = rawBuf.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
        return CMBlockBufferCopyDataBytes(
            blockBuffer,
            atOffset: 0,
            dataLength: totalBlockLength,
            destination: dst
        )
    }
    guard copyStatus == kCMBlockBufferNoErr else { return }

    var flags: UInt8 = isKeyFrame ? 0x01 : 0x00
    var annexB = Data()
    annexB.reserveCapacity(totalBlockLength + 96)

    // Prepend SPS & PPS on every IDR keyframe so decoders can join or switch resolution immediately.
    if isKeyFrame && parameterSetCount > 0 {
        var addedParams = false
        for idx in 0..<parameterSetCount {
            var paramPtr: UnsafePointer<UInt8>?
            var paramSize: Int = 0
            let psStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: idx,
                parameterSetPointerOut: &paramPtr,
                parameterSetSizeOut: &paramSize,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            if psStatus == noErr, let ptr = paramPtr, paramSize > 0 {
                annexB.append(contentsOf: h264StartCode)
                annexB.append(ptr, count: paramSize)
                addedParams = true
            }
        }
        if addedParams {
            flags |= 0x02
        }
    }

    // Convert length-prefixed AVCC NAL units to Annex-B (00 00 00 01).
    contiguousData.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
        var offset = 0
        while offset + lengthFieldBytes <= totalBlockLength {
            var nalLen = 0
            for i in 0..<lengthFieldBytes {
                nalLen = (nalLen << 8) | Int(base[offset + i])
            }
            offset += lengthFieldBytes
            guard nalLen > 0, offset + nalLen <= totalBlockLength else { break }

            let nalType = base[offset] & 0x1F
            if nalType == 5 {
                flags |= 0x01
            } else if nalType == 7 || nalType == 8 {
                flags |= 0x02
            }

            annexB.append(contentsOf: h264StartCode)
            annexB.append(base.advanced(by: offset), count: nalLen)
            offset += nalLen
        }
    }

    guard !annexB.isEmpty else { return }

    let nowNs = DispatchTime.now().uptimeNanoseconds
    let elapsedMs = nowNs >= box.startUptimeNs ? (nowNs - box.startUptimeNs) / 1_000_000 : 0
    let tsMs = UInt32(truncatingIfNeeded: elapsedMs)

    var packet = Data(capacity: 9 + annexB.count)
    packet.append(flags)
    var wLE = box.width.littleEndian
    var hLE = box.height.littleEndian
    var tsLE = tsMs.littleEndian
    withUnsafeBytes(of: &wLE) { packet.append(contentsOf: $0) }
    withUnsafeBytes(of: &hLE) { packet.append(contentsOf: $0) }
    withUnsafeBytes(of: &tsLE) { packet.append(contentsOf: $0) }
    packet.append(annexB)

    box.emit(packet)
}
