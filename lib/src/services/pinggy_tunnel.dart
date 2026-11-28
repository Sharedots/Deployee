// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../core/failures.dart';
import '../models/tunnel_config.dart';

/// A tunnel could not be established, or died in a way worth reporting.
class TunnelException implements Exception {
  const TunnelException(this.message, {this.details, this.retryable = true});

  /// One line, written for the person holding the phone.
  final String message;

  /// The underlying fault in full, for the diagnostics view.
  final String? details;

  /// False when retrying cannot help: a rejected token, a misconfigured
  /// option. The controller stops instead of looping.
  final bool retryable;

  @override
  String toString() => message;
}

/// One live SSH tunnel to Pinggy.
///
/// Pinggy has no HTTP control API: a tunnel *is* an SSH connection, and
/// everything about it (the public addresses, whether the session
/// authenticated, how long it has left) is read back over that same
/// connection. What follows is the sequence Pinggy's own Go SDK performs,
/// reproduced in Dart so the app ships no native binary and works on any
/// Android device:
///
/// 1. **TCP to the edge on port 443.** Not 22. Pinggy speaks SSH on 443
///    precisely because that is the port that survives hotel Wi-Fi, captive
///    portals and mobile carriers.
/// 2. **SSH as `[token+]auth[+http][+force]`, password `nopass`.** The `auth`
///    keyword is not decoration: it tells Pinggy to offer password
///    authentication at all, which any client that cannot proceed without an
///    auth method, this one included, needs. The password itself is ignored;
///    `nopass` is what the official SDK sends.
/// 3. **`tcpip-forward` for `0.0.0.0:0`.** The reverse tunnel. Pinggy picks
///    the port and reports it back, and from then on every visitor arrives as
///    a `forwarded-tcpip` channel that gets spliced onto the local server.
/// 4. **`direct-tcpip` to `primaryHost:4`.** Answers with a small JSON map of
///    the control ports this particular tunnel was given.
/// 5. **Those ports, and the web debugger on `localhost:4300`.** Between them
///    they give the public URLs (`GET /urls`), whether the session
///    authenticated, and the greeting that states the session limit.
///
/// Every step after the forward is best-effort and separately guarded: a
/// tunnel that carries traffic is still a working tunnel even if Pinggy
/// changes how it reports its own metadata.
class PinggyTunnel {
  PinggyTunnel({
    required this.config,
    required this.localPort,
    this.onLog,
    this.force = false,
  });

  final TunnelConfig config;

  /// Port of the local HTTP server every visitor connection is spliced onto.
  final int localPort;

  /// Diagnostics sink. Never carries the token or the edge password.
  final void Function(String message)? onLog;

  /// Adds `+force`, which makes Pinggy drop an older tunnel holding the same
  /// token. Only meaningful with a token, and only wanted on a reconnect;
  /// otherwise a healthy tunnel would be torn down to replace itself.
  final bool force;

  /// SSH port. Fixed: Pinggy does not listen on 22.
  static const int edgePort = 443;

  /// Pinggy's per-tunnel web debugger, reachable only from inside the tunnel.
  static const int debuggerPort = 4300;

  /// The pseudo-host Pinggy answers its port map on. Not a real DNS name: it
  /// is resolved by Pinggy at the far end of a `direct-tcpip` channel.
  static const String portConfigHost = 'primaryHost';
  static const int portConfigPort = 4;

  /// The documented free-plan session length, used only when the server
  /// declines to state one itself.
  static const Duration anonymousLifetime = Duration(minutes: 60);

  SSHClient? _client;
  SSHSocket? _socket;
  SSHRemoteForward? _forward;
  SSHSession? _session;
  StreamSubscription<SSHForwardChannel>? _connections;
  StreamSubscription<Uint8List>? _stdout;
  final Set<Socket> _bridges = {};
  int _connectingBridges = 0;
  final List<String> _banner = [];
  String? _fingerprint;

  bool _closed = false;
  final Completer<Object?> _finished = Completer<Object?>();

  /// The zone every part of this tunnel runs in.
  ///
  /// dartssh2 starts a number of futures it never awaits, and on teardown some
  /// of them fail late with the transport already shut. Nothing there is the
  /// user's problem, but without a zone of its own it reaches the app's global
  /// error reporter and surfaces as a crash card the moment somebody stops the
  /// tunnel by hand. Anything caught here goes to the diagnostics log instead.
  late final Zone _zone = Zone.current.fork(
    specification: ZoneSpecification(
      handleUncaughtError: (self, parent, zone, error, stack) {
        _log('Ignored during teardown: ${summarizeFailure(error)}');
      },
    ),
  );

  /// Completes when the tunnel ends: with null on a clean close, or with the
  /// fault that killed it.
  Future<Object?> get finished => _finished.future;

  bool get isClosed => _closed;

  /// Everything Pinggy printed on the session channel, newest last.
  List<String> get banner => List.unmodifiable(_banner);

  // -----------------------------------------------------------------------
  // Bring-up
  // -----------------------------------------------------------------------

  /// Opens the tunnel and returns what Pinggy granted.
  ///
  /// Throws [TunnelException] on any failure, having already released
  /// whatever was half-built.
  Future<TunnelSession> connect({
    Duration timeout = const Duration(seconds: 30),
  }) => _zone.run(() => _connect(timeout));

  Future<TunnelSession> _connect(Duration timeout) async {
    final host = config.region.host;
    final startedAt = DateTime.now();

    try {
      _log('Connecting to $host:$edgePort');
      final socket = await SSHSocket.connect(host, edgePort, timeout: timeout);
      if (_closed) {
        await socket.close();
        throw const TunnelException('Tunnel stopped.');
      }
      _socket = socket;

      final client = SSHClient(
        _socket!,
        username: _username,
        // Pinggy ignores the password; what matters is that one is offered.
        onPasswordRequest: () => 'nopass',
        // Some edges answer keyboard-interactive instead. Same answer.
        onUserInfoRequest: (request) =>
            List<String>.filled(request.prompts.length, 'nopass'),
        onVerifyHostKey: (type, fingerprint) {
          final digest = utf8.decode(fingerprint);
          _fingerprint = '$type $digest';
          return digest == 'SHA256:nFd5rfJMGuZXvfeRzJ/BtT3TfksAxTWMajcrHRcI7AM';
        },
        // Mobile networks drop idle NAT entries within a couple of minutes;
        // this keeps the tunnel from quietly becoming a dead socket.
        keepAliveInterval: const Duration(seconds: 15),
        handshakeTimeout: timeout,
        authTimeout: timeout,
        printDebug: null,
      );
      _client = client;

      await client.authenticated.timeout(
        timeout,
        onTimeout: () => throw const TunnelException(
          'Pinggy accepted the connection but never finished signing in.',
        ),
      );
      _log('Authenticated as ${_redactedUsername()}');

      // The reverse forward, exactly as Pinggy's SDK asks for it: bind
      // address 0.0.0.0, port 0 so the server chooses. The bind address is not
      // cosmetic. Incoming channels are matched against the address that was
      // requested, so it has to be the one Pinggy echoes back.
      final forward = await client
          .forwardRemote(host: '0.0.0.0', port: null)
          .timeout(timeout);
      if (forward == null) {
        throw const TunnelException(
          'Pinggy refused to open a tunnel. It may be rate limiting this '
          'device, or the plan may already have a tunnel running.',
        );
      }
      _forward = forward;
      _log('Reverse forward bound on Pinggy port ${forward.port}');

      _connections = forward.connections.listen(
        _accept,
        onError: (Object error) => _log('Forward error: $error'),
        cancelOnError: false,
      );

      // The session channel enables the parts of Pinggy that are not plain
      // forwarding (the debugger, header manipulation, edge authentication)
      // and prints the greeting we fall back to for the addresses.
      await _openSession();

      // The banner streams in on the session channel and can land after the
      // metadata calls finish, so it is given a few seconds of its own before
      // the tunnel is written off as address-less.
      final metadata = await _readMetadata();
      var urls = metadata.urls;
      for (var wait = 0; urls.isEmpty && wait < 10; wait++) {
        urls = extractUrls(_banner);
        if (urls.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }

      if (urls.isEmpty) {
        throw const TunnelException(
          'The tunnel came up but Pinggy never reported a public address. '
          'This usually clears on a retry.',
        );
      }

      final authenticated = metadata.authenticated ?? !config.isAnonymous;
      final lifetime =
          parseLifetime([...metadata.greeting, ..._banner]) ??
          (authenticated ? null : anonymousLifetime);

      _log('Public address: ${urls.first}');
      // Once the tunnel is carrying traffic, a drop is the controller's
      // problem rather than this call's.
      unawaited(_watchForClosure());

      return TunnelSession(
        urls: urls,
        startedAt: startedAt,
        edgeHost: host,
        expiresAt: lifetime == null ? null : startedAt.add(lifetime),
        authenticated: authenticated,
        greeting: metadata.greeting.isNotEmpty ? metadata.greeting : _banner,
        hostKeyFingerprint: _fingerprint,
        assignedPort: forward.port,
      );
    } on TunnelException {
      await close();
      rethrow;
    } catch (error, stack) {
      await close();
      throw TunnelException(
        _describe(error, host),
        details: describeFailure(error, stack),
        retryable: !_isFatal(error),
      );
    }
  }

  String get _username => sshUsername(config, force: force);

  /// The SSH user field, which is how a Pinggy tunnel is configured.
  ///
  /// Order matters and matches the official SDK exactly: the token first when
  /// there is one, then `auth`, then the tunnel type, then `force`. `auth` is
  /// the part that looks like decoration and is not. It makes the server offer
  /// password authentication, without which a client that has to present some
  /// credential cannot get in at all.
  static String sshUsername(TunnelConfig config, {bool force = false}) {
    final token = config.token.trim();
    return <String>[
      if (token.isNotEmpty) token,
      'auth',
      'http',
      // Dropping an existing tunnel only means anything when a token
      // identifies which one to drop.
      if (force && token.isNotEmpty) 'force',
    ].join('+');
  }

  String _redactedUsername() =>
      config.isAnonymous ? _username : 'token+auth+http';

  /// Options handed to Pinggy as the session's remote command.
  ///
  /// This is Pinggy's configuration surface: the same strings the documented
  /// `ssh … free.pinggy.io "x:https b:user:pass"` form uses.
  String remoteCommand() {
    final parts = <String>[
      if (config.httpsOnly) 'x:https',
      if (config.forwardClientIp) 'x:xff',
      if (config.edgeAuthEnabled && config.edgeAuthValid)
        'b:${config.edgeAuthUser}:${config.edgeAuthPassword}',
    ];
    return parts.join(' ');
  }

  Future<void> _openSession() async {
    final command = remoteCommand();
    try {
      // No pseudo-terminal, deliberately. With one, Pinggy draws an
      // interactive console that redraws itself and is meant for a human eye;
      // without one it prints a handful of plain lines that can be read.
      final session = command.isEmpty
          ? await _client!.shell(pty: null)
          : await _client!.execute(command, pty: null);
      _session = session;
      _stdout = session.stdout.listen(
        (chunk) => _absorbBanner(chunk, _pendingOut),
        onError: (Object _) {},
        cancelOnError: false,
      );
      session.stderr.listen(
        (chunk) => _absorbBanner(chunk, _pendingErr),
        onError: (Object _) {},
      );
    } catch (error) {
      // A refused session costs the greeting and the edge options, not the
      // tunnel: forwarding is already running and URL discovery has another
      // route. Losing edge authentication would be worse, so that is fatal.
      if (config.edgeAuthEnabled && config.edgeAuthValid) {
        throw TunnelException(
          'Pinggy would not accept the edge password settings, so the tunnel '
          'was closed rather than published without them.',
          details: '$error',
        );
      }
      _log('Session channel unavailable: $error');
    }
  }

  final StringBuffer _pendingOut = StringBuffer();
  final StringBuffer _pendingErr = StringBuffer();

  /// Reassembles Pinggy's output into whole lines.
  ///
  /// Each stream keeps its own partial line: a chunk boundary can land in
  /// the middle of a URL, and running both through one buffer would splice
  /// together lines that never existed.
  void _absorbBanner(List<int> chunk, StringBuffer pending) {
    pending.write(utf8.decode(chunk, allowMalformed: true));
    final text = pending.toString();
    final lines = text.split(RegExp(r'\r\n|\n|\r'));
    pending
      ..clear()
      ..write(lines.removeLast());
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      _banner.add(trimmed);
      // Bounded: a tunnel left up for hours must not accumulate a log.
      if (_banner.length > 80) _banner.removeAt(0);
      _log('pinggy: $trimmed');
    }
  }

  // -----------------------------------------------------------------------
  // Splicing visitors onto the local server
  // -----------------------------------------------------------------------

  Future<void> _accept(SSHForwardChannel channel) async {
    if (_closed || _bridges.length + _connectingBridges >= 128) {
      _destroy(channel);
      return;
    }

    final Socket socket;
    _connectingBridges++;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        localPort,
        timeout: const Duration(seconds: 10),
      );
    } catch (_) {
      // The local server is down or has moved port. Refusing cleanly gives
      // the visitor an immediate reset instead of a hung request.
      _log('Refused a visitor: nothing listening on 127.0.0.1:$localPort');
      _destroy(channel);
      return;
    } finally {
      _connectingBridges--;
    }
    if (_closed) {
      socket.destroy();
      _destroy(channel);
      return;
    }

    socket.setOption(SocketOption.tcpNoDelay, true);
    _bridges.add(socket);
    final timer = Timer(const Duration(minutes: 2), () {
      socket.destroy();
      _destroy(channel);
    });
    unawaited(
      socket.done.then<void>(
        (_) {
          timer.cancel();
          _bridges.remove(socket);
        },
        onError: (Object _, StackTrace _) {
          timer.cancel();
          _bridges.remove(socket);
        },
      ),
    );

    // piped rather than hand-copied so both directions apply back pressure:
    // a phone serving a large file over a slow uplink must not buffer the
    // whole thing in memory.
    unawaited(
      channel.stream
          .cast<List<int>>()
          .pipe(socket)
          .catchError((Object _) {})
          .whenComplete(() => _bridges.remove(socket)),
    );
    unawaited(
      socket.cast<List<int>>().pipe(channel.sink).catchError((Object _) {}),
    );
  }

  // -----------------------------------------------------------------------
  // Reading the tunnel's own metadata
  // -----------------------------------------------------------------------

  Future<_TunnelMetadata> _readMetadata() async {
    final urls = <String>[];
    final greeting = <String>[];
    bool? authenticated;

    // The debugger's JSON is the stable answer, so it is tried first and
    // given a couple of goes: it comes up a beat after the forward does.
    for (var attempt = 0; attempt < 3 && urls.isEmpty; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
      try {
        urls.addAll(await _fetchUrls());
      } catch (error) {
        _log('URL lookup attempt ${attempt + 1} failed: $error');
      }
    }

    // The port map names the small services this tunnel was given. It is
    // where the session limit and the authenticated flag come from, and it is
    // entirely optional: an older Pinggy core does not answer at all.
    try {
      final ports = await _fetchPortConfig();
      if (ports != null) {
        final greetingPort = _asInt(ports['GreetingMsgTCP']);
        if (greetingPort != null && greetingPort > 0) {
          greeting.addAll(await _fetchGreeting(greetingPort));
        }
        final statusPort = _asInt(ports['StatusPort']);
        if (statusPort != null && statusPort > 0) {
          authenticated = await _fetchAuthenticated(statusPort);
        }
        // A last resort for the addresses, if the debugger stayed silent.
        final urlPort = _asInt(ports['UrlTcp']);
        if (urls.isEmpty && urlPort != null && urlPort > 0) {
          final raw = await _ask('localhost', urlPort);
          urls.addAll(
            extractUrls(utf8.decode(raw, allowMalformed: true).split('\n')),
          );
        }
      }
    } catch (error) {
      _log('Tunnel metadata unavailable: $error');
    }

    return _TunnelMetadata(
      urls: _rank(urls),
      greeting: greeting,
      authenticated: authenticated,
    );
  }

  /// `GET http://localhost:4300/urls` over a `direct-tcpip` channel.
  ///
  /// Pinggy's per-tunnel web debugger lives on the far end of the SSH
  /// connection, which is why this goes through a channel rather than a
  /// socket. It is the same call the official SDK makes, and unlike reading
  /// the banner it does not break when the wording changes.
  Future<List<String>> _fetchUrls() async {
    final raw = await _ask(
      'localhost',
      debuggerPort,
      send: ascii.encode(
        'GET /urls HTTP/1.1\r\n'
        'Host: localhost:$debuggerPort\r\n'
        'Accept: application/json\r\n'
        'Connection: close\r\n\r\n',
      ),
    );
    final body = _httpBody(utf8.decode(raw, allowMalformed: true));
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['urls'] is List) {
      return [
        for (final url in decoded['urls'] as List)
          if ('$url'.trim().isNotEmpty) '$url'.trim(),
      ];
    }
    throw const FormatException('no "urls" array in the debugger response');
  }

  Future<Map<String, dynamic>?> _fetchPortConfig() async {
    final raw = await _ask(
      portConfigHost,
      portConfigPort,
      send: ascii.encode('hello'),
    );
    final decoded = jsonDecode(utf8.decode(raw, allowMalformed: true));
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  Future<List<String>> _fetchGreeting(int port) async {
    final raw = await _ask('localhost', port);
    final decoded = jsonDecode(utf8.decode(raw, allowMalformed: true));
    if (decoded is Map && decoded['Msgs'] is List) {
      return [
        for (final msg in decoded['Msgs'] as List)
          if ('$msg'.trim().isNotEmpty) '$msg'.trim(),
      ];
    }
    return const [];
  }

  Future<bool?> _fetchAuthenticated(int port) async {
    final raw = await _ask('localhost', port, send: ascii.encode('hello'));
    final decoded = jsonDecode(utf8.decode(raw, allowMalformed: true));
    if (decoded is Map && decoded['Authenticated'] is bool) {
      return decoded['Authenticated'] as bool;
    }
    return null;
  }

  /// Opens a `direct-tcpip` channel to a service on Pinggy's side, optionally
  /// writes a request, and reads until the far end closes.
  Future<Uint8List> _ask(
    String host,
    int port, {
    List<int>? send,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final client = _client;
    if (client == null || _closed) {
      throw const TunnelException('The tunnel is no longer open.');
    }

    final channel = await client.forwardLocal(host, port).timeout(timeout);
    try {
      if (send != null) channel.sink.add(send);
      final builder = BytesBuilder();
      await channel.stream
          .forEach(builder.add)
          .timeout(timeout, onTimeout: () {});
      return builder.takeBytes();
    } finally {
      _destroy(channel);
    }
  }

  /// Drops a channel without caring whether the transport is still there.
  ///
  /// Tearing a channel down writes an EOF, which throws once the connection
  /// underneath has gone. That is the normal case here, not a fault.
  static void _destroy(SSHForwardChannel channel) {
    try {
      channel.destroy();
    } catch (_) {
      // The far end is already unreachable.
    }
  }

  // -----------------------------------------------------------------------
  // Health
  // -----------------------------------------------------------------------

  /// Fetches the public address from the outside and reports whether the
  /// round trip reached this device.
  ///
  /// A forward can be bound and a URL issued while nothing actually flows, and
  /// fetching the address from outside is the only way to tell the difference
  /// from here.
  ///
  /// No credentials are sent. Any HTTP answer at all counts as a pass, a 401
  /// from the edge password included, so there is nothing to prove by signing
  /// in and a password sent here would go out over a connection this call
  /// deliberately does not verify.
  static Future<bool> probe(
    String url, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 2)
      // The tunnel's certificate is Pinggy's, and a device with a stale trust
      // store must not be reported as a broken tunnel. Safe only because the
      // request carries nothing and the answer is read as a yes or a no.
      ..badCertificateCallback = (_, _, _) => true;
    try {
      final request = await client.headUrl(Uri.parse(url)).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, 'DePloyee-TunnelProbe');
      final response = await request.close().timeout(timeout);
      await response.drain<void>();
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _watchForClosure() async {
    final client = _client;
    if (client == null) return;
    Object? reason;
    try {
      await client.done;
    } catch (error) {
      reason = error;
    }
    if (!_finished.isCompleted) _finished.complete(reason);
  }

  // -----------------------------------------------------------------------
  // Teardown
  // -----------------------------------------------------------------------

  Future<void> close() => _zone.run(_close);

  /// How long the polite half of the teardown may take before it is dropped.
  ///
  /// Both steps under it ask the far end to tear something down, and a tunnel
  /// is most often closed precisely because that far end has stopped
  /// answering. Neither is worth making the user wait on, and the client is
  /// shut immediately afterwards regardless.
  static const Duration _teardownGrace = Duration(seconds: 2);

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;

    await _connections?.cancel();
    _connections = null;
    await _stdout?.cancel();
    _stdout = null;

    for (final socket in _bridges.toList()) {
      socket.destroy();
    }
    _bridges.clear();

    final client = _client;
    final session = _session;
    final forward = _forward;
    _session = null;
    _forward = null;

    // Both of these send to the far end after an asynchronous gap. Called and
    // forgotten, they resume once the client below has already shut the
    // transport, throw "Transport is closed" into a future nobody holds, and
    // reach the app's global error reporter as a crash the user did not cause.
    // Awaited here, the failure is ours to ignore. They are independent, so
    // they run together and the whole courtesy is over in one grace period.
    await _quietly(
      () => Future.wait<void>([
        // Through the channel rather than SSHSession.close(), which returns
        // void and drops the future that carries the failure.
        if (session != null) session.channel.close(),
        if (forward != null && client != null)
          client.cancelForwardRemote(forward),
      ]),
    );

    // Only the stream is left: cancelForwardRemote above already deregistered
    // the forward, so this sends nothing.
    try {
      forward?.close();
    } catch (_) {
      // Already gone.
    }

    try {
      client?.close();
    } catch (_) {
      // Already gone.
    }
    _client = null;

    await _quietly(() => _socket?.close());
    _socket = null;

    if (!_finished.isCompleted) _finished.complete(null);
  }

  /// Runs one teardown step, swallowing both its failure and its slowness.
  Future<void> _quietly(FutureOr<Object?> Function() step) async {
    try {
      await Future<Object?>.sync(step).timeout(_teardownGrace);
    } catch (_) {
      // A close that cannot complete has nothing left to close.
    }
  }

  void _log(String message) => onLog?.call(message);

  // -----------------------------------------------------------------------
  // Parsing helpers, kept static so they can be tested without a socket
  // -----------------------------------------------------------------------

  /// Addresses that appear in Pinggy's own banner but are not this tunnel.
  static const Set<String> _notATunnel = {
    'localhost',
    '127.0.0.1',
    'pinggy.io',
    'www.pinggy.io',
    'dashboard.pinggy.io',
    'docs.pinggy.io',
    'blog.pinggy.io',
  };

  static final RegExp _urlPattern = RegExp(
    r'(?:https?|tcp|tls)://[^\s<>"'
    "'"
    r',;)\]]+',
    caseSensitive: false,
  );

  /// Pulls the tunnel addresses out of arbitrary Pinggy output.
  ///
  /// Matched by scheme rather than by domain on purpose. Pinggy has issued
  /// free tunnels on `pinggy.link`, `pinggy-free.link` and `pinggy.online`
  /// at different times, and a regex naming any of them would quietly stop
  /// finding anything the next time that list changes.
  static List<String> extractUrls(Iterable<String> lines) {
    final found = <String>[];
    for (final line in lines) {
      for (final match in _urlPattern.allMatches(line)) {
        var url = match.group(0)!;
        // Trailing punctuation from prose around the address.
        url = url.replaceFirst(RegExp(r'[.,;:!]+$'), '');
        final host = Uri.tryParse(url)?.host.toLowerCase();
        if (host == null || host.isEmpty) continue;
        if (_notATunnel.contains(host)) continue;
        if (!found.contains(url)) found.add(url);
      }
    }
    return _rank(found);
  }

  /// HTTPS first, then HTTP, then anything else, each keeping its own order.
  static List<String> _rank(List<String> urls) {
    final unique = <String>[];
    for (final url in urls) {
      if (!unique.contains(url)) unique.add(url);
    }
    int weight(String url) {
      if (url.startsWith('https://')) return 0;
      if (url.startsWith('http://')) return 1;
      return 2;
    }

    final indexed = [for (var i = 0; i < unique.length; i++) (i, unique[i])]
      ..sort((a, b) {
        final byScheme = weight(a.$2).compareTo(weight(b.$2));
        return byScheme != 0 ? byScheme : a.$1.compareTo(b.$1);
      });
    return [for (final entry in indexed) entry.$2];
  }

  static final RegExp _lifetimePattern = RegExp(
    r'expire[sd]?\s+in\s+(\d+)\s*(second|minute|hour|day)s?',
    caseSensitive: false,
  );

  /// How long Pinggy says this session has, read from its own words.
  ///
  /// The free plan's hour is documented, but it is a number on someone else's
  /// pricing page: taking it from the greeting means the countdown stays
  /// honest if the plan ever changes, and the constant is only the fallback.
  static Duration? parseLifetime(Iterable<String> lines) {
    for (final line in lines) {
      final match = _lifetimePattern.firstMatch(line);
      if (match == null) continue;
      final value = int.tryParse(match.group(1)!);
      if (value == null || value <= 0) continue;
      switch (match.group(2)!.toLowerCase()) {
        case 'second':
          return Duration(seconds: value);
        case 'minute':
          return Duration(minutes: value);
        case 'hour':
          return Duration(hours: value);
        case 'day':
          return Duration(days: value);
      }
    }
    return null;
  }

  /// The body of an HTTP/1.1 response, de-chunked when it needs to be.
  static String _httpBody(String response) {
    final split = response.indexOf('\r\n\r\n');
    if (split < 0) {
      // No header block at all: take whatever looks like the JSON document.
      return _braceSlice(response);
    }
    final head = response.substring(0, split).toLowerCase();
    final body = response.substring(split + 4);
    if (!head.contains('transfer-encoding: chunked')) return body;

    final out = StringBuffer();
    var cursor = 0;
    while (cursor < body.length) {
      final lineEnd = body.indexOf('\r\n', cursor);
      if (lineEnd < 0) break;
      final size = int.tryParse(
        body.substring(cursor, lineEnd).split(';').first.trim(),
        radix: 16,
      );
      if (size == null || size <= 0) break;
      final start = lineEnd + 2;
      final end = start + size;
      if (end > body.length) {
        out.write(body.substring(start));
        break;
      }
      out.write(body.substring(start, end));
      cursor = end + 2;
    }
    final decoded = out.toString();
    return decoded.isEmpty ? _braceSlice(body) : decoded;
  }

  /// Last-ditch extraction of a JSON document from a noisy response.
  static String _braceSlice(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    return start >= 0 && end > start ? text.substring(start, end + 1) : text;
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  /// Whether retrying this failure could ever do any good.
  static bool _isFatal(Object error) =>
      error is SSHAuthFailError || error is SSHAuthAbortError;

  String _describe(Object error, String host) {
    if (error is SSHAuthFailError || error is SSHAuthAbortError) {
      return config.isAnonymous
          ? 'Pinggy refused the connection. Its free tunnels may be busy. '
                'Try again in a moment.'
          : 'Pinggy rejected the token. Check it under Public tunnel.';
    }
    if (error is SocketException) {
      return 'Could not reach $host on port $edgePort. Check that this device '
          'is online and that nothing is blocking outbound HTTPS.';
    }
    if (error is TimeoutException) {
      return 'Pinggy did not answer in time. The network may be slow or '
          'blocking the connection.';
    }
    if (error is SSHError) {
      return 'The SSH connection to $host failed: ${summarizeFailure(error)}';
    }
    return summarizeFailure(error);
  }
}

/// What could be learned about a tunnel from Pinggy's control services.
class _TunnelMetadata {
  const _TunnelMetadata({
    required this.urls,
    required this.greeting,
    required this.authenticated,
  });

  final List<String> urls;
  final List<String> greeting;

  /// Null when Pinggy did not say, which older cores do not.
  final bool? authenticated;
}
