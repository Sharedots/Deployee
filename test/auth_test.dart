import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:deployee/src/deploy/github.dart';
import 'package:deployee/src/deploy/platform.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryPlatform extends HostPlatform {
  String? data;
  @override
  Future<String?> readSession() async => data;
  @override
  Future<void> writeSession(String? value) async => data = value;
}

class AuthGitHub extends GitHubService {
  final calls = <Map<String, String>>[];
  Future<Json> Function()? next;
  Future<Json> Function()? nextProfile;
  List<String?> userTokens = [];

  @override
  Future<Json> device(String path, Map<String, String> form) async {
    calls.add({'path': path, ...form});
    return next!();
  }

  @override
  Future<dynamic> api(
    List<String> path, {
    String? token,
    Map<String, String>? query,
  }) async {
    userTokens.add(token);
    if (nextProfile case final load?) return load();
    return {'login': 'tester'};
  }
}

void main() {
  late MemoryPlatform platform;
  late AuthGitHub github;
  late AuthenticationService auth;
  setUp(() {
    platform = MemoryPlatform();
    github = AuthGitHub();
    auth = AuthenticationService(github, platform);
  });

  Json code() => {
    'device_code': 'device',
    'user_code': 'ABCD-EFGH',
    'expires_in': 300,
    'interval': 0,
  };

  test(
    'device flow sends the public client ID and no secret or OAuth scope',
    () async {
      github.next = () async => code();
      final grant = await auth.begin('Iv1.test'.replaceAll('.', '1234'));
      expect(grant.userCode, 'ABCD-EFGH');
      expect(grant.verificationUrl.host, 'github.com');
      expect(github.calls.single.keys, unorderedEquals(['path', 'client_id']));
    },
  );

  test(
    'authorization waits for consent before storing the user session',
    () async {
      var pending = true;
      github.next = () async {
        if (pending) {
          pending = false;
          expect(platform.data, isNull);
          return {'error': 'authorization_pending'};
        }
        return {
          'access_token': 'access',
          'refresh_token': 'refresh',
          'expires_in': 90,
        };
      };
      await auth.authorize('Iv1client0000', DeviceCode(code()), () => false);
      expect(github.calls, hasLength(2));
      expect(github.userTokens, ['access']);
      expect(auth.profile?['login'], 'tester');
      expect((jsonDecode(platform.data!) as Map)['refresh'], 'refresh');
      await auth.logout();
      expect(auth.token, isNull);
      expect(auth.profile, isNull);
      expect((jsonDecode(platform.data!) as Map).keys, ['client']);
    },
  );

  test('declined and cancelled flows keep credentials empty', () async {
    github.next = () async => {'error': 'access_denied'};
    await expectLater(
      auth.authorize('Iv1client0000', DeviceCode(code()), () => false),
      throwsA(isA<GitHubFailure>()),
    );
    await auth.authorize('Iv1client0000', DeviceCode(code()), () => true);
    expect(github.calls, hasLength(1));
    expect(platform.data, isNull);
    expect(auth.profile, isNull);
  });

  test('retries a dropped approval poll and a profile timeout', () async {
    github.next = () async {
      if (github.calls.length == 1) throw const SocketException('offline');
      return {'access_token': 'access'};
    };
    github.nextProfile = () async {
      if (github.userTokens.length == 1) throw TimeoutException('offline');
      return {'login': 'tester'};
    };
    await auth.authorize('Iv1client0000', DeviceCode(code()), () => false);
    expect(github.calls, hasLength(2));
    expect(github.userTokens, ['access', 'access']);
    expect(auth.profile?['login'], 'tester');
    expect((jsonDecode(platform.data!) as Map)['token'], 'access');
  });

  test(
    'pauses approval requests until the app returns to foreground',
    () async {
      var visible = true;
      var skipped = 0;
      github.next = () async {
        if (github.calls.length == 1) {
          visible = false;
          throw const SocketException('background connection interrupted');
        }
        expect(visible, isTrue);
        return {'access_token': 'access'};
      };
      await auth.authorize(
        'Iv1client0000',
        DeviceCode(code()),
        () => false,
        canPoll: () {
          if (!visible && ++skipped == 3) visible = true;
          return visible;
        },
      );
      expect(skipped, 3);
      expect(github.calls, hasLength(2));
      expect(auth.profile?['login'], 'tester');
    },
  );

  test(
    'concurrent calls share one refresh and persist the rotated tokens',
    () async {
      final old = DateTime.utc(2000).toIso8601String();
      platform.data = jsonEncode({
        'client': 'Iv1client0000',
        'token': 'expired',
        'refresh': 'old-refresh',
        'expires': old,
      });
      final gate = Completer<Json>();
      github.next = () => gate.future;
      final restore = auth.restore();
      await Future<void>.delayed(Duration.zero);
      final one = auth.currentToken();
      final two = auth.currentToken();
      gate.complete({
        'access_token': 'new-access',
        'refresh_token': 'new-refresh',
        'expires_in': 1000,
      });
      expect(await Future.wait([one, two]), ['new-access', 'new-access']);
      await restore;
      expect(github.calls, hasLength(1));
      expect(github.calls.single['grant_type'], 'refresh_token');
      expect(github.userTokens, ['new-access']);
      expect((jsonDecode(platform.data!) as Map)['refresh'], 'new-refresh');
    },
  );

  test('expired session without a refresh token signs out', () async {
    platform.data = jsonEncode({
      'client': 'Iv1client0000',
      'token': 'expired',
      'expires': DateTime.utc(2000).toIso8601String(),
    });
    await auth.restore();
    expect(await auth.currentToken(), isNull);
    expect(github.calls, isEmpty);
  });
}
