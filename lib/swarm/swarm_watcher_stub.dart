import 'swarm_model.dart';

SwarmSnapshot? readSwarmSnapshotSync(
  String brainDir,
  String swarmId, {
  DateTime? activeSince,
  Map<String, DateTime> stoppedUntil = const {},
}) => null;

Future<List<SwarmWorkerStep>> readSwarmWorkerTranscript(
  String brainDir,
  String conversationId,
) async => const [];

typedef SwarmWorkerUsageEvent = ({
  String memberName,
  String conversationId,
  SwarmMemberRole role,
  String? memberModel,
  String? brief,
  WorkerUsageEntry usage,
});

class SwarmWatcher {
  SwarmWatcher({
    required this.brainDir,
    required this.swarmId,
    required this.onSnapshot,
    this.onWorkerUsage,
    this.activeSince,
    this.recordUsageSince,
    this.pollInterval = const Duration(milliseconds: 1200),
  });

  final String brainDir;
  final String swarmId;
  final void Function(SwarmSnapshot snapshot) onSnapshot;
  final void Function(List<SwarmWorkerUsageEvent> events)? onWorkerUsage;
  DateTime? activeSince;
  final DateTime? recordUsageSince;
  final Duration pollInterval;

  static void clearDiskCache() {}

  void markStopped(
    String memberName, [
    Duration grace = const Duration(seconds: 2),
  ]) {}
  void updateActiveSince(DateTime time) {}
  void start() {}
  void startAsync() {}
  void checkNow() {}
  void dispose() {}
}
