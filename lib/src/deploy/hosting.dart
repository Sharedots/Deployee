import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/access_log.dart';
import '../models/server_config.dart';
import '../models/tunnel_config.dart';
import '../services/http_server_engine.dart';
import '../services/pinggy_tunnel.dart';
import 'artifacts.dart';

abstract interface class TunnelProvider {
  Future<Uri> connect();
  Future<Object?> get finished;
  Future<void> close();
}

class PinggyProvider implements TunnelProvider {
  PinggyProvider(int port)
    : _tunnel = PinggyTunnel(
        localPort: port,
        config: const TunnelConfig(forwardClientIp: false),
      );
  final PinggyTunnel _tunnel;

  @override
  Future<Uri> connect() async {
    final session = await _tunnel.connect(timeout: const Duration(seconds: 12));
    final url = session.urls
        .map(Uri.tryParse)
        .nonNulls
        .where(
          (uri) =>
              uri.scheme == 'https' &&
              uri.userInfo.isEmpty &&
              uri.port == 443 &&
              (uri.path.isEmpty || uri.path == '/') &&
              !uri.hasQuery &&
              !uri.hasFragment &&
              const [
                '.free.pinggy.net',
                '.pinggy.link',
                '.pinggy-free.link',
                '.pinggy.io',
                '.pinggy.online',
                '.pinggy.site',
              ].any(uri.host.endsWith),
        )
        .firstOrNull;
    if (url == null) {
      throw const TunnelException(
        'Pinggy did not return a recognized HTTPS address.',
      );
    }
    return url;
  }

  @override
  Future<Object?> get finished => _tunnel.finished;

  @override
  Future<void> close() => _tunnel.close();
}

class HealthCheckService {
  Future<bool> verify(Uri base, String revision) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final url = base.replace(
        path: '/',
        queryParameters: {'_deployee': DeploymentStorage.newId()},
      );
      final request = await client
          .headUrl(url)
          .timeout(const Duration(seconds: 6));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      request.headers.set('User-Agent', 'DePloyee-Health/1.0');
      request.headers.set('X-Pinggy-No-Screen', '1');
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      return response.statusCode == HttpStatus.ok &&
          response.headers.value('x-deployee-revision') == revision;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}

class HostedSite {
  HostedSite(this.server, this.revision);
  final HttpServerEngine server;
  final DateTime started = DateTime.now();
  final List<AccessLogEntry> requests = [];
  Revision revision;
  Uri? publicUrl;
  TunnelProvider? tunnel;
  Timer? reconnect;
  int failures = 0;
  bool closed = false;
  bool reconnecting = false;
  bool publicEnabled = false;
  Future<void>? _closing;

  Uri get loopback => Uri.parse('http://127.0.0.1:${server.port}/');
  int get requestsPerMinute => requests
      .where((item) => DateTime.now().difference(item.timestamp).inSeconds < 60)
      .length;

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    closed = true;
    reconnect?.cancel();
    publicUrl = null;
    await server.stop();
    await tunnel?.close();
  }
}

class ServerManager {
  ServerManager(this.health, this.onChange);
  final HealthCheckService health;
  final void Function() onChange;

  ServerConfig config(
    Directory artifact,
    Revision revision, {
    required int port,
    required bool lan,
  }) => ServerConfig(
    documentRoot: artifact.path,
    port: port,
    exposeToLan: lan,
    directoryListing: false,
    idleTimeoutSeconds: 15,
    rateLimitPerMinute: 1200,
    spaFallback: revision.spa,
    custom404: File(p.join(artifact.path, '404.html')).existsSync()
        ? '404.html'
        : '',
    customHeaders: {
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      'X-DePloyee-Revision': revision.id,
    },
    gzipEnabled: false,
  );

  Future<HostedSite> start(ServerConfig config, Revision revision) async {
    late final HostedSite site;
    final server = HttpServerEngine(
      staticOnly: true,
      onLog: (item) {
        if (site.requests.length >= 1200) site.requests.removeAt(0);
        site.requests.add(item);
      },
      onStatsChanged: () {},
    );
    site = HostedSite(server, revision);
    await server.start(config);
    onChange();
    return site;
  }
}
