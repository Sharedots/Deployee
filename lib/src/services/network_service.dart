// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:io';

import '../models/access_log.dart';

/// Discovers the addresses the server can be reached on.
class NetworkService {
  const NetworkService._();

  /// All usable IPv4 addresses, loopback last.
  ///
  /// Tethering and VPN interfaces are included on purpose: a phone acting as a
  /// hotspot serves clients on its `ap` or `rndis` interface, not `wlan0`.
  static Future<List<NetworkAddress>> localAddresses() async {
    final result = <NetworkAddress>[];
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: true,
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          result.add(
            NetworkAddress(
              interfaceName: iface.name,
              address: addr.address,
              isLoopback: addr.isLoopback,
            ),
          );
        }
      }
    } on SocketException {
      // Permission or platform failure: fall back to loopback only.
    }

    if (result.isEmpty) {
      result.add(
        const NetworkAddress(
          interfaceName: 'lo',
          address: '127.0.0.1',
          isLoopback: true,
        ),
      );
    }

    result.sort((a, b) {
      if (a.isLoopback != b.isLoopback) return a.isLoopback ? 1 : -1;
      return _rank(a.interfaceName).compareTo(_rank(b.interfaceName));
    });
    return result;
  }

  /// Preferred interfaces first: Wi-Fi, then tethering, then everything else.
  static int _rank(String name) {
    final n = name.toLowerCase();
    if (n.startsWith('wlan')) return 0;
    if (n.startsWith('ap') || n.startsWith('swlan')) return 1;
    if (n.startsWith('rndis') || n.startsWith('usb')) return 2;
    if (n.startsWith('eth')) return 3;
    if (n.startsWith('rmnet') || n.startsWith('ccmni')) return 5;
    return 4;
  }

  /// True when [port] can currently be bound, used for pre-flight validation.
  static Future<bool> isPortAvailable(int port) async {
    try {
      final socket = await ServerSocket.bind(InternetAddress.anyIPv4, port);
      await socket.close();
      return true;
    } on SocketException {
      return false;
    }
  }

  /// Finds a free port at or after [start], for the "suggest a port" action.
  static Future<int> findAvailablePort({
    int start = 8080,
    int span = 60,
  }) async {
    for (var port = start; port < start + span; port++) {
      if (await isPortAvailable(port)) return port;
    }
    return start;
  }
}
