import 'package:path/path.dart' as p;

import '../../ide/file_views.dart';
import '../../l10n/l10n.dart';
import '../../workspace/editor_launcher.dart';

/// A web page or SVG graphic on this machine: a chat's link or edit step open
/// action opens it in the browser, where it shows as it is meant to.
final webPageOpener = FileOpener(
  id: 'webPage',
  matches: (path) => const {
    '.html',
    '.htm',
    '.svg',
  }.contains(p.extension(path).toLowerCase()),
  label: (context) => context.l10n.fileLinkOpenInBrowser,
  open: openExternal,
);
