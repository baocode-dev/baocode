#include "include/bao_screen/bao_screen_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "bao_screen_plugin.h"

void BaoScreenPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  bao_screen::BaoScreenPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
