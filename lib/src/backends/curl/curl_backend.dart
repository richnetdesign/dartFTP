import '../../common/ftp_enums.dart';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../common/ftp_entry.dart';
import '../../common/ftp_exceptions.dart';
import '../../ftp/ftp_reply.dart';
import '../../ftp/ftpconnect_base.dart';
import '../../common/file_transfer_client.dart' show FileProgress;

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
  }) : port = port ?? (securityType == SecurityType.ftps ? 990 : 21),
       _bindings = _CurlBindings(library ?? _openLibrary(libraryPath));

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
  Future<FTPReply> sendCustomCommand(String pCmd) async {
    _requireConnected();
    final trimmed = pCmd.trim();
    if (trimmed.isEmpty) {
      throw FTPConnectException('Command cannot be empty');
    }
    return _withHandle(_buildUrlForDirectory(_currentDirectory), (handle) {
      final quote = _buildQuote([trimmed]);
      try {
        _bindings.setoptPointer(handle, _CurlOption.quote, quote.list);
        _bindings.setoptLong(handle, _CurlOption.noBody, 1);
        _bindings.setoptLong(handle, _CurlOption.noProgress, 1);
        final result = _bindings.easyPerform(handle);
        if (result != _CurlCode.ok) {
          throw FTPConnectException(
            'Curl custom command failed',
            _bindings.errorString(result),
          );
        }
        final code = _bindings.getinfoLong(handle, _CurlInfo.responseCode);
        return FTPReply(code == 0 ? 200 : code, 'OK');
      } finally {
        quote.dispose();
      }
    });
  }

  @override
  Future<bool> uploadFile(
    File fFile, {
    String sRemoteName = '',
    FileProgress? onProgress,
  }) async {
    _requireConnected();
    if (!fFile.existsSync()) {
      throw FTPConnectException('Local file does not exist', fFile.path);
    }
    final remoteName = sRemoteName.isNotEmpty
        ? sRemoteName
        : p.basename(fFile.path);
    if (remoteName.isEmpty) {
      throw FTPConnectException('Remote filename cannot be empty');
    }
    final resolved = _resolvePath(remoteName);
    final url = _buildUrlForPath(resolved);
    final fileSize = fFile.lengthSync();
    final raf = fFile.openSync(mode: FileMode.read);
    final context = _CurlFileReadContext(raf, fileSize, onProgress);
    final dataPtr = calloc<Uint8>(1).cast<Void>();
    _uploadContexts[dataPtr.address] = context;
    try {
      return _withHandle<bool>(url, (handle) {
        _bindings.setoptLong(handle, _CurlOption.upload, 1);
        _bindings.setoptPointer(
          handle,
          _CurlOption.readFunction,
          _readCallbackPtr.cast<Void>(),
        );
        _bindings.setoptPointer(handle, _CurlOption.readData, dataPtr);
        _bindings.setoptLong(handle, _CurlOption.noProgress, 1);
        _bindings.setoptOffT(handle, _CurlOption.inFileSizeLarge, fileSize);
        final result = _bindings.easyPerform(handle);
        if (result != _CurlCode.ok) {
          throw FTPConnectException(
            'Curl upload failed',
            _bindings.errorString(result),
          );
        }
        return true;
      });
    } finally {
      _uploadContexts.remove(dataPtr.address);
      calloc.free(dataPtr);
      raf.closeSync();
    }
  }

  @override
  Future<bool> downloadFile(
    String? sRemoteName,
    File fFile, {
    FileProgress? onProgress,
  }) async {
    _requireConnected();
    final remoteName = sRemoteName?.trim() ?? '';
    if (remoteName.isEmpty) {
      throw FTPConnectException('Remote filename cannot be empty');
    }
    final resolved = _resolvePath(remoteName);
    final fileSize = await sizeFile(remoteName);
    if (fileSize == -1) {
      throw FTPConnectException('Remote file does not exist', remoteName);
    }
    final url = _buildUrlForPath(resolved);
    final raf = fFile.openSync(mode: FileMode.write);
    final context = _CurlFileWriteContext(raf, fileSize, onProgress);
    final dataPtr = calloc<Uint8>(1).cast<Void>();
    _downloadContexts[dataPtr.address] = context;
    try {
      return _withHandle<bool>(url, (handle) {
        _bindings.setoptPointer(handle, _CurlOption.writeData, dataPtr);
        _bindings.setoptPointer(
          handle,
          _CurlOption.writeFunction,
          _fileWriteCallbackPtr.cast<Void>(),
        );
        _bindings.setoptLong(handle, _CurlOption.noProgress, 1);
        final result = _bindings.easyPerform(handle);
        if (result != _CurlCode.ok) {
          throw FTPConnectException(
            'Curl download failed',
            _bindings.errorString(result),
          );
        }
        return true;
      });
    } finally {
      _downloadContexts.remove(dataPtr.address);
      calloc.free(dataPtr);
      raf.closeSync();
    }
  }

  @override
  Future<bool> makeDirectory(String sDirectory) async {
    _requireConnected();
    if (sDirectory.trim().isEmpty) {
      return false;
    }
    final resolved = _resolvePath(sDirectory);
    return _performQuote(['MKD $resolved']);
  }

  @override
  Future<bool> deleteEmptyDirectory(String? sDirectory) async {
    _requireConnected();
    final directory = sDirectory?.trim() ?? '';
    if (directory.isEmpty) {
      return false;
    }
    final resolved = _resolvePath(directory);
    return _performQuote(['RMD $resolved']);
  }

  @override
  Future<bool> changeDirectory(String? sDirectory) async {
    if (sDirectory == null || sDirectory.isEmpty) {
      return false;
    }
    _requireConnected();
    final resolved = _resolvePath(sDirectory);
    final ok = _performQuote(['CWD $resolved']);
    if (ok) {
      _currentDirectory = resolved;
    }
    return ok;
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
  Future<bool> rename(String sOldName, String sNewName) async {
    _requireConnected();
    if (sOldName.trim().isEmpty || sNewName.trim().isEmpty) {
      return false;
    }
    final oldPath = _resolvePath(sOldName);
    final newPath = _resolvePath(sNewName);
    return _performQuote(['RNFR $oldPath', 'RNTO $newPath']);
  }

  @override
  Future<bool> deleteFile(String? sFilename) async {
    _requireConnected();
    final filename = sFilename?.trim() ?? '';
    if (filename.isEmpty) {
      return false;
    }
    final resolved = _resolvePath(filename);
    return _performQuote(['DELE $resolved']);
  }

  @override
  Future<bool> existFile(String sFilename) async {
    _requireConnected();
    final size = await sizeFile(sFilename);
    return size != -1;
  }

  @override
  Future<int> sizeFile(String sFilename) async {
    _requireConnected();
    if (sFilename.trim().isEmpty) {
      return -1;
    }
    final resolved = _resolvePath(sFilename);
    final url = _buildUrlForPath(resolved);
    return _withHandle<int>(url, (handle) {
      _bindings.setoptLong(handle, _CurlOption.noBody, 1);
      _bindings.setoptLong(handle, _CurlOption.noProgress, 1);
      final result = _bindings.easyPerform(handle);
      if (result != _CurlCode.ok) {
        return -1;
      }
      return _bindings.getinfoOffT(handle, _CurlInfo.contentLengthDownloadT);
    });
  }

  void _requireConnected() {
    if (!_connected || _user == null || _pass == null) {
      throw FTPConnectException('Not connected');
    }
  }

  String _scheme() => securityType == SecurityType.ftps ? 'ftps' : 'ftp';

  int _useSslValue() {
    if (securityType == SecurityType.ftp) {
      return _CurlUseSsl.none;
    }
    if (secureDataChannel) {
      return _CurlUseSsl.all;
    }
    return _CurlUseSsl.control;
  }

  String _cleanPath(String path) {
    if (path.isEmpty) {
      return '/';
    }
    final parts = path.split('/');
    final segments = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') {
        continue;
      }
      if (part == '..') {
        if (segments.isNotEmpty) {
          segments.removeLast();
        }
        continue;
      }
      segments.add(part);
    }
    return segments.isEmpty ? '/' : '/${segments.join('/')}';
  }

  String _resolvePath(String path) {
    if (path.startsWith('/')) {
      return _cleanPath(path);
    }
    final base = _currentDirectory;
    final joined = base.endsWith('/') ? '$base$path' : '$base/$path';
    return _cleanPath(joined);
  }

  String _buildUrlForPath(String path) {
    final cleaned = _cleanPath(path);
    return '${_scheme()}://$host:$port$cleaned';
  }

  String _buildUrlForDirectory(String path) {
    var url = _buildUrlForPath(path);
    if (!url.endsWith('/')) {
      url = '$url/';
    }
    return url;
  }

  T _withHandle<T>(String url, T Function(Pointer<Void> handle) action) {
    final handle = _bindings.easyInit();
    if (handle == nullptr) {
      throw FTPConnectException('Failed to initialize curl');
    }

    Pointer<Utf8>? urlPtr;
    Pointer<Utf8>? userPtr;
    Pointer<Utf8>? passPtr;

    try {
      urlPtr = url.toNativeUtf8();
      userPtr = _user!.toNativeUtf8();
      passPtr = _pass!.toNativeUtf8();

      _bindings.setoptPointer(handle, _CurlOption.url, urlPtr.cast<Void>());
      _bindings.setoptPointer(
        handle,
        _CurlOption.username,
        userPtr.cast<Void>(),
      );
      _bindings.setoptPointer(
        handle,
        _CurlOption.password,
        passPtr.cast<Void>(),
      );
      _bindings.setoptLong(
        handle,
        _CurlOption.timeoutMs,
        timeout.inMilliseconds,
      );
      _bindings.setoptLong(
        handle,
        _CurlOption.connectTimeoutMs,
        timeout.inMilliseconds,
      );
      _bindings.setoptLong(
        handle,
        _CurlOption.sslVerifyPeer,
        verifyCertificate ? 1 : 0,
      );
      _bindings.setoptLong(
        handle,
        _CurlOption.sslVerifyHost,
        verifyCertificate ? 2 : 0,
      );
      _bindings.setoptLong(handle, _CurlOption.useSsl, _useSslValue());
      _bindings.setoptLong(handle, _CurlOption.sslSessionIdCache, 1);
      _bindings.setoptLong(handle, _CurlOption.ftpSslCcc, 0);

      return action(handle);
    } finally {
      if (urlPtr != null) calloc.free(urlPtr);
      if (userPtr != null) calloc.free(userPtr);
      if (passPtr != null) calloc.free(passPtr);
      _bindings.easyCleanup(handle);
    }
  }

  bool _performQuote(List<String> commands) {
    if (commands.isEmpty) {
      return false;
    }
    return _withHandle(_buildUrlForDirectory(_currentDirectory), (handle) {
      final quote = _buildQuote(commands);
      try {
        _bindings.setoptPointer(handle, _CurlOption.quote, quote.list);
        _bindings.setoptLong(handle, _CurlOption.noBody, 1);
        _bindings.setoptLong(handle, _CurlOption.noProgress, 1);
        final result = _bindings.easyPerform(handle);
        return result == _CurlCode.ok;
      } finally {
        quote.dispose();
      }
    });
  }

  _CurlQuoteList _buildQuote(List<String> commands) {
    Pointer<Void> list = nullptr;
    final strings = <Pointer<Utf8>>[];
    for (final command in commands) {
      final ptr = command.toNativeUtf8();
      strings.add(ptr);
      list = _bindings.slistAppend(list, ptr);
      if (list == nullptr) {
        for (final str in strings) {
          calloc.free(str);
        }
        throw FTPConnectException('Failed to allocate curl command list');
      }
    }
    return _CurlQuoteList(_bindings, list, strings);
  }

  String _performList() {
    final writeContext = _CurlWriteContext();
    final dataPtr = calloc<Uint8>(1).cast<Void>();
    _writeContexts[dataPtr.address] = writeContext;
    Pointer<Utf8>? customPtr;

    try {
      final result = _withHandle(_buildUrlForDirectory(_currentDirectory), (
        handle,
      ) {
        _bindings.setoptPointer(handle, _CurlOption.writeData, dataPtr);
        _bindings.setoptPointer(
          handle,
          _CurlOption.writeFunction,
          _writeCallbackPtr.cast<Void>(),
        );
        if (_listCommand == ListCommand.nlst) {
          _bindings.setoptLong(handle, _CurlOption.dirListOnly, 1);
        }
        if (_listCommand == ListCommand.mlsd) {
          customPtr = 'MLSD'.toNativeUtf8();
          _bindings.setoptPointer(
            handle,
            _CurlOption.customRequest,
            customPtr!.cast<Void>(),
          );
        }
        return _bindings.easyPerform(handle);
      });
      if (result != _CurlCode.ok) {
        throw FTPConnectException(
          'Curl list failed',
          _bindings.errorString(result),
        );
      }
      return utf8.decode(writeContext.bytes, allowMalformed: true);
    } finally {
      if (customPtr != null) {
        calloc.free(customPtr!);
      }
      _writeContexts.remove(dataPtr.address);
      calloc.free(dataPtr);
    }
  }
}

DynamicLibrary _openLibrary(String? libraryPath) {
  if (libraryPath != null) {
    return DynamicLibrary.open(libraryPath);
  }
  try {
    return DynamicLibrary.open('package:ftpconnect/libcurl.dart');
  } catch (_) {
    // Fall back to platform paths.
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
          'curl_global_init',
        )
      : _lib.lookupFunction<_CurlGlobalInitNative, _CurlGlobalInitDart>(
          'curl_global_init',
        );
  late final Pointer<Void> Function() _curlEasyInit = _lib
      .lookupFunction<_CurlEasyInitNative, _CurlEasyInitDart>('curl_easy_init');
  late final void Function(Pointer<Void>) _curlEasyCleanup = _lib
      .lookupFunction<_CurlEasyCleanupNative, _CurlEasyCleanupDart>(
        'curl_easy_cleanup',
      );
  late final int Function(Pointer<Void>) _curlEasyPerform = _lib
      .lookupFunction<_CurlEasyPerformNative, _CurlEasyPerformDart>(
        'curl_easy_perform',
      );
  late final Pointer<Utf8> Function(int) _curlEasyStrError = _lib
      .lookupFunction<_CurlEasyStrErrorNative, _CurlEasyStrErrorDart>(
        'curl_easy_strerror',
      );

  late final int Function(Pointer<Void>, int, Pointer<Void>)
  _curlEasySetoptPtr = _lib
      .lookupFunction<_CurlEasySetoptPtrNative, _CurlEasySetoptPtrDart>(
        'curl_easy_setopt',
      );

  late final int Function(Pointer<Void>, int, int) _curlEasySetoptLong =
      Platform.isWindows
      ? _lib.lookupFunction<
          _CurlEasySetoptLongWinNative,
          _CurlEasySetoptLongDart
        >('curl_easy_setopt')
      : _lib.lookupFunction<_CurlEasySetoptLongNative, _CurlEasySetoptLongDart>(
          'curl_easy_setopt',
        );

  late final int Function(Pointer<Void>, int, int) _curlEasySetoptOffT = _lib
      .lookupFunction<_CurlEasySetoptOffTNative, _CurlEasySetoptOffTDart>(
        'curl_easy_setopt',
      );

  late final Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>)
  _curlSlistAppend = _lib
      .lookupFunction<_CurlSlistAppendNative, _CurlSlistAppendDart>(
        'curl_slist_append',
      );
  late final void Function(Pointer<Void>) _curlSlistFreeAll = _lib
      .lookupFunction<_CurlSlistFreeAllNative, _CurlSlistFreeAllDart>(
        'curl_slist_free_all',
      );

  late final int Function(Pointer<Void>, int, Pointer<Int64>)
  _curlEasyGetinfoOffT = _lib
      .lookupFunction<_CurlEasyGetinfoOffTNative, _CurlEasyGetinfoOffTDart>(
        'curl_easy_getinfo',
      );

  late final int Function(Pointer<Void>, int, Pointer<Int32>)
  _curlEasyGetinfoLongWin = Platform.isWindows
      ? _lib.lookupFunction<
          _CurlEasyGetinfoLongWinNative,
          _CurlEasyGetinfoLongWinDart
        >('curl_easy_getinfo')
      : (Pointer<Void> _, int _, Pointer<Int32> _) => _CurlCode.ok;
  late final int Function(Pointer<Void>, int, Pointer<Int64>)
  _curlEasyGetinfoLong = Platform.isWindows
      ? (Pointer<Void> _, int _, Pointer<Int64> _) => _CurlCode.ok
      : _lib.lookupFunction<
          _CurlEasyGetinfoLongNative,
          _CurlEasyGetinfoLongDart
        >('curl_easy_getinfo');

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
  int setoptOffT(Pointer<Void> handle, int option, int value) =>
      _curlEasySetoptOffT(handle, option, value);

  Pointer<Void> slistAppend(Pointer<Void> list, Pointer<Utf8> value) =>
      _curlSlistAppend(list, value);
  void slistFreeAll(Pointer<Void> list) => _curlSlistFreeAll(list);

  int getinfoOffT(Pointer<Void> handle, int info) {
    final value = calloc<Int64>();
    try {
      final result = _curlEasyGetinfoOffT(handle, info, value);
      if (result != _CurlCode.ok) {
        return -1;
      }
      return value.value < 0 ? -1 : value.value;
    } finally {
      calloc.free(value);
    }
  }

  int getinfoLong(Pointer<Void> handle, int info) {
    if (Platform.isWindows) {
      final value = calloc<Int32>();
      try {
        final result = _curlEasyGetinfoLongWin(handle, info, value);
        if (result != _CurlCode.ok) {
          return 0;
        }
        return value.value;
      } finally {
        calloc.free(value);
      }
    }
    final value = calloc<Int64>();
    try {
      final result = _curlEasyGetinfoLong(handle, info, value);
      if (result != _CurlCode.ok) {
        return 0;
      }
      return value.value;
    } finally {
      calloc.free(value);
    }
  }

  String errorString(int code) => _curlEasyStrError(code).toDartString();
}

class _CurlWriteContext {
  final BytesBuilder _builder = BytesBuilder();
  List<int> get bytes => _builder.takeBytes();
}

class _CurlFileWriteContext {
  _CurlFileWriteContext(this.file, this.totalSize, this.onProgress);

  final RandomAccessFile file;
  final int totalSize;
  final FileProgress? onProgress;
  int received = 0;
}

class _CurlFileReadContext {
  _CurlFileReadContext(this.file, this.totalSize, this.onProgress);

  final RandomAccessFile file;
  final int totalSize;
  final FileProgress? onProgress;
  int sent = 0;
}

class _CurlQuoteList {
  _CurlQuoteList(this._bindings, this._list, this._strings);

  final _CurlBindings _bindings;
  final Pointer<Void> _list;
  final List<Pointer<Utf8>> _strings;

  Pointer<Void> get list => _list;

  void dispose() {
    if (_list != nullptr) {
      _bindings.slistFreeAll(_list);
    }
    for (final ptr in _strings) {
      calloc.free(ptr);
    }
  }
}

final Map<int, _CurlWriteContext> _writeContexts = {};
final Map<int, _CurlFileWriteContext> _downloadContexts = {};
final Map<int, _CurlFileReadContext> _uploadContexts = {};

final Pointer<NativeFunction<_CurlWriteCallbackNative>> _writeCallbackPtr =
    Pointer.fromFunction<_CurlWriteCallbackNative>(_curlWriteCallback, 0);
final Pointer<NativeFunction<_CurlWriteCallbackNative>> _fileWriteCallbackPtr =
    Pointer.fromFunction<_CurlWriteCallbackNative>(_curlFileWriteCallback, 0);
final Pointer<NativeFunction<_CurlReadCallbackNative>> _readCallbackPtr =
    Pointer.fromFunction<_CurlReadCallbackNative>(_curlReadCallback, 0);

int _curlWriteCallback(
  Pointer<Uint8> ptr,
  int size,
  int nmemb,
  Pointer<Void> userdata,
) {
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

int _curlFileWriteCallback(
  Pointer<Uint8> ptr,
  int size,
  int nmemb,
  Pointer<Void> userdata,
) {
  final context = _downloadContexts[userdata.address];
  if (context == null) {
    return 0;
  }
  final total = size * nmemb;
  if (total <= 0) {
    return 0;
  }
  try {
    final bytes = ptr.asTypedList(total);
    context.file.writeFromSync(bytes);
    context.received += total;
    _reportProgress(context.onProgress, context.received, context.totalSize);
    return total;
  } catch (_) {
    return 0;
  }
}

int _curlReadCallback(
  Pointer<Uint8> ptr,
  int size,
  int nmemb,
  Pointer<Void> userdata,
) {
  final context = _uploadContexts[userdata.address];
  if (context == null) {
    return 0;
  }
  final maxBytes = size * nmemb;
  if (maxBytes <= 0) {
    return 0;
  }
  try {
    final chunk = context.file.readSync(maxBytes);
    if (chunk.isEmpty) {
      return 0;
    }
    ptr.asTypedList(chunk.length).setAll(0, chunk);
    context.sent += chunk.length;
    _reportProgress(context.onProgress, context.sent, context.totalSize);
    return chunk.length;
  } catch (_) {
    return 0;
  }
}

void _reportProgress(FileProgress? onProgress, int transferred, int total) {
  if (onProgress == null) {
    return;
  }
  if (total <= 0) {
    onProgress(100, transferred, total);
    return;
  }
  var percent = ((transferred / total) * 100).toStringAsFixed(2);
  var value = double.tryParse(percent) ?? 100;
  if (value.isNaN || value.isInfinite) {
    value = 100;
  }
  onProgress(value, transferred, total);
}

class _CurlOption {
  static const int url = 10002;
  static const int writeFunction = 20011;
  static const int writeData = 10001;
  static const int readFunction = 20012;
  static const int readData = 10009;
  static const int customRequest = 10036;
  static const int dirListOnly = 48;
  static const int quote = 10028;
  static const int noProgress = 43;
  static const int noBody = 44;
  static const int upload = 46;
  static const int inFileSizeLarge = 30115;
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

class _CurlInfo {
  static const int responseCode = 2097154;
  static const int contentLengthDownloadT = 6291471;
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

typedef _CurlWriteCallbackNative =
    IntPtr Function(Pointer<Uint8>, IntPtr, IntPtr, Pointer<Void>);
typedef _CurlReadCallbackNative =
    IntPtr Function(Pointer<Uint8>, IntPtr, IntPtr, Pointer<Void>);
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
typedef _CurlEasySetoptPtrNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(Pointer<Void>,)>);
typedef _CurlEasySetoptPtrDart =
    int Function(Pointer<Void>, int, Pointer<Void>);
typedef _CurlEasySetoptLongNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(IntPtr,)>);
typedef _CurlEasySetoptLongWinNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(Int32,)>);
typedef _CurlEasySetoptLongDart = int Function(Pointer<Void>, int, int);
typedef _CurlEasySetoptOffTNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(Int64,)>);
typedef _CurlEasySetoptOffTDart = int Function(Pointer<Void>, int, int);
typedef _CurlSlistAppendNative =
    Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>);
typedef _CurlSlistAppendDart =
    Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>);
typedef _CurlSlistFreeAllNative = Void Function(Pointer<Void>);
typedef _CurlSlistFreeAllDart = void Function(Pointer<Void>);
typedef _CurlEasyGetinfoOffTNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(Pointer<Int64>,)>);
typedef _CurlEasyGetinfoOffTDart =
    int Function(Pointer<Void>, int, Pointer<Int64>);
typedef _CurlEasyGetinfoLongNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(Pointer<Int64>,)>);
typedef _CurlEasyGetinfoLongDart =
    int Function(Pointer<Void>, int, Pointer<Int64>);
typedef _CurlEasyGetinfoLongWinNative =
    Int32 Function(Pointer<Void>, Int32, VarArgs<(Pointer<Int32>,)>);
typedef _CurlEasyGetinfoLongWinDart =
    int Function(Pointer<Void>, int, Pointer<Int32>);
