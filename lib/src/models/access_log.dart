// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
/// One served request, as shown in the live log console.
class AccessLogEntry {
  final int id;
  final DateTime timestamp;
  final String method;
  final String path;
  final int statusCode;
  final int bytesSent;
  final int durationMs;
  final String remoteIp;
  final String userAgent;
  final String? note;

  const AccessLogEntry({
    required this.id,
    required this.timestamp,
    required this.method,
    required this.path,
    required this.statusCode,
    required this.bytesSent,
    required this.durationMs,
    required this.remoteIp,
    required this.userAgent,
    this.note,
  });

  bool get isError => statusCode >= 400;

  /// Combined Log Format, so entries can be pasted into standard log tooling.
  String toCommonLogFormat() {
    final t = timestamp.toUtc();
    final stamp =
        '${t.day.toString().padLeft(2, '0')}/'
        '${_months[t.month - 1]}/${t.year}:'
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}:'
        '${t.second.toString().padLeft(2, '0')} +0000';
    return '$remoteIp - - [$stamp] "$method $path HTTP/1.1" $statusCode $bytesSent "-" "$userAgent"';
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
}

/// Rolling counters exposed on the dashboard.
class ServerStats {
  final int totalRequests;
  final int totalBytesSent;
  final int errorCount;
  final int activeConnections;

  /// Requests-per-tick history driving the dashboard sparkline.
  final List<int> trafficHistory;

  const ServerStats({
    this.totalRequests = 0,
    this.totalBytesSent = 0,
    this.errorCount = 0,
    this.activeConnections = 0,
    this.trafficHistory = const [],
  });

  ServerStats copyWith({
    int? totalRequests,
    int? totalBytesSent,
    int? errorCount,
    int? activeConnections,
    List<int>? trafficHistory,
  }) => ServerStats(
    totalRequests: totalRequests ?? this.totalRequests,
    totalBytesSent: totalBytesSent ?? this.totalBytesSent,
    errorCount: errorCount ?? this.errorCount,
    activeConnections: activeConnections ?? this.activeConnections,
    trafficHistory: trafficHistory ?? this.trafficHistory,
  );
}

/// Lifecycle of the listening socket.
enum ServerRunState { stopped, starting, running, stopping, error }

/// A network interface address the server can be reached on.
class NetworkAddress {
  final String interfaceName;
  final String address;
  final bool isLoopback;

  const NetworkAddress({
    required this.interfaceName,
    required this.address,
    required this.isLoopback,
  });
}
