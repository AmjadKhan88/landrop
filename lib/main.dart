import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'discovery_service.dart';
import 'network_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LanDropApp());
}

class LanDropApp extends StatefulWidget {
  const LanDropApp({super.key});

  @override
  State<LanDropApp> createState() => _LanDropAppState();
}

class _LanDropAppState extends State<LanDropApp> {
  ThemeMode _themeMode = ThemeMode.system;

  void _toggleTheme() {
    setState(() {
      if (_themeMode == ThemeMode.dark) {
        _themeMode = ThemeMode.light;
      } else {
        _themeMode = ThemeMode.dark;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LanDrop',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F62FE),
          brightness: Brightness.light,
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF4589FF),
          brightness: Brightness.dark,
        ),
      ),
      home: HomeScreen(
        themeMode: _themeMode,
        onToggleTheme: _toggleTheme,
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;

  const HomeScreen({
    super.key,
    required this.themeMode,
    required this.onToggleTheme,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final DiscoveryService _discoveryService;
  late final NetworkService _networkService;

  @override
  void initState() {
    super.initState();
    _discoveryService = DiscoveryService();
    _networkService = NetworkService();
    unawaited(_discoveryService.initialize());
    unawaited(_networkService.initialize());
  }

  @override
  void dispose() {
    _discoveryService.dispose();
    _networkService.dispose();
    super.dispose();
  }

  Future<void> _editDeviceName() async {
    final controller = TextEditingController(text: _discoveryService.deviceName);
    final updated = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('Device Name'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 32,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'Visible name on local network',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(controller.text),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.dispose();
    });

    if (updated != null && updated.trim().isNotEmpty) {
      await _discoveryService.updateDeviceName(updated);
    }
  }

  Future<void> _startSendFlow() async {
    if (_networkService.progress.isActive) {
      return;
    }

    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      allowMultiple: false,
      withData: false,
    );

    if (result == null || result.files.isEmpty) {
      return;
    }

    final pickedPath = result.files.single.path;
    if (pickedPath == null || pickedPath.isEmpty) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not read selected file path.')),
      );
      return;
    }

    final file = File(pickedPath);
    if (!mounted) {
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return _TargetDeviceSheet(
          file: file,
          discoveryService: _discoveryService,
          onSendToTarget: (String ip, String? name, int port) {
            Navigator.of(sheetContext).pop();
            unawaited(_networkService.sendFile(
              file: file,
              targetIp: ip,
              port: port,
              senderName: _discoveryService.deviceName,
              targetName: name,
            ));
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_discoveryService, _networkService]),
      builder: (BuildContext context, _) {
        final progress = _networkService.progress;
        final isReceiveMode = _networkService.isReceiveMode;
        final peers = _discoveryService.peers;
        final history = _networkService.history;

        return Scaffold(
          appBar: AppBar(
            title: const Text('LanDrop'),
            actions: <Widget>[
              IconButton(
                tooltip: 'Refresh network',
                icon: const Icon(Icons.refresh),
                onPressed: () => unawaited(_discoveryService.refreshNow()),
              ),
              IconButton(
                tooltip: isDark ? 'Switch to light theme' : 'Switch to dark theme',
                icon: Icon(isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
                onPressed: widget.onToggleTheme,
              ),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: <Widget>[
                  _DeviceIdentityCard(
                    deviceName: _discoveryService.deviceName,
                    localIp: _discoveryService.localIp,
                    allLocalIps: _discoveryService.allLocalIps,
                    downloadsPath: _networkService.downloadsDirectoryPath,
                    onEditName: _editDeviceName,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _PrimaryActionButton(
                          icon: Icons.upload_file_rounded,
                          label: 'Send File',
                          subtitle: 'Any file type · 64KB chunks',
                          isActive: false,
                          isPrimary: true,
                          enabled: !progress.isActive,
                          onTap: _startSendFlow,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _PrimaryActionButton(
                          icon: isReceiveMode
                              ? Icons.wifi_tethering
                              : Icons.download_rounded,
                          label: isReceiveMode ? 'Receiving On' : 'Receive Mode',
                          subtitle: isReceiveMode
                              ? 'Listening on :${NetworkService.transferPort}'
                              : 'Save to Downloads',
                          isActive: isReceiveMode,
                          isPrimary: false,
                          enabled: !progress.isActive || isReceiveMode,
                          onTap: () => unawaited(
                            _networkService.toggleReceiveMode(
                              deviceName: _discoveryService.deviceName,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (isReceiveMode) ...<Widget>[
                    const SizedBox(height: 12),
                    Card(
                      elevation: 0,
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.sensors,
                              color: Theme.of(context).colorScheme.onSecondaryContainer,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'Ready on ${_discoveryService.localIp}:${NetworkService.transferPort}. '
                                'Incoming files save directly to Downloads.',
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSecondaryContainer,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (progress.status != TransferStatus.idle) ...<Widget>[
                    const SizedBox(height: 16),
                    _TransferProgressCard(
                      progress: progress,
                      onCancel: _networkService.cancelTransfer,
                      onDismiss: _networkService.resetProgress,
                    ),
                  ],
                  const SizedBox(height: 20),
                  _NearbyDevicesSection(
                    peers: peers,
                    discoveryError: _discoveryService.lastError,
                    onRefresh: () => unawaited(_discoveryService.refreshNow()),
                  ),
                  if (history.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 20),
                    _SessionHistorySection(history: history),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DeviceIdentityCard extends StatelessWidget {
  final String deviceName;
  final String localIp;
  final List<String> allLocalIps;
  final String? downloadsPath;
  final VoidCallback onEditName;

  const _DeviceIdentityCard({
    required this.deviceName,
    required this.localIp,
    required this.allLocalIps,
    required this.downloadsPath,
    required this.onEditName,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Platform.isWindows
                      ? Icons.laptop_windows_rounded
                      : Icons.smartphone_rounded,
                  color: scheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    deviceName,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Edit device name',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: onEditName,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Text(
                  'Local IP:',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                SelectableText(
                  localIp,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (allLocalIps.length > 1) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    '(+${allLocalIps.length - 1} adapter)',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            if (downloadsPath != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                'Downloads: $downloadsPath',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PrimaryActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final bool isActive;
  final bool isPrimary;
  final bool enabled;
  final VoidCallback onTap;

  const _PrimaryActionButton({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.isActive,
    required this.isPrimary,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final Color bgColor;
    final Color fgColor;

    if (isPrimary) {
      bgColor = enabled ? scheme.primary : scheme.surfaceContainerHighest;
      fgColor = enabled ? scheme.onPrimary : scheme.onSurfaceVariant;
    } else if (isActive) {
      bgColor = scheme.tertiaryContainer;
      fgColor = scheme.onTertiaryContainer;
    } else {
      bgColor = scheme.secondaryContainer;
      fgColor = scheme.onSecondaryContainer;
    }

    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(icon, size: 32, color: fgColor),
              const SizedBox(height: 14),
              Text(
                label,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: fgColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: fgColor.withAlpha(210),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TransferProgressCard extends StatelessWidget {
  final TransferProgress progress;
  final VoidCallback onCancel;
  final VoidCallback onDismiss;

  const _TransferProgressCard({
    required this.progress,
    required this.onCancel,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final percent = (progress.progress * 100).toStringAsFixed(1);
    final directionLabel =
        progress.direction == TransferDirection.send ? 'Sending' : 'Receiving';

    String statusText;
    switch (progress.status) {
      case TransferStatus.connecting:
        statusText = 'Connecting to ${progress.peerLabel}...';
        break;
      case TransferStatus.waitingAcceptance:
        statusText = 'Waiting for receiver handshake...';
        break;
      case TransferStatus.transferring:
        statusText =
            '$directionLabel · ${progress.speedMBps.toStringAsFixed(1)} MB/s · ${_formatEta(progress.estimatedRemaining)}';
        break;
      case TransferStatus.completed:
        statusText = progress.savedPath != null
            ? 'Saved to ${progress.savedPath}'
            : 'Completed at ${progress.speedMBps.toStringAsFixed(1)} MB/s';
        break;
      case TransferStatus.cancelled:
        statusText = progress.errorMessage ?? 'Cancelled';
        break;
      case TransferStatus.failed:
        statusText = progress.errorMessage ?? 'Transfer failed';
        break;
      case TransferStatus.idle:
        statusText = '';
        break;
    }

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    progress.fileName.isEmpty ? 'File Transfer' : progress.fileName,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '$percent%',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: progress.status == TransferStatus.connecting ||
                      progress.status == TransferStatus.waitingAcceptance
                  ? null
                  : progress.progress,
              minHeight: 8,
              borderRadius: BorderRadius.circular(4),
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${_formatBytes(progress.bytesTransferred)} / ${_formatBytes(progress.totalBytes)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        statusText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: progress.status == TransferStatus.failed
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (progress.isActive)
                  TextButton(
                    onPressed: onCancel,
                    child: const Text('Cancel'),
                  )
                else
                  TextButton(
                    onPressed: onDismiss,
                    child: const Text('Dismiss'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NearbyDevicesSection extends StatelessWidget {
  final List<DiscoveredPeer> peers;
  final String? discoveryError;
  final VoidCallback onRefresh;

  const _NearbyDevicesSection({
    required this.peers,
    required this.discoveryError,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              'Nearby Devices (UDP :${DiscoveryService.discoveryPort})',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            TextButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.radar, size: 18),
              label: const Text('Scan'),
            ),
          ],
        ),
        if (discoveryError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              discoveryError!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
        if (peers.isEmpty)
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: scheme.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'No nearby devices detected yet. Open LanDrop on another device connected to the same Mobile Hotspot or Wi-Fi, or enter its IP manually when sending.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: scheme.outlineVariant),
            ),
            child: Column(
              children: peers.map((DiscoveredPeer peer) {
                return ListTile(
                  leading: Icon(
                    peer.platform == 'windows'
                        ? Icons.laptop_windows_rounded
                        : Icons.smartphone_rounded,
                  ),
                  title: Text(peer.name),
                  subtitle: Text('${peer.ip}:${peer.port}'),
                  trailing: Text(
                    peer.platform,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
      ],
    );
  }
}

class _SessionHistorySection extends StatelessWidget {
  final List<TransferHistoryItem> history;

  const _SessionHistorySection({required this.history});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'Recent Transfers',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: scheme.outlineVariant),
          ),
          child: Column(
            children: history.take(6).map((TransferHistoryItem item) {
              final icon = item.direction == TransferDirection.send
                  ? Icons.north_east_rounded
                  : Icons.south_west_rounded;
              return ListTile(
                leading: Icon(
                  icon,
                  color: item.succeeded ? scheme.primary : scheme.error,
                ),
                title: Text(
                  item.fileName,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  item.succeeded
                      ? '${_formatBytes(item.totalBytes)} · ${item.peerLabel}'
                      : (item.errorMessage ?? 'Failed'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }
}

class _TargetDeviceSheet extends StatefulWidget {
  final File file;
  final DiscoveryService discoveryService;
  final void Function(String ip, String? name, int port) onSendToTarget;

  const _TargetDeviceSheet({
    required this.file,
    required this.discoveryService,
    required this.onSendToTarget,
  });

  @override
  State<_TargetDeviceSheet> createState() => _TargetDeviceSheetState();
}

class _TargetDeviceSheetState extends State<_TargetDeviceSheet> {
  final TextEditingController _ipController = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _ipController.dispose();
    super.dispose();
  }

  void _submitManualIp() {
    final raw = _ipController.text.trim();
    final parsed = InternetAddress.tryParse(raw);
    if (parsed == null || parsed.type != InternetAddressType.IPv4) {
      setState(() {
        _validationError = 'Enter a valid IPv4 address (e.g. 192.168.43.1)';
      });
      return;
    }
    widget.onSendToTarget(raw, null, NetworkService.transferPort);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileName = widget.file.path.split(RegExp(r'[\\/]')).last;
    final fileSize = widget.file.existsSync() ? widget.file.lengthSync() : 0;

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: AnimatedBuilder(
        animation: widget.discoveryService,
        builder: (BuildContext context, _) {
          final peers = widget.discoveryService.peers;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Send "$fileName"',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                'Size: ${_formatBytes(fileSize)} · Ensure Receive Mode is active on destination',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              if (peers.isNotEmpty) ...<Widget>[
                Text(
                  'Discovered Devices',
                  style: theme.textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: peers.length,
                    itemBuilder: (BuildContext context, int index) {
                      final peer = peers[index];
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                        leading: Icon(
                          peer.platform == 'windows'
                              ? Icons.laptop_windows_rounded
                              : Icons.smartphone_rounded,
                        ),
                        title: Text(peer.name),
                        subtitle: Text('${peer.ip}:${peer.port}'),
                        trailing: FilledButton(
                          onPressed: () =>
                              widget.onSendToTarget(peer.ip, peer.name, peer.port),
                          child: const Text('Send'),
                        ),
                      );
                    },
                  ),
                ),
                const Divider(height: 24),
              ],
              Text(
                'Manual IP Address Fallback',
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _ipController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        hintText: '192.168.43.1',
                        errorText: _validationError,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) {
                        if (_validationError != null) {
                          setState(() => _validationError = null);
                        }
                      },
                      onSubmitted: (_) => _submitManualIp(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _submitManualIp,
                    child: const Text('Send'),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _formatEta(Duration eta) {
  if (eta.inSeconds <= 0) {
    return 'Calculating ETA...';
  }
  final hours = eta.inHours;
  final minutes = eta.inMinutes.remainder(60);
  final seconds = eta.inSeconds.remainder(60);
  if (hours > 0) {
    return '${hours}h ${minutes}m remaining';
  }
  if (minutes > 0) {
    return '${minutes}m ${seconds}s remaining';
  }
  return '${seconds}s remaining';
}
