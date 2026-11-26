// Web pages (.html) of this machine's shown as their page, in the editor's
// place, where switched to it from their source (as a markdown file's
// preview is, but a page's source first): in a browser of the side
// panel's kind (lib/browser/embedded/), loaded again as the file is saved.

import 'package:flutter/widgets.dart';

import '../../browser/embedded/embedded_browser.dart';
import '../../browser/embedded/embedded_page_view.dart';
import '../file_service.dart';
import '../ide_workspace.dart';

class WebPagePreviewService extends ChangeNotifier {
  WebPagePreviewService({required this._workspace});

  final IdeWorkspace Function() _workspace;

  /// The pages shown as their page rather than their source.
  final Set<String> _previews = {};

  /// Whether [path] is a web page's.
  static bool isWebPage(String path) {
    final name = path.toLowerCase();
    return name.endsWith('.html') || name.endsWith('.htm');
  }

  /// Whether [doc] can show as its page: a web page of this machine's,
  /// its own tab (not a diff, nor a revision), where the build has the
  /// browser.
  bool hasPreview(IdeDocument doc) =>
      EmbeddedBrowser.instance.available &&
      isWebPage(doc.path) &&
      _workspace().files is! IdeHostFiles &&
      doc.diff == null &&
      doc.readRevision == null &&
      !doc.isMedia &&
      doc.openError == null;

  bool previewing(IdeDocument? doc) =>
      doc != null && hasPreview(doc) && _previews.contains(doc.path);

  /// Shows [doc] as its page, or as its source.
  void setPreview(IdeDocument doc, bool on) {
    if (!hasPreview(doc) || previewing(doc) == on) return;
    on ? _previews.add(doc.path) : _previews.remove(doc.path);
    notifyListeners();
  }

  /// [doc]'s page.
  Widget build(IdeDocument doc) => EmbeddedPageView(
    key: ValueKey(('webPage', doc.path)),
    url: Uri.file(doc.path).toString(),
  );
}
