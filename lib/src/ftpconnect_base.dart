import 'dart:io';

import 'package:ftpconnect/ftpconnect.dart';
import 'package:path/path.dart';

import 'commands/directory.dart';
import 'commands/file.dart';
import 'ftp_reply.dart';
import 'ftp_socket.dart';
import 'utils.dart';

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

typedef DataSocketConnector = Future<Socket> Function(
    DataSocketRequest request);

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

class FTPConnect {
  final String _user;
  final String _pass;
  late final FTPBackend? _backend;
  FTPSocket? _socket;

  static FTPBackendFactory? _defaultBackendFactory;

  static void setDefaultBackendFactory(FTPBackendFactory? factory) {
    _defaultBackendFactory = factory;
  }

  static FTPBackendFactory? get defaultBackendFactory =>
      _defaultBackendFactory;

  /// Create a FTP Client instance
  ///
  /// [host]: Hostname or IP Address
  /// [port]: Port number (Defaults to 21 for FTP and FTPES, 990 for FTPS)
  /// [user]: Username (Defaults to anonymous)
  /// [pass]: Password if not anonymous login
  /// [debug]: Enable Debug Logging
  /// [timeout]: Timeout in seconds to wait for responses
  /// [secureDataChannel]: Enable TLS for data channel when using FTPS/FTPES
  /// [dataSocketConnector]: Override data socket creation for custom TLS handling
  FTPConnect(
    String host, {
    int? port,
    String user = 'anonymous',
    String pass = '',
    bool showLog = false,
    SecurityType securityType = SecurityType.ftp,
    Logger? logger,
    SecurityContext? securityContext,
    int timeout = 30,
    bool secureDataChannel = true,
    DataSocketConnector? dataSocketConnector,
  })  : _user = user,
        _pass = pass {
    final resolvedPort = port ?? (securityType == SecurityType.ftps ? 990 : 21);
    final backendFactory = _defaultBackendFactory;
    if (backendFactory != null) {
      _backend = backendFactory(
        FTPBackendOptions(
          host: host,
          port: resolvedPort,
          securityType: securityType,
          logger: logger,
          showLog: showLog,
          securityContext: securityContext,
          timeout: timeout,
          secureDataChannel: secureDataChannel,
          dataSocketConnector: dataSocketConnector,
        ),
      );
      return;
    }
    _backend = null;
    _socket = FTPSocket(
      host,
      resolvedPort,
      securityType,
      logger ?? Logger(isEnabled: showLog),
      timeout,
      securityContext: securityContext,
      secureDataChannel: secureDataChannel,
      dataSocketConnector: dataSocketConnector,
    );
  }

  FTPConnect.withBackend(
    FTPBackend backend, {
    String user = 'anonymous',
    String pass = '',
  })  : _user = user,
        _pass = pass {
    _backend = backend;
  }

  set transferMode(TransferMode pTransferMode) {
    final backend = _backend;
    if (backend != null) {
      backend.transferMode = pTransferMode;
      return;
    }
    _socket!.transferMode = pTransferMode;
  }

  set listCommand(ListCommand pListCommand) {
    final backend = _backend;
    if (backend != null) {
      backend.listCommand = pListCommand;
      return;
    }
    _socket!.listCommand = pListCommand;
  }

  set supportIPV6(bool pSupportIPV6) {
    final backend = _backend;
    if (backend != null) {
      backend.supportIPV6 = pSupportIPV6;
      return;
    }
    _socket!.supportIPV6 = pSupportIPV6;
  }

  /// Set current transfer type of connection
  ///
  /// Supported types are: [TransferType.auto], [TransferType.ascii], [TransferType.binary],
  Future<void> setTransferType(TransferType pTransferType) async {
    final backend = _backend;
    if (backend != null) {
      await backend.setTransferType(pTransferType);
      return;
    }
    if (_socket!.transferType == pTransferType) return;
    await _socket!.setTransferType(pTransferType);
  }

  /// Connect to the FTP Server
  /// return true if we are connected successfully
  Future<bool> connect() {
    final backend = _backend;
    if (backend != null) {
      return backend.connect(_user, _pass);
    }
    return _socket!.connect(_user, _pass);
  }

  /// Disconnect from the FTP Server
  /// return true if we are disconnected successfully
  Future<bool> disconnect() {
    final backend = _backend;
    if (backend != null) {
      return backend.disconnect();
    }
    return _socket!.disconnect();
  }

  Future<FTPReply> sendCustomCommand(String pCmd) {
    final backend = _backend;
    if (backend != null) {
      return backend.sendCustomCommand(pCmd);
    }
    return _socket!.sendCommand(pCmd);
  }

  /// Upload the File [fFile] to the current directory
  Future<bool> uploadFile(
    File fFile, {
    String sRemoteName = '',
    FileProgress? onProgress,
  }) {
    final backend = _backend;
    if (backend != null) {
      return backend.uploadFile(
        fFile,
        sRemoteName: sRemoteName,
        onProgress: onProgress,
      );
    }
    return FTPFile(_socket!).upload(
      fFile,
      remoteName: sRemoteName,
      onProgress: onProgress,
    );
  }

  /// Download the Remote File [sRemoteName] to the local File [fFile]
  Future<bool> downloadFile(
    String? sRemoteName,
    File fFile, {
    FileProgress? onProgress,
  }) {
    final backend = _backend;
    if (backend != null) {
      return backend.downloadFile(
        sRemoteName,
        fFile,
        onProgress: onProgress,
      );
    }
    return FTPFile(_socket!)
        .download(sRemoteName, fFile, onProgress: onProgress);
  }

  /// Create a new Directory with the Name of [sDirectory] in the current directory.
  ///
  /// Returns `true` if the directory was created successfully
  /// Returns `false` if the directory could not be created or already exists
  Future<bool> makeDirectory(String sDirectory) {
    final backend = _backend;
    if (backend != null) {
      return backend.makeDirectory(sDirectory);
    }
    return FTPDirectory(_socket!).makeDirectory(sDirectory);
  }

  /// Deletes the Directory with the Name of [sDirectory] in the current directory.
  ///
  /// Returns `true` if the directory was deleted successfully
  /// Returns `false` if the directory could not be deleted or does not nexist
  Future<bool> deleteEmptyDirectory(String? sDirectory) {
    final backend = _backend;
    if (backend != null) {
      return backend.deleteEmptyDirectory(sDirectory);
    }
    return FTPDirectory(_socket!).deleteEmptyDirectory(sDirectory);
  }

  /// Deletes the Directory with the Name of [sDirectory] in the current directory.
  ///
  /// Returns `true` if the directory was deleted successfully
  /// Returns `false` if the directory could not be deleted or does not nexist
  /// THIS USEFUL TO DELETE NON EMPTY DIRECTORY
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

  /// Change into the Directory with the Name of [sDirectory] within the current directory.
  ///
  /// Use `..` to navigate back
  /// Returns `true` if the directory was changed successfully
  /// Returns `false` if the directory could not be changed (does not exist, no permissions or another error)
  Future<bool> changeDirectory(String? sDirectory) {
    final backend = _backend;
    if (backend != null) {
      return backend.changeDirectory(sDirectory);
    }
    return FTPDirectory(_socket!).changeDirectory(sDirectory);
  }

  /// Returns the current directory
  Future<String> currentDirectory() {
    final backend = _backend;
    if (backend != null) {
      return backend.currentDirectory();
    }
    return FTPDirectory(_socket!).currentDirectory();
  }

  /// Returns the content of the current directory
  /// [cmd] refer to the used command for the server, there is servers working
  /// with MLSD and other with LIST
  Future<List<FTPEntry>> listDirectoryContent() {
    final backend = _backend;
    if (backend != null) {
      return backend.listDirectoryContent();
    }
    return FTPDirectory(_socket!).directoryContent();
  }

  /// Returns the content names of the current directory
  /// [cmd] refer to the used command for the server, there is servers working
  /// with MLSD and other with LIST for detailed content
  Future<List<String>> listDirectoryContentOnlyNames() {
    final backend = _backend;
    if (backend != null) {
      return backend
          .listDirectoryContent()
          .then((entries) => entries.map((e) => e.name).toList());
    }
    return FTPDirectory(_socket!).directoryContentNames();
  }

  /// Rename a file (or directory) from [sOldName] to [sNewName]
  Future<bool> rename(String sOldName, String sNewName) {
    final backend = _backend;
    if (backend != null) {
      return backend.rename(sOldName, sNewName);
    }
    return FTPFile(_socket!).rename(sOldName, sNewName);
  }

  /// Delete the file [sFilename] from the server
  Future<bool> deleteFile(String? sFilename) {
    final backend = _backend;
    if (backend != null) {
      return backend.deleteFile(sFilename);
    }
    return FTPFile(_socket!).delete(sFilename);
  }

  /// check the existence of  the file [sFilename] from the server
  Future<bool> existFile(String sFilename) {
    final backend = _backend;
    if (backend != null) {
      return backend.existFile(sFilename);
    }
    return FTPFile(_socket!).exist(sFilename);
  }

  /// returns the file [sFilename] size from server,
  /// returns -1 if file does not exist
  Future<int> sizeFile(String sFilename) {
    final backend = _backend;
    if (backend != null) {
      return backend.sizeFile(sFilename);
    }
    return FTPFile(_socket!).size(sFilename);
  }

  /// Upload the File [fileToUpload] to the current directory
  /// if [pRemoteName] is not setted the remote file will take take the same local name
  /// [pRetryCount] number of attempts
  ///
  /// this strategy can be used when we don't need to go step by step
  /// (connect -> upload -> disconnect) or there is a need for a number of attemps
  /// in case of a poor connexion for example
  Future<bool> uploadFileWithRetry(
    File fileToUpload, {
    String pRemoteName = '',
    int pRetryCount = 1,
    FileProgress? onProgress,
  }) {
    Future<bool> uploadFileRetry() async {
      bool res = await uploadFile(
        fileToUpload,
        sRemoteName: pRemoteName,
        onProgress: onProgress,
      );
      return res;
    }

    return Utils.retryAction(() => uploadFileRetry(), pRetryCount);
  }

  /// Download the Remote File [pRemoteName] to the local File [pLocalFile]
  /// [pRetryCount] number of attempts
  ///
  /// this strategy can be used when we don't need to go step by step
  /// (connect -> download -> disconnect) or there is a need for a number of attempts
  /// in case of a poor connexion for example
  Future<bool> downloadFileWithRetry(
    String pRemoteName,
    File pLocalFile, {
    int pRetryCount = 1,
    FileProgress? onProgress,
  }) {
    Future<bool> downloadFileRetry() async {
      bool res = await downloadFile(
        pRemoteName,
        pLocalFile,
        onProgress: onProgress,
      );
      return res;
    }

    return Utils.retryAction(() => downloadFileRetry(), pRetryCount);
  }

  /// Download the Remote Directory [pRemoteDir] to the local File [pLocalDir]
  /// [pRetryCount] number of attempts
  Future<bool> downloadDirectory(String pRemoteDir, Directory pLocalDir,
      {int pRetryCount = 1}) {
    Future<bool> downloadDir(String? pRemoteDir, Directory pLocalDir) async {
      await pLocalDir.create(recursive: true);

      //read remote directory content
      if (!await changeDirectory(pRemoteDir)) {
        throw FTPConnectException('Cannot download directory',
            '$pRemoteDir not found or inaccessible !');
      }
      List<FTPEntry> dirContent = await listDirectoryContent();
      await Future.forEach(dirContent, (FTPEntry entry) async {
        if (entry.type == FTPEntryType.file) {
          File localFile = File(join(pLocalDir.path, entry.name));
          await downloadFile(entry.name, localFile);
        } else if (entry.type == FTPEntryType.dir) {
          //create a local directory
          var localDir = await Directory(join(pLocalDir.path, entry.name))
              .create(recursive: true);
          await downloadDir(entry.name, localDir);
          //back to current folder
          await changeDirectory('..');
        }
      });
      return true;
    }

    Future<bool> downloadDirRetry() async {
      bool res = await downloadDir(pRemoteDir, pLocalDir);
      return res;
    }

    return Utils.retryAction(() => downloadDirRetry(), pRetryCount);
  }

  /// check the existence of the Directory with the Name of [pDirectory].
  ///
  /// Returns `true` if the directory was changed successfully
  /// Returns `false` if the directory could not be changed (does not exist, no permissions or another error)
  Future<bool> checkFolderExistence(String pDirectory) {
    return changeDirectory(pDirectory);
  }

  /// Create a new Directory with the Name of [pDirectory] in the current directory if it does not exist.
  ///
  /// Returns `true` if the directory exists or was created successfully
  /// Returns `false` if the directory not found and could not be created
  Future<bool> createFolderIfNotExist(String pDirectory) async {
    if (!await checkFolderExistence(pDirectory)) {
      return makeDirectory(pDirectory);
    }
    return true;
  }
}

///Note that [list] and [mlsd] return content detailed
///BUT [nlst] return only dir/file names inside the given directory
enum ListCommand { nlst, list, mlsd }

enum TransferType { auto, ascii, binary }

enum TransferMode { active, passive }

enum SecurityType { ftp, ftps, ftpes }

extension CommandListTypeEnum on ListCommand {
  String get describeEnum => toString().substring(toString().indexOf('.') + 1);
}
