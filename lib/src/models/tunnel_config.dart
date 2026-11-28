// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:convert';

/// Which Pinggy edge the tunnel dials.
///
/// `a.pinggy.io` is what Pinggy's own SDK uses and what its DNS points at the
/// nearest region, so it is the right answer almost always. The named regions
/// exist for the times it is not: a device whose DNS resolves to the far side
/// of the world gets a tunnel that works but feels terrible, and picking the
/// edge by hand fixes that without touching anything else.
enum PinggyRegion {
  auto('Automatic', 'free.pinggy.io', 'Whichever edge Pinggy routes you to'),
  asiaPacific('Asia-Pacific', 'ap.free.pinggy.io', 'Pinggy’s AP edge'),
  europe('Europe', 'eu.free.pinggy.io', 'Pinggy’s European edge'),
  unitedStates('United States', 'us.free.pinggy.io', 'Pinggy’s US edge');

  const PinggyRegion(this.label, this.host, this.description);

  final String label;

  /// SSH host for this edge. Always reached on port 443, never 22, because
  /// 443 is the port that survives hotel Wi-Fi, captive portals and mobile
  /// networks.
  final String host;
  final String description;

  static PinggyRegion byName(String? name) => PinggyRegion.values.firstWhere(
    (r) => r.name == name,
    orElse: () => PinggyRegion.auto,
  );
}

/// What the tunnel is doing right now.
enum TunnelStatus {
  /// Nothing is running and nothing is being attempted.
  off,

  /// A connection attempt is in flight.
  connecting,

  /// A tunnel is up and carrying traffic.
  live,

  /// The tunnel dropped and a new one is being brought up.
  reconnecting,

  /// Every attempt failed and nothing further will be tried automatically.
  failed;

  bool get isBusy => this == connecting || this == reconnecting;
  bool get isActive => this == live || isBusy;
}

/// Everything the user gets to decide about the public tunnel.
class TunnelConfig {
  /// Bring the tunnel up automatically whenever the server starts.
  final bool autoStart;

  /// A Pinggy Pro token. Empty means the free, anonymous plan: a random
  /// address and a session that Pinggy ends after an hour.
  final String token;

  final PinggyRegion region;

  /// `x:https`: Pinggy answers plain HTTP with a redirect to HTTPS.
  ///
  /// On by default because the tunnel puts the site on the open internet, and
  /// a sign-in over plain HTTP there would hand the password to every hop in
  /// between.
  final bool httpsOnly;

  /// `x:xff`: Pinggy adds `X-Forwarded-For`, so the access log, the IP filter
  /// and the rate limiter see the real visitor instead of all of them arriving
  /// as one loopback client.
  final bool forwardClientIp;

  /// `b:user:pass`: Pinggy demands HTTP Basic credentials at its own edge,
  /// before a request ever reaches the device.
  final bool edgeAuthEnabled;
  final String edgeAuthUser;
  final String edgeAuthPassword;

  /// Bring the tunnel back after an unexpected drop.
  final bool autoReconnect;

  /// Replace the tunnel shortly before the free session runs out.
  ///
  /// A new tunnel means a new address, so this trades a stable URL for an
  /// unbroken one. Worth it for a long share; the UI says plainly which is
  /// happening.
  final bool autoRenew;

  /// Whether the "this puts your files on the public internet" confirmation
  /// has been given. Asked once, then remembered.
  final bool riskAcknowledged;

  const TunnelConfig({
    this.autoStart = false,
    this.token = '',
    this.region = PinggyRegion.auto,
    this.httpsOnly = true,
    this.forwardClientIp = true,
    this.edgeAuthEnabled = false,
    this.edgeAuthUser = '',
    this.edgeAuthPassword = '',
    this.autoReconnect = true,
    this.autoRenew = true,
    this.riskAcknowledged = false,
  });

  /// Whether this configuration will produce an anonymous, time-limited
  /// tunnel. A token is the only thing that changes the answer.
  bool get isAnonymous => token.trim().isEmpty;

  /// Whether the edge credentials are usable as given.
  ///
  /// Pinggy passes them through a colon-separated field, so a colon in either
  /// half would silently split into something else.
  bool get edgeAuthValid =>
      edgeAuthUser.isNotEmpty &&
      edgeAuthPassword.isNotEmpty &&
      !edgeAuthUser.contains(':') &&
      !edgeAuthPassword.contains(':') &&
      !edgeAuthUser.contains(' ') &&
      !edgeAuthPassword.contains(' ');

  TunnelConfig copyWith({
    bool? autoStart,
    String? token,
    PinggyRegion? region,
    bool? httpsOnly,
    bool? forwardClientIp,
    bool? edgeAuthEnabled,
    String? edgeAuthUser,
    String? edgeAuthPassword,
    bool? autoReconnect,
    bool? autoRenew,
    bool? riskAcknowledged,
  }) => TunnelConfig(
    autoStart: autoStart ?? this.autoStart,
    token: token ?? this.token,
    region: region ?? this.region,
    httpsOnly: httpsOnly ?? this.httpsOnly,
    forwardClientIp: forwardClientIp ?? this.forwardClientIp,
    edgeAuthEnabled: edgeAuthEnabled ?? this.edgeAuthEnabled,
    edgeAuthUser: edgeAuthUser ?? this.edgeAuthUser,
    edgeAuthPassword: edgeAuthPassword ?? this.edgeAuthPassword,
    autoReconnect: autoReconnect ?? this.autoReconnect,
    autoRenew: autoRenew ?? this.autoRenew,
    riskAcknowledged: riskAcknowledged ?? this.riskAcknowledged,
  );

  Map<String, dynamic> toJson() => {
    'autoStart': autoStart,
    'token': token,
    'region': region.name,
    'httpsOnly': httpsOnly,
    'forwardClientIp': forwardClientIp,
    'edgeAuthEnabled': edgeAuthEnabled,
    'edgeAuthUser': edgeAuthUser,
    'edgeAuthPassword': edgeAuthPassword,
    'autoReconnect': autoReconnect,
    'autoRenew': autoRenew,
    'riskAcknowledged': riskAcknowledged,
  };

  factory TunnelConfig.fromJson(Map<String, dynamic> json) {
    const d = TunnelConfig();
    return TunnelConfig(
      autoStart: json['autoStart'] as bool? ?? d.autoStart,
      token: '${json['token'] ?? d.token}',
      region: PinggyRegion.byName(json['region'] as String?),
      httpsOnly: json['httpsOnly'] as bool? ?? d.httpsOnly,
      forwardClientIp: json['forwardClientIp'] as bool? ?? d.forwardClientIp,
      edgeAuthEnabled: json['edgeAuthEnabled'] as bool? ?? d.edgeAuthEnabled,
      edgeAuthUser: '${json['edgeAuthUser'] ?? d.edgeAuthUser}',
      edgeAuthPassword: '${json['edgeAuthPassword'] ?? d.edgeAuthPassword}',
      autoReconnect: json['autoReconnect'] as bool? ?? d.autoReconnect,
      autoRenew: json['autoRenew'] as bool? ?? d.autoRenew,
      riskAcknowledged: json['riskAcknowledged'] as bool? ?? d.riskAcknowledged,
    );
  }

  String encode() => jsonEncode(toJson());

  static TunnelConfig decode(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) {
        return TunnelConfig.fromJson(decoded);
      }
    } catch (_) {
      // Corrupt persisted state falls back to the safe defaults.
    }
    return const TunnelConfig();
  }
}

/// A tunnel that Pinggy has actually granted, described in its own words.
///
/// Nothing here is guessed where Pinggy will say it: the addresses, whether
/// the session authenticated, and how long it has are all read back over the
/// SSH connection. The one assumption, an hour for an anonymous session, is
/// the documented free-plan limit, used only when the server declines to say.
class TunnelSession {
  const TunnelSession({
    required this.urls,
    required this.startedAt,
    required this.edgeHost,
    this.expiresAt,
    this.authenticated = false,
    this.greeting = const [],
    this.hostKeyFingerprint,
    this.assignedPort,
  });

  /// Every public address Pinggy handed back, in the order it gave them.
  final List<String> urls;

  final DateTime startedAt;

  /// When Pinggy will end this session, or null when it has no limit.
  final DateTime? expiresAt;

  /// Whether Pinggy accepted a token. False means the anonymous free plan.
  final bool authenticated;

  /// The lines Pinggy greeted us with, kept verbatim for the diagnostics view.
  final List<String> greeting;

  final String edgeHost;

  /// SHA-256 of the edge's SSH host key, shown so the connection is not a
  /// complete black box.
  final String? hostKeyFingerprint;

  /// The port Pinggy bound on its side for the reverse forward.
  final int? assignedPort;

  String? get httpsUrl =>
      urls.where((u) => u.startsWith('https://')).firstOrNull;

  String? get httpUrl => urls.where((u) => u.startsWith('http://')).firstOrNull;

  /// The address to put in front of people: HTTPS whenever there is one.
  String? get primaryUrl => httpsUrl ?? httpUrl ?? urls.firstOrNull;

  /// Time left before Pinggy closes this session, or null when unlimited.
  Duration? get remaining {
    final end = expiresAt;
    if (end == null) return null;
    final left = end.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  bool get hasExpired {
    final end = expiresAt;
    return end != null && !DateTime.now().isBefore(end);
  }

  /// How far through its life the session is, 0 to 1. Null when unlimited.
  double? get elapsedFraction {
    final end = expiresAt;
    if (end == null) return null;
    final total = end.difference(startedAt).inMilliseconds;
    if (total <= 0) return 1;
    final done = DateTime.now().difference(startedAt).inMilliseconds;
    return (done / total).clamp(0.0, 1.0);
  }

  TunnelSession copyWith({List<String>? urls, DateTime? expiresAt}) =>
      TunnelSession(
        urls: urls ?? this.urls,
        startedAt: startedAt,
        edgeHost: edgeHost,
        expiresAt: expiresAt ?? this.expiresAt,
        authenticated: authenticated,
        greeting: greeting,
        hostKeyFingerprint: hostKeyFingerprint,
        assignedPort: assignedPort,
      );
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final it = iterator;
    return it.moveNext() ? it.current : null;
  }
}
