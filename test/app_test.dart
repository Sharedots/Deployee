import 'dart:io';

import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/engine.dart';
import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/platform.dart';
import 'package:deployee/src/ui/app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class UiPlatform extends HostPlatform {
  int powerOpens = 0;

  @override
  Future<String?> readSession() async => null;

  @override
  Future<void> powerSettings() async => powerOpens++;
}

void main() {
  late DeploymentEngine engine;
  late UiPlatform platform;
  setUp(() {
    platform = UiPlatform();
    final github = GitHubService();
    engine = DeploymentEngine(
      github,
      AuthenticationService(github, platform),
      platform,
      DeploymentStorage(Directory.systemTemp),
    );
  });
  tearDown(() => engine.dispose());

  testWidgets(
    'renders the supplied brand asset and primary deployment action',
    (tester) async {
      await tester.pumpWidget(DePloyeeApp(engine));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is AssetImage &&
              (widget.image as AssetImage).assetName ==
                  'assets/brand/deployee_logo.png',
        ),
        findsOneWidget,
      );
      expect(find.text('New deployment'), findsOneWidget);
      await tester.tap(find.text('New deployment'));
      await tester.pumpAndSettle();
      expect(find.text('PUBLIC REPOSITORY URL'), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(find.text('Continue with GitHub'), findsOneWidget);
    },
  );

  testWidgets('keeps an unfinished repository entry between navigation tabs', (
    tester,
  ) async {
    await tester.pumpWidget(DePloyeeApp(engine));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deploy'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://github.com/test/site',
    );
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('NO PROJECTS YET'), findsOneWidget);
    await tester.tap(find.text('Deploy'));
    await tester.pumpAndSettle();
    expect(find.text('https://github.com/test/site'), findsOneWidget);
  });

  testWidgets('opens native runner pairing and validates the runner address', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(HostPlatform.channel, (call) async {
      if (call.method == 'vmStatus') {
        return {
          'supported': true,
          'arch': 'arm64-v8a',
          'qemuBinaryReady': true,
          'kvmAvailable': false,
          'payloadInstalled': false,
          'availableStorageBytes': 4 * 1024 * 1024 * 1024,
          'state': 'stopped',
          'stage': 'Stopped',
          'downloadBytes': 160 * 1024 * 1024,
          'downloadedBytes': 0,
          'requiredStorageBytes': 1200 * 1024 * 1024,
          'managementPort': 9731,
          'workloadPort': 18080,
          'killedUnexpectedly': false,
        };
      }
      if (call.method == 'readRunnerPairing') return null;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(HostPlatform.channel, null),
    );
    await tester.pumpWidget(DePloyeeApp(engine));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deploy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Backend deployments'));
    await tester.pumpAndSettle();
    expect(find.text('WHERE SHOULD DOCKER RUN?'), findsOneWidget);
    expect(find.text('ON-DEVICE DOCKER'), findsOneWidget);
    expect(find.text('Set up Docker on this phone'), findsOneWidget);
    await tester.tap(find.text('Manual runner pairing'));
    await tester.pumpAndSettle();
    expect(find.text('Certificate fingerprint'), findsOneWidget);
    await tester.tap(find.text('Remote host'));
    await tester.pumpAndSettle();
    expect(find.text('ON-DEVICE DOCKER'), findsNothing);
    expect(find.text('Certificate fingerprint'), findsNothing);
    await tester.enterText(
      find.byType(TextField).first,
      'http://runner.example.com',
    );
    await tester.tap(find.text('Connect runner'));
    await tester.pumpAndSettle();
    expect(find.text('Enter an HTTPS runner address.'), findsOneWidget);
    await tester.tap(find.text('This phone'));
    await tester.pumpAndSettle();
    expect(find.text('ON-DEVICE DOCKER'), findsOneWidget);
    expect(find.text('Enter an HTTPS runner address.'), findsNothing);
  });

  testWidgets('keeps compact layouts usable with larger fonts', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(DePloyeeApp(engine));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Deploy'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('PUBLIC REPOSITORY URL'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('PUBLIC REPOSITORY URL'), findsOneWidget);
  });

  testWidgets('reports Android battery settings and opens the system control', (
    tester,
  ) async {
    engine.metrics = {'batteryExempt': false};
    await tester.pumpWidget(DePloyeeApp(engine));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Battery optimization'), 220);
    expect(find.text('Battery optimization on'), findsOneWidget);
    await Scrollable.ensureVisible(
      tester.element(find.text('Battery optimization')),
      alignment: .35,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Battery optimization'));
    await tester.pumpAndSettle();
    expect(platform.powerOpens, 1);
  });
}
