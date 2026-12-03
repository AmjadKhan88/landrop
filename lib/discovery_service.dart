import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class DiscoveredPeer {
  final String id;
  final String name;
  final String ip;
  final int port;
  final String platform;
  final DateTime lastSeen;

  const DiscoveredPeer({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.platform,
    required this.lastSeen,
  });

  DiscoveredPeer copyWith({
    String? name,
    String? ip,
    int? port,
    String? platform,
    DateTime? lastSeen,
  }) {
    return DiscoveredPeer(
      id: id,
      name: name ?? this.name,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      platform: platform ?? this.platform,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}

class DiscoveryService extends ChangeNotifier {
  static const int discoveryPort = 45454;
  static const int defaultTransferPort = 45455;
  static const Duration broadcastInterval = Duration(seconds: 2);
  static const Duration peerTimeout = Duration(seconds: 7);

  final String _deviceId = _generateDeviceId();
  final Map<String, DiscoveredPeer> _peersById = <String, DiscoveredPeer>{};

  RawDatagramSocket? _socket;
  Timer? _broadcastTimer;
  Timer? _cleanupTimer;
  bool _isRunning = false;

  String _deviceName = _defaultDeviceName();
  String _localIp = 'Checking...';
  List<String> _allLocalIps = <String>[];
  String? _lastError;

  String get deviceId => _deviceId;
  String get deviceName => _deviceName;
  String get localIp => _localIp;
  List<String> get allLocalIps => List<String>.unmodifiable(_allLocalIps);
  bool get isRunning => _isRunning;
  String? get lastError => _lastError;

  List<DiscoveredPeer> get peers {
    final list = _peersById.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List<DiscoveredPeer>.unmodifiable(list);
  }

  static String _generateDeviceId() {
    final random = Random();
    final timestamp = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    final suffix = random.nextInt(0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return '$timestamp-$suffix';
  }

  static String _defaultDeviceName() {
    final host = Platform.localHostname.trim();
    if (host.isNotEmpty && host.toLowerCase() != 'localhost') {
      return host;
    }
    if (Platform.isWindows) {
      return 'Windows PC';
    }
    if (Platform.isAndroid) {
      return 'Android Device';
    }
    return 'LanDrop Device';
  }

  Future<void> initialize() async {
    await _loadSavedDeviceName();
    await refreshLocalIp();
    await start();
  }

  Future<void> _loadSavedDeviceName() async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      final configFile = File('${supportDir.path}${Platform.pathSeparator}device_config.json');
      if (await configFile.exists()) {
        final content = await configFile.readAsString();
        final decoded = jsonDecode(content);
        if (decoded is Map<String, dynamic>) {
          final savedName = decoded['deviceName'];
          if (savedName is String && savedName.trim().isNotEmpty) {
            _deviceName = savedName.trim();
            notifyListeners();
          }
        }
      }
    } catch (_) {
      // Keep default hostname when config file cannot be read.
    }
  }

  Future<void> updateDeviceName(String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _deviceName = trimmed;
    notifyListeners();

    try {
      final supportDir = await getApplicationSupportDirectory();
      if (!await supportDir.exists()) {
        await supportDir.create(recursive: true);
      }
      final configFile = File('${supportDir.path}${Platform.pathSeparator}device_config.json');
      await configFile.writeAsString(jsonEncode(<String, dynamic>{
        'deviceName': _deviceName,
      }));
    } catch (_) {
      // Non-fatal persistence error; runtime name remains updated.
    }

    await sendBeaconBurst();
  }

  Future<void> start() async {
    if (_isRunning) {
      return;
    }

    try {
      _socket = await _bindUdpSocket();
      _socket!.broadcastEnabled = true;
      _isRunning = true;
      _lastError = null;

      _socket!.listen(
        (RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            _drainIncomingDatagrams();
          }
        },
        onError: (Object error) {
          _lastError = 'Discovery socket error: $error';
          notifyListeners();
        },
        cancelOnError: false,
      );

      _broadcastTimer = Timer.periodic(broadcastInterval, (_) {
        unawaited(sendBeaconBurst());
      });

      _cleanupTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        _pruneExpiredPeers();
      });

      await sendBeaconBurst();
      notifyListeners();
    } catch (error) {
      _lastError = 'Unable to bind UDP port $discoveryPort: $error';
      _isRunning = false;
      notifyListeners();
    }
  }

  Future<RawDatagramSocket> _bindUdpSocket() async {
    if (Platform.isWindows) {
      return RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: false,
      );
    }

    try {
      return await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: true,
      );
    } on SocketException {
      return RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: false,
      );
    }
  }

  void _drainIncomingDatagrams() {
    final socket = _socket;
    if (socket == null) {
      return;
    }

    while (true) {
      final datagram = socket.receive();
      if (datagram == null) {
        break;
      }

      try {
        final rawText = utf8.decode(datagram.data, allowMalformed: false);
        final decoded = jsonDecode(rawText);
        if (decoded is! Map<String, dynamic>) {
          continue;
        }
        if (decoded['type'] != 'landrop_beacon') {
          continue;
        }

        final peerId = decoded['id'];
        final peerName = decoded['name'];
        final peerPort = decoded['port'];
        final peerPlatform = decoded['platform'];

        if (peerId is! String || peerId == _deviceId || peerId.isEmpty) {
          continue;
        }
        if (peerName is! String || peerName.trim().isEmpty) {
          continue;
        }

        final resolvedPort = peerPort is int && peerPort > 0 && peerPort <= 65535
            ? peerPort
            : defaultTransferPort;
        final resolvedPlatform = peerPlatform is String && peerPlatform.isNotEmpty
            ? peerPlatform
            : 'device';
        final sourceIp = datagram.address.address;

        final existing = _peersById[peerId];
        final now = DateTime.now();
        final updated = DiscoveredPeer(
          id: peerId,
          name: peerName.trim(),
          ip: sourceIp,
          port: resolvedPort,
          platform: resolvedPlatform,
          lastSeen: now,
        );

        _peersById[peerId] = updated;
        if (existing == null ||
            existing.name != updated.name ||
            existing.ip != updated.ip ||
            existing.port != updated.port) {
          notifyListeners();
        }
      } catch (_) {
        // Ignore malformed UDP packets from unrelated LAN services.
      }
    }
  }

  void _pruneExpiredPeers() {
    final now = DateTime.now();
    final staleIds = <String>[];
    for (final entry in _peersById.entries) {
      if (now.difference(entry.value.lastSeen) > peerTimeout) {
        staleIds.add(entry.key);
      }
    }
    if (staleIds.isNotEmpty) {
      for (final id in staleIds) {
        _peersById.remove(id);
      }
      notifyListeners();
    }
  }

  Future<void> refreshNow() async {
    await refreshLocalIp();
    await sendBeaconBurst();
  }

  Future<void> refreshLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );

      final scored = <_ScoredAddress>[];
      final ips = <String>[];

      for (final iface in interfaces) {
        final ifaceLower = iface.name.toLowerCase();
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (_isLoopbackOrLinkLocal(ip)) {
            continue;
          }
          ips.add(ip);
          scored.add(_ScoredAddress(
            ip: ip,
            score: _scoreInterface(ifaceLower, ip),
          ));
        }
      }

      scored.sort((a, b) => b.score.compareTo(a.score));
      final nextIp = scored.isNotEmpty ? scored.first.ip : 'Not connected';

      if (nextIp != _localIp || !listEquals(ips, _allLocalIps)) {
        _localIp = nextIp;
        _allLocalIps = ips;
        notifyListeners();
      }
    } catch (_) {
      _localIp = 'Unavailable';
      _allLocalIps = <String>[];
      notifyListeners();
    }
  }

  Future<void> sendBeaconBurst() async {
    await refreshLocalIp();
    final socket = _socket;
    if (socket == null) {
      return;
    }

    final payloadMap = <String, dynamic>{
      'type': 'landrop_beacon',
      'id': _deviceId,
      'name': _deviceName,
      'port': defaultTransferPort,
      'platform': Platform.isWindows
          ? 'windows'
          : (Platform.isAndroid ? 'android' : Platform.operatingSystem),
    };
    final bytes = utf8.encode(jsonEncode(payloadMap));

    final targets = <String>{'255.255.255.255'};
    for (final ip in _allLocalIps) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        targets.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
      }
    }

    for (final target in targets) {
      try {
        socket.send(bytes, InternetAddress(target), discoveryPort);
      } catch (_) {
        // Ignore interfaces that reject broadcast packets when offline.
      }
    }
  }

  static bool _isLoopbackOrLinkLocal(String ip) {
    return ip.startsWith('127.') || ip.startsWith('169.254.');
  }

  static int _scoreInterface(String ifaceName, String ip) {
    int score = 0;

    if (ip.startsWith('192.168.43.') || ip.startsWith('192.168.')) {
      score += 50;
    } else if (ip.startsWith('172.20.') || ip.startsWith('10.')) {
      score += 30;
    } else {
      score += 10;
    }

    if (ifaceName.contains('ap') ||
        ifaceName.contains('swlan') ||
        ifaceName.contains('wlan') ||
        ifaceName.contains('wi-fi') ||
        ifaceName.contains('wifi')) {
      score += 40;
    } else if (ifaceName.startsWith('en') || ifaceName.contains('ethernet')) {
      score += 25;
    }

    if (ifaceName.contains('rmnet') ||
        ifaceName.contains('ccmni') ||
        ifaceName.contains('pdp') ||
        ifaceName.contains('tun') ||
        ifaceName.contains('tap') ||
        ifaceName.contains('docker') ||
        ifaceName.contains('vbox') ||
        ifaceName.contains('vmware') ||
        ifaceName.contains('vethernet') ||
        ifaceName.contains('wsl')) {
      score -= 80;
    }

    return score;
  }

  Future<void> stop() async {
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _socket?.close();
    _socket = null;
    _isRunning = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _broadcastTimer?.cancel();
    _cleanupTimer?.cancel();
    _socket?.close();
    super.dispose();
  }
}

class _ScoredAddress {
  final String ip;
  final int score;

  const _ScoredAddress({required this.ip, required this.score});
}
