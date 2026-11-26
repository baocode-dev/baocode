// CEF's sub-processes (renderer, GPU, network…): `BaoCode Helper.app` and
// its variants in the app's Contents/Frameworks, as build.sh makes them.

#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) return 1;
  CefMainArgs main_args(argc, argv);
  return CefExecuteProcess(main_args, nullptr, nullptr);
}
