import AVFoundation
import Cocoa
import FlutterMacOS

/// Native 16 kHz mono Float32 microphone capture for on-device speech
/// recognition (see `lib/voice/voice_audio_capture.dart`).
///
/// Channel `baocode/voice_audio`:
///   - `requestPermission` -> `"granted"` | `"denied"`
///   - `start` -> `nil` (or FlutterError `"permission_denied"` / `"no_device"` / `"capture_failed"`)
///   - `stop` -> `nil`
///
/// Pushes back to Dart:
///   - `audio` -> `{"pcm": Float32List(640), "rms": Double}`
///   - `error` -> `{"code": String, "message": String}`
final class VoiceAudioChannel: NSObject {
  private static let targetSampleRate: Double = 16_000.0
  private static let chunkSamples = 640 // 40 ms at 16 kHz

  private let channel: FlutterMethodChannel
  private let lock = NSLock()
  private var engine: AVAudioEngine?
  private var configObserver: NSObjectProtocol?
  private var pendingSamples: [Float] = []
  private var capturing = false
  private var generation: UInt64 = 0
  private var startToken: UInt64 = 0

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "baocode/voice_audio", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  deinit {
    stopCapture()
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "requestPermission":
      requestMicrophonePermission { granted in
        result(granted ? "granted" : "denied")
      }
    case "start":
      let token: UInt64 = lock.withLock {
        startToken &+= 1
        return startToken
      }
      requestMicrophonePermission { [weak self] granted in
        guard let self else {
          result(FlutterError(code: "disposed", message: "Audio channel closed", details: nil))
          return
        }
        let stillCurrent: Bool = self.lock.withLock { self.startToken == token }
        guard stillCurrent else {
          // A stop or newer start arrived while the macOS permission prompt was open.
          result(nil)
          return
        }
        if !granted {
          result(
            FlutterError(
              code: "permission_denied",
              message: "Microphone permission is required for voice input.",
              details: nil
            )
          )
          return
        }
        do {
          try self.startCapture()
          result(nil)
        } catch let err as VoiceAudioError {
          result(FlutterError(code: err.code, message: err.message, details: nil))
        } catch {
          result(
            FlutterError(
              code: "capture_failed",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
      }
    case "stop":
      stopCapture(flushTail: true)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func requestMicrophonePermission(_ completion: @escaping (Bool) -> Void) {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
      completion(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        DispatchQueue.main.async {
          completion(granted)
        }
      }
    case .denied, .restricted:
      completion(false)
    @unknown default:
      completion(false)
    }
  }

  private func startCapture() throws {
    stopCapture()
    let gen: UInt64 = lock.withLock {
      generation &+= 1
      capturing = true
      pendingSamples.removeAll(keepingCapacity: true)
      return generation
    }
    do {
      try startEngine(generation: gen)
    } catch {
      stopCapture()
      throw error
    }
  }

  private func startEngine(generation gen: UInt64) throws {
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let inputFormat = input.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      throw VoiceAudioError(
        code: "no_device",
        message: "No active microphone input device found."
      )
    }
    guard
      let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Self.targetSampleRate,
        channels: 1,
        interleaved: false
      )
    else {
      throw VoiceAudioError(
        code: "capture_failed",
        message: "Could not initialize 16 kHz audio format."
      )
    }

    // Some multi-channel USB interfaces (>2 ch) have no standard channel layout,
    // causing AVAudioConverter(from: inputFormat, to: targetFormat) to return nil.
    // In that case, downmix to mono Float32 first and resample from mono.
    let directConverter = AVAudioConverter(from: inputFormat, to: targetFormat)
    let monoInputFormat: AVAudioFormat?
    let converter: AVAudioConverter
    if let directConverter {
      monoInputFormat = nil
      converter = directConverter
    } else if
      let monoFmt = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: inputFormat.sampleRate,
        channels: 1,
        interleaved: false
      ),
      let monoConverter = AVAudioConverter(from: monoFmt, to: targetFormat)
    {
      monoInputFormat = monoFmt
      converter = monoConverter
    } else {
      throw VoiceAudioError(
        code: "capture_failed",
        message: "Could not initialize 16 kHz audio resampler."
      )
    }

    input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) {
      [weak self] buffer, _ in
      self?.processBuffer(
        buffer,
        monoInputFormat: monoInputFormat,
        inputRate: inputFormat.sampleRate,
        targetFormat: targetFormat,
        converter: converter,
        generation: gen
      )
    }

    let observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: .main
    ) { [weak self] _ in
      self?.handleConfigurationChange(generation: gen)
    }

    self.engine = engine
    self.configObserver = observer

    engine.prepare()
    try engine.start()
  }

  private func handleConfigurationChange(generation gen: UInt64) {
    let stillActive: Bool = lock.withLock { capturing && generation == gen }
    guard stillActive else { return }

    tearDownEngine()
    do {
      try startEngine(generation: gen)
    } catch {
      stopCapture()
      channel.invokeMethod(
        "error",
        arguments: [
          "code": "device_lost",
          "message": error.localizedDescription,
        ]
      )
    }
  }

  private func tearDownEngine() {
    if let observer = configObserver {
      NotificationCenter.default.removeObserver(observer)
      configObserver = nil
    }
    if let engine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      engine.reset()
      self.engine = nil
    }
  }

  private func stopCapture(flushTail: Bool = false) {
    tearDownEngine()
    let tail: [Float] = lock.withLock {
      startToken &+= 1
      generation &+= 1
      let wasCapturing = capturing
      capturing = false
      let leftover = (flushTail && wasCapturing) ? pendingSamples : []
      pendingSamples.removeAll(keepingCapacity: false)
      return leftover
    }
    if !tail.isEmpty {
      var sumSq: Double = 0
      for sample in tail {
        let v = Double(sample)
        sumSq += v * v
      }
      let rms = sqrt(sumSq / Double(tail.count))
      let data = tail.withUnsafeBytes { Data($0) }
      channel.invokeMethod(
        "audio",
        arguments: [
          "pcm": FlutterStandardTypedData(float32: data),
          "rms": rms,
        ]
      )
    }
  }

  private func processBuffer(
    _ buffer: AVAudioPCMBuffer,
    monoInputFormat: AVAudioFormat?,
    inputRate: Double,
    targetFormat: AVAudioFormat,
    converter: AVAudioConverter,
    generation gen: UInt64
  ) {
    guard buffer.frameLength > 0 else { return }
    let sourceBuffer: AVAudioPCMBuffer
    if let monoInputFormat {
      guard let mono = downmixToMono(buffer, format: monoInputFormat) else { return }
      sourceBuffer = mono
    } else {
      sourceBuffer = buffer
    }

    let ratio = Self.targetSampleRate / inputRate
    let outCapacity = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * ratio)) + 32
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity)
    else {
      return
    }

    var fed = false
    var convertError: NSError?
    let status = converter.convert(to: outBuffer, error: &convertError) { _, outStatus in
      if fed {
        outStatus.pointee = .noDataNow
        return nil
      }
      fed = true
      outStatus.pointee = .haveData
      return sourceBuffer
    }
    guard
      convertError == nil,
      status != .error,
      outBuffer.frameLength > 0,
      let channelData = outBuffer.floatChannelData
    else {
      return
    }

    let count = Int(outBuffer.frameLength)
    let samples = UnsafeBufferPointer(start: channelData[0], count: count)

    var readyChunks: [([Float], Double)] = []
    lock.lock()
    if capturing && generation == gen {
      pendingSamples.append(contentsOf: samples)
      while pendingSamples.count >= Self.chunkSamples {
        let chunk = Array(pendingSamples[0..<Self.chunkSamples])
        pendingSamples.removeFirst(Self.chunkSamples)
        var sumSq: Double = 0
        for sample in chunk {
          let v = Double(sample)
          sumSq += v * v
        }
        let rms = sqrt(sumSq / Double(Self.chunkSamples))
        readyChunks.append((chunk, rms))
      }
    }
    lock.unlock()

    guard !readyChunks.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      let stillActive: Bool = self.lock.withLock {
        self.capturing && self.generation == gen
      }
      guard stillActive else { return }
      for (chunk, rms) in readyChunks {
        let data = chunk.withUnsafeBytes { Data($0) }
        self.channel.invokeMethod(
          "audio",
          arguments: [
            "pcm": FlutterStandardTypedData(float32: data),
            "rms": rms,
          ]
        )
      }
    }
  }

  private func downmixToMono(
    _ buffer: AVAudioPCMBuffer,
    format: AVAudioFormat
  ) -> AVAudioPCMBuffer? {
    let frames = Int(buffer.frameLength)
    let channels = Int(buffer.format.channelCount)
    guard
      frames > 0,
      channels > 0,
      let srcChannels = buffer.floatChannelData,
      let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
      let dst = mono.floatChannelData?[0]
    else {
      return nil
    }
    mono.frameLength = buffer.frameLength
    let inv = 1.0 / Float(channels)
    for i in 0..<frames {
      var sum: Float = 0
      for ch in 0..<channels {
        sum += srcChannels[ch][i]
      }
      dst[i] = sum * inv
    }
    return mono
  }
}

private struct VoiceAudioError: Error {
  let code: String
  let message: String
}

private extension NSLock {
  func withLock<T>(_ body: () -> T) -> T {
    lock()
    defer { unlock() }
    return body()
  }
}
