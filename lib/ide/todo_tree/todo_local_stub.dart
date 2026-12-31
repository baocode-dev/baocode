import 'todo_local.dart';

Future<Map<String, TodoLocalVerifyResult>?> verifyLocalTodoFiles(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
}) async => null;

Future<Map<String, TodoLocalVerifyResult>?> scanLocalTodoFiles(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
}) async => null;

Future<TodoLocalVerifyResult?> scanLocalTodoFile(
  String path, {
  required List<String> tags,
  required int maxMatches,
  required int maxBytes,
}) async => null;

Future<({bool exists, List<TodoDirEntry> entries})?> listLocalTodoDirectory(
  String directory,
) async => null;
