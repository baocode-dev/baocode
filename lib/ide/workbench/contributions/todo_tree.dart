import '../../services/todo_tree.dart';
import '../../todo_tree/todo_tree_controller.dart';
import '../actions.dart';
import '../context_keys.dart';
import '../contributions.dart';
import '../services.dart';

/// Commands and context keys for the built-in Todo Tree sidebar view.
class TodoTreeContribution extends WorkbenchRegistrations {
  TodoTreeContribution(WorkbenchServices services) {
    final todoTree = services.get<TodoTreeService>();
    final controller = todoTree.controller;

    add(
      services.get<ActionRegistry>().registerAll([
        WorkbenchAction(
          id: 'todoTree.refresh',
          category: 'Todo Tree',
          title: 'Refresh',
          run: (_, _) => todoTree.refresh(),
        ),
        WorkbenchAction(
          id: 'todoTree.groupByFile',
          category: 'Todo Tree',
          title: 'Group by File',
          precondition: (_) => controller.groupMode != TodoGroupMode.byFile,
          run: (_, _) => controller.groupMode = TodoGroupMode.byFile,
        ),
        WorkbenchAction(
          id: 'todoTree.groupByTag',
          category: 'Todo Tree',
          title: 'Group by Tag',
          precondition: (_) => controller.groupMode != TodoGroupMode.byTag,
          run: (_, _) => controller.groupMode = TodoGroupMode.byTag,
        ),
        WorkbenchAction(
          id: 'todoTree.collapseAll',
          category: 'Todo Tree',
          title: 'Collapse All',
          precondition: (_) =>
              controller.rows.isNotEmpty && controller.anyExpanded,
          run: (_, _) => controller.collapseAll(),
        ),
        WorkbenchAction(
          id: 'todoTree.expandAll',
          category: 'Todo Tree',
          title: 'Expand All',
          precondition: (_) =>
              controller.rows.isNotEmpty && !controller.anyExpanded,
          run: (_, _) => controller.expandAll(),
        ),
      ]),
    );
    add(services.get<ContextKeyService>().addProvider(todoTree.contextKey));
  }
}
