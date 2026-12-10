import 'dart:io';

import 'package:deployee/src/core/failures.dart';
import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/engine.dart';
import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/platform.dart';
import 'package:deployee/src/deploy/templates.dart';
import 'package:deployee/src/ui/app.dart';
import 'package:deployee/src/ui/theme.dart';
import 'package:deployee/src/ui/widgets/live_console.dart';
import 'package:deployee/src/ui/widgets/motion.dart';
import 'package:deployee/src/ui/widgets/pipeline_stepper.dart';
import 'package:deployee/src/ui/widgets/pulsing_dot.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestPlatform extends HostPlatform {
  int exemptionRequests = 0;

  @override
  Future<String?> readSession() async => null;

  @override
  Future<void> requestIgnoreBatteryOptimization() async {
    exemptionRequests++;
  }
}

void main() {
  test('redactSecrets scrubs Bearer tokens and GitHub PATs', () {
    const raw =
        'Authorization: Bearer super_secret_token_123456\n'
        'token=ghp_1234567890abcdef1234567890abcdef\n'
        'pat=github_pat_11ABCDEF0123456789_xyz';
    final cleaned = redactSecrets(raw, ['custom_secret_value']);
    expect(cleaned, isNot(contains('super_secret_token_123456')));
    expect(cleaned, isNot(contains('ghp_1234567890abcdef1234567890abcdef')));
    expect(cleaned, isNot(contains('github_pat_11ABCDEF0123456789_xyz')));
    expect(cleaned, contains('[REDACTED]'));
  });

  test('curated ARM64 templates produce valid image runner fields', () {
    expect(curatedArm64Templates.length, greaterThanOrEqualTo(4));
    for (final tpl in curatedArm64Templates) {
      final fields = tpl.toRunnerFields();
      expect(fields['runtime'], 'image');
      expect(fields['image'], tpl.image);
      expect(fields['port'], '${tpl.port}');
      expect(fields['health-path'], tpl.healthPath);
      expect(double.parse(fields['cpu-cores']!), greaterThan(0));
      expect(int.parse(fields['memory-mib']!), greaterThanOrEqualTo(64));
    }
  });

  testWidgets('Render theme uses industrial dark palette and sharp geometry', (
    tester,
  ) async {
    final platform = _TestPlatform();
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

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.theme?.scaffoldBackgroundColor, ConsoleTokens.canvas);
    expect(app.theme?.colorScheme.surface, ConsoleTokens.surface);
  });

  testWidgets('Deploy screen switches GitHub, Container Image, and Templates tabs', (
    tester,
  ) async {
    final platform = _TestPlatform();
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

    expect(find.text('GitHub Repo'), findsOneWidget);
    expect(find.text('Container Image'), findsOneWidget);
    expect(find.text('Templates'), findsOneWidget);

    await tester.tap(find.text('Container Image'));
    await tester.pumpAndSettle();
    expect(find.text('PREBUILT ARM64 IMAGE'), findsOneWidget);

    await tester.tap(find.text('Templates'));
    await tester.pumpAndSettle();
    expect(find.text('Uptime Kuma'), findsOneWidget);
    expect(find.text('PocketBase'), findsOneWidget);
    expect(find.text('n8n'), findsOneWidget);
  });

  testWidgets('low-storage VM setup error preserves state and allows retry', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var attempts = 0;
    messenger.setMockMethodCallHandler(HostPlatform.channel, (call) async {
      switch (call.method) {
        case 'vmStatus':
          return {
            'supported': true,
            'arch': 'arm64-v8a',
            'qemuBinaryReady': true,
            'kvmAvailable': false,
            'payloadInstalled': false,
            'availableStorageBytes': 200 * 1024 * 1024,
            'state': attempts > 0 ? 'error' : 'stopped',
            'phase': attempts > 0 ? 'error' : 'stopped',
            'stage': attempts > 0 ? 'Setup failed' : 'Stopped',
            'downloadBytes': 152 * 1024 * 1024,
            'downloadedBytes': 0,
            'requiredStorageBytes': 1200 * 1024 * 1024,
            'managementPort': 9731,
            'workloadPort': 18080,
            'killedUnexpectedly': false,
            if (attempts > 0) 'errorCode': 'low_storage',
          };
        case 'readRunnerPairing':
          return null;
        case 'notifications':
          return null;
        case 'vmSetup':
          attempts++;
          throw PlatformException(
            code: 'low_storage',
            message: 'Not enough free storage. Need 1144 MiB free, have 200 MiB.',
          );
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(HostPlatform.channel, null),
    );

    final platform = _TestPlatform();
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

    await tester.tap(find.text('Set up Docker on this phone'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not enough free storage'), findsOneWidget);
    expect(find.text('Retry Docker setup'), findsOneWidget);
  });

  testWidgets('low battery warning and exemption request work in Settings', (
    tester,
  ) async {
    final platform = _TestPlatform();
    final github = GitHubService();
    final engine = DeploymentEngine(
      github,
      AuthenticationService(github, platform),
      platform,
      DeploymentStorage(Directory.systemTemp),
    );
    engine.metrics = {'battery': 15, 'batteryExempt': false};
    addTearDown(engine.dispose);

    await tester.pumpWidget(DePloyeeApp(engine));
    await tester.pumpAndSettle();
    expect(find.textContaining('Battery at 15%'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Request exemption'), 200);
    await Scrollable.ensureVisible(
      tester.element(find.text('Request exemption')),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Request exemption'));
    await tester.pumpAndSettle();
    expect(platform.exemptionRequests, 1);
  });

  testWidgets('PulsingDot, PipelineStepper, LiveConsole, and ConsoleDrawer dispose cleanly', (
    tester,
  ) async {
    var expanded = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ConsoleTokens.buildTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, setState) => Column(
              children: [
                const PulsingDot(color: ConsoleTokens.live, active: true),
                const PipelineStepper(
                  active: true,
                  progress: 0.5,
                  detailText: 'Downloading root.qcow2',
                  steps: [
                    PipelineStep('Download', PipelineStageState.active),
                    PipelineStep('Verify', PipelineStageState.pending),
                  ],
                ),
                const LiveConsole(
                  title: 'Build',
                  content: 'ready on port 8080\nerror: sample',
                ),
                ConsoleDrawer(
                  title: 'Advanced',
                  expanded: expanded,
                  onToggle: () => setState(() => expanded = !expanded),
                  child: const Text('Drawer body'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('Drawer body'), findsNothing);

    await tester.tap(find.text('Advanced'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Drawer body'), findsOneWidget);
  });

  testWidgets('Deploy Backend card opens Backend console via ConsolePageRoute', (
    tester,
  ) async {
    final platform = _TestPlatform();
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

    // Top bar must stay clean without a Docker shortcut pill
    expect(find.text('Docker'), findsNothing);

    // Switch to Projects tab smoothly
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('NO PROJECTS YET'), findsOneWidget);

    // Switch to Deploy and open Backend deployments
    await tester.tap(find.text('Deploy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Backend deployments'));
    await tester.pump(const Duration(milliseconds: 360));
    expect(find.text('Backend deployments'), findsOneWidget);
  });
}
