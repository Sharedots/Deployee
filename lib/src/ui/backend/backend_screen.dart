part of '../app.dart';

enum PublicTunnelMode { auto, cloudflareNamed, pinggy }

class _BackendScreen extends StatefulWidget {
  const _BackendScreen({
    this.engine,
    this.initialRepo,
    this.initialBranch,
    this.initialCommit,
    this.initialImage,
    this.initialPort,
    this.initialHealthPath,
    this.initialTemplate,
  });

  final DeploymentEngine? engine;
  final Repository? initialRepo;
  final String? initialBranch;
  final String? initialCommit;
  final String? initialImage;
  final String? initialPort;
  final String? initialHealthPath;
  final Arm64Template? initialTemplate;

  @override
  State<_BackendScreen> createState() => _BackendScreenState();
}

class _BackendScreenState extends State<_BackendScreen> {
  static const _platform = HostPlatform();
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _fingerprint = TextEditingController();
  final _fields = {
    for (final key in [
      'revision',
      'directory',
      'version',
      'install',
      'build',
      'start',
      'health-path',
      'port',
      'cpu-cores',
      'memory-mib',
      'image',
    ])
      key: TextEditingController(),
  };
  final _environment = TextEditingController();
  final _envKey = TextEditingController();
  final _envValue = TextEditingController();
  final List<({String key, String value})> _envRows = [];
  bool _maskEnvSecrets = true;

  BackendRunner? _runner;
  VmRuntimeStatus? _vmStatus;
  Map<String, dynamic> _status = {};
  Map<String, dynamic>? _resources;
  Map<String, dynamic>? _plan;
  Timer? _poll;
  String? _runtime;
  String? _error;
  String? _runtimeLogs;
  String? _resourceError;
  String? _deployStage;
  String? _importedRevision;
  String? _activeProjectId;

  TunnelProvider? _tunnel;
  Uri? _publicUrl;
  bool _publicEnabled = false;
  bool _publicVerifying = false;
  PublicTunnelMode _tunnelMode = PublicTunnelMode.auto;
  String? _activeTunnelLabel;
  final _cfToken = TextEditingController();
  final _cfDomain = TextEditingController();

  bool _loading = true;
  bool _working = false;
  bool _refreshing = false;
  bool _onPhone = true;
  bool _advancedOpen = false;
  bool _pairingOpen = false;
  bool _useLocalManifest = false;
  int _generation = 0;

  bool get _running => _status['job'] == 'running';

  @override
  void initState() {
    super.initState();
    if (widget.initialCommit != null) {
      _fields['revision']!.text = widget.initialCommit!;
    }
    if (widget.initialRepo != null) {
      _activeProjectId = _projectSlug(widget.initialRepo!.fullName);
    }
    if (widget.initialTemplate != null) {
      final tpl = widget.initialTemplate!;
      _runtime = 'image';
      _fields['image']!.text = tpl.image;
      _fields['port']!.text = '${tpl.port}';
      _fields['health-path']!.text = tpl.healthPath;
      _fields['cpu-cores']!.text =
          tpl.cpuCores == tpl.cpuCores.roundToDouble()
          ? '${tpl.cpuCores.toInt()}'
          : '${tpl.cpuCores}';
      _fields['memory-mib']!.text = '${tpl.memoryMib}';
      _activeProjectId = _projectSlug(tpl.id);
    } else if (widget.initialImage != null) {
      _runtime = 'image';
      _fields['image']!.text = widget.initialImage!;
      if (widget.initialPort != null) {
        _fields['port']!.text = widget.initialPort!;
      }
      if (widget.initialHealthPath != null) {
        _fields['health-path']!.text = widget.initialHealthPath!;
      }
      _activeProjectId = _projectSlug(widget.initialImage!);
    }
    HostPlatform.channel.setMethodCallHandler(_handleHostCall);
    unawaited(_initialize());
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_running && !_working) unawaited(_refresh());
    });
  }

  Future<dynamic> _handleHostCall(MethodCall call) async {
    if (call.method == 'vmStateChanged' && call.arguments is Map && mounted) {
      final status = VmRuntimeStatus.fromMap(
        call.arguments as Map<Object?, Object?>,
      );
      setState(() => _vmStatus = status);
    }
  }

  String _projectSlug(String fullName) {
    final cleaned = fullName
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (cleaned.isEmpty) return 'app';
    return cleaned.substring(0, min(60, cleaned.length));
  }

  Future<void> _initialize() async {
    try {
      await _refreshVmStatus();
      await _restorePairing();
      if (_vmStatus?.isRunning == true && _runner != null) {
        if (widget.initialRepo != null && _importedRevision == null) {
          await _importAndPreviewSelected();
        } else if (widget.initialTemplate != null ||
            widget.initialImage != null) {
          await _previewInternal();
        }
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refreshVmStatus() async {
    try {
      final status = await _platform.vmStatus();
      if (mounted) setState(() => _vmStatus = status);
    } catch (_) {}
  }

  Future<void> _restorePairing() async {
    try {
      final saved = await _platform.readRunnerPairing();
      if (!mounted || saved == null) return;
      final decoded = jsonDecode(saved) as Map<String, dynamic>;
      _address.text = decoded['address'] as String;
      final fingerprint = decoded['fingerprint'] as String?;
      final token = decoded['token'] as String;
      final runner = fingerprint == null
          ? BackendRunner(_address.text, token)
          : BackendRunner.phone(token, fingerprint);
      _onPhone = runner.onPhone;
      _runner = runner;
      if (!_onPhone || _vmStatus?.isRunning == true || _vmStatus == null) {
        await _refresh();
        unawaited(_loadResources());
      }
    } catch (_) {
      if (mounted) _error = 'Could not restore the runner connection.';
    }
  }

  Future<void> _action(Future<void> Function() task) async {
    if (_working) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await task();
    } catch (error) {
      if (mounted) {
        setState(() => _error = redactSecrets(_errorMessage(error)));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _errorMessage(Object error) {
    if (error is FormatException) return error.message;
    if (error is PlatformException) {
      return error.message ?? 'The phone runtime action failed.';
    }
    return 'The runner action could not be completed.';
  }

  Future<void> _setupDockerVm() => _action(() async {
    try {
      await widget.engine?.platform.notifications();
      final url = _useLocalManifest
          ? HostPlatform.localManifestUrl
          : HostPlatform.defaultManifestUrl;
      final updated = await _platform.vmSetup(url);
      if (!mounted) return;
      setState(() => _vmStatus = updated);
      await _bootAndConnectInternal();
    } finally {
      await _refreshVmStatus();
    }
  });

  Future<void> _startDockerVm() => _action(() async {
    try {
      await widget.engine?.platform.notifications();
      await _bootAndConnectInternal();
    } finally {
      await _refreshVmStatus();
    }
  });

  Future<void> _bootAndConnectInternal() async {
    setState(() => _deployStage = 'Booting ARM64 Docker VM');
    final vm = await _platform.vmStart();
    if (!mounted) return;
    setState(() => _vmStatus = vm);
    await _restorePairing();
    if (_runner == null) {
      throw const FormatException(
        'Could not bootstrap phone runner credentials.',
      );
    }
    await _refresh();
    await _loadResources();
    if (widget.initialRepo != null && _importedRevision == null) {
      await _importAndPreviewSelected();
    } else if (widget.initialTemplate != null || widget.initialImage != null) {
      await _previewInternal();
    }
  }

  Future<void> _importAndPreviewSelected() async {
    final repo = widget.initialRepo;
    final engine = widget.engine;
    final runner = _runner;
    if (repo == null || engine == null || runner == null) return;

    final branch = widget.initialBranch ?? repo.branch;
    final token = repo.private ? await engine.auth.currentToken() : null;
    setState(() => _deployStage = 'Resolving commit');
    final sha =
        widget.initialCommit ??
        await engine.github.commit(repo.fullName, branch, token);

    setState(() => _deployStage = 'Importing repository into VM');
    final tmpDir = Directory.systemTemp.createTempSync('deployee-bk-');
    try {
      final zipFile = File('${tmpDir.path}/repo.zip');
      await engine.github.download(
        repo.fullName,
        sha,
        token,
        zipFile,
        (_, _) {},
        (_) {},
      );
      final bytes = await zipFile.readAsBytes();
      final projectId = _activeProjectId ?? _projectSlug(repo.fullName);
      await runner.importArchive(
        archiveBytes: bytes,
        project: projectId,
        revision: sha,
        repoName: repo.fullName,
        branch: branch,
      );
      _activeProjectId = projectId;
      _importedRevision = sha;
      _fields['revision']!.text = sha;
      setState(() => _deployStage = 'Previewing build plan');
      final preview = await runner.request('plan', {
        ..._settings,
        if (_activeProjectId != null) 'project': _activeProjectId,
      });
      if (mounted) {
        setState(() {
          _plan = preview;
          _deployStage = null;
        });
      }
    } finally {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    }
  }

  Future<void> _connect() => _action(() async {
    final token = _code.text.trim();
    final runner = _onPhone
        ? BackendRunner.phone(token, _fingerprint.text)
        : BackendRunner(_address.text, token);
    final status = await runner.request('status');
    final resources = runner.onPhone ? await runner.request('resources') : null;
    if (!mounted) return;
    await _platform.writeRunnerPairing(
      jsonEncode({
        'address': runner.address.toString(),
        'token': runner.token,
        if (runner.onPhone) 'fingerprint': runner.fingerprint,
      }),
    );
    if (!mounted) return;
    _code.clear();
    _fingerprint.clear();
    setState(() {
      _runner = runner;
      _status = status;
      _resources = resources;
    });
    if (resources == null) unawaited(_loadResources());
  });

  Future<void> _disconnect() => _action(() async {
    await _stopPublicTunnel();
    await _platform.writeRunnerPairing(null);
    if (!mounted) return;
    _generation++;
    _environment.clear();
    _envRows.clear();
    for (final field in _fields.values) {
      field.clear();
    }
    setState(() {
      _runner = null;
      _status = {};
      _resources = null;
      _resourceError = null;
      _plan = null;
      _runtime = null;
      _runtimeLogs = null;
    });
  });

  Future<void> _refresh() async {
    final runner = _runner;
    if (runner == null || _refreshing) return;
    _refreshing = true;
    final generation = _generation;
    try {
      final status = await runner.request(
        'status',
        null,
        _activeProjectId == null ? null : {'project': _activeProjectId!},
      );
      if (!mounted || _runner != runner || generation != _generation) return;
      final wasRunning = _status['job'] == 'running';
      final nowRunning = status['job'] == 'running';
      setState(() {
        if (wasRunning && !nowRunning) {
          _runtimeLogs = null;
          _deployStage = null;
        }
        _status = status;
        _error = null;
      });
    } catch (error) {
      if (mounted && _runner == runner && generation == _generation) {
        setState(() => _error = redactSecrets(_errorMessage(error)));
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _loadResources() async {
    final runner = _runner;
    if (runner == null) return;
    try {
      final resources = await runner.request('resources');
      if (!mounted || _runner != runner) return;
      setState(() {
        _resources = resources;
        _resourceError = null;
      });
    } catch (error) {
      if (!mounted || _runner != runner) return;
      setState(() {
        _resources = null;
        _resourceError = _errorMessage(error);
      });
    }
  }

  Map<String, Object?> get _settings => {
    for (final entry in _fields.entries)
      if (entry.value.text.trim().isNotEmpty)
        entry.key: entry.value.text.trim(),
    if (_runtime != null) 'runtime': _runtime,
    if (_activeProjectId != null) 'project': _activeProjectId,
  };

  Future<void> _previewInternal() async {
    if (_runner == null && _onPhone) {
      await _bootAndConnectInternal();
    }
    if (widget.initialRepo != null &&
        _importedRevision == null &&
        _runtime != 'image') {
      await _importAndPreviewSelected();
      return;
    }
    setState(() => _plan = null);
    final preview = await _runner!.request('plan', _settings);
    final resources = _resources;
    if (resources != null) {
      final cores = resources['cpu_cores'] as num;
      final memory = resources['memory_mib'] as num;
      if ((preview['cpu_cores'] as num) > cores ||
          (preview['memory_mib'] as num) > memory) {
        throw FormatException(
          'Choose limits within $cores CPU cores and $memory MiB of RAM.',
        );
      }
    }
    if (mounted) setState(() => _plan = preview);
  }

  Future<void> _preview() => _action(_previewInternal);

  Map<String, String> _readEnvironment() {
    final result = <String, String>{};
    for (final row in _envRows) {
      if (result.containsKey(row.key)) {
        throw FormatException('Enter ${row.key} only once.');
      }
      result[row.key] = row.value;
    }
    for (final line in _environment.text.split('\n')) {
      if (line.trim().isEmpty) continue;
      final split = line.indexOf('=');
      if (split < 1) {
        throw const FormatException(
          'Enter each environment variable as NAME=value.',
        );
      }
      final key = line.substring(0, split).trim();
      if (result.containsKey(key)) {
        throw FormatException('Enter $key only once.');
      }
      result[key] = line.substring(split + 1).replaceFirst(RegExp(r'\r$'), '');
    }
    return result;
  }

  void _addEnvRow() {
    final k = _envKey.text.trim();
    final v = _envValue.text;
    if (k.isEmpty) return;
    if (!RegExp(r'^[A-Za-z_][A-Za-z_0-9]*$').hasMatch(k) || k == 'PORT') {
      setState(() => _error = 'Enter a valid env name (PORT is reserved).');
      return;
    }
    setState(() {
      _error = null;
      _envRows.removeWhere((row) => row.key == k);
      _envRows.add((key: k, value: v));
      _envKey.clear();
      _envValue.clear();
    });
  }

  Future<void> _launch(String action) => _action(() async {
    final payload = action == 'deploy'
        ? <String, Object?>{
            ..._settings,
            'revision': _plan!['revision'],
            'env': _readEnvironment(),
          }
        : <String, Object?>{
            if (_activeProjectId != null) 'project': _activeProjectId,
          };
    setState(
      () => _deployStage = action == 'deploy'
          ? 'Building and health-checking container'
          : 'Rolling back to previous release',
    );
    await _runner!.request(action, payload);
    if (!mounted) return;
    _generation++;
    if (action == 'deploy') {
      _environment.clear();
      _envRows.clear();
    }
    setState(() {
      _status = {..._status, 'job': 'running', 'output': ''};
      _runtimeLogs = null;
    });
  });

  Future<void> _stopActive() => _action(() async {
    await _stopPublicTunnel();
    if (_runner != null && _status['active'] != null) {
      await _runner!.request('stop', {
        if (_activeProjectId != null) 'project': _activeProjectId,
      });
      await _refresh();
    }
    if (_onPhone && _vmStatus?.isRunning == true) {
      final stopped = await _platform.vmStop();
      if (mounted) setState(() => _vmStatus = stopped);
    }
  });

  Future<void> _showLogs() => _action(() async {
    final result = await _runner!.request(
      'logs',
      null,
      _activeProjectId == null ? null : {'project': _activeProjectId!},
    );
    if (mounted) {
      setState(() {
        _runtimeLogs = redactSecrets(result['output'] as String? ?? '');
      });
    }
  });

  Future<void> _togglePublicTunnel(bool enabled) async {
    if (!enabled) {
      await _stopPublicTunnel();
      return;
    }
    final workloadPort = (_status['workload_port'] as num?)?.toInt() ?? 18080;
    setState(() {
      _publicEnabled = true;
      _publicVerifying = true;
      _error = null;
    });
    try {
      Uri? url;
      String? label;
      var alreadyVerified = false;

      if (_tunnelMode != PublicTunnelMode.pinggy && _runner != null) {
        try {
          final payload = <String, Object?>{
            'mode': _tunnelMode == PublicTunnelMode.cloudflareNamed
                ? 'named'
                : 'quick',
          };
          if (_tunnelMode == PublicTunnelMode.cloudflareNamed) {
            final tok = _cfToken.text.trim();
            if (tok.isEmpty) {
              throw const FormatException(
                'Enter your Cloudflare Tunnel token.',
              );
            }
            payload['token'] = tok;
            final dom = _cfDomain.text.trim();
            if (dom.isNotEmpty) {
              payload['custom_domain'] = dom;
            }
          }
          final res = await _runner!.request('tunnel/start', payload);
          final rawUrl = res['url'] as String?;
          if (rawUrl != null && rawUrl.isNotEmpty) {
            url = Uri.tryParse(rawUrl);
          }
          alreadyVerified = res['verified'] == true;
          label = _tunnelMode == PublicTunnelMode.cloudflareNamed
              ? 'Cloudflare Custom'
              : 'Cloudflare Quick';
        } on FormatException catch (err) {
          final isUnavailable =
              err.message.contains('not installed') ||
              err.message.contains('Unknown runner endpoint');
          if (_tunnelMode == PublicTunnelMode.cloudflareNamed || !isUnavailable) {
            rethrow;
          }
        }
      }

      if (url == null) {
        final tunnel = PinggyProvider(workloadPort);
        _tunnel = tunnel;
        url = await tunnel.connect();
        label = 'Pinggy';
      }

      final verified = alreadyVerified || await _verifyPublicUrl(url);
      if (!verified) {
        throw const FormatException(
          'Public HTTPS tunnel opened but did not serve the active release.',
        );
      }
      if (mounted) {
        setState(() {
          _publicUrl = url;
          _activeTunnelLabel = label;
          _publicVerifying = false;
        });
      }
    } catch (err) {
      await _stopPublicTunnel();
      if (mounted) {
        setState(() {
          _error = redactSecrets(_errorMessage(err), [_cfToken.text.trim()]);
          _publicVerifying = false;
        });
      }
    }
  }

  Future<bool> _verifyPublicUrl(Uri url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final healthPath =
          (_status['active'] as Map<String, dynamic>?)?['health_path']
              as String? ??
          '/';
      final req = await client.getUrl(url.replace(path: healthPath));
      final resp = await req.close().timeout(const Duration(seconds: 8));
      await resp.drain<void>();
      return resp.statusCode >= 200 && resp.statusCode < 400;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _stopPublicTunnel() async {
    final tunnel = _tunnel;
    _tunnel = null;
    if (mounted) {
      setState(() {
        _publicEnabled = false;
        _publicUrl = null;
        _activeTunnelLabel = null;
        _publicVerifying = false;
      });
    }
    await tunnel?.close();
    if (_runner != null) {
      unawaited(_runner!.request('tunnel/stop', {}).catchError((_) => <String, dynamic>{}));
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    HostPlatform.channel.setMethodCallHandler(null);
    unawaited(_tunnel?.close());
    _address.dispose();
    _code.dispose();
    _fingerprint.dispose();
    _environment.dispose();
    _envKey.dispose();
    _envValue.dispose();
    _cfToken.dispose();
    _cfDomain.dispose();
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String _formatMiB(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MiB';

  String _formatGiB(int bytes) =>
      '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';

  String _formatSpeed(int bytesPerSec) {
    if (bytesPerSec <= 0) return '';
    if (bytesPerSec < 1024 * 1024) {
      return '${(bytesPerSec / 1024).toStringAsFixed(0)} KiB/s';
    }
    return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MiB/s';
  }

  List<PipelineStep> _pipelineSteps(VmRuntimeStatus? vm) {
    final phase = vm?.phase ?? 'stopped';
    final vmReady = vm?.isRunning == true || !_onPhone;
    final imported = _importedRevision != null || _runtime == 'image';
    final job = _status['job'] as String?;
    final hasActive = _status['active'] != null;

    PipelineStageState s(int idx, int current) {
      if (vm?.state == 'error' && idx == current) return PipelineStageState.error;
      if (idx < current) return PipelineStageState.done;
      if (idx == current) return PipelineStageState.active;
      return PipelineStageState.pending;
    }

    var current = 0;
    if (vm?.payloadInstalled == true) current = 2;
    if (phase == 'downloading') current = 0;
    if (phase == 'verifying' || phase == 'extracting') current = 1;
    if (phase == 'booting' || phase == 'probing') current = 2;
    if (vmReady) current = imported ? 4 : 3;
    if (vmReady && job == 'running') {
      current = (_deployStage?.contains('health') ?? false) ? 5 : 4;
    }
    if (vmReady && hasActive && job != 'running') current = 6;

    return [
      PipelineStep('Download', s(0, current)),
      PipelineStep('Verify', s(1, current)),
      PipelineStep('Boot VM', s(2, current)),
      PipelineStep('Import', s(3, current)),
      PipelineStep('Build', s(4, current)),
      PipelineStep('Health Check', s(5, current)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final vm = _vmStatus;
    final phoneVmReady = !_onPhone || vm == null || vm.isRunning;
    final connected = _runner != null && phoneVmReady;
    final pipelineActive =
        _working || _running || (vm?.isDownloading ?? false) || (vm?.isBooting ?? false);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Backend deployments'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Center(
              child: ConsoleBadge(
                connected
                    ? 'VM Ready'
                    : (vm?.isBooting ?? false)
                    ? 'VM Booting'
                    : (vm?.isDownloading ?? false)
                    ? 'Setting up'
                    : 'Stopped',
                connected
                    ? ConsoleTokens.live
                    : (vm?.isBooting ?? false) || (vm?.isDownloading ?? false)
                    ? ConsoleTokens.booting
                    : ConsoleTokens.textMuted,
                pulse: connected || (vm?.isBooting ?? false),
              ),
            ),
          ),
          if (connected)
            IconButton(
              tooltip: 'Refresh runner',
              onPressed: _working
                  ? null
                  : () async {
                      await Future.wait([_refresh(), _loadResources()]);
                    },
              icon: const Icon(Icons.refresh, size: 19),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
              children: [
                if (widget.initialRepo != null ||
                    widget.initialTemplate != null ||
                    widget.initialImage != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: ConsoleCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.initialTemplate?.name ??
                                widget.initialRepo?.fullName ??
                                widget.initialImage!,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            widget.initialTemplate != null
                                ? '${widget.initialTemplate!.image} · :${widget.initialTemplate!.port}'
                                : widget.initialRepo != null
                                ? 'Branch ${widget.initialBranch ?? widget.initialRepo!.branch}'
                                      '${widget.initialCommit == null ? '' : ' · Commit ${_shortRevision(widget.initialCommit)}'}'
                                : 'Prebuilt ARM64 image · :${widget.initialPort ?? '8080'}',
                            style: ConsoleTokens.mono.copyWith(
                              color: ConsoleTokens.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (pipelineActive) ...[
                  ConsoleCard(
                    borderColor: ConsoleTokens.booting.withValues(alpha: 0.30),
                    child: PipelineStepper(
                      steps: _pipelineSteps(vm),
                      active: pipelineActive,
                      progress: (vm?.isDownloading ?? false) &&
                              vm!.downloadBytes > 0
                          ? (vm.downloadedBytes / vm.downloadBytes)
                          : null,
                      detailText: _deployStage ??
                          (vm?.isDownloading == true
                              ? '${vm!.stage} · ${_formatMiB(vm.downloadedBytes)} / ${_formatMiB(vm.downloadBytes)} ${_formatSpeed(vm.speedBytesPerSec)}'
                              : vm?.stage),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: ConsoleCard(
                        color: ConsoleTokens.error.withValues(alpha: 0.08),
                        borderColor: ConsoleTokens.error.withValues(alpha: 0.30),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.error_outline,
                              size: 16,
                              color: ConsoleTokens.error,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                error,
                                style: const TextStyle(
                                  color: ConsoleTokens.error,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ConsoleSwitcher(
                  child: !connected
                      ? KeyedSubtree(
                          key: const ValueKey('setup-or-pairing'),
                          child: _setupOrPairing(),
                        )
                      : Column(
                          key: const ValueKey('connected-console'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _releases(),
                            const SizedBox(height: 12),
                            _configuration(),
                            const SizedBox(height: 12),
                            _logs(),
                            if (!_onPhone) ...[
                              const SizedBox(height: 8),
                              TextButton(
                                onPressed: _working ? null : _disconnect,
                                child: const Text('Forget runner'),
                              ),
                            ],
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _setupOrPairing() {
    final vm = _vmStatus;
    return ConsoleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const ConsoleSectionHeader('Where should Docker run?'),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('This phone')),
              ButtonSegment(value: false, label: Text('Remote host')),
            ],
            selected: {_onPhone},
            onSelectionChanged: _working
                ? null
                : (selection) {
                    _code.clear();
                    setState(() {
                      _onPhone = selection.single;
                      _error = null;
                    });
                  },
          ),
          if (_onPhone) ...[
            const SizedBox(height: 16),
            const ConsoleSectionHeader('On-device Docker'),
            const SizedBox(height: 8),
            if (vm != null && !vm.supported) ...[
              Text(
                vm.reason ??
                    'Embedded Docker VM is not supported on this device.',
                style: const TextStyle(color: ConsoleTokens.booting),
              ),
              const SizedBox(height: 10),
              const Text(
                'Static site hosting remains available on this phone, or you can deploy backends to a remote Docker host.',
                style: ConsoleTokens.bodyMuted,
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: () => setState(() => _onPhone = false),
                child: const Text('Use remote runner'),
              ),
            ] else if (vm != null && !vm.payloadInstalled) ...[
              Text(
                'Isolated ARM64 Alpine + Docker Engine inside DePloyee.\n'
                'Download size: ${_formatMiB(vm.downloadBytes)} · '
                'Required free space: ${_formatGiB(vm.requiredStorageBytes)} '
                '(available: ${_formatGiB(vm.availableStorageBytes)}).',
                style: ConsoleTokens.bodyMuted,
              ),
              const SizedBox(height: 12),
              if (vm.isDownloading) ...[
                Text(
                  vm.stage,
                  style: ConsoleTokens.mono.copyWith(fontSize: 12),
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: vm.downloadBytes > 0
                      ? (vm.downloadedBytes / vm.downloadBytes).clamp(0.0, 1.0)
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  '${_formatMiB(vm.downloadedBytes)} / ${_formatMiB(vm.downloadBytes)} ${_formatSpeed(vm.speedBytesPerSec)}',
                  style: ConsoleTokens.mono.copyWith(
                    fontSize: 11,
                    color: ConsoleTokens.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => _platform.vmCancelSetup(),
                  child: const Text('Cancel download'),
                ),
              ] else ...[
                TactilePress(
                  onTap: _working ? null : _setupDockerVm,
                  child: FilledButton.icon(
                    onPressed: _working ? null : _setupDockerVm,
                    icon: const Icon(
                      Icons.download_for_offline_outlined,
                      size: 16,
                    ),
                    label: Text(
                      vm.state == 'error'
                          ? 'Retry Docker setup'
                          : 'Set up Docker on this phone',
                    ),
                  ),
                ),
                if (kDebugMode) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _useLocalManifest,
                    onChanged: _working
                        ? null
                        : (v) => setState(() => _useLocalManifest = v),
                    title: const Text(
                      'Use local dev manifest (127.0.0.1:18787)',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ],
            ] else if (vm != null) ...[
              if (vm.killedUnexpectedly)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: ConsoleBadge(
                    'Stopped unexpectedly by Android',
                    ConsoleTokens.booting,
                  ),
                ),
              Text(vm.stage, style: ConsoleTokens.bodyMuted),
              const SizedBox(height: 12),
              TactilePress(
                onTap: _working || vm.isBooting ? null : _startDockerVm,
                child: FilledButton.icon(
                  onPressed: _working || vm.isBooting ? null : _startDockerVm,
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: Text(
                    vm.killedUnexpectedly
                        ? 'Resume Docker VM'
                        : vm.state == 'error'
                        ? 'Retry starting Docker VM'
                        : 'Start Docker VM',
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            ConsoleDrawer(
              title: 'Manual runner pairing',
              expanded: _pairingOpen,
              onToggle: () => setState(() => _pairingOpen = !_pairingOpen),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _fingerprint,
                    enabled: !_working,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Certificate fingerprint',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _code,
                    enabled: !_working,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Pairing code',
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: _working ? null : _connect,
                    child: const Text('Connect runner'),
                  ),
                ],
              ),
            ),
          ] else ...[
            const SizedBox(height: 12),
            const ConsoleBadge(
              'Runs on remote server',
              ConsoleTokens.textSecondary,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _address,
              enabled: !_working,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Runner address',
                hintText: 'https://runner.example.com',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _code,
              enabled: !_working,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Pairing code'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _working ? null : _connect,
              child: const Text('Connect runner'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _releases() {
    final active = _status['active'] as Map<String, dynamic>?;
    final previous = _status['previous'] as Map<String, dynamic>?;
    final stats = _status['container_stats'] as Map<String, dynamic>?;
    final workloadPort = (_status['workload_port'] as num?)?.toInt() ?? 18080;
    final localEndpoint = Uri.parse('http://127.0.0.1:$workloadPort/');
    return ConsoleCard(
      borderColor: active != null
          ? ConsoleTokens.live.withValues(alpha: 0.30)
          : ConsoleTokens.border,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: ConsoleSectionHeader(
                  _status['project'] as String? ?? 'Runner',
                ),
              ),
              ConsoleBadge(
                active != null ? 'LIVE' : 'STANDBY',
                active != null ? ConsoleTokens.live : ConsoleTokens.textMuted,
                pulse: active != null,
                mono: true,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _runner!.onPhone
                ? 'On-device Docker (ARM64 VM on this phone)'
                : 'Runs on remote server',
            style: ConsoleTokens.bodyMuted,
          ),
          const SizedBox(height: 12),
          if (active == null)
            const Text('No active release yet.', style: ConsoleTokens.bodyMuted)
          else ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ConsoleChip(
                  _shortRevision(active['revision']),
                  icon: Icons.commit,
                ),
                ConsoleChip(':${active['host_port']}'),
                if (active['cpu_cores'] != null)
                  ConsoleChip(
                    '${active['cpu_cores']} CPU · ${active['memory_mib']} MiB',
                  ),
                if (stats != null)
                  ConsoleChip(
                    '${stats['cpu_percent']} · ${stats['memory_usage']}',
                    color: ConsoleTokens.live,
                  ),
              ],
            ),
            if (active['image_digest'] != null) ...[
              const SizedBox(height: 6),
              Text(
                '${active['image']} (${_shortRevision(active['image_digest'])})',
                style: ConsoleTokens.mono.copyWith(
                  color: ConsoleTokens.textMuted,
                  fontSize: 11,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const ConsoleSectionHeader('Verified local URL'),
            const SizedBox(height: 4),
            SelectableText(localEndpoint.toString(), style: ConsoleTokens.mono),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => launchUrl(
                    localEndpoint,
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.open_in_new, size: 15),
                  label: const Text('Open local URL'),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(text: localEndpoint.toString()),
                    );
                    _message(context, 'Local URL copied.');
                  },
                  icon: const Icon(Icons.copy, size: 15),
                  label: const Text('Copy'),
                ),
              ],
            ),
            if (_runner!.onPhone) ...[
              const Divider(height: 20),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _publicEnabled,
                onChanged: _working ? null : _togglePublicTunnel,
                title: const Text(
                  'Public HTTPS',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  _publicVerifying
                      ? 'Opening & verifying public HTTPS tunnel…'
                      : 'Cloudflare (no 60m limit) with Pinggy fallback · workload port only',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (!_publicEnabled) ...[
                SegmentedButton<PublicTunnelMode>(
                  segments: const [
                    ButtonSegment(
                      value: PublicTunnelMode.auto,
                      label: Text('Auto'),
                    ),
                    ButtonSegment(
                      value: PublicTunnelMode.cloudflareNamed,
                      label: Text('CF Custom'),
                    ),
                    ButtonSegment(
                      value: PublicTunnelMode.pinggy,
                      label: Text('Pinggy'),
                    ),
                  ],
                  selected: {_tunnelMode},
                  onSelectionChanged: _working
                      ? null
                      : (val) => setState(() => _tunnelMode = val.first),
                ),
                if (_tunnelMode == PublicTunnelMode.cloudflareNamed) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _cfToken,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Cloudflare Tunnel Token',
                      hintText: 'eyJhIjoi…',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _cfDomain,
                    decoration: const InputDecoration(
                      labelText: 'Custom Domain (optional)',
                      hintText: 'https://api.example.com',
                    ),
                  ),
                ],
              ],
              if (_publicUrl != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (_activeTunnelLabel != null) ...[
                      ConsoleBadge(
                        _activeTunnelLabel!,
                        ConsoleTokens.live,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: SelectableText(
                        _publicUrl.toString(),
                        style: ConsoleTokens.mono.copyWith(
                          color: ConsoleTokens.live,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: _publicUrl.toString()),
                        );
                        _message(context, 'Public HTTPS URL copied.');
                      },
                      icon: const Icon(Icons.copy, size: 15),
                      label: const Text('Copy'),
                    ),
                  ],
                ),
              ],
            ],
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (previous != null)
                OutlinedButton.icon(
                  onPressed: _working || _running
                      ? null
                      : () => _launch('rollback'),
                  icon: const Icon(Icons.restore, size: 16),
                  label: Text(
                    'Roll back to ${_shortRevision(previous['revision'])}',
                  ),
                ),
              if (active != null || (_onPhone && _vmStatus?.isRunning == true))
                ConsoleDangerButton(
                  label: 'Stop',
                  onPressed: _working ? null : _stopActive,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _configuration() {
    final disabled = _working || _running;
    final plan = _plan;
    final maxCores = ((_resources?['cpu_cores'] as num?)?.toDouble() ?? 4.0)
        .clamp(0.5, 8.0);
    final maxMem = ((_resources?['memory_mib'] as num?)?.toInt() ?? 2048)
        .clamp(128, 8192);
    final currentCores =
        (double.tryParse(_fields['cpu-cores']!.text) ?? 1.0).clamp(0.5, maxCores);
    final currentMem =
        (int.tryParse(_fields['memory-mib']!.text) ?? 512).clamp(64, maxMem);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConsoleCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const ConsoleSectionHeader('Deploy'),
              const SizedBox(height: 10),
              if (plan == null)
                TactilePress(
                  onTap: disabled ? null : _preview,
                  child: FilledButton(
                    onPressed: disabled ? null : _preview,
                    child: const Text('Preview deployment'),
                  ),
                )
              else ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ConsoleChip(
                      '${plan['runtime']}${plan['version'] == null ? '' : ' ${plan['version']}'}',
                    ),
                    ConsoleChip(_shortRevision(plan['revision'])),
                    ConsoleChip(
                      '${plan['cpu_cores']} CPU · ${plan['memory_mib']} MiB',
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  plan['reason'] == 'explicit runtime'
                      ? 'Runtime set explicitly'
                      : 'Detected from ${plan['reason']}',
                  style: ConsoleTokens.bodyMuted,
                ),
                const SizedBox(height: 12),
                TactilePress(
                  onTap: disabled ? null : () => _launch('deploy'),
                  child: FilledButton.icon(
                    onPressed: disabled ? null : () => _launch('deploy'),
                    icon: const Icon(Icons.rocket_launch_outlined, size: 16),
                    label: const Text('Deploy this commit'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        ConsoleDrawer(
          title: 'Advanced',
          subtitle: _resources == null
              ? (_resourceError ?? 'Build overrides, env vars, cgroup limits')
              : '${_runner!.onPhone ? 'Phone VM' : 'Runs on remote server'} · ${_resources!['cpu_cores']} cores · ${_resources!['memory_mib']} MiB RAM',
          expanded: _advancedOpen,
          onToggle: () => setState(() => _advancedOpen = !_advancedOpen),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _runtime ?? 'auto',
                dropdownColor: ConsoleTokens.elevated,
                decoration: const InputDecoration(labelText: 'Runtime'),
                items: const [
                  DropdownMenuItem(
                    value: 'auto',
                    child: Text('Detect automatically'),
                  ),
                  DropdownMenuItem(value: 'node', child: Text('Node.js')),
                  DropdownMenuItem(value: 'python', child: Text('Python')),
                  DropdownMenuItem(
                    value: 'docker',
                    child: Text('Dockerfile / Containerfile'),
                  ),
                  DropdownMenuItem(
                    value: 'image',
                    child: Text('Prebuilt ARM64 image'),
                  ),
                ],
                onChanged: disabled
                    ? null
                    : (value) => setState(() {
                        _runtime = value == 'auto' ? null : value;
                        _plan = null;
                      }),
              ),
              if (_runtime == 'image') ...[
                const SizedBox(height: 10),
                _field(
                  'image',
                  'Container image (ARM64)',
                  'nginx:alpine',
                  disabled,
                ),
              ],
              const SizedBox(height: 10),
              _field('revision', 'Branch or commit', 'HEAD', disabled),
              const SizedBox(height: 10),
              _field('directory', 'Project directory', '.', disabled),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'CPU cap: ${currentCores.toStringAsFixed(1)} cores',
                      style: ConsoleTokens.mono.copyWith(fontSize: 11),
                    ),
                  ),
                  Text(
                    'Max $maxCores',
                    style: ConsoleTokens.mono.copyWith(
                      fontSize: 11,
                      color: ConsoleTokens.textMuted,
                    ),
                  ),
                ],
              ),
              Slider(
                value: currentCores,
                min: 0.5,
                max: maxCores,
                divisions: ((maxCores - 0.5) / 0.5).round().clamp(1, 16),
                onChanged: disabled
                    ? null
                    : (val) => setState(() {
                        _fields['cpu-cores']!.text = val.toStringAsFixed(1);
                        _plan = null;
                      }),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'RAM cap: $currentMem MiB',
                      style: ConsoleTokens.mono.copyWith(fontSize: 11),
                    ),
                  ),
                  Text(
                    'Max $maxMem MiB',
                    style: ConsoleTokens.mono.copyWith(
                      fontSize: 11,
                      color: ConsoleTokens.textMuted,
                    ),
                  ),
                ],
              ),
              Slider(
                value: currentMem.toDouble(),
                min: 64,
                max: maxMem.toDouble(),
                divisions: ((maxMem - 64) ~/ 64).clamp(1, 32),
                onChanged: disabled
                    ? null
                    : (val) => setState(() {
                        _fields['memory-mib']!.text = '${val.round()}';
                        _plan = null;
                      }),
              ),
              const SizedBox(height: 8),
              _field('cpu-cores', 'Maximum CPU cores', 'Default 1', disabled),
              const SizedBox(height: 10),
              _field('memory-mib', 'Maximum RAM (MiB)', 'Default 512', disabled),
              const SizedBox(height: 10),
              _field(
                'version',
                'Runtime version',
                'Use runtime default',
                disabled,
              ),
              const SizedBox(height: 10),
              _field(
                'install',
                'Install command',
                'Use detected command',
                disabled,
              ),
              const SizedBox(height: 10),
              _field(
                'build',
                'Build command',
                'Use detected command',
                disabled,
              ),
              const SizedBox(height: 10),
              _field(
                'start',
                'Start command',
                'Use detected command',
                disabled,
              ),
              const SizedBox(height: 10),
              _field('health-path', 'Health check path', '/', disabled),
              const SizedBox(height: 10),
              _field('port', 'Container port', '8080', disabled),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(
                    child: ConsoleSectionHeader('Environment variables'),
                  ),
                  IconButton(
                    tooltip: _maskEnvSecrets ? 'Show values' : 'Mask values',
                    onPressed: () =>
                        setState(() => _maskEnvSecrets = !_maskEnvSecrets),
                    icon: Icon(
                      _maskEnvSecrets
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 16,
                    ),
                  ),
                ],
              ),
              for (final entry in _envRows.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${entry.$2.key}=${_maskEnvSecrets ? '••••••••' : entry.$2.value}',
                          style: ConsoleTokens.mono,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 15),
                        onPressed: disabled
                            ? null
                            : () => setState(() => _envRows.removeAt(entry.$1)),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _envKey,
                      enabled: !disabled,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'KEY'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _envValue,
                      enabled: !disabled,
                      obscureText: _maskEnvSecrets,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'VALUE'),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Add variable',
                    onPressed: disabled ? null : _addEnvRow,
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: disabled ? null : _preview,
                child: const Text('Update preview'),
              ),
              if (_onPhone) ...[
                const Divider(height: 20),
                OutlinedButton(
                  onPressed: disabled
                      ? null
                      : () => setState(() => _onPhone = false),
                  child: const Text('Runs on remote server'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _field(String key, String label, String hint, bool disabled) =>
      TextField(
        controller: _fields[key],
        enabled: !disabled,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: switch (key) {
          'cpu-cores' => const TextInputType.numberWithOptions(decimal: true),
          'port' || 'memory-mib' => TextInputType.number,
          _ => null,
        },
        onChanged: (_) => setState(() => _plan = null),
        decoration: InputDecoration(labelText: label, hintText: hint),
      );

  Widget _logs() {
    final output = redactSecrets(_status['output'] as String? ?? '');
    return ConsoleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LiveConsole(
            title: 'Build and deploy',
            content: output,
            emptyText: 'No deployment output yet.',
            onClear: output.isEmpty
                ? null
                : () => setState(() => _status = {..._status, 'output': ''}),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _working || _status['active'] == null ? null : _showLogs,
            icon: const Icon(Icons.terminal, size: 16),
            label: const Text('Refresh runtime logs'),
          ),
          if (_runtimeLogs case final logs?) ...[
            const SizedBox(height: 10),
            LiveConsole(
              title: 'Container stdout',
              content: logs,
              emptyText: 'No runtime output yet.',
            ),
          ],
        ],
      ),
    );
  }

  String _shortRevision(Object? revision) {
    final text = revision?.toString() ?? '';
    return text.substring(0, min(text.length, 8));
  }
}
