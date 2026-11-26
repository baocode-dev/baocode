// A web page's preview as its editor's pane (see WebPagePreviewService),
// and the commands that switch it and its source.

import '../../ide_workspace.dart';
import '../../services/web_page_preview.dart';
import '../actions.dart';
import '../contributions.dart';
import '../editor_panes.dart';
import '../services.dart';

class WebPagePreviewContribution extends WorkbenchRegistrations {
  WebPagePreviewContribution(WorkbenchServices services) {
    final previews = services.get<WebPagePreviewService>();
    IdeDocument? active() => services.find<IdeWorkspace>()?.active;
    add(
      services.get<EditorPaneRegistry>().register(
        EditorPane(
          id: 'workbench.editor.webPagePreview',
          accepts: previews.previewing,
          build: (context, doc) => previews.build(doc),
        ),
        priority: EditorPanePriority.markdownPreview,
      ),
    );
    add(
      services.get<ActionRegistry>().registerAll([
        WorkbenchAction(
          id: 'baocode.html.showPreview',
          category: 'HTML',
          title: 'Open Preview',
          precondition: (_) => switch (active()) {
            final doc? => previews.hasPreview(doc) && !previews.previewing(doc),
            null => false,
          },
          run: (_, _) => previews.setPreview(active()!, true),
        ),
        WorkbenchAction(
          id: 'baocode.html.showSource',
          category: 'HTML',
          title: 'Show Source',
          precondition: (_) => previews.previewing(active()),
          run: (_, _) => previews.setPreview(active()!, false),
        ),
      ]),
    );
  }
}
