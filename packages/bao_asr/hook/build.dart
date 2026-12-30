import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_rust/native_toolchain_rust.dart';

/// Builds rust/ (dkaraush/tinyasr behind bao_asr's C interface in
/// lib/src/ffi.dart) for desktop platforms and tests alike. rustup fetches
/// the toolchain pinned in rust/rust-toolchain.toml. The web has none.
///
/// A library already built, at `build/prebuilt/<target>/`, is taken as it
/// is: CI's, from the cache bao_asr.yml fills for rust/ as it is
/// (release.yml, checks.yml, remote.yml and plugins.yml restore it).
void main(List<String> arguments) async {
  await build(arguments, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final prebuilt = _prebuilt(input);
    if (prebuilt != null) {
      output.assets.code.add(
        CodeAsset(
          package: input.packageName,
          name: 'src/ffi.dart',
          linkMode: DynamicLoadingBundled(),
          file: prebuilt.uri,
        ),
      );
      output.dependencies.add(prebuilt.uri);
      return;
    }
    await const RustBuilder(assetName: 'src/ffi.dart')
        .run(input: input, output: output);
  });
}

File? _prebuilt(BuildInput input) {
  final code = input.config.code;
  if (code.linkModePreference == LinkModePreference.static ||
      code.linkModePreference == LinkModePreference.preferStatic) {
    return null;
  }
  final triple = switch ((code.targetOS, code.targetArchitecture)) {
    (OS.macOS, Architecture.arm64) => 'aarch64-apple-darwin',
    (OS.macOS, Architecture.x64) => 'x86_64-apple-darwin',
    (OS.windows, Architecture.arm64) => 'aarch64-pc-windows-msvc',
    (OS.windows, Architecture.x64) => 'x86_64-pc-windows-msvc',
    (OS.linux, Architecture.arm64) => 'aarch64-unknown-linux-gnu',
    (OS.linux, Architecture.x64) => 'x86_64-unknown-linux-gnu',
    _ => null,
  };
  if (triple == null) return null;
  final name = code.targetOS.libraryFileName(
    'bao_asr',
    DynamicLoadingBundled(),
  );
  final file = File.fromUri(
    input.packageRoot.resolve('build/prebuilt/$triple/$name'),
  );
  return file.existsSync() ? file : null;
}
