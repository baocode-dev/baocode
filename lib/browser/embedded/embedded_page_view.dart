import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';
import 'embedded_browser.dart';

/// [url]'s page in place, as a web page file's preview shows: a browser of
/// its own while this shows (see [EmbeddedPage]), loaded again as the
/// file's folder changes.
class EmbeddedPageView extends StatefulWidget {
  const EmbeddedPageView({super.key, required this.url});

  final String url;

  @override
  State<EmbeddedPageView> createState() => _EmbeddedPageViewState();
}

class _EmbeddedPageViewState extends State<EmbeddedPageView> {
  late EmbeddedPage _page = EmbeddedPage(widget.url);

  @override
  void didUpdateWidget(EmbeddedPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url) {
      _page.dispose();
      _page = EmbeddedPage(widget.url);
    }
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    // The page sets its own (a hand on links, a bar in text).
    cursor: MouseCursor.uncontrolled,
    child: EmbeddedBrowserHole(surface: _page, color: AppColors.background),
  );
}
