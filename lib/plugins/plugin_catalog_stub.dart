import 'plugin_catalog.dart';
import 'plugin_models.dart';

Future<LocalFolderInstallKind> classifyLocalPluginFolder(
  String folderPath,
) async => LocalFolderInstallKind.invalid;

Future<List<OfficialCatalogEntry>> fetchOfficialCatalog(
  String registrySource,
) async => const [];

Future<String?> installCatalogEntry({
  required String registrySource,
  required OfficialCatalogEntry entry,
  required PluginController controller,
}) async {
  throw UnsupportedError('Plugin installation is not supported on the web.');
}
