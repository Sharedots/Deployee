import 'package:flutter/services.dart';

class HostPlatform {
  const HostPlatform();
  static const channel = MethodChannel('com.deployee.app/host');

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

  Future<Map<String, Object?>> metrics() async =>
      await channel.invokeMapMethod<String, Object?>('metrics') ?? {};

  Future<void> share(String url) => channel.invokeMethod<void>('share', url);
  Future<void> batterySettings() =>
      channel.invokeMethod<void>('batterySettings');
  Future<void> powerSettings() => channel.invokeMethod<void>('powerSettings');
}
