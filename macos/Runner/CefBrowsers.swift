import Cocoa
import FlutterMacOS

/// The side panel's browser (lib/browser/embedded/): CEF's view under the
/// window's Flutter view, which leaves its place see-through, so whatever
/// Flutter shows over it (menus, dialogs, their dimming) is over the page.
/// CEF comes from libbaocef.dylib (macos/BaoCef), loaded the first time a
/// browser opens; without it, none is offered. Its framework is the
/// browser plugin's, downloaded where Flutter says (`framework`), or one in
/// the app's (a build of one's own with it inside).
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

  /// Whether this build has the browser in it (libbaocef.dylib and the
  /// helpers: see embed.sh), and the system is one CEF runs on: the
  /// framework is a plugin's.
  var supported: Bool {
    guard #available(macOS 13, *), let frameworks else { return false }
    let files = FileManager.default
    return files.fileExists(atPath: frameworks.appendingPathComponent("libbaocef.dylib").path)
      && files.fileExists(atPath: frameworks.appendingPathComponent("BaoCode Helper.app").path)
  }

  /// The framework (`Chromium Embedded Framework.framework`): the plugin's,
  /// as Flutter says, else one in the app.
  var framework: String? {
    get {
      if let pluginFramework { return pluginFramework }
      guard let frameworks else { return nil }
      let inside = frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path
      return FileManager.default.fileExists(atPath: inside) ? inside : nil
    }
    set { pluginFramework = newValue }
  }
  private var pluginFramework: String?

  /// Whether CEF was started this run: once it is, its framework stays
  /// the one it was started with until the app quits.
  var running: Bool { started }

  func register(_ host: CefHost) { hosts[ObjectIdentifier(host)] = host }
  func unregister(_ host: CefHost) { hosts[ObjectIdentifier(host)] = nil }

  /// Loads the library and starts CEF, once: false if that failed.
  private func start() -> Bool {
    if started { return true }
    guard supported, let frameworks, let framework else { return false }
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
      return CefBrowsers.shared.hosts.values.first { $0.has(browser: Int(id)) }?.forward(nsEvent)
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
      _ = hosts.values.first { $0.created(id: id, parentAddress: parent) }
    }
    let host = hosts.values.first { $0.has(browser: id) }
    if event["event"] as? String == "devtools" {
      host?.snapshotted(browser: id, (event["result"] as? [String: Any])?["data"] as? String)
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

/// A window's pages: CEF's views under the Flutter view, each tab's in a
/// view of its own in its surface's [CefSurface] (the side panel's browser,
/// a file's preview…), where Flutter says (`frame`), the one in front of
/// each shown; and the clicks there sent to them while nothing of Flutter's
/// is over them (`interactive`). Flutter names the surfaces and tabs
/// (`surface`, `tab`: its ids). Channel `baocode/cef` (the main window's) or
/// `baocode/cef.<viewId>`.
final class CefHost {
  private let channel: FlutterMethodChannel
  private weak var flutter: FlutterViewController?
  private let router = CefRouter()
  private var surfaces: [Int: CefSurface] = [:]
  private var tabs: [Int: CefTab] = [:]
  private var mouseMonitor: Any?
  /// Waiting on the picture of a surface's page being taken.
  private var snapshots: [Int: [FlutterResult]] = [:]
  /// The press (down to up) began on the Flutter view.
  private var flutterPressed = false

  init(flutter: FlutterViewController, suffix: String) {
    self.flutter = flutter
    channel = FlutterMethodChannel(
      name: "baocode/cef" + suffix, binaryMessenger: flutter.engine.binaryMessenger)
    router.host = self
    if let content = flutter.view.superview {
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

  /// [id]'s, made (hidden, until it is placed) the first time.
  private func surface(_ id: Int) -> CefSurface? {
    if let surface = surfaces[id] { return surface }
    guard let flutter, let content = flutter.view.superview else { return nil }
    let surface = CefSurface()
    content.addSubview(surface.container, positioned: .below, relativeTo: flutter.view)
    surfaces[id] = surface
    return surface
  }

  /// The surface shown at [point] (in the content view's), if any.
  func surface(at point: NSPoint) -> CefSurface? {
    surfaces.values.first { !$0.container.isHidden && $0.container.frame.contains(point) }
  }

  func has(browser id: Int) -> Bool { tabs.values.contains { $0.browserId == id } }

  private func tab(of browser: Int) -> (Int, CefTab)? {
    tabs.first { $0.value.browserId == browser }.map { ($0.key, $0.value) }
  }

  /// A browser made in one of its tabs' views ([parentAddress]).
  func created(id: Int, parentAddress: UInt) -> Bool {
    guard
      let tab = tabs.values.first(where: {
        UInt(bitPattern: Unmanaged.passUnretained($0.view).toOpaque()) == parentAddress
      })
    else { return false }
    tab.browserId = id
    if let url = tab.pendingUrl {
      tab.pendingUrl = nil
      CefBrowsers.shared.load(id, url: url)
    }
    // Closed while it was being made.
    if tab.closing { CefBrowsers.shared.close(id) }
    return true
  }

  func send(_ event: [String: Any]) {
    guard let browser = event["id"] as? Int, let (key, tab) = tab(of: browser) else { return }
    if event["event"] as? String == "closed" {
      tab.view.removeFromSuperview()
      tabs[key] = nil
      if surfaces[tab.surface]?.selected == key { snapshotted(surface: tab.surface, nil) }
      if tab.closing { return }
    }
    var event = event
    event["tab"] = key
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
    guard let responder = flutter?.view.window?.firstResponder as? NSView,
      let browserId = tabs.values.first(where: { responder.isDescendant(of: $0.view) })?.browserId
    else { return false }
    CefBrowsers.shared.edit(browserId, command)
    return true
  }

  /// The picture of the page of the browser [id] (base64 JPEG), none if it
  /// failed.
  func snapshotted(browser id: Int, _ base64: String?) {
    guard let (_, tab) = tab(of: id) else { return }
    snapshotted(surface: tab.surface, base64)
  }

  private func snapshotted(surface: Int, _ base64: String?) {
    let waiting = snapshots.removeValue(forKey: surface) ?? []
    let picture = base64.flatMap { Data(base64Encoded: $0) }.map { FlutterStandardTypedData(bytes: $0) }
    for result in waiting { result(picture) }
  }

  func tearDown() {
    channel.setMethodCallHandler(nil)
    if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    mouseMonitor = nil
    for tab in tabs.values {
      tab.closing = true
      if let browserId = tab.browserId { CefBrowsers.shared.close(browserId) }
    }
    CefBrowsers.shared.unregister(self)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let key = args["tab"] as? Int
    let tab = key.flatMap { tabs[$0] }
    switch call.method {
    case "available":
      result(CefBrowsers.shared.supported)
    case "framework":
      // The plugin's framework, or none (turned off): whether there is
      // one now, and whether CEF already runs (on the one before).
      let path = args["path"] as? String
      let shared = CefBrowsers.shared
      if !shared.running {
        shared.framework =
          path.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
      }
      result(["ready": shared.framework != nil, "running": shared.running])
    case "open":
      guard let key, let surfaceId = args["surface"] as? Int, let surface = surface(surfaceId)
      else { return result(false) }
      let url = args["url"] as? String ?? "about:blank"
      if let tab {
        if let browserId = tab.browserId {
          CefBrowsers.shared.load(browserId, url: url)
        } else {
          tab.pendingUrl = url
        }
        return result(true)
      }
      let made = CefTab(surface: surfaceId, frame: surface.container.bounds)
      // In front where nothing is yet (a page of its own has only it).
      if surface.selected == nil { surface.selected = key }
      made.isHidden = key != surface.selected
      surface.container.addSubview(made.view)
      tabs[key] = made
      let ok = CefBrowsers.shared.open(in: made.view, url: url)
      if !ok {
        made.view.removeFromSuperview()
        tabs[key] = nil
      }
      result(ok)
    case "load":
      if let url = args["url"] as? String {
        if let browserId = tab?.browserId {
          CefBrowsers.shared.load(browserId, url: url)
        } else {
          tab?.pendingUrl = url
        }
      }
      result(nil)
    case "select":
      if let key, let surfaceId = args["surface"] as? Int, let surface = surface(surfaceId) {
        surface.selected = key
        for (other, tab) in tabs where tab.surface == surfaceId && !tab.closing {
          tab.isHidden = other != key
        }
        takeKeyboard(from: surface, hiddenOnly: true)
      }
      result(nil)
    case "navigate":
      if let browserId = tab?.browserId, let action = args["action"] as? Int {
        CefBrowsers.shared.navigate(browserId, action: action)
      }
      result(nil)
    case "focus":
      if let browserId = tab?.browserId {
        CefBrowsers.shared.focus(browserId, args["focused"] as? Bool ?? false)
      }
      result(nil)
    case "frame":
      if let surfaceId = args["surface"] as? Int, let surface = surface(surfaceId) {
        place(surface, args)
      }
      result(nil)
    case "drop":
      // A surface no longer wanted, its tabs closed before.
      if let surfaceId = args["surface"] as? Int, let surface = surfaces.removeValue(forKey: surfaceId) {
        takeKeyboard(from: surface)
        snapshotted(surface: surfaceId, nil)
        surface.container.isHidden = true
        // Its tabs' views go as CEF closes them; then it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
          surface.container.removeFromSuperview()
        }
      }
      result(nil)
    case "snapshot":
      guard let surfaceId = args["surface"] as? Int,
        let browserId = surfaces[surfaceId]?.selected.flatMap({ tabs[$0] })?.browserId
      else { return result(nil) }
      snapshots[surfaceId, default: []].append(result)
      if snapshots[surfaceId]?.count == 1 { CefBrowsers.shared.snapshot(browserId) }
    case "close":
      if let tab {
        tab.closing = true
        tab.isHidden = true
        if let browserId = tab.browserId { CefBrowsers.shared.close(browserId) }
      }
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

  /// The Flutter view's mouse events over a page, given to its controller
  /// here: AppKit loses them on their way up from the view (the page under
  /// it), so a press there would not close the menu over the page, nor a
  /// sash dragged over it follow. The pages' own, and all elsewhere, as
  /// they are.
  private func route(_ event: NSEvent) -> NSEvent? {
    guard NSApp.isActive, let flutter, let content = flutter.view.superview,
      event.window === content.window
    else { return event }
    let over = surface(at: content.convert(event.locationInWindow, from: nil))
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      let hit = content.superview.flatMap { content.hitTest($0.convert(event.locationInWindow, from: nil)) }
      flutterPressed = hit?.isDescendant(of: flutter.view) ?? false
    case .scrollWheel:
      guard let over, !over.interactive else { return event }
      flutter.scrollWheel(with: event)
      return nil
    default:
      break
    }
    guard flutterPressed, over != nil else { return event }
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

  /// Where [surface] shows, in the window's points from its top left, and
  /// whether it takes clicks: hidden with none.
  private func place(_ surface: CefSurface, _ args: [String: Any]) {
    let container = surface.container
    guard let content = container.superview,
      let x = args["x"] as? Double, let y = args["y"] as? Double,
      let width = args["width"] as? Double, let height = args["height"] as? Double
    else {
      container.isHidden = true
      surface.interactive = false
      takeKeyboard(from: surface)
      return
    }
    let top = content.isFlipped ? y : content.bounds.height - y - height
    let frame = NSRect(x: x, y: top, width: width, height: height)
    if container.frame != frame { container.frame = frame }
    container.isHidden = false
    surface.interactive = args["interactive"] as? Bool ?? true
    if !surface.interactive { takeKeyboard(from: surface) }
  }

  /// The keyboard back to Flutter from [surface]'s page (one hidden in it,
  /// [hiddenOnly]), once something of Flutter's is over it (a menu, the
  /// search palette) or it is gone: what is typed is for that, and AppKit
  /// gives no click to the Flutter view while the page keeps the keyboard.
  private func takeKeyboard(from surface: CefSurface, hiddenOnly: Bool = false) {
    guard let window = surface.container.window, let flutter,
      let responder = window.firstResponder as? NSView,
      responder.isDescendant(of: surface.container),
      !hiddenOnly || responder.isHiddenOrHasHiddenAncestor
    else { return }
    window.makeFirstResponder(flutter.view)
  }
}

/// Where a surface's pages show: its container, placed by Flutter; the tab
/// in front; whether the clicks there are its.
final class CefSurface {
  let container = CefContainer()
  var selected: Int?
  var interactive = false {
    didSet {
      #if DEBUG
      if interactive != oldValue { NSLog("[cef] clicks over the page go to %@", interactive ? "the page" : "Flutter") }
      #endif
    }
  }

  init() { container.isHidden = true }
}

/// A tab's: the view its browser is made in, as big as its surface.
final class CefTab {
  let surface: Int
  let view: NSView
  var browserId: Int?
  /// What to load once the browser is made, if asked meanwhile.
  var pendingUrl: String?
  /// Closed: gone once CEF says, Flutter not told.
  var closing = false

  init(surface: Int, frame: NSRect) {
    self.surface = surface
    view = NSView(frame: frame)
    view.autoresizingMask = [.width, .height]
  }

  var isHidden: Bool {
    get { view.isHidden }
    set { if view.isHidden != newValue { view.isHidden = newValue } }
  }
}

/// Where CEF puts its views; kept to the top as the window is resized,
/// until Flutter places it again.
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

/// Over the Flutter view, as FileDropView is: hands the clicks over a page
/// to it (CEF's view, under the Flutter view) while nothing of Flutter's is
/// over it, and answers no other.
final class CefRouter: NSView {
  weak var host: CefHost?

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let surface = host?.surface(at: point), surface.interactive else { return nil }
    return surface.container.hitTest(point)
  }
}
