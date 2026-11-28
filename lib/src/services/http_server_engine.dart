// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../models/access_log.dart';
import '../models/server_config.dart';
import 'auth_service.dart';
import 'html_templates.dart';

/// Internal request paths owned by the server itself; they never resolve to
/// files on disk and are excluded from directory listings.
const String kReservedPrefix = '/__deployee';

/// An inclusive byte range resolved from a `Range` header.
class _RangeSpec {
  final int start;
  final int end;
  const _RangeSpec(this.start, this.end);
  int get length => end - start + 1;
}

/// Thrown when a request cannot proceed; carries the status to send back.
class _HttpFailure implements Exception {
  final int status;
  final String title;
  final String message;
  const _HttpFailure(this.status, this.title, this.message);
}

/// The static-file HTTP server.
///
/// Owns the listening socket and implements the full request pipeline:
/// access control, rate limiting, redirects, authentication, CORS, the upload
/// and admin endpoints, then static file resolution with conditional
/// requests, byte ranges and compression.
class HttpServerEngine {
  HttpServerEngine({
    required this.onLog,
    required this.onStatsChanged,
    this.staticOnly = false,
  });
  final bool staticOnly;

  /// Emitted for every completed request when logging is enabled.
  final void Function(AccessLogEntry entry) onLog;

  /// Invoked when counters change so the UI can repaint.
  final void Function() onStatsChanged;

  HttpServer? _server;
  ServerConfig _config = const ServerConfig();
  StreamSubscription<HttpRequest>? _subscription;

  int _logIdCounter = 0;
  int _totalRequests = 0;
  int _totalBytesSent = 0;
  int _errorCount = 0;
  int _activeConnections = 0;

  /// Sliding-window request timestamps per client IP, for rate limiting.
  final Map<String, List<int>> _rateWindows = {};

  /// Signing keys live for one run of the server, so stopping it invalidates
  /// every session that was handed out.
  SessionManager _sessions = SessionManager();
  final LoginThrottle _loginThrottle = LoginThrottle();

  /// Recently verified Basic-auth credentials, keyed by a per-run fingerprint.
  ///
  /// Deriving a PBKDF2 hash costs ~100ms by design, and a browser resends the
  /// Authorization header on every asset request. Without this, a page with
  /// twenty assets would take seconds to load.
  final Map<String, DateTime> _basicAuthCache = {};
  static const Duration _basicAuthCacheTtl = Duration(minutes: 5);

  /// Cached live-reload token, recomputed at most every [_tokenTtl].
  String _reloadToken = '0';
  DateTime _reloadTokenAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _tokenTtl = Duration(milliseconds: 900);

  /// Whether to believe `X-Forwarded-For` on a request that arrived over
  /// loopback.
  ///
  /// Runtime state, never persisted: switched on only while a tunnel this app
  /// opened is feeding requests in, and off again the moment that stops.
  /// Everything arriving through the tunnel comes from the SSH client on
  /// 127.0.0.1, so without this every visitor would share one identity. The
  /// rate limiter would throttle them collectively, and the IP filter and the
  /// access log would see a single loopback address for the whole world.
  bool trustLoopbackForwardedFor = false;

  bool get isRunning => _server != null;
  ServerConfig get config => _config;
  int get port => _server?.port ?? _config.port;

  ServerStats get stats => ServerStats(
    totalRequests: _totalRequests,
    totalBytesSent: _totalBytesSent,
    errorCount: _errorCount,
    activeConnections: _activeConnections,
  );

  /// Binds the socket. Throws on failure (port in use, permission denied…).
  Future<void> start(ServerConfig config) async {
    if (_server != null) {
      throw StateError('Server is already running');
    }
    _config = config;
    _sessions = SessionManager(lifetime: Duration(hours: config.sessionHours));
    _loginThrottle.clear();
    _basicAuthCache.clear();

    final address = config.exposeToLan
        ? InternetAddress.anyIPv4
        : InternetAddress.loopbackIPv4;

    final HttpServer server;
    if (config.tlsEnabled) {
      final context = SecurityContext()
        ..useCertificateChain(config.tlsCertPath)
        ..usePrivateKey(
          config.tlsKeyPath,
          password: config.tlsKeyPassword.isEmpty
              ? null
              : config.tlsKeyPassword,
        );
      server = await HttpServer.bindSecure(address, config.port, context);
    } else {
      server = await HttpServer.bind(address, config.port);
    }

    // Dart's own compression is bypassed: the pipeline applies gzip itself so
    // that the configured size threshold and MIME filter are respected.
    server.autoCompress = false;
    server.idleTimeout = Duration(seconds: config.idleTimeoutSeconds);
    if (config.serverHeader.isNotEmpty) {
      server.serverHeader = config.serverHeader;
    }

    _server = server;
    _subscription = server.listen(
      _handleRequest,
      onError: (Object _) {
        // Individual connection faults must not tear down the listener.
      },
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await _subscription?.cancel();
    _subscription = null;
    _rateWindows.clear();
    _loginThrottle.clear();
    _basicAuthCache.clear();
    _activeConnections = 0;
    if (server != null) {
      await server.close(force: true);
    }
  }

  /// Applies configuration that can change without rebinding the socket.
  void updateLiveConfig(ServerConfig config) {
    final needsRebind =
        config.port != _config.port ||
        config.exposeToLan != _config.exposeToLan ||
        config.tlsEnabled != _config.tlsEnabled;
    _config = config;
    _regexCache.clear();
    _globCache.clear();
    // Verified credentials are cached against the account list that was in
    // force when they were checked. Deleting an account or changing its
    // password has to take effect now, not in five minutes.
    _basicAuthCache.clear();
    if (!needsRebind && _server != null) {
      _server!.idleTimeout = Duration(seconds: config.idleTimeoutSeconds);
      if (config.serverHeader.isNotEmpty) {
        _server!.serverHeader = config.serverHeader;
      }
    }
  }

  void resetStats() {
    _totalRequests = 0;
    _totalBytesSent = 0;
    _errorCount = 0;
    onStatsChanged();
  }

  // ---------------------------------------------------------------------
  // Request pipeline
  // ---------------------------------------------------------------------

  Future<void> _handleRequest(HttpRequest request) async {
    final stopwatch = Stopwatch()..start();
    final response = request.response;
    final remoteIp = _clientAddress(request);
    var bytesSent = 0;
    String? note;

    _activeConnections++;
    _totalRequests++;
    onStatsChanged();

    try {
      if (_config.simulateLatency && _config.simulatedLatencyMs > 0) {
        await Future<void>.delayed(
          Duration(milliseconds: _config.simulatedLatencyMs),
        );
      }

      _applyCommonHeaders(response);
      bytesSent = await _route(request, remoteIp);
    } on _HttpFailure catch (failure) {
      note = failure.message;
      bytesSent = await _sendError(
        request,
        failure.status,
        failure.title,
        failure.message,
      );
    } catch (error) {
      note = staticOnly ? 'Request failed.' : '$error';
      bytesSent = await _sendError(
        request,
        HttpStatus.internalServerError,
        'Internal Server Error',
        'The server encountered an unexpected condition.',
      );
    } finally {
      try {
        await response.close();
      } catch (_) {
        // Client hung up before the response was flushed.
      }

      stopwatch.stop();
      _activeConnections--;
      _totalBytesSent += bytesSent;

      final status = response.statusCode;
      if (status >= 400) _errorCount++;

      if (_config.logRequests) {
        onLog(
          AccessLogEntry(
            id: ++_logIdCounter,
            timestamp: DateTime.now(),
            method: request.method,
            path: staticOnly ? '/' : _redactedPath(request.uri),
            statusCode: status,
            bytesSent: bytesSent,
            durationMs: stopwatch.elapsedMilliseconds,
            remoteIp: remoteIp,
            userAgent: staticOnly ? '-' : _header(request, 'user-agent') ?? '-',
            note: note,
          ),
        );
      }
      onStatsChanged();
    }
  }

  /// Requests allowed to be in flight at once.
  ///
  /// A phone has one small pool of memory and one radio. Past this, answering
  /// everything badly is worse than turning some of it away, and a 503 with a
  /// Retry-After is the answer a client can actually act on.
  static const int _maxConcurrentRequests = 128;

  /// Dispatches a request through the middleware chain. Returns bytes written.
  Future<int> _route(HttpRequest request, String remoteIp) async {
    if (_activeConnections > _maxConcurrentRequests) {
      request.response.headers.set(HttpHeaders.retryAfterHeader, '2');
      throw const _HttpFailure(
        HttpStatus.serviceUnavailable,
        'Server Busy',
        'This server is already handling as many requests as it can. Try '
            'again in a moment.',
      );
    }

    _enforceIpFilter(remoteIp);
    _enforceRateLimit(remoteIp);

    if (staticOnly) {
      request.response.persistentConnection = false;
      if (request.contentLength > 0 ||
          request.headers[HttpHeaders.transferEncodingHeader] != null) {
        throw const _HttpFailure(
          413,
          'Request Too Large',
          'Request bodies are disabled.',
        );
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        request.response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        throw const _HttpFailure(405, 'Method Not Allowed', 'Use GET or HEAD.');
      }
      if (request.uri.path.startsWith(kReservedPrefix) ||
          request.uri.path.length > 4096) {
        throw const _HttpFailure(
          404,
          'Not Found',
          'The requested resource does not exist.',
        );
      }
      return _serveStatic(request);
    }

    if (_config.corsEnabled) _applyCorsHeaders(request);

    // CORS preflight terminates here, before authentication, as required by
    // the fetch spec (preflights never carry credentials).
    if (request.method == 'OPTIONS' && _config.corsEnabled) {
      request.response.statusCode = HttpStatus.noContent;
      return 0;
    }

    final redirect = _matchRedirect(request.uri.path);
    if (redirect != null) {
      request.response
        ..statusCode = redirect.statusCode
        ..headers.set(HttpHeaders.locationHeader, redirect.target);
      return 0;
    }

    await _enforceBasicAuth(request);

    final path = request.uri.path;

    if (path.startsWith(kReservedPrefix)) {
      return _handleInternal(request, path, remoteIp);
    }

    if (request.method == 'POST') {
      return _handleUpload(request);
    }

    if (request.method != 'GET' && request.method != 'HEAD') {
      request.response.headers.set(
        HttpHeaders.allowHeader,
        'GET, HEAD, OPTIONS',
      );
      throw _HttpFailure(
        HttpStatus.methodNotAllowed,
        'Method Not Allowed',
        '${request.method} is not supported by this server.',
      );
    }

    return _serveStatic(request);
  }

  /// The address a request should be attributed to.
  ///
  /// Only a loopback peer is ever allowed to name someone else, and only while
  /// [trustLoopbackForwardedFor] says a trusted forwarder is in front.
  ///
  /// The *rightmost* entry is taken, not the leftmost. A forwarder appends the
  /// address it saw to whatever the client sent, so everything left of that
  /// last entry is text the visitor wrote and can therefore be anything they
  /// like: believing it would let them pick their own identity for the access
  /// log, walk through an IP allow-list and hand themselves a fresh rate-limit
  /// budget on every request. Only the entry the forwarder itself added is
  /// worth anything, and only an address is accepted as one.
  String _clientAddress(HttpRequest request) {
    final peer = request.connectionInfo?.remoteAddress;
    final direct = peer?.address ?? 'unknown';
    if (!trustLoopbackForwardedFor || peer == null || !peer.isLoopback) {
      return direct;
    }

    // Read as a list: a proxy chain may send the header more than once, and
    // asking for a single value throws when it does.
    final headers = request.headers['x-forwarded-for'];
    if (headers == null || headers.isEmpty) return direct;

    for (final value in headers.reversed) {
      for (final part in value.split(',').reversed) {
        final candidate = _asIpAddress(part);
        if (candidate != null) return candidate;
      }
    }
    return direct;
  }

  /// A bare IP address from one `X-Forwarded-For` element, or null.
  static String? _asIpAddress(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return null;
    // Some forwarders bracket IPv6, with or without a port after it.
    if (text.startsWith('[')) {
      final end = text.indexOf(']');
      if (end < 0) return null;
      text = text.substring(1, end);
    }
    return InternetAddress.tryParse(text)?.address;
  }

  /// Locks a page the server rendered itself down to its own inline blocks.
  ///
  /// Returns the nonce the page has to stamp on its `<style>` and `<script>`
  /// tags. Everything else is refused: no third-party script, no remote
  /// stylesheet, no framing, and no form posting anywhere but back here. It
  /// is the backstop behind escaping rather than a replacement for it, and it
  /// is what makes a slip in either one survivable.
  ///
  /// Only for pages from [HtmlTemplates]. A custom error page belongs to the
  /// user and may legitimately need anything at all.
  String _applyGeneratedPageCsp(HttpResponse response) {
    final nonce = base64Url
        .encode(AuthCrypto.randomBytes(16))
        .replaceAll('=', '');
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; "
          "img-src 'self' data:; "
          "style-src 'nonce-$nonce'; "
          "script-src 'nonce-$nonce'; "
          "connect-src 'self'; "
          "form-action 'self'; "
          "base-uri 'none'; "
          "frame-ancestors 'none'",
    );
    return nonce;
  }

  void _applyCommonHeaders(HttpResponse response) {
    _config.customHeaders.forEach((key, value) {
      if (key.trim().isEmpty) return;
      response.headers.set(key.trim(), value);
    });
  }

  void _applyCorsHeaders(HttpRequest request) {
    final headers = request.response.headers;
    final origin = _config.corsOrigin.trim();

    // A wildcard and credentials cannot be combined. Reflecting back whatever
    // origin asked would hand every site on the internet the right to read
    // authenticated responses from this server, so the credentials grant is
    // dropped instead and the wildcard stands on its own.
    final withCredentials = _config.corsCredentials && origin != '*';

    headers.set('Access-Control-Allow-Origin', origin);
    headers.set('Access-Control-Allow-Methods', _config.corsMethods);
    headers.set('Access-Control-Allow-Headers', _config.corsHeaders);
    if (withCredentials) {
      headers.set('Access-Control-Allow-Credentials', 'true');
      // The answer now depends on who asked, so a shared cache must not
      // hand it to somebody else.
      headers.set(HttpHeaders.varyHeader, 'Origin');
    }
    headers.set('Access-Control-Max-Age', '86400');
  }

  void _enforceIpFilter(String remoteIp) {
    if (!_config.ipFilterEnabled) return;
    final entries = _config.ipList
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (entries.isEmpty) return;

    final listed = entries.any((entry) => _ipMatches(remoteIp, entry));
    final blocked = _config.ipFilterMode == IpFilterMode.allow
        ? !listed
        : listed;
    if (blocked) {
      throw const _HttpFailure(
        HttpStatus.forbidden,
        'Forbidden',
        'Your address is not permitted to access this server.',
      );
    }
  }

  /// Supports exact addresses and simple prefix wildcards (`192.168.1.*`).
  bool _ipMatches(String ip, String pattern) {
    if (pattern == ip) return true;
    if (pattern.endsWith('*')) {
      return ip.startsWith(pattern.substring(0, pattern.length - 1));
    }
    return false;
  }

  /// Addresses tracked for rate limiting at once.
  ///
  /// Reached only under a flood from many sources, which is exactly when the
  /// map must not be allowed to become the attack.
  static const int _maxRateWindows = 4096;

  void _enforceRateLimit(String remoteIp) {
    final limit = _config.rateLimitPerMinute;
    if (limit <= 0) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final cutoff = now - 60000;

    // Windows are pruned by age before anything is added. Dropping only the
    // empty ones left every address that had gone quiet holding a live list,
    // so a flood from a wide range of addresses grew the map without limit.
    if (_rateWindows.length >= _maxRateWindows) {
      _rateWindows.removeWhere(
        (_, times) => times.isEmpty || times.last < cutoff,
      );
      // Still full: every window is current, so this is a live flood rather
      // than a leak. Start over rather than grow.
      if (_rateWindows.length >= _maxRateWindows) _rateWindows.clear();
    }

    final window = _rateWindows.putIfAbsent(remoteIp, () => <int>[]);
    window.removeWhere((t) => t < cutoff);

    if (window.length >= limit) {
      throw _HttpFailure(
        HttpStatus.tooManyRequests,
        'Too Many Requests',
        'Rate limit of $limit requests per minute exceeded.',
      );
    }
    window.add(now);
  }

  /// Compiled forms of the configured patterns, so a rule is parsed once
  /// rather than on every request that passes through it.
  final Map<String, RegExp?> _regexCache = {};

  RegExp? _compile(String pattern) => _regexCache.putIfAbsent(pattern, () {
    try {
      return RegExp(pattern);
    } catch (_) {
      // An invalid pattern simply never matches.
      return null;
    }
  });

  RedirectRule? _matchRedirect(String path) {
    for (final rule in _config.redirects) {
      if (!rule.enabled || rule.pattern.isEmpty) continue;

      if (!rule.isRegex) {
        if (rule.pattern == path) return rule;
        continue;
      }

      final regex = _compile(rule.pattern);
      if (regex == null || !regex.hasMatch(path)) continue;

      return rule.copyWith(
        target: path.replaceAllMapped(regex, (m) {
          var out = rule.target;
          for (var i = 0; i <= m.groupCount; i++) {
            out = out.replaceAll('\$$i', m.group(i) ?? '');
          }
          return out;
        }),
      );
    }
    return null;
  }

  /// Looks up an account by name without leaking, through timing, whether it
  /// exists: verification always runs, against a dummy hash when unknown.
  Future<AuthUser?> _authenticate(String username, String password) async {
    AuthUser? match;
    for (final user in _config.users) {
      if (user.username == username) {
        match = user;
        break;
      }
    }

    if (match == null) {
      // Burn comparable work so a missing account is indistinguishable.
      await AuthCrypto.verifyPassword(
        password,
        'pbkdf2\$${AuthCrypto.iterations}\$AAAAAAAAAAAAAAAAAAAAAA==\$'
        'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
      );
      return null;
    }

    if (match.needsUpgrade) {
      // Config written before hashing existed; compare the carried plaintext
      // in constant time until the controller rewrites it.
      return AuthCrypto.constantTimeEquals(password, match.legacyPassword)
          ? match
          : null;
    }

    return await AuthCrypto.verifyPassword(password, match.passwordHash)
        ? match
        : null;
  }

  /// The signed-in account for this request, if any.
  AuthUser? _sessionUser(HttpRequest request) {
    final session = _sessions.verify(_cookie(request, _sessionCookie));
    if (session == null) return null;
    for (final user in _config.users) {
      if (user.username == session.username) return user;
    }
    return null;
  }

  Session? _session(HttpRequest request) =>
      _sessions.verify(_cookie(request, _sessionCookie));

  static const String _sessionCookie = 'hs_session';

  String? _cookie(HttpRequest request, String name) {
    for (final cookie in request.cookies) {
      if (cookie.name == name) return cookie.value;
    }
    return null;
  }

  Future<void> _enforceBasicAuth(HttpRequest request) async {
    if (!_config.basicAuthEnabled || _config.users.isEmpty) return;

    // A signed-in browser session also satisfies site-wide auth.
    if (_sessionUser(request) != null) return;

    final header = _header(request, HttpHeaders.authorizationHeader);
    if (header != null && header.toLowerCase().startsWith('basic ')) {
      try {
        final decoded = utf8.decode(base64Decode(header.substring(6).trim()));
        final split = decoded.indexOf(':');
        if (split > 0) {
          final username = decoded.substring(0, split);
          final password = decoded.substring(split + 1);

          final fingerprint = _sessions.credentialFingerprint(
            username,
            password,
          );
          final cachedUntil = _basicAuthCache[fingerprint];
          if (cachedUntil != null) {
            if (DateTime.now().isBefore(cachedUntil)) return;
            _basicAuthCache.remove(fingerprint);
          }

          final user = await _authenticate(username, password);
          if (user != null) {
            if (_basicAuthCache.length > 64) _basicAuthCache.clear();
            _basicAuthCache[fingerprint] = DateTime.now().add(
              _basicAuthCacheTtl,
            );
            return;
          }
        }
      } catch (_) {
        // Malformed credentials are treated as a failed attempt.
      }
    }

    request.response.headers.set(
      HttpHeaders.wwwAuthenticateHeader,
      'Basic realm="${_config.authRealm}", charset="UTF-8"',
    );
    throw const _HttpFailure(
      HttpStatus.unauthorized,
      'Authentication Required',
      'Valid credentials are required to access this resource.',
    );
  }

  // ---------------------------------------------------------------------
  // Internal endpoints
  // ---------------------------------------------------------------------

  Future<int> _handleInternal(
    HttpRequest request,
    String path,
    String remoteIp,
  ) async {
    if (path == '$kReservedPrefix/login') {
      return _handleLogin(request, remoteIp);
    }

    if (path == '$kReservedPrefix/logout') {
      return _handleLogout(request);
    }

    if (path == '$kReservedPrefix/status') {
      return _handleStatus(request);
    }

    if (path == '$kReservedPrefix/reload') {
      if (!_config.liveReload) {
        throw const _HttpFailure(
          HttpStatus.notFound,
          'Not Found',
          'Live reload is disabled.',
        );
      }
      final token = await _liveReloadToken();
      return _writeText(request, token, ContentType.text, noStore: true);
    }

    if (path.startsWith('$kReservedPrefix/manage')) {
      return _handleManage(
        request,
        path.substring('$kReservedPrefix/manage'.length),
      );
    }

    if (path.startsWith('$kReservedPrefix/admin')) {
      return _handleAdminApi(
        request,
        path.substring('$kReservedPrefix/admin'.length),
      );
    }

    throw const _HttpFailure(
      HttpStatus.notFound,
      'Not Found',
      'Unknown internal endpoint.',
    );
  }

  /// A live description of what this server allows the caller, right now.
  ///
  /// The starter page renders its "who may change files" section from this, so
  /// changing the mode in the app shows up in an already-open browser without
  /// the file on disk being rewritten. That is what keeps the feature clear of
  /// any page the user brings of their own.
  ///
  /// It reports nothing a generated index does not already reveal, names no
  /// path on the device and carries no secret, and it sits behind whatever
  /// site-wide authentication is configured because every internal endpoint is
  /// routed after [_enforceBasicAuth].
  Future<int> _handleStatus(HttpRequest request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      request.response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
      throw const _HttpFailure(
        HttpStatus.methodNotAllowed,
        'Method Not Allowed',
        'The status endpoint answers GET and HEAD.',
      );
    }

    final user = _sessionUser(request);
    final canUpload = switch (_config.uploadAccess) {
      UploadAccess.viewOnly => false,
      UploadAccess.anonymous => true,
      UploadAccess.authenticated => user?.canUpload ?? false,
    };

    // The published folder is described only when the server would list it
    // anyway: turning listings off is a decision about who may enumerate
    // files, and this endpoint must not quietly undo it.
    var listable = _config.directoryListing;
    var truncated = false;
    var entries = const <DirEntryInfo>[];
    if (listable) {
      try {
        final scan = await _readDirectory(
          Directory(_config.documentRoot),
          hideReservedPrefix: true,
          limit: 200,
        );
        entries = scan.entries;
        truncated = scan.truncated;
        entries.sort((a, b) {
          if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      } catch (_) {
        // An unreadable or missing root is reported as "cannot be listed"
        // rather than failing a request whose whole job is to describe state.
        listable = false;
      }
    }

    return _writeJson(request, {
      'ok': true,
      'server': _config.serverHeader,
      'sharing': {
        'mode': _config.uploadAccess.name,
        'label': _config.uploadAccess.label,
        'canUpload': canUpload,
        'canManage': _mayManage(request),
        'manageGranted': _config.manageGranted,
        'signedInAs': user?.username,
        'loginPath': _config.uploadAccess == UploadAccess.authenticated
            ? '$kReservedPrefix/login'
            : null,
        'logoutPath': user == null ? null : '$kReservedPrefix/logout',
        'maxUploadMb': _config.maxUploadMb,
      },
      'features': {
        'directoryListing': _config.directoryListing,
        'ranges': _config.rangeRequests,
        'gzip': _config.gzipEnabled,
        'etag': _config.etagEnabled,
        'accounts': _config.users.length,
        'liveReload': _config.liveReload,
        'cors': _config.corsEnabled,
        'adminApi': _config.adminApiEnabled,
        'spaFallback': _config.spaFallback,
        'tls': _config.tlsEnabled,
      },
      'theme': {'accent': _config.accentHex, 'accent2': _config.accent2Hex},
      'root': {
        'listable': listable,
        'truncated': truncated,
        'entries': [
          for (final e in entries)
            {
              'name': e.name,
              'dir': e.isDir,
              'size': e.isDir ? null : e.size,
              'modified': e.modified.toIso8601String(),
            },
        ],
      },
    });
  }

  /// Renders the sign-in page (GET) and validates credentials (POST).
  ///
  /// Every failure looks the same to the client and is counted per address,
  /// so guessing is both uninformative and rate limited.
  Future<int> _handleLogin(HttpRequest request, String remoteIp) async {
    if (_config.uploadAccess != UploadAccess.authenticated) {
      throw const _HttpFailure(
        HttpStatus.notFound,
        'Not Found',
        'Sign-in is not enabled on this server.',
      );
    }

    final next = _safeRedirectTarget(request.uri.queryParameters['next']);
    final action = '$kReservedPrefix/login?next=${Uri.encodeComponent(next)}';

    Future<int> renderForm(String? error, int status) {
      request.response.statusCode = status;
      return _writeText(
        request,
        HtmlTemplates.loginPage(
          action: action,
          serverName: _config.serverHeader,
          error: error,
          accent: _config.accentHex,
          accent2: _config.accent2Hex,
          nonce: _applyGeneratedPageCsp(request.response),
        ),
        ContentType.html,
        noStore: true,
      );
    }

    String? lockMessage() {
      final locked = _loginThrottle.lockRemaining(remoteIp);
      if (locked == null) return null;
      final minutes = locked.inMinutes + 1;
      return 'Too many attempts. Try again in $minutes minute'
          '${minutes == 1 ? '' : 's'}.';
    }

    if (request.method == 'GET') {
      return renderForm(lockMessage(), HttpStatus.ok);
    }

    if (request.method != 'POST') {
      request.response.headers.set(HttpHeaders.allowHeader, 'GET, POST');
      throw const _HttpFailure(
        HttpStatus.methodNotAllowed,
        'Method Not Allowed',
        'Sign in with GET or POST.',
      );
    }

    final locked = lockMessage();
    if (locked != null) {
      return renderForm(locked, HttpStatus.tooManyRequests);
    }

    final form = await _readFormBody(request);
    final user = await _authenticate(
      form['username'] ?? '',
      form['password'] ?? '',
    );

    // Signing in is for anyone who can change something, which since
    // management arrived is no longer only the uploaders: an account that may
    // rename and delete but not upload still needs a session.
    if (user == null || !(user.canUpload || user.canManage)) {
      _loginThrottle.recordFailure(remoteIp);
      return renderForm(
        'Incorrect username or password.',
        HttpStatus.unauthorized,
      );
    }

    _loginThrottle.recordSuccess(remoteIp);
    _setSessionCookie(request, _sessions.issue(user.username));

    request.response
      ..statusCode = HttpStatus.seeOther
      ..headers.set(HttpHeaders.locationHeader, next);
    return 0;
  }

  Future<int> _handleLogout(HttpRequest request) async {
    _setSessionCookie(request, '', maxAge: 0);
    request.response
      ..statusCode = HttpStatus.seeOther
      ..headers.set(HttpHeaders.locationHeader, '/');
    return 0;
  }

  /// Writes the session cookie with the full set of hardening attributes.
  ///
  /// SameSite is written by hand because HttpOnly cookies from dart:io do not
  /// expose it; it is the primary CSRF defence.
  void _setSessionCookie(HttpRequest request, String value, {int? maxAge}) {
    final age = maxAge ?? _config.sessionHours * 3600;
    final parts = <String>[
      '$_sessionCookie=$value',
      'Path=/',
      'Max-Age=$age',
      'HttpOnly',
      'SameSite=Strict',
      if (_config.tlsEnabled) 'Secure',
    ];
    request.response.headers.add(HttpHeaders.setCookieHeader, parts.join('; '));
  }

  /// Only same-origin absolute paths may be a post-login destination, so this
  /// endpoint cannot be turned into an open redirect.
  ///
  /// Control characters are refused as well. They cannot inject a header past
  /// dart:io, which rejects them outright, but that rejection would come back
  /// as a 500 for what is really a malformed request.
  String _safeRedirectTarget(String? candidate) {
    if (candidate == null || candidate.isEmpty) return '/';
    if (!candidate.startsWith('/')) return '/';
    if (candidate.startsWith('//')) return '/';
    if (candidate.contains(r'\')) return '/';
    if (candidate.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return '/';
    return candidate;
  }

  /// Ceiling for an admin API request body, and for a file it reads back.
  static const int _adminBodyLimit = 8 * 1024 * 1024;

  /// Reads a request body into a string, refusing anything past [maxBytes].
  ///
  /// The cap is the point: without one a single request can ask the process
  /// to hold as much memory as the sender cares to send.
  Future<String> _readBody(HttpRequest request, int maxBytes) async {
    final builder = BytesBuilder();
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw const _HttpFailure(
          HttpStatus.requestEntityTooLarge,
          'Payload Too Large',
          'The request body is larger than this endpoint accepts.',
        );
      }
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  /// Parses an `application/x-www-form-urlencoded` body with a hard size cap.
  Future<Map<String, String>> _readFormBody(HttpRequest request) async {
    try {
      return Uri.splitQueryString(await _readBody(request, 16 * 1024));
    } on _HttpFailure {
      rethrow;
    } catch (_) {
      return const {};
    }
  }

  /// Token that changes whenever any file under the document root changes.
  Future<String> _liveReloadToken() async {
    final now = DateTime.now();
    if (now.difference(_reloadTokenAt) < _tokenTtl) return _reloadToken;

    // Added rather than hashed in sequence: a directory walk makes no promise
    // about the order it yields entries in, and an order-sensitive digest would
    // change between two polls that saw exactly the same files, reloading every
    // open browser forever.
    var digest = 0;
    var newest = 0;
    var count = 0;
    try {
      final root = Directory(_config.documentRoot);
      if (await root.exists()) {
        await for (final entity in root.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          if (++count > 5000) break; // Bound the walk on very large trees.
          final stat = await entity.stat();
          final modified = stat.modified.millisecondsSinceEpoch;
          if (modified > newest) newest = modified;
          digest = (digest + (modified ~/ 1000) + stat.size * 31) & 0x7FFFFFFF;
        }
      }
    } catch (_) {
      // A transient FS error must not break the poll loop.
    }

    _reloadToken = '$count-$digest-$newest';
    _reloadTokenAt = now;
    return _reloadToken;
  }

  Future<int> _handleAdminApi(HttpRequest request, String route) async {
    if (!_config.adminApiEnabled) {
      throw const _HttpFailure(
        HttpStatus.notFound,
        'Not Found',
        'The admin API is disabled.',
      );
    }

    final token =
        _header(request, 'x-admin-token') ??
        request.uri.queryParameters['token'] ??
        '';
    // Compared in constant time: a byte-by-byte comparison leaks how much of
    // the token is right through how long the answer takes, and the API this
    // guards can read and rewrite every published file.
    if (_config.adminToken.isEmpty ||
        !AuthCrypto.constantTimeEquals(token, _config.adminToken)) {
      throw const _HttpFailure(
        HttpStatus.unauthorized,
        'Unauthorized',
        'A valid admin token is required.',
      );
    }

    Map<String, dynamic> body = const {};
    if (request.method == 'POST') {
      final raw = await _readBody(request, _adminBodyLimit);
      if (raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) body = decoded;
        } on FormatException {
          throw const _HttpFailure(
            HttpStatus.badRequest,
            'Bad Request',
            'The request body is not a JSON object.',
          );
        }
      }
    }

    String argPath(String key) =>
        '${body[key] ?? request.uri.queryParameters[key] ?? ''}';

    switch (route) {
      case '/stats':
        return _writeJson(request, {
          'running': isRunning,
          'port': port,
          'documentRoot': _config.documentRoot,
          'totalRequests': _totalRequests,
          'totalBytesSent': _totalBytesSent,
          'errorCount': _errorCount,
          'activeConnections': _activeConnections,
        });

      case '/list':
        final dir = Directory(_safePath(argPath('path'), mustExist: true));
        final items = <Map<String, dynamic>>[];
        await for (final entity in dir.list(followLinks: false)) {
          final stat = await entity.stat();
          items.add({
            'name': p.basename(entity.path),
            'isDirectory': stat.type == FileSystemEntityType.directory,
            'size': stat.size,
            'modified': stat.modified.toIso8601String(),
          });
        }
        return _writeJson(request, {'path': argPath('path'), 'entries': items});

      case '/read':
        final file = File(_safePath(argPath('path'), mustExist: true));
        // Answered as one JSON string, so the whole file has to fit in memory
        // twice over. A phone will not survive being asked for a video.
        if (await file.length() > _adminBodyLimit) {
          throw const _HttpFailure(
            HttpStatus.requestEntityTooLarge,
            'File Too Large',
            'This endpoint reads text files up to 8 MB. Fetch larger files '
                'over HTTP instead.',
          );
        }
        try {
          return await _writeJson(request, {
            'path': argPath('path'),
            'content': await file.readAsString(),
          });
        } on FileSystemException {
          throw const _HttpFailure(
            HttpStatus.unsupportedMediaType,
            'Not Text',
            'This endpoint reads UTF-8 text. That file is not text.',
          );
        }

      case '/write':
        final file = File(_safePath(argPath('path')));
        await file.parent.create(recursive: true);
        await file.writeAsString('${body['content'] ?? ''}');
        return _writeJson(request, {'ok': true, 'path': argPath('path')});

      case '/mkdir':
        await Directory(_safePath(argPath('path'))).create(recursive: true);
        return _writeJson(request, {'ok': true, 'path': argPath('path')});

      case '/delete':
        final target = _safePath(argPath('path'), mustExist: true);
        final entity = FileSystemEntity.isDirectorySync(target)
            ? Directory(target) as FileSystemEntity
            : File(target);
        await entity.delete(recursive: true);
        return _writeJson(request, {'ok': true, 'path': argPath('path')});

      case '/rename':
        final from = _safePath(argPath('from'), mustExist: true);
        final to = _safePath(argPath('to'));
        final entity = FileSystemEntity.isDirectorySync(from)
            ? Directory(from) as FileSystemEntity
            : File(from);
        await entity.rename(to);
        return _writeJson(request, {'ok': true});

      default:
        throw const _HttpFailure(
          HttpStatus.notFound,
          'Not Found',
          'Unknown admin endpoint.',
        );
    }
  }

  // ---------------------------------------------------------------------
  // File management (rename / delete)
  // ---------------------------------------------------------------------

  /// Whether this caller may rename and delete published files.
  ///
  /// Where the grant lives depends on how the server is shared. A read-only
  /// server grants it to nobody. On a sign-in server the account's own right
  /// is the grant, and nothing else: an account can be given it and use it
  /// immediately, with no second switch to discover. On an open server there
  /// are no accounts to carry a right, so [ServerConfig.allowManage] is the
  /// whole decision.
  bool _mayManage(HttpRequest request) => switch (_config.uploadAccess) {
    UploadAccess.viewOnly => false,
    UploadAccess.anonymous => _config.allowManage,
    UploadAccess.authenticated => _sessionUser(request)?.canManage ?? false,
  };

  /// Renames or deletes one entry under the document root.
  ///
  /// Permission is settled before the body is read, exactly as uploads are,
  /// and the resolved target is re-checked against the root afterwards so a
  /// crafted path cannot reach outside the published folder.
  Future<int> _handleManage(HttpRequest request, String route) async {
    if (request.method != 'POST') {
      request.response.headers.set(HttpHeaders.allowHeader, 'POST');
      throw const _HttpFailure(
        HttpStatus.methodNotAllowed,
        'Method Not Allowed',
        'Rename and delete must be sent as POST.',
      );
    }

    switch (_config.uploadAccess) {
      case UploadAccess.viewOnly:
        throw const _HttpFailure(
          HttpStatus.forbidden,
          'Read Only',
          'This server is published read-only, so nothing can be changed.',
        );

      case UploadAccess.anonymous:
        // Nobody signs in here, so no account can carry the right and the
        // switch is the whole decision. Off, the endpoint does not exist.
        if (!_config.allowManage) {
          throw const _HttpFailure(
            HttpStatus.notFound,
            'Not Found',
            'File management is switched off on this server.',
          );
        }
        _refuseCrossSiteWrite(request);

      case UploadAccess.authenticated:
        final session = _session(request);
        final user = session == null ? null : _sessionUser(request);
        if (session == null || user == null || !user.canManage) {
          throw const _HttpFailure(
            HttpStatus.unauthorized,
            'Sign In Required',
            'Renaming and deleting need an account that holds the manage '
                'right.',
          );
        }
        // As with uploads, the cookie alone is not enough: the per-session
        // token must come with it so a cross-site post cannot delete files.
        final token =
            _header(request, 'x-csrf-token') ??
            request.uri.queryParameters['_csrf'];
        if (!_sessions.verifyCsrf(session, token)) {
          throw const _HttpFailure(
            HttpStatus.forbidden,
            'Invalid Request Token',
            'The request token was missing or stale. Reload the page and '
                'try again.',
          );
        }
    }

    final form = await _readFormBody(request);
    final requested = form['path'] ?? '';
    if (requested.trim().isEmpty) {
      throw const _HttpFailure(
        HttpStatus.badRequest,
        'Bad Request',
        'No target path was supplied.',
      );
    }

    final resolved = _safePath(requested, mustExist: true);
    if (p.equals(resolved, p.normalize(_config.documentRoot))) {
      throw const _HttpFailure(
        HttpStatus.forbidden,
        'Forbidden',
        'The published folder itself cannot be renamed or deleted.',
      );
    }

    final isDir =
        FileSystemEntity.typeSync(resolved, followLinks: false) ==
        FileSystemEntityType.directory;
    final entity = isDir
        ? Directory(resolved) as FileSystemEntity
        : File(resolved);

    switch (route) {
      case '/rename':
        final name = _bareName(form['name'] ?? '');
        if (name.isEmpty) {
          throw const _HttpFailure(
            HttpStatus.badRequest,
            'Bad Request',
            'A new name is required, and it cannot contain a path.',
          );
        }
        final destination = p.join(p.dirname(resolved), name);
        if (p.equals(destination, resolved)) break;
        if (FileSystemEntity.typeSync(destination, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw _HttpFailure(
            HttpStatus.conflict,
            'Name Taken',
            'Something called "$name" is already in this folder.',
          );
        }
        await entity.rename(destination);

      case '/delete':
        await entity.delete(recursive: isDir);

      default:
        throw const _HttpFailure(
          HttpStatus.notFound,
          'Not Found',
          'Unknown management endpoint.',
        );
    }

    // A browser form post lands back on the folder; a scripted call gets JSON.
    final accept = _header(request, HttpHeaders.acceptHeader) ?? '';
    if (accept.contains('text/html')) {
      request.response
        ..statusCode = HttpStatus.seeOther
        ..headers.set(
          HttpHeaders.locationHeader,
          _safeRedirectTarget(form['return']),
        );
      return 0;
    }
    return _writeJson(request, {'ok': true});
  }

  /// Refuses a write that a browser says came from another site.
  ///
  /// An open server asks for no credential, which also means there is no token
  /// to check and nothing to stop a page somebody else wrote from posting to
  /// this address out of a visitor's browser. Browsers label those requests,
  /// and this reads the label. A client that sends neither header is not a
  /// browser and is left alone: being scriptable is most of the point of
  /// publishing a server this way.
  ///
  /// Skipped when CORS names the origin explicitly, since that is the setting
  /// that exists to say which other sites may post here. A wildcard does not
  /// count: it is a decision about reading, not about writing.
  void _refuseCrossSiteWrite(HttpRequest request) {
    final origin = _header(request, 'origin');
    final allowed = _config.corsEnabled && _config.corsOrigin.trim() != '*'
        ? _config.corsOrigin.trim()
        : null;
    if (origin != null && allowed != null && origin == allowed) return;

    const refusal = _HttpFailure(
      HttpStatus.forbidden,
      'Cross-Site Request',
      'This request came from another site. Open the page this server '
          'publishes and try again from there.',
    );

    final site = _header(request, 'sec-fetch-site');
    if (site != null && site != 'same-origin' && site != 'none') {
      throw refusal;
    }

    // Ports are left out of the comparison: a tunnel rewrites the visible port
    // on the way through, so an origin of `https://x.example` reaches a server
    // whose Host header carries no port at all.
    if (origin == null || origin == 'null') return;
    final host = Uri.tryParse(origin)?.host.toLowerCase();
    if (host == null || host.isEmpty) throw refusal;
    if (host != request.headers.host?.toLowerCase()) throw refusal;
  }

  /// Reduces a client-supplied rename to a bare entry name.
  ///
  /// Any path syntax is stripped rather than honoured, so a rename can never
  /// double as a move out of the folder it started in.
  static String _bareName(String raw) {
    final base = p.basename(raw.replaceAll('\\', '/').trim()).trim();
    if (base.isEmpty || base == '.' || base == '..') return '';
    return base;
  }

  // ---------------------------------------------------------------------
  // Uploads
  // ---------------------------------------------------------------------

  Future<int> _handleUpload(HttpRequest request) async {
    // Write access is decided before a single byte of the body is read.
    switch (_config.uploadAccess) {
      case UploadAccess.viewOnly:
        throw const _HttpFailure(
          HttpStatus.forbidden,
          'Read Only',
          'This server is published read-only, so uploads are refused.',
        );

      case UploadAccess.authenticated:
        final session = _session(request);
        final user = session == null ? null : _sessionUser(request);
        if (session == null || user == null || !user.canUpload) {
          throw const _HttpFailure(
            HttpStatus.unauthorized,
            'Sign In Required',
            'Uploads on this server need an account with upload rights.',
          );
        }
        // A cookie alone must not authorise a write: the per-session form
        // token has to match too, so a cross-site form post cannot succeed.
        final token =
            _header(request, 'x-csrf-token') ??
            request.uri.queryParameters['_csrf'];
        if (!_sessions.verifyCsrf(session, token)) {
          throw const _HttpFailure(
            HttpStatus.forbidden,
            'Invalid Request Token',
            'The upload token was missing or stale. Reload the page and retry.',
          );
        }

      case UploadAccess.anonymous:
        _refuseCrossSiteWrite(request);
    }

    final contentType = request.headers.contentType;
    if (contentType == null ||
        !contentType.mimeType.startsWith('multipart/form-data')) {
      throw const _HttpFailure(
        HttpStatus.badRequest,
        'Bad Request',
        'Uploads must be sent as multipart/form-data.',
      );
    }

    final boundary = contentType.parameters['boundary'];
    if (boundary == null) {
      throw const _HttpFailure(
        HttpStatus.badRequest,
        'Bad Request',
        'The multipart boundary parameter is missing.',
      );
    }

    final maxBytes = _config.maxUploadMb * 1024 * 1024;
    final declared = request.contentLength;
    if (declared > 0 && declared > maxBytes) {
      throw _HttpFailure(
        HttpStatus.requestEntityTooLarge,
        'Payload Too Large',
        'Upload exceeds the ${_config.maxUploadMb} MB limit.',
      );
    }

    // The target directory is the request path itself, so the form rendered in
    // a directory listing uploads into the folder being viewed. Query
    // parameters arrive already decoded; the raw path does not.
    final requestedDir =
        request.uri.queryParameters['path'] ?? _decodePath(request.uri.path);
    final targetPath = _safePath(requestedDir);
    final targetDir = Directory(targetPath);
    if (!await targetDir.exists()) {
      // Posting to an existing file's URL is a client mistake, not a server
      // fault: report it rather than failing to mkdir over the file.
      if (await File(targetPath).exists()) {
        throw const _HttpFailure(
          HttpStatus.badRequest,
          'Bad Request',
          'The upload target must be a folder, not an existing file.',
        );
      }
      await targetDir.create(recursive: true);
    }

    final saved = <String>[];
    var totalRead = 0;

    final parts = MimeMultipartTransformer(boundary).bind(request);
    await for (final part in parts) {
      final disposition = part.headers['content-disposition'] ?? '';
      final match = RegExp(r'filename\s*=\s*"([^"]*)"').firstMatch(disposition);
      final rawName = match?.group(1) ?? '';
      if (rawName.isEmpty) {
        await part.drain<void>();
        continue;
      }

      // Strip any directory components a client may have supplied.
      final safeName = p.basename(rawName.replaceAll('\\', '/'));
      var target = File(p.join(targetDir.path, safeName));
      if (!_config.uploadOverwrite && await target.exists()) {
        target = File(
          p.join(targetDir.path, _uniqueName(targetDir.path, safeName)),
        );
      }

      final sink = target.openWrite();
      try {
        await for (final chunk in part) {
          totalRead += chunk.length;
          if (totalRead > maxBytes) {
            await sink.close();
            await target.delete().catchError((_) => target);
            throw _HttpFailure(
              HttpStatus.requestEntityTooLarge,
              'Payload Too Large',
              'Upload exceeds the ${_config.maxUploadMb} MB limit.',
            );
          }
          sink.add(chunk);
        }
        await sink.close();
        saved.add(p.basename(target.path));
      } catch (e) {
        await sink.close().catchError((_) {});
        if (e is _HttpFailure) rethrow;
        rethrow;
      }
    }

    if (saved.isEmpty) {
      throw const _HttpFailure(
        HttpStatus.badRequest,
        'Bad Request',
        'No files were present in the upload.',
      );
    }

    // Browsers posting the listing form expect to land back on the folder.
    final accept = _header(request, HttpHeaders.acceptHeader) ?? '';
    if (accept.contains('text/html')) {
      final back = requestedDir.endsWith('/') ? requestedDir : '$requestedDir/';
      request.response
        ..statusCode = HttpStatus.seeOther
        ..headers.set(HttpHeaders.locationHeader, back);
      return 0;
    }

    return _writeJson(request, {
      'ok': true,
      'saved': saved,
      'bytes': totalRead,
    }, status: HttpStatus.created);
  }

  String _uniqueName(String dir, String name) {
    final stem = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    for (var i = 1; i <= 999; i++) {
      final candidate = '$stem($i)$ext';
      if (!File(p.join(dir, candidate)).existsSync()) return candidate;
    }
    // A thousand copies of one name is not a folder anyone is still curating.
    throw const _HttpFailure(
      HttpStatus.conflict,
      'Too Many Copies',
      'This folder already holds too many files under that name.',
    );
  }

  // ---------------------------------------------------------------------
  // Static file serving
  // ---------------------------------------------------------------------

  Future<int> _serveStatic(HttpRequest request) async {
    final urlPath = _decodePath(request.uri.path);

    if (!_config.showHiddenFiles && _hasHiddenSegment(urlPath)) {
      throw const _HttpFailure(
        HttpStatus.forbidden,
        'Forbidden',
        'Access to hidden files is disabled.',
      );
    }

    final resolved = _safePath(urlPath);
    final type = FileSystemEntity.typeSync(resolved, followLinks: false);

    if (type == FileSystemEntityType.directory) {
      // Directory URLs must end in a slash so relative links resolve correctly.
      if (!request.uri.path.endsWith('/')) {
        request.response
          ..statusCode = HttpStatus.movedPermanently
          ..headers.set(HttpHeaders.locationHeader, '${request.uri.path}/');
        return 0;
      }

      for (final indexName in _config.indexFiles) {
        final candidate = p.join(resolved, indexName.trim());
        if (_isRealFile(candidate)) {
          return _sendFile(request, File(candidate));
        }
      }

      if (_config.directoryListing) {
        return _sendDirectoryListing(request, Directory(resolved), urlPath);
      }

      throw const _HttpFailure(
        HttpStatus.forbidden,
        'Directory Listing Denied',
        'This folder has no index file and listing is disabled.',
      );
    }

    if (type == FileSystemEntityType.file) {
      return _sendFile(request, File(resolved));
    }

    // A browser asks every origin for /favicon.ico whether or not a page ever
    // mentions one. With nothing to answer, the first visit to any site logs a
    // 404 and bumps the error counter for a file nobody requested, so the app's
    // own mark stands in. A favicon the site ships is a real file and was
    // already served above.
    if (!staticOnly && _isFaviconPath(urlPath)) {
      return _sendDefaultFavicon(request);
    }

    // Single-page-app mode rewrites unknown paths to the root index document.
    if (_config.spaFallback && _wantsDocument(request, urlPath)) {
      for (final indexName in _config.indexFiles) {
        final fallback = p.join(_config.documentRoot, indexName.trim());
        if (_isRealFile(fallback)) {
          return _sendFile(request, File(fallback));
        }
      }
    }

    throw _HttpFailure(
      HttpStatus.notFound,
      'Not Found',
      'The requested URL ${request.uri.path} was not found on this server.',
    );
  }

  /// A file, and not a link standing in for one.
  ///
  /// Links are followed nowhere in the request path: resolving one would serve
  /// whatever it points at, and nothing says that has to be inside the
  /// published folder.
  static bool _isRealFile(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.file;

  static bool _isFaviconPath(String urlPath) =>
      urlPath == '/favicon.ico' || urlPath == '/favicon.ico/';

  /// Answers a favicon request with the built-in mark.
  ///
  /// Cached for a day so a browser stops asking, which is the difference
  /// between one log line per site and one per visit.
  Future<int> _sendDefaultFavicon(HttpRequest request) async {
    final bytes = HtmlTemplates.faviconIco;
    final response = request.response;
    response.headers.contentType = ContentType('image', 'x-icon');
    // Already PNG-compressed inside the container, so gzip would only add
    // bytes and CPU.
    response.headers.set(
      HttpHeaders.cacheControlHeader,
      'public, max-age=86400',
    );
    response.contentLength = bytes.length;
    if (request.method == 'HEAD') return 0;
    response.add(bytes);
    return bytes.length;
  }

  /// Whether an unmatched request is asking for a page rather than an asset.
  ///
  /// The SPA fallback exists so client-side routes resolve, not so a missing
  /// script is answered with a page of HTML. That trades a clear 404 in the
  /// network panel for a syntax error in the console, and is the usual way this
  /// setting collides with a site somebody brought themselves.
  bool _wantsDocument(HttpRequest request, String urlPath) {
    final accept = _header(request, HttpHeaders.acceptHeader) ?? '';
    if (accept.contains('text/html')) {
      return !staticOnly || p.extension(urlPath).isEmpty;
    }
    // A bare `*/*`, which is what a script tag, a fetch or curl sends, counts
    // as a page request only while the path does not name a file.
    if (accept.isEmpty || accept.contains('*/*')) {
      return p.extension(urlPath).isEmpty;
    }
    return false;
  }

  /// Renders the auto-index, honouring Apache's sort parameters (`?C=` column,
  /// `?O=` order), IndexIgnore patterns and the optional README footer.
  Future<int> _sendDirectoryListing(
    HttpRequest request,
    Directory dir,
    String urlPath,
  ) async {
    final entries = (await _readDirectory(
      dir,
      hideReservedPrefix: urlPath == '/',
    )).entries;

    final column = request.uri.queryParameters['C'] ?? 'N';
    final descending = (request.uri.queryParameters['O'] ?? 'A') == 'D';

    entries.sort((a, b) {
      // Folders lead regardless of the active column, as Apache does.
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      final int result;
      switch (column) {
        case 'S':
          result = a.size.compareTo(b.size);
        case 'M':
          result = a.modified.compareTo(b.modified);
        default:
          result = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      return descending ? -result : result;
    });

    // Optional README appended below the table, Apache's ReadmeName. Reduced
    // to a bare name first: the setting names a file in the folder being
    // listed, and a path in it would read from somewhere else entirely.
    String? readmeHtml;
    final readmeName = p.basename(_config.indexReadme.trim());
    if (readmeName.isNotEmpty && readmeName != '.' && readmeName != '..') {
      final readme = File(p.join(dir.path, readmeName));
      if (await readme.exists()) {
        try {
          final raw = await readme.readAsString();
          readmeHtml = HtmlTemplates.renderReadme(
            raw,
            isHtml: readmeName.toLowerCase().endsWith('.html'),
          );
        } catch (_) {
          // An unreadable README simply is not shown.
        }
      }
    }

    final session = _session(request);
    final user = session == null ? null : _sessionUser(request);
    final canUpload = switch (_config.uploadAccess) {
      UploadAccess.viewOnly => false,
      UploadAccess.anonymous => true,
      UploadAccess.authenticated => user != null && user.canUpload,
    };

    final html = HtmlTemplates.directoryListing(
      urlPath: urlPath.endsWith('/') ? urlPath : '$urlPath/',
      entries: entries,
      serverName: _config.serverHeader,
      uploadAccess: _config.uploadAccess,
      canUpload: canUpload,
      canManage: _mayManage(request),
      managePath: '$kReservedPrefix/manage',
      signedInAs: user?.username,
      csrfToken: session == null ? null : _sessions.csrfToken(session),
      showParent: _config.indexShowParent,
      sortColumn: column,
      sortDescending: descending,
      readmeHtml: readmeHtml,
      loginPath: '$kReservedPrefix/login',
      logoutPath: '$kReservedPrefix/logout',
      accent: _config.accentHex,
      accent2: _config.accent2Hex,
      nonce: _applyGeneratedPageCsp(request.response),
    );

    return _writeText(request, html, ContentType.html, noStore: true);
  }

  /// Reads one directory into index rows, applying the visibility rules that
  /// the rendered listing and the status endpoint both have to obey.
  ///
  /// [limit] stops the walk early and says that it did, which the status
  /// endpoint wants and a rendered index does not.
  Future<({List<DirEntryInfo> entries, bool truncated})> _readDirectory(
    Directory dir, {
    bool hideReservedPrefix = false,
    int? limit,
  }) async {
    final entries = <DirEntryInfo>[];
    var truncated = false;

    await for (final entity in dir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (!_config.showHiddenFiles && name.startsWith('.')) continue;
      // A real folder sitting on the reserved prefix can never be reached over
      // HTTP, so listing it would only offer a link that answers 404.
      if (hideReservedPrefix && '/$name' == kReservedPrefix) continue;
      if (_isIndexIgnored(name)) continue;
      if (limit != null && entries.length >= limit) {
        truncated = true;
        break;
      }
      try {
        final stat = await entity.stat();
        entries.add(
          DirEntryInfo(
            name: name,
            isDir: stat.type == FileSystemEntityType.directory,
            size: stat.size,
            modified: stat.modified,
          ),
        );
      } catch (_) {
        // Deleted or made unreadable between the listing and the stat. One
        // missing row is better than failing the whole page with a 500.
        continue;
      }
    }

    return (entries: entries, truncated: truncated);
  }

  /// Access-log form of a URI with credential-bearing parameters masked, so
  /// tokens never end up in an exported log.
  String _redactedPath(Uri uri) {
    const sensitive = {'token', '_csrf', 'password', 'pass', 'key'};
    if (!uri.queryParameters.keys.any(sensitive.contains)) {
      return uri.toString();
    }
    final masked = <String, String>{
      for (final entry in uri.queryParameters.entries)
        entry.key: sensitive.contains(entry.key) ? 'REDACTED' : entry.value,
    };
    return uri.replace(queryParameters: masked).toString();
  }

  /// Compiled IndexIgnore wildcards, built once per pattern rather than once
  /// per name in every listing.
  final Map<String, RegExp> _globCache = {};

  /// Apache-style IndexIgnore matching: exact names or `*` wildcards.
  bool _isIndexIgnored(String name) {
    for (final raw in _config.indexIgnore) {
      final pattern = raw.trim();
      if (pattern.isEmpty) continue;
      if (pattern == name) return true;
      if (pattern.contains('*')) {
        final regex = _globCache.putIfAbsent(
          pattern,
          () => RegExp(
            '^${pattern.split('*').map(RegExp.escape).join('.*')}\$',
            caseSensitive: false,
          ),
        );
        if (regex.hasMatch(name)) return true;
      }
    }
    return false;
  }

  Future<int> _sendFile(HttpRequest request, File file) async {
    final stat = await file.stat();
    final response = request.response;
    final mimeType = _mimeFor(file.path);
    final isHtml = mimeType.startsWith('text/html');
    final declaredCharset = isHtml ? await _declaredCharset(file) : null;

    // HTML gets the live-reload poller spliced in, which changes the body, so
    // such responses are served fresh rather than from a validator. A document
    // that declares a character set other than UTF-8 is left strictly alone:
    // re-encoding it to splice a script in would be a good way to turn
    // somebody's page into mojibake.
    final injecting =
        isHtml &&
        _config.liveReload &&
        (declaredCharset == null || _isUtf8Name(declaredCharset));

    if (!injecting) {
      final etag =
          '"${stat.size.toRadixString(16)}-'
          '${stat.modified.millisecondsSinceEpoch.toRadixString(16)}"';

      if (_config.etagEnabled) {
        response.headers.set(HttpHeaders.etagHeader, etag);
        final ifNoneMatch = _header(request, HttpHeaders.ifNoneMatchHeader);
        if (ifNoneMatch != null &&
            ifNoneMatch.split(',').map((e) => e.trim()).contains(etag)) {
          response.statusCode = HttpStatus.notModified;
          return 0;
        }
      }

      if (_config.cacheHeadersEnabled) {
        response.headers.set(
          HttpHeaders.lastModifiedHeader,
          HttpDate.format(stat.modified),
        );
        final ifModifiedSince = request.headers.ifModifiedSince;
        if (ifModifiedSince != null &&
            !stat.modified.toUtc().isAfter(
              ifModifiedSince.toUtc().add(const Duration(seconds: 1)),
            )) {
          response.statusCode = HttpStatus.notModified;
          return 0;
        }
        response.headers.set(
          HttpHeaders.cacheControlHeader,
          _config.cacheMaxAgeSeconds > 0
              ? 'public, max-age=${_config.cacheMaxAgeSeconds}'
              : 'no-cache',
        );
      } else {
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      }
    } else {
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    }

    response.headers.contentType = _contentTypeFor(
      mimeType,
      declared: declaredCharset,
    );

    if (injecting) {
      final bytes = await file.readAsBytes();
      String? body;
      try {
        body = utf8.decode(bytes);
      } catch (_) {
        // Undeclared, and not UTF-8 after all. Splicing text into it would
        // corrupt the document, so it goes out byte for byte and simply does
        // not auto-refresh.
        body = null;
      }

      if (body == null) {
        response.contentLength = bytes.length;
        if (request.method == 'HEAD') return 0;
        response.add(bytes);
        return bytes.length;
      }

      return _writeBytes(
        request,
        utf8.encode(_withReloadPoller(body)),
        allowGzip: true,
      );
    }

    // Byte ranges keep media seekable without buffering the whole file.
    if (_config.rangeRequests) {
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      final rangeHeader = _header(request, HttpHeaders.rangeHeader);
      if (rangeHeader != null) {
        final range = _parseRange(rangeHeader, stat.size);
        if (range == null) {
          response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${stat.size}',
            );
          return 0;
        }
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes ${range.start}-${range.end}/${stat.size}',
          )
          ..contentLength = range.length;

        if (request.method == 'HEAD') return 0;
        await response.addStream(file.openRead(range.start, range.end + 1));
        return range.length;
      }
    }

    final compressible =
        _config.gzipEnabled &&
        stat.size >= _config.gzipMinBytes &&
        stat.size <= 8 * 1024 * 1024 &&
        _isCompressible(mimeType) &&
        _acceptsGzip(request);

    if (compressible) {
      return _writeBytes(request, await file.readAsBytes(), allowGzip: true);
    }

    response.contentLength = stat.size;
    if (request.method == 'HEAD') return 0;
    await response.addStream(file.openRead());
    return stat.size;
  }

  static final RegExp _closingBody = RegExp(
    r'</body\s*>',
    caseSensitive: false,
  );

  /// Splices the live-reload poller into a document.
  ///
  /// The closing tag is matched case-insensitively and the last one wins,
  /// because a page this server did not write may spell it `</BODY>`, may
  /// mention the string inside a script, or may not have one at all. A document
  /// already carrying the poller is returned untouched.
  static String _withReloadPoller(String body) {
    if (body.contains(HtmlTemplates.liveReloadMarker)) return body;

    int? at;
    for (final match in _closingBody.allMatches(body)) {
      at = match.start;
    }
    return at == null
        ? body + HtmlTemplates.liveReloadSnippet
        : body.replaceRange(at, at, HtmlTemplates.liveReloadSnippet);
  }

  // ---------------------------------------------------------------------
  // Response writers
  // ---------------------------------------------------------------------

  Future<int> _writeBytes(
    HttpRequest request,
    List<int> data, {
    bool allowGzip = false,
  }) async {
    final response = request.response;
    var payload = data is Uint8List ? data : Uint8List.fromList(data);

    if (allowGzip &&
        _config.gzipEnabled &&
        payload.length >= _config.gzipMinBytes &&
        _acceptsGzip(request)) {
      payload = Uint8List.fromList(gzip.encode(payload));
      response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      response.headers.set(HttpHeaders.varyHeader, 'Accept-Encoding');
    }

    response.contentLength = payload.length;
    if (request.method == 'HEAD') return 0;
    response.add(payload);
    return payload.length;
  }

  Future<int> _writeText(
    HttpRequest request,
    String body,
    ContentType type, {
    bool noStore = false,
  }) async {
    final response = request.response;
    response.headers.contentType = ContentType(
      type.primaryType,
      type.subType,
      charset: _config.defaultCharset,
    );
    if (noStore) {
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    }
    return _writeBytes(request, utf8.encode(body), allowGzip: true);
  }

  Future<int> _writeJson(
    HttpRequest request,
    Map<String, dynamic> body, {
    int status = HttpStatus.ok,
  }) async {
    request.response.statusCode = status;
    return _writeText(
      request,
      jsonEncode(body),
      ContentType.json,
      noStore: true,
    );
  }

  Future<int> _sendError(
    HttpRequest request,
    int status,
    String title,
    String message,
  ) async {
    final response = request.response;
    if (response.connectionInfo == null) return 0;

    try {
      response.statusCode = status;

      // The internal endpoints answer scripts, not browsers: they report the
      // reason as data so a caller can show it, rather than making it parse a
      // rendered page. Ordinary 404s keep their document.
      if (_prefersJsonErrors(request)) {
        return await _writeJson(request, {
          'ok': false,
          'status': status,
          'error': title,
          'message': message,
        }, status: status);
      }

      final customPath = switch (status) {
        HttpStatus.notFound => _config.custom404,
        HttpStatus.forbidden => _config.custom403,
        _ => '',
      };

      // The nonce is minted before the page is chosen, because it has to be
      // in the markup. If a custom page wins, the header is taken back off:
      // a policy this strict would break somebody else's document.
      final nonce = _applyGeneratedPageCsp(response);
      final page = await HtmlTemplates.resolveErrorBody(
        customPath: customPath,
        documentRoot: _config.documentRoot,
        status: status,
        title: title,
        message: message,
        serverName: _config.serverHeader,
        accent: _config.accentHex,
        accent2: _config.accent2Hex,
        nonce: nonce,
      );
      if (!page.generated) {
        response.headers.removeAll('Content-Security-Policy');
      }
      return await _writeText(
        request,
        page.body,
        ContentType.html,
        noStore: true,
      );
    } catch (_) {
      // Headers were already committed; nothing further can be sent.
      return 0;
    }
  }

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  /// Whether a failure on this request should be reported as JSON.
  ///
  /// Limited to the reserved endpoints, and only when the caller is not asking
  /// for a document. The sign-in page is excluded because it is a real page
  /// that renders its own errors.
  bool _prefersJsonErrors(HttpRequest request) {
    final path = request.uri.path;
    if (!path.startsWith(kReservedPrefix)) return false;
    if (path.startsWith('$kReservedPrefix/login')) return false;
    final accept = _header(request, HttpHeaders.acceptHeader) ?? '';
    return !accept.contains('text/html');
  }

  /// One value for a request header, or null when it is absent.
  ///
  /// Not `HttpHeaders.value`, which throws the moment a header arrives twice.
  /// Any client can send `Accept:` twice, and doing so should not turn an
  /// ordinary request into a 500. The last value wins, which is what the typed
  /// accessors in dart:io do with a repeat.
  static String? _header(HttpRequest request, String name) {
    final values = request.headers[name];
    return (values == null || values.isEmpty) ? null : values.last;
  }

  bool _acceptsGzip(HttpRequest request) =>
      (_header(request, HttpHeaders.acceptEncodingHeader) ?? '')
          .toLowerCase()
          .contains('gzip');

  static const _compressibleTypes = {
    'text/',
    'application/json',
    'application/javascript',
    'application/xml',
    'application/xhtml+xml',
    'image/svg+xml',
    'application/manifest+json',
    'application/wasm',
  };

  bool _isCompressible(String mimeType) =>
      _compressibleTypes.any((t) => mimeType.startsWith(t));

  String _mimeFor(String filePath) {
    final ext = p.extension(filePath).replaceFirst('.', '').toLowerCase();
    final custom = _config.customMimeTypes[ext];
    if (custom != null && custom.isNotEmpty) return custom;
    return lookupMimeType(filePath) ?? 'application/octet-stream';
  }

  ContentType _contentTypeFor(String mimeType, {String? declared}) {
    final slash = mimeType.indexOf('/');
    if (slash < 0) return ContentType.binary;
    final primary = mimeType.substring(0, slash);
    final sub = mimeType.substring(slash + 1);
    final textual =
        primary == 'text' ||
        sub.contains('json') ||
        sub.contains('javascript') ||
        sub.contains('xml');
    return ContentType(
      primary,
      sub,
      // What the document says about itself wins: the header outranks a
      // `<meta charset>`, so overriding it is how a served page ends up
      // rendered as mojibake.
      charset: declared ?? (textual ? _config.defaultCharset : null),
    );
  }

  static bool _isUtf8Name(String charset) =>
      charset == 'utf-8' || charset == 'utf8';

  static final RegExp _metaCharset = RegExp(
    '<meta[^>]*?charset\\s*=\\s*["\']?\\s*([A-Za-z0-9_.:-]+)',
    caseSensitive: false,
  );

  /// The character set an HTML document declares for itself, if any.
  ///
  /// Only the head of the file is read; a declaration is required by the HTML
  /// spec to appear within the first 1024 bytes, and anything later would be
  /// too late for the parser anyway.
  Future<String?> _declaredCharset(File file) async {
    try {
      final head = <int>[];
      await for (final chunk in file.openRead(0, 1024)) {
        head.addAll(chunk);
      }
      final match = _metaCharset.firstMatch(
        latin1.decode(head, allowInvalid: true),
      );
      final charset = match?.group(1)?.toLowerCase();
      return (charset == null || charset.isEmpty) ? null : charset;
    } catch (_) {
      // Unreadable head: fall back to the configured default.
      return null;
    }
  }

  String _decodePath(String rawPath) {
    try {
      return Uri.decodeFull(rawPath);
    } catch (_) {
      throw const _HttpFailure(
        HttpStatus.badRequest,
        'Bad Request',
        'The request path could not be decoded.',
      );
    }
  }

  /// Names that begin with a dot but are meant to be fetched over HTTP.
  ///
  /// `.well-known` is the standard place for certificate challenges, app links
  /// and `security.txt`. Refusing it would break a real site and protect
  /// nothing, so the hidden-file rule steps around it.
  static const Set<String> _publicDotPaths = {'.well-known'};

  bool _hasHiddenSegment(String urlPath) => urlPath
      .split('/')
      .any(
        (s) =>
            s.startsWith('.') && s.length > 1 && !_publicDotPaths.contains(s),
      );

  /// Maps an already percent-decoded URL path onto the document root,
  /// refusing anything that escapes it.
  ///
  /// Callers must decode exactly once before calling: decoding here as well
  /// would make `%252e%252e` behave like `..`.
  String _safePath(String decodedPath, {bool mustExist = false}) {
    final root = p.normalize(_config.documentRoot);
    var relative = decodedPath;
    if (relative.startsWith('/')) relative = relative.substring(1);

    final joined = p.normalize(p.join(root, relative));
    if (joined != root && !p.isWithin(root, joined)) {
      throw const _HttpFailure(
        HttpStatus.forbidden,
        'Forbidden',
        'The requested path is outside the document root.',
      );
    }

    if (staticOnly) {
      var ancestor = root;
      for (final part in p.split(p.relative(joined, from: root))) {
        ancestor = p.join(ancestor, part);
        if (FileSystemEntity.typeSync(ancestor, followLinks: false) ==
            FileSystemEntityType.link) {
          throw const _HttpFailure(
            403,
            'Forbidden',
            'Symbolic links are disabled.',
          );
        }
      }
    }

    if (mustExist &&
        FileSystemEntity.typeSync(joined, followLinks: false) ==
            FileSystemEntityType.notFound) {
      throw const _HttpFailure(
        HttpStatus.notFound,
        'Not Found',
        'The requested path does not exist.',
      );
    }
    return joined;
  }

  /// Parses a single byte range; multi-range requests fall back to the whole file.
  _RangeSpec? _parseRange(String header, int fileLength) {
    if (!header.startsWith('bytes=') || fileLength == 0) return null;
    final spec = header.substring(6).split(',').first.trim();
    final dash = spec.indexOf('-');
    if (dash < 0) return null;

    final startText = spec.substring(0, dash).trim();
    final endText = spec.substring(dash + 1).trim();

    int start;
    int end;
    if (startText.isEmpty) {
      // Suffix form: the last N bytes.
      final suffix = int.tryParse(endText);
      if (suffix == null || suffix <= 0) return null;
      start = fileLength - suffix < 0 ? 0 : fileLength - suffix;
      end = fileLength - 1;
    } else {
      final parsedStart = int.tryParse(startText);
      if (parsedStart == null) return null;
      start = parsedStart;
      end = endText.isEmpty
          ? fileLength - 1
          : (int.tryParse(endText) ?? fileLength - 1);
    }

    if (end > fileLength - 1) end = fileLength - 1;
    if (start > end || start < 0) return null;
    return _RangeSpec(start, end);
  }
}
