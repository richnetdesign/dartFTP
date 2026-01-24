@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:ftpconnect/ftpconnect.dart';
import 'package:test/test.dart';

void main() {
  final env = Platform.environment;
  final runTest = env['FTP_CURL_TEST'] == '1';
  final host = env['FTP_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['FTP_PORT'] ?? '') ?? 990;
  final user = env['FTP_USER'] ?? 'user';
  final pass = env['FTP_PASS'] ?? 'pass';
  final libPath = env['CURL_LIBRARY_PATH'];

  test(
    'curl backend ftps list',
    () async {
      final backend = CurlFTPBackend(
        host: host,
        port: port,
        securityType: SecurityType.ftps,
        verifyCertificate: false,
        secureDataChannel: true,
        libraryPath: libPath,
      );
      final ftp = FTPConnect.withBackend(backend, user: user, pass: pass);
      ftp.listCommand = ListCommand.list;

      expect(await ftp.connect(), isTrue);
      final entries = await ftp.listDirectoryContent();
      expect(entries, isNotEmpty);
      print('Curl listing (${entries.length})');
      expect(await ftp.disconnect(), isTrue);
    },
    //skip: runTest ? null : 'Set FTP_CURL_TEST=1 to run.',
  );
}
