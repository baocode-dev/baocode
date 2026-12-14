/// No file system (the web): nothing is in a temporary folder.
bool isTempFolder(String path) => false;

/// No file system (the web): no temporary folders.
const List<String> tempFolderRoots = [];
