import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../ftp_entry.dart';
import '../ftp_exceptions.dart';
import '../ftp_reply.dart';
import '../ftpconnect_base.dart';

class CurlFTPBackend implements FTPBackend {
  CurlFTPBackend({
    required this.host,
    int? port,
    this.securityType = SecurityType.ftp,
    this.verifyCertificate = true,
    this.secureDataChannel = true,
    this.timeout = const Duration(seconds: 30),
    DynamicLibrary? library,
    String? libraryPath,
  })  : port = port ?? (securityType == SecurityType.ftps ? 990 : 21),
        _bindings = _CurlBindings(
          library ?? _openLibrary(libraryPath),
        );

  final String host;
  final int port;
  final SecurityType securityType;
  final bool verifyCertificate;
  final bool secureDataChannel;
  final Duration timeout;
  final _CurlBindings _bindings;

  ListCommand _listCommand = ListCommand.mlsd;
  String _currentDirectory = '/';
  String? _user;
  String? _pass;
  bool _connected = false;

  @override
  set transferMode(TransferMode pTransferMode) {
    // No-op for the curl backend.
  }

  @override
  set listCommand(ListCommand pListCommand) {
    _listCommand = pListCommand;
  }

  @override
  set supportIPV6(bool pSupportIPV6) {
    // No-op for the curl backend.
  }

  @override
  Future<void> setTransferType(TransferType pTransferType) async {
    // No-op for the curl backend.
  }

  @override
  Future<bool> connect(String user, String pass) async {
    _user = user;
    _pass = pass;
    _connected = true;
    return true;
  }

  @override
  Future<bool> disconnect() async {
    _connected = false;
    return true;
  }

  @override
  Future<FTPReply> sendCustomCommand(String pCmd) {
    throw UnsupportedError('Custom commands are not supported by CurlFTPBackend');
  }

  @override
  Future<bool> uploadFile(
    File fFile, {
    String sRemoteName = '',
    FileProgress? onProgress,
  }) {
    throw UnsupportedError('Upload is not supported by CurlFTPBackend yet');
  }

  @override
  Future<bool> downloadFile(
    String? sRemoteName,
    File fFile, {
    FileProgress? onProgress,
  }) {
    throw UnsupportedError('Download is not supported by CurlFTPBackend yet');
  }

  @override
  Future<bool> makeDirectory(String sDirectory) {
    throw UnsupportedError('Directory creation is not supported yet');
  }

  @override
  Future<bool> deleteEmptyDirectory(String? sDirectory) {
    throw UnsupportedError('Directory deletion is not supported yet');
  }

  @override
  Future<bool> changeDirectory(String? sDirectory) async {
    if (sDirectory == null || sDirectory.isEmpty) {
      return false;
    }
    if (sDirectory == '..') {
      if (_currentDirectory != '/') {
        final segments =
            _currentDirectory.split('/')..removeWhere((s) => s.isEmpty);
        if (segments.isNotEmpty) {
          segments.removeLast();
        }
        _currentDirectory =
            segments.isEmpty ? '/' : '/${segments.join('/')}';
      }
      return true;
    }
    if (sDirectory.startsWith('/')) {
      _currentDirectory = sDirectory;
      return true;
    }
    if (_currentDirectory.endsWith('/')) {
      _currentDirectory = '$_currentDirectory$sDirectory';
    } else {
      _currentDirectory = '$_currentDirectory/$sDirectory';
    }
    return true;
  }

  @override
  Future<String> currentDirectory() async {
    return _currentDirectory;
  }

  @override
  Future<List<FTPEntry>> listDirectoryContent() async {
    _requireConnected();
    final listing = _performList();
    final entries = <FTPEntry>[];
    for (final line in const LineSplitter().convert(listing)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      entries.add(FTPEntry.parse(trimmed, _listCommand));
    }
    return entries;
  }

  @override
  Future<bool> rename(String sOldName, String sNewName) {
    throw UnsupportedError('Rename is not supported yet');
  }

  @override
  Future<bool> deleteFile(String? sFilename) {
    throw UnsupportedError('Delete is not supported yet');
  }

  @override
  Future<bool> existFile(String sFilename) {
    throw UnsupportedError('existFile is not supported yet');
  }

  @override
  Future<int> sizeFile(String sFilename) {
    throw UnsupportedError('sizeFile is not supported yet');
  }

  void _requireConnected() {
    if (!_connected || _user == null || _pass == null) {
      throw FTPConnectException('Not connected');
    }
  }

  String _scheme() =>
      securityType == SecurityType.ftps ? 'ftps' : 'ftp';

  int _useSslValue() {
    if (securityType == SecurityType.ftp) {
      return _CurlUseSsl.none;
    }
    if (secureDataChannel) {
      return _CurlUseSsl.all;
    }
    return _CurlUseSsl.control;
  }

  String _buildUrl() {
    var path = _currentDirectory;
    if (path.isEmpty) path = '/';
    if (!path.startsWith('/')) path = '/$path';
    if (!path.endsWith('/')) path = '$path/';
    return '${_scheme()}://$host:$port$path';
  }

  String _performList() {
    final handle = _bindings.easyInit();
    if (handle == nullptr) {
      throw FTPConnectException('Failed to initialize curl');
    }

    final writeContext = _CurlWriteContext();
    final dataPtr = calloc<Uint8>(1).cast<Void>();
    _writeContexts[dataPtr.address] = writeContext;

    Pointer<Utf8>? urlPtr;
    Pointer<Utf8>? userPtr;
    Pointer<Utf8>? passPtr;
    Pointer<Utf8>? customPtr;

    try {
      urlPtr = _buildUrl().toNativeUtf8();
      userPtr = _user!.toNativeUtf8();
      passPtr = _pass!.toNativeUtf8();

      _bindings.setoptPointer(handle, _CurlOption.url, urlPtr.cast<Void>());
      _bindings.setoptPointer(
          handle, _CurlOption.username, userPtr.cast<Void>());
      _bindings.setoptPointer(
          handle, _CurlOption.password, passPtr.cast<Void>());
      _bindings.setoptPointer(
          handle, _CurlOption.writeData, dataPtr);
      _bindings.setoptPointer(
          handle, _CurlOption.writeFunction, _writeCallbackPtr.cast<Void>());
      _bindings.setoptLong(
          handle, _CurlOption.timeoutMs, timeout.inMilliseconds);
      _bindings.setoptLong(
          handle, _CurlOption.connectTimeoutMs, timeout.inMilliseconds);
      _bindings.setoptLong(
          handle, _CurlOption.sslVerifyPeer, verifyCertificate ? 1 : 0);
      _bindings.setoptLong(
          handle, _CurlOption.sslVerifyHost, verifyCertificate ? 2 : 0);
      _bindings.setoptLong(handle, _CurlOption.useSsl, _useSslValue());
      _bindings.setoptLong(handle, _CurlOption.sslSessionIdCache, 1);
      _bindings.setoptLong(handle, _CurlOption.ftpSslCcc, 0);

      if (_listCommand == ListCommand.nlst) {
        _bindings.setoptLong(handle, _CurlOption.dirListOnly, 1);
      }
      if (_listCommand == ListCommand.mlsd) {
        customPtr = 'MLSD'.toNativeUtf8();
        _bindings.setoptPointer(
            handle, _CurlOption.customRequest, customPtr.cast<Void>());
      }

      final result = _bindings.easyPerform(handle);
      if (result != _CurlCode.ok) {
        throw FTPConnectException(
          'Curl list failed',
          _bindings.errorString(result),
        );
      }

      return utf8.decode(writeContext.bytes, allowMalformed: true);
    } finally {
      if (urlPtr != null) calloc.free(urlPtr);
      if (userPtr != null) calloc.free(userPtr);
      if (passPtr != null) calloc.free(passPtr);
      if (customPtr != null) calloc.free(customPtr);
      _writeContexts.remove(dataPtr.address);
      calloc.free(dataPtr);
      _bindings.easyCleanup(handle);
    }
  }
}

DynamicLibrary _openLibrary(String? libraryPath) {
  if (libraryPath != null) {
    return DynamicLibrary.open(libraryPath);
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('libcurl.dll');
  }
  if (Platform.isMacOS) {
    return DynamicLibrary.open('libcurl.dylib');
  }
  if (Platform.isAndroid) {
    return DynamicLibrary.open('libcurl.so');
  }
  try {
    return DynamicLibrary.open('libcurl.so.4');
  } catch (_) {
    return DynamicLibrary.open('libcurl.so');
  }
}

class _CurlBindings {
  _CurlBindings(this._lib) {
    _ensureGlobalInit();
  }

  final DynamicLibrary _lib;
  static bool _globalInitialized = false;

  late final int Function(int) _curlGlobalInit = Platform.isWindows
      ? _lib.lookupFunction<_CurlGlobalInitWinNative, _CurlGlobalInitDart>(
          'curl_global_init')
      : _lib.lookupFunction<_CurlGlobalInitNative, _CurlGlobalInitDart>(
          'curl_global_init');
  late final Pointer<Void> Function() _curlEasyInit =
      _lib.lookupFunction<_CurlEasyInitNative, _CurlEasyInitDart>(
          'curl_easy_init');
  late final void Function(Pointer<Void>) _curlEasyCleanup =
      _lib.lookupFunction<_CurlEasyCleanupNative, _CurlEasyCleanupDart>(
          'curl_easy_cleanup');
  late final int Function(Pointer<Void>) _curlEasyPerform =
      _lib.lookupFunction<_CurlEasyPerformNative, _CurlEasyPerformDart>(
          'curl_easy_perform');
  late final Pointer<Utf8> Function(int) _curlEasyStrError =
      _lib.lookupFunction<_CurlEasyStrErrorNative, _CurlEasyStrErrorDart>(
          'curl_easy_strerror');

  late final int Function(Pointer<Void>, int, Pointer<Void>) _curlEasySetoptPtr =
      _lib.lookupFunction<_CurlEasySetoptPtrNative, _CurlEasySetoptPtrDart>(
          'curl_easy_setopt');

  late final int Function(Pointer<Void>, int, int) _curlEasySetoptLong =
      Platform.isWindows
          ? _lib.lookupFunction<_CurlEasySetoptLongWinNative,
              _CurlEasySetoptLongDart>('curl_easy_setopt')
          : _lib.lookupFunction<_CurlEasySetoptLongNative,
              _CurlEasySetoptLongDart>('curl_easy_setopt');

  void _ensureGlobalInit() {
    if (_globalInitialized) return;
    _curlGlobalInit(_CurlGlobal.defaultInit);
    _globalInitialized = true;
  }

  Pointer<Void> easyInit() => _curlEasyInit();
  void easyCleanup(Pointer<Void> handle) => _curlEasyCleanup(handle);
  int easyPerform(Pointer<Void> handle) => _curlEasyPerform(handle);

  int setoptPointer(Pointer<Void> handle, int option, Pointer<Void> value) =>
      _curlEasySetoptPtr(handle, option, value);
  int setoptLong(Pointer<Void> handle, int option, int value) =>
      _curlEasySetoptLong(handle, option, value);

  String errorString(int code) =>
      _curlEasyStrError(code).toDartString();
}

class _CurlWriteContext {
  final BytesBuilder _builder = BytesBuilder();
  List<int> get bytes => _builder.takeBytes();
}

final Map<int, _CurlWriteContext> _writeContexts = {};

final Pointer<NativeFunction<_CurlWriteCallbackNative>> _writeCallbackPtr =
    Pointer.fromFunction<_CurlWriteCallbackNative>(_curlWriteCallback, 0);

int _curlWriteCallback(
    Pointer<Uint8> ptr, int size, int nmemb, Pointer<Void> userdata) {
  final context = _writeContexts[userdata.address];
  if (context == null) {
    return 0;
  }
  final total = size * nmemb;
  if (total <= 0) {
    return 0;
  }
  context._builder.add(ptr.asTypedList(total));
  return total;
}

class _CurlOption {
  static const int url = 10002;
  static const int writeFunction = 20011;
  static const int writeData = 10001;
  static const int customRequest = 10036;
  static const int dirListOnly = 48;
  static const int useSsl = 119;
  static const int sslVerifyPeer = 64;
  static const int sslVerifyHost = 81;
  static const int sslSessionIdCache = 150;
  static const int ftpSslCcc = 154;
  static const int timeoutMs = 155;
  static const int connectTimeoutMs = 156;
  static const int username = 10173;
  static const int password = 10174;
}

class _CurlUseSsl {
  static const int none = 0;
  static const int control = 2;
  static const int all = 3;
}

class _CurlCode {
  static const int ok = 0;
}

class _CurlGlobal {
  static const int defaultInit = 3;
}

typedef _CurlWriteCallbackNative = IntPtr Function(
    Pointer<Uint8>, IntPtr, IntPtr, Pointer<Void>);
typedef _CurlGlobalInitNative = Int32 Function(IntPtr);
typedef _CurlGlobalInitWinNative = Int32 Function(Int32);
typedef _CurlGlobalInitDart = int Function(int);
typedef _CurlEasyInitNative = Pointer<Void> Function();
typedef _CurlEasyInitDart = Pointer<Void> Function();
typedef _CurlEasyCleanupNative = Void Function(Pointer<Void>);
typedef _CurlEasyCleanupDart = void Function(Pointer<Void>);
typedef _CurlEasyPerformNative = Int32 Function(Pointer<Void>);
typedef _CurlEasyPerformDart = int Function(Pointer<Void>);
typedef _CurlEasyStrErrorNative = Pointer<Utf8> Function(Int32);
typedef _CurlEasyStrErrorDart = Pointer<Utf8> Function(int);
typedef _CurlEasySetoptPtrNative = Int32 Function(
    Pointer<Void>, Int32, VarArgs<(Pointer<Void>,)>);
typedef _CurlEasySetoptPtrDart = int Function(
    Pointer<Void>, int, Pointer<Void>);
typedef _CurlEasySetoptLongNative = Int32 Function(
    Pointer<Void>, Int32, VarArgs<(IntPtr,)>);
typedef _CurlEasySetoptLongWinNative = Int32 Function(
    Pointer<Void>, Int32, VarArgs<(Int32,)>);
typedef _CurlEasySetoptLongDart = int Function(
    Pointer<Void>, int, int);
