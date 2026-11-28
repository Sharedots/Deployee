import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'src/deploy/artifacts.dart';
import 'src/deploy/engine.dart';
import 'src/deploy/github.dart';
import 'src/deploy/platform.dart';
import 'src/ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final notice = await rootBundle.loadString('NOTICE');
    final license = await rootBundle.loadString('LICENSE');
    yield LicenseEntryWithLineBreaks(['DePloyee'], '$notice\n$license');
    yield LicenseEntryWithLineBreaks([
      'Inter',
    ], await rootBundle.loadString('assets/fonts/Inter-OFL.txt'));
    yield LicenseEntryWithLineBreaks([
      'JetBrains Mono',
    ], await rootBundle.loadString('assets/fonts/JetBrainsMono-OFL.txt'));
  });
  const platform = HostPlatform();
  final github = GitHubService();
  final auth = AuthenticationService(github, platform);
  runApp(const LaunchApp());
  try {
    final documents = await platform.documentsDirectory();
    final storage = DeploymentStorage(Directory(p.join(documents, 'deployee')));
    final engine = DeploymentEngine(github, auth, platform, storage);
    await engine.initialize();
    HostPlatform.channel.setMethodCallHandler((call) async {
      if (call.method == 'stopHosting') {
        await engine.stopAll();
        return;
      }
      if (call.method == 'networkAvailable') {
        await engine.networkAvailable();
        return;
      }
      throw MissingPluginException();
    });
    runApp(DePloyeeApp(engine));
  } catch (error) {
    runApp(LaunchApp(error: DeploymentEngine.friendlyError(error)));
  }
}
