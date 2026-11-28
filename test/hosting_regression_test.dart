import 'dart:io';

import 'package:deployee/src/deploy/artifacts.dart';
import 'package:deployee/src/deploy/hosting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Revision revision;
  late HostedSite site;
  late HttpClient client;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('deployee-serving-');
    await File(p.join(root.path, 'index.html')).writeAsString('DePloyee');
    await File(p.join(root.path, 'asset.txt')).writeAsString('0123456789');
    revision = Revision(
      DeploymentStorage.newId(),
      'a' * 40,
      'HTML',
      'Static',
      '.',
      false,
      8,
      DateTime.now(),
    );
    final manager = ServerManager(HealthCheckService(), () {});
    site = await manager.start(
      manager.config(root, revision, port: 0, lan: false),
      revision,
    );
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await site.close();
    await root.delete(recursive: true);
  });

  Future<(int, String, HttpHeaders)> fetch(
    String path, {
    Map<String, String> headers = const {},
  }) async {
    final request = await client.getUrl(site.loopback.resolve(path));
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final response = await request.close();
    return (
      response.statusCode,
      String.fromCharCodes(await response.expand((chunk) => chunk).toList()),
      response.headers,
    );
  }

  test(
    'serves concurrent requests and returns complete response bodies',
    () async {
      final results = await Future.wait(
        List.generate(24, (_) => fetch('/asset.txt')),
      );
      expect(
        results.every((value) => value.$1 == 200 && value.$2 == '0123456789'),
        isTrue,
      );
      expect(site.server.stats.totalRequests, 24);
      // Server counters are updated when the response closes on its end.
      for (var tick = 0; tick < 100 && site.requests.length < 24; tick++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(site.requests, hasLength(24));
      expect(site.server.stats.totalBytesSent, 240);
    },
  );

  test('supports byte ranges and rejects unsatisfiable ranges', () async {
    final range = await fetch('/asset.txt', headers: {'Range': 'bytes=2-5'});
    expect(range.$1, HttpStatus.partialContent);
    expect(range.$2, '2345');
    expect(range.$3.value('content-range'), 'bytes 2-5/10');
    expect(
      (await fetch('/asset.txt', headers: {'Range': 'bytes=42-'})).$1,
      416,
    );
  });

  test(
    'respects validators and does not send a body for a cache hit',
    () async {
      final original = await fetch('/asset.txt');
      final tag = original.$3.value('etag');
      expect(tag, isNotNull);
      final response = await fetch(
        '/asset.txt',
        headers: {'If-None-Match': tag!},
      );
      expect(response.$1, HttpStatus.notModified);
      expect(response.$2, isEmpty);
    },
  );

  test(
    'restricts requests with a body and delivers a revision health check',
    () async {
      final req = await client.postUrl(site.loopback);
      req.contentLength = 8;
      req.write('fixture!');
      final response = await req.close();
      expect(response.statusCode, HttpStatus.requestEntityTooLarge);
      await response.drain();
      final health = HealthCheckService();
      expect(await health.verify(site.loopback, revision.id), isTrue);
      expect(await health.verify(site.loopback, 'different'), isFalse);
    },
  );

  test(
    'denies directory listing and preserves redirects for directory indexes',
    () async {
      final docs = await Directory(p.join(root.path, 'docs')).create();
      final redirect = await fetch('/docs');
      expect(redirect.$1, 301);
      expect(redirect.$3.value('location'), '/docs/');
      expect((await fetch('/docs/')).$1, 403);
      await File(
        p.join(docs.path, 'index.html'),
      ).writeAsString('Documentation');
      expect((await fetch('/docs/')).$2, 'Documentation');
    },
  );
}
