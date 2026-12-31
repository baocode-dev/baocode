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

    private let controlChannel: FlutterMethodChannel
    private let textureRegistry: FlutterTextureRegistry
    private let encodedFramesChannel: FlutterBasicMessageChannel
    private let decodeFrameChannel: FlutterBasicMessageChannel

    private static let accessibilityResetLock = NSLock()
    private static var didAttemptAccessibilityReset = false
    private static var accessibilityResetInFlight = false
    private static var accessibilityResetWaiters: [() -> Void] = []
    private static var didPromptAccessibility = false

    private enum AccessibilityResetOutcome {
        case performed
        case joinedInFlight
        case alreadyCompleted
    }

    private let captureManager = ScreenCaptureManager()
    private let inputInjector = InputInjector()
    private let privacyScreen = PrivacyScreenController()
    private let permissionQueue = DispatchQueue(
        label: "dev.baocode.bao_screen.permissions",
        qos: .userInitiated
    )
    private var lastPermissions: (screen: Bool, input: Bool)?
    private var appActiveObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?
    private var permissionPollTimer: Timer?
    private var permissionPollRemaining: Int = 0
    private var waitingForScreenPermission = false
    private var waitingForInputPermission = false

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
            controlChannel: controlChannel,
            textureRegistry: registrar.textures,
            encodedFramesChannel: encodedChannel,
            decodeFrameChannel: decodeChannel
        )
        registrar.addMethodCallDelegate(instance, channel: controlChannel)
    }

    init(
        controlChannel: FlutterMethodChannel,
        textureRegistry: FlutterTextureRegistry,
        encodedFramesChannel: FlutterBasicMessageChannel,
        decodeFrameChannel: FlutterBasicMessageChannel
    ) {
        self.controlChannel = controlChannel
        self.textureRegistry = textureRegistry
        self.encodedFramesChannel = encodedFramesChannel
        self.decodeFrameChannel = decodeFrameChannel
        super.init()

        self.captureManager.excludedWindowIDsProvider = { [weak self] in
            self?.privacyScreen.excludedWindowIDs() ?? []
        }
        self.privacyScreen.onWindowIDsChanged = { [weak self] completion in
            self?.captureManager.refreshExcludedWindows(completion: completion)
        }
        self.privacyScreen.onUserDismissed = { [weak self] in
            self?.controlChannel.invokeMethod("onPrivacyScreenDismissed", arguments: nil)
        }

        self.decodeFrameChannel.setMessageHandler { [weak self] message, reply in
            self?.handleDecodeFrameMessage(message)
            reply(nil)
        }
        self.appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.lastPermissions != nil else { return }
            _ = self.refreshAndNotifyPermissionsIfChanged()
        }
        self.accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.lastPermissions != nil else { return }
            for delay in [0.15, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, self.lastPermissions != nil else { return }
                    _ = self.refreshAndNotifyPermissionsIfChanged()
                }
            }
        }
    }

    deinit {
        stopPermissionPollTimer()
        if let observer = appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        privacyScreen.hide()
        captureManager.stopCapture()
        disposeAllViewers()
    }

    // MARK: - MethodChannel

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "checkPermissions":
            result(refreshAndNotifyPermissionsIfChanged())

        case "requestPermissions":
            let args = call.arguments as? [String: Any] ?? [:]
            let wantScreen = (args["screen"] as? Bool) == true
            let wantInput = (args["input"] as? Bool) == true
            requestPermissions(wantScreen: wantScreen, wantInput: wantInput, result: result)

        case "openPermissionSettings":
            let args = call.arguments as? [String: Any] ?? [:]
            let kind = args["kind"] as? String ?? ""
            openPermissionSettings(kind: kind, result: result)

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

        case "isPrivacyScreenSupported":
            result(PrivacyScreenController.isSupported)

        case "setPrivacyScreen":
            let args = call.arguments as? [String: Any] ?? [:]
            let enabled = (args["enabled"] as? Bool) ?? false
            if !enabled {
                privacyScreen.hide {
                    DispatchQueue.main.async {
                        result(false)
                    }
                }
            } else {
                let config = PrivacyScreenController.Config(
                    mode: (args["mode"] as? String) ?? "builtin",
                    imagePath: args["imagePath"] as? String,
                    htmlPath: args["htmlPath"] as? String,
                    fit: (args["fit"] as? String) ?? "cover",
                    title: args["title"] as? String,
                    subtitle: args["subtitle"] as? String,
                    escapeHint: args["escapeHint"] as? String,
                    preview: (args["preview"] as? Bool) ?? false
                )
                privacyScreen.show(
                    config: config,
                    waitForFilterSync: captureManager.isCapturing
                ) { active in
                    DispatchQueue.main.async {
                        result(active)
                    }
                }
            }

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

    private func currentPermissions() -> (screen: Bool, input: Bool) {
        return (
            screen: CGPreflightScreenCaptureAccess(),
            input: AXIsProcessTrusted()
        )
    }

    private static func permissionsMap(_ perms: (screen: Bool, input: Bool)) -> [String: Any] {
        return [
            "screen": perms.screen,
            "input": perms.input,
            "platform": "macos",
        ]
    }

    @discardableResult
    private func recordAndNotifyPermissions(_ current: (screen: Bool, input: Bool)) -> [String: Any] {
        let map = Self.permissionsMap(current)
        if let last = lastPermissions {
            if last.screen != current.screen || last.input != current.input {
                lastPermissions = current
                controlChannel.invokeMethod("onPermissionsChanged", arguments: map)
            }
        } else {
            lastPermissions = current
        }
        if current.screen {
            waitingForScreenPermission = false
        }
        if current.input {
            waitingForInputPermission = false
        }
        if permissionPollTimer != nil && isWaitingSatisfied(by: current) {
            stopPermissionPollTimer()
        }
        return map
    }

    private func isWaitingSatisfied(by perms: (screen: Bool, input: Bool)) -> Bool {
        let screenDone = !waitingForScreenPermission || perms.screen
        let inputDone = !waitingForInputPermission || perms.input
        return screenDone && inputDone
    }

    @discardableResult
    private func refreshAndNotifyPermissionsIfChanged() -> [String: Any] {
        return recordAndNotifyPermissions(currentPermissions())
    }

    private func startPermissionPollTimer(screen: Bool, input: Bool) {
        let current = currentPermissions()
        if screen && !current.screen {
            waitingForScreenPermission = true
        }
        if input && !current.input {
            waitingForInputPermission = true
        }
        guard waitingForScreenPermission || waitingForInputPermission else {
            stopPermissionPollTimer()
            return
        }
        permissionPollRemaining = 60
        guard permissionPollTimer == nil else { return }
        permissionPollTimer = Timer.scheduledTimer(
            withTimeInterval: 1.0,
            repeats: true
        ) { [weak self] _ in
            guard let self = self else { return }
            let perms = self.currentPermissions()
            _ = self.recordAndNotifyPermissions(perms)
            guard self.permissionPollTimer != nil else { return }
            self.permissionPollRemaining -= 1
            if self.isWaitingSatisfied(by: perms) || self.permissionPollRemaining <= 0 {
                self.stopPermissionPollTimer()
            }
        }
    }

    private func stopPermissionPollTimer() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
        permissionPollRemaining = 0
        waitingForScreenPermission = false
        waitingForInputPermission = false
    }

    private func requestPermissions(
        wantScreen: Bool,
        wantInput: Bool,
        result: @escaping FlutterResult
    ) {
        if wantScreen && !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        guard wantInput && !AXIsProcessTrusted() else {
            let perms = currentPermissions()
            let map = recordAndNotifyPermissions(perms)
            if (wantScreen && !perms.screen) || (wantInput && !perms.input) {
                startPermissionPollTimer(screen: wantScreen, input: wantInput)
            }
            result(map)
            return
        }

        let bundleId = Bundle.main.bundleIdentifier
        Self.ensureSingleAccessibilityReset(
            bundleIdentifier: bundleId,
            on: permissionQueue
        ) { [weak self] outcome in
            if outcome != .joinedInFlight {
                Self.promptAccessibilityIfUntrusted()
            }
            guard let self = self else {
                result(Self.permissionsMap((
                    screen: CGPreflightScreenCaptureAccess(),
                    input: AXIsProcessTrusted()
                )))
                return
            }
            let perms = self.currentPermissions()
            let map = self.recordAndNotifyPermissions(perms)
            if !perms.input || (wantScreen && !perms.screen) {
                self.startPermissionPollTimer(screen: wantScreen, input: true)
            }
            result(map)
        }
    }

    private func openPermissionSettings(
        kind: String,
        result: @escaping FlutterResult
    ) {
        switch kind {
        case "screen":
            if !CGPreflightScreenCaptureAccess() {
                _ = CGRequestScreenCaptureAccess()
            }
            let perms = currentPermissions()
            _ = recordAndNotifyPermissions(perms)
            if !perms.screen {
                startPermissionPollTimer(screen: true, input: false)
            }
            result(Self.openSystemSettings(
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            ))

        case "input":
            if AXIsProcessTrusted() {
                _ = refreshAndNotifyPermissionsIfChanged()
                result(Self.openSystemSettings(
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                ))
                return
            }
            let (alreadyTriggered, inFlight) = Self.accessibilityResetState()
            if alreadyTriggered && !inFlight {
                let perms = currentPermissions()
                _ = recordAndNotifyPermissions(perms)
                if !perms.input {
                    startPermissionPollTimer(screen: false, input: true)
                }
                result(Self.openSystemSettings(
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                ))
                return
            }
            let bundleId = Bundle.main.bundleIdentifier
            Self.ensureSingleAccessibilityReset(
                bundleIdentifier: bundleId,
                on: permissionQueue
            ) { [weak self] outcome in
                if !alreadyTriggered && outcome == .performed {
                    Self.promptAccessibilityIfUntrusted()
                }
                if let self = self {
                    let perms = self.currentPermissions()
                    _ = self.recordAndNotifyPermissions(perms)
                    if !perms.input {
                        self.startPermissionPollTimer(screen: false, input: true)
                    }
                }
                result(Self.openSystemSettings(
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                ))
            }

        default:
            result(false)
        }
    }

    private static func accessibilityResetState() -> (alreadyTriggered: Bool, inFlight: Bool) {
        accessibilityResetLock.lock()
        defer { accessibilityResetLock.unlock() }
        return (
            alreadyTriggered: didAttemptAccessibilityReset || didPromptAccessibility,
            inFlight: accessibilityResetInFlight
        )
    }

    /// Runs `tccutil reset Accessibility <bundleId>` at most once per process,
    /// coalescing concurrent callers so they wait for the single in-flight
    /// execution instead of launching a second reset.
    private static func ensureSingleAccessibilityReset(
        bundleIdentifier: String?,
        on queue: DispatchQueue,
        completion: @escaping (AccessibilityResetOutcome) -> Void
    ) {
        accessibilityResetLock.lock()
        if accessibilityResetInFlight {
            accessibilityResetWaiters.append {
                completion(.joinedInFlight)
            }
            accessibilityResetLock.unlock()
            return
        }
        if didAttemptAccessibilityReset {
            accessibilityResetLock.unlock()
            completion(.alreadyCompleted)
            return
        }
        didAttemptAccessibilityReset = true
        accessibilityResetInFlight = true
        accessibilityResetLock.unlock()

        queue.async {
            resetAccessibilityTCCIfUntrusted(bundleIdentifier: bundleIdentifier)

            accessibilityResetLock.lock()
            let waiters = accessibilityResetWaiters
            accessibilityResetWaiters.removeAll()
            accessibilityResetInFlight = false
            accessibilityResetLock.unlock()

            DispatchQueue.main.async {
                completion(.performed)
                for waiter in waiters {
                    waiter()
                }
            }
        }
    }

    private static func promptAccessibilityIfUntrusted() {
        guard !AXIsProcessTrusted() else { return }
        accessibilityResetLock.lock()
        didPromptAccessibility = true
        accessibilityResetLock.unlock()
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Clears any stale or previously-denied Accessibility TCC entry for this
    /// bundle identifier when the current process is untrusted.
    ///
    /// After an app update or local ad-hoc build sharing the same bundle ID,
    /// macOS tccd can retain an older code requirement (`csreq` / `cdhash`)
    /// that still appears enabled in System Settings while `AXIsProcessTrusted()`
    /// returns false and `AXIsProcessTrustedWithOptions` refuses to re-bind.
    private static func resetAccessibilityTCCIfUntrusted(bundleIdentifier: String?) {
        guard !AXIsProcessTrusted(),
              let bundleId = bundleIdentifier,
              !bundleId.isEmpty
        else { return }

        let tccutilPath = "/usr/bin/tccutil"
        guard FileManager.default.isExecutableFile(atPath: tccutilPath) else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tccutilPath)
        process.arguments = ["reset", "Accessibility", bundleId]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finished.signal()
        }
        do {
            try process.run()
            if finished.wait(timeout: .now() + 2.0) == .timedOut {
                process.terminate()
            }
        } catch {
            // Best-effort reset; fall through to AXIsProcessTrustedWithOptions.
        }
    }

    private static func openSystemSettings(_ urlString: String) -> Bool {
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
