part of 'app.dart';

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
  final _available = <Repository>[];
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
    ).push(MaterialPageRoute<void>(builder: (_) => _Configure(engine, repo)));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) {
      final signedIn = engine.auth.token != null;
      final currentListing = _loadedFor == engine.auth.profile?['login'];
      final query = _search.text.trim().toLowerCase();
      final visible = (currentListing ? _available : const <Repository>[]).where(
        (repo) =>
            '${repo.fullName} ${repo.description ?? ''} ${repo.language ?? ''}'
                .toLowerCase()
                .contains(query),
      );
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 26),
        children: [
          const _Heading(
            'New deployment',
            'Host a static site on this phone or deploy a backend to your runner.',
          ),
          const SizedBox(height: 20),
          _Panel(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.dns_outlined, color: _accent),
              title: const Text('Backend deployments'),
              subtitle: const Text('Configure and manage your Docker runner'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _BackendScreen(engine: engine),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _Section('Public repository URL'),
                const SizedBox(height: 10),
                TextField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _fromUrl(),
                  decoration: const InputDecoration(
                    hintText: 'https://github.com/owner/repository',
                    prefixIcon: Icon(Icons.link_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: _opening ? null : _fromUrl,
                  child: Text(_opening ? 'Looking up repository…' : 'Continue'),
                ),
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: const TextStyle(color: _amber)),
            ),
          const SizedBox(height: 22),
          const _Section('Your repositories'),
          const SizedBox(height: 10),
          if (!signedIn)
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Connect GitHub to browse repositories you can access.',
                    style: _mutedStyle,
                  ),
                  const SizedBox(height: 11),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await widget.connect();
                      if (engine.auth.token != null) await _load(reset: true);
                    },
                    icon: const Icon(Icons.account_circle_outlined),
                    label: const Text('Continue with GitHub'),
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
                prefixIcon: Icon(Icons.search),
              ),
            ),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                DropdownButton<String>(
                  value: _sort,
                  underline: const SizedBox(),
                  items: const [
                    DropdownMenuItem(
                      value: 'updated',
                      child: Text('Recently updated'),
                    ),
                    DropdownMenuItem(value: 'full_name', child: Text('Name')),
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
                  items: const [
                    DropdownMenuItem(
                      value: 'all',
                      child: Text('All visibility'),
                    ),
                    DropdownMenuItem(value: 'public', child: Text('Public')),
                    DropdownMenuItem(value: 'private', child: Text('Private')),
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
            if (_loading && _available.isEmpty) const LinearProgressIndicator(),
            for (final repo in visible)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _RepoCard(repo, engine, () => _configure(repo)),
              ),
            if (!_loading && visible.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  'No matching repositories in the loaded results.',
                  style: _mutedStyle,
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
      );
    },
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
    return _Panel(
      child: InkWell(
        onTap: open,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  repo.private ? Icons.lock_outline : Icons.code,
                  size: 18,
                  color: _sky,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    repo.fullName,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                const Icon(Icons.chevron_right, size: 20),
              ],
            ),
            if (repo.description?.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  repo.description!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _mutedStyle,
                ),
              ),
            const SizedBox(height: 9),
            Text(
              [
                repo.language ?? 'No language',
                repo.private ? 'Private' : 'Public',
                repo.branch,
                '${repo.sizeKiB} KiB',
                if (repo.updatedAt != null)
                  repo.updatedAt!.toLocal().toString().split(' ').first,
                if (live) 'Hosting' else if (deployed.isNotEmpty) 'Saved',
              ].join(' · '),
              style: _mono.copyWith(color: _muted, fontSize: 11),
            ),
          ],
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
      MaterialPageRoute<void>(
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
          MaterialPageRoute<void>(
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
          padding: const EdgeInsets.all(20),
          children: [
            _Heading(
              widget.repo.fullName,
              'DePloyee detects a static site or prebuilt frontend from the selected commit.',
            ),
            const SizedBox(height: 19),
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _Section('Source'),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: branch,
                    isExpanded: true,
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
                    Text(_error!, style: const TextStyle(color: _amber)),
                  const SizedBox(height: 12),
                  const _Section('Deployment type'),
                  const SizedBox(height: 6),
                  Text(
                    _commitSha == null
                        ? _detectReason
                        : '$_detectReason · Commit ${_commitSha!.substring(0, 8)}',
                    style: _mono.copyWith(color: _muted, fontSize: 12),
                  ),
                  if (_detecting) const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'static', label: Text('Static site')),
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
                    const SizedBox(height: 10),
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
                    items: const [
                      DropdownMenuItem(value: 'auto', child: Text('Automatic')),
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
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _Section('Network'),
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
              const SizedBox(height: 17),
              FilledButton.icon(
                onPressed: _submitting ? null : _submit,
                icon: const Icon(Icons.arrow_upward),
                label: const Text('Deploy'),
              ),
            ] else ...[
              const SizedBox(height: 17),
              FilledButton.icon(
                onPressed: _detecting ? null : _openBackend,
                icon: const Icon(Icons.dns_outlined),
                label: const Text('Continue to Docker deploy'),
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
        padding: const EdgeInsets.all(20),
        children: [
          const _Heading(
            'GitHub device sign-in',
            'Authorize in your browser, then return to DePloyee.',
          ),
          const SizedBox(height: 20),
          _Panel(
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
                TextButton(
                  onPressed: () => _open(
                    context,
                    Uri.https('github.com', '/settings/developers'),
                  ),
                  child: const Text('Open GitHub developer settings'),
                ),
                const Text(
                  'Install your GitHub App on the repositories you want to deploy. Read-only Contents access is sufficient.',
                  style: _mutedStyle,
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: _waiting ? null : _begin,
                  child: const Text('Continue with GitHub'),
                ),
              ],
            ),
          ),
          if (_waiting && _code == null)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: LinearProgressIndicator(),
            ),
          if (_code case final code?) ...[
            const SizedBox(height: 14),
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    code.userCode,
                    textAlign: TextAlign.center,
                    style: _mono.copyWith(
                      fontSize: 28,
                      letterSpacing: 4,
                      color: _sky,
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
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy code'),
                  ),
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
              child: Text(_error!, style: const TextStyle(color: _amber)),
            ),
        ],
      ),
    ),
  );
}
