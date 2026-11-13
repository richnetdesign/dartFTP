import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart';

import '../common/file_transfer_client.dart';
import '../common/ftp_entry.dart';
import '../common/ftp_enums.dart';
import '../common/ftp_exceptions.dart';
import '../common/logger.dart';
import 'commands/directory.dart';
import 'commands/file.dart';
import 'ftp_reply.dart';
import 'ftp_socket.dart';

/// Data socket connection request for FTPS/FTPES data transfers.
class DataSocketRequest {
  final String host;
  final int port;
  final SecurityType securityType;
  final SecurityContext securityContext;
  final Duration timeout;
  final bool secureDataChannel;

  const DataSocketRequest({
    required this.host,
    required this.port,
    required this.securityType,
    required this.securityContext,
    required this.timeout,
    required this.secureDataChannel,
  });
}

typedef DataSocketConnector =
    Future<Socket> Function(DataSocketRequest request);

/// Options for constructing a custom FTP backend.
class FTPBackendOptions {
  final String host;
  final int port;
  final SecurityType securityType;
  final Logger? logger;
  final bool showLog;
  final SecurityContext? securityContext;
  final int timeout;
  final bool secureDataChannel;
  final DataSocketConnector? dataSocketConnector;

  const FTPBackendOptions({
    required this.host,
    required this.port,
    required this.securityType,
    required this.logger,
    required this.showLog,
    required this.securityContext,
    required this.timeout,
    required this.secureDataChannel,
    required this.dataSocketConnector,
  });
}

typedef FTPBackendFactory = FTPBackend Function(FTPBackendOptions options);

/// Custom FTP backend for servers requiring non-standard TLS handling.
///
/// Implement this to provide a full FTP client via FFI or external bindings.
abstract class FTPBackend {
  set transferMode(TransferMode pTransferMode);
  set listCommand(ListCommand pListCommand);
  set supportIPV6(bool pSupportIPV6);

  Future<void> setTransferType(TransferType pTransferType);
  Future<bool> connect(String user, String pass);
  Future<bool> disconnect();
  Future<FTPReply> sendCustomCommand(String pCmd);

  Future<bool> uploadFile(
    File fFile, {
    String sRemoteName = '',
    FileProgress? onProgress,
  });

  Future<bool> downloadFile(
    String? sRemoteName,
    File fFile, {
    FileProgress? onProgress,
  });

  Future<bool> makeDirectory(String sDirectory);
  Future<bool> deleteEmptyDirectory(String? sDirectory);
  Future<bool> changeDirectory(String? sDirectory);
  Future<String> currentDirectory();
  Future<List<FTPEntry>> listDirectoryContent();
  Future<bool> rename(String sOldName, String sNewName);
  Future<bool> deleteFile(String? sFilename);
  Future<bool> existFile(String sFilename);
  Future<int> sizeFile(String sFilename);
}

class FTPConnect extends FileTransferClient {
  late FTPSocket _socket;
  FTPBackend? _backend;
  static FTPBackendFactory? _defaultBackendFactory;
  static void setDefaultBackendFactory(FTPBackendFactory? factory) =>
      _defaultBackendFactory = factory;
  static FTPBackendFactory? get defaultBackendFactory => _defaultBackendFactory;
  late bool _supportIPV6;
  bool get supportIPV6 => _supportIPV6;
  set supportIPV6(bool value) {
    _supportIPV6 = value;
    if (_backend != null) {
      _backend!.supportIPV6 = value;
    } else {
      _socket.supportIPV6 = value;
    }
  }

  late ListCommand _listCommand;
  ListCommand get listCommand => _listCommand;
  set listCommand(ListCommand value) {
    _listCommand = value;
    if (_backend != null) {
      _backend!.listCommand = value;
    } else {
      _socket.listCommand = value;
    }
  }

  late TransferMode _transferMode;
  TransferMode get transferMode => _transferMode;
  set transferMode(TransferMode value) {
    _transferMode = value;
    if (_backend != null) {
      _backend!.transferMode = value;
    } else {
      _socket.transferMode = value;
    }
  }

  final TransferType transferType;

  /// Create a FTP Client instance
  ///
  /// [host]: Hostname or IP Address
  /// [port]: Port number (Defaults to 21 for FTP and FTPES, 990 for FTPS)
  /// [user]: Username (Defaults to anonymous)
  /// [pass]: Password if not anonymous login
  /// [debug]: Enable Debug Logging
  /// [timeout]: Timeout in seconds to wait for responses
  FTPConnect(
    super.host, {
    int? port,
    super.user,
    super.pass,
    bool showLog = false,
    SecurityType securityType = SecurityType.ftp,
    super.logger,
    super.timeout,
    bool supportIPV6 = false,
    ListCommand listCommand = ListCommand.mlsd,
    TransferMode transferMode = TransferMode.passive,
    this.transferType = TransferType.auto,
    SecurityContext? securityContext,
    bool secureDataChannel = true,
    DataSocketConnector? dataSocketConnector,
  }) : super(
         showLog: showLog,
         port: port ?? (securityType == SecurityType.ftps ? 990 : 21),
       ) {
    _supportIPV6 = supportIPV6;
    _listCommand = listCommand;
    _transferMode = transferMode;
    final factory = _defaultBackendFactory;
    if (factory != null) {
      _backend = factory(
        FTPBackendOptions(
          host: host,
          port: this.port,
          securityType: securityType,
          logger: logger,
          showLog: showLog,
          securityContext: securityContext,
          timeout: timeout,
          secureDataChannel: secureDataChannel,
          dataSocketConnector: dataSocketConnector,
        ),
      );
      _backend!.supportIPV6 = supportIPV6;
      _backend!.listCommand = listCommand;
      _backend!.transferMode = transferMode;
      return;
    }
    _socket = FTPSocket(
      host,
      this.port,
      securityType,
      logger,
      timeout,
      securityContext: securityContext,
      secureDataChannel: secureDataChannel,
      dataSocketConnector: dataSocketConnector,
      supportIPV6: supportIPV6,
      listCommand: listCommand,
      transferMode: transferMode,
      transferType: transferType,
    );
  }

  FTPConnect.withBackend(FTPBackend backend, {super.user, super.pass})
    : transferType = TransferType.auto,
      super('', port: 21) {
    _backend = backend;
    _supportIPV6 = false;
    _listCommand = ListCommand.mlsd;
    _transferMode = TransferMode.passive;
  }

  /// Set current transfer type of connection
  ///
  /// Supported types are: [TransferType.auto], [TransferType.ascii], [TransferType.binary],
  Future<void> setTransferType(TransferType pTransferType) async {
    if (_backend != null) return _backend!.setTransferType(pTransferType);
    if (_socket.transferType == pTransferType) return;
    await _socket.setTransferType(pTransferType);
  }

  /// Connect to the FTP Server
  /// return true if we are connected successfully
  @override
  Future<bool> connect() =>
      _backend?.connect(user, pass) ?? _socket.connect(user, pass);

  /// Disconnect from the FTP Server
  /// return true if we are disconnected successfully
  @override
  Future<bool> disconnect() => _backend?.disconnect() ?? _socket.disconnect();

  Future<FTPReply> sendCustomCommand(String pCmd) =>
      _backend?.sendCustomCommand(pCmd) ?? _socket.sendCommand(pCmd);

  /// Upload the File [fFile] to the current directory
  @override
  Future<bool> uploadFile(
    File fFile, {
    String? sRemoteName,
    FileProgress? onProgress,
  }) {
    if (_backend != null) {
      return _backend!.uploadFile(
        fFile,
        sRemoteName: sRemoteName ?? '',
        onProgress: onProgress,
      );
    }
    return FTPFile(
      _socket,
    ).upload(fFile, remoteName: sRemoteName, onProgress: onProgress);
  }

  /// Download the Remote File [sRemoteName] to the local File [fFile]
  @override
  Future<bool> downloadFile(
    String sRemoteName,
    File fFile, {
    FileProgress? onProgress,
  }) {
    if (_backend != null) {
      return _backend!.downloadFile(sRemoteName, fFile, onProgress: onProgress);
    }
    return FTPFile(
      _socket,
    ).download(sRemoteName, fFile, onProgress: onProgress);
  }

  /// Upload the in-memory bytes [data] to the current directory as [sRemoteName]
  @override
  Future<bool> uploadData(
    Uint8List data,
    String sRemoteName, {
    FileProgress? onProgress,
  }) {
    if (_backend != null) {
      return _uploadBackendData(data, sRemoteName, onProgress);
    }
    return FTPFile(
      _socket,
    ).uploadData(data, sRemoteName, onProgress: onProgress);
  }

  /// Download the Remote File [sRemoteName] and return its content in memory
  @override
  Future<Uint8List> downloadToBytes(
    String sRemoteName, {
    FileProgress? onProgress,
  }) {
    if (_backend != null) return _downloadBackendBytes(sRemoteName, onProgress);
    return FTPFile(
      _socket,
    ).downloadToBytes(sRemoteName, onProgress: onProgress);
  }

  Future<bool> _uploadBackendData(
    Uint8List data,
    String name,
    FileProgress? progress,
  ) async {
    final temp = await Directory.systemTemp.createTemp('ftpconnect-upload-');
    try {
      final file = await File(join(temp.path, 'data')).writeAsBytes(data);
      return await uploadFile(file, sRemoteName: name, onProgress: progress);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<Uint8List> _downloadBackendBytes(
    String name,
    FileProgress? progress,
  ) async {
    final temp = await Directory.systemTemp.createTemp('ftpconnect-download-');
    try {
      final file = File(join(temp.path, 'data'));
      await downloadFile(name, file, onProgress: progress);
      return await file.readAsBytes();
    } finally {
      await temp.delete(recursive: true);
    }
  }

  /// Create a new Directory with the Name of [sDirectory] in the current directory.
  ///
  /// Returns `true` if the directory was created successfully
  /// Returns `false` if the directory could not be created or already exists
  @override
  Future<bool> makeDirectory(String sDirectory) {
    if (_backend != null) return _backend!.makeDirectory(sDirectory);
    return FTPDirectory(_socket).makeDirectory(sDirectory);
  }

  /// Deletes the Directory with the Name of [sDirectory] in the current directory.
  ///
  /// Returns `true` if the directory was deleted successfully
  /// Returns `false` if the directory could not be deleted or does not nexist
  @override
  Future<bool> deleteEmptyDirectory(String sDirectory) {
    if (_backend != null) return _backend!.deleteEmptyDirectory(sDirectory);
    return FTPDirectory(_socket).deleteEmptyDirectory(sDirectory);
  }

  /// Deletes the Directory with the Name of [sDirectory] in the current directory.
  ///
  /// Returns `true` if the directory was deleted successfully
  /// Returns `false` if the directory could not be deleted or does not nexist
  /// THIS USEFUL TO DELETE NON EMPTY DIRECTORY
  @override
  Future<bool> deleteDirectory(String sDirectory) async {
    String currentDir = await currentDirectory();
    if (!await changeDirectory(sDirectory)) {
      throw FTPConnectException("Couldn't change directory to $sDirectory");
    }
    List<FTPEntry> dirContent = await listDirectoryContent();
    await Future.forEach(dirContent, (FTPEntry entry) async {
      if (entry.type == FTPEntryType.file) {
        if (!await deleteFile(entry.name)) {
          throw FTPConnectException("Couldn't delete file ${entry.name}");
        }
      } else {
        if (!await deleteDirectory(entry.name)) {
          throw FTPConnectException("Couldn't delete folder ${entry.name}");
        }
      }
    });
    await changeDirectory(currentDir);
    return await deleteEmptyDirectory(sDirectory);
  }

  /// Deletes the Directory [sDirectory] even when it is not empty.
  ///
  /// Removes all of its content recursively then the directory itself.
  /// Returns `false` (instead of throwing) when the directory does not exist
  /// or cannot be removed.
  @override
  Future<bool> deleteNonEmptyDirectory(String sDirectory) async {
    try {
      return await deleteDirectory(sDirectory);
    } catch (e) {
      logger.log('Cannot delete directory $sDirectory: $e');
      return false;
    }
  }

  /// Change into the Directory with the Name of [sDirectory] within the current directory.
  ///
  /// Use `..` to navigate back
  /// Returns `true` if the directory was changed successfully
  /// Returns `false` if the directory could not be changed (does not exist, no permissions or another error)
  @override
  Future<bool> changeDirectory(String sDirectory) {
    if (_backend != null) return _backend!.changeDirectory(sDirectory);
    return FTPDirectory(_socket).changeDirectory(sDirectory);
  }

  /// Returns the current directory
  @override
  Future<String> currentDirectory() {
    if (_backend != null) return _backend!.currentDirectory();
    return FTPDirectory(_socket).currentDirectory();
  }

  /// Returns the content of the current directory
  /// [cmd] refer to the used command for the server, there is servers working
  /// with MLSD and other with LIST
  @override
  Future<List<FTPEntry>> listDirectoryContent([String? sDirectory]) {
    if (_backend != null) return _listBackendDirectory(sDirectory);
    return FTPDirectory(_socket).directoryContent(sDirectory);
  }

  Future<List<FTPEntry>> _listBackendDirectory(String? directory) async {
    final backend = _backend!;
    if (directory == null) return backend.listDirectoryContent();
    final previous = await backend.currentDirectory();
    if (!await backend.changeDirectory(directory)) {
      throw FTPConnectException('Cannot change directory', directory);
    }
    try {
      return await backend.listDirectoryContent();
    } finally {
      await backend.changeDirectory(previous);
    }
  }

  Future<List<String>> listDirectoryContentOnlyNames() async =>
      (await listDirectoryContent()).map((entry) => entry.name).toList();

  /// Rename a file (or directory) from [sOldName] to [sNewName]
  @override
  Future<bool> rename(String sOldName, String sNewName) {
    if (_backend != null) return _backend!.rename(sOldName, sNewName);
    return FTPFile(_socket).rename(sOldName, sNewName);
  }

  /// Delete the file [sFilename] from the server
  @override
  Future<bool> deleteFile(String sFilename) {
    if (_backend != null) return _backend!.deleteFile(sFilename);
    return FTPFile(_socket).delete(sFilename);
  }

  /// check the existence of  the file [sFilename] from the server
  @override
  Future<bool> existFile(String sFilename) {
    if (_backend != null) return _backend!.existFile(sFilename);
    return FTPFile(_socket).exist(sFilename);
  }

  /// returns the file [sFilename] size from server,
  /// returns -1 if file does not exist
  @override
  Future<int> sizeFile(String sFilename) {
    if (_backend != null) return _backend!.sizeFile(sFilename);
    return FTPFile(_socket).size(sFilename);
  }

  /// Download the Remote Directory [pRemoteDir] to the local File [pLocalDir]
  @override
  Future<bool> downloadDirectory(String pRemoteDir, Directory pLocalDir) {
    Future<bool> downloadDir(String pRemoteDir, Directory pLocalDir) async {
      await pLocalDir.create(recursive: true);

      //read remote directory content
      if (!await changeDirectory(pRemoteDir)) {
        throw FTPConnectException(
          'Cannot download directory',
          '$pRemoteDir not found or inaccessible !',
        );
      }
      List<FTPEntry> dirContent = await listDirectoryContent();
      await Future.forEach(dirContent, (FTPEntry entry) async {
        if (entry.type == FTPEntryType.file) {
          File localFile = File(join(pLocalDir.path, entry.name));
          await downloadFile(entry.name, localFile);
        } else if (entry.type == FTPEntryType.dir) {
          //create a local directory
          var localDir = await Directory(
            join(pLocalDir.path, entry.name),
          ).create(recursive: true);
          await downloadDir(entry.name, localDir);
          //back to current folder
          await changeDirectory('..');
        }
      });
      return true;
    }

    return downloadDir(pRemoteDir, pLocalDir);
  }

  /// Upload the local Directory [pLocalDir] recursively into the remote
  /// directory [pRemoteDir] (created if it does not exist).
  @override
  Future<bool> uploadDirectory(
    Directory pLocalDir,
    String pRemoteDir, {
    FileProgress? onProgress,
  }) async {
    Future<bool> uploadDir(Directory localDir, String remoteDir) async {
      final String currentDir = await currentDirectory();
      if (!await createFolderIfNotExist(remoteDir)) {
        throw FTPConnectException(
          'Cannot upload directory',
          'Could not create remote $remoteDir',
        );
      }
      if (!await changeDirectory(remoteDir)) {
        throw FTPConnectException(
          'Cannot upload directory',
          '$remoteDir not found or inaccessible !',
        );
      }

      final List<FileSystemEntity> entities = localDir.listSync();
      for (final FileSystemEntity entity in entities) {
        final String name = basename(entity.path);
        if (entity is File) {
          await uploadFile(entity, sRemoteName: name, onProgress: onProgress);
        } else if (entity is Directory) {
          await uploadDir(entity, name);
        }
      }

      await changeDirectory(currentDir);
      return true;
    }

    return uploadDir(pLocalDir, pRemoteDir);
  }

  /// check the existence of the Directory with the Name of [pDirectory].
  ///
  /// Returns `true` if the directory was changed successfully
  /// Returns `false` if the directory could not be changed (does not exist, no permissions or another error)
  @override
  Future<bool> checkFolderExistence(String pDirectory) {
    return changeDirectory(pDirectory);
  }

  /// Create a new Directory with the Name of [pDirectory] in the current directory if it does not exist.
  ///
  /// Returns `true` if the directory exists or was created successfully
  /// Returns `false` if the directory not found and could not be created
  @override
  Future<bool> createFolderIfNotExist(String pDirectory) async {
    if (!await checkFolderExistence(pDirectory)) {
      return makeDirectory(pDirectory);
    }
    return true;
  }
}
