import 'package:path/path.dart' as p;

import '../../ide/file_views.dart';
import '../../l10n/l10n.dart';
import '../../workspace/editor_launcher.dart';

/// A web page on this machine: a chat's link to it opens in the browser,
/// where it shows as it is meant to: the side panel's
/// ([showInSidePanelBrowser]), else the user's own.
final webPageOpener = FileOpener(
  id: 'webPage',
  matches: (path) =>
      const {'.html', '.htm'}.contains(p.extension(path).toLowerCase()),
  label: (context) => context.l10n.fileLinkOpenInBrowser,
  open: (path) async {
    if (await showInSidePanelBrowser?.call(Uri.file(path).toString()) ??
        false) {
      return;
    }
    await openExternal(path);
  },
);

/// Shows [url] in the side panel's browser: whether it did (the window has
/// one). Set by the main window.
Future<bool> Function(String url)? showInSidePanelBrowser;

/// A chat's link to a web page ([url], http or https): in the side panel's
/// browser where there is one, else the user's.
Future<void> openWebLink(String url) async {
  if (await showInSidePanelBrowser?.call(url) ?? false) return;
  await openExternal(url);
}
