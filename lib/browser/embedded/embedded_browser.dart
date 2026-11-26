import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// The side panel's browser: a page of CEF's, shown under the window's
/// Flutter view (macos/Runner/CefBrowsers.swift) where [EmbeddedBrowserHole]
/// leaves it see-through, so Flutter's menus and dialogs are over it as
/// over anything else. One for the main window; macOS only, in builds with
/// CEF (macos/BaoCef).
class EmbeddedBrowser extends ChangeNotifier {
  EmbeddedBrowser._(String channel) : _channel = MethodChannel(channel) {
    _channel.setMethodCallHandler(_handle);
  }

  static final instance = EmbeddedBrowser._('baocode/cef');

  final MethodChannel _channel;

  /// Whether this build and system have it: false until [init] says.
  bool get available => _available;
  bool _available = false;

  /// Asks the window whether it has a browser to offer, once.
  Future<void> init() async {
    if (kIsWeb || !Platform.isMacOS || _inited) return;
    _inited = true;
    try {
      _available = await _channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      _available = false;
    }
    if (_available) notifyListeners();
  }

  bool _inited = false;

  /// Whether its page was asked for (the browser made, or being made).
  bool get opened => _opened;
  bool _opened = false;

  /// Failed to start: the build's CEF did not load.
  bool get failed => _failed;
  bool _failed = false;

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

  /// Opens [input] (an address, or words to search for), making the
  /// browser the first time.
  Future<void> go(String input) async {
    final url = addressOf(input);
    if (url == null) return;
    _error = null;
    if (!_opened) {
      _opened = true;
      _url = url;
      notifyListeners();
      final ok = await _channel.invokeMethod<bool>('open', {'url': url});
      if (ok != true) {
        _failed = true;
        _opened = false;
        notifyListeners();
      }
      return;
    }
    await _channel.invokeMethod<void>('load', {'url': url});
  }

  void back() => _navigate(0);
  void forward() => _navigate(1);
  void reload() => _navigate(2);
  void stop() => _navigate(3);

  void _navigate(int action) =>
      _channel.invokeMethod<void>('navigate', {'action': action});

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
    switch (event['event']) {
      case 'error':
        _error = event['text'] as String?;
        notifyListeners();
      case 'closed':
        _opened = false;
        _loading = false;
        notifyListeners();
      default:
        // None until the first page commits: the address asked for stays.
        if (event['url'] case final String url when url.isNotEmpty) _url = url;
        _title = event['title'] as String? ?? _title;
        final loading = event['loading'] as bool? ?? _loading;
        if (loading && !_loading) _error = null;
        _loading = loading;
        _canGoBack = event['back'] as bool? ?? _canGoBack;
        _canGoForward = event['forward'] as bool? ?? _canGoForward;
        notifyListeners();
    }
    return null;
  }

  // Where the page shows: the hole shown, checked after each frame.

  RenderEmbeddedBrowserHole? _hole;
  bool _watching = false;
  ({Rect rect, bool interactive})? _placed;

  void _attach(RenderEmbeddedBrowserHole hole) {
    _hole = hole;
    if (!_watching) {
      _watching = true;
      // After the pipeline's own (layout, paint), every frame.
      SchedulerBinding.instance.addPersistentFrameCallback((_) => _check());
    }
    SchedulerBinding.instance.scheduleFrame();
  }

  void _detach(RenderEmbeddedBrowserHole hole) {
    if (_hole != hole) return;
    _hole = null;
    // Gone after this frame, unless another takes its place.
    SchedulerBinding.instance.addPostFrameCallback((_) => _check());
    SchedulerBinding.instance.scheduleFrame();
  }

  void _check() {
    final hole = _hole;
    final placed = hole == null || !hole.attached || !hole.hasSize
        ? null
        : (rect: hole.globalRect, interactive: hole.uncovered());
    if (placed == _placed) return;
    _placed = placed;
    _channel.invokeMethod<void>(
      'frame',
      placed == null
          ? null
          : {
              'x': placed.rect.left,
              'y': placed.rect.top,
              'width': placed.rect.width,
              'height': placed.rect.height,
              'interactive': placed.interactive,
            },
    );
  }
}

/// Where the page shows: see-through, the page under it; as big as it is
/// let be. Whatever is painted after it (over it) shows over the page.
class EmbeddedBrowserHole extends LeafRenderObjectWidget {
  const EmbeddedBrowserHole({super.key, required this.browser});

  final EmbeddedBrowser browser;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderEmbeddedBrowserHole(browser, View.of(context).viewId);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderEmbeddedBrowserHole renderObject,
  ) {
    renderObject.viewId = View.of(context).viewId;
  }
}

class RenderEmbeddedBrowserHole extends RenderBox {
  RenderEmbeddedBrowserHole(this.browser, this.viewId);

  final EmbeddedBrowser browser;
  int viewId;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    browser._attach(this);
  }

  @override
  void detach() {
    browser._detach(this);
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
    context.canvas.drawRect(
      offset & size,
      Paint()..blendMode = BlendMode.clear,
    );
  }
}
