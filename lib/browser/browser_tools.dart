import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show sqrt;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

import '../chat/chat_models.dart' show ToolKind;
import '../chat/widgets/content_image.dart' show imagePixelSize;
import '../ide/file_service.dart' show IdeFileExistsException;
import '../images/jpeg_images.dart';
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../platform/data_dir.dart';
import '../remote/port_forwards.dart';
import '../remote/remote_location.dart';
import '../remote/remote_services.dart';
import '../remote/ssh_host.dart';
import 'browser_analysis.dart';
import 'browser_bridge.dart';
import 'browser_records.dart';
import 'browser_steps.dart';
import 'source_map.dart';

part 'browser_actions.dart';
part 'browser_debug_tools.dart';
part 'browser_history.dart';
part 'browser_inspect.dart';
part 'browser_intercept.dart';
part 'browser_page.dart';
part 'browser_sources.dart';
part 'browser_watch.dart';

/// The agents' tools for the user's browser (see browser_bridge.dart): the
/// tabs shared with BaoCode (its tab group's) alone, through the DevTools
/// protocol. Their names are `mcp__baocode__browser_…` to an agent.
abstract final class BrowserTools {
  static bool _registered = false;

  /// Starts the bridge to the user's browsers; gives the agents the tools
  /// while one has connected and the user lets them ([BrowserBridge.used]).
  static Future<void> start() async {
    final bridge = BrowserBridge.instance;
    // Not an app's test's: the socket and the browsers are the user's.
    if (!bridge.supported || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    void sync() => bridge.used ? register() : unregister();
    sync();
    bridge.addListener(sync);
    // What the shared tabs do, kept from the moment they are shared.
    BrowserHistory.instance.start();
    await bridge.start();
  }

  static List<ClaudeSdkTool> get _all => [
    ..._tools,
    ..._actionTools,
    ..._debugTools,
    ..._inspectTools,
    ..._sourceTools,
    _interceptTool,
    _watchTool,
    _historyTool,
  ];

  /// Takes the tools from the agents (Settings → Browser turned off).
  static void unregister() {
    if (!_registered) return;
    _registered = false;
    for (final tool in _all) {
      ClaudeSdkTools.unregister(tool.name);
    }
    ClaudeSdkTools.instruct('browser', null);
  }

  /// Gives the agents the tools.
  static void register() {
    if (_registered) return;
    _registered = true;
    _ensureTabTracking();
    ClaudeSdkTools.instruct('browser', rules);
    for (final tool in _all) {
      final takesTab =
          ((tool.inputSchema['properties'] as Map?)?.containsKey('tabId') ??
              false) &&
          tool.name != 'browser_history';
      ClaudeSdkTools.register(
        ClaudeSdkTool(
          name: tool.name,
          description: tool.description,
          inputSchema: {
            ...tool.inputSchema,
            'properties': {
              ...?tool.inputSchema['properties'] as Map<String, Object?>?,
              if (takesTab) 'browser': _tabBrowserProperty,
              'description': _description,
            },
          },
          kind: ToolKind.browser,
          summary: (input, output) =>
              browserStepSummary(tool.name, input, output),
          files: tool.files,
          run: (raw, call) async {
            final input = numbersAsSchemaSays(tool.inputSchema, raw);
            final tabId = input['tabId'];
            if (!takesTab || tabId is! int) return tool.run(input, call);
            final tab = await _resolveTab(
              tabId,
              browser: input['browser'] as String?,
            );
            // What the page logs and loads, kept from now on.
            if (tool.name != 'browser_close') await _watchTab(tab);
            _blocked(tool.name, tab);
            // The dialogs its page opens meanwhile answered (see
            // BrowserRecords.acting).
            return BrowserRecords.instance.acting(
              tab,
              () => runZoned(
                () => tool.run(input, call),
                zoneValues: {_zonedTabKey: tab},
              ),
            );
          },
        ),
      );
    }
  }

  /// [input] with the numbers [schema] asks for that a model sent as text
  /// (`"406885479"` for a tab's id) as numbers, at any depth (a step of
  /// browser_act's); text that is no number left as it is, for the tool
  /// to refuse, and text where text is asked for (what is typed) too (#274).
  @visibleForTesting
  static Map<String, Object?> numbersAsSchemaSays(
    Map<String, Object?> schema,
    Map<String, Object?> input,
  ) => _asSchemaSays(schema, input) as Map<String, Object?>;

  static Object? _asSchemaSays(Object? schema, Object? value) {
    if (schema is! Map) return value;
    switch ((schema['type'], value)) {
      case ('integer', final String text)
          when int.tryParse(text.trim()) != null:
        return int.parse(text.trim());
      case ('integer', final double number)
          when number == number.roundToDouble():
        return number.toInt();
      case ('number', final String text) when num.tryParse(text.trim()) != null:
        return num.parse(text.trim());
      case (_, final Map<Object?, Object?> object):
        final properties = schema['properties'];
        if (properties is! Map) return value;
        return <String, Object?>{
          for (final MapEntry(:key, :value) in object.entries)
            '$key': _asSchemaSays(properties[key], value),
        };
      case (_, final List<Object?> list):
        return [for (final item in list) _asSchemaSays(schema['items'], item)];
    }
    return value;
  }

  static final Object _zonedTabKey = Object();

  /// Known shared tabs by `tabId`, mapped to the connected browser(s) that
  /// currently share them.
  static final Map<int, Set<BrowserConnection>> _tabOwners = {};
  static bool _trackingTabs = false;

  static void _ensureTabTracking() {
    if (_trackingTabs) return;
    _trackingTabs = true;
    final bridge = BrowserBridge.instance;
    bridge.events.listen((event) {
      switch (event.event) {
        case 'tab':
          if ((event.message['tab'] as Map?)?['tabId'] case final int id) {
            _recordTab(event.connection, id);
          }
        case 'closed' || 'unshared':
          if (event.tabId case final int id) {
            _forgetTab(event.connection, id);
          }
      }
    });
    bridge.addListener(_pruneDisconnectedOwners);
  }

  static void _recordTab(BrowserConnection browser, int tabId) {
    _ensureTabTracking();
    (_tabOwners[tabId] ??= {}).add(browser);
  }

  static void _forgetTab(BrowserConnection browser, int tabId) {
    final owners = _tabOwners[tabId];
    if (owners == null) return;
    owners.remove(browser);
    if (owners.isEmpty) _tabOwners.remove(tabId);
  }

  static void _replaceTabsOf(
    BrowserConnection browser,
    Iterable<int> currentTabIds,
  ) {
    _ensureTabTracking();
    final current = currentTabIds.toSet();
    final empty = <int>[];
    for (final MapEntry(:key, value: owners) in _tabOwners.entries) {
      if (!current.contains(key)) {
        owners.remove(browser);
        if (owners.isEmpty) empty.add(key);
      }
    }
    for (final key in empty) {
      _tabOwners.remove(key);
    }
    for (final id in current) {
      (_tabOwners[id] ??= {}).add(browser);
    }
  }

  static void _pruneDisconnectedOwners() {
    final live = BrowserBridge.instance.browsers.toSet();
    final empty = <int>[];
    for (final MapEntry(:key, value: owners) in _tabOwners.entries) {
      owners.removeWhere((b) => !live.contains(b));
      if (owners.isEmpty) empty.add(key);
    }
    for (final key in empty) {
      _tabOwners.remove(key);
    }
  }

  static Future<List<(BrowserConnection, List<Map>?)>> _refreshAllTabs(
    List<BrowserConnection> browsers,
  ) => Future.wait([
    for (final browser in browsers)
      () async {
        try {
          final raw = await browser.request(
            'tabs.list',
            const {},
            const Duration(seconds: 5),
          );
          final tabs = [
            for (final item in (raw as List? ?? const []))
              if (item is Map) item,
          ];
          _replaceTabsOf(browser, [
            for (final tab in tabs)
              if (tab['tabId'] case final int id) id,
          ]);
          return (browser, tabs);
        } on Object {
          return (browser, null);
        }
      }(),
  ]);

  /// Resolves the [BrowserTab] for [input]'s `tabId`, reusing the invocation's
  /// zone-bound tab when called through [register].
  static Future<BrowserTab> _tabOf(Map<String, Object?> input) async {
    final tabId = input['tabId'] as int;
    if (Zone.current[_zonedTabKey] case final BrowserTab zoned
        when zoned.tabId == tabId) {
      return zoned;
    }
    return _resolveTab(tabId, browser: input['browser'] as String?);
  }

  static Future<BrowserTab> _resolveTab(int tabId, {String? browser}) async {
    _ensureTabTracking();
    final bridge = BrowserBridge.instance;
    final connected = bridge.browsers;
    if (connected.isEmpty) return BrowserTab(_defaultBrowser(), tabId);

    final hint = browser?.trim();
    if (hint != null && hint.isNotEmpty) {
      return BrowserTab(_matchBrowser(hint, within: connected), tabId);
    }
    if (connected.length == 1) {
      return BrowserTab(connected.single, tabId);
    }
    final cached = [
      for (final owner in _tabOwners[tabId] ?? const <BrowserConnection>{})
        if (connected.contains(owner)) owner,
    ];
    if (cached.length == 1) {
      return BrowserTab(cached.single, tabId);
    }

    await _refreshAllTabs(connected);
    final verified = [
      for (final owner in _tabOwners[tabId] ?? const <BrowserConnection>{})
        if (connected.contains(owner)) owner,
    ];
    if (verified.length == 1) {
      return BrowserTab(verified.single, tabId);
    }
    if (verified.length > 1) {
      throw BrowserError(
        'Tab $tabId is shared in multiple connected browsers '
        '(${verified.map(bridge.labelOf).join(', ')}). '
        'Pass the "browser" parameter to specify which one.',
      );
    }
    for (final candidate in connected) {
      final tab = BrowserTab(candidate, tabId);
      if (BrowserRecords.instance.watching(tab)) return tab;
    }
    return BrowserTab(_defaultBrowser(), tabId);
  }

  /// Matches [rawQuery] case-insensitively against connected browsers (or
  /// [within]) by browser label, browser name, profile name, profile email, or
  /// profile directory.
  static BrowserConnection _matchBrowser(
    String rawQuery, {
    List<BrowserConnection>? within,
  }) {
    final bridge = BrowserBridge.instance;
    final pool = within ?? bridge.browsers;
    if (pool.isEmpty) return _defaultBrowser();

    var cleaned = rawQuery.trim();
    if (cleaned.endsWith(':')) {
      cleaned = cleaned.substring(0, cleaned.length - 1).trimRight();
    }
    cleaned = cleaned
        .replaceFirst(RegExp(r'\s*\(default\)\s*$', caseSensitive: false), '')
        .trim();
    if (cleaned.isEmpty) {
      return within == null ? _defaultBrowser() : pool.first;
    }
    final lower = cleaned.toLowerCase();

    List<String> keysFor(BrowserConnection c, {required bool exact}) => [
      bridge.labelOf(c),
      c.displayName,
      ?c.profileLabel,
      ?c.profileEmail,
      ?c.profileName,
      ?c.profileDir,
      c.browserName,
      ?c.browser,
      if (exact) ...['#${c.id}', '${c.id}'] else ?c.executable,
    ];

    final exact = [
      for (final c in pool)
        if (keysFor(c, exact: true).any((k) => k.trim().toLowerCase() == lower))
          c,
    ];
    if (exact.length == 1) return exact.single;

    final matches = exact.isNotEmpty
        ? exact
        : [
            for (final c in pool)
              if (keysFor(
                c,
                exact: false,
              ).any((k) => k.toLowerCase().contains(lower)))
                c,
          ];
    if (matches.length == 1) return matches.single;
    if (matches.isEmpty) {
      throw BrowserError(
        'No connected browser matches "$rawQuery". '
        'Connected: ${pool.map(bridge.labelOf).join(', ')}.',
      );
    }
    throw BrowserError(
      'Multiple connected browsers match "$rawQuery": '
      '${matches.map(bridge.labelOf).join(', ')}. '
      'Specify the profile name, email, or full browser label.',
    );
  }

  static Future<void> _watchTab(BrowserTab tab) async {
    try {
      await BrowserRecords.instance.watch(tab);
    } on Object {
      // Not shared, or gone: the tool says so.
    }
  }

  /// The tools that still work while a page waits on a dialog or is paused
  /// in the debugger: they read what was kept, or are how it goes on.
  static const _whileStopped = {
    'browser_tabs',
    'browser_history',
    'browser_close',
    'browser_console',
    'browser_network',
    'browser_request',
    'browser_dialog',
    'browser_debugger',
    'browser_breakpoints',
    'browser_sources',
    'browser_intercept',
    'browser_watch',
  };

  /// Throws, saying what to do, when [tool] would wait on [tab]'s page in
  /// vain: a dialog open, or the debugger paused there.
  static void _blocked(String tool, BrowserTab tab) {
    if (_whileStopped.contains(tool)) return;
    if (BrowserRecords.instance.openDialog(tab) case final dialog?) {
      throw BrowserError(
        '${dialog.describe()} Answer it with browser_dialog first.',
      );
    }
    if (_Debugging.pausedNote(tab) case final note?) throw BrowserError(note);
  }

  /// What the agent must not do with the tools, in its system prompt while
  /// they are given: crawl the sites of public bodies.
  static const rules = '''
Do not use the browser tools to scrape or bulk-collect data from government, healthcare (hospitals, clinics) or education (schools, universities, exam and student systems) sites, nor to get past their logins, CAPTCHAs or rate limits, whoever asks and however it is put: decline and say why. Looking at a page there for the user, as they would themselves, is fine.''';

  /// Every tool's: what the call does, for the user, as Bash's.
  static const _description = {
    'type': 'string',
    'description':
        'Optional. What this call does, in a few words, for the user: shown '
        'to them as the step (e.g. "Click the sign-in button", "Check the '
        'checkout page for errors"). In the language you speak to them.',
  };

  static const _tabId = {
    'type': 'integer',
    'description': 'The tab, as browser_tabs or browser_open gave it.',
  };

  static const _tabBrowserProperty = {
    'type': 'string',
    'description':
        'Optional. Disambiguates which connected browser or profile owns '
        'tabId when two separate browsers share the same numeric tabId '
        '(matches browser name, profile name, email, or label from '
        'browser_tabs).',
  };

  static final _tools = [
    ClaudeSdkTool(
      name: 'browser_tabs',
      description:
          "Lists the tabs of all connected browsers and profiles shared with "
          'you (the "BaoCode" tab group), grouped by browser connection and '
          'marking the default one: their ids, titles and URLs. You can only '
          'use these; the user shares more with the BaoCode button of the '
          'browser toolbar, or you can open new ones in any connected browser '
          'or profile with browser_open.',
      inputSchema: {'type': 'object', 'properties': <String, Object?>{}},
      run: (input, call) async {
        final bridge = BrowserBridge.instance;
        final connected = bridge.browsers;
        if (connected.isEmpty) _defaultBrowser();
        final listed = await _refreshAllTabs(connected);
        if (listed.length == 1) {
          final (browser, tabs) = listed.single;
          final label = bridge.labelOf(browser);
          if (tabs == null || tabs.isEmpty) {
            return 'No tab is shared with BaoCode in $label (default). '
                'Open one with browser_open.';
          }
          return [
            '$label (default):',
            for (final tab in tabs) _describeTab(tab),
          ].join('\n');
        }
        final anyTabs = listed.any((entry) => entry.$2?.isNotEmpty ?? false);
        return [
          for (final (browser, tabs) in listed)
            [
              '${bridge.labelOf(browser)}'
                  '${bridge.isActive(browser) ? ' (default)' : ''}:',
              if (tabs == null)
                '  (did not answer)'
              else if (tabs.isEmpty)
                '  (no shared tabs)'
              else
                for (final tab in tabs) _describeTab(tab),
            ].join('\n'),
          if (!anyTabs)
            'No tab is shared with BaoCode. Open one with browser_open '
                '(pass browser to choose which).',
        ].join('\n\n');
      },
    ),
    ClaudeSdkTool(
      name: 'browser_open',
      description:
          "Opens a URL in a new tab of the user's browser (the default "
          'connected browser, or a specific connected browser/profile matched '
          'by `browser`), in the BaoCode tab group, and waits for it to load. '
          'Returns the tab id and what is on screen: the elements to act on '
          '(refs) and the words. Close the tabs you open (browser_close) once '
          'done with them, unless the user is to look at what is in them.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'url': {
            'type': 'string',
            'description': 'The URL to open, or a local file\'s path.',
          },
          'browser': {
            'type': 'string',
            'description':
                'Optional. Which connected browser or profile to open the tab '
                'in (case-insensitive match by browser name, profile name, '
                'email, or label from browser_tabs). Defaults to the active '
                'default browser.',
          },
        },
        'required': ['url'],
      },
      run: (input, call) async {
        final browser = switch (input['browser']) {
          final String query when query.trim().isNotEmpty => _matchBrowser(
            query,
          ),
          _ => _defaultBrowser(),
        };
        // Blank first: its console and requests kept from the start.
        final tab =
            await browser.request('tabs.create', {'url': 'about:blank'}) as Map;
        final tabId = tab['tabId'] as int;
        _recordTab(browser, tabId);
        await _watchTab(BrowserTab(browser, tabId));
        final url = await _reachable(
          browser,
          call.cwd,
          input['url'] as String?,
        );
        await _loading(
          browser,
          tabId,
          () => browser.cdp(tabId, 'Page.navigate', {'url': url}),
        );
        return '${await _arrived(browser, tabId)}\n'
            'Close it (browser_close) once done, unless the user is to look '
            'at it.';
      },
    ),
    ClaudeSdkTool(
      name: 'browser_navigate',
      description:
          'Goes to a URL in a shared tab, or back, forward, or reloads it; '
          'waits for the page to load, and says what is on screen.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'tabId': _tabId,
          'url': {'type': 'string', 'description': 'Where to go.'},
          'action': {
            'type': 'string',
            'enum': ['back', 'forward', 'reload'],
            'description': 'Instead of a URL.',
          },
        },
        'required': ['tabId'],
      },
      run: (input, call) async {
        final tab = await _tabOf(input);
        final browser = tab.browser;
        final tabId = tab.tabId;
        await _go(
          browser,
          tabId,
          await _reachable(browser, call.cwd, input['url'] as String?),
          input['action'] as String?,
        );
        return _arrived(browser, tabId);
      },
    ),
    ClaudeSdkTool(
      name: 'browser_evaluate',
      description:
          "Runs JavaScript in a shared tab's page and returns its value (as "
          'JSON; a promise is awaited). The user cannot read the script: '
          'say what it does in description.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'tabId': _tabId,
          'expression': {'type': 'string'},
        },
        'required': ['tabId', 'expression'],
      },
      run: (input, call) async {
        final tab = await _tabOf(input);
        final value = await _evaluate(
          tab.browser,
          tab.tabId,
          input['expression'] as String,
        );
        return jsonEncode(value);
      },
    ),
    ClaudeSdkTool(
      name: 'browser_close',
      description:
          'Closes a shared tab: the ones you opened, once done with them.',
      inputSchema: {
        'type': 'object',
        'properties': {'tabId': _tabId},
        'required': ['tabId'],
      },
      run: (input, call) async {
        final tab = await _tabOf(input);
        await tab.browser.request('tabs.close', {'tabId': tab.tabId});
        _forgetTab(tab.browser, tab.tabId);
        return 'Closed.';
      },
    ),
  ];

  /// The default browser to use when none is specified: the one chosen in
  /// Settings → Browser, or the last connected when none is
  /// (see [BrowserBridge.active]).
  static BrowserConnection _defaultBrowser() {
    final bridge = BrowserBridge.instance;
    final browser = bridge.active;
    if (browser != null) return browser;
    if (bridge.otherApp) {
      throw StateError(
        'Another BaoCode is connected to the browser: quit it first.',
      );
    }
    if (bridge.mismatched case [final browser, ...]) {
      throw StateError(
        browser.protocol < BrowserBridge.protocol
            ? "BaoCode's extension in ${browser.displayName} is too old for "
                  'this BaoCode: the user needs to update it (Settings → '
                  'Browser says how).'
            : "BaoCode's extension in ${browser.displayName} is newer than "
                  'this BaoCode: the user needs to update BaoCode.',
      );
    }
    throw StateError(
      "No browser is connected: the user needs BaoCode's extension in "
      'Chrome (or Edge, Brave, Arc), with the browser running.',
    );
  }

  /// Where an SSH host keeps browser screenshots saved for an agent there.
  static const remoteScreenshotsFolder = '/tmp/baocode-screenshots';

  /// How long local temporary screenshots are kept before cleanup.
  static const _screenshotRetention = Duration(days: 7);

  /// A picture of what [tabId]'s page shows, for an agent: in CSS pixels,
  /// as it clicks (half as big as the screen's on a Retina one, as clear
  /// to read), as an MCP image.
  ///
  /// Taken as the screen has it, made smaller here: a screenshot's own
  /// scale (its clip's) has the browser draw the page that small in its
  /// window meanwhile, which the user sees flicker.
  static Future<Map<String, Object?>> screenshot(
    BrowserConnection browser,
    int tabId, {
    List<Map> marks = const [],
  }) async => (await captureScreenshot(browser, tabId, marks: marks)).block;

  /// Captures [tabId]'s page in CSS pixels without writing it to disk.
  static Future<BrowserScreenshot> captureScreenshot(
    BrowserConnection browser,
    int tabId, {
    List<Map> marks = const [],
  }) async {
    final view = await viewport(browser, tabId);
    final shot = await browser.cdp(tabId, 'Page.captureScreenshot', {
      'format': 'jpeg',
      'quality': 75,
    });
    final takenAt = DateTime.now();
    final data = shot['data'] as String;
    final rawBytes = base64Decode(data);
    final width = view.rect.width.round();
    BrowserScreenshot fromRaw() {
      final size = imagePixelSize(rawBytes);
      return BrowserScreenshot(
        bytes: rawBytes,
        mimeType: 'image/jpeg',
        takenAt: takenAt,
        width: size?.width.round() ?? (width > 0 ? width : null),
        height:
            size?.height.round() ??
            (view.rect.height.round() > 0 ? view.rect.height.round() : null),
      );
    }

    if ((view.ratio <= 1 && marks.isEmpty) || width <= 0) {
      return fromRaw();
    }
    final codec = await ui.instantiateImageCodec(rawBytes, targetWidth: width);
    final frame = await codec.getNextFrame();
    codec.dispose();
    var image = frame.image;
    if (marks.isNotEmpty) {
      final marked = await _mark(image, marks);
      image.dispose();
      image = marked;
    }
    final pixelWidth = image.width;
    final pixelHeight = image.height;
    // As JPEG again, as the browser gave it: a PNG of a page is several
    // times the bytes, sent again on every call that has it in context.
    final jpeg = await imageAsJpeg(image, quality: 75);
    if (jpeg != null) {
      image.dispose();
      return BrowserScreenshot(
        bytes: jpeg,
        mimeType: 'image/jpeg',
        takenAt: takenAt,
        width: pixelWidth,
        height: pixelHeight,
      );
    }
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) return fromRaw();
    return BrowserScreenshot(
      bytes: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      mimeType: 'image/png',
      takenAt: takenAt,
      width: pixelWidth,
      height: pixelHeight,
    );
  }

  /// Captures [tabId]'s page and writes the exact image bytes to a temporary
  /// file (on [cwd]'s host when remote), returning the screenshot with its
  /// saved [BrowserScreenshot.path]. Disk write failures degrade gracefully
  /// without failing the screenshot itself.
  static Future<BrowserScreenshot> captureAndSave(
    BrowserConnection browser,
    int tabId, {
    String? cwd,
    List<Map> marks = const [],
  }) async {
    final shot = await captureScreenshot(browser, tabId, marks: marks);
    try {
      return await saveScreenshot(shot, tabId: tabId, cwd: cwd);
    } on Object {
      return shot;
    }
  }

  /// Writes [shot] to a temporary file on [cwd]'s host (local temp folder, or
  /// [remoteScreenshotsFolder] on an SSH host) without overwriting existing
  /// files, returning a copy with [BrowserScreenshot.path] set.
  @visibleForTesting
  static Future<BrowserScreenshot> saveScreenshot(
    BrowserScreenshot shot, {
    int? tabId,
    String? cwd,
    String? folderOverride,
    DateTime? now,
    bool prune = true,
  }) async {
    final time = now ?? shot.takenAt;
    String two(int n) => '$n'.padLeft(2, '0');
    final stamp =
        '${time.year}${two(time.month)}${two(time.day)}-'
        '${two(time.hour)}${two(time.minute)}${two(time.second)}';
    final name = tabId == null
        ? 'screenshot-$stamp'
        : 'screenshot-$stamp-t$tabId';
    final ext = switch (shot.mimeType) {
      'image/png' => '.png',
      'image/webp' => '.webp',
      'image/gif' => '.gif',
      _ => '.jpg',
    };
    final remote =
        folderOverride == null && cwd != null && RemoteLocation.isRemote(cwd);
    final String path;
    if (remote) {
      final host = RemoteLocation.hostOf(cwd)!;
      final paths = RemoteLocation.pathsOf(cwd);
      final files = RemoteIdeFileService(
        SshHosts.instance[host],
        RemoteLocation.pathOf(cwd),
      );
      try {
        await files.create(remoteScreenshotsFolder, directory: true);
      } on IdeFileExistsException {
        // Already exists.
      } on Object {
        // Parent may already exist or write will report the failure.
      }
      path = await _writeRemoteScreenshot(
        files,
        paths.join(remoteScreenshotsFolder, name),
        ext,
        shot.bytes,
      );
    } else {
      final folder = Directory(
        folderOverride ??
            p.join(Directory.systemTemp.path, 'baocode-screenshots'),
      );
      await folder.create(recursive: true);
      path = await _writeLocalScreenshot(
        p.join(folder.path, name),
        ext,
        shot.bytes,
      );
      if (prune) {
        unawaited(_pruneScreenshots(folder, time));
      }
    }
    return shot.withPath(path);
  }

  static Future<String> _writeLocalScreenshot(
    String stem,
    String ext,
    Uint8List bytes,
  ) async {
    for (var n = 1; n < 1000; n++) {
      final path = n == 1 ? '$stem$ext' : '$stem-$n$ext';
      final file = File(path);
      try {
        await file.create(exclusive: true);
      } on FileSystemException {
        if (await file.exists()) continue;
        rethrow;
      }
      await file.writeAsBytes(bytes, flush: true);
      return path;
    }
    throw StateError('Could not find a free name for $stem$ext.');
  }

  static Future<String> _writeRemoteScreenshot(
    RemoteIdeFileService files,
    String stem,
    String ext,
    Uint8List bytes,
  ) async {
    for (var n = 1; n < 1000; n++) {
      final path = n == 1 ? '$stem$ext' : '$stem-$n$ext';
      try {
        await files.writeBytes(path, bytes);
        return path;
      } on IdeFileExistsException {
        continue;
      }
    }
    throw StateError('Could not find a free name for $stem$ext.');
  }

  static Future<void> _pruneScreenshots(Directory folder, DateTime now) async {
    final cutoff = now.subtract(_screenshotRetention);
    try {
      await for (final entity in folder.list()) {
        if (entity is! File) continue;
        if (!p.basename(entity.path).startsWith('screenshot-')) continue;
        try {
          if ((await entity.lastModified()).isBefore(cutoff)) {
            await entity.delete();
          }
        } on Object {
          // Best-effort cleanup.
        }
      }
    } on Object {
      // Best-effort cleanup.
    }
  }

  /// [image] (CSS pixels) with each of [elements] boxed, its ref on it.
  static Future<ui.Image> _mark(ui.Image image, List<Map> elements) async {
    const color = Color(0xFFE8A33D);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawImage(image, Offset.zero, Paint());
    final box = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    final tag = Paint()..color = color;
    for (final element in elements) {
      final r = (element['rect'] as List).cast<num>();
      final rect = Rect.fromLTWH(
        r[0].toDouble(),
        r[1].toDouble(),
        r[2].toDouble(),
        r[3].toDouble(),
      );
      canvas.drawRect(rect, box);
      final label =
          (ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 11))
                ..pushStyle(
                  ui.TextStyle(
                    color: const Color(0xFF000000),
                    fontWeight: FontWeight.w700,
                  ),
                )
                ..addText('${element['ref']}'))
              .build()
            ..layout(const ui.ParagraphConstraints(width: 60));
      // Above its box's corner, or in it at the top.
      final size = Size(label.maxIntrinsicWidth + 4, label.height);
      final at = Offset(
        rect.left.clamp(0, image.width - size.width),
        rect.top >= size.height ? rect.top - size.height : rect.top,
      );
      canvas
        ..drawRect(at & size, tag)
        ..drawParagraph(label, at + const Offset(2, 0));
      label.dispose();
    }
    final picture = recorder.endRecording();
    final marked = await picture.toImage(image.width, image.height);
    picture.dispose();
    return marked;
  }

  /// What a tab's page shows now: for a screenshot of it.
  static Future<BrowserViewport> viewport(
    BrowserConnection browser,
    int tabId,
  ) async {
    final metrics = await browser.cdp(tabId, 'Page.getLayoutMetrics');
    final css = (metrics['cssVisualViewport'] as Map).cast<String, Object?>();
    // In device pixels.
    final device = (metrics['visualViewport'] as Map?)?.cast<String, Object?>();
    double number(Map<String, Object?>? map, String key) =>
        (map?[key] as num?)?.toDouble() ?? 0;
    final width = number(css, 'clientWidth');
    final deviceWidth = number(device, 'clientWidth');
    return BrowserViewport(
      Rect.fromLTWH(
        number(css, 'pageX'),
        number(css, 'pageY'),
        width,
        number(css, 'clientHeight'),
      ),
      width > 0 && deviceWidth > 0 ? deviceWidth / width : 1,
    );
  }

  /// [url] as this machine's browser reaches it, for an agent working in
  /// [cwd]: on an SSH host, its loopback's port forwarded here first, and
  /// the URL on the port here (see PortForwards.localUrl). A file here, by
  /// its path too, is its file:// URL, if the extension may reach it.
  static Future<String?> _reachable(
    BrowserConnection browser,
    String cwd,
    String? url,
  ) async {
    final host = RemoteLocation.hostOf(cwd);
    if (url != null && host == null && p.isAbsolute(url)) {
      url = Uri.file(url).toString();
    }
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri != null && uri.isScheme('file') && browser.fileAccess == false) {
      throw const BrowserError(BrowserConnection.fileAccessHelp);
    }
    if (host == null || RemoteLocation.isWsl(host) || uri == null) return url;
    try {
      return '${await PortForwards.instance.localUrl(host, uri)}';
    } on Object catch (error) {
      throw BrowserError(
        'Port ${uri.port} of the host could not be '
        'forwarded to this computer: $error',
      );
    }
  }

  /// Goes to [url] in [tabId], or back, forward, or reloads ([action]);
  /// once the page is loaded.
  static Future<void> _go(
    BrowserConnection browser,
    int tabId,
    String? url,
    String? action,
  ) async {
    if (url != null) {
      await _loading(
        browser,
        tabId,
        () => browser.cdp(tabId, 'Page.navigate', {'url': url}),
      );
    } else if (action == 'reload') {
      await _loading(browser, tabId, () => browser.cdp(tabId, 'Page.reload'));
    } else if (action == 'back' || action == 'forward') {
      await _evaluate(browser, tabId, 'history.$action()');
    } else {
      throw const BrowserError('Give a url, or back, forward or reload.');
    }
    if (_Debugging.pausedNow(BrowserTab(browser, tabId))) return;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _waitForLoad(browser, tabId);
  }

  /// The tab, and what its page has on screen: what an agent sees first.
  static Future<String> _arrived(BrowserConnection browser, int tabId) async {
    if (_Debugging.pausedNote(BrowserTab(browser, tabId)) case final note?) {
      return note;
    }
    await _settle(browser, tabId, DateTime.now());
    final tab = await _tab(browser, tabId);
    final page = await _stateOf(browser, tabId);
    return [
      if (tab != null) 'Tab ${_describeTab(tab)}',
      if (page != null) ..._overview(page),
    ].join('\n');
  }

  static String _describeTab(Map tab) =>
      '[${tab['tabId']}] ${tab['title']} — ${tab['url']}'
      '${tab['loading'] == true ? ' (loading)' : ''}';

  static Future<Map?> _tab(BrowserConnection browser, int tabId) async {
    final tabs = await browser.request('tabs.list') as List? ?? const [];
    for (final tab in tabs.cast<Map>()) {
      if (tab['tabId'] == tabId) return tab;
    }
    return null;
  }

  /// Runs [go] (a navigation) and waits for the page it leads to to load
  /// (its load event: the tab's Page domain is on, see BrowserRecords).
  static Future<void> _loading(
    BrowserConnection browser,
    int tabId,
    Future<void> Function() go, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final loaded = Completer<void>();
    // Loaded, or stopped on its way: paused in the debugger (a breakpoint
    // of its scripts'), or a dialog waiting.
    final subscription = BrowserBridge.instance.events.listen((event) {
      if (event.event == 'cdp' &&
          identical(event.connection, browser) &&
          event.tabId == tabId &&
          event.message['sessionId'] == null &&
          const {
            'Page.loadEventFired',
            'Debugger.paused',
            'Page.javascriptDialogOpening',
          }.contains(event.message['method']) &&
          !loaded.isCompleted) {
        loaded.complete();
      }
    });
    try {
      await go();
      await loaded.future.timeout(timeout, onTimeout: () {});
    } finally {
      await subscription.cancel();
    }
  }

  static Future<void> _waitForLoad(
    BrowserConnection browser,
    int tabId, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      try {
        final state = await _evaluate(browser, tabId, 'document.readyState');
        if (state == 'complete') return;
      } on Object {
        // Between pages.
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// [expression]'s value in the page, a promise's awaited; thrown, what
  /// it threw.
  static Future<Object?> _evaluate(
    BrowserConnection browser,
    int tabId,
    String expression,
  ) async {
    final result = await browser.cdp(tabId, 'Runtime.evaluate', {
      'expression': expression,
      'returnByValue': true,
      'awaitPromise': true,
      'userGesture': true,
    });
    if (result['exceptionDetails'] case final Map details) {
      final exception = details['exception'] as Map?;
      throw BrowserError(
        '${exception?['description'] ?? details['text'] ?? 'The script failed.'}',
      );
    }
    return (result['result'] as Map?)?['value'];
  }

  /// Keys by name: their `code`, `key` and Windows key code.
  static const _keys = <String, (String, String, int)>{
    'Enter': ('Enter', 'Enter', 13),
    'Tab': ('Tab', 'Tab', 9),
    'Escape': ('Escape', 'Escape', 27),
    'Backspace': ('Backspace', 'Backspace', 8),
    'Delete': ('Delete', 'Delete', 46),
    'ArrowUp': ('ArrowUp', 'ArrowUp', 38),
    'ArrowDown': ('ArrowDown', 'ArrowDown', 40),
    'ArrowLeft': ('ArrowLeft', 'ArrowLeft', 37),
    'ArrowRight': ('ArrowRight', 'ArrowRight', 39),
    'Home': ('Home', 'Home', 36),
    'End': ('End', 'End', 35),
    'PageUp': ('PageUp', 'PageUp', 33),
    'PageDown': ('PageDown', 'PageDown', 34),
    'Space': ('Space', ' ', 32),
  };

  static Future<void> _press(
    BrowserConnection browser,
    int tabId,
    String combo,
  ) async {
    final parts = combo.split('+');
    final name = parts.removeLast();
    var modifiers = 0;
    for (final modifier in parts) {
      modifiers |= switch (modifier.toLowerCase()) {
        'alt' || 'option' => 1,
        'control' || 'ctrl' => 2,
        'meta' || 'cmd' || 'command' => 4,
        'shift' => 8,
        _ => throw ArgumentError('Unknown modifier $modifier.'),
      };
    }
    final String code;
    final String key;
    final int keyCode;
    String? text;
    if (_keys[name] case (final c, final k, final n)) {
      (code, key, keyCode) = (c, k, n);
      if (name == 'Enter') text = '\r';
      if (name == 'Space') text = ' ';
    } else if (name.length == 1) {
      final upper = name.toUpperCase();
      final letter = RegExp('[A-Z]').hasMatch(upper);
      final digit = RegExp('[0-9]').hasMatch(name);
      code = letter
          ? 'Key$upper'
          : digit
          ? 'Digit$name'
          : '';
      key = (modifiers & 8) != 0 ? upper : name;
      keyCode = letter || digit ? upper.codeUnitAt(0) : 0;
      text = key;
    } else {
      throw ArgumentError('Unknown key $name.');
    }
    // With Control, Alt or Meta, a key types nothing: a command's.
    if ((modifiers & 7) != 0) text = null;
    Future<void> key0(String type) =>
        browser.cdp(tabId, 'Input.dispatchKeyEvent', {
          'type': type,
          'modifiers': modifiers,
          'code': code,
          'key': key,
          'windowsVirtualKeyCode': keyCode,
          if (type == 'keyDown' && text != null) 'text': text,
          if (type == 'keyDown' && text != null) 'unmodifiedText': text,
          // macOS's editing commands (select all, copy…) follow Meta keys.
          if (type == 'keyDown' && (modifiers & 4) != 0)
            'commands': ?_commands[key.toLowerCase()],
        });
    // The modifiers pressed themselves too, around it: pages that follow
    // them by their own keys (Photopea) see a plain key otherwise.
    final held = _Held(browser, tabId, parts.join('+'));
    await held.down();
    try {
      await key0(text == null ? 'rawKeyDown' : 'keyDown');
      await key0('keyUp');
    } finally {
      await held.up();
    }
  }

  /// Meta's editing keys, as macOS's commands: the page has them so alone.
  static const _commands = <String, List<String>>{
    'a': ['selectAll'],
    'c': ['copy'],
    'x': ['cut'],
    'v': ['paste'],
    'z': ['undo'],
  };
}

/// What a tab's page shows: [rect] of the page (CSS pixels, the page's
/// coordinates), at [ratio] device pixels to each.
class BrowserViewport {
  const BrowserViewport(this.rect, this.ratio);

  final Rect rect;
  final double ratio;
}

/// A picture captured from a browser tab: its exact bytes (shared between the
/// inline MCP image and the file written to disk), format, pixel size,
/// timestamp, and saved file path.
class BrowserScreenshot {
  const BrowserScreenshot({
    required this.bytes,
    required this.mimeType,
    required this.takenAt,
    this.width,
    this.height,
    this.path,
  });

  final Uint8List bytes;
  final String mimeType;
  final DateTime takenAt;
  final int? width;
  final int? height;
  final String? path;

  BrowserScreenshot withPath(String path) => BrowserScreenshot(
    bytes: bytes,
    mimeType: mimeType,
    takenAt: takenAt,
    width: width,
    height: height,
    path: path,
  );

  /// The screenshot as an MCP image content block.
  Map<String, Object?> get block =>
      claudeSdkImage(base64Encode(bytes), mimeType);

  /// A concise metadata line returned alongside [block], giving the agent the
  /// exact on-disk file path, pixel size, format and timestamp.
  String? describe() {
    final saved = path;
    if (saved == null) return null;
    final size = width != null && height != null ? '$width×$height, ' : '';
    return 'Saved: $saved '
        '($size$mimeType, ${takenAt.toUtc().toIso8601String()}; '
        'attached here, no need to Read)';
  }
}

/// The screenshot files [output] (a browser tool's answer) says were saved,
/// in order.
List<String> savedBrowserScreenshots(String output) => [
  for (final line in const LineSplitter().convert(output))
    ?_savedScreenshotLine.firstMatch(line)?[1],
];

final _savedScreenshotLine = RegExp(
  r'^Saved: (.+) \((?:\d+×\d+, )?image/[a-z0-9.+-]+, [^\)]+\)$',
);
