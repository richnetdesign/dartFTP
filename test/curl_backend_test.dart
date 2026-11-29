@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:ftpconnect/ftpconnect.dart';
import 'package:test/test.dart';

void main() {
  final env = Platform.environment;
  final runTest = env['FTP_CURL_TEST'] == '1';
  final runWriteTest = env['FTP_CURL_TEST_WRITE'] == '1';
  final host = env['FTP_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['FTP_PORT'] ?? '') ?? 990;
  final user = env['FTP_USER'] ?? 'user';
  final pass = env['FTP_PASS'] ?? 'pass';
  final libPath = env['CURL_LIBRARY_PATH'];
  final remoteDir = env['FTP_REMOTE_DIR'] ?? 'ftpconnect_test';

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
    skip: runTest ? null : 'Set FTP_CURL_TEST=1 to run.',
  );

  test(
    'curl backend ftps upload/download',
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
      var dirCreated = false;
      try {
        dirCreated = await ftp.makeDirectory(remoteDir);
        final changed = await ftp.changeDirectory(remoteDir);
        if (!changed) {
          throw Exception('Failed to enter remote directory $remoteDir');
        }

        final stamp = DateTime.now().millisecondsSinceEpoch;
        final remoteName = 'curl_test_$stamp.txt';
        final remoteRenamed = 'curl_test_${stamp}_renamed.txt';
        final localFile =
            File('${Directory.systemTemp.path}/curl_upload_$stamp.txt');
        final downloadFile =
            File('${Directory.systemTemp.path}/curl_download_$stamp.txt');
        final content = 'curl backend test $stamp\n';
        await localFile.writeAsString(content);

        expect(
          await ftp.uploadFile(localFile, sRemoteName: remoteName),
          isTrue,
        );

        final size = await ftp.sizeFile(remoteName);
        expect(size, greaterThanOrEqualTo(content.length));
        expect(await ftp.existFile(remoteName), isTrue);

        expect(
          await ftp.downloadFile(remoteName, downloadFile),
          isTrue,
        );
        expect(await downloadFile.readAsString(), content);

        expect(await ftp.rename(remoteName, remoteRenamed), isTrue);
        expect(await ftp.existFile(remoteName), isFalse);
        expect(await ftp.existFile(remoteRenamed), isTrue);

        expect(await ftp.deleteFile(remoteRenamed), isTrue);
      } finally {
        if (dirCreated) {
          try {
            await ftp.changeDirectory('..');
            await ftp.deleteEmptyDirectory(remoteDir);
          } catch (_) {
            // ignore cleanup errors
          }
        }
        await ftp.disconnect();
      }
    },
    skip: runTest && runWriteTest
        ? null
        : 'Set FTP_CURL_TEST=1 and FTP_CURL_TEST_WRITE=1 to run.',
  );
}
