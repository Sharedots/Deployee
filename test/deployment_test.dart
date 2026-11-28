import 'dart:convert';
import 'dart:io';

import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/hosting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory scratch;
  setUp(
    () async =>
        scratch = await Directory.systemTemp.createTemp('deployee-test-'),
  );
  tearDown(() async => scratch.delete(recursive: true));

  Future<void> fixture(Directory root, String path, String body) async {
    final file = File(p.join(root.path, path));
    await file.parent.create(recursive: true);
    await file.writeAsString(body);
  }

  test('parses only canonical GitHub repository URLs', () {
    expect(
      Repository.parseUrl('https://github.com/octocat/Spoon-Knife.git'),
      'octocat/Spoon-Knife',
    );
    expect(
      () => Repository.parseUrl('https://github.com.example.org/a/b'),
      throwsFormatException,
    );
    expect(
      () => Repository.parseUrl('https://example.org@github.com/a/b'),
      throwsFormatException,
    );
    expect(
      () => Repository.parseUrl('https://github.com/a/b/tree/main'),
      throwsFormatException,
    );
    expect(
      () => Repository.parseUrl('https://github.com/a/a%2Fb'),
      throwsFormatException,
    );
  });

  test('finds prebuilt outputs and distinguishes unbuilt frameworks', () async {
    final detector = FrameworkDetector();
    await fixture(scratch, 'package.json', '{"devDependencies":{"vite":"1"}}');
    await fixture(
      scratch,
      'index.html',
      '<script type="module" src="/src/main.ts"></script>',
    );
    final source = await detector.detect(scratch, '');
    expect(source.root, isNull);
    expect(source.name, 'Vite');
    await fixture(scratch, 'dist/index.html', 'ready');
    final built = await detector.detect(scratch, '');
    expect(built.root, 'dist');
    expect(built.mode, 'Prebuilt');
    expect(built.spa, isTrue);
    expect(
      () => FrameworkDetector.validateRoot('../other'),
      throwsFormatException,
    );
  });

  test('publishes only allowed files and saves selected revision', () async {
    final storage = DeploymentStorage(
      Directory(p.join(scratch.path, 'storage')),
    );
    final source = Directory(p.join(scratch.path, 'repo'));
    final project = Project(
      DeploymentStorage.newId(),
      'octocat/Spoon-Knife',
      'main',
      '',
      0,
      false,
      true,
      false,
      null,
    );
    final id = DeploymentStorage.newId();
    final artifact = storage.artifact(project.id, id);
    await fixture(source, 'index.html', 'ready');
    await fixture(source, '.env', 'example');
    await fixture(source, '.git/config', 'example');
    await fixture(source, '.well-known/security.txt', 'contact');
    await fixture(source, 'assets/credentials.json', 'example');
    await fixture(source, 'package.json', '{}');
    await fixture(source, 'files/test.db', 'example');
    final count = await storage.publish(source, artifact, () {});
    expect(count, 12);
    final names = await artifact
        .list(recursive: true)
        .where((file) => file is File)
        .map((file) => p.relative(file.path, from: artifact.path))
        .toList();
    expect(
      names,
      unorderedEquals(['index.html', p.join('.well-known', 'security.txt')]),
    );
    final revision = Revision(
      id,
      'a' * 40,
      'HTML',
      'Static',
      '.',
      false,
      count,
      DateTime.now(),
    );
    project.revisions.add(revision);
    project.activeRevision = revision.id;
    await storage.save([project]);
    final saved = (await storage.load()).single;
    expect(saved.repository, project.repository);
    expect(saved.revision!.id, revision.id);
    expect(saved.revision!.bytes, count);
  });

  test(
    'serves real HTTP methods, SPA, caching, custom errors and private paths',
    () async {
      await fixture(scratch, 'index.html', '<h1>Android website</h1>');
      await fixture(scratch, '404.html', '<h1>Custom missing</h1>');
      await fixture(scratch, 'assets/app.js', 'console.log("asset");');
      await fixture(scratch, '.env', 'sensitive');
      final revision = Revision(
        DeploymentStorage.newId(),
        'a' * 40,
        'React',
        'Prebuilt',
        '.',
        true,
        25,
        DateTime.now(),
      );
      final health = HealthCheckService();
      final manager = ServerManager(health, () {});
      final site = await manager.start(
        manager.config(scratch, revision, port: 0, lan: false),
        revision,
      );
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await site.close();
      });
      Future<(int, HttpHeaders, String)> request(
        String path, [
        String method = 'GET',
      ]) async {
        final req = await client.openUrl(method, site.loopback.resolve(path));
        final res = await req.close();
        final body = await res.transform(utf8.decoder).join();
        return (res.statusCode, res.headers, body);
      }

      expect(await health.verify(site.loopback, revision.id), isTrue);
      expect(await health.verify(site.loopback, 'wrong revision'), isFalse);
      final home = await request('/');
      expect(home.$1, 200);
      expect(home.$3, contains('Android website'));
      expect(home.$2.value('cache-control'), isNotNull);
      final head = await request('/assets/app.js', 'HEAD');
      expect(head.$1, 200);
      expect(head.$2.contentType?.mimeType, contains('javascript'));
      expect(head.$3, isEmpty);
      expect((await request('/client/route')).$3, contains('Android website'));
      final missing = await request('/missing.js');
      expect(missing.$1, 404);
      expect(missing.$3, contains('Custom missing'));
      expect((await request('/.env')).$1, 403);
      expect((await request('/__deployee/status')).$1, 404);
      expect((await request('/', 'POST')).$1, 405);
      expect(site.server.stats.totalRequests, greaterThanOrEqualTo(8));
      expect(site.requests.every((entry) => entry.path == '/'), isTrue);
      final formerAddress = site.loopback;
      await site.close();
      expect(await health.verify(formerAddress, revision.id), isFalse);
    },
  );
}
