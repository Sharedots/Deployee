import 'dart:async';
import 'dart:io';

import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/engine.dart';
import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/hosting.dart';
import 'package:deployee/src/deploy/platform.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final repo = Repository.fromJson({
  'full_name': 'test/site',
  'default_branch': 'main',
});

class FixtureGitHub extends GitHubService {
  String content = '<h1>First revision</h1>';
  String sha = 'a' * 40;
  Completer<void>? downloading;
  bool aborted = false;

  @override
  Future<String> commit(String name, String branch, String? token) async => sha;

  @override
  Future<void> download(
    String name,
    String sha,
    String? token,
    File destination,
    void Function(int, int) progress,
    void Function(void Function()) onAbort,
  ) async {
    final gate = downloading;
    if (gate != null) {
      onAbort(() {
        aborted = true;
        gate.complete();
      });
      await gate.future;
    }
    await destination.writeAsString(content);
    progress(5, 9);
    progress(7, 9);
    progress(9, 9);
  }
}

class FixturePlatform extends HostPlatform {
  final counts = <int>[];
  Completer<void>? starting;

  @override
  Future<void> foreground(int count) async {
    counts.add(count);
    if (count > 0) await starting?.future;
  }

  @override
  Future<Map<String, Object?>> metrics() async => {'batteryExempt': false};

  @override
  Future<void> extract(String id, String zip, String output) async {
    final bytes = await File(zip).readAsString();
    await Directory(output).create();
    if (bytes.isNotEmpty) {
      await File(p.join(output, 'index.html')).writeAsString(bytes);
    }
  }
}

class FixtureTunnel implements TunnelProvider {
  FixtureTunnel(this.port);
  final int port;
  final lost = Completer<void>();
  bool closed = false;

  @override
  Future<Uri> connect() async => Uri.parse('http://127.0.0.1:$port/');
  @override
  Future<Object?> get finished => lost.future;
  @override
  Future<void> close() async {
    closed = true;
    if (!lost.isCompleted) lost.complete();
  }
}

void main() {
  late DeploymentStorage storage;
  late FixtureGitHub github;
  late FixturePlatform platform;
  late DeploymentEngine engine;
  late List<FixtureTunnel> tunnels;

  setUp(() async {
    storage = DeploymentStorage(
      await Directory.systemTemp.createTemp('deployee-engine-'),
    );
    github = FixtureGitHub();
    platform = FixturePlatform();
    tunnels = [];
    engine = DeploymentEngine(
      github,
      AuthenticationService(github, platform),
      platform,
      storage,
      tunnelFactory: (port) {
        final tunnel = FixtureTunnel(port);
        tunnels.add(tunnel);
        return tunnel;
      },
    );
    await engine.initialize();
  });

  tearDown(() async {
    await engine.stopAll();
    engine.dispose();
    await storage.root.delete(recursive: true);
  });

  Future<DeploymentJob> create({bool public = false}) => engine.create(
    repo,
    'main',
    '',
    port: 0,
    lan: false,
    public: public,
    spa: null,
  );

  Future<String> page(Uri address) async {
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(address)).close();
      expect(response.statusCode, 200);
      return String.fromCharCodes(
        await response.expand((chunk) => chunk).toList(),
      );
    } finally {
      client.close(force: true);
    }
  }

  test(
    'stages a revision, measures full progress and pairs foreground reservations',
    () async {
      final job = await create();
      await job.done;
      expect(job.error, isNull);
      expect(job.stage, Stage.live);
      expect(job.downloaded, 9);
      expect(job.downloadSize, 9);
      final site = engine.sites[job.project.id]!;
      final url = site.loopback;
      expect(await page(url), contains('First revision'));
      expect(platform.counts, contains(1));
      await engine.stop(job.project);
      expect(platform.counts.last, 0);
      expect(await engine.health.verify(url, site.revision.id), isFalse);
      await engine.start(job.project);
      expect(
        await page(engine.sites[job.project.id]!.loopback),
        contains('First revision'),
      );
    },
  );

  test(
    'cancels an active download without publishing or leaving temporary files',
    () async {
      final gate = Completer<void>();
      github.downloading = gate;
      final job = await create();
      final waiting = Completer<void>();
      late VoidCallback observe;
      observe = () {
        if (job.stage == Stage.download && !waiting.isCompleted) {
          waiting.complete();
        }
      };
      engine.addListener(observe);
      observe();
      await waiting.future;
      await Future<void>.delayed(Duration.zero);
      job.cancel();
      engine.removeListener(observe);
      await job.done.timeout(const Duration(seconds: 3));
      expect(github.aborted, isTrue);
      expect(job.error, contains('cancelled'));
      expect(engine.sites, isEmpty);
      expect(job.project.revisions, isEmpty);
      expect(platform.counts.last, 0);
      final staging = Directory(p.join(storage.root.path, 'staging'));
      expect(await staging.list().isEmpty, isTrue);
    },
  );

  test(
    'keeps the live revision through a failed redeploy and supports rollback',
    () async {
      final first = await create();
      await first.done;
      final original = first.project.revision!;
      final origin = engine.sites[first.project.id]!.loopback;
      github.content = '';
      github.sha = 'b' * 40;
      final broken = engine.deploy(first.project);
      await broken.done;
      expect(broken.error, isNotNull);
      expect(first.project.revision!.id, original.id);
      expect(await page(origin), contains('First revision'));
      github.content = '<h1>Second revision</h1>';
      final replacement = engine.deploy(first.project);
      await replacement.done;
      expect(replacement.error, isNull);
      expect(await page(origin), contains('Second revision'));
      await engine.rollback(first.project, original);
      expect(await page(origin), contains('First revision'));
      expect((await storage.load()).single.revision!.id, original.id);
    },
  );

  test(
    'coordinates two simultaneous deployments without stopping the remaining site',
    () async {
      final one = await create();
      final two = await create();
      await Future.wait([one.done, two.done]);
      expect(one.error, isNull);
      expect(two.error, isNull);
      final first = engine.sites[one.project.id]!;
      final second = engine.sites[two.project.id]!;
      expect(first.loopback, isNot(second.loopback));
      await engine.stop(one.project);
      expect(platform.counts.last, 1);
      expect(await page(second.loopback), contains('First revision'));
      await engine.stopAll();
      expect(platform.counts.last, 0);
    },
  );

  test(
    'reconnects a lost tunnel promptly on a validated network event',
    () async {
      final job = await create(public: true);
      await job.done;
      expect(job.error, isNull);
      final site = engine.sites[job.project.id]!;
      final restored = Completer<void>();
      final initial = tunnels.single;
      void observe() {
        if (tunnels.length > 1 &&
            site.publicUrl != null &&
            !restored.isCompleted) {
          restored.complete();
        }
      }

      engine.addListener(observe);
      initial.lost.complete();
      await Future<void>.delayed(Duration.zero);
      expect(site.publicUrl, isNull);
      await engine.networkAvailable();
      await restored.future.timeout(const Duration(seconds: 2));
      engine.removeListener(observe);
      expect(tunnels, hasLength(2));
      expect(initial.closed, isTrue);
      await engine.setPublic(job.project, false);
      await engine.networkAvailable();
      expect(tunnels, hasLength(2));
      expect(site.publicUrl, isNull);
      expect(await page(site.loopback), contains('First revision'));
    },
  );

  test(
    'notification stop waits for a pending hosting start to unwind',
    () async {
      final job = await create();
      await job.done;
      await engine.stop(job.project);
      final reservation = Completer<void>();
      platform.starting = reservation;
      final pending = engine.start(job.project);
      final expectStart = expectLater(
        pending,
        throwsA(isA<DeploymentFailure>()),
      );
      final stop = engine.stopAll();
      expect(identical(stop, engine.stopAll()), isTrue);
      reservation.complete();
      await expectStart;
      await stop.timeout(const Duration(seconds: 3));
      expect(engine.sites, isEmpty);
      expect(platform.counts.last, 0);
    },
  );

  test(
    'foreground rejection prevents a new listener and leaves the revision saved',
    () async {
      final job = await create();
      await job.done;
      await engine.stop(job.project);
      final reservation = Completer<void>();
      platform.starting = reservation;
      final pending = engine.start(job.project);
      final failed = expectLater(pending, throwsA(isA<PlatformException>()));
      reservation.completeError(PlatformException(code: 'hosting'));
      await failed;
      expect(engine.sites, isEmpty);
      expect(job.project.revision, isNotNull);
      expect(platform.counts.last, 0);
    },
  );
}
