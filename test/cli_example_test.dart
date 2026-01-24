@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:ftpconnect/ftpconnect.dart';
import 'package:test/test.dart';

void main() {
  final env = Platform.environment;
  final host = env['FTP_HOST'];
  final port = int.tryParse(env['FTP_PORT'] ?? '') ?? 990;
  final user = env['FTP_USER'] ?? 'bblp';
  final pass = env['FTP_PASS'];
  final secureDataEnv = (env['FTP_SECURE_DATA'] ?? '').toLowerCase();
  final secureDataChannel = secureDataEnv != '0' && secureDataEnv != 'false';

  final skipReason = host == null || pass == null
      ? 'Set FTP_HOST and FTP_PASS to run against the real server.'
      : null;

  test(
    'cli_example ftps connect',
    () async {
      final ftp = FTPConnect(
        host!,
        port: port,
        user: user,
        pass: pass!,
        securityType: SecurityType.ftps,
        showLog: true,
        secureDataChannel: secureDataChannel,
      );

      ftp.transferMode = TransferMode.passive;

      expect(await ftp.connect(), isTrue);
      final feat = await ftp.sendCustomCommand('FEAT');
      expect(feat.isSuccessCode(), isTrue);
      await ftp.setTransferType(TransferType.ascii);
      ftp.listCommand = ListCommand.list;
      final names = await ftp.listDirectoryContentOnlyNames();
      expect(names, isA<List<String>>());
      print('Remote listing (${names.length}): ${names.join(', ')}');
      expect(await ftp.disconnect(), isTrue);
    },
    skip: skipReason,
  );
}
