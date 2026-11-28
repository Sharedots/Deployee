part of 'app.dart';

String _projectState(DeploymentEngine engine, Project project) {
  final job = engine.job(project);
  final site = engine.sites[project.id];
  if (job != null && !job.finished) return 'Deploying';
  if (site?.publicUrl != null) return 'Public HTTPS';
  if (site != null) return site.publicEnabled ? 'Reconnecting' : 'Local';
  if (job?.error != null) return 'Deploy failed';
  if (engine.busy(project)) return 'Starting';
  return 'Stopped';
}

Color _projectColor(String state) => switch (state) {
  'Public HTTPS' || 'Local' => _green,
  'Deploying' || 'Starting' => _sky,
  'Reconnecting' || 'Deploy failed' => _amber,
  _ => _muted,
};

class _Projects extends StatelessWidget {
  const _Projects(this.engine, this.deploy);
  final DeploymentEngine engine;
  final VoidCallback deploy;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) => ListView(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 24),
      children: [
        const _Heading(
          'Projects',
          'Manage websites and saved revisions on this device.',
        ),
        const SizedBox(height: 20),
        if (engine.projects.isEmpty)
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Section('No projects yet'),
                const SizedBox(height: 8),
                const Text(
                  'Deploy a static or prebuilt website from GitHub.',
                  style: _mutedStyle,
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: deploy,
                  icon: const Icon(Icons.add),
                  label: const Text('New deployment'),
                ),
              ],
            ),
          ),
        for (final project in engine.projects)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _Panel(
              child: InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => _ProjectDetails(engine, project),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.layers_outlined,
                          color: _sky,
                          size: 21,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            project.repository,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 7,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _Status(
                          _projectState(engine, project),
                          _projectColor(_projectState(engine, project)),
                        ),
                        Text(
                          [
                            project.branch,
                            if (project.revision != null)
                              project.revision!.framework,
                          ].join(' · '),
                          style: _mono.copyWith(color: _muted),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _ProjectDetails extends StatelessWidget {
  const _ProjectDetails(this.engine, this.project);
  final DeploymentEngine engine;
  final Project project;

  Future<void> _delete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this project?'),
        content: const Text(
          'This stops hosting and permanently removes every saved revision for this project.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await _perform(context, () async {
      await engine.delete(project);
      if (context.mounted) Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) {
      final site = engine.sites[project.id];
      final revision = project.revision;
      final job = engine.job(project);
      final state = _projectState(engine, project);
      final busy = engine.busy(project);
      final lan = site == null
          ? null
          : project.lan
          ? Uri(
              scheme: 'http',
              host: engine.lanAddress,
              port: site.server.port,
              path: '/',
            )
          : site.loopback;
      return Scaffold(
        appBar: AppBar(title: const Text('Project')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              _Heading(
                project.repository,
                '${project.branch} · ${revision?.framework ?? 'Awaiting a website revision'}',
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: _Status(state, _projectColor(state)),
              ),
              const SizedBox(height: 15),
              if (site?.publicUrl case final publicUrl?) ...[
                _Links(engine, publicUrl, title: 'Public HTTPS', color: _green),
                const SizedBox(height: 10),
              ],
              if (lan != null) ...[
                _Links(
                  engine,
                  lan,
                  title: project.lan ? 'Local network' : 'This device',
                  color: _sky,
                ),
                const SizedBox(height: 10),
              ],
              _Panel(
                child: Wrap(
                  spacing: 7,
                  runSpacing: 4,
                  children: [
                    if (site == null && revision != null)
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () => _perform(
                                context,
                                () => engine.start(project),
                              ),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Start'),
                      ),
                    if (site != null) ...[
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () =>
                                  _perform(context, () => engine.stop(project)),
                        icon: const Icon(Icons.stop_rounded),
                        label: const Text('Stop'),
                      ),
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => _perform(
                                context,
                                () => engine.restart(project),
                              ),
                        child: const Text('Restart'),
                      ),
                      if (project.public)
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => _perform(
                                  context,
                                  () => engine.setPublic(
                                    project,
                                    !site.publicEnabled,
                                  ),
                                ),
                          child: Text(
                            site.publicEnabled ? 'Stop tunnel' : 'Start tunnel',
                          ),
                        ),
                      if (site.publicUrl != null)
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => _perform(
                                  context,
                                  () => engine.restartPublic(project),
                                ),
                          child: const Text('Restart tunnel'),
                        ),
                    ],
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => _perform(context, () async {
                              engine.deploy(project);
                            }),
                      child: Text(
                        revision == null ? 'Retry deployment' : 'Redeploy',
                      ),
                    ),
                    if (job != null && !job.finished && job.cancellable)
                      TextButton(
                        onPressed: job.cancelled ? null : job.cancel,
                        child: const Text('Cancel deployment'),
                      ),
                  ],
                ),
              ),
              if (job != null) ...[
                const SizedBox(height: 20),
                const _Section('Deployment'),
                const SizedBox(height: 9),
                _JobPanel(job),
              ],
              if (revision != null) ...[
                const SizedBox(height: 20),
                const _Section('Website'),
                const SizedBox(height: 9),
                _Panel(
                  child: Column(
                    children: [
                      _detail('Commit', revision.sha),
                      _detail('Mode', revision.mode),
                      _detail('Hosting directory', revision.root),
                      _detail(
                        'Port',
                        site?.server.port.toString() ??
                            (project.requestedPort == 0
                                ? 'Automatic'
                                : '${project.requestedPort}'),
                      ),
                      _detail('Size', _bytes(revision.bytes)),
                      if (site != null) ...[
                        _detail('Uptime', _uptime(site.started)),
                        _detail(
                          'Requests',
                          '${site.server.stats.totalRequests}',
                        ),
                        _detail('Requests / min', '${site.requestsPerMinute}'),
                        _detail(
                          'Response body sent',
                          _bytes(site.server.stats.totalBytesSent),
                        ),
                        _detail('Average response', _average(site)),
                      ],
                    ],
                  ),
                ),
                if (site != null && site.requests.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  const _Section('Recent requests'),
                  const SizedBox(height: 9),
                  _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final entry in site.requests.reversed.take(10))
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              '${_time(entry.timestamp)}  ${entry.method.padRight(4)}  ${entry.statusCode}'
                              '  ${entry.durationMs} ms  ${_bytes(entry.bytesSent)}',
                              style: _mono.copyWith(
                                color: entry.isError ? _amber : _muted,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                const _Section('Revision history'),
                const SizedBox(height: 9),
                _Panel(
                  child: Column(
                    children: [
                      for (final entry in project.revisions)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(entry.sha.substring(0, 8), style: _mono),
                          subtitle: Text(
                            '${entry.createdAt.toLocal().toString().substring(0, 16)} · ${_bytes(entry.bytes)}',
                            style: _mutedStyle,
                          ),
                          trailing: entry.id == project.activeRevision
                              ? const _Status('Selected', _green)
                              : TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => _perform(
                                          context,
                                          () => engine.rollback(project, entry),
                                        ),
                                  child: const Text('Rollback'),
                                ),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 20),
              const _Section('Project settings'),
              const SizedBox(height: 9),
              _Panel(
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Automatic redeployment'),
                      subtitle: const Text(
                        'Checks GitHub every 15 minutes while hosting.',
                      ),
                      value: project.autoDeploy,
                      onChanged: busy || revision == null
                          ? null
                          : (value) => _perform(
                              context,
                              () => engine.toggleAuto(project, value),
                            ),
                    ),
                    const Divider(height: 16),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: busy ? null : () => _delete(context),
                        icon: const Icon(Icons.delete_outline, color: _red),
                        label: const Text(
                          'Delete project',
                          style: TextStyle(color: _red),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _detail(String key, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text(key, style: _mutedStyle)),
        const SizedBox(width: 9),
        Expanded(
          child: SelectableText(value, textAlign: TextAlign.end, style: _mono),
        ),
      ],
    ),
  );

  String _average(HostedSite site) {
    if (site.requests.isEmpty) return 'Unavailable';
    final total = site.requests.fold<int>(
      0,
      (sum, entry) => sum + entry.durationMs,
    );
    return '${(total / site.requests.length).toStringAsFixed(1)} ms';
  }

  String _uptime(DateTime started) {
    final elapsed = DateTime.now().difference(started);
    if (elapsed.inHours > 0) {
      return '${elapsed.inHours}h ${elapsed.inMinutes % 60}m';
    }
    if (elapsed.inMinutes > 0) {
      return '${elapsed.inMinutes}m ${elapsed.inSeconds % 60}s';
    }
    return '${elapsed.inSeconds}s';
  }
}

class _JobPanel extends StatelessWidget {
  const _JobPanel(this.job);
  final DeploymentJob job;
  @override
  Widget build(BuildContext context) => _Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (!job.finished)
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(
                job.error == null
                    ? Icons.check_circle_outline
                    : Icons.error_outline,
                color: job.error == null ? _green : _amber,
                size: 19,
              ),
            const SizedBox(width: 9),
            Expanded(
              child: AnimatedSwitcher(
                duration: _motion(context, 180),
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...previous, if (current != null) current],
                ),
                child: Text(
                  job.error == null ? job.stage.label : 'Deployment ended',
                  key: ValueKey((job.stage, job.error)),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
        if (!job.finished && job.stage == Stage.download) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: job.downloadSize > 0
                ? (job.downloaded / job.downloadSize).clamp(0.0, 1.0)
                : null,
          ),
          const SizedBox(height: 5),
          Text(
            '${_bytes(job.downloaded)}${job.downloadSize > 0 ? ' / ${_bytes(job.downloadSize)}' : ' downloaded'}',
            style: _mono,
          ),
        ],
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: _background,
            border: Border.all(color: _border),
            borderRadius: BorderRadius.circular(10),
          ),
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in job.logs)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: SelectableText(
                    '› $line',
                    style: _mono.copyWith(
                      color: line == job.error ? _amber : _muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Links extends StatelessWidget {
  const _Links(
    this.engine,
    this.link, {
    required this.title,
    required this.color,
  });
  final DeploymentEngine engine;
  final Uri link;
  final String title;
  final Color color;
  @override
  Widget build(BuildContext context) => _Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.link, color: color, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            if (link.scheme == 'https')
              const Text('Temporary URL', style: _mutedStyle),
          ],
        ),
        const SizedBox(height: 9),
        SelectableText(link.toString(), style: _mono.copyWith(color: color)),
        const SizedBox(height: 4),
        Wrap(
          spacing: 3,
          runSpacing: 4,
          children: [
            IconButton(
              tooltip: 'Open website',
              onPressed: () => _open(context, link),
              icon: const Icon(Icons.open_in_new, size: 19),
            ),
            IconButton(
              tooltip: 'Copy URL',
              onPressed: () => _perform(context, () async {
                await Clipboard.setData(ClipboardData(text: link.toString()));
                if (context.mounted) _message(context, 'URL copied.');
              }),
              icon: const Icon(Icons.content_copy, size: 19),
            ),
            IconButton(
              tooltip: 'Share URL',
              onPressed: () => _perform(
                context,
                () => engine.platform.share(link.toString()),
              ),
              icon: const Icon(Icons.share_outlined, size: 19),
            ),
            IconButton(
              tooltip: 'Show QR code',
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AlertDialog(
                  title: Text(title),
                  content: Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(12),
                    child: QrImageView(
                      data: link.toString(),
                      size: 210,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
              ),
              icon: const Icon(Icons.qr_code, size: 19),
            ),
          ],
        ),
      ],
    ),
  );
}
