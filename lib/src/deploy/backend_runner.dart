import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

class BackendRunner {
  BackendRunner(String address, this.token)
    : address = _parseAddress(address),
      fingerprint = null {
    _validateToken();
  }

  BackendRunner.phone(this.token, String fingerprint, {int port = 9731})
    : address = Uri(scheme: 'https', host: '127.0.0.1', port: port),
      fingerprint = fingerprint.trim().toLowerCase() {
    _validateToken();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(this.fingerprint!)) {
      throw const FormatException(
        'Enter the 64-character certificate fingerprint printed by the phone runner.',
      );
    }
  }

  void _validateToken() {
    if (!RegExp(r'^[A-Za-z0-9_-]{32,128}$').hasMatch(token)) {
      throw const FormatException(
        'Enter the pairing code printed by the runner.',
      );
    }
  }

  final Uri address;
  final String token;
  final String? fingerprint;

  bool get onPhone => fingerprint != null;

  static Uri _parseAddress(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !const ['', '/'].contains(uri.path) ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'https' &&
            !(kDebugMode && uri.scheme == 'http' && uri.host == '127.0.0.1'))) {
      throw const FormatException('Enter an HTTPS runner address.');
    }
    return uri;
  }

  Future<Map<String, dynamic>> request(
    String route, [
    Map<String, Object?>? payload,
    Map<String, String>? queryParameters,
  ]) async {
    final client = _newClient();
    try {
      return await _request(client, route, payload, queryParameters).timeout(
        const Duration(seconds: 24),
        onTimeout: () =>
            throw const FormatException('The runner did not respond.'),
      );
    } on HandshakeException {
      if (onPhone) {
        throw const FormatException(
          'The phone runner certificate could not be verified. Check its fingerprint and validity.',
        );
      }
      throw const FormatException(
        'The runner HTTPS certificate could not be verified.',
      );
    } on IOException {
      if (onPhone) {
        throw const FormatException(
          'Could not reach the phone runner. Check that the VM and runner are running and TCP port 9731 is forwarded.',
        );
      }
      throw const FormatException(
        'Could not connect to the runner. Check its address and connection.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> importArchive({
    required Uint8List archiveBytes,
    required String project,
    required String revision,
    required String repoName,
    required String branch,
  }) async {
    final client = _newClient();
    try {
      final request = await client.openUrl(
        'POST',
        address.replace(path: '/v1/import'),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.contentType = ContentType('application', 'zip');
      request.headers.set('X-Deployee-Project', project);
      request.headers.set('X-Deployee-Revision', revision);
      request.headers.set('X-Deployee-Repo', repoName);
      request.headers.set('X-Deployee-Branch', branch);
      request.contentLength = archiveBytes.length;
      request.add(archiveBytes);
      final response = await request.close().timeout(const Duration(seconds: 60));
      return await _decodeResponse(response);
    } on HandshakeException {
      throw const FormatException(
        'The phone runner certificate could not be verified.',
      );
    } on IOException {
      throw const FormatException(
        'Could not reach the phone runner to import the repository.',
      );
    } finally {
      client.close(force: true);
    }
  }

  HttpClient _newClient() {
    final client = HttpClient(
      context: onPhone ? SecurityContext(withTrustedRoots: false) : null,
    )..connectionTimeout = const Duration(seconds: 5);
    if (onPhone) {
      client.findProxy = (_) => 'DIRECT';
      client.badCertificateCallback = (certificate, host, port) =>
          host == address.host &&
          port == address.port &&
          sha256.convert(certificate.der).toString() == fingerprint &&
          DateTime.now().isAfter(certificate.startValidity) &&
          DateTime.now().isBefore(certificate.endValidity);
    }
    return client;
  }

  Future<Map<String, dynamic>> _request(
    HttpClient client,
    String route,
    Map<String, Object?>? payload,
    Map<String, String>? queryParameters,
  ) async {
    final uri = address.replace(
      path: '/v1/$route',
      queryParameters: queryParameters?.isNotEmpty == true ? queryParameters : null,
    );
    final request = await client.openUrl(
      payload == null ? 'GET' : 'POST',
      uri,
    );
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (payload != null) {
      final body = utf8.encode(jsonEncode(payload));
      if (body.length > 65536) {
        throw const FormatException('The deployment settings are too large.');
      }
      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close();
    return _decodeResponse(response);
  }

  Future<Map<String, dynamic>> _decodeResponse(HttpClientResponse response) async {
    final body = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (body.length + chunk.length > 262144) {
        throw const FormatException('The runner returned too much data.');
      }
      body.add(chunk);
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body.takeBytes()));
    } on FormatException {
      throw const FormatException(
        'The address did not return a DePloyee response.',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        'The address did not return a DePloyee response.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = decoded['error'];
      throw FormatException(error is String ? error : 'Runner request failed.');
    }
    return decoded;
  }
}
