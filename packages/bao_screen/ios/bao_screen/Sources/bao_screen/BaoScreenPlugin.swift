import AVKit
import Flutter
import Foundation
import UIKit

@objc(BaoScreenPlugin)
public class BaoScreenPlugin: NSObject, FlutterPlugin {
    private static let controlChannelName = "dev.baocode.bao_screen/control"
    private static let decodeFrameChannelName = "dev.baocode.bao_screen/decode_frame"

    private let textureRegistry: FlutterTextureRegistry
    private let controlChannel: FlutterMethodChannel
    private let decodeFrameChannel: FlutterBasicMessageChannel

    private let viewersLock = NSLock()
    private var viewers: [Int: H264VideoDecoder] = [:]
    private var nextViewerId: Int = 1

    public static func register(with registrar: FlutterPluginRegistrar) {
        let controlChannel = FlutterMethodChannel(
            name: controlChannelName,
            binaryMessenger: registrar.messenger()
        )
        let decodeChannel = FlutterBasicMessageChannel(
            name: decodeFrameChannelName,
            binaryMessenger: registrar.messenger(),
            codec: FlutterBinaryCodec.sharedInstance()
        )

        let instance = BaoScreenPlugin(
            textureRegistry: registrar.textures(),
            controlChannel: controlChannel,
            decodeFrameChannel: decodeChannel
        )
        registrar.addMethodCallDelegate(instance, channel: controlChannel)
    }

    init(
        textureRegistry: FlutterTextureRegistry,
        controlChannel: FlutterMethodChannel,
        decodeFrameChannel: FlutterBasicMessageChannel
    ) {
        self.textureRegistry = textureRegistry
        self.controlChannel = controlChannel
        self.decodeFrameChannel = decodeFrameChannel
        super.init()

        self.decodeFrameChannel.setMessageHandler { [weak self] message, reply in
            self?.handleDecodeFrameMessage(message)
            reply(nil)
        }
    }

    deinit {
        disposeAllViewers()
    }

    // MARK: - MethodChannel

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        // Viewer methods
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

        // Picture-in-Picture methods (iOS 15.0+)
        case "isPipSupported":
            result(PipController.isSupported)

        case "startPip":
            let args = call.arguments as? [String: Any] ?? [:]
            guard let viewerId = (args["viewerId"] as? NSNumber)?.intValue,
                  let viewer = lookupViewer(viewerId: viewerId) else {
                result(false)
                return
            }
            let autoOnBackground = args["autoOnBackground"] as? Bool
            result(viewer.startPip(autoOnBackground: autoOnBackground))

        case "stopPip":
            let args = call.arguments as? [String: Any] ?? [:]
            if let viewerId = (args["viewerId"] as? NSNumber)?.intValue {
                lookupViewer(viewerId: viewerId)?.stopPip()
            }
            result(nil)

        case "setPipAutoOnBackground":
            let args = call.arguments as? [String: Any] ?? [:]
            if let viewerId = (args["viewerId"] as? NSNumber)?.intValue,
               let enabled = args["enabled"] as? Bool {
                lookupViewer(viewerId: viewerId)?.setPipAutoOnBackground(enabled)
            }
            result(nil)

        // Host methods (iOS is viewer-only; return graceful unsupported responses)
        case "checkPermissions", "requestPermissions":
            result([
                "screen": false,
                "input": false,
                "platform": "ios",
            ])

        case "openPermissionSettings":
            result(false)

        case "listDisplays":
            result([])

        case "startCapture":
            result([
                "ok": false,
                "width": 0,
                "height": 0,
                "error": "unsupported",
            ])

        case "updateCapture":
            result(false)

        case "stopCapture":
            result(nil)

        case "injectInput":
            result(false)

        case "readClipboard":
            result(nil)

        case "writeClipboard":
            result(false)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - Viewer Management

    private func createViewer() -> H264VideoDecoder {
        viewersLock.lock()
        let id = nextViewerId
        nextViewerId += 1
        viewersLock.unlock()

        let decoder = H264VideoDecoder(
            viewerId: id,
            textureRegistry: textureRegistry,
            onPipEvent: { [weak self] viewerId, state, error in
                self?.emitPipEvent(viewerId: viewerId, state: state, error: error)
            },
            onNeedIdr: { [weak self] in
                self?.emitNeedIdr(viewerId: id)
            }
        )

        viewersLock.lock()
        viewers[id] = decoder
        viewersLock.unlock()
        return decoder
    }

    private func lookupViewer(viewerId: Int) -> H264VideoDecoder? {
        viewersLock.lock()
        let decoder = viewers[viewerId]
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

    private func emitPipEvent(viewerId: Int, state: String, error: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            var args: [String: Any] = [
                "viewerId": viewerId,
                "state": state,
            ]
            if let error = error {
                args["error"] = error
            }
            self.controlChannel.invokeMethod("onPipEvent", arguments: args)
        }
    }

    private func emitNeedIdr(viewerId: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.controlChannel.invokeMethod(
                "onDecodeEvent",
                arguments: [
                    "viewerId": viewerId,
                    "type": "needIdr",
                ]
            )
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

        guard let activeDecoder = lookupViewer(viewerId: viewerId) else { return }

        let annexB = data.subdata(in: (base + 13)..<data.endIndex)
        activeDecoder.decode(annexBData: annexB, tsMs: tsMs)
    }
}
