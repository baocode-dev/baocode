// CEF's sub-processes (renderer, GPU, network…): `BaoCode Helper.app` and
// its variants in the app's Contents/Frameworks, as build.sh makes them.
// The framework where the app says (--baocode-cef-framework: the browser
// plugin's, downloaded), else beside them (a build with it inside).

#include <cstring>
#include <string>

#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char* argv[]) {
  static const char kFramework[] = "--baocode-cef-framework=";
  std::string framework;
  for (int i = 1; i < argc; i++) {
    if (strncmp(argv[i], kFramework, sizeof kFramework - 1) == 0) {
      framework = argv[i] + sizeof kFramework - 1;
    }
  }
  CefScopedLibraryLoader library_loader;
  if (framework.empty()) {
    if (!library_loader.LoadInHelper()) return 1;
  } else if (!cef_load_library((framework + "/Chromium Embedded Framework").c_str())) {
    return 1;
  }
  CefMainArgs main_args(argc, argv);
  return CefExecuteProcess(main_args, nullptr, nullptr);
}
