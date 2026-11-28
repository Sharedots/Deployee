import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../services/network_service.dart';
import '../services/pinggy_tunnel.dart';
import 'artifacts.dart';
import 'github.dart';
import 'hosting.dart';
import 'platform.dart';

class DeploymentFailure implements Exception {
  const DeploymentFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

enum Stage {
  selected('Repository selected'),
  validate('Resolving branch commit'),
  download('Downloading source'),
  analyze('Analyzing project'),
  prepare('Preparing website'),
  start('Starting local server'),
  local('Checking local website'),
  tunnel('Opening public HTTPS tunnel'),
  public('Verifying public website'),
  live('Deployment live');

  const Stage(this.label);
  final String label;
}

class DeploymentJob {
  DeploymentJob(this.project);
  final Project project;
  final List<String> logs = [];
  Stage stage = Stage.selected;
  int downloaded = 0, downloadSize = -1;
  bool cancelled = false, cancellable = true, finished = false;
  ProjectType? detected;
  String? error;
  void Function()? abort;
  final Completer<void> _completion = Completer<void>();
  Future<void> get done => _completion.future;

  void check() {
    if (cancelled) throw const DeploymentFailure('Deployment cancelled.');
  }

  void cancel() {
    if (finished || !cancellable) return;
    cancelled = true;
    abort?.call();
  }
}

class DeploymentEvent {
  DeploymentEvent(this.project, this.message) : timestamp = DateTime.now();
  final String project, message;
  final DateTime timestamp;
}

class DeploymentEngine extends ChangeNotifier {
  DeploymentEngine(
    this.github,
    this.auth,
    this.platform,
    this.storage, {
    TunnelProvider Function(int port)? tunnelFactory,
  }) : _tunnelFactory = tunnelFactory ?? PinggyProvider.new {
    serverManager = ServerManager(health, notifyListeners);
  }

  final GitHubService github;
  final AuthenticationService auth;
  final HostPlatform platform;
  final DeploymentStorage storage;
  final TunnelProvider Function(int port) _tunnelFactory;
  final health = HealthCheckService();
  late final ServerManager serverManager;
  final detector = FrameworkDetector();
  final projects = <Project>[];
  final events = <DeploymentEvent>[];
  final sites = <String, HostedSite>{};
  final _starting = <String>{};
  final _openingSites = <String, HostedSite>{};
  final _startOperations = <String, Future<void>>{};
  final _polling = <String>{};
  final _jobs = <String, DeploymentJob>{};
  final _pollAfter = <String, DateTime>{};
  bool _stopping = false;
  Future<void>? _stopOperation;
  Future<void>? _tunnelCheck;
  int _stopEpoch = 0;
  final samples = <int>[];
  final bytesSamples = <int>[];
  Map<String, Object?> metrics = {};
  String lanAddress = '127.0.0.1';
  Timer? _monitor;
  int _ticks = 0;
  int _pastRequests = 0, _pastBytes = 0;
  int _lastRequests = 0, _lastBytes = 0;

  int get requestCount =>
      _pastRequests +
      sites.values.fold(
        0,
        (count, site) => count + site.server.stats.totalRequests,
      );
  int get bytesSent =>
      _pastBytes +
      sites.values.fold(
        0,
        (count, site) => count + site.server.stats.totalBytesSent,
      );

  DeploymentJob? job(Project project) => _jobs[project.id];
  bool busy(Project project) =>
      _stopping ||
      _starting.contains(project.id) ||
      _polling.contains(project.id) ||
      (_jobs[project.id]?.finished == false);

  Future<void> initialize() async {
    projects.addAll(await storage.load());
    await _measure();
    _monitor = Timer.periodic(const Duration(seconds: 5), (_) {
      _ticks++;
      unawaited(_measure());
      if (_ticks % 3 == 0) unawaited(_checkTunnels());
      if (_ticks % 180 == 0) unawaited(_poll());
    });
  }

  Future<void> _measure() async {
    final requests = requestCount;
    final bytes = bytesSent;
    if (samples.length == 42) {
      samples.removeAt(0);
      bytesSamples.removeAt(0);
    }
    samples.add(requests - _lastRequests);
    bytesSamples.add(bytes - _lastBytes);
    _lastRequests = requests;
    _lastBytes = bytes;
    try {
      metrics = await platform.metrics();
      final addresses = await NetworkService.localAddresses();
      lanAddress = addresses.first.address;
    } catch (_) {
      metrics = {};
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _monitor?.cancel();
    super.dispose();
  }

  void _record(Project project, String message) {
    if (events.length >= 250) events.removeAt(0);
    events.add(DeploymentEvent(project.repository, message));
    notifyListeners();
  }

  void _step(DeploymentJob job, Stage stage, [String? details]) {
    job.check();
    job.stage = stage;
    final message = details == null ? stage.label : '${stage.label} · $details';
    job.logs.add(message);
    _record(job.project, message);
  }

  Future<String?> tokenFor(Project project) async {
    if (!project.privateSource) return null;
    final token = await auth.currentToken();
    if (token == null) {
      throw const DeploymentFailure(
        'Sign in to access this private repository.',
      );
    }
    return token;
  }

  Future<DeploymentJob> create(
    Repository repository,
    String branch,
    String websiteRoot, {
    required int port,
    required bool lan,
    required bool public,
    required bool? spa,
  }) async {
    if (_stopping) throw const DeploymentFailure('Hosting is stopping.');
    if (projects.length >= 30) {
      throw const DeploymentFailure('Delete a project before adding more.');
    }
    final project = Project(
      DeploymentStorage.newId(),
      repository.fullName,
      branch,
      websiteRoot,
      port,
      lan,
      public,
      repository.private,
      spa,
    );
    projects.insert(0, project);
    try {
      await storage.save(projects);
    } catch (_) {
      projects.remove(project);
      rethrow;
    }
    return deploy(project);
  }

  DeploymentJob deploy(Project project, {String? knownCommit}) {
    if (busy(project)) throw const DeploymentFailure('This project is busy.');
    final job = DeploymentJob(project);
    _jobs[project.id] = job;
    _step(job, Stage.selected);
    unawaited(_deploy(job, knownCommit));
    return job;
  }

  Future<void> _foreground() async {
    await platform.foreground({...sites.keys, ..._starting}.length);
  }

  Future<void> _deploy(DeploymentJob job, String? knownCommit) async {
    final project = job.project;
    final id = DeploymentStorage.newId();
    final stage = storage.staging(id);
    final artifact = storage.artifact(project.id, id);
    var keepArtifact = false;
    HostedSite? preview;
    try {
      if (!sites.containsKey(project.id)) {
        _starting.add(project.id);
        await _foreground();
      }
      _step(job, Stage.validate);
      final token = await tokenFor(project);
      final commit =
          knownCommit ??
          await github.commit(project.repository, project.branch, token);
      job.check();
      await stage.create(recursive: true);
      final zip = File(p.join(stage.path, 'source.zip'));
      _step(job, Stage.download, commit.substring(0, 8));
      await github.download(project.repository, commit, token, zip, (
        count,
        total,
      ) {
        final refresh =
            count ~/ 65536 != job.downloaded ~/ 65536 ||
            job.downloaded == 0 ||
            count == total;
        job.downloaded = count;
        job.downloadSize = total;
        if (refresh) {
          notifyListeners();
        }
      }, (abort) => job.abort = abort);

      _step(job, Stage.analyze);
      final source = Directory(p.join(stage.path, 'source'));
      job.abort = () =>
          unawaited(platform.cancelExtraction(id).catchError((Object _) {}));
      await platform.extract(id, zip.path, source.path);
      job.abort = null;
      job.check();
      final detected = await detector.detect(source, project.websiteRoot);
      job.detected = detected;
      final root = detected.root;
      if (root == null) {
        throw DeploymentFailure(
          '${detected.name} requires ${detected.requirements}. Commit a static export or select a folder containing a built index.html.',
        );
      }

      _step(job, Stage.prepare, '${detected.name} / ${detected.mode} / $root');
      final siteRoot = Directory(p.join(source.path, root));
      final bytes = await storage.publish(siteRoot, artifact, job.check);
      final revision = Revision(
        id,
        commit,
        detected.name,
        detected.mode,
        root,
        project.spaOverride ?? detected.spa,
        bytes,
        DateTime.now(),
      );

      final current = sites[project.id];
      _step(job, Stage.start);
      final config = serverManager.config(
        artifact,
        revision,
        port: current == null ? project.requestedPort : 0,
        lan: current == null && project.lan,
      );
      final candidate = await serverManager.start(config, revision);
      preview = candidate;
      _step(job, Stage.local, 'Port ${candidate.server.port}');
      if (!await health.verify(candidate.loopback, revision.id)) {
        throw const DeploymentFailure(
          'The prepared website failed its local HTTP check.',
        );
      }
      if (current == null) {
        if (project.public) {
          candidate.publicEnabled = true;
          _step(job, Stage.tunnel);
          job.abort = () => unawaited(candidate.close());
          try {
            await _connect(candidate, onProbe: () => _step(job, Stage.public));
          } finally {
            job.abort = null;
          }
        }
        job.check();
        job.cancellable = false;
        await _commitRevision(project, revision, add: true);
        sites[project.id] = candidate;
        preview = null;
        _watched(project, candidate);
      } else {
        await candidate.close();
        preview = null;
        job.check();
        job.cancellable = false;
        if (current.publicUrl != null) _step(job, Stage.public);
        await _switch(project, current, revision, add: true);
      }
      keepArtifact = true;
      _step(
        job,
        Stage.live,
        sites[project.id]?.publicUrl?.toString() ?? 'Local server',
      );
      await _prune(project);
    } catch (error) {
      if (error is GitHubFailure && error.status == 401) {
        try {
          await auth.logout();
        } catch (_) {}
      }
      final message = job.cancelled
          ? 'Deployment cancelled.'
          : friendlyError(error);
      job.error = message;
      job.logs.add(message);
      _record(project, message);
    } finally {
      job.abort = null;
      await preview?.close();
      if (!keepArtifact) await _cleanup(artifact, project);
      await _cleanup(stage, project);
      _starting.remove(project.id);
      try {
        await _foreground();
      } on PlatformException {
        _record(project, 'Android could not refresh the hosting notification.');
      }
      job.finished = true;
      job._completion.complete();
      notifyListeners();
    }
  }

  Future<void> _commitRevision(
    Project project,
    Revision revision, {
    required bool add,
  }) async {
    final previous = project.activeRevision;
    if (add) project.revisions.insert(0, revision);
    project.activeRevision = revision.id;
    try {
      await storage.save(projects);
    } catch (_) {
      project.activeRevision = previous;
      if (add) project.revisions.remove(revision);
      rethrow;
    }
  }

  Future<void> _switch(
    Project project,
    HostedSite site,
    Revision revision, {
    required bool add,
  }) async {
    final previous = site.server.config;
    final config = serverManager.config(
      storage.artifact(project.id, revision.id),
      revision,
      port: previous.port,
      lan: project.lan,
    );
    site.server.updateLiveConfig(config);
    try {
      if (!await health.verify(site.loopback, revision.id)) {
        throw const DeploymentFailure(
          'The new revision failed its local check.',
        );
      }
      final public = site.publicUrl;
      if (public != null && !await health.verify(public, revision.id)) {
        throw const DeploymentFailure(
          'The new revision failed its public HTTPS check. Previous revision restored.',
        );
      }
      await _commitRevision(project, revision, add: add);
      site.revision = revision;
    } catch (_) {
      site.server.updateLiveConfig(previous);
      rethrow;
    }
  }

  Future<void> _prune(Project project) async {
    if (project.revisions.length <= 5) return;
    final removable = project.revisions
        .where((item) => item.id != project.activeRevision)
        .skip(4)
        .toList();
    project.revisions.removeWhere(removable.contains);
    try {
      await storage.save(projects);
    } catch (_) {
      project.revisions.addAll(removable);
      _record(project, 'Could not update deployment retention.');
      return;
    }
    for (final item in removable) {
      await _cleanup(storage.artifact(project.id, item.id), project);
    }
  }

  Future<void> _cleanup(Directory directory, Project project) async {
    try {
      await storage.remove(directory);
    } on FileSystemException {
      _record(project, 'Artifact cleanup could not finish.');
    }
  }

  Future<void> _connect(HostedSite site, {void Function()? onProbe}) async {
    final provider = _tunnelFactory(site.server.port);
    site.tunnel = provider;
    try {
      final url = await provider.connect();
      onProbe?.call();
      for (var attempts = 0; attempts < 3; attempts++) {
        _checkTunnelEnabled(site, provider);
        if (await health.verify(url, site.revision.id)) {
          _checkTunnelEnabled(site, provider);
          site.publicUrl = url;
          site.failures = 0;
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      throw const DeploymentFailure(
        'The public HTTPS URL did not return this Android deployment.',
      );
    } catch (_) {
      await provider.close();
      if (site.tunnel == provider) site.tunnel = null;
      rethrow;
    }
  }

  void _checkTunnelEnabled(HostedSite site, TunnelProvider provider) {
    if (site.closed || !site.publicEnabled || site.tunnel != provider) {
      throw const DeploymentFailure('Public hosting stopped.');
    }
  }

  void _watched(Project project, HostedSite site) {
    final tunnel = site.tunnel;
    if (tunnel == null) return;
    unawaited(
      tunnel.finished.then((_) {
        if (!site.closed && site.tunnel == tunnel) _lost(project, site);
      }),
    );
  }

  void _lost(Project project, HostedSite site) {
    if (site.closed || !site.publicEnabled || site.reconnect != null) return;
    site.publicUrl = null;
    _record(project, 'Public tunnel disconnected. Reconnecting…');
    final delay = [3, 8, 20, 45, 90][site.failures.clamp(0, 4)];
    site.reconnect = Timer(Duration(seconds: delay), () {
      site.reconnect = null;
      if (busy(project)) {
        _lost(project, site);
      } else {
        unawaited(_reconnect(project, site));
      }
    });
  }

  Future<void> _reconnect(Project project, HostedSite site) async {
    if (site.closed || !site.publicEnabled || site.reconnecting) return;
    site.reconnecting = true;
    try {
      final old = site.tunnel;
      site.tunnel = null;
      await old?.close();
      if (site.closed || !site.publicEnabled) return;
      await _connect(site);
      _record(project, 'Public tunnel restored · ${site.publicUrl}');
      _watched(project, site);
    } catch (_) {
      site.failures++;
      _lost(project, site);
    } finally {
      site.reconnecting = false;
      notifyListeners();
    }
  }

  Future<void> _checkTunnels() =>
      _tunnelCheck ??= _verifyTunnels().whenComplete(() => _tunnelCheck = null);

  Future<void> networkAvailable() async {
    await _checkTunnels();
    for (final project in projects.toList()) {
      final site = sites[project.id];
      if (site == null || site.reconnect == null || busy(project)) continue;
      site.reconnect?.cancel();
      site.reconnect = null;
      unawaited(_reconnect(project, site));
    }
  }

  Future<void> _verifyTunnels() async {
    for (final project in projects.toList()) {
      final site = sites[project.id];
      final url = site?.publicUrl;
      if (site == null || url == null || busy(project) || site.reconnecting) {
        continue;
      }
      final revision = site.revision.id;
      final reachable = await health.verify(url, revision);
      if (site.closed ||
          site.publicUrl != url ||
          site.revision.id != revision ||
          busy(project)) {
        continue;
      }
      if (reachable) {
        site.failures = 0;
        continue;
      }
      if (++site.failures >= 2) _lost(project, site);
    }
  }

  Future<void> start(Project project) {
    if (busy(project) ||
        sites.containsKey(project.id) ||
        _startOperations.containsKey(project.id)) {
      return Future.value();
    }
    final operation = _startRevision(project, project.revision);
    _startOperations[project.id] = operation;
    return operation.whenComplete(() => _startOperations.remove(project.id));
  }

  Future<void> _startRevision(Project project, Revision? revision) async {
    if (revision == null || busy(project) || sites.containsKey(project.id)) {
      return;
    }
    HostedSite? pending;
    final startEpoch = _stopEpoch;
    _starting.add(project.id);
    notifyListeners();
    try {
      await _foreground();
      if (startEpoch != _stopEpoch) {
        throw const DeploymentFailure('Hosting stopped.');
      }
      final artifact = storage.artifact(project.id, revision.id);
      final config = serverManager.config(
        artifact,
        revision,
        port: project.requestedPort,
        lan: project.lan,
      );
      final site = await serverManager.start(config, revision);
      pending = site;
      _openingSites[project.id] = site;
      if (startEpoch != _stopEpoch ||
          !await health.verify(site.loopback, revision.id)) {
        throw const DeploymentFailure('The saved website could not be opened.');
      }
      if (project.public) {
        site.publicEnabled = true;
        await _connect(site);
      }
      if (startEpoch != _stopEpoch) {
        throw const DeploymentFailure('Hosting stopped.');
      }
      if (project.activeRevision != revision.id) {
        await _commitRevision(project, revision, add: false);
      }
      sites[project.id] = site;
      pending = null;
      _watched(project, site);
      _record(
        project,
        site.publicUrl == null
            ? 'Local hosting started.'
            : 'Public hosting started.',
      );
    } finally {
      await pending?.close();
      _openingSites.remove(project.id);
      _starting.remove(project.id);
      await _foreground();
      notifyListeners();
    }
  }

  Future<void> stop(Project project) async {
    if (busy(project)) return;
    await _stop(project);
  }

  Future<void> setPublic(Project project, bool enabled) async {
    final site = sites[project.id];
    if (site == null ||
        busy(project) ||
        !project.public ||
        enabled && site.reconnecting) {
      return;
    }
    site.publicEnabled = enabled;
    site.reconnect?.cancel();
    site.reconnect = null;
    final old = site.tunnel;
    site.publicUrl = null;
    site.tunnel = null;
    if (!enabled) {
      await old?.close();
      _record(project, 'Public tunnel stopped.');
    } else {
      await _reconnect(project, site);
    }
  }

  Future<void> restartPublic(Project project) async {
    await setPublic(project, false);
    await setPublic(project, true);
  }

  Future<void> _stop(Project project) async {
    final site = sites.remove(project.id);
    if (site == null) return;
    _pastRequests += site.server.stats.totalRequests;
    _pastBytes += site.server.stats.totalBytesSent;
    await site.close();
    await _foreground();
    _record(project, 'Hosting stopped.');
  }

  Future<void> stopAll() => _stopOperation ??= _stopEverything().whenComplete(
    () => _stopOperation = null,
  );

  Future<void> _stopEverything() async {
    _stopping = true;
    _stopEpoch++;
    try {
      final pending = _jobs.values.where((item) => !item.finished).toList();
      for (final deployment in pending) {
        deployment.cancel();
      }
      await Future.wait(
        _openingSites.values.toList().map((site) => site.close()),
      );
      await Future.wait(projects.map(_stop));
      await Future.wait([
        ...pending.map((item) => item.done),
        ..._startOperations.values.toList().map(
          (operation) => operation.catchError((Object _) {}),
        ),
      ]);
      await Future.wait(projects.map(_stop));
    } finally {
      _stopping = false;
      notifyListeners();
    }
  }

  Future<void> restart(Project project) async {
    if (busy(project)) return;
    await stop(project);
    await start(project);
  }

  Future<void> rollback(Project project, Revision revision) async {
    if (busy(project) || project.activeRevision == revision.id) return;
    final site = sites[project.id];
    if (site == null) {
      await _commitRevision(project, revision, add: false);
    } else {
      _starting.add(project.id);
      notifyListeners();
      try {
        await _switch(project, site, revision, add: false);
      } finally {
        _starting.remove(project.id);
      }
    }
    _record(project, 'Selected revision ${revision.sha.substring(0, 8)}.');
  }

  Future<void> delete(Project project) async {
    if (busy(project)) return;
    await stop(project);
    final index = projects.indexOf(project);
    if (index < 0) return;
    projects.removeAt(index);
    try {
      await storage.save(projects);
    } catch (_) {
      projects.insert(index, project);
      rethrow;
    }
    await _cleanup(
      Directory(p.join(storage.root.path, 'sites', project.id)),
      project,
    );
    _jobs.remove(project.id);
    _pollAfter.remove(project.id);
    notifyListeners();
  }

  Future<void> toggleAuto(Project project, bool enabled) async {
    project.autoDeploy = enabled;
    await storage.save(projects);
    _record(
      project,
      enabled
          ? 'Automatic redeployment enabled.'
          : 'Automatic redeployment disabled.',
    );
  }

  Future<void> _poll() async {
    for (final project in projects.toList()) {
      final site = sites[project.id];
      if (site == null || !project.autoDeploy || busy(project)) continue;
      final retryAfter = _pollAfter[project.id];
      if (retryAfter != null && retryAfter.isAfter(DateTime.now())) continue;
      _polling.add(project.id);
      try {
        final commit = await github.commit(
          project.repository,
          project.branch,
          await tokenFor(project),
        );
        _polling.remove(project.id);
        if (sites[project.id] == site &&
            commit != site.revision.sha &&
            !busy(project)) {
          deploy(project, knownCommit: commit);
        }
      } catch (error) {
        _pollAfter[project.id] = DateTime.now().add(
          const Duration(minutes: 30),
        );
        _record(project, 'Update check failed · ${friendlyError(error)}');
      } finally {
        _polling.remove(project.id);
      }
    }
  }

  static String friendlyError(Object error) => switch (error) {
    DeploymentFailure() ||
    GitHubFailure() ||
    TunnelException() => error.toString(),
    FormatException() => error.message,
    PlatformException() =>
      error.message ?? 'Android could not complete the operation.',
    SocketException() =>
      'Could not connect. Check your network or choose a different port.',
    TimeoutException() => 'The request timed out.',
    FileSystemException() => 'Local storage could not complete the operation.',
    _ => 'The operation could not finish (${error.runtimeType}).',
  };
}
