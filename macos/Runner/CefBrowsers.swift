import Cocoa
import FlutterMacOS

/// The side panel's browser (lib/browser/embedded/): CEF's view under the
/// window's Flutter view, which leaves its place see-through, so whatever
/// Flutter shows over it (menus, dialogs, their dimming) is over the page.
/// CEF comes from libbaocef.dylib (macos/BaoCef), loaded the first time a
/// browser opens; without it, none is offered.
final class CefBrowsers {
  static let shared = CefBrowsers()

  private typealias Event = @convention(c) (UnsafePointer<CChar>?) -> Void
  private typealias Key = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Bool
  private typealias Start = @convention(c) (
    UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Event,
    Key
  ) -> Bool
  private typealias Create = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void
  private typealias Load = @convention(c) (Int32, UnsafePointer<CChar>) -> Void
  private typealias Navigate = @convention(c) (Int32, Int32) -> Void
  private typealias Focus = @convention(c) (Int32, Bool) -> Void
  private typealias Close = @convention(c) (Int32) -> Void
  private typealias Edit = @convention(c) (Int32, UnsafePointer<CChar>) -> Void
  private typealias Snapshot = @convention(c) (Int32) -> Void
  private typealias Shutdown = @convention(c) () -> Void

  private var library: UnsafeMutableRawPointer?
  private var started = false
  private var create: Create?
  private var load: Load?
  private var navigate: Navigate?
  private var focus: Focus?
  private var close: Close?
  private var edit: Edit?
  private var snapshot: Snapshot?
  private var shutdown: Shutdown?

  /// Each window's browser host, while it has one.
  private var hosts: [ObjectIdentifier: CefHost] = [:]

  private var frameworks: URL? { Bundle.main.privateFrameworksURL }

  /// Whether this build has CEF in it (see embed.sh), and the system is
  /// one CEF runs on.
  var available: Bool {
    guard #available(macOS 13, *), let frameworks else { return false }
    let files = FileManager.default
    return files.fileExists(atPath: frameworks.appendingPathComponent("libbaocef.dylib").path)
      && files.fileExists(
        atPath: frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path)
  }

  func register(_ host: CefHost) { hosts[ObjectIdentifier(host)] = host }
  func unregister(_ host: CefHost) { hosts[ObjectIdentifier(host)] = nil }

  /// Loads the library and starts CEF, once: false if that failed.
  private func start() -> Bool {
    if started { return true }
    guard available, let frameworks else { return false }
    guard let library = dlopen(frameworks.appendingPathComponent("libbaocef.dylib").path, RTLD_NOW)
    else {
      NSLog("[cef] %@", String(cString: dlerror()))
      return false
    }
    self.library = library
    func symbol<T>(_ name: String, _: T.Type) -> T? {
      dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
    }
    guard let start = symbol("baocef_start", Start.self) else { return false }
    create = symbol("baocef_create", Create.self)
    load = symbol("baocef_load", Load.self)
    navigate = symbol("baocef_navigate", Navigate.self)
    focus = symbol("baocef_focus", Focus.self)
    close = symbol("baocef_close", Close.self)
    edit = symbol("baocef_edit", Edit.self)
    snapshot = symbol("baocef_snapshot", Snapshot.self)
    shutdown = symbol("baocef_shutdown", Shutdown.self)

    let framework = frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path
    let helper = frameworks.appendingPathComponent(
      "BaoCode Helper.app/Contents/MacOS/BaoCode Helper"
    ).path
    // The app's data folder's when it is moved (BAOCODE_DATA_DIR, as a
    // second copy run beside the first has it): CEF takes one copy's.
    let cache: String
    if let data = ProcessInfo.processInfo.environment["BAOCODE_DATA_DIR"], !data.isEmpty {
      cache = URL(fileURLWithPath: data).appendingPathComponent("Browser").path
    } else {
      let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      cache = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.baocode.desktop")
        .appendingPathComponent("Browser").path
    }
    let locale = Locale.preferredLanguages.first ?? "en-US"
    let event: Event = { json in
      guard let json else { return }
      let text = String(cString: json)
      DispatchQueue.main.async { CefBrowsers.shared.received(text) }
    }
    let key: Key = { id, event in
      guard let event else { return false }
      let nsEvent = Unmanaged<NSEvent>.fromOpaque(event).takeUnretainedValue()
      return CefBrowsers.shared.hosts.values.first { $0.browserId == Int(id) }?.forward(nsEvent)
        ?? false
    }
    guard start(framework, helper, cache, locale, event, key) else { return false }
    started = true
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.shutdown?() }
    return true
  }

  private func received(_ text: String) {
    guard let data = text.data(using: .utf8),
      let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let id = event["id"] as? Int
    else { return }
    if event["event"] as? String == "created", let parent = event["parent"] as? UInt {
      hosts.values.first { $0.owns(parentAddress: parent) }?.created(id: id)
    }
    let host = hosts.values.first { $0.browserId == id }
    if event["event"] as? String == "devtools" {
      host?.snapshotted((event["result"] as? [String: Any])?["data"] as? String)
    } else {
      host?.send(event)
    }
  }

  func open(in view: NSView, url: String) -> Bool {
    guard start(), let create else { return false }
    url.withCString { create(Unmanaged.passUnretained(view).toOpaque(), $0) }
    return true
  }

  func load(_ id: Int, url: String) { url.withCString { load?(Int32(id), $0) } }
  func navigate(_ id: Int, action: Int) { navigate?(Int32(id), Int32(action)) }
  func focus(_ id: Int, _ focused: Bool) { focus?(Int32(id), focused) }
  func close(_ id: Int) { close?(Int32(id)) }
  func edit(_ id: Int, _ command: String) { command.withCString { edit?(Int32(id), $0) } }
  func snapshot(_ id: Int) { snapshot?(Int32(id)) }
}

/// A window's browser: its view (CEF's, in [container]) under the Flutter
/// view, where Flutter says (`frame`), and the clicks there sent to it while
/// nothing of Flutter's is over it (`interactive`). Channel `baocode/cef`
/// (the main window's) or `baocode/cef.<viewId>`.
final class CefHost {
  private let channel: FlutterMethodChannel
  private weak var flutter: FlutterViewController?
  private let container = CefContainer()
  private let router = CefRouter()
  private(set) var browserId: Int?
  /// What to load once the browser is made, if asked meanwhile.
  private var pendingUrl: String?
  private var opening = false
  private var mouseMonitor: Any?
  /// Waiting on the picture of the page being taken.
  private var snapshots: [FlutterResult] = []
  /// The press (down to up) began on the Flutter view.
  private var flutterPressed = false

  init(flutter: FlutterViewController, suffix: String) {
    self.flutter = flutter
    channel = FlutterMethodChannel(
      name: "baocode/cef" + suffix, binaryMessenger: flutter.engine.binaryMessenger)
    container.isHidden = true
    router.container = container
    if let content = flutter.view.superview {
      content.addSubview(container, positioned: .below, relativeTo: flutter.view)
      router.frame = content.bounds
      router.autoresizingMask = [.width, .height]
      content.addSubview(router, positioned: .above, relativeTo: flutter.view)
    }
    CefBrowsers.shared.register(self)
    mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.mouseEvents) { [weak self] event in
      self?.route(event) ?? event
    }
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result) ?? result(nil)
    }
  }

  func owns(parentAddress: UInt) -> Bool {
    UInt(bitPattern: Unmanaged.passUnretained(container).toOpaque()) == parentAddress
  }

  func created(id: Int) {
    browserId = id
    opening = false
    if let url = pendingUrl {
      pendingUrl = nil
      CefBrowsers.shared.load(id, url: url)
    }
  }

  func send(_ event: [String: Any]) {
    if event["event"] as? String == "closed" {
      browserId = nil
      snapshotted(nil)
    }
    channel.invokeMethod("event", arguments: event)
  }

  /// A shortcut the page left alone, to Flutter, as if it had the keyboard.
  func forward(_ event: NSEvent) -> Bool {
    guard let flutter else { return false }
    switch event.type {
    case .keyDown: flutter.keyDown(with: event)
    case .keyUp: flutter.keyUp(with: event)
    default: return false
    }
    return true
  }

  /// Gives the Edit menu's [command] to the page, if it has the keyboard:
  /// whether it did.
  func edit(_ command: String) -> Bool {
    guard let browserId, let responder = container.window?.firstResponder as? NSView,
      responder.isDescendant(of: container)
    else { return false }
    CefBrowsers.shared.edit(browserId, command)
    return true
  }

  /// The picture of the page asked for (base64 JPEG), none if it failed.
  func snapshotted(_ base64: String?) {
    let waiting = snapshots
    snapshots = []
    let picture = base64.flatMap { Data(base64Encoded: $0) }.map { FlutterStandardTypedData(bytes: $0) }
    for result in waiting { result(picture) }
  }

  func tearDown() {
    channel.setMethodCallHandler(nil)
    if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    mouseMonitor = nil
    if let browserId { CefBrowsers.shared.close(browserId) }
    CefBrowsers.shared.unregister(self)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "available":
      result(CefBrowsers.shared.available)
    case "open":
      let url = args["url"] as? String ?? "about:blank"
      if let browserId {
        CefBrowsers.shared.load(browserId, url: url)
        result(true)
      } else if opening {
        pendingUrl = url
        result(true)
      } else {
        opening = CefBrowsers.shared.open(in: container, url: url)
        result(opening)
      }
    case "load":
      if let browserId, let url = args["url"] as? String {
        CefBrowsers.shared.load(browserId, url: url)
      }
      result(nil)
    case "navigate":
      if let browserId, let action = args["action"] as? Int {
        CefBrowsers.shared.navigate(browserId, action: action)
      }
      result(nil)
    case "focus":
      if let browserId { CefBrowsers.shared.focus(browserId, args["focused"] as? Bool ?? false) }
      result(nil)
    case "frame":
      place(args)
      result(nil)
    case "snapshot":
      guard let browserId else { return result(nil) }
      snapshots.append(result)
      if snapshots.count == 1 { CefBrowsers.shared.snapshot(browserId) }
    case "close":
      if let browserId { CefBrowsers.shared.close(browserId) }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static let mouseEvents: NSEvent.EventTypeMask = [
    .leftMouseDown, .leftMouseDragged, .leftMouseUp,
    .rightMouseDown, .rightMouseDragged, .rightMouseUp,
    .otherMouseDown, .otherMouseDragged, .otherMouseUp, .scrollWheel,
  ]

  /// The Flutter view's mouse events over the page, given to its controller
  /// here: AppKit loses them on their way up from the view (the page under
  /// it), so a press there would not close the menu over the page, nor a
  /// sash dragged over it follow. The page's own, and all elsewhere, as
  /// they are.
  private func route(_ event: NSEvent) -> NSEvent? {
    guard NSApp.isActive, let flutter, let window = container.window, event.window === window,
      let content = container.superview
    else { return event }
    let overPage =
      !container.isHidden && container.frame.contains(content.convert(event.locationInWindow, from: nil))
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      let hit = content.superview.flatMap { content.hitTest($0.convert(event.locationInWindow, from: nil)) }
      flutterPressed = hit?.isDescendant(of: flutter.view) ?? false
    case .scrollWheel:
      guard overPage, !router.interactive else { return event }
      flutter.scrollWheel(with: event)
      return nil
    default:
      break
    }
    guard flutterPressed, overPage else { return event }
    switch event.type {
    case .leftMouseDown: flutter.mouseDown(with: event)
    case .leftMouseDragged: flutter.mouseDragged(with: event)
    case .leftMouseUp: flutter.mouseUp(with: event)
    case .rightMouseDown: flutter.rightMouseDown(with: event)
    case .rightMouseDragged: flutter.rightMouseDragged(with: event)
    case .rightMouseUp: flutter.rightMouseUp(with: event)
    case .otherMouseDown: flutter.otherMouseDown(with: event)
    case .otherMouseDragged: flutter.otherMouseDragged(with: event)
    case .otherMouseUp: flutter.otherMouseUp(with: event)
    default: return event
    }
    return nil
  }

  /// Where the page shows, in the window's points from its top left, and
  /// whether it takes clicks: hidden with none.
  private func place(_ args: [String: Any]) {
    guard let content = container.superview,
      let x = args["x"] as? Double, let y = args["y"] as? Double,
      let width = args["width"] as? Double, let height = args["height"] as? Double
    else {
      container.isHidden = true
      router.interactive = false
      takeKeyboard()
      return
    }
    let top = content.isFlipped ? y : content.bounds.height - y - height
    let frame = NSRect(x: x, y: top, width: width, height: height)
    if container.frame != frame { container.frame = frame }
    container.isHidden = false
    router.interactive = args["interactive"] as? Bool ?? true
    if !router.interactive { takeKeyboard() }
  }

  /// The keyboard back to Flutter from the page, once something of
  /// Flutter's is over it (a menu, the search palette) or it is gone: what
  /// is typed is for that, and AppKit gives no click to the Flutter view
  /// while the page keeps the keyboard.
  private func takeKeyboard() {
    guard let window = container.window, let flutter,
      let responder = window.firstResponder as? NSView, responder.isDescendant(of: container)
    else { return }
    window.makeFirstResponder(flutter.view)
  }
}

/// Where CEF puts its view; kept to the top as the window is resized, until
/// Flutter places it again.
final class CefContainer: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    autoresizingMask = [.minYMargin]
  }

  convenience init() { self.init(frame: .zero) }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not used")
  }
}

/// Over the Flutter view, as FileDropView is: hands the clicks over the
/// page to it (CEF's view, under the Flutter view) while nothing of
/// Flutter's is over it, and answers no other.
final class CefRouter: NSView {
  weak var container: CefContainer?

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard interactive, let container, !container.isHidden, container.frame.contains(point)
    else { return nil }
    return container.hitTest(point)
  }

  var interactive = false {
    didSet {
      #if DEBUG
      if interactive != oldValue { NSLog("[cef] clicks over the page go to %@", interactive ? "the page" : "Flutter") }
      #endif
    }
  }
}
