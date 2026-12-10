part of 'app.dart';

enum _DeploySourceMode { github, image, templates }

class _DeployScreen extends StatefulWidget {
  const _DeployScreen(this.engine, this.connect);
  final DeploymentEngine engine;
  final Future<void> Function() connect;

  @override
  State<_DeployScreen> createState() => _DeployScreenState();
}

class _DeployScreenState extends State<_DeployScreen> {
  final _url = TextEditingController();
  final _search = TextEditingController();
  final _imageInput = TextEditingController(
    text: 'nginxinc/nginx-unprivileged:alpine',
  );
  final _imagePort = TextEditingController(text: '8080');
  final _imageHealth = TextEditingController(text: '/');
  final _available = <Repository>[];
  _DeploySourceMode _mode = _DeploySourceMode.github;
  String? _loadedFor;
  String _sort = 'updated', _visibility = 'all';
  String? _error;
  var _page = 1, _loadGeneration = 0;
  bool _more = true, _loading = false, _opening = false;
  DeploymentEngine get engine => widget.engine;

  @override
  void dispose() {
    _url.dispose();
    _search.dispose();
    _imageInput.dispose();
    _imagePort.dispose();
    _imageHealth.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    final token = await engine.auth.currentToken();
    if (!mounted || token == null) return;
    final account = engine.auth.profile?['login'] as String?;
    reset = reset || account != _loadedFor;
    if (!reset && (_loading || !_more)) return;
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _available.clear();
        _loadedFor = account;
        _page = 1;
        _more = true;
      }
    });
    try {
      final found = await engine.github.repositories(
        token,
        _page,
        _sort,
        _visibility,
      );
      if (!mounted ||
          generation != _loadGeneration ||
          engine.auth.profile?['login'] != account ||
          engine.auth.token == null) {
        return;
      }
      setState(() {
        _available.addAll(
          found.where(
            (repo) =>
                !_available.any((prior) => prior.fullName == repo.fullName),
          ),
        );
        _page++;
        _more = found.length == 30;
      });
    } catch (error) {
      if (error is GitHubFailure && error.status == 401) {
        await engine.auth.logout();
      }
      if (mounted && generation == _loadGeneration) {
        setState(() => _error = DeploymentEngine.friendlyError(error));
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _fromUrl() async {
    if (_opening) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      final name = Repository.parseUrl(_url.text);
      final repo = await engine.github.repository(name, null);
      if (mounted) await _configure(repo);
    } catch (error) {
      if (mounted) {
        setState(() => _error = DeploymentEngine.friendlyError(error));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _configure(Repository repo) async {
    await Navigator.of(
      context,
    ).push(ConsolePageRoute<void>(builder: (_) => _Configure(engine, repo)));
  }

  void _openImageBackend() {
    final image = _imageInput.text.trim();
    if (image.isEmpty) {
      setState(() => _error = 'Enter an ARM64 container image reference.');
      return;
    }
    setState(() => _error = null);
    Navigator.of(context).push(
      ConsolePageRoute<void>(
        builder: (_) => _BackendScreen(
          engine: engine,
          initialImage: image,
          initialPort: _imagePort.text.trim().isEmpty
              ? '8080'
              : _imagePort.text.trim(),
          initialHealthPath: _imageHealth.text.trim().isEmpty
              ? '/'
              : _imageHealth.text.trim(),
        ),
      ),
    );
  }

  void _openTemplate(Arm64Template template) {
    Navigator.of(context).push(
      ConsolePageRoute<void>(
        builder: (_) =>
            _BackendScreen(engine: engine, initialTemplate: template),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) {
      final signedIn = engine.auth.token != null;
      final currentListing = _loadedFor == engine.auth.profile?['login'];
      final query = _search.text.trim().toLowerCase();
      final visible = (currentListing ? _available : const <Repository>[])
          .where(
            (repo) =>
                '${repo.fullName} ${repo.description ?? ''} ${repo.language ?? ''}'
                    .toLowerCase()
                    .contains(query),
          );
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 26),
        children: [
          const _Heading(
            'New deployment',
            'Static sites or ARM64 containers.',
          ),
          const SizedBox(height: 16),
          TactilePress(
            onTap: () => Navigator.of(context).push(
              ConsolePageRoute<void>(
                builder: (_) => _BackendScreen(engine: engine),
              ),
            ),
            child: ConsoleCard(
              padding: EdgeInsets.zero,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    Icon(
                      Icons.dns_outlined,
                      size: 18,
                      color: ConsoleTokens.textPrimary,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Backend deployments',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Docker VM & remote runners',
                            style: TextStyle(
                              color: ConsoleTokens.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: ConsoleTokens.textMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          SegmentedButton<_DeploySourceMode>(
            segments: const [
              ButtonSegment(
                value: _DeploySourceMode.github,
                label: Text('GitHub Repo'),
              ),
              ButtonSegment(
                value: _DeploySourceMode.image,
                label: Text('Container Image'),
              ),
              ButtonSegment(
                value: _DeploySourceMode.templates,
                label: Text('Templates'),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: (selection) => setState(() {
              _mode = selection.single;
              _error = null;
            }),
          ),
          const SizedBox(height: 14),
          ConsoleSwitcher(
            child: switch (_mode) {
              _DeploySourceMode.github => Column(
                key: const ValueKey('mode-github'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConsoleCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const ConsoleSectionHeader('Public repository URL'),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _url,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          textInputAction: TextInputAction.go,
                          onSubmitted: (_) => _fromUrl(),
                          decoration: const InputDecoration(
                            hintText: 'https://github.com/owner/repository',
                            prefixIcon: Icon(Icons.link_rounded, size: 18),
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: TactilePress(
                            onTap: _opening ? null : _fromUrl,
                            child: SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                onPressed: _opening ? null : _fromUrl,
                                icon: const Icon(
                                  Icons.arrow_forward_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  _opening ? 'Resolving…' : 'Continue',
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: ConsoleTokens.booting,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  const SizedBox(height: 18),
                  const ConsoleSectionHeader('Your repositories'),
                  const SizedBox(height: 8),
                  if (!signedIn)
                    ConsoleCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Connect GitHub to list your repositories.',
                            style: ConsoleTokens.bodyMuted,
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                await widget.connect();
                                if (engine.auth.token != null) {
                                  await _load(reset: true);
                                }
                              },
                              icon: const Icon(
                                Icons.code_rounded,
                                size: 16,
                              ),
                              label: const Text('Continue with GitHub'),
                            ),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Search loaded repositories',
                        prefixIcon: Icon(Icons.search, size: 18),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 12,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DropdownButton<String>(
                          value: _sort,
                          underline: const SizedBox(),
                          dropdownColor: ConsoleTokens.elevated,
                          items: const [
                            DropdownMenuItem(
                              value: 'updated',
                              child: Text('Recently updated'),
                            ),
                            DropdownMenuItem(
                              value: 'full_name',
                              child: Text('Name'),
                            ),
                            DropdownMenuItem(
                              value: 'created',
                              child: Text('Newest created'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              _sort = value;
                              unawaited(_load(reset: true));
                            }
                          },
                        ),
                        DropdownButton<String>(
                          value: _visibility,
                          underline: const SizedBox(),
                          dropdownColor: ConsoleTokens.elevated,
                          items: const [
                            DropdownMenuItem(
                              value: 'all',
                              child: Text('All visibility'),
                            ),
                            DropdownMenuItem(
                              value: 'public',
                              child: Text('Public'),
                            ),
                            DropdownMenuItem(
                              value: 'private',
                              child: Text('Private'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              _visibility = value;
                              unawaited(_load(reset: true));
                            }
                          },
                        ),
                      ],
                    ),
                    if (_loading && _available.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: LinearProgressIndicator(),
                      ),
                    for (final entry in visible.indexed)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: StaggeredReveal(
                          index: entry.$1,
                          child: _RepoCard(
                            entry.$2,
                            engine,
                            () => _configure(entry.$2),
                          ),
                        ),
                      ),
                    if (!_loading && visible.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 14),
                        child: Text(
                          'No matching repositories in the loaded results.',
                          style: ConsoleTokens.bodyMuted,
                        ),
                      ),
                    if (_more || !currentListing)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: OutlinedButton(
                          onPressed: _loading ? null : _load,
                          child: Text(
                            _loading
                                ? 'Loading…'
                                : _page == 1
                                ? 'Load repositories'
                                : 'Load more repositories',
                          ),
                        ),
                      ),
                  ],
                ],
              ),
              _DeploySourceMode.image => ConsoleCard(
                key: const ValueKey('mode-image'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const ConsoleSectionHeader('Prebuilt ARM64 image'),
                    const SizedBox(height: 6),
                    const Text(
                      'Pulls a Linux ARM64 OCI image inside the isolated Docker VM and pins its exact digest.',
                      style: ConsoleTokens.bodyMuted,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _imageInput,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Image reference',
                        hintText: 'nginxinc/nginx-unprivileged:alpine',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _imagePort,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: const InputDecoration(
                              labelText: 'Container port',
                              hintText: '8080',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _imageHealth,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'Health check path',
                              hintText: '/',
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _error!,
                        style: const TextStyle(
                          color: ConsoleTokens.booting,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: TactilePress(
                        onTap: _openImageBackend,
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _openImageBackend,
                            icon: const Icon(
                              Icons.inventory_2_outlined,
                              size: 16,
                            ),
                            label: const Text('Continue to Docker deploy'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _DeploySourceMode.templates => Column(
                key: const ValueKey('mode-templates'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const ConsoleSectionHeader(
                    '1-Click ARM64 Templates',
                    trailing: 'DIGEST-PINNED',
                  ),
                  const SizedBox(height: 8),
                  for (final entry in curatedArm64Templates.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: StaggeredReveal(
                        index: entry.$1,
                        child: _TemplateCard(
                          template: entry.$2,
                          onDeploy: () => _openTemplate(entry.$2),
                        ),
                      ),
                    ),
                ],
              ),
            },
          ),
        ],
      );
    },
  );
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({required this.template, required this.onDeploy});

  final Arm64Template template;
  final VoidCallback onDeploy;

  @override
  Widget build(BuildContext context) => ConsoleCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                template.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ),
            ConsoleChip(template.category.toUpperCase()),
          ],
        ),
        const SizedBox(height: 4),
        Text(template.tagline, style: ConsoleTokens.bodyMuted),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ConsoleChip(template.image),
            ConsoleChip(':${template.port}'),
            ConsoleChip(template.healthPath),
            ConsoleChip('${template.cpuCores} CPU · ${template.memoryMib} MiB'),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: TactilePress(
            onTap: onDeploy,
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onDeploy,
                icon: const Icon(Icons.rocket_launch_outlined, size: 15),
                label: const Text('Deploy template'),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _RepoCard extends StatelessWidget {
  const _RepoCard(this.repo, this.engine, this.open);
  final Repository repo;
  final DeploymentEngine engine;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    final deployed = engine.projects.where(
      (item) => item.repository == repo.fullName,
    );
    final live = deployed.any(
      (project) => engine.sites.containsKey(project.id),
    );
    return ConsoleCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
        onTap: open,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    repo.private ? Icons.lock_outline : Icons.code,
                    size: 16,
                    color: ConsoleTokens.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      repo.fullName,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (live)
                    const ConsoleBadge('LIVE', ConsoleTokens.live, pulse: true),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: ConsoleTokens.textMuted,
                  ),
                ],
              ),
              if (repo.description?.isNotEmpty == true)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    repo.description!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleTokens.bodyMuted,
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                [
                  repo.language ?? 'No language',
                  repo.private ? 'Private' : 'Public',
                  repo.branch,
                  '${repo.sizeKiB} KiB',
                  if (repo.updatedAt != null)
                    repo.updatedAt!.toLocal().toString().split(' ').first,
                  if (!live && deployed.isNotEmpty) 'Saved',
                ].join(' · '),
                style: ConsoleTokens.mono.copyWith(
                  color: ConsoleTokens.textMuted,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Configure extends StatefulWidget {
  const _Configure(this.engine, this.repo);
  final DeploymentEngine engine;
  final Repository repo;
  @override
  State<_Configure> createState() => _ConfigureState();
}

class _ConfigureState extends State<_Configure> {
  final _root = TextEditingController();
  final _port = TextEditingController();
  final _form = GlobalKey<FormState>();
  late String branch = widget.repo.branch;
  final _branches = <String>{};
  var _page = 1;
  var _more = true,
      _loading = false,
      _detecting = false,
      _lan = false,
      _public = true,
      _submitting = false;
  bool? _spa;
  String? _error;
  String? _commitSha;
  String _deployKind = 'static';
  String _detectReason = 'Checking repository…';

  @override
  void initState() {
    super.initState();
    _branches.add(branch);
    unawaited(_loadBranches());
    unawaited(_inspectCommit());
  }

  @override
  void dispose() {
    _root.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _loadBranches() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final auth = widget.engine.auth;
      final token = widget.repo.private ? await auth.currentToken() : null;
      final found = await widget.engine.github.branches(
        widget.repo.fullName,
        token,
        _page,
      );
      if (!mounted) return;
      setState(() {
        _branches.addAll(found);
        _page++;
        _more = found.length == 50;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = DeploymentEngine.friendlyError(error));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _inspectCommit() async {
    final selectedBranch = branch;
    setState(() {
      _detecting = true;
      _commitSha = null;
      _detectReason = 'Resolving exact commit…';
    });
    try {
      final auth = widget.engine.auth;
      final token = widget.repo.private ? await auth.currentToken() : null;
      final sha = await widget.engine.github.commit(
        widget.repo.fullName,
        selectedBranch,
        token,
      );
      final detected = await widget.engine.github.detectDeploymentKind(
        widget.repo.fullName,
        sha,
        token,
      );
      if (!mounted || branch != selectedBranch) return;
      setState(() {
        _commitSha = sha;
        _deployKind = detected.kind;
        _detectReason = detected.reason;
      });
    } catch (_) {
      if (!mounted || branch != selectedBranch) return;
      setState(() {
        _detectReason = 'Static hosting (offline or rate-limited preview)';
      });
    } finally {
      if (mounted && branch == selectedBranch) {
        setState(() => _detecting = false);
      }
    }
  }

  Future<void> _openBackend() async {
    await Navigator.of(context).push(
      ConsolePageRoute<void>(
        builder: (_) => _BackendScreen(
          engine: widget.engine,
          initialRepo: widget.repo,
          initialBranch: branch,
          initialCommit: _commitSha,
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_submitting || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _submitting = true);
    try {
      final engine = widget.engine;
      if (_public || _lan) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              _public
                  ? 'Publish this website?'
                  : 'Share on your local network?',
            ),
            content: Text(
              _public
                  ? 'Anyone with the public URL can read the selected website files. Check that the content is ready to publish.'
                  : 'Devices on this network can request the selected website files. Check that the content is ready to share.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Deploy'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
      }
      await engine.platform.notifications();
      if (!mounted) return;
      final job = await engine.create(
        widget.repo,
        branch,
        _root.text.trim(),
        port: int.tryParse(_port.text.trim()) ?? 0,
        lan: _lan,
        public: _public,
        spa: _spa,
      );
      if (!mounted) return;
      unawaited(
        Navigator.of(context).pushReplacement(
          ConsolePageRoute<void>(
            builder: (_) => _ProjectDetails(engine, job.project),
          ),
        ),
      );
    } catch (error) {
      if (mounted) _message(context, DeploymentEngine.friendlyError(error));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Configure deployment')),
    body: SafeArea(
      child: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _Heading(
              widget.repo.fullName,
              'DePloyee pins an exact commit SHA and detects static or Docker runtime automatically.',
            ),
            const SizedBox(height: 16),
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const ConsoleSectionHeader('Source'),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: branch,
                    isExpanded: true,
                    dropdownColor: ConsoleTokens.elevated,
                    items: _branches
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(value, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null && value != branch) {
                        setState(() => branch = value);
                        unawaited(_inspectCommit());
                      }
                    },
                    decoration: const InputDecoration(labelText: 'Branch'),
                  ),
                  if (_more)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _loading ? null : _loadBranches,
                        child: Text(
                          _loading ? 'Loading branches…' : 'Load more branches',
                        ),
                      ),
                    ),
                  if (_error != null)
                    Text(
                      _error!,
                      style: const TextStyle(color: ConsoleTokens.booting),
                    ),
                  const SizedBox(height: 12),
                  const ConsoleSectionHeader('Deployment type'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ConsoleChip(_detectReason),
                      if (_commitSha != null)
                        ConsoleChip(
                          _commitSha!.substring(0, 8),
                          icon: Icons.commit,
                          color: ConsoleTokens.live,
                        ),
                    ],
                  ),
                  if (_detecting) ...[
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                  ],
                  const SizedBox(height: 10),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'static',
                        label: Text('Static site'),
                      ),
                      ButtonSegment(
                        value: 'backend',
                        label: Text('Docker backend'),
                      ),
                    ],
                    selected: {_deployKind},
                    onSelectionChanged: (selection) =>
                        setState(() => _deployKind = selection.single),
                  ),
                  if (_deployKind == 'static') ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _root,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Hosting directory',
                        hintText: 'Automatic',
                        helperText: 'Relative path, e.g. dist or docs',
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) return null;
                        try {
                          FrameworkDetector.validateRoot(value);
                          return null;
                        } on FormatException catch (error) {
                          return error.message;
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: 'auto',
                      isExpanded: true,
                      dropdownColor: ConsoleTokens.elevated,
                      items: const [
                        DropdownMenuItem(
                          value: 'auto',
                          child: Text('Automatic'),
                        ),
                        DropdownMenuItem(value: 'on', child: Text('Enable')),
                        DropdownMenuItem(value: 'off', child: Text('Disable')),
                      ],
                      onChanged: (value) =>
                          _spa = value == 'auto' ? null : value == 'on',
                      decoration: const InputDecoration(
                        labelText: 'SPA fallback',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_deployKind == 'static') ...[
              const SizedBox(height: 12),
              ConsoleCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const ConsoleSectionHeader('Network'),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _port,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'Local port',
                        hintText: 'Automatic',
                      ),
                      validator: (value) {
                        if (value == null || value.isEmpty) return null;
                        final port = int.tryParse(value);
                        return port != null && port >= 1024 && port <= 65535
                            ? null
                            : 'Choose a port from 1024 to 65535.';
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _public,
                      onChanged: (value) => setState(() => _public = value),
                      title: const Text('Public HTTPS'),
                      subtitle: const Text('Pinggy · temporary URL'),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _lan,
                      onChanged: (value) => setState(() => _lan = value),
                      title: const Text('Local network access'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TactilePress(
                onTap: _submitting ? null : _submit,
                child: FilledButton.icon(
                  onPressed: _submitting ? null : _submit,
                  icon: const Icon(Icons.arrow_upward, size: 16),
                  label: const Text('Deploy'),
                ),
              ),
            ] else ...[
              const SizedBox(height: 16),
              TactilePress(
                onTap: _detecting ? null : _openBackend,
                child: FilledButton.icon(
                  onPressed: _detecting ? null : _openBackend,
                  icon: const Icon(Icons.dns_outlined, size: 16),
                  label: const Text('Continue to Docker deploy'),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _GitHubSetup extends StatefulWidget {
  const _GitHubSetup(this.auth);
  final AuthenticationService auth;
  @override
  State<_GitHubSetup> createState() => _GitHubSetupState();
}

class _GitHubSetupState extends State<_GitHubSetup> {
  late final _client = TextEditingController(text: widget.auth.clientId);
  DeviceCode? _code;
  var _waiting = false, _generation = 0;
  String? _error;

  @override
  void dispose() {
    _generation++;
    _client.dispose();
    super.dispose();
  }

  Future<void> _begin() async {
    final generation = ++_generation;
    var id = _client.text.trim();
    if (id.isEmpty) id = AuthenticationService.defaultClient;
    setState(() {
      _waiting = true;
      _error = null;
      _code = null;
    });
    try {
      final code = await widget.auth.begin(id);
      if (!mounted || generation != _generation) return;
      setState(() => _code = code);
      await widget.auth.authorize(
        id,
        code,
        () => !mounted || generation != _generation,
        canPoll: () =>
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      );
      if (mounted && generation == _generation) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _code = null;
          _error = DeploymentEngine.friendlyError(error);
        });
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _waiting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Connect GitHub')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const _Heading(
            'GitHub device sign-in',
            'Authorize in your browser, then return to DePloyee.',
          ),
          const SizedBox(height: 16),
          ConsoleCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _client,
                  enabled: !_waiting,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'GitHub App client ID',
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => _open(
                      context,
                      Uri.https('github.com', '/settings/developers'),
                    ),
                    child: const Text('Open GitHub developer settings'),
                  ),
                ),
                const Text(
                  'Install your GitHub App on the repositories you want to deploy. Read-only Contents access is sufficient.',
                  style: ConsoleTokens.bodyMuted,
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _waiting ? null : _begin,
                  child: const Text('Continue with GitHub'),
                ),
              ],
            ),
          ),
          if (_waiting && _code == null)
            const Padding(
              padding: EdgeInsets.only(top: 14),
              child: LinearProgressIndicator(),
            ),
          if (_code case final code?) ...[
            const SizedBox(height: 14),
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    code.userCode,
                    textAlign: TextAlign.center,
                    style: ConsoleTokens.mono.copyWith(
                      fontSize: 26,
                      letterSpacing: 4,
                      fontWeight: FontWeight.w700,
                      color: ConsoleTokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => _perform(context, () async {
                      await Clipboard.setData(
                        ClipboardData(text: code.userCode),
                      );
                      if (context.mounted) {
                        _message(context, 'Device code copied.');
                      }
                    }),
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copy code'),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () => _open(context, code.verificationUrl),
                    child: const Text('Open GitHub'),
                  ),
                  if (_waiting) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                    TextButton(
                      onPressed: () => setState(() {
                        _generation++;
                        _code = null;
                        _waiting = false;
                      }),
                      child: const Text('Cancel sign-in'),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(
                _error!,
                style: const TextStyle(color: ConsoleTokens.booting),
              ),
            ),
        ],
      ),
    ),
  );
}
