import AppKit
import ApplicationServices
import CoreGraphics
import FlutterMacOS
import Foundation

@objc(BaoScreenPlugin)
public class BaoScreenPlugin: NSObject, FlutterPlugin {
    private static let controlChannelName = "dev.baocode.bao_screen/control"
    private static let encodedFramesChannelName = "dev.baocode.bao_screen/encoded_frames"
    private static let decodeFrameChannelName = "dev.baocode.bao_screen/decode_frame"

    private let textureRegistry: FlutterTextureRegistry
    private let encodedFramesChannel: FlutterBasicMessageChannel
    private let decodeFrameChannel: FlutterBasicMessageChannel

    private let captureManager = ScreenCaptureManager()
    private let inputInjector = InputInjector()

    private let viewersLock = NSLock()
    private var viewers: [Int: H264VideoDecoder] = [:]
    private var nextViewerId: Int = 1

    public static func register(with registrar: FlutterPluginRegistrar) {
        let controlChannel = FlutterMethodChannel(
            name: controlChannelName,
            binaryMessenger: registrar.messenger
        )
        let encodedChannel = FlutterBasicMessageChannel(
            name: encodedFramesChannelName,
            binaryMessenger: registrar.messenger,
            codec: FlutterBinaryCodec.sharedInstance()
        )
        let decodeChannel = FlutterBasicMessageChannel(
            name: decodeFrameChannelName,
            binaryMessenger: registrar.messenger,
            codec: FlutterBinaryCodec.sharedInstance()
        )

        let instance = BaoScreenPlugin(
            textureRegistry: registrar.textures,
            encodedFramesChannel: encodedChannel,
            decodeFrameChannel: decodeChannel
        )
        registrar.addMethodCallDelegate(instance, channel: controlChannel)
    }

    init(
        textureRegistry: FlutterTextureRegistry,
        encodedFramesChannel: FlutterBasicMessageChannel,
        decodeFrameChannel: FlutterBasicMessageChannel
    ) {
        self.textureRegistry = textureRegistry
        self.encodedFramesChannel = encodedFramesChannel
        self.decodeFrameChannel = decodeFrameChannel
        super.init()

        self.decodeFrameChannel.setMessageHandler { [weak self] message, reply in
            self?.handleDecodeFrameMessage(message)
            reply(nil)
        }
    }

    deinit {
        captureManager.stopCapture()
        disposeAllViewers()
    }

    // MARK: - MethodChannel

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "checkPermissions":
            result(currentPermissionsMap())

        case "requestPermissions":
            let args = call.arguments as? [String: Any] ?? [:]
            if (args["screen"] as? Bool) == true {
                _ = CGRequestScreenCaptureAccess()
            }
            if (args["input"] as? Bool) == true {
                let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                let options = [promptKey: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            result(currentPermissionsMap())

        case "openPermissionSettings":
            let args = call.arguments as? [String: Any] ?? [:]
            let kind = args["kind"] as? String ?? ""
            result(openPermissionSettings(kind: kind))

        case "listDisplays":
            let displays = DisplayCatalog.listDisplays().map { $0.toDictionary() }
            result(displays)

        case "listDisplayModes":
            let args = call.arguments as? [String: Any] ?? [:]
            let displayId = (args["displayId"] as? NSNumber)?.intValue ?? 0
            result(DisplayCatalog.listDisplayModes(displayId: displayId))

        case "setDisplayResolution":
            let args = call.arguments as? [String: Any] ?? [:]
            let displayId = (args["displayId"] as? NSNumber)?.intValue ?? 0
            let width = (args["width"] as? NSNumber)?.intValue ?? 0
            let height = (args["height"] as? NSNumber)?.intValue ?? 0
            result(DisplayCatalog.setDisplayResolution(displayId: displayId, width: width, height: height))

        case "startCapture":
            let args = call.arguments as? [String: Any] ?? [:]
            let displayId = (args["displayId"] as? NSNumber)?.intValue ?? 0
            let maxWidth = (args["maxWidth"] as? NSNumber)?.intValue ?? 1280
            let maxHeight = (args["maxHeight"] as? NSNumber)?.intValue ?? 720
            let fps = (args["fps"] as? NSNumber)?.intValue ?? 15
            let bitrateKbps = (args["bitrateKbps"] as? NSNumber)?.intValue ?? 1500

            captureManager.startCapture(
                displayId: displayId,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                fps: fps,
                bitrateKbps: bitrateKbps,
                onEncodedFrame: { [weak self] packet in
                    DispatchQueue.main.async {
                        self?.encodedFramesChannel.sendMessage(packet)
                    }
                },
                completion: { ok, width, height, error in
                    DispatchQueue.main.async {
                        var response: [String: Any] = [
                            "ok": ok,
                            "width": width,
                            "height": height,
                        ]
                        if let error = error {
                            response["error"] = error
                        }
                        result(response)
                    }
                }
            )

        case "updateCapture":
            let args = call.arguments as? [String: Any] ?? [:]
            let displayId = (args["displayId"] as? NSNumber)?.intValue
            let maxWidth = (args["maxWidth"] as? NSNumber)?.intValue
            let maxHeight = (args["maxHeight"] as? NSNumber)?.intValue
            let fps = (args["fps"] as? NSNumber)?.intValue
            let bitrateKbps = (args["bitrateKbps"] as? NSNumber)?.intValue
            let forceIdr = (args["forceIdr"] as? Bool) ?? false

            let updated = captureManager.updateCapture(
                displayId: displayId,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                fps: fps,
                bitrateKbps: bitrateKbps,
                forceIdr: forceIdr
            )
            result(updated)

        case "stopCapture":
            captureManager.stopCapture()
            result(nil)

        case "injectInput":
            let payload: Data?
            if let typed = call.arguments as? FlutterStandardTypedData {
                payload = typed.data
            } else if let raw = call.arguments as? Data {
                payload = raw
            } else {
                payload = nil
            }
            if let data = payload {
                captureManager.wakeDisplayIfCapturingAndAsleep()
                result(inputInjector.inject(data))
            } else {
                result(false)
            }

        case "readClipboard":
            let text = NSPasteboard.general.string(forType: .string)
            result(text)

        case "writeClipboard":
            let args = call.arguments as? [String: Any] ?? [:]
            guard let text = args["text"] as? String else {
                result(false)
                return
            }
            NSPasteboard.general.clearContents()
            result(NSPasteboard.general.setString(text, forType: .string))

        case "createViewer":
            let viewer = createViewer()
            result([
                "viewerId": viewer.viewerId,
                "textureId": viewer.textureId,
            ])

        case "disposeViewer":
            let args = call.arguments as? [String: Any] ?? [:]
            if let viewerId = (args["viewerId"] as? NSNumber)?.intValue {
                disposeViewer(viewerId: viewerId)
            }
            result(nil)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - Helpers

    private func currentPermissionsMap() -> [String: Any] {
        return [
            "screen": CGPreflightScreenCaptureAccess(),
            "input": AXIsProcessTrusted(),
            "platform": "macos",
        ]
    }

    private func openPermissionSettings(kind: String) -> Bool {
        let urlString: String
        switch kind {
        case "screen":
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case "input":
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        default:
            return false
        }
        guard let url = URL(string: urlString) else { return false }
        return NSWorkspace.shared.open(url)
    }

    private func createViewer() -> H264VideoDecoder {
        viewersLock.lock()
        let id = nextViewerId
        nextViewerId += 1
        viewersLock.unlock()

        let decoder = H264VideoDecoder(viewerId: id, textureRegistry: textureRegistry)

        viewersLock.lock()
        viewers[id] = decoder
        viewersLock.unlock()
        return decoder
    }

    private func disposeViewer(viewerId: Int) {
        viewersLock.lock()
        let decoder = viewers.removeValue(forKey: viewerId)
        viewersLock.unlock()
        decoder?.dispose()
    }

    private func disposeAllViewers() {
        viewersLock.lock()
        let all = Array(viewers.values)
        viewers.removeAll()
        viewersLock.unlock()
        for decoder in all {
            decoder.dispose()
        }
    }

    /// Parses `[viewerId:u32][flags:u8][width:u16][height:u16][tsMs:u32][annexBH264Bytes...]` (LE).
    private func handleDecodeFrameMessage(_ message: Any?) {
        let data: Data
        if let raw = message as? Data {
            data = raw
        } else if let typed = message as? FlutterStandardTypedData {
            data = typed.data
        } else {
            return
        }
        guard data.count > 13 else { return }

        let base = data.startIndex
        let viewerId = Int(
            UInt32(data[base]) |
            (UInt32(data[base + 1]) << 8) |
            (UInt32(data[base + 2]) << 16) |
            (UInt32(data[base + 3]) << 24)
        )
        let tsMs =
            UInt32(data[base + 9]) |
            (UInt32(data[base + 10]) << 8) |
            (UInt32(data[base + 11]) << 16) |
            (UInt32(data[base + 12]) << 24)

        viewersLock.lock()
        let decoder = viewers[viewerId]
        viewersLock.unlock()
        guard let activeDecoder = decoder else { return }

        let annexB = data.subdata(in: (base + 13)..<data.endIndex)
        activeDecoder.decode(annexBData: annexB, tsMs: tsMs)
    }
}
