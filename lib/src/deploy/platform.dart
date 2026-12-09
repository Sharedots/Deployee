import 'dart:async';

import 'package:flutter/services.dart';

class VmRuntimeStatus {
  const VmRuntimeStatus({
    required this.supported,
    this.reason,
    required this.arch,
    required this.qemuBinaryReady,
    required this.kvmAvailable,
    required this.payloadInstalled,
    this.payloadVersion,
    required this.availableStorageBytes,
    required this.state,
    required this.stage,
    required this.downloadBytes,
    required this.downloadedBytes,
    required this.requiredStorageBytes,
    required this.managementPort,
    required this.workloadPort,
    this.lastError,
    required this.killedUnexpectedly,
    this.consoleTail = '',
  });

  factory VmRuntimeStatus.fromMap(Map<Object?, Object?> map) => VmRuntimeStatus(
    supported: map['supported'] == true,
    reason: map['reason'] as String?,
    arch: (map['arch'] as String?) ?? 'unknown',
    qemuBinaryReady: map['qemuBinaryReady'] == true,
    kvmAvailable: map['kvmAvailable'] == true,
    payloadInstalled: map['payloadInstalled'] == true,
    payloadVersion: map['payloadVersion'] as String?,
    availableStorageBytes: (map['availableStorageBytes'] as num?)?.toInt() ?? 0,
    state: (map['state'] as String?) ?? 'stopped',
    stage: (map['stage'] as String?) ?? 'Stopped',
    downloadBytes: (map['downloadBytes'] as num?)?.toInt() ?? 160 * 1024 * 1024,
    downloadedBytes: (map['downloadedBytes'] as num?)?.toInt() ?? 0,
    requiredStorageBytes:
        (map['requiredStorageBytes'] as num?)?.toInt() ?? 1200 * 1024 * 1024,
    managementPort: (map['managementPort'] as num?)?.toInt() ?? 9731,
    workloadPort: (map['workloadPort'] as num?)?.toInt() ?? 18080,
    lastError: map['lastError'] as String?,
    killedUnexpectedly: map['killedUnexpectedly'] == true,
    consoleTail: (map['consoleTail'] as String?) ?? '',
  );

  final bool supported;
  final String? reason;
  final String arch;
  final bool qemuBinaryReady;
  final bool kvmAvailable;
  final bool payloadInstalled;
  final String? payloadVersion;
  final int availableStorageBytes;
  final String state;
  final String stage;
  final int downloadBytes;
  final int downloadedBytes;
  final int requiredStorageBytes;
  final int managementPort;
  final int workloadPort;
  final String? lastError;
  final bool killedUnexpectedly;
  final String consoleTail;

  bool get isRunning => state == 'running';
  bool get isBooting => state == 'booting';
  bool get isDownloading => state == 'downloading' || state == 'verifying';
}

class HostPlatform {
  const HostPlatform();
  static const channel = MethodChannel('com.deployee.app/host');

  static const defaultManifestUrl = String.fromEnvironment(
    'DEPLOYEE_RUNTIME_MANIFEST_URL',
    defaultValue:
        'https://github.com/deployee-app/deployee-runtime/releases/latest/download/manifest.json',
  );

  Future<String> documentsDirectory() async =>
      (await channel.invokeMethod<String>('documentsDirectory'))!;

  Future<void> foreground(int count) =>
      channel.invokeMethod<void>('foreground', count);

  Future<void> notifications() => channel.invokeMethod<void>('notifications');

  Future<void> extract(String id, String zip, String output) => channel
      .invokeMethod<void>('extract', {'id': id, 'zip': zip, 'output': output});

  Future<void> cancelExtraction(String id) =>
      channel.invokeMethod<void>('cancelExtraction', id);

  Future<String?> readSession() => channel.invokeMethod<String>('readSession');
  Future<void> writeSession(String? value) =>
      channel.invokeMethod<void>('writeSession', value);

  Future<String?> readRunnerPairing() =>
      channel.invokeMethod<String>('readRunnerPairing');

  Future<void> writeRunnerPairing(String? value) =>
      channel.invokeMethod<void>('writeRunnerPairing', value);

  Future<Map<String, Object?>> metrics() async =>
      await channel.invokeMapMethod<String, Object?>('metrics') ?? {};

  Future<void> share(String url) => channel.invokeMethod<void>('share', url);
  Future<void> batterySettings() =>
      channel.invokeMethod<void>('batterySettings');
  Future<void> powerSettings() => channel.invokeMethod<void>('powerSettings');

  Future<VmRuntimeStatus> vmStatus() async {
    final raw = await channel.invokeMapMethod<Object?, Object?>('vmStatus');
    return VmRuntimeStatus.fromMap(raw ?? const {});
  }

  Future<VmRuntimeStatus> vmSetup([String? manifestUrl]) async {
    final raw = await channel.invokeMapMethod<Object?, Object?>('vmSetup', {
      'manifestUrl': manifestUrl ?? defaultManifestUrl,
    });
    return VmRuntimeStatus.fromMap(raw ?? const {});
  }

  Future<void> vmCancelSetup() => channel.invokeMethod<void>('vmCancelSetup');

  Future<VmRuntimeStatus> vmStart({
    int cpuCores = 2,
    int memoryMib = 1536,
  }) async {
    final raw = await channel.invokeMapMethod<Object?, Object?>('vmStart', {
      'cpuCores': cpuCores,
      'memoryMib': memoryMib,
    });
    return VmRuntimeStatus.fromMap(raw ?? const {});
  }

  Future<VmRuntimeStatus> vmStop() async {
    final raw = await channel.invokeMapMethod<Object?, Object?>('vmStop');
    return VmRuntimeStatus.fromMap(raw ?? const {});
  }
}
