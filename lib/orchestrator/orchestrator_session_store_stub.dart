import 'orchestrator_session_store.dart';

OrchestratorSessionStorage createOrchestratorSessionStorage({
  String? dirPath,
}) => MemoryOrchestratorSessionStorage();
