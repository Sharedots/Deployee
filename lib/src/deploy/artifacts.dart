import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'github.dart';

class ProjectType {
  const ProjectType(
    this.name,
    this.mode,
    this.root,
    this.spa,
    this.requirements,
  );
  final String name, mode, requirements;
  final String? root;
  final bool spa;
}

class FrameworkDetector {
  Future<ProjectType> detect(Directory source, String override) async {
    bool file(String name) => File(p.join(source.path, name)).existsSync();
    final manifest = File(p.join(source.path, 'package.json'));
    Json package = {};
    if (await manifest.exists() && await manifest.length() < 256 * 1024) {
      try {
        final parsed = jsonDecode(await manifest.readAsString());
        if (parsed is Json) package = parsed;
      } on FormatException {
        // A malformed manifest does not prevent a static deployment.
      }
    }
    bool uses(String dependency) =>
        ['dependencies', 'devDependencies'].any((key) {
          final values = package[key];
          return values is Map && values.containsKey(dependency);
        });
    final requirements = File(p.join(source.path, 'requirements.txt'));
    final python =
        await requirements.exists() && await requirements.length() < 128 * 1024
        ? utf8
              .decode(await requirements.readAsBytes(), allowMalformed: true)
              .toLowerCase()
        : '';
    final framework = switch (true) {
      _
          when uses('next') ||
              file('next.config.js') ||
              file('next.config.mjs') ||
              file('next.config.ts') =>
        'Next.js',
      _ when uses('@angular/core') || file('angular.json') => 'Angular',
      _ when uses('svelte') => 'Svelte',
      _ when uses('vue') => 'Vue',
      _ when uses('react') => 'React',
      _ when uses('vite') || file('vite.config.js') || file('vite.config.ts') =>
        'Vite',
      _ when python.contains('fastapi') => 'FastAPI',
      _ when python.contains('flask') => 'Flask',
      _ when package.isNotEmpty => 'Node.js',
      _ => 'HTML / CSS / JavaScript',
    };
    final frontend = [
      'Next.js',
      'Angular',
      'Svelte',
      'Vue',
      'React',
      'Vite',
    ].contains(framework);
    final runtime = switch (framework) {
      'Flask' || 'FastAPI' => 'Python server',
      'HTML / CSS / JavaScript' => 'Browser',
      _ => 'Node.js build or runtime',
    };
    final choices = override.isNotEmpty
        ? [validateRoot(override)]
        : [
            'out',
            'dist',
            'build',
            if (!frontend) 'public',
            '.',
            if (!frontend) 'docs',
          ];
    for (final name in choices) {
      final folder = Directory(p.join(source.path, name));
      if (name != '.' && !DeploymentStorage.allowsDirectory(name)) continue;
      if (!await folder.exists()) continue;
      final picks = <Directory>[folder];
      if (override.isEmpty && name == 'dist' && framework == 'Angular') {
        await for (final entry in folder.list(followLinks: false)) {
          if (entry is Directory) {
            picks.add(Directory(p.join(entry.path, 'browser')));
          }
        }
      }
      for (final candidate in picks) {
        final index = ['index.html', 'index.htm']
            .map((name) => File(p.join(candidate.path, name)))
            .where((entry) => entry.existsSync())
            .firstOrNull;
        if (index == null) continue;
        if (frontend && name == '.' && override.isEmpty) {
          final stream = index.openRead(0, min(index.lengthSync(), 64 * 1024));
          final head =
              (await stream
                      .transform(const Utf8Decoder(allowMalformed: true))
                      .join())
                  .toLowerCase();
          if (head.contains('/src/') ||
              head.contains('./src/') ||
              head.contains('.tsx') ||
              head.contains('.jsx') ||
              framework == 'Next.js' ||
              framework == 'Angular') {
            continue;
          }
        }
        return ProjectType(
          framework,
          name == '.' ? 'Static' : 'Prebuilt',
          p.relative(candidate.path, from: source.path),
          frontend && framework != 'Next.js',
          'Browser',
        );
      }
    }
    return ProjectType(framework, 'Build required', null, false, runtime);
  }

  static String validateRoot(String value) {
    final normalized = value.trim();
    if (normalized == '.') return normalized;
    if (normalized.isEmpty ||
        normalized
            .split('/')
            .any(
              (segment) =>
                  segment.isEmpty ||
                  segment.startsWith('.') ||
                  !RegExp(r'^[\w .@()-]+$').hasMatch(segment),
            )) {
      throw const FormatException(
        'Enter a directory relative to the repository root.',
      );
    }
    return normalized;
  }
}

class Revision {
  const Revision(
    this.id,
    this.sha,
    this.framework,
    this.mode,
    this.root,
    this.spa,
    this.bytes,
    this.createdAt,
  );
  final String id, sha, framework, mode, root;
  final bool spa;
  final int bytes;
  final DateTime createdAt;
  Json toJson() => {
    'id': id,
    'sha': sha,
    'framework': framework,
    'mode': mode,
    'root': root,
    'spa': spa,
    'bytes': bytes,
    'created': createdAt.toIso8601String(),
  };
  factory Revision.fromJson(Json json) => Revision(
    json['id'] as String,
    json['sha'] as String,
    json['framework'] as String,
    json['mode'] as String,
    json['root'] as String,
    json['spa'] as bool,
    json['bytes'] as int,
    DateTime.parse(json['created'] as String),
  );
}

class Project {
  Project(
    this.id,
    this.repository,
    this.branch,
    this.websiteRoot,
    this.requestedPort,
    this.lan,
    this.public,
    this.privateSource,
    this.spaOverride,
  );
  final String id, repository, branch, websiteRoot;
  final int requestedPort;
  final bool lan, public, privateSource;
  final bool? spaOverride;
  bool autoDeploy = false;
  String? activeRevision;
  final List<Revision> revisions = [];
  Revision? get revision =>
      revisions.where((item) => item.id == activeRevision).firstOrNull;
  Json toJson() => {
    'id': id,
    'repository': repository,
    'branch': branch,
    'websiteRoot': websiteRoot,
    'port': requestedPort,
    'lan': lan,
    'public': public,
    'privateSource': privateSource,
    'spaOverride': spaOverride,
    'autoDeploy': autoDeploy,
    'active': activeRevision,
    'revisions': revisions.map((item) => item.toJson()).toList(),
  };

  factory Project.fromJson(Json json) =>
      Project(
          json['id'] as String,
          json['repository'] as String,
          json['branch'] as String,
          json['websiteRoot'] as String,
          json['port'] as int,
          json['lan'] as bool,
          json['public'] as bool,
          json['privateSource'] as bool? ?? false,
          json['spaOverride'] as bool?,
        )
        ..autoDeploy = json['autoDeploy'] == true
        ..activeRevision = json['active'] as String?
        ..revisions.addAll(
          (json['revisions'] as List).cast<Json>().map(Revision.fromJson),
        );
}

class DeploymentStorage {
  DeploymentStorage(this.root);
  final Directory root;
  File get _catalog => File(p.join(root.path, 'projects.json'));
  Future<void> _writes = Future.value();

  static String newId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  String _safeId(String id) {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
      throw const FormatException('Invalid artifact ID.');
    }
    return id;
  }

  Directory staging(String id) =>
      Directory(p.join(root.path, 'staging', _safeId(id)));
  Directory artifact(String project, String revision) => Directory(
    p.join(root.path, 'sites', _safeId(project), _safeId(revision)),
  );

  Future<List<Project>> load() async {
    await root.create(recursive: true);
    final staging = Directory(p.join(root.path, 'staging'));
    if (await staging.exists()) await staging.delete(recursive: true);
    if (!await _catalog.exists()) return [];
    return (jsonDecode(await _catalog.readAsString()) as List)
        .cast<Json>()
        .map(Project.fromJson)
        .toList();
  }

  Future<void> save(List<Project> projects) {
    final snapshot = jsonEncode(projects.map((item) => item.toJson()).toList());
    final write = _writes.then((_) async {
      final file = await File(
        '${root.path}/projects.json.tmp',
      ).writeAsString(snapshot, flush: true);
      await file.rename(_catalog.path);
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> remove(Directory directory) async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  static const _extensions = <String>{
    '.html',
    '.htm',
    '.css',
    '.js',
    '.mjs',
    '.json',
    '.webmanifest',
    '.wasm',
    '.xml',
    '.svg',
    '.ico',
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.avif',
    '.bmp',
    '.woff',
    '.woff2',
    '.ttf',
    '.otf',
    '.eot',
    '.txt',
    '.pdf',
    '.mp3',
    '.mp4',
    '.webm',
    '.ogg',
    '.wav',
    '.m4a',
    '.vtt',
  };
  static final _sensitiveName = RegExp(
    r'(^|[._-])(secret|secrets|credential|credentials|password|passwd|token|tokens|private[_-]?key|service[_-]?account|keystore)([._-]|$)',
  );
  static const _withheld = {
    'node_modules',
    '__macosx',
    'package.json',
    'package-lock.json',
    'composer.json',
    'composer.lock',
    'tsconfig.json',
    'jsconfig.json',
    'angular.json',
    'firebase.json',
    'vercel.json',
    'appsettings.json',
    'web.config',
  };

  static bool allows(String relative) {
    return allowsDirectory(relative) &&
        _extensions.contains(p.extension(relative).toLowerCase());
  }

  static bool allowsDirectory(String relative) {
    return !p.split(relative).any((part) {
      final name = part.toLowerCase();
      return (name.startsWith('.') && name != '.well-known') ||
          _withheld.contains(name) ||
          _sensitiveName.hasMatch(name);
    });
  }

  Future<int> publish(
    Directory source,
    Directory out,
    void Function() check,
  ) async {
    await out.create(recursive: true);
    var bytes = 0;
    await for (final entry in source.list(
      recursive: true,
      followLinks: false,
    )) {
      check();
      if (entry is! File) continue;
      final relative = p.relative(entry.path, from: source.path);
      if (!allows(relative)) continue;
      final file = File(p.join(out.path, relative));
      await file.parent.create(recursive: true);
      await entry.copy(file.path);
      bytes += await file.length();
    }
    return bytes;
  }
}
