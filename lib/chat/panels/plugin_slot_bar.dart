import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../customize/plugin_ui_slots.dart';
import '../../ide/ide_hover.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../widgets/hover_builder.dart';

/// Declarative `abovePrompt` plugin controls in the composer toolbar.
class PluginSlotBar extends StatefulWidget {
  const PluginSlotBar({super.key, this.project, this.runner, this.maxWidth});

  final String? project;
  final PluginUiSlotRunner? runner;
  final double? maxWidth;

  @override
  State<PluginSlotBar> createState() => _PluginSlotBarState();
}

class _PluginSlotBarState extends State<PluginSlotBar> {
  static const _maxPillWidth = 160.0;

  PluginUiSlotRunner? _def;
  PluginUiSlotRunner? get _runner =>
      widget.runner ??
      (defaultPluginSlotsEnabled ? (_def ??= PluginUiSlotRunner()) : null);
  List<PluginUiSlot> _slots = const [];
  final Map<int, bool> _values = {};
  final Set<int> _busy = {};
  int _gen = 0;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<void>? _changesSub;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_load()));
    _changesSub = PluginUiSlotRunner.onStateChanged.listen(
      (_) => unawaited(_refreshStates()),
    );
    unawaited(_load());
  }

  @override
  void didUpdateWidget(PluginSlotBar old) {
    super.didUpdateWidget(old);
    if (old.project != widget.project || old.runner != widget.runner) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    unawaited(_changesSub?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    final (gen, r) = (++_gen, _runner);
    if (r == null) return;
    try {
      final slots = await r.loadAbovePrompt(project: widget.project);
      final vals = <int, bool>{
        for (final (i, s) in slots.indexed)
          if (s.kind == PluginSlotKind.toggle) i: await r.readToggleState(s),
      };
      if (!mounted || gen != _gen) return;
      setState(() {
        _slots = slots;
        _busy.clear();
        _values
          ..clear()
          ..addAll(vals);
      });
    } on Object {
      /* ignore */
    }
  }

  Future<void> _refreshStates() async {
    final (gen, r, slots) = (_gen, _runner, _slots);
    if (r == null || slots.isEmpty) return;
    try {
      final updates = <int, bool>{};
      for (final (i, s) in slots.indexed) {
        if (s.kind != PluginSlotKind.toggle ||
            s.stateFile == null ||
            s.stateKey == null ||
            _busy.contains(i)) {
          continue;
        }
        final v = await r.readToggleState(s);
        if (!mounted || gen != _gen) return;
        if (!_busy.contains(i) && _values[i] != v) {
          updates[i] = v;
        }
      }
      if (updates.isNotEmpty && mounted && gen == _gen) {
        setState(() => _values.addAll(updates));
      }
    } on Object {
      /* ignore */
    }
  }

  Future<void> _activate(int i) async {
    final r = _runner;
    if (r == null || _busy.contains(i) || i >= _slots.length) return;
    final (gen, s) = (_gen, _slots[i]);
    setState(() => _busy.add(i));
    try {
      if (s.kind == PluginSlotKind.toggle) {
        final next = !(_values[i] ?? false);
        final act = next ? s.onAction : s.offAction;
        if (act != null) await r.runAction(act);
        final hasState = s.stateFile != null && s.stateKey != null;
        final v = hasState ? await r.readToggleState(s) : next;
        if (mounted && gen == _gen) setState(() => _values[i] = v);
      } else if (s.action case final a?) {
        await r.runAction(a);
      }
    } on Object {
      /* ignore */
    } finally {
      if (mounted) {
        if (gen == _gen) {
          setState(() => _busy.remove(i));
        } else {
          // A reload happened while this action was in flight; re-sync state.
          unawaited(_refreshStates());
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_slots.isEmpty) return const SizedBox.shrink();
    final max = widget.maxWidth;
    if (max != null && max <= 0) return const SizedBox.shrink();
    Widget row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [for (final (i, s) in _slots.indexed) _pill(s, i)],
    );
    if (max != null) {
      row = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: max),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: row,
        ),
      );
    }
    return Padding(padding: const EdgeInsets.only(right: 4), child: row);
  }

  Widget _pill(PluginUiSlot s, int i) {
    final toggle = s.kind == PluginSlotKind.toggle;
    final on = _values[i] ?? false;
    final active = toggle && on;
    final busy = _busy.contains(i);
    final a = AppColors.accent;
    final fill = active
        ? Color.alphaBlend(a.withValues(alpha: 0.16), AppColors.bubbleFill)
        : AppColors.bubbleFill;
    final hover = Color.alphaBlend(AppColors.bubbleHover, fill);
    final border = active
        ? a.withValues(alpha: 0.45)
        : AppColors.bubbleBorder();
    final fg = active || !toggle ? AppColors.text : AppColors.textMuted;
    final dot = TextSpan(
      text: '● ',
      style: TextStyle(color: on ? a : AppColors.textFaint, fontSize: 8.5),
    );
    return Padding(
      padding: EdgeInsets.only(left: i == 0 ? 0 : 4),
      child: IdeHover(
        message: s.pluginName,
        child: HoverBuilder(
          cursor: busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
          builder: (_, h) {
            final style = ThemeSurfaceStyle.current;
            final label = Text.rich(
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              TextSpan(
                style: TextStyle(color: fg, fontSize: 11.5),
                children: [
                  if (toggle) dot,
                  TextSpan(text: s.labelFor(on: on)),
                ],
              ),
            );
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              // Keeps the editor's focus.
              onTapDown: (_) {},
              onTap: busy ? null : () => unawaited(_activate(i)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxPillWidth),
                child: style != null
                    ? OpticalControlSurface(
                        tier: OpticalControlTier.chip,
                        hovered: h && !busy,
                        selected: active,
                        enabled: !busy,
                        height: 22,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        borderRadius: BorderRadius.circular(11),
                        child: label,
                      )
                    : Container(
                        height: 22,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        decoration: BoxDecoration(
                          color: h && !busy ? hover : fill,
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: border),
                        ),
                        child: label,
                      ),
              ),
            );
          },
        ),
      ),
    );
  }
}
