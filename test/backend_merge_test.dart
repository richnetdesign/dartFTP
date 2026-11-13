import 'dart:io';
import 'dart:typed_data';

import 'package:ftpconnect/ftpconnect.dart';
import 'package:test/test.dart';

class MemoryBackend implements FTPBackend {
  String directory = '/';
  Uint8List bytes = Uint8List(0);
  String? uploadedName;

  @override
  Future<bool> connect(String user, String pass) async => true;
  @override
  Future<bool> disconnect() async => true;
  @override
  Future<String> currentDirectory() async => directory;
  @override
  Future<bool> changeDirectory(String? path) async {
    directory = path!;
    return true;
  }

  @override
  Future<List<FTPEntry>> listDirectoryContent() async => [
    FTPEntry.parse(directory, ListCommand.nlst),
  ];
  @override
  Future<bool> uploadFile(
    File file, {
    String sRemoteName = '',
    FileProgress? onProgress,
  }) async {
    bytes = await file.readAsBytes();
    uploadedName = sRemoteName;
    return true;
  }

  @override
  Future<bool> downloadFile(
    String? name,
    File file, {
    FileProgress? onProgress,
  }) async {
    await file.writeAsBytes(bytes);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  tearDown(() => FTPConnect.setDefaultBackendFactory(null));

  test(
    'backend clients retain the upstream common interface and byte API',
    () async {
      final backend = MemoryBackend();
      final client = FTPConnect.withBackend(backend);
      expect(client, isA<FileTransferClient>());
      expect(await client.connect(), isTrue);
      final bytes = Uint8List.fromList([0, 255, 42]);
      expect(await client.uploadData(bytes, 'data.bin'), isTrue);
      expect(backend.uploadedName, 'data.bin');
      expect(await client.downloadToBytes('data.bin'), bytes);
      expect(
        (await client.listDirectoryContent('/other')).single.name,
        '/other',
      );
      expect(await client.currentDirectory(), '/');
      expect(await client.disconnect(), isTrue);
    },
  );

  test('default backend factory receives connection settings', () async {
    FTPBackendOptions? received;
    FTPConnect.setDefaultBackendFactory((options) {
      received = options;
      return MemoryBackend();
    });
    final client = FTPConnect(
      'example.invalid',
      port: 990,
      securityType: SecurityType.ftps,
      secureDataChannel: false,
      listCommand: ListCommand.list,
    );
    expect(received!.host, 'example.invalid');
    expect(received!.port, 990);
    expect(received!.secureDataChannel, isFalse);
    expect(await client.connect(), isTrue);
    expect(await client.disconnect(), isTrue);
  });
}
