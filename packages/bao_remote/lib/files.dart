/// A project's files as the IDE sees them, without `dart:io`.
library;

export 'package:bao_agent/encoding.dart';

export 'src/files/browse.dart'
    show
        BrowseEntry,
        BrowseRoot,
        BrowseRootKind,
        windowsAppExecutionAliasExists;
export 'src/files/ide_file.dart';
