import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import WebKit

/// Full-screen local privacy overlay for macOS remote screen sessions.
///
/// Covers all attached displays with a borderless, non-activating overlay at
/// `.screenSaver` window level while reporting every overlay window's
/// `CGWindowID` so `ScreenCaptureKit` excludes them from remote capture.
final class PrivacyScreenController: NSObject {
    struct Config: Equatable {
        let mode: String // "builtin" | "image" | "html"
        let imagePath: String?
        let htmlPath: String?
        let fit: String // "cover" | "contain"
        let title: String?
        let subtitle: String?
        let escapeHint: String?
        let preview: Bool
    }

    static var isSupported: Bool {
        if #available(macOS 12.3, *) {
            return true
        }
        return false
    }

    private let lock = NSLock()
    private var activeWindowIDs: Set<CGWindowID> = []
    private var windows: [PrivacyOverlayWindow] = []
    private var activeConfig: Config?
    private var activeGeneration: UInt64 = 0

    private var screenObserver: NSObjectProtocol?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var escTimestamps: [TimeInterval] = []
    private var previewAutoHideWorkItem: DispatchWorkItem?

    /// Invoked on the main thread when the local user dismisses the overlay
    /// (via `Esc × 3`, `Ctrl+Option+P`, or preview click/Esc).
    var onUserDismissed: (() -> Void)?

    /// Invoked on the main thread whenever the set of overlay window IDs
    /// changes (initial show, monitor hotplug/resize, or hide), so
    /// `ScreenCaptureManager` can update its `SCContentFilter` exclusion list.
    var onWindowIDsChanged: ((_ completion: (() -> Void)?) -> Void)?

    /// Thread-safe snapshot of currently active privacy overlay `CGWindowID`s.
    func excludedWindowIDs() -> Set<CGWindowID> {
        lock.lock()
        let ids = activeWindowIDs
        lock.unlock()
        return ids
    }

    var isActive: Bool {
        lock.lock()
        let active = !activeWindowIDs.isEmpty
        lock.unlock()
        return active
    }

    /// Shows or updates the privacy screen overlay on the main thread.
    ///
    /// When `waitForFilterSync` is true (an active capture stream is already
    /// running), new windows start at `alphaValue = 0.01` until `onWindowIDsChanged`
    /// completes so the remote viewer never sees even a single frame of the curtain.
    func show(
        config: Config,
        waitForFilterSync: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard Self.isSupported else {
            completion(false)
            return
        }

        let work = { [weak self] in
            guard let self = self else {
                completion(false)
                return
            }
            self.activeGeneration &+= 1
            let gen = self.activeGeneration
            self.activeConfig = config
            self.cancelPreviewAutoHide()

            let screens = NSScreen.screens
            guard !screens.isEmpty else {
                self.tearDownWindowsOnMain()
                completion(false)
                return
            }

            let hadWindows = !self.windows.isEmpty
            let deferReveal = waitForFilterSync && !config.preview && !hadWindows
            self.rebuildWindowsOnMain(
                screens: screens,
                config: config,
                initialAlpha: deferReveal ? 0.01 : 1.0
            )
            self.installObserversAndMonitorsOnMain(preview: config.preview)

            if config.preview {
                let item = DispatchWorkItem { [weak self] in
                    self?.dismissFromLocalUserOnMain()
                }
                self.previewAutoHideWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 15.0, execute: item)
            }

            if deferReveal, let syncHook = self.onWindowIDsChanged {
                syncHook { [weak self] in
                    DispatchQueue.main.async {
                        guard let self = self, self.activeGeneration == gen else {
                            completion(false)
                            return
                        }
                        for win in self.windows {
                            win.alphaValue = 1.0
                        }
                        completion(true)
                    }
                }
            } else {
                self.onWindowIDsChanged?(nil)
                completion(true)
            }
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    /// Hides and tears down all privacy screen overlays.
    func hide(completion: (() -> Void)? = nil) {
        let work = { [weak self] in
            guard let self = self else {
                completion?()
                return
            }
            self.activeGeneration &+= 1
            self.activeConfig = nil
            self.cancelPreviewAutoHide()
            self.removeObserversAndMonitorsOnMain()
            let hadWindows = !self.windows.isEmpty
            self.tearDownWindowsOnMain()
            if hadWindows {
                self.onWindowIDsChanged?(nil)
            }
            completion?()
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    deinit {
        if Thread.isMainThread {
            removeObserversAndMonitorsOnMain()
            tearDownWindowsOnMain()
        } else {
            DispatchQueue.main.sync {
                self.removeObserversAndMonitorsOnMain()
                self.tearDownWindowsOnMain()
            }
        }
    }

    // MARK: - Window Management (Main Thread)

    private func rebuildWindowsOnMain(
        screens: [NSScreen],
        config: Config,
        initialAlpha: CGFloat
    ) {
        let oldWindows = windows
        var newWindows: [PrivacyOverlayWindow] = []
        var newIDs: Set<CGWindowID> = []

        for screen in screens {
            let win = PrivacyOverlayWindow(
                contentRect: screen.frame,
                preview: config.preview
            )
            win.setFrame(screen.frame, display: false)
            win.contentView = buildContentView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                config: config
            )
            win.alphaValue = initialAlpha
            win.onPreviewDismiss = { [weak self] in
                self?.dismissFromLocalUserOnMain()
            }
            win.orderFrontRegardless()
            win.layoutIfNeeded()
            win.displayIfNeeded()
            if config.preview {
                win.makeKey()
            }
            if win.windowNumber > 0 {
                newIDs.insert(CGWindowID(win.windowNumber))
            }
            newWindows.append(win)
        }

        lock.lock()
        activeWindowIDs = newIDs
        lock.unlock()

        windows = newWindows
        for old in oldWindows {
            old.orderOut(nil)
            old.close()
        }
    }

    private func tearDownWindowsOnMain() {
        let oldWindows = windows
        windows = []
        lock.lock()
        activeWindowIDs = []
        lock.unlock()
        for win in oldWindows {
            win.orderOut(nil)
            win.close()
        }
    }

    private func handleScreenParametersChangedOnMain() {
        guard let config = activeConfig else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        rebuildWindowsOnMain(screens: screens, config: config, initialAlpha: 1.0)
        onWindowIDsChanged?(nil)
    }

    // MARK: - Content Rendering

    private func buildContentView(frame: NSRect, config: Config) -> NSView {
        let root = NSView(frame: frame)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(
            calibratedRed: 0.043,
            green: 0.051,
            blue: 0.071,
            alpha: 1.0
        ).cgColor
        root.autoresizingMask = [.width, .height]

        var usedCustomVisual = false
        if config.mode == "html",
           let htmlPath = config.htmlPath,
           !htmlPath.isEmpty,
           FileManager.default.fileExists(atPath: htmlPath) {
            let webView = buildHtmlView(frame: frame, htmlPath: htmlPath)
            root.addSubview(webView)
            usedCustomVisual = true
        } else if config.mode == "image",
                  let imagePath = config.imagePath,
                  !imagePath.isEmpty,
                  let image = NSImage(contentsOfFile: imagePath),
                  image.isValid {
            let imageView = buildImageView(
                frame: frame,
                image: image,
                fit: config.fit
            )
            root.addSubview(imageView)
            usedCustomVisual = true
        }

        if !usedCustomVisual {
            let builtin = buildBuiltinView(frame: frame, config: config)
            root.addSubview(builtin)
        } else if let hint = config.escapeHint, !hint.isEmpty {
            addFloatingHintPill(
                to: root,
                text: hint,
                fadeOutAfter: config.preview ? nil : 4.5
            )
        }

        if config.preview {
            // Transparent click-catcher above WKWebView/content so any click
            // dismisses the preview immediately.
            let catcher = PreviewClickCatcherView(frame: frame)
            catcher.autoresizingMask = [.width, .height]
            catcher.onClick = { [weak self] in
                self?.dismissFromLocalUserOnMain()
            }
            root.addSubview(catcher)
        }

        return root
    }

    private func buildImageView(
        frame: NSRect,
        image: NSImage,
        fit: String
    ) -> NSView {
        let container = NSView(frame: frame)
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.masksToBounds = true
        container.layer?.contentsGravity =
            (fit == "contain") ? .resizeAspect : .resizeAspectFill
        if let cgImage = image.cgImage(
            forProposedRect: nil,
            context: nil,
            hints: nil
        ) {
            container.layer?.contents = cgImage
        } else {
            container.layer?.contents = image
        }
        return container
    }

    private func buildHtmlView(frame: NSRect, htmlPath: String) -> WKWebView {
        let wkConfig = WKWebViewConfiguration()
        wkConfig.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: frame, configuration: wkConfig)
        webView.autoresizingMask = [.width, .height]
        webView.setValue(false, forKey: "drawsBackground")

        let fileURL = URL(fileURLWithPath: htmlPath)
        let dirURL = fileURL.deletingLastPathComponent()
        webView.loadFileURL(fileURL, allowingReadAccessTo: dirURL)
        return webView
    }

    private func buildBuiltinView(frame: NSRect, config: Config) -> NSView {
        let container = NSView(frame: frame)
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]

        // 1. Deep obsidian backdrop + subtle dot grid + ambient radial glows
        let backdrop = PrivacyBackdropView(frame: container.bounds)
        backdrop.wantsLayer = true
        backdrop.autoresizingMask = [.width, .height]
        container.addSubview(backdrop)

        // 2. Center hero stack: BaoCode emblem + live status pill + title/subtitle
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Soft animated golden halo behind the emblem
        let emblemHost = NSView()
        emblemHost.wantsLayer = true
        emblemHost.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            emblemHost.widthAnchor.constraint(equalToConstant: 120),
            emblemHost.heightAnchor.constraint(equalToConstant: 120),
        ])

        let haloLayer = CALayer()
        haloLayer.frame = CGRect(x: 10, y: 10, width: 100, height: 100)
        haloLayer.cornerRadius = 50
        haloLayer.backgroundColor = NSColor(
            calibratedRed: 0.98,
            green: 0.76,
            blue: 0.28,
            alpha: 0.22
        ).cgColor
        haloLayer.shadowColor = NSColor(
            calibratedRed: 0.98,
            green: 0.74,
            blue: 0.26,
            alpha: 1.0
        ).cgColor
        haloLayer.shadowOffset = .zero
        haloLayer.shadowRadius = 42
        haloLayer.shadowOpacity = 0.65
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.45
        pulse.toValue = 0.90
        pulse.duration = 3.2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        haloLayer.add(pulse, forKey: "baocodeGlowPulse")
        emblemHost.layer?.addSublayer(haloLayer)

        // Rounded squircle icon card with exact BaoCode pixel-mascot logo
        let logoBadge = BaoCodeLogoBadgeView(frame: NSRect(x: 12, y: 12, width: 96, height: 96))
        logoBadge.wantsLayer = true
        logoBadge.translatesAutoresizingMaskIntoConstraints = false
        emblemHost.addSubview(logoBadge)
        NSLayoutConstraint.activate([
            logoBadge.centerXAnchor.constraint(equalTo: emblemHost.centerXAnchor),
            logoBadge.centerYAnchor.constraint(equalTo: emblemHost.centerYAnchor),
            logoBadge.widthAnchor.constraint(equalToConstant: 96),
            logoBadge.heightAnchor.constraint(equalToConstant: 96),
        ])
        stack.addArrangedSubview(emblemHost)

        // Compact frosted brand + live-shield pill
        let statusPill = NSView()
        statusPill.wantsLayer = true
        statusPill.layer?.cornerRadius = 12
        statusPill.layer?.backgroundColor = NSColor(
            calibratedRed: 0.98,
            green: 0.78,
            blue: 0.34,
            alpha: 0.10
        ).cgColor
        statusPill.layer?.borderWidth = 1
        statusPill.layer?.borderColor = NSColor(
            calibratedRed: 0.98,
            green: 0.78,
            blue: 0.34,
            alpha: 0.28
        ).cgColor
        statusPill.translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = NSColor(
            calibratedRed: 0.99,
            green: 0.82,
            blue: 0.38,
            alpha: 1.0
        ).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let brandLabel = NSTextField(labelWithString: "BAOCODE PRIVACY SHIELD")
        brandLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        brandLabel.textColor = NSColor(
            calibratedRed: 0.99,
            green: 0.86,
            blue: 0.54,
            alpha: 0.92
        )
        brandLabel.translatesAutoresizingMaskIntoConstraints = false

        statusPill.addSubview(dot)
        statusPill.addSubview(brandLabel)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 11),
            dot.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),
            brandLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            brandLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -12),
            brandLabel.topAnchor.constraint(equalTo: statusPill.topAnchor, constant: 5),
            brandLabel.bottomAnchor.constraint(equalTo: statusPill.bottomAnchor, constant: -5),
        ])
        stack.addArrangedSubview(statusPill)

        // Title & Subtitle
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .centerX
        textStack.spacing = 8

        let titleText = (config.title?.isEmpty == false)
            ? config.title!
            : "Privacy Screen Active"
        let titleLabel = NSTextField(labelWithString: titleText)
        titleLabel.font = NSFont.systemFont(ofSize: 30, weight: .semibold)
        titleLabel.textColor = NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.99, alpha: 0.96)
        titleLabel.alignment = .center
        textStack.addArrangedSubview(titleLabel)

        let subtitleText = (config.subtitle?.isEmpty == false)
            ? config.subtitle!
            : "Remote session in progress — local screen is hidden"
        let subtitleLabel = NSTextField(labelWithString: subtitleText)
        subtitleLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .regular)
        subtitleLabel.textColor = NSColor(calibratedRed: 0.62, green: 0.67, blue: 0.76, alpha: 0.88)
        subtitleLabel.alignment = .center
        textStack.addArrangedSubview(subtitleLabel)

        stack.addArrangedSubview(textStack)

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -12),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 48),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -48),
        ])

        if let hint = config.escapeHint, !hint.isEmpty {
            addFloatingHintPill(to: container, text: hint, fadeOutAfter: nil)
        }

        return container
    }

    private func addFloatingHintPill(
        to parent: NSView,
        text: String,
        fadeOutAfter: TimeInterval?
    ) {
        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 14
        pill.layer?.backgroundColor = NSColor(
            calibratedWhite: 0.06,
            alpha: 0.68
        ).cgColor
        pill.layer?.borderWidth = 1
        pill.layer?.borderColor = NSColor(
            calibratedWhite: 1.0,
            alpha: 0.14
        ).cgColor
        pill.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = NSColor(calibratedWhite: 0.88, alpha: 0.88)
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)

        parent.addSubview(pill)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -6),
            pill.centerXAnchor.constraint(equalTo: parent.centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -32),
        ])

        if let delay = fadeOutAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak pill] in
                guard let pill = pill else { return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.8
                    pill.animator().alphaValue = 0.0
                }
            }
        }
    }

    // MARK: - Escape Hatch Monitors & Hotkey (Main Thread)

    private func installObserversAndMonitorsOnMain(preview: Bool) {
        removeObserversAndMonitorsOnMain()
        escTimestamps.removeAll()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenParametersChangedOnMain()
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyEventOnMain(event, preview: preview)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.handleKeyEventOnMain(event, preview: preview) == true {
                return nil
            }
            return event
        }
        registerCarbonHotKeyOnMain()
    }

    private func removeObserversAndMonitorsOnMain() {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        if let mon = globalKeyMonitor {
            NSEvent.removeMonitor(mon)
            globalKeyMonitor = nil
        }
        if let mon = localKeyMonitor {
            NSEvent.removeMonitor(mon)
            localKeyMonitor = nil
        }
        unregisterCarbonHotKeyOnMain()
        escTimestamps.removeAll()
    }

    private func cancelPreviewAutoHide() {
        previewAutoHideWorkItem?.cancel()
        previewAutoHideWorkItem = nil
    }

    @discardableResult
    private func handleKeyEventOnMain(_ event: NSEvent, preview: Bool) -> Bool {
        // Ignore synthetic key events injected by remote control.
        if let cg = event.cgEvent,
           cg.getIntegerValueField(.eventSourceUserData) == InputInjector.injectedEventUserData {
            return false
        }

        let keyCode = event.keyCode
        let mods = event.modifierFlags.intersection([.control, .option, .command, .shift])

        // Ctrl + Option + P (kVK_ANSI_P == 35) always dismisses immediately.
        if keyCode == UInt16(kVK_ANSI_P) && mods == [.control, .option] {
            dismissFromLocalUserOnMain()
            return true
        }

        // Escape key (kVK_Escape == 53)
        if keyCode == UInt16(kVK_Escape) {
            if preview {
                dismissFromLocalUserOnMain()
                return true
            }
            let now = ProcessInfo.processInfo.systemUptime
            escTimestamps.append(now)
            escTimestamps = escTimestamps.filter { now - $0 <= 1.5 }
            if escTimestamps.count >= 3 {
                escTimestamps.removeAll()
                dismissFromLocalUserOnMain()
                return true
            }
        }
        return false
    }

    private func registerCarbonHotKeyOnMain() {
        // Register Ctrl+Option+P globally via Carbon so dismissal works even
        // when Accessibility permission is not granted (view-only mode).
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData = userData else { return noErr }
                let controller = Unmanaged<PrivacyScreenController>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                DispatchQueue.main.async {
                    controller.dismissFromLocalUserOnMain()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &hotKeyHandlerRef
        )
        guard handlerStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(
            signature: OSType(0x4241_4F50), // 'BAOP'
            id: 1
        )
        let regStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_P),
            UInt32(controlKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if regStatus != noErr {
            unregisterCarbonHotKeyOnMain()
        }
    }

    private func unregisterCarbonHotKeyOnMain() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
            hotKeyHandlerRef = nil
        }
    }

    private func dismissFromLocalUserOnMain() {
        guard activeConfig != nil || !windows.isEmpty else { return }
        hide { [weak self] in
            self?.onUserDismissed?()
        }
    }
}

private final class PrivacyOverlayWindow: NSPanel {
    private let isPreviewMode: Bool
    var onPreviewDismiss: (() -> Void)?

    init(contentRect: NSRect, preview: Bool) {
        self.isPreviewMode = preview
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        // Keep sharingType at default .readOnly so SCShareableContent lists
        // this window and SCContentFilter(display:excludingWindows:) omits it
        // cleanly without leaving a black mask.
        sharingType = .readOnly
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        ignoresMouseEvents = !preview
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { isPreviewMode }
    override var canBecomeMain: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if isPreviewMode {
            onPreviewDismiss?()
        }
    }
}

private final class PreviewClickCatcherView: NSView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

/// Deep obsidian backdrop with subtle dot-matrix grid and dual ambient radial glows.
private final class PrivacyBackdropView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width
        let h = bounds.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Base deep obsidian vertical gradient
        let baseColors = [
            CGColor(colorSpace: colorSpace, components: [0.024, 0.029, 0.043, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.039, 0.047, 0.071, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.020, 0.024, 0.035, 1.0])!,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: w * 0.5, y: h),
                end: CGPoint(x: w * 0.5, y: 0),
                options: []
            )
        }

        // Subtle cool indigo glow (upper-left)
        let coolColors = [
            CGColor(colorSpace: colorSpace, components: [0.22, 0.30, 0.62, 0.16])!,
            CGColor(colorSpace: colorSpace, components: [0.22, 0.30, 0.62, 0.0])!,
        ] as CFArray
        if let coolGrad = CGGradient(colorsSpace: colorSpace, colors: coolColors, locations: [0.0, 1.0]) {
            let center = CGPoint(x: w * 0.22, y: h * 0.78)
            ctx.drawRadialGradient(
                coolGrad,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(w, h) * 0.42,
                options: []
            )
        }

        // Warm BaoCode gold ambient halo behind center hero
        let warmColors = [
            CGColor(colorSpace: colorSpace, components: [0.98, 0.76, 0.28, 0.15])!,
            CGColor(colorSpace: colorSpace, components: [0.96, 0.68, 0.22, 0.04])!,
            CGColor(colorSpace: colorSpace, components: [0.96, 0.68, 0.22, 0.0])!,
        ] as CFArray
        if let warmGrad = CGGradient(colorsSpace: colorSpace, colors: warmColors, locations: [0.0, 0.45, 1.0]) {
            let center = CGPoint(x: w * 0.5, y: h * 0.54)
            ctx.drawRadialGradient(
                warmGrad,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(w, h) * 0.34,
                options: []
            )
        }

        // Fine precision dot-matrix grid
        let spacing: CGFloat = 28
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.036])!)
        var y = spacing * 0.5
        while y < h {
            var x = spacing * 0.5
            while x < w {
                ctx.fill(CGRect(x: x, y: y, width: 1.5, height: 1.5))
                x += spacing
            }
            y += spacing
        }
    }
}

/// Rounded dark squircle badge rendering BaoCode's exact pixel mascot logo
/// (`assets/branding/logo.svg`, 56×42 grid) in a warm golden gradient.
private final class BaoCodeLogoBadgeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(roundedRect: rect, cornerWidth: 24, cornerHeight: 24, transform: nil)

        // Obsidian glass fill
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let bgColors = [
            CGColor(colorSpace: colorSpace, components: [0.10, 0.11, 0.15, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.045, 0.050, 0.068, 1.0])!,
        ] as CFArray
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                bgGrad,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Delicate golden hairline border
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.99, 0.84, 0.46, 0.34])!)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ctx.restoreGState()

        // BaoCode pixel mascot geometry in SVG coordinates (56×42, Y-down -> flipped to AppKit Y-up)
        let svgW: CGFloat = 56
        let svgH: CGFloat = 42
        let scale: CGFloat = 1.04
        let drawW = svgW * scale
        let drawH = svgH * scale
        let ox = (bounds.width - drawW) * 0.5
        let oy = (bounds.height - drawH) * 0.5

        let svgRects: [CGRect] = [
            CGRect(x: 14, y: 0, width: 28, height: 7),   // top crown
            CGRect(x: 7, y: 7, width: 7, height: 7),     // upper-left
            CGRect(x: 42, y: 7, width: 7, height: 7),    // upper-right
            CGRect(x: 0, y: 14, width: 7, height: 21),   // left ear
            CGRect(x: 49, y: 14, width: 7, height: 21),  // right ear
            CGRect(x: 14, y: 21, width: 8, height: 7),   // left eye
            CGRect(x: 35, y: 21, width: 8, height: 7),   // right eye
            CGRect(x: 7, y: 35, width: 42, height: 7),   // bottom chin
        ]

        let logoPath = CGMutablePath()
        for r in svgRects {
            // Convert SVG Y-down to CoreGraphics/AppKit Y-up
            let x = ox + r.origin.x * scale
            let y = oy + (svgH - r.origin.y - r.size.height) * scale
            logoPath.addRect(CGRect(x: x, y: y, width: r.size.width * scale, height: r.size.height * scale))
        }

        ctx.saveGState()
        ctx.addPath(logoPath)
        ctx.clip()
        let goldColors = [
            CGColor(colorSpace: colorSpace, components: [1.00, 0.94, 0.72, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.99, 0.83, 0.42, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.91, 0.67, 0.22, 1.0])!,
        ] as CFArray
        if let goldGrad = CGGradient(colorsSpace: colorSpace, colors: goldColors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                goldGrad,
                start: CGPoint(x: ox, y: oy + drawH),
                end: CGPoint(x: ox + drawW, y: oy),
                options: []
            )
        }
        ctx.restoreGState()
    }
}
