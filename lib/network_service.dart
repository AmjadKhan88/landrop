import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

enum TransferDirection { send, receive }

enum TransferStatus {
  idle,
  connecting,
  waitingAcceptance,
  transferring,
  completed,
  failed,
  cancelled,
}

class TransferProgress {
  final TransferDirection direction;
  final TransferStatus status;
  final String fileName;
  final String peerLabel;
  final int bytesTransferred;
  final int totalBytes;
  final double speedMBps;
  final Duration estimatedRemaining;
  final String? savedPath;
  final String? errorMessage;

  const TransferProgress({
    required this.direction,
    required this.status,
    required this.fileName,
    required this.peerLabel,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.speedMBps,
    required this.estimatedRemaining,
    this.savedPath,
    this.errorMessage,
  });

  factory TransferProgress.idle() {
    return const TransferProgress(
      direction: TransferDirection.receive,
      status: TransferStatus.idle,
      fileName: '',
      peerLabel: '',
      bytesTransferred: 0,
      totalBytes: 0,
      speedMBps: 0,
      estimatedRemaining: Duration.zero,
    );
  }

  bool get isActive =>
      status == TransferStatus.connecting ||
      status == TransferStatus.waitingAcceptance ||
      status == TransferStatus.transferring;

  double get progress {
    if (totalBytes <= 0) {
      return 0;
    }
    return (bytesTransferred / totalBytes).clamp(0.0, 1.0);
  }

  TransferProgress copyWith({
    TransferDirection? direction,
    TransferStatus? status,
    String? fileName,
    String? peerLabel,
    int? bytesTransferred,
    int? totalBytes,
    double? speedMBps,
    Duration? estimatedRemaining,
    String? savedPath,
    String? errorMessage,
  }) {
    return TransferProgress(
      direction: direction ?? this.direction,
      status: status ?? this.status,
      fileName: fileName ?? this.fileName,
      peerLabel: peerLabel ?? this.peerLabel,
      bytesTransferred: bytesTransferred ?? this.bytesTransferred,
      totalBytes: totalBytes ?? this.totalBytes,
      speedMBps: speedMBps ?? this.speedMBps,
      estimatedRemaining: estimatedRemaining ?? this.estimatedRemaining,
      savedPath: savedPath ?? this.savedPath,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }
}

class TransferHistoryItem {
  final TransferDirection direction;
  final String fileName;
  final int totalBytes;
  final String peerLabel;
  final String? savedPath;
  final DateTime completedAt;
  final bool succeeded;
  final String? errorMessage;

  const TransferHistoryItem({
    required this.direction,
    required this.fileName,
    required this.totalBytes,
    required this.peerLabel,
    required this.completedAt,
    required this.succeeded,
    this.savedPath,
    this.errorMessage,
  });
}

class NetworkService extends ChangeNotifier {
  static const int transferPort = 45455;
  static const int chunkSize = 65536;
  static const List<int> magicBytes = <int>[0x4C, 0x46, 0x54, 0x31];
  static const int ackAccept = 0x01;
  static const int ackComplete = 0x02;
  static const int maxMetadataBytes = 65536;

  ServerSocket? _serverSocket;
  Socket? _activeSocket;
  bool _isReceiveMode = false;
  bool _cancelRequested = false;
  String? _downloadsDirectoryPath;
  TransferProgress _progress = TransferProgress.idle();
  final List<TransferHistoryItem> _history = <TransferHistoryItem>[];

  bool get isReceiveMode => _isReceiveMode;
  String? get downloadsDirectoryPath => _downloadsDirectoryPath;
  TransferProgress get progress => _progress;
  List<TransferHistoryItem> get history => List<TransferHistoryItem>.unmodifiable(_history);

  Future<void> initialize() async {
    _downloadsDirectoryPath = await resolveDownloadsDirectory();
    notifyListeners();
  }

  Future<void> ensureAndroidPermissions() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      await Permission.nearbyWifiDevices.request();
    } catch (_) {}

    try {
      final storageStatus = await Permission.storage.status;
      if (storageStatus.isDenied) {
        await Permission.storage.request();
      }
    } catch (_) {}

    try {
      final manageStatus = await Permission.manageExternalStorage.status;
      if (manageStatus.isDenied) {
        final publicDownloadDir = Directory('/storage/emulated/0/Download');
        final writable = await _testDirectoryWritable(publicDownloadDir);
        if (!writable) {
          await Permission.manageExternalStorage.request();
        }
      }
    } catch (_) {}
  }

  Future<String> resolveDownloadsDirectory() async {
    if (Platform.isWindows) {
      final downloadsDir = await getDownloadsDirectory();
      if (downloadsDir != null) {
        if (!await downloadsDir.exists()) {
          await downloadsDir.create(recursive: true);
        }
        return downloadsDir.path;
      }

      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        final fallback = Directory('$userProfile${Platform.pathSeparator}Downloads');
        if (!await fallback.exists()) {
          await fallback.create(recursive: true);
        }
        return fallback.path;
      }

      final docs = await getApplicationDocumentsDirectory();
      return docs.path;
    }

    if (Platform.isAndroid) {
      final publicDownload = Directory('/storage/emulated/0/Download');
      if (await publicDownload.exists() && await _testDirectoryWritable(publicDownload)) {
        return publicDownload.path;
      }

      final publicDownloadsPlural = Directory('/storage/emulated/0/Downloads');
      if (await publicDownloadsPlural.exists() &&
          await _testDirectoryWritable(publicDownloadsPlural)) {
        return publicDownloadsPlural.path;
      }

      final extDownloads = await getExternalStorageDirectories(
        type: StorageDirectory.downloads,
      );
      if (extDownloads != null && extDownloads.isNotEmpty) {
        final dir = extDownloads.first;
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        return dir.path;
      }

      final appExt = await getExternalStorageDirectory();
      if (appExt != null) {
        return appExt.path;
      }
    }

    final fallbackDownloads = await getDownloadsDirectory();
    if (fallbackDownloads != null) {
      return fallbackDownloads.path;
    }

    final appDocs = await getApplicationDocumentsDirectory();
    return appDocs.path;
  }

  Future<bool> _testDirectoryWritable(Directory dir) async {
    try {
      if (!await dir.exists()) {
        return false;
      }
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.landrop_probe_${DateTime.now().microsecondsSinceEpoch}',
      );
      await probe.writeAsBytes(const <int>[0], flush: true);
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> toggleReceiveMode({required String deviceName}) async {
    if (_isReceiveMode) {
      await stopReceiveMode();
    } else {
      await startReceiveMode(deviceName: deviceName);
    }
  }

  Future<void> startReceiveMode({required String deviceName}) async {
    if (_isReceiveMode) {
      return;
    }

    await ensureAndroidPermissions();
    _downloadsDirectoryPath = await resolveDownloadsDirectory();

    try {
      _serverSocket = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        transferPort,
        shared: true,
      );
      _isReceiveMode = true;
      notifyListeners();

      _serverSocket!.listen(
        (Socket clientSocket) {
          unawaited(_handleIncomingConnection(clientSocket));
        },
        onError: (Object error) {
          _progress = _progress.copyWith(
            status: TransferStatus.failed,
            errorMessage: 'Server socket error: $error',
          );
          _isReceiveMode = false;
          notifyListeners();
        },
        cancelOnError: false,
      );
    } catch (error) {
      _isReceiveMode = false;
      _progress = TransferProgress(
        direction: TransferDirection.receive,
        status: TransferStatus.failed,
        fileName: '',
        peerLabel: deviceName,
        bytesTransferred: 0,
        totalBytes: 0,
        speedMBps: 0,
        estimatedRemaining: Duration.zero,
        errorMessage: 'Could not start Receive Mode on port $transferPort: $error',
      );
      notifyListeners();
    }
  }

  Future<void> stopReceiveMode() async {
    _isReceiveMode = false;
    await _serverSocket?.close();
    _serverSocket = null;
    notifyListeners();
  }

  Future<void> _handleIncomingConnection(Socket clientSocket) async {
    if (_progress.isActive) {
      clientSocket.destroy();
      return;
    }

    _activeSocket = clientSocket;
    _cancelRequested = false;
    try {
      clientSocket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}

    final peerIp = clientSocket.remoteAddress.address;
    final completer = Completer<void>();

    _ReceiveStage stage = _ReceiveStage.magic;
    final BytesBuilder headerBuffer = BytesBuilder(copy: false);
    int expectedMetaLength = 0;
    int expectedFileSize = 0;
    String fileName = 'received_file';
    String senderLabel = peerIp;
    int bytesReceived = 0;
    File? destinationFile;
    IOSink? fileSink;

    DateTime transferStartedAt = DateTime.now();
    DateTime lastSpeedSampleAt = transferStartedAt;
    int bytesAtLastSample = 0;
    int bytesSinceLastFlush = 0;
    double smoothedSpeedMBps = 0;
    bool isFinishing = false;

    late StreamSubscription<Uint8List> subscription;

    Future<void> failTransfer(String message) async {
      if (isFinishing || completer.isCompleted) {
        return;
      }
      isFinishing = true;
      await subscription.cancel();
      try {
        await fileSink?.close();
      } catch (_) {}
      if (destinationFile != null && await destinationFile!.exists()) {
        try {
          await destinationFile!.delete();
        } catch (_) {}
      }
      clientSocket.destroy();
      _activeSocket = null;

      final status =
          _cancelRequested ? TransferStatus.cancelled : TransferStatus.failed;
      _progress = TransferProgress(
        direction: TransferDirection.receive,
        status: status,
        fileName: fileName,
        peerLabel: senderLabel,
        bytesTransferred: bytesReceived,
        totalBytes: expectedFileSize,
        speedMBps: 0,
        estimatedRemaining: Duration.zero,
        errorMessage: _cancelRequested ? 'Transfer cancelled.' : message,
      );
      _history.insert(
        0,
        TransferHistoryItem(
          direction: TransferDirection.receive,
          fileName: fileName,
          totalBytes: expectedFileSize,
          peerLabel: senderLabel,
          completedAt: DateTime.now(),
          succeeded: false,
          errorMessage: _progress.errorMessage,
        ),
      );
      notifyListeners();
      completer.complete();
    }

    Future<void> completeTransfer() async {
      if (isFinishing || completer.isCompleted) {
        return;
      }
      isFinishing = true;
      await subscription.cancel();
      await fileSink?.flush();
      await fileSink?.close();
      fileSink = null;

      try {
        clientSocket.add(const <int>[ackComplete]);
        await clientSocket.flush();
      } catch (_) {}
      await clientSocket.close();
      _activeSocket = null;

      final totalSeconds =
          DateTime.now().difference(transferStartedAt).inMilliseconds / 1000.0;
      final avgMBps = totalSeconds > 0
          ? (expectedFileSize / (1024 * 1024)) / totalSeconds
          : smoothedSpeedMBps;

      _progress = TransferProgress(
        direction: TransferDirection.receive,
        status: TransferStatus.completed,
        fileName: fileName,
        peerLabel: senderLabel,
        bytesTransferred: expectedFileSize,
        totalBytes: expectedFileSize,
        speedMBps: avgMBps,
        estimatedRemaining: Duration.zero,
        savedPath: destinationFile?.path,
      );
      _history.insert(
        0,
        TransferHistoryItem(
          direction: TransferDirection.receive,
          fileName: fileName,
          totalBytes: expectedFileSize,
          peerLabel: senderLabel,
          savedPath: destinationFile?.path,
          completedAt: DateTime.now(),
          succeeded: true,
        ),
      );
      notifyListeners();
      completer.complete();
    }

    void updateReceiveStats() {
      final now = DateTime.now();
      final elapsedMs = now.difference(lastSpeedSampleAt).inMilliseconds;
      if (elapsedMs < 250 && bytesReceived < expectedFileSize) {
        return;
      }

      if (elapsedMs > 0) {
        final deltaBytes = bytesReceived - bytesAtLastSample;
        final instantMBps = (deltaBytes / (1024 * 1024)) / (elapsedMs / 1000.0);
        smoothedSpeedMBps = smoothedSpeedMBps == 0
            ? instantMBps
            : (smoothedSpeedMBps * 0.65) + (instantMBps * 0.35);
        bytesAtLastSample = bytesReceived;
        lastSpeedSampleAt = now;
      }

      final remainingBytes = expectedFileSize - bytesReceived;
      final bytesPerSec = smoothedSpeedMBps * 1024 * 1024;
      final etaSeconds =
          bytesPerSec > 1024 ? (remainingBytes / bytesPerSec).ceil() : 0;

      _progress = TransferProgress(
        direction: TransferDirection.receive,
        status: TransferStatus.transferring,
        fileName: fileName,
        peerLabel: senderLabel,
        bytesTransferred: bytesReceived,
        totalBytes: expectedFileSize,
        speedMBps: smoothedSpeedMBps,
        estimatedRemaining: Duration(seconds: etaSeconds),
      );
      notifyListeners();
    }

    subscription = clientSocket.listen(
      (Uint8List data) async {
        if (isFinishing) {
          return;
        }
        if (_cancelRequested) {
          unawaited(failTransfer('Cancelled by receiver.'));
          return;
        }

        int offset = 0;

        try {
          while (offset < data.length && stage != _ReceiveStage.payload) {
            if (stage == _ReceiveStage.magic) {
              final needed = 4 - headerBuffer.length;
              final take = (data.length - offset) < needed
                  ? (data.length - offset)
                  : needed;
              headerBuffer.add(data.sublist(offset, offset + take));
              offset += take;

              if (headerBuffer.length == 4) {
                final magic = headerBuffer.takeBytes();
                if (!listEquals(magic, magicBytes)) {
                  await failTransfer('Invalid transfer header received.');
                  return;
                }
                stage = _ReceiveStage.metaLength;
              }
            } else if (stage == _ReceiveStage.metaLength) {
              final needed = 4 - headerBuffer.length;
              final take = (data.length - offset) < needed
                  ? (data.length - offset)
                  : needed;
              headerBuffer.add(data.sublist(offset, offset + take));
              offset += take;

              if (headerBuffer.length == 4) {
                final lenBytes = Uint8List.fromList(headerBuffer.takeBytes());
                expectedMetaLength =
                    ByteData.sublistView(lenBytes).getUint32(0, Endian.big);
                if (expectedMetaLength <= 0 ||
                    expectedMetaLength > maxMetadataBytes) {
                  await failTransfer('Metadata size out of bounds.');
                  return;
                }
                stage = _ReceiveStage.metaJson;
              }
            } else if (stage == _ReceiveStage.metaJson) {
              final needed = expectedMetaLength - headerBuffer.length;
              final take = (data.length - offset) < needed
                  ? (data.length - offset)
                  : needed;
              headerBuffer.add(data.sublist(offset, offset + take));
              offset += take;

              if (headerBuffer.length == expectedMetaLength) {
                final metaRaw = utf8.decode(headerBuffer.takeBytes());
                final meta = jsonDecode(metaRaw);
                if (meta is! Map<String, dynamic>) {
                  await failTransfer('Malformed file metadata.');
                  return;
                }

                final rawName = meta['fileName'];
                final rawSize = meta['fileSize'];
                final rawSender = meta['senderName'];

                if (rawName is! String || rawSize is! int || rawSize < 0) {
                  await failTransfer('Missing file name or size in metadata.');
                  return;
                }

                fileName = _sanitizeFileName(rawName);
                expectedFileSize = rawSize;
                if (rawSender is String && rawSender.trim().isNotEmpty) {
                  senderLabel = '${rawSender.trim()} ($peerIp)';
                }

                subscription.pause();
                final dirPath = await resolveDownloadsDirectory();
                _downloadsDirectoryPath = dirPath;
                destinationFile = await _createUniqueFile(dirPath, fileName);
                fileSink = destinationFile!.openWrite(mode: FileMode.writeOnly);

                transferStartedAt = DateTime.now();
                lastSpeedSampleAt = transferStartedAt;

                _progress = TransferProgress(
                  direction: TransferDirection.receive,
                  status: TransferStatus.transferring,
                  fileName: fileName,
                  peerLabel: senderLabel,
                  bytesTransferred: 0,
                  totalBytes: expectedFileSize,
                  speedMBps: 0,
                  estimatedRemaining: Duration.zero,
                );
                notifyListeners();

                clientSocket.add(const <int>[ackAccept]);
                await clientSocket.flush();

                stage = _ReceiveStage.payload;

                if (expectedFileSize == 0) {
                  await completeTransfer();
                  return;
                }

                subscription.resume();
              }
            }
          }

          if (stage == _ReceiveStage.payload && offset < data.length) {
            final remaining = expectedFileSize - bytesReceived;
            final available = data.length - offset;
            final toWrite = available > remaining ? remaining : available;

            if (toWrite > 0) {
              fileSink!.add(Uint8List.sublistView(data, offset, offset + toWrite));
              bytesReceived += toWrite;
              bytesSinceLastFlush += toWrite;
              updateReceiveStats();

              if (bytesSinceLastFlush >= 2 * 1024 * 1024 &&
                  bytesReceived < expectedFileSize) {
                bytesSinceLastFlush = 0;
                subscription.pause();
                await fileSink!.flush();
                if (!isFinishing) {
                  subscription.resume();
                }
              }
            }

            if (bytesReceived >= expectedFileSize) {
              await completeTransfer();
            }
          }
        } catch (error) {
          await failTransfer('Receive failed: $error');
        }
      },
      onError: (Object error) {
        unawaited(failTransfer('Socket error while receiving: $error'));
      },
      onDone: () {
        if (!completer.isCompleted && bytesReceived < expectedFileSize) {
          unawaited(failTransfer('Connection closed before file completed.'));
        }
      },
      cancelOnError: true,
    );

    await completer.future;
  }

  Future<void> sendFile({
    required File file,
    required String targetIp,
    required String senderName,
    String? targetName,
    int port = transferPort,
  }) async {
    if (_progress.isActive) {
      return;
    }

    _cancelRequested = false;
    final fileName = _extractBaseName(file.path);
    final peerLabel =
        targetName != null && targetName.isNotEmpty ? '$targetName ($targetIp)' : targetIp;

    if (!await file.exists()) {
      _progress = TransferProgress(
        direction: TransferDirection.send,
        status: TransferStatus.failed,
        fileName: fileName,
        peerLabel: peerLabel,
        bytesTransferred: 0,
        totalBytes: 0,
        speedMBps: 0,
        estimatedRemaining: Duration.zero,
        errorMessage: 'Selected file no longer exists.',
      );
      notifyListeners();
      return;
    }

    final fileSize = await file.length();
    _progress = TransferProgress(
      direction: TransferDirection.send,
      status: TransferStatus.connecting,
      fileName: fileName,
      peerLabel: peerLabel,
      bytesTransferred: 0,
      totalBytes: fileSize,
      speedMBps: 0,
      estimatedRemaining: Duration.zero,
    );
    notifyListeners();

    Socket? socket;
    RandomAccessFile? raf;
    StreamSubscription<Uint8List>? ackSubscription;

    try {
      socket = await Socket.connect(
        targetIp,
        port,
        timeout: const Duration(seconds: 8),
      );
      _activeSocket = socket;
      try {
        socket.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}

      final ackQueue = StreamController<int>();
      ackSubscription = socket.listen(
        (Uint8List bytes) {
          for (final b in bytes) {
            if (!ackQueue.isClosed) {
              ackQueue.add(b);
            }
          }
        },
        onError: (Object err) {
          if (!ackQueue.isClosed) {
            ackQueue.addError(err);
          }
        },
        onDone: () {
          if (!ackQueue.isClosed) {
            unawaited(ackQueue.close());
          }
        },
      );

      final ackIterator = StreamIterator<int>(ackQueue.stream);

      final metaBytes = utf8.encode(jsonEncode(<String, dynamic>{
        'fileName': fileName,
        'fileSize': fileSize,
        'senderName': senderName,
      }));
      final lenPrefix = ByteData(4)..setUint32(0, metaBytes.length, Endian.big);

      final headerBuilder = BytesBuilder(copy: false)
        ..add(magicBytes)
        ..add(lenPrefix.buffer.asUint8List())
        ..add(metaBytes);

      _progress = _progress.copyWith(status: TransferStatus.waitingAcceptance);
      notifyListeners();

      socket.add(headerBuilder.takeBytes());
      await socket.flush();

      final hasAccept = await ackIterator.moveNext().timeout(
            const Duration(seconds: 12),
            onTimeout: () => false,
          );
      if (!hasAccept || ackIterator.current != ackAccept) {
        throw const SocketException(
          'Receiver did not accept connection. Make sure Receive Mode is active on the target device.',
        );
      }

      raf = await file.open(mode: FileMode.read);
      final startedAt = DateTime.now();
      DateTime lastSampleAt = startedAt;
      int bytesSent = 0;
      int bytesAtLastSample = 0;
      double smoothedSpeedMBps = 0;

      _progress = _progress.copyWith(status: TransferStatus.transferring);
      notifyListeners();

      Stream<Uint8List> chunkedFileStream() async* {
        while (bytesSent < fileSize) {
          if (_cancelRequested) {
            throw const SocketException('Transfer cancelled by sender.');
          }
          final chunk = await raf!.read(chunkSize);
          if (chunk.isEmpty) {
            break;
          }
          bytesSent += chunk.length;
          yield chunk;

          final now = DateTime.now();
          final elapsedMs = now.difference(lastSampleAt).inMilliseconds;
          if (elapsedMs >= 250 || bytesSent == fileSize) {
            if (elapsedMs > 0) {
              final deltaBytes = bytesSent - bytesAtLastSample;
              final instantMBps =
                  (deltaBytes / (1024 * 1024)) / (elapsedMs / 1000.0);
              smoothedSpeedMBps = smoothedSpeedMBps == 0
                  ? instantMBps
                  : (smoothedSpeedMBps * 0.65) + (instantMBps * 0.35);
              bytesAtLastSample = bytesSent;
              lastSampleAt = now;
            }

            final remainingBytes = fileSize - bytesSent;
            final bytesPerSec = smoothedSpeedMBps * 1024 * 1024;
            final etaSeconds = bytesPerSec > 1024
                ? (remainingBytes / bytesPerSec).ceil()
                : 0;

            _progress = TransferProgress(
              direction: TransferDirection.send,
              status: TransferStatus.transferring,
              fileName: fileName,
              peerLabel: peerLabel,
              bytesTransferred: bytesSent,
              totalBytes: fileSize,
              speedMBps: smoothedSpeedMBps,
              estimatedRemaining: Duration(seconds: etaSeconds),
            );
            notifyListeners();
          }
        }
      }

      await socket.addStream(chunkedFileStream());
      await socket.flush();

      final hasComplete = await ackIterator.moveNext().timeout(
            const Duration(seconds: 20),
            onTimeout: () => false,
          );
      if (!hasComplete || ackIterator.current != ackComplete) {
        throw const SocketException('Receiver failed to confirm disk write completion.');
      }

      await ackIterator.cancel();

      final totalSeconds =
          DateTime.now().difference(startedAt).inMilliseconds / 1000.0;
      final avgMBps = totalSeconds > 0
          ? (fileSize / (1024 * 1024)) / totalSeconds
          : smoothedSpeedMBps;

      _progress = TransferProgress(
        direction: TransferDirection.send,
        status: TransferStatus.completed,
        fileName: fileName,
        peerLabel: peerLabel,
        bytesTransferred: fileSize,
        totalBytes: fileSize,
        speedMBps: avgMBps,
        estimatedRemaining: Duration.zero,
      );
      _history.insert(
        0,
        TransferHistoryItem(
          direction: TransferDirection.send,
          fileName: fileName,
          totalBytes: fileSize,
          peerLabel: peerLabel,
          completedAt: DateTime.now(),
          succeeded: true,
        ),
      );
      notifyListeners();
    } catch (error) {
      final status =
          _cancelRequested ? TransferStatus.cancelled : TransferStatus.failed;
      final message = _cancelRequested ? 'Transfer cancelled.' : error.toString();

      _progress = TransferProgress(
        direction: TransferDirection.send,
        status: status,
        fileName: fileName,
        peerLabel: peerLabel,
        bytesTransferred: _progress.bytesTransferred,
        totalBytes: fileSize,
        speedMBps: 0,
        estimatedRemaining: Duration.zero,
        errorMessage: message,
      );
      _history.insert(
        0,
        TransferHistoryItem(
          direction: TransferDirection.send,
          fileName: fileName,
          totalBytes: fileSize,
          peerLabel: peerLabel,
          completedAt: DateTime.now(),
          succeeded: false,
          errorMessage: message,
        ),
      );
      notifyListeners();
    } finally {
      await ackSubscription?.cancel();
      await raf?.close();
      try {
        await socket?.close();
      } catch (_) {
        socket?.destroy();
      }
      _activeSocket = null;
    }
  }

  void cancelTransfer() {
    _cancelRequested = true;
    _activeSocket?.destroy();
    _activeSocket = null;
  }

  void resetProgress() {
    if (_progress.isActive) {
      return;
    }
    _progress = TransferProgress.idle();
    notifyListeners();
  }

  static String _extractBaseName(String fullPath) {
    final normalized = fullPath.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    final name = idx >= 0 ? normalized.substring(idx + 1) : normalized;
    return _sanitizeFileName(name);
  }

  static String _sanitizeFileName(String raw) {
    final normalized = raw.replaceAll('\\', '/');
    final base = normalized.split('/').last.trim();
    final cleaned = base.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'received_file';
    }
    return cleaned;
  }

  static Future<File> _createUniqueFile(String dirPath, String fileName) async {
    final dotIndex = fileName.lastIndexOf('.');
    final hasExt = dotIndex > 0 && dotIndex < fileName.length - 1;
    final stem = hasExt ? fileName.substring(0, dotIndex) : fileName;
    final ext = hasExt ? fileName.substring(dotIndex) : '';

    var candidate = File('$dirPath${Platform.pathSeparator}$fileName');
    var counter = 1;
    while (await candidate.exists()) {
      candidate = File('$dirPath${Platform.pathSeparator}$stem ($counter)$ext');
      counter++;
    }
    return candidate;
  }

  @override
  void dispose() {
    _serverSocket?.close();
    _activeSocket?.destroy();
    super.dispose();
  }
}

enum _ReceiveStage { magic, metaLength, metaJson, payload }
