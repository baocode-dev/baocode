import 'dart:async';
import 'dart:io' show Directory, File, FileSystemEvent, Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// A tab of the side panel's browser: a page of its own (a browser of
/// CEF's, made once something is opened in it), and what it is at.
class EmbeddedBrowserTab {
  EmbeddedBrowserTab._(this.id);

  /// Tells it from the others, to the window.
  final int id;

  /// Whether its browser was asked for (made, or being made).
  bool get opened => _opened;
  bool _opened = false;

  String get url => _url;
  String _url = '';

  String get title => _title;
  String _title = '';

  bool get loading => _loading;
  bool _loading = false;

  bool get canGoBack => _canGoBack;
  bool _canGoBack = false;

  bool get canGoForward => _canGoForward;
  bool _canGoForward = false;

  /// What the last load that failed said; none once another loads.
  String? get error => _error;
  String? _error;

  /// What its tab says: the page's title, else its address; none before
  /// anything is opened in it.
  String? get label => _title.isNotEmpty
      ? _title
      : _url.isNotEmpty
      ? _url
      : null;

  /// The file it shows, one of this machine's ([url] a `file:` one).
  String? get file {
    final uri = Uri.tryParse(_url);
    return uri != null && uri.isScheme('file') ? uri.toFilePath() : null;
  }
}

/// Where pages of CEF's show in the window (each a view of the window's,
/// placed where its [EmbeddedBrowserHole] is): the side panel's browser
/// ([EmbeddedBrowser]), a file's preview ([EmbeddedPage]).
abstract class EmbeddedSurface extends ChangeNotifier {
  /// Tells it from the others, to the window.
  int get _surface;

  /// The hole its page shows in now; none while it shows nowhere.
  RenderEmbeddedBrowserHole? get _shownHole;

  /// Whether its page shows in [slot]'s view (in its only one, for none).
  bool showsIn(EmbeddedBrowserSlot? slot);

  /// What its page showed when it last left a view, for the views it is
  /// not in.
  ui.Image? get picture => null;

  void _attach(RenderEmbeddedBrowserHole hole);
  void _detach(RenderEmbeddedBrowserHole hole);

  /// Where it was placed last, as the window was told.
  ({Rect rect, bool interactive})? _placed;
}

/// The side panel's browser: its tabs, each a page of CEF's, shown under
/// the window's Flutter view (macos/Runner/CefBrowsers.swift) where
/// [EmbeddedBrowserHole] leaves it see-through, so Flutter's menus and
/// dialogs are over it as over anything else; the one in front shown, the
/// others hidden. One for the main window; macOS only, in builds with CEF
/// (macos/BaoCef). Shown in one view at a time (an [EmbeddedBrowserSlot]
/// each, as two side panels have), the one last used; the others show a
/// picture of it, taken as it left them. A tab on a file of this machine's
/// (a web page an agent writes) loads it again as its folder changes.
class EmbeddedBrowser extends EmbeddedSurface {
  EmbeddedBrowser._(String channel) : _channel = MethodChannel(channel) {
    _channel.setMethodCallHandler(_handle);
  }

  static final instance = EmbeddedBrowser._('baocode/cef');

  @override
  int get _surface => 0;

  // Ids of the tabs (its, and the pages') and surfaces, the window's.
  static int _lastTab = 0;
  static int _lastSurface = 0;

  /// The pages of their own there are, by their tab's id.
  final Map<int, EmbeddedPage> _pages = {};

  /// Opens [url], a link from a page of its own (a preview's link to a
  /// new window), where the browser shows: else in a tab here.
  Future<void> Function(String url)? openElsewhere;

  final MethodChannel _channel;

  /// Whether this build and system can have it (the build's part of it
  /// there, see macos/BaoCef): false until [init] says. CEF's framework is
  /// the browser plugin's (browser_plugin.dart), [available] once it is
  /// given.
  bool get supported => _supported;
  bool _supported = false;

  /// Whether it is there to use: [supported], and the plugin's framework
  /// given ([useFramework]).
  bool get available => _supported && _framework;
  bool _framework = false;

  /// Whether CEF was started this run: it stays on its framework, and its
  /// processes stay, until the app quits.
  bool get running => _running;
  bool _running = false;

  /// Asks the window whether it has a browser to offer, once.
  Future<void> init() => _inited ??= _init();
  Future<void>? _inited;

  Future<void> _init() async {
    if (kIsWeb || !Platform.isMacOS) return;
    try {
      _supported = await _channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      _supported = false;
    }
    if (_supported) notifyListeners();
  }

  /// Gives the window CEF's framework at [path] (the plugin's), or takes
  /// it away (none: turned off), its tabs closed: whether it is
  /// [available] now.
  Future<bool> useFramework(String? path) async {
    if (!_supported) return false;
    final state = await _channel.invokeMapMethod<String, Object?>('framework', {
      'path': path,
    });
    _running = state?['running'] == true;
    final framework = path != null && state?['ready'] == true;
    if (!framework) {
      for (final tab in [..._tabs]) {
        close(tab);
      }
      _failed = false;
    }
    if (framework != _framework) {
      _framework = framework;
      notifyListeners();
    }
    return framework;
  }

  List<EmbeddedBrowserTab> get tabs => List.unmodifiable(_tabs);
  final _tabs = <EmbeddedBrowserTab>[];

  /// The tab in front; none with no tabs.
  EmbeddedBrowserTab? get current => _current;
  EmbeddedBrowserTab? _current;

  /// Whether the tab in front has a page (its browser made, or being made).
  bool get opened => _current?.opened ?? false;

  /// Failed to start: the build's CEF did not load.
  bool get failed => _failed;
  bool _failed = false;

  // The tab in front's.
  String get url => _current?.url ?? '';
  String get title => _current?.title ?? '';
  bool get loading => _current?.loading ?? false;
  bool get canGoBack => _current?.canGoBack ?? false;
  bool get canGoForward => _current?.canGoForward ?? false;
  String? get error => _current?.error;

  /// Opens [input] (an address, or words to search for) in the tab in
  /// front, a tab made if there is none.
  Future<void> go(String input) async {
    final url = addressOf(input);
    if (url == null) return;
    final tab = _current ?? _add(url);
    await _load(tab, url);
  }

  /// A tab after the one in front, in front: [url] opened in it, else
  /// nothing yet (its address to type).
  Future<EmbeddedBrowserTab> newTab([String? url]) async {
    final tab = _add(url);
    if (url != null) await _load(tab, url);
    return tab;
  }

  /// [url] in a tab: the tab already on it if there is one, brought to the
  /// front and loaded again; else a new one.
  Future<void> show(String url) async {
    final tab = _tabs.where((tab) => tab.url == url).firstOrNull;
    if (tab == null) {
      await newTab(url);
      return;
    }
    select(tab);
    _navigate(tab, 2);
  }

  EmbeddedBrowserTab _add([String? url]) {
    final tab = EmbeddedBrowserTab._(++_lastTab).._url = url ?? '';
    final at = _current == null ? _tabs.length : _tabs.indexOf(_current!) + 1;
    _tabs.insert(at, tab);
    select(tab);
    return tab;
  }

  Future<void> _load(
    EmbeddedBrowserTab tab,
    String url, {
    int surface = 0,
  }) async {
    tab._error = null;
    if (!tab._opened) {
      tab
        .._opened = true
        .._url = url;
      notifyListeners();
      final ok = await _channel.invokeMethod<bool>('open', {
        'tab': tab.id,
        'surface': surface,
        'url': url,
      });
      if (ok == true) {
        _running = true;
      } else {
        _failed = true;
        tab._opened = false;
        notifyListeners();
      }
      return;
    }
    await _channel.invokeMethod<void>('load', {'tab': tab.id, 'url': url});
  }

  /// Brings [tab] to the front.
  void select(EmbeddedBrowserTab tab) {
    if (!_tabs.contains(tab)) return;
    if (_current != tab) {
      _current = tab;
      notifyListeners();
    }
    _channel.invokeMethod<void>('select', {'tab': tab.id, 'surface': 0});
  }

  /// Closes [tab], its page with it: the next one to the front if it was
  /// there (else the one before).
  void close(EmbeddedBrowserTab tab) {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    _tabs.removeAt(index);
    _unwatch(tab);
    if (tab._opened) {
      _channel.invokeMethod<void>('close', {'tab': tab.id});
    }
    if (_current == tab) {
      _current = _tabs.isEmpty ? null : _tabs[index.clamp(0, _tabs.length - 1)];
      if (_current case final next?) {
        _channel.invokeMethod<void>('select', {'tab': next.id, 'surface': 0});
      }
    }
    notifyListeners();
  }

  /// [tab] moved to [index] among the others.
  void move(EmbeddedBrowserTab tab, int index) {
    final from = _tabs.indexOf(tab);
    if (from < 0) return;
    _tabs.removeAt(from);
    _tabs.insert(index.clamp(0, _tabs.length), tab);
    notifyListeners();
  }

  void back() => _navigateCurrent(0);
  void forward() => _navigateCurrent(1);
  void reload() => _navigateCurrent(2);
  void stop() => _navigateCurrent(3);

  void _navigateCurrent(int action) {
    if (_current case final tab?) _navigate(tab, action);
  }

  /// 0 back, 1 forward, 2 reload, 3 stop.
  void _navigate(EmbeddedBrowserTab tab, int action) {
    if (!tab._opened) return;
    _channel.invokeMethod<void>('navigate', {'tab': tab.id, 'action': action});
  }

  /// The address [input] means: as it is with a scheme, https for a host
  /// (`example.com`, `localhost:3000`), otherwise a search for it; none
  /// for nothing.
  @visibleForTesting
  static String? addressOf(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(text) &&
        !RegExp(r'^[^/\s]+:\d+(/|$)').hasMatch(text)) {
      return text;
    }
    // A path of this machine's: its file.
    if (text.startsWith('/') || text.startsWith('~/')) {
      final home = Platform.environment['HOME'] ?? '';
      final path = text.startsWith('~/') ? '$home${text.substring(1)}' : text;
      return Uri.file(path).toString();
    }
    final host = RegExp(
      r'^(localhost|\d{1,3}(\.\d{1,3}){3}|[^\s/]+\.[a-zA-Z]{2,})(:\d+)?(/\S*)?$',
    );
    if (!text.contains(' ') && host.hasMatch(text)) {
      final local =
          text.startsWith('localhost') ||
          text.startsWith('127.') ||
          text.startsWith('0.0.0.0');
      return '${local ? 'http' : 'https'}://$text';
    }
    return 'https://www.google.com/search?q=${Uri.encodeQueryComponent(text)}';
  }

  Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'event') return null;
    final event = Map<String, Object?>.from(call.arguments as Map);
    final id = event['tab'] as int?;
    final page = _pages[id];
    final tab = _tabs.where((tab) => tab.id == id).firstOrNull ?? page?.tab;
    switch (event['event']) {
      case 'popup':
        // A link to a new window: a tab of its own, after its page's.
        if (event['url'] case final String url when url.isNotEmpty) {
          if (page != null) {
            await (openElsewhere?.call(url) ?? newTab(url));
            return null;
          }
          if (tab != null) select(tab);
          await newTab(url);
        }
        return null;
      case _ when tab == null:
        return null;
      case 'error':
        tab._error = event['text'] as String?;
      case 'closed':
        tab
          .._opened = false
          .._loading = false;
      default:
        // None until the first page commits: the address asked for stays.
        if (event['url'] case final String url when url.isNotEmpty) {
          tab._url = url;
        }
        tab._title = event['title'] as String? ?? tab._title;
        final loading = event['loading'] as bool? ?? tab._loading;
        if (loading && !tab._loading) tab._error = null;
        tab
          .._loading = loading
          .._canGoBack = event['back'] as bool? ?? tab._canGoBack
          .._canGoForward = event['forward'] as bool? ?? tab._canGoForward;
        _watch(tab);
    }
    (page ?? this).notifyListeners();
    return null;
  }

  // A tab on a file: loaded again as its folder changes (the page, its
  // styles and scripts beside it), once the changes stop.

  final Map<
    EmbeddedBrowserTab,
    ({String folder, StreamSubscription<FileSystemEvent> watch})
  >
  _watches = {};
  final Map<EmbeddedBrowserTab, Timer> _reloads = {};

  void _watch(EmbeddedBrowserTab tab) {
    final file = tab.file;
    final folder = file == null ? null : File(file).parent.path;
    if (_watches[tab]?.folder == folder) return;
    _unwatch(tab);
    // Not a folder of everything (the home folder, the disk's).
    if (folder == null ||
        folder == '/' ||
        folder == Platform.environment['HOME'] ||
        !Directory(folder).existsSync()) {
      return;
    }
    final watch = Directory(folder)
        .watch(recursive: true)
        .where((event) => !_ignored(event.path))
        .listen(
          (_) {
            _reloads[tab]?.cancel();
            _reloads[tab] = Timer(const Duration(milliseconds: 200), () {
              _reloads.remove(tab);
              if (_tabs.contains(tab) || _pages[tab.id]?.tab == tab) {
                _navigate(tab, 2);
              }
            });
          },
          // A folder that cannot be watched: loaded by hand.
          onError: (Object _) => _unwatch(tab),
        );
    _watches[tab] = (folder: folder, watch: watch);
  }

  static bool _ignored(String path) =>
      path.contains('/.git/') ||
      path.contains('/node_modules/') ||
      path.endsWith('.DS_Store');

  void _unwatch(EmbeddedBrowserTab tab) {
    unawaited(_watches.remove(tab)?.watch.cancel());
    _reloads.remove(tab)?.cancel();
  }

  // Where the page shows: the hole of the slot it is shown in, checked
  // after each frame.

  /// The holes there are, the one shown in last at the end.
  final _holes = <RenderEmbeddedBrowserHole>[];
  EmbeddedBrowserSlot? _shownIn;
  int _moves = 0;
  bool _watching = false;

  @override
  ui.Image? get picture => _picture;
  ui.Image? _picture;

  /// Whether the page is in [slot]'s view now.
  @override
  bool showsIn(EmbeddedBrowserSlot? slot) => _shownIn == slot;

  @override
  RenderEmbeddedBrowserHole? get _shownHole => _holeOf(_shownIn);

  /// Moves the page to [slot]'s view (as it is used), a picture of it left
  /// where it was.
  Future<void> showIn(EmbeddedBrowserSlot slot) async {
    if (_shownIn == slot) return;
    final move = ++_moves;
    if (opened && _holeOf(_shownIn) != null) {
      final picture = await _takePicture();
      if (move != _moves) {
        picture?.dispose();
        return;
      }
      if (picture != null) {
        _picture?.dispose();
        _picture = picture;
      }
    }
    _shownIn = slot;
    notifyListeners();
    SchedulerBinding.instance.scheduleFrame();
  }

  Future<ui.Image?> _takePicture() async {
    try {
      final bytes = await _channel
          .invokeMethod<Uint8List>('snapshot', {'surface': 0})
          .timeout(const Duration(milliseconds: 500));
      if (bytes == null) return null;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } on Object {
      return null;
    }
  }

  RenderEmbeddedBrowserHole? _holeOf(EmbeddedBrowserSlot? slot) {
    for (final hole in _holes.reversed) {
      if (hole.slot == slot) return hole;
    }
    return null;
  }

  /// The surfaces placed after each frame, from now on.
  void _watchFrames() {
    if (_watching) return;
    _watching = true;
    // After the pipeline's own (layout, paint), every frame.
    SchedulerBinding.instance.addPersistentFrameCallback((_) => _checkAll());
  }

  void _checkAll() {
    _check(this);
    for (final page in _pages.values) {
      _check(page);
    }
  }

  @override
  void _attach(RenderEmbeddedBrowserHole hole) {
    _holes.add(hole);
    _watchFrames();
    // A view shown is one used: the page comes to it.
    if (_holeOf(_shownIn) == hole || _holeOf(_shownIn) == null) {
      _shownIn = hole.slot;
      _moves++;
      SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
      SchedulerBinding.instance.scheduleFrame();
    } else {
      if (hole.slot case final slot?) {
        SchedulerBinding.instance.addPostFrameCallback(
          (_) => unawaited(showIn(slot)),
        );
      }
    }
  }

  @override
  void _detach(RenderEmbeddedBrowserHole hole) {
    _holes.remove(hole);
    // To the view used before it, if there is one.
    if (hole.slot == _shownIn && _holeOf(_shownIn) == null) {
      final last = _holes.lastOrNull;
      _shownIn = last?.slot;
      _moves++;
      if (last != null) {
        SchedulerBinding.instance.addPostFrameCallback(
          (_) => notifyListeners(),
        );
      }
    }
    // Gone after this frame, unless another takes its place.
    SchedulerBinding.instance.addPostFrameCallback((_) => _check(this));
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Tells the window where [surface] shows now, if that changed.
  void _check(EmbeddedSurface surface) {
    final hole = surface._shownHole;
    final placed = hole == null || !hole.attached || !hole.hasSize
        ? null
        : (rect: hole.globalRect, interactive: hole.uncovered());
    if (placed == surface._placed) return;
    surface._placed = placed;
    _channel.invokeMethod<void>('frame', {
      'surface': surface._surface,
      if (placed != null) ...{
        'x': placed.rect.left,
        'y': placed.rect.top,
        'width': placed.rect.width,
        'height': placed.rect.height,
        'interactive': placed.interactive,
      },
    });
  }
}

/// A page of its own, as a file's preview is: [url] in a browser that
/// shows where its [EmbeddedBrowserHole] is, made as that first shows and
/// closed with it ([dispose]); loaded again as its folder changes, for a
/// file of this machine's.
class EmbeddedPage extends EmbeddedSurface {
  EmbeddedPage(String url)
    : _surface = ++EmbeddedBrowser._lastSurface,
      tab = EmbeddedBrowserTab._(++EmbeddedBrowser._lastTab).._url = url {
    _browser._pages[tab.id] = this;
  }

  @override
  final int _surface;

  /// What it is at.
  final EmbeddedBrowserTab tab;

  RenderEmbeddedBrowserHole? _hole;

  EmbeddedBrowser get _browser => EmbeddedBrowser.instance;

  @override
  RenderEmbeddedBrowserHole? get _shownHole => _hole;

  @override
  bool showsIn(EmbeddedBrowserSlot? slot) => true;

  @override
  void _attach(RenderEmbeddedBrowserHole hole) {
    _hole = hole;
    _browser._watchFrames();
    if (!tab._opened) {
      unawaited(_browser._load(tab, tab.url, surface: _surface));
    }
    SchedulerBinding.instance.scheduleFrame();
  }

  @override
  void _detach(RenderEmbeddedBrowserHole hole) {
    if (_hole != hole) return;
    _hole = null;
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => _browser._check(this),
    );
    SchedulerBinding.instance.scheduleFrame();
  }

  void reload() => _browser._navigate(tab, 2);

  @override
  void dispose() {
    final browser = _browser;
    browser._pages.remove(tab.id);
    browser._unwatch(tab);
    if (tab._opened) {
      browser._channel.invokeMethod<void>('close', {'tab': tab.id});
    }
    browser._channel.invokeMethod<void>('drop', {'surface': _surface});
    super.dispose();
  }
}

/// A view the page can be shown in (a side panel's browser page): its
/// [EmbeddedBrowserHole]'s.
class EmbeddedBrowserSlot {}

/// Where the page shows: see-through, the page under it, if it is shown in
/// [slot]; its picture otherwise. As big as it is let be. Whatever is
/// painted after it (over it) shows over the page.
class EmbeddedBrowserHole extends LeafRenderObjectWidget {
  const EmbeddedBrowserHole({
    super.key,
    required this.surface,
    this.slot,
    required this.color,
  });

  final EmbeddedSurface surface;

  /// The view it is, of those the surface's page moves between; none for a
  /// surface shown in one only.
  final EmbeddedBrowserSlot? slot;

  /// Under the picture, where it does not reach.
  final Color color;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderEmbeddedBrowserHole(surface, slot, View.of(context).viewId)
        ..shown = surface.showsIn(slot)
        ..picture = surface.picture
        ..color = color
        ..devicePixelRatio = View.of(context).devicePixelRatio;

  @override
  void updateRenderObject(
    BuildContext context,
    RenderEmbeddedBrowserHole renderObject,
  ) {
    renderObject
      ..viewId = View.of(context).viewId
      ..shown = surface.showsIn(slot)
      ..picture = surface.picture
      ..color = color
      ..devicePixelRatio = View.of(context).devicePixelRatio;
  }
}

class RenderEmbeddedBrowserHole extends RenderBox {
  RenderEmbeddedBrowserHole(this.surface, this.slot, this.viewId);

  final EmbeddedSurface surface;
  final EmbeddedBrowserSlot? slot;
  int viewId;

  bool get shown => _shown;
  bool _shown = true;
  set shown(bool value) {
    if (value == _shown) return;
    _shown = value;
    markNeedsPaint();
  }

  ui.Image? get picture => _picture;
  ui.Image? _picture;
  set picture(ui.Image? value) {
    if (value == _picture) return;
    _picture = value;
    if (!_shown) markNeedsPaint();
  }

  Color get color => _color;
  Color _color = const Color(0x00000000);
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    if (!_shown) markNeedsPaint();
  }

  double get devicePixelRatio => _devicePixelRatio;
  double _devicePixelRatio = 1;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    if (!_shown) markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    surface._attach(this);
    shown = surface.showsIn(slot);
  }

  @override
  void detach() {
    surface._detach(this);
    super.detach();
  }

  Rect get globalRect =>
      MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size);

  /// Nothing of Flutter's over its middle takes the pointer there (a
  /// route's barrier, a menu): the page gets the clicks.
  bool uncovered() {
    final result = HitTestResult();
    RendererBinding.instance.hitTestInView(result, globalRect.center, viewId);
    return result.path.any((entry) => entry.target == this);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final rect = offset & size;
    final canvas = context.canvas;
    if (_shown) {
      canvas.drawRect(rect, Paint()..blendMode = BlendMode.clear);
      return;
    }
    canvas.drawRect(rect, Paint()..color = _color);
    final picture = _picture;
    if (picture == null) return;
    // As it showed: its pixels the screen's, from the top left.
    final width = picture.width / _devicePixelRatio;
    final height = picture.height / _devicePixelRatio;
    canvas
      ..save()
      ..clipRect(rect)
      ..drawImageRect(
        picture,
        Rect.fromLTWH(
          0,
          0,
          picture.width.toDouble(),
          picture.height.toDouble(),
        ),
        Rect.fromLTWH(rect.left, rect.top, width, height),
        Paint()..filterQuality = FilterQuality.medium,
      )
      ..restore();
  }
}
