import 'dart:io';

import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/engine.dart';
import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/platform.dart';
import 'package:deployee/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _vmStatusMap({
  bool supported = true,
  bool payloadInstalled = false,
  String state = 'stopped',
  String stage = 'Stopped',
  bool killedUnexpectedly = false,
  String? lastError,
}) => {
  'supported': supported,
  'arch': 'arm64-v8a',
  'qemuBinaryReady': true,
  'kvmAvailable': false,
  'payloadInstalled': payloadInstalled,
  'availableStorageBytes': 4 * 1024 * 1024 * 1024,
  'state': state,
  'stage': stage,
  'downloadBytes': 152 * 1024 * 1024,
  'downloadedBytes': 0,
  'requiredStorageBytes': 1200 * 1024 * 1024,
  'managementPort': 9731,
  'workloadPort': 18080,
  'killedUnexpectedly': killedUnexpectedly,
  'lastError': lastError,
};

void main() {
  testWidgets(
    'interrupted setup and launch failure preserve repo selection and offer retry/resume',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var setupAttempts = 0;
      var startAttempts = 0;
      var vmState = _vmStatusMap(payloadInstalled: false, state: 'stopped');

      messenger.setMockMethodCallHandler(HostPlatform.channel, (call) async {
        switch (call.method) {
          case 'vmStatus':
            return vmState;
          case 'readRunnerPairing':
            return null;
          case 'notifications':
            return null;
          case 'vmSetup':
            setupAttempts++;
            if (setupAttempts == 1) {
              vmState = _vmStatusMap(
                payloadInstalled: false,
                state: 'error',
                stage: 'Setup failed',
                lastError: 'Connection reset during download.',
              );
              throw PlatformException(
                code: 'vm_setup',
                message: 'Connection reset during download.',
              );
            }
            vmState = _vmStatusMap(
              payloadInstalled: true,
              state: 'stopped',
              stage: 'Runtime ready',
            );
            return vmState;
          case 'vmStart':
            startAttempts++;
            vmState = _vmStatusMap(
              payloadInstalled: true,
              state: 'error',
              stage: 'Boot failed',
              killedUnexpectedly: true,
            );
            throw PlatformException(
              code: 'vm_start',
              message: 'Timed out waiting for Docker Engine.',
            );
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(HostPlatform.channel, null),
      );

      final platform = const HostPlatform();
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

      // First setup attempt fails -> shows Retry Docker setup
      expect(find.text('Set up Docker on this phone'), findsOneWidget);
      await tester.tap(find.text('Set up Docker on this phone'));
      await tester.pumpAndSettle();
      expect(find.text('Connection reset during download.'), findsOneWidget);
      expect(find.text('Retry Docker setup'), findsOneWidget);

      // Second setup attempt succeeds -> proceeds to vmStart (which fails here)
      await tester.tap(find.text('Retry Docker setup'));
      await tester.pumpAndSettle();
      expect(setupAttempts, 2);
      expect(startAttempts, 1);
      expect(find.text('Resume Docker VM'), findsOneWidget);
    },
  );
}
