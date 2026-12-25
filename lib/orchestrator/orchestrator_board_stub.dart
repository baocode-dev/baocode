import 'orchestrator_board.dart';

/// Web/non-IO storage factory returning an in-memory board store.
OrchestratorBoardStorage createOrchestratorBoardStorage({String? dirPath}) =>
    MemoryOrchestratorBoardStorage();
