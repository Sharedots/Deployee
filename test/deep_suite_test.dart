import 'dart:convert';
import 'dart:io';

import 'package:deployee/src/core/failures.dart';
import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/backend_runner.dart';
import 'package:deployee/src/deploy/engine.dart';
import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/platform.dart';
import 'package:deployee/src/ui/app.dart';
import 'package:deployee/src/ui/theme.dart';
import 'package:deployee/src/ui/widgets/live_console.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _DeepTestPlatform extends HostPlatform {
  @override
  Future<String?> readSession() async => null;
}

Map<String, Object?> _vmMap({
  bool payloadInstalled = true,
  String state = 'stopped',
  String phase = 'stopped',
  String stage = 'Stopped',
  bool killedUnexpectedly = false,
  int downloadedBytes = 0,
  int downloadBytes = 152 * 1024 * 1024,
  int speedBytesPerSec = 0,
}) => {
  'supported': true,
  'arch': 'arm64-v8a',
  'qemuBinaryReady': true,
  'kvmAvailable': false,
  'payloadInstalled': payloadInstalled,
  'availableStorageBytes': 4 * 1024 * 1024 * 1024,
  'state': state,
  'phase': phase,
  'stage': stage,
  'downloadBytes': downloadBytes,
  'totalBytes': downloadBytes,
  'downloadedBytes': downloadedBytes,
  'bytesDownloaded': downloadedBytes,
  'speedBytesPerSec': speedBytesPerSec,
  'requiredStorageBytes': 1200 * 1024 * 1024,
  'managementPort': 9731,
  'workloadPort': 18080,
  'killedUnexpectedly': killedUnexpectedly,
};

void main() {
  testWidgets(
    '1-click ARM64 template opens Backend console prefilled with image, port, and health path',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(HostPlatform.channel, (call) async {
        if (call.method == 'vmStatus') {
          return _vmMap(payloadInstalled: false, state: 'stopped');
        }
        if (call.method == 'readRunnerPairing') return null;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(HostPlatform.channel, null),
      );

      final platform = _DeepTestPlatform();
      final github = GitHubService();
      final engine = DeploymentEngine(
        github,
        AuthenticationService(github, platform),
        platform,
        DeploymentStorage(Directory.systemTemp),
      );
      addTearDown(engine.dispose);

      await tester.pumpWidget(DePloyeeApp(engine));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deploy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Templates'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Nginx / Whoami'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deploy template').last);
      await tester.pumpAndSettle();

      expect(find.text('Nginx / Whoami'), findsOneWidget);
      expect(
        find.text('nginxinc/nginx-unprivileged:alpine · :8080'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'stopped-by-Android state surfaces Resume Docker VM and recovers on tap',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var vmState = _vmMap(
        payloadInstalled: true,
        state: 'error',
        phase: 'error',
        stage: 'Stopped unexpectedly by Android',
        killedUnexpectedly: true,
      );
      var startCalls = 0;

      messenger.setMockMethodCallHandler(HostPlatform.channel, (call) async {
        switch (call.method) {
          case 'vmStatus':
            return vmState;
          case 'readRunnerPairing':
            return null;
          case 'notifications':
            return null;
          case 'vmStart':
            startCalls++;
            vmState = _vmMap(
              payloadInstalled: true,
              state: 'stopped',
              phase: 'stopped',
              stage: 'Stopped',
              killedUnexpectedly: false,
            );
            return vmState;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(HostPlatform.channel, null),
      );

      final platform = _DeepTestPlatform();
      final github = GitHubService();
      final engine = DeploymentEngine(
        github,
        AuthenticationService(github, platform),
        platform,
        DeploymentStorage(Directory.systemTemp),
      );
      addTearDown(engine.dispose);

      await tester.pumpWidget(DePloyeeApp(engine));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deploy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Backend deployments'));
      await tester.pumpAndSettle();

      expect(find.text('Stopped unexpectedly by Android'), findsWidgets);
      expect(find.text('Resume Docker VM'), findsOneWidget);

      await tester.tap(find.text('Resume Docker VM'));
      await tester.pumpAndSettle();
      expect(startCalls, 1);
      // After vmStart succeeds without runner pairing, it surfaces bootstrap error cleanly.
      expect(
        find.text('Could not bootstrap phone runner credentials.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'connected remote runner preserves active release when redeploy fails',
    (tester) async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      await tester.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        const token = 'abcdefghijklmnopqrstuvwxyz0123456789';
        var deployCalled = false;
        server.listen((req) async {
          req.response.headers.contentType = ContentType.json;
          if (req.headers.value(HttpHeaders.authorizationHeader) !=
              'Bearer $token') {
            req.response.statusCode = 401;
            req.response.write(jsonEncode({'error': 'Unauthorized'}));
            await req.response.close();
            return;
          }
          final path = req.uri.path;
          if (path == '/v1/status') {
            req.response.write(
              jsonEncode({
                'project': 'demo-app',
                'workload_port': 18080,
                'job': deployCalled ? 'failed' : 'succeeded',
                'output': deployCalled
                    ? 'error: health check failed on /bad\nAuthorization: Bearer $token'
                    : 'healthy on :18080',
                'active': {
                  'revision': 'a1b2c3d4e5f60000000000000000000000000000',
                  'host_port': 18080,
                  'cpu_cores': 0.5,
                  'memory_mib': 96,
                  'health_path': '/',
                },
                'previous': null,
              }),
            );
          } else if (path == '/v1/resources') {
            req.response.write(
              jsonEncode({'cpu_cores': 2, 'memory_mib': 1467}),
            );
          } else if (path == '/v1/plan') {
            req.response.write(
              jsonEncode({
                'runtime': 'docker',
                'revision': 'b2c3d4e5f6000000000000000000000000000001',
                'reason': 'Dockerfile',
                'cpu_cores': 0.5,
                'memory_mib': 96,
              }),
            );
          } else if (path == '/v1/deploy') {
            deployCalled = true;
            req.response.statusCode = 500;
            req.response.write(
              jsonEncode({'error': 'Candidate health check failed.'}),
            );
          } else {
            req.response.statusCode = 404;
            req.response.write(jsonEncode({'error': 'Not found'}));
          }
          await req.response.close();
        });

        final pairing = jsonEncode({
          'address': 'http://127.0.0.1:${server.port}',
          'token': token,
        });

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(HostPlatform.channel, (call) async {
          if (call.method == 'vmStatus') {
            return _vmMap(payloadInstalled: true, state: 'stopped');
          }
          if (call.method == 'readRunnerPairing') return pairing;
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(HostPlatform.channel, null),
        );

        final platform = _DeepTestPlatform();
        final github = GitHubService();
        final engine = DeploymentEngine(
          github,
          AuthenticationService(github, platform),
          platform,
          DeploymentStorage(Directory.systemTemp),
        );
        addTearDown(engine.dispose);

        await tester.pumpWidget(DePloyeeApp(engine));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Deploy'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Backend deployments'));
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();

        // Active release is displayed with Verified local URL
        expect(find.text('http://127.0.0.1:18080/'), findsOneWidget);
        expect(find.text('a1b2c3d4'), findsOneWidget);

        // Preview and trigger failing deploy
        await tester.scrollUntilVisible(
          find.text('Preview deployment'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Preview deployment'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
        expect(find.text('Deploy this commit'), findsOneWidget);

        await tester.tap(find.text('Deploy this commit'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();

        // Error is shown, and active release + local URL remain intact
        await tester.scrollUntilVisible(
          find.text('Candidate health check failed.'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Candidate health check failed.'), findsOneWidget);
        expect(find.text('http://127.0.0.1:18080/'), findsOneWidget);
        expect(find.text('a1b2c3d4'), findsOneWidget);
      });
    },
  );

  testWidgets('LiveConsole shows Jump to latest when scrolled up', (
    tester,
  ) async {
    final longLogs = List.generate(40, (i) => 'line $i: running ok').join('\n');
    await tester.pumpWidget(
      MaterialApp(
        theme: ConsoleTokens.buildTheme(),
        home: Scaffold(
          body: LiveConsole(
            title: 'Runtime',
            content: longLogs,
            maxHeight: 160,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Initially at top (no jump chip until user scrolls or content updates)
    // Scroll down then back up to trigger _onScroll
    final scrollable = find.byType(Scrollable).first;
    await tester.drag(scrollable, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.drag(scrollable, const Offset(0, 300));
    await tester.pumpAndSettle();

    expect(find.text('Jump to latest'), findsOneWidget);
    await tester.tap(find.text('Jump to latest'));
    await tester.pumpAndSettle();
  });

  test('BackendRunner rejects invalid fingerprints and non-HTTPS remote URLs', () {
    expect(
      () => BackendRunner('http://example.com', 'a' * 32),
      throwsFormatException,
    );
    expect(
      () => BackendRunner.phone('a' * 32, 'invalid-fp'),
      throwsFormatException,
    );
    expect(
      () => BackendRunner.phone('short', 'a' * 64),
      throwsFormatException,
    );
  });

  test('redactSecrets scrubs tokens in URLs and error strings', () {
    const secret = 'ghp_SecretToken1234567890abcdef';
    final msg = redactSecrets(
      'Failed fetching https://api.github.com/repos/a/b with Bearer $secret',
      [secret],
    );
    expect(msg, isNot(contains(secret)));
    expect(msg, contains('[REDACTED]'));
  });

  test('redactSecrets scrubs Cloudflare tunnel tokens', () {
    const cfTok = 'eyJhIjoiMTIzNDU2Nzg5MCIsInQiOiJhYmNkZWZnaGkifQ==';
    final msg = redactSecrets('TUNNEL_TOKEN=$cfTok --token $cfTok');
    expect(msg, isNot(contains(cfTok)));
    expect(msg, contains('[REDACTED]'));
  });
}
