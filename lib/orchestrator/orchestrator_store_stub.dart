import 'orchestrator_store.dart';

/// Web/non-IO fallback storage for [OrchestratorStore].
OrchestratorModeStorage createOrchestratorModeStorage({String? filePath}) =>
    MemoryOrchestratorModeStorage();
