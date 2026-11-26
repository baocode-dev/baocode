import 'package:flutter/widgets.dart';

import '../../ide/ide_hover.dart';
import '../../ide/ide_input.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import 'embedded_browser.dart';

/// The side panel's browser page: its address bar (back, forward, reload,
/// the address), the page under it; or, while the page shows in another
/// (another side panel's), a picture of it, a press anywhere bringing it.
class EmbeddedBrowserView extends StatefulWidget {
  const EmbeddedBrowserView({super.key, required this.browser});

  final EmbeddedBrowser browser;

  @override
  State<EmbeddedBrowserView> createState() => _EmbeddedBrowserViewState();
}

class _EmbeddedBrowserViewState extends State<EmbeddedBrowserView> {
  final _address = TextEditingController();
  final _addressFocus = FocusNode();
  final _slot = EmbeddedBrowserSlot();

  EmbeddedBrowser get _browser => widget.browser;

  /// The tab the address bar shows.
  EmbeddedBrowserTab? _tab;

  @override
  void initState() {
    super.initState();
    _address.text = _browser.url;
    _tab = _browser.current;
    _browser.addListener(_changed);
    _addressFocus.addListener(_focusChanged);
  }

  @override
  void dispose() {
    _browser.removeListener(_changed);
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  void _changed() {
    final tab = _browser.current;
    if (tab != _tab) {
      // Another tab's: its address, typed into at once if it has none yet.
      _tab = tab;
      _address.text = _browser.url;
      if (tab != null && tab.url.isEmpty) _addressFocus.requestFocus();
    } else if (!_addressFocus.hasFocus && _address.text != _browser.url) {
      // The page's address, but not over what is being typed.
      _address.text = _browser.url;
    }
    setState(() {});
  }

  void _focusChanged() {
    if (_addressFocus.hasFocus) {
      _address.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _address.text.length,
      );
    } else if (_address.text != _browser.url) {
      _address.text = _browser.url;
    }
  }

  void _submit(String text) {
    _browser.go(text);
    _addressFocus.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final browser = _browser;
    final shown = browser.showsIn(_slot);
    return Listener(
      onPointerDown: (_) => browser.showIn(_slot),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 5, 8, 5),
            child: Row(
              children: [
                IdeActionButton(
                  icon: Codicons.arrowLeft,
                  tooltip: l10n.browserBack,
                  onPressed: browser.canGoBack ? browser.back : null,
                ),
                IdeActionButton(
                  icon: Codicons.arrowRight,
                  tooltip: l10n.browserForward,
                  onPressed: browser.canGoForward ? browser.forward : null,
                ),
                IdeActionButton(
                  icon: browser.loading ? Codicons.close : Codicons.refresh,
                  tooltip: browser.loading
                      ? l10n.browserStop
                      : l10n.browserReload,
                  onPressed: !browser.opened
                      ? null
                      : browser.loading
                      ? browser.stop
                      : browser.reload,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: IdeInputBox(
                    controller: _address,
                    focusNode: _addressFocus,
                    placeholder: l10n.browserAddressHint,
                    autofocus: !browser.opened,
                    onSubmitted: _submit,
                  ),
                ),
              ],
            ),
          ),
          if (browser.failed || browser.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
              child: Text(
                browser.failed ? l10n.browserUnavailable : browser.error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
            ),
          Expanded(
            child: !browser.opened
                ? const SizedBox.expand()
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      MouseRegion(
                        // The page sets its own (a hand on links, a bar in
                        // text); none while it is elsewhere.
                        cursor: shown
                            ? MouseCursor.uncontrolled
                            : SystemMouseCursors.basic,
                        child: EmbeddedBrowserHole(
                          surface: browser,
                          slot: _slot,
                          color: AppColors.background,
                        ),
                      ),
                      if (!shown && browser.picture == null)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              l10n.browserShownElsewhere,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
