import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'platform.dart';

typedef Json = Map<String, dynamic>;

class GitHubFailure implements Exception {
  const GitHubFailure(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class Repository {
  Repository.fromJson(Json json)
    : fullName = json['full_name'] as String,
      description = json['description'] as String?,
      language = json['language'] as String?,
      branch = json['default_branch'] as String,
      updatedAt = DateTime.tryParse(json['updated_at'] as String? ?? ''),
      private = json['private'] == true,
      sizeKiB = json['size'] as int? ?? 0;

  final String fullName;
  final String? description;
  final String? language;
  final String branch;
  final DateTime? updatedAt;
  final bool private;
  final int sizeKiB;

  static String parseUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    final parts = uri?.pathSegments.where((part) => part.isNotEmpty).toList();
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'github.com' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment ||
        parts == null ||
        parts.length != 2) {
      throw const FormatException(
        'Enter a GitHub URL like https://github.com/owner/repository.',
      );
    }
    final name = parts[1].replaceFirst(RegExp(r'\.git$'), '');
    if (!RegExp(r'^[A-Za-z0-9-]+$').hasMatch(parts[0]) ||
        !RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(name) ||
        name == '.' ||
        name == '..') {
      throw const FormatException('The GitHub repository name is invalid.');
    }
    return '${parts[0]}/$name';
  }
}

class GitHubService {
  static const maxDownload = 80 * 1024 * 1024;

  HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 15);

  Future<HttpClientResponse> _send(
    HttpClient client,
    Uri uri, {
    String? token,
    Map<String, String>? form,
  }) async {
    final request = await client
        .openUrl(form == null ? 'GET' : 'POST', uri)
        .timeout(const Duration(seconds: 20));
    request.followRedirects = false;
    request.headers.set('User-Agent', 'DePloyee/0.1');
    request.headers.set('Accept', 'application/json');
    if (uri.host == 'api.github.com') {
      request.headers.set('X-GitHub-Api-Version', '2022-11-28');
      if (token != null) request.headers.set('Authorization', 'Bearer $token');
    }
    if (form != null) {
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      request.write(Uri(queryParameters: form).query);
    }
    return request.close().timeout(const Duration(seconds: 20));
  }

  Future<dynamic> api(
    List<String> path, {
    String? token,
    Map<String, String>? query,
  }) => _json(
    Uri(
      scheme: 'https',
      host: 'api.github.com',
      pathSegments: path,
      queryParameters: query,
    ),
    token: token,
  );

  Future<Json> device(String path, Map<String, String> form) async =>
      await _json(Uri.https('github.com', path), form: form) as Json;

  Future<dynamic> _json(
    Uri uri, {
    String? token,
    Map<String, String>? form,
  }) async {
    final client = _client();
    try {
      final response = await _send(client, uri, token: token, form: form);
      final data = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        if (data.length + chunk.length > 4 * 1024 * 1024) {
          throw const GitHubFailure('GitHub response exceeded the size limit.');
        }
        data.add(chunk);
      }
      dynamic decoded;
      try {
        decoded = jsonDecode(utf8.decode(data.takeBytes()));
      } on FormatException {
        throw GitHubFailure(
          'GitHub returned an unexpected response.',
          response.statusCode,
        );
      }
      if (response.statusCode != 200 &&
          !(form != null && decoded is Json && decoded['error'] != null)) {
        throw _failure(response);
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }

  GitHubFailure _failure(HttpClientResponse response) {
    final status = response.statusCode;
    return GitHubFailure(switch (status) {
      401 => 'GitHub session expired. Sign in again.',
      403 || 429
          when response.headers.value('x-ratelimit-remaining') == '0' ||
              status == 429 =>
        'GitHub API rate limit reached. Try again after the limit resets.',
      403 => 'GitHub denied access to this repository or organization.',
      404 =>
        'GitHub could not find this resource. Check its name and permissions.',
      _ => 'GitHub returned HTTP $status.',
    }, status);
  }

  Future<Repository> repository(String name, String? token) async =>
      Repository.fromJson(
        await api(['repos', ...name.split('/')], token: token) as Json,
      );

  Future<List<Repository>> repositories(
    String token,
    int page,
    String sort,
    String visibility,
  ) async {
    final result =
        await api(
              ['user', 'repos'],
              token: token,
              query: {
                'page': '$page',
                'per_page': '30',
                'sort': sort,
                'direction': sort == 'full_name' ? 'asc' : 'desc',
                'visibility': visibility,
              },
            )
            as List;
    return result.cast<Json>().map(Repository.fromJson).toList();
  }

  Future<List<String>> branches(String name, String? token, int page) async {
    final result =
        await api(
              ['repos', ...name.split('/'), 'branches'],
              token: token,
              query: {'page': '$page', 'per_page': '50'},
            )
            as List;
    return result.cast<Json>().map((entry) => entry['name'] as String).toList();
  }

  Future<String> commit(String name, String branch, String? token) async {
    final result =
        await api([
              'repos',
              ...name.split('/'),
              'branches',
              branch,
            ], token: token)
            as Json;
    final sha = result['commit']['sha'] as String;
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) {
      throw const GitHubFailure('GitHub returned an invalid commit.');
    }
    return sha;
  }

  Future<({String kind, String reason})> detectDeploymentKind(
    String name,
    String sha,
    String? token,
  ) async {
    try {
      final result =
          await api(
                ['repos', ...name.split('/'), 'contents'],
                token: token,
                query: {'ref': sha},
              )
              as List;
      final names = result
          .whereType<Json>()
          .map((e) => e['name'] as String?)
          .whereType<String>()
          .toSet();
      if (names.contains('Dockerfile')) {
        return (kind: 'backend', reason: 'Detected Dockerfile');
      }
      if (names.contains('Containerfile')) {
        return (kind: 'backend', reason: 'Detected Containerfile');
      }
      if (names.contains('index.html') &&
          !names.contains('requirements.txt') &&
          !names.contains('pyproject.toml')) {
        return (kind: 'static', reason: 'Detected index.html');
      }
      if (names.contains('requirements.txt')) {
        return (kind: 'backend', reason: 'Detected requirements.txt');
      }
      if (names.contains('pyproject.toml')) {
        return (kind: 'backend', reason: 'Detected pyproject.toml');
      }
      if (names.contains('package.json')) {
        // Default package.json without Dockerfile to static if build output/framework, or backend if server
        return (kind: 'static', reason: 'Detected package.json');
      }
      return (kind: 'static', reason: 'Default static hosting');
    } catch (_) {
      return (kind: 'static', reason: 'Static hosting');
    }
  }

  Future<void> download(
    String name,
    String sha,
    String? token,
    File destination,
    void Function(int, int) progress,
    void Function(void Function()) onAbort,
  ) async {
    final client = _client();
    onAbort(() => client.close(force: true));
    IOSink? output;
    final timer = Timer(
      const Duration(minutes: 3),
      () => client.close(force: true),
    );
    try {
      final archive = Uri(
        scheme: 'https',
        host: 'api.github.com',
        pathSegments: ['repos', ...name.split('/'), 'zipball', sha],
      );
      var response = await _send(client, archive, token: token);
      if (response.isRedirect) {
        final location = response.headers.value('location');
        final uri = location == null ? null : Uri.tryParse(location);
        if (uri == null ||
            uri.host != 'codeload.github.com' ||
            uri.scheme != 'https' ||
            uri.userInfo.isNotEmpty ||
            uri.hasPort) {
          throw const GitHubFailure(
            'GitHub returned an unexpected archive redirect.',
          );
        }
        response = await _send(client, uri);
      }
      if (response.statusCode != 200) throw _failure(response);
      final length = response.contentLength;
      if (length > maxDownload) {
        throw const GitHubFailure('Archive exceeds 80 MiB.');
      }
      output = destination.openWrite();
      var count = 0;
      await output.addStream(
        response.timeout(const Duration(seconds: 15)).map((chunk) {
          count += chunk.length;
          if (count > maxDownload) {
            throw const GitHubFailure('Archive exceeds 80 MiB.');
          }
          progress(count, length);
          return chunk;
        }),
      );
    } finally {
      timer.cancel();
      client.close(force: true);
      onAbort(() {});
      await output?.close();
    }
  }
}

class DeviceCode {
  DeviceCode(Json json)
    : value = json['device_code'] as String,
      userCode = json['user_code'] as String,
      expires = DateTime.now().add(
        Duration(seconds: json['expires_in'] as int),
      ),
      interval = json['interval'] as int;
  final String value;
  final String userCode;
  final DateTime expires;
  final int interval;
  Uri get verificationUrl => Uri.https('github.com', '/login/device');
}

class AuthenticationService {
  AuthenticationService(this.github, this.platform);
  final GitHubService github;
  final HostPlatform platform;

  static const defaultClient = String.fromEnvironment('GITHUB_CLIENT_ID');
  String clientId = defaultClient;
  String? token;
  Json? profile;
  DateTime? _expires;
  String? _refreshToken;
  Future<String?>? _refreshing;

  Future<void> restore() async {
    final raw = await platform.readSession();
    if (raw == null) return;
    final json = jsonDecode(raw) as Json;
    clientId = json['client'] as String? ?? defaultClient;
    token = json['token'] as String?;
    _refreshToken = json['refresh'] as String?;
    _expires = DateTime.tryParse(json['expires'] as String? ?? '');
    final current = await currentToken();
    if (current == null) return;
    try {
      profile = await github.api(['user'], token: current) as Json;
    } on GitHubFailure catch (error) {
      if (error.status == 401) await logout();
      rethrow;
    }
  }

  Future<DeviceCode> begin(String id) async {
    if (!RegExp(r'^[A-Za-z0-9_]{10,80}$').hasMatch(id)) {
      throw const GitHubFailure('Enter your registered GitHub App client ID.');
    }
    final Json result;
    try {
      result = await github.device('/login/device/code', {'client_id': id});
    } on SocketException {
      throw const GitHubFailure('Could not reach GitHub to start sign-in.');
    } on TimeoutException {
      throw const GitHubFailure('GitHub took too long to start sign-in.');
    }
    if (result['error'] != null) {
      throw const GitHubFailure(
        'GitHub rejected the device request. Check the client ID and Enable Device Flow.',
      );
    }
    return DeviceCode(result);
  }

  Future<void> authorize(
    String id,
    DeviceCode code,
    bool Function() cancelled, {
    bool Function()? canPoll,
  }) async {
    var interval = Duration(seconds: code.interval);
    var connectionFailures = 0;
    while (DateTime.now().isBefore(code.expires)) {
      final delay = connectionFailures == 0
          ? interval
          : interval + Duration(seconds: 1 << (connectionFailures - 1));
      await Future<void>.delayed(delay);
      if (cancelled()) return;
      if (!DateTime.now().isBefore(code.expires)) break;
      if (canPoll?.call() == false) continue;
      final Json result;
      try {
        result = await github.device('/login/oauth/access_token', {
          'client_id': id,
          'device_code': code.value,
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
        });
        connectionFailures = 0;
      } catch (error) {
        if (error is! SocketException && error is! TimeoutException) rethrow;
        if (cancelled()) return;
        if (kDebugMode) {
          final errno = error is SocketException
              ? error.osError?.errorCode
              : null;
          debugPrint(
            'GitHub sign-in: approval request ${error.runtimeType}, errno=$errno.',
          );
        }
        if (canPoll?.call() == false) continue;
        if (++connectionFailures < 3) continue;
        throw const GitHubFailure(
          'Could not reach GitHub to finish sign-in. Check your connection and try again.',
        );
      }
      if (cancelled()) return;
      switch (result['error']) {
        case 'authorization_pending':
          continue;
        case 'slow_down':
          interval += const Duration(seconds: 5);
          continue;
        case 'access_denied':
          throw const GitHubFailure('GitHub authorization was declined.');
        case 'expired_token':
          throw const GitHubFailure('The GitHub code expired.');
        case null:
          break;
        default:
          throw const GitHubFailure('GitHub could not authorize this device.');
      }
      final accessToken = result['access_token'] as String?;
      if (accessToken == null) {
        throw const GitHubFailure('GitHub returned no access token.');
      }
      final user = await _authorizedProfile(accessToken, cancelled);
      if (cancelled()) return;
      final lifetime = result['expires_in'] as int?;
      final expires = lifetime == null
          ? null
          : DateTime.now().add(Duration(seconds: lifetime));
      await platform.writeSession(
        jsonEncode({
          'client': id,
          'token': accessToken,
          'expires': expires?.toIso8601String(),
          'refresh': result['refresh_token'],
        }),
      );
      if (cancelled()) {
        await platform.writeSession(null);
        return;
      }
      clientId = id;
      token = accessToken;
      profile = user;
      _expires = expires;
      _refreshToken = result['refresh_token'] as String?;
      if (kDebugMode) debugPrint('GitHub sign-in: session saved.');
      return;
    }
    if (!cancelled()) throw const GitHubFailure('The GitHub code expired.');
  }

  Future<Json?> _authorizedProfile(
    String accessToken,
    bool Function() cancelled,
  ) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (cancelled()) return null;
      try {
        return await github.api(['user'], token: accessToken) as Json;
      } catch (error) {
        if (error is! SocketException && error is! TimeoutException) rethrow;
        if (cancelled()) return null;
        if (kDebugMode) {
          debugPrint('GitHub sign-in: profile request ${error.runtimeType}.');
        }
        if (attempt < 2) {
          await Future<void>.delayed(Duration(seconds: attempt + 1));
        }
      }
    }
    throw const GitHubFailure(
      'GitHub approved sign-in, but DePloyee could not load your account. Check your connection and try again.',
    );
  }

  Future<String?> currentToken() async {
    if (_expires?.isBefore(DateTime.now()) != true || token == null) {
      return token;
    }
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String?> _refresh() async {
    final refresh = _refreshToken;
    final previous = token;
    if (refresh == null) {
      await logout();
      return null;
    }
    final result = await github.device('/login/oauth/access_token', {
      'client_id': clientId,
      'grant_type': 'refresh_token',
      'refresh_token': refresh,
    });
    if (token != previous) return token;
    final access = result['access_token'] as String?;
    final nextRefresh = result['refresh_token'] as String?;
    final lifetime = result['expires_in'] as int?;
    if (access == null || nextRefresh == null || lifetime == null) {
      await logout();
      return null;
    }
    final expires = DateTime.now().add(Duration(seconds: lifetime));
    await platform.writeSession(
      jsonEncode({
        'client': clientId,
        'token': access,
        'refresh': nextRefresh,
        'expires': expires.toIso8601String(),
      }),
    );
    if (token != previous) return token;
    token = access;
    _refreshToken = nextRefresh;
    _expires = expires;
    return access;
  }

  Future<void> logout() async {
    token = null;
    profile = null;
    _expires = null;
    _refreshToken = null;
    await platform.writeSession(jsonEncode({'client': clientId}));
  }
}
