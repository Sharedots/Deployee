// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Password hashing, session signing and login throttling.
///
/// Passwords are never stored or compared in the clear: each one is salted and
/// stretched with PBKDF2-HMAC-SHA256, and every secret comparison is
/// constant-time so a network attacker cannot recover bytes by timing.
class AuthCrypto {
  const AuthCrypto._();

  /// Cost factor. High enough to make offline guessing expensive, low enough
  /// that a login on a phone stays well under a second.
  static const int iterations = 120000;
  static const int _keyLength = 32;
  static const int _saltLength = 16;

  static final Random _random = Random.secure();

  static Uint8List randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  static String randomToken([int bytes = 32]) =>
      base64Url.encode(randomBytes(bytes)).replaceAll('=', '');

  /// PBKDF2-HMAC-SHA256.
  static Uint8List _pbkdf2(
    List<int> password,
    List<int> salt,
    int rounds,
    int keyLength,
  ) {
    final hmac = Hmac(sha256, password);
    final output = BytesBuilder();
    var block = 1;

    while (output.length < keyLength) {
      final blockIndex = Uint8List(4)
        ..[0] = (block >> 24) & 0xff
        ..[1] = (block >> 16) & 0xff
        ..[2] = (block >> 8) & 0xff
        ..[3] = block & 0xff;

      var u = Uint8List.fromList(hmac.convert([...salt, ...blockIndex]).bytes);
      final result = Uint8List.fromList(u);

      for (var i = 1; i < rounds; i++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < result.length; j++) {
          result[j] ^= u[j];
        }
      }

      output.add(result);
      block++;
    }

    return Uint8List.fromList(output.toBytes().sublist(0, keyLength));
  }

  /// Derives a hash off the main isolate so a login never janks the UI.
  static Future<String> hashPassword(String password, {String? salt}) async {
    final saltB64 = salt ?? base64.encode(randomBytes(_saltLength));
    final derived = await Isolate.run(() {
      return _pbkdf2(
        utf8.encode(password),
        base64.decode(saltB64),
        iterations,
        _keyLength,
      );
    });
    return 'pbkdf2\$$iterations\$$saltB64\$${base64.encode(derived)}';
  }

  /// Verifies [password] against a stored `pbkdf2$rounds$salt$hash` string.
  ///
  /// Always performs the full derivation, even for unknown users, so response
  /// time does not reveal whether an account exists.
  static Future<bool> verifyPassword(String password, String stored) async {
    final parts = stored.split(r'$');
    if (parts.length != 4 || parts[0] != 'pbkdf2') return false;

    final rounds = int.tryParse(parts[1]) ?? iterations;
    final saltB64 = parts[2];
    final expected = parts[3];

    try {
      final derived = await Isolate.run(() {
        return _pbkdf2(
          utf8.encode(password),
          base64.decode(saltB64),
          rounds,
          _keyLength,
        );
      });
      return constantTimeEquals(base64.encode(derived), expected);
    } catch (_) {
      return false;
    }
  }

  /// Length-independent, content constant-time string comparison.
  static bool constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    // Compare a fixed-size digest of each side so differing lengths cannot be
    // distinguished by how early the loop exits.
    final da = sha256.convert(aBytes).bytes;
    final db = sha256.convert(bBytes).bytes;
    var diff = 0;
    for (var i = 0; i < da.length; i++) {
      diff |= da[i] ^ db[i];
    }
    return diff == 0 && aBytes.length == bBytes.length;
  }

  static String hmacBase64(List<int> key, String message) => base64Url
      .encode(Hmac(sha256, key).convert(utf8.encode(message)).bytes)
      .replaceAll('=', '');
}

/// An authenticated browser session.
class Session {
  final String username;
  final DateTime expiresAt;
  final String nonce;

  const Session({
    required this.username,
    required this.expiresAt,
    required this.nonce,
  });

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Issues and validates the signed session cookies used by the upload flow.
///
/// The signing key is regenerated every time the server starts, so stopping
/// the server invalidates every outstanding session.
class SessionManager {
  SessionManager({this.lifetime = const Duration(hours: 8)})
    : _key = AuthCrypto.randomBytes(32);

  final Duration lifetime;
  final Uint8List _key;

  /// Creates `payload.signature`, url-safe and cookie-safe.
  String issue(String username) {
    final payload = base64Url
        .encode(
          utf8.encode(
            jsonEncode({
              'u': username,
              'e': DateTime.now().add(lifetime).millisecondsSinceEpoch,
              'n': AuthCrypto.randomToken(12),
            }),
          ),
        )
        .replaceAll('=', '');
    return '$payload.${AuthCrypto.hmacBase64(_key, payload)}';
  }

  /// Returns the session when the signature verifies and it has not expired.
  Session? verify(String? token) {
    if (token == null || token.isEmpty) return null;

    final dot = token.lastIndexOf('.');
    if (dot <= 0) return null;

    final payload = token.substring(0, dot);
    final signature = token.substring(dot + 1);
    if (!AuthCrypto.constantTimeEquals(
      signature,
      AuthCrypto.hmacBase64(_key, payload),
    )) {
      return null;
    }

    try {
      final padded = payload.padRight((payload.length + 3) ~/ 4 * 4, '=');
      final decoded =
          jsonDecode(utf8.decode(base64Url.decode(padded)))
              as Map<String, dynamic>;
      final session = Session(
        username: '${decoded['u']}',
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          (decoded['e'] as num).toInt(),
        ),
        nonce: '${decoded['n']}',
      );
      return session.isExpired ? null : session;
    } catch (_) {
      return null;
    }
  }

  /// Keyed fingerprint of a credential pair, used as a cache key so verified
  /// logins need not be re-derived on every request. The key never leaves this
  /// process and dies with the server, so the fingerprint is not a password
  /// equivalent anywhere else.
  String credentialFingerprint(String username, String password) =>
      AuthCrypto.hmacBase64(_key, 'cred:$username:$password');

  /// Per-session CSRF token, bound to the session nonce.
  String csrfToken(Session session) =>
      AuthCrypto.hmacBase64(_key, 'csrf:${session.username}:${session.nonce}');

  bool verifyCsrf(Session session, String? provided) =>
      provided != null &&
      AuthCrypto.constantTimeEquals(provided, csrfToken(session));
}

/// Slows down password guessing by locking an address out after repeated
/// failures.
class LoginThrottle {
  LoginThrottle({
    this.maxAttempts = 5,
    this.lockout = const Duration(minutes: 5),
    this.window = const Duration(minutes: 15),
  });

  final int maxAttempts;
  final Duration lockout;
  final Duration window;

  final Map<String, List<DateTime>> _failures = {};
  final Map<String, DateTime> _lockedUntil = {};

  /// Remaining lockout for [ip], or null when it may attempt a login.
  Duration? lockRemaining(String ip) {
    final until = _lockedUntil[ip];
    if (until == null) return null;
    final remaining = until.difference(DateTime.now());
    if (remaining.isNegative) {
      _lockedUntil.remove(ip);
      _failures.remove(ip);
      return null;
    }
    return remaining;
  }

  void recordFailure(String ip) {
    final now = DateTime.now();
    final attempts = _failures.putIfAbsent(ip, () => <DateTime>[])
      ..removeWhere((t) => now.difference(t) > window)
      ..add(now);

    if (attempts.length >= maxAttempts) {
      _lockedUntil[ip] = now.add(lockout);
      attempts.clear();
    }

    // Keep the maps bounded on a busy or hostile network.
    if (_failures.length > 512) {
      _failures.removeWhere((_, list) => list.isEmpty);
    }
  }

  void recordSuccess(String ip) {
    _failures.remove(ip);
    _lockedUntil.remove(ip);
  }

  void clear() {
    _failures.clear();
    _lockedUntil.clear();
  }
}
