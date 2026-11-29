import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> arguments) async {
  await build(arguments, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }
    final os = input.config.code.targetOS;
    final architecture = input.config.code.targetArchitecture;
    final package = input.packageName;

    switch (os) {
      case OS.linux:
        final arch = _linuxArch(architecture);
        final prebuilt = arch == null
            ? null
            : File('native/linux/$arch/libcurl.so');
        if (prebuilt != null && prebuilt.existsSync()) {
          // Bundled build carries the FTP TLS session-resume patch
          // (native/curl/ftp-session-resume.patch) required by FTPS
          // servers that refuse full handshakes on data connections.
          final shared =
              Directory(input.outputDirectoryShared.toFilePath());
          shared.createSync(recursive: true);
          final outFile = File('${shared.path}/libcurl.so');
          outFile.writeAsBytesSync(prebuilt.readAsBytesSync());
          output.assets.code.add(
            CodeAsset(
              package: package,
              name: 'libcurl.dart',
              linkMode: DynamicLoadingBundled(),
              file: outFile.uri,
            ),
          );
        } else {
          output.assets.code.add(
            CodeAsset(
              package: package,
              name: 'libcurl.dart',
              linkMode: DynamicLoadingSystem(Uri.file('libcurl.so.4')),
            ),
          );
        }
        break;
      case OS.windows:
        final dll = File('native/windows/libcurl.dll');
        if (dll.existsSync()) {
          output.assets.code.add(
            CodeAsset(
              package: package,
              name: 'libcurl.dart',
              linkMode: DynamicLoadingBundled(),
              file: dll.uri,
            ),
          );
        } else {
          output.assets.code.add(
            CodeAsset(
              package: package,
              name: 'libcurl.dart',
              linkMode: DynamicLoadingSystem(Uri.file('libcurl.dll')),
            ),
          );
        }
        break;
      case OS.android:
        final abi = _androidAbi(architecture);
        if (abi != null) {
          final so = File('native/android/$abi/libcurl.so');
          if (so.existsSync()) {
            output.assets.code.add(
              CodeAsset(
                package: package,
                name: 'libcurl.dart',
                linkMode: DynamicLoadingBundled(),
                file: so.uri,
              ),
            );
          }
        }
        break;
      default:
        break;
    }
  });
}

String? _androidAbi(Architecture architecture) {
  switch (architecture) {
    case Architecture.arm64:
      return 'arm64-v8a';
    case Architecture.arm:
      return 'armeabi-v7a';
    case Architecture.x64:
      return 'x86_64';
    case Architecture.ia32:
      return 'x86';
    default:
      return null;
  }
}

String? _linuxArch(Architecture architecture) {
  switch (architecture) {
    case Architecture.x64:
      return 'x86_64';
    case Architecture.arm64:
      return 'arm64';
    default:
      return null;
  }
}
