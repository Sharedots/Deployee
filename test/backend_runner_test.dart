import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:deployee/src/deploy/backend_runner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Phone pairing trusts only the selected certificate', () async {
    final files = await Directory.systemTemp.createTemp('deployee-tls-');
    addTearDown(() => files.delete(recursive: true));
    final certFile = '${files.path}/cert.pem';
    final keyFile = '${files.path}/key.pem';
    final gitOpenSsl =
        '${Platform.environment['ProgramFiles']}/Git/usr/bin/openssl.exe';
    final executable = Platform.isWindows && File(gitOpenSsl).existsSync()
        ? gitOpenSsl
        : 'openssl';
    final ProcessResult generated;
    try {
      generated = await Process.run(
        executable,
        [
          'req',
          '-x509',
          '-newkey',
          'ec',
          '-pkeyopt',
          'ec_paramgen_curve:prime256v1',
          '-nodes',
          '-days',
          '1',
          '-subj',
          '/CN=DePloyee Test',
          '-keyout',
          keyFile,
          '-out',
          certFile,
        ],
        environment: {'MSYS2_ARG_CONV_EXCL': '*'},
      );
    } on ProcessException {
      markTestSkipped('OpenSSL is required to generate the test certificate.');
      return;
    }
    expect(generated.exitCode, 0, reason: '${generated.stderr}');

    final pem = await File(certFile).readAsLines();
    final fingerprint = sha256
        .convert(
          base64Decode(pem.where((line) => !line.startsWith('-----')).join()),
        )
        .toString();
    final context = SecurityContext()
      ..useCertificateChain(certFile)
      ..usePrivateKey(keyFile);
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    addTearDown(() => server.close(force: true));
    final received = <String?>[];
    server.listen((request) async {
      received.add(request.headers.value(HttpHeaders.authorizationHeader));
      request.response.write('{"project":"Docker test"}');
      await request.response.close();
    });

    final token = 'a' * 43;
    final impostor = BackendRunner.phone(token, '0' * 64, port: server.port);
    await expectLater(impostor.request('status'), throwsFormatException);
    expect(received, isEmpty);

    final paired = BackendRunner.phone(token, fingerprint, port: server.port);
    expect(await paired.request('status'), {'project': 'Docker test'});
    expect(received, ['Bearer $token']);
  });

  test(
    'repo import, retry, exact-commit pinning, and failed deployment preserve active release',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final token = 'b' * 43;
      final commitSha = 'a' * 40;
      var importAttempts = 0;
      String? activeRevision = commitSha;
      String? lastPlannedRevision;

      server.listen((request) async {
        final authHeader = request.headers.value(HttpHeaders.authorizationHeader);
        if (authHeader != 'Bearer $token') {
          request.response.statusCode = 401;
          request.response.write('{"error":"Unauthorized"}');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/v1/import') {
          importAttempts++;
          expect(request.headers.value('x-github-token'), isNull);
          expect(request.headers.value('x-deployee-revision'), commitSha);
          await request.drain<void>();
          if (importAttempts == 1) {
            request.response.statusCode = 503;
            request.response.write('{"error":"Temporary import error."}');
          } else {
            request.response.statusCode = 200;
            request.response.write(
              jsonEncode({'project': 'demo', 'revision': commitSha}),
            );
          }
          await request.response.close();
          return;
        }
        if (request.uri.path == '/v1/plan') {
          final body = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          lastPlannedRevision = body['revision'] as String?;
          request.response.write(
            jsonEncode({
              'revision': lastPlannedRevision,
              'runtime': 'docker',
              'reason': 'Dockerfile',
              'cpu_cores': 0.5,
              'memory_mib': 96,
            }),
          );
          await request.response.close();
          return;
        }
        if (request.uri.path == '/v1/deploy') {
          await request.drain<void>();
          request.response.statusCode = 400;
          request.response.write(
            '{"error":"Candidate failed health check; active release preserved."}',
          );
          await request.response.close();
          return;
        }
        if (request.uri.path == '/v1/status') {
          request.response.write(
            jsonEncode({
              'project': 'demo',
              'active': {'revision': activeRevision, 'host_port': 32768},
              'job': 'failed',
            }),
          );
          await request.response.close();
          return;
        }
      });

      final runner = BackendRunner('http://127.0.0.1:${server.port}', token);

      await expectLater(
        runner.importArchive(
          archiveBytes: Uint8List.fromList([1, 2, 3, 4]),
          project: 'demo',
          revision: commitSha,
          repoName: 'owner/demo',
          branch: 'main',
        ),
        throwsFormatException,
      );
      final imported = await runner.importArchive(
        archiveBytes: Uint8List.fromList([1, 2, 3, 4]),
        project: 'demo',
        revision: commitSha,
        repoName: 'owner/demo',
        branch: 'main',
      );
      expect(imported['revision'], commitSha);
      expect(importAttempts, 2);

      final plan = await runner.request('plan', {
        'project': 'demo',
        'revision': commitSha,
      });
      expect(plan['revision'], commitSha);
      expect(lastPlannedRevision, commitSha);

      await expectLater(
        runner.request('deploy', {'project': 'demo', 'revision': 'b' * 40}),
        throwsFormatException,
      );
      final status = await runner.request('status', null, {'project': 'demo'});
      expect((status['active'] as Map)['revision'], commitSha);
    },
  );
}
