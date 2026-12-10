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
  'Public HTTPS' || 'Local' => ConsoleTokens.live,
  'Deploying' || 'Starting' || 'Reconnecting' => ConsoleTokens.booting,
  'Deploy failed' => ConsoleTokens.error,
  _ => ConsoleTokens.textMuted,
};

class _Projects extends StatelessWidget {
  const _Projects(this.engine, this.deploy, this.openBackend);
  final DeploymentEngine engine;
  final VoidCallback deploy;
  final VoidCallback openBackend;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) {
      final liveCount = engine.sites.length;
      final totalCount = engine.projects.length;
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
        children: [
          const _Heading(
            'Projects',
            'Saved sites and revisions.',
          ),
          if (totalCount > 0) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                ConsoleBadge(
                  '$liveCount live',
                  liveCount > 0 ? ConsoleTokens.live : ConsoleTokens.textMuted,
                  pulse: liveCount > 0,
                ),
                const SizedBox(width: 8),
                ConsoleChip('$totalCount total'),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: openBackend,
                  icon: const Icon(Icons.dns_outlined, size: 15),
                  label: const Text('Docker VM'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
        if (engine.projects.isEmpty)
          ConsoleCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ConsoleSectionHeader('No projects yet'),
                const SizedBox(height: 8),
                const Text(
                  'Deploy a repository from GitHub.',
                  style: ConsoleTokens.bodyMuted,
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: TactilePress(
                    onTap: deploy,
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: deploy,
                        icon: const Icon(
                          Icons.rocket_launch_outlined,
                          size: 16,
                        ),
                        label: const Text('New deployment'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        for (final entry in engine.projects.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: StaggeredReveal(
              index: entry.$1,
              child: _ProjectRow(engine: engine, project: entry.$2),
            ),
          ),
      ],
    );
    },
  );
}

class _ProjectRow extends StatelessWidget {
  const _ProjectRow({required this.engine, required this.project});

  final DeploymentEngine engine;
  final Project project;

  @override
  Widget build(BuildContext context) {
    final state = _projectState(engine, project);
    final color = _projectColor(state);
    final site = engine.sites[project.id];
    final revision = project.revision;
    final busy = engine.busy(project);
    final live = state == 'Public HTTPS' || state == 'Local';
    final url = site?.publicUrl ?? site?.loopback;

    return ConsoleCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
        onTap: () => Navigator.of(context).push(
          ConsolePageRoute<void>(
            builder: (_) => _ProjectDetails(engine, project),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PulsingDot(color: color, active: live, size: 8),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      project.repository,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  ConsoleBadge(state, color, pulse: live),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: ConsoleTokens.textMuted,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ConsoleChip(project.branch),
                  if (revision != null)
                    ConsoleChip(revision.sha.substring(0, 8)),
                  if (revision != null) ConsoleChip(revision.framework),
                  if (site != null) ConsoleChip(':${site.server.port}'),
                ],
              ),
              if (url != null || revision != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    if (url != null)
                      Expanded(
                        child: Text(
                          url.toString(),
                          style: ConsoleTokens.mono.copyWith(
                            fontSize: 11,
                            color: ConsoleTokens.live,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      )
                    else
                      const Spacer(),
                    if (site == null && revision != null)
                      OutlinedButton.icon(
                        onPressed: busy
                            ? null
                            : () => _perform(
                                context,
                                () => engine.start(project),
                              ),
                        icon: const Icon(Icons.play_arrow, size: 15),
                        label: const Text('Start'),
                      ),
                    if (site != null) ...[
                      if (url != null) ...[
                        IconButton(
                          tooltip: 'Open',
                          onPressed: () => _open(context, url),
                          icon: const Icon(Icons.open_in_new, size: 17),
                        ),
                      ],
                      ConsoleDangerButton(
                        label: 'Stop',
                        onPressed: busy
                            ? null
                            : () => _perform(
                                context,
                                () => engine.stop(project),
                              ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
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
      final color = _projectColor(state);
      final live = state == 'Public HTTPS' || state == 'Local';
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
            padding: const EdgeInsets.all(16),
            children: [
              _Heading(
                project.repository,
                '${project.branch} · ${revision?.framework ?? 'Awaiting a website revision'}',
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: ConsoleBadge(state, color, pulse: live),
              ),
              const SizedBox(height: 14),
              if (site?.publicUrl case final publicUrl?) ...[
                _Links(
                  engine,
                  publicUrl,
                  title: 'Public HTTPS',
                  color: ConsoleTokens.live,
                ),
                const SizedBox(height: 10),
              ],
              if (lan != null) ...[
                _Links(
                  engine,
                  lan,
                  title: project.lan ? 'Local network' : 'This device',
                  color: ConsoleTokens.textPrimary,
                ),
                const SizedBox(height: 10),
              ],
              ConsoleCard(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (site == null && revision != null)
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () => _perform(
                                context,
                                () => engine.start(project),
                              ),
                        icon: const Icon(Icons.play_arrow, size: 16),
                        label: const Text('Start'),
                      ),
                    if (site != null) ...[
                      ConsoleDangerButton(
                        label: 'Stop',
                        onPressed: busy
                            ? null
                            : () =>
                                  _perform(context, () => engine.stop(project)),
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
                const SizedBox(height: 18),
                const ConsoleSectionHeader('Deployment'),
                const SizedBox(height: 8),
                _JobPanel(job),
              ],
              if (revision != null) ...[
                const SizedBox(height: 18),
                const ConsoleSectionHeader('Website'),
                const SizedBox(height: 8),
                ConsoleCard(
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
                  const SizedBox(height: 18),
                  const ConsoleSectionHeader('Recent requests'),
                  const SizedBox(height: 8),
                  LiveConsole(
                    title: 'HTTP access log',
                    content: site.requests.reversed
                        .take(20)
                        .map(
                          (entry) =>
                              '${_time(entry.timestamp)}  ${entry.method.padRight(4)}  ${entry.statusCode}  ${entry.durationMs}ms  ${_bytes(entry.bytesSent)}',
                        )
                        .join('\n'),
                  ),
                ],
                const SizedBox(height: 18),
                const ConsoleSectionHeader('Revision history'),
                const SizedBox(height: 8),
                ConsoleCard(
                  child: Column(
                    children: [
                      for (final entry in project.revisions)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            entry.sha.substring(0, 8),
                            style: ConsoleTokens.mono,
                          ),
                          subtitle: Text(
                            '${entry.createdAt.toLocal().toString().substring(0, 16)} · ${_bytes(entry.bytes)}',
                            style: ConsoleTokens.bodyMuted,
                          ),
                          trailing: entry.id == project.activeRevision
                              ? const ConsoleBadge(
                                  'Selected',
                                  ConsoleTokens.live,
                                )
                              : OutlinedButton(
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
              const SizedBox(height: 18),
              const ConsoleSectionHeader('Project settings'),
              const SizedBox(height: 8),
              ConsoleCard(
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
                      child: ConsoleDangerButton(
                        label: 'Delete project',
                        icon: Icons.delete_outline,
                        onPressed: busy ? null : () => _delete(context),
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
        Expanded(child: Text(key, style: ConsoleTokens.bodyMuted)),
        const SizedBox(width: 9),
        Expanded(
          child: SelectableText(
            value,
            textAlign: TextAlign.end,
            style: ConsoleTokens.mono,
          ),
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
  Widget build(BuildContext context) => ConsoleCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            PulsingDot(
              color: !job.finished
                  ? ConsoleTokens.booting
                  : job.error == null
                  ? ConsoleTokens.live
                  : ConsoleTokens.error,
              active: !job.finished,
              size: 8,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ConsoleSwitcher(
                child: Align(
                  key: ValueKey((job.stage, job.error)),
                  alignment: Alignment.centerLeft,
                  child: Text(
                    job.error == null ? job.stage.label : 'Deployment ended',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (!job.finished && job.stage == Stage.download) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: job.downloadSize > 0
                ? (job.downloaded / job.downloadSize).clamp(0.0, 1.0)
                : null,
          ),
          const SizedBox(height: 5),
          Text(
            '${_bytes(job.downloaded)}${job.downloadSize > 0 ? ' / ${_bytes(job.downloadSize)}' : ' downloaded'}',
            style: ConsoleTokens.mono,
          ),
        ],
        const SizedBox(height: 10),
        LiveConsole(
          title: 'Deployment output',
          content: job.logs.map((line) => '› $line').join('\n'),
          maxHeight: 200,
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
  Widget build(BuildContext context) => ConsoleCard(
    borderColor: color.withValues(alpha: 0.30),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.link, color: color, size: 17),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title.toUpperCase(),
                style: ConsoleTokens.sectionHeader.copyWith(color: color),
              ),
            ),
            if (link.scheme == 'https')
              const ConsoleChip('TEMPORARY URL'),
          ],
        ),
        const SizedBox(height: 8),
        SelectableText(
          link.toString(),
          style: ConsoleTokens.mono.copyWith(color: color),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: () => _open(context, link),
              icon: const Icon(Icons.open_in_new, size: 15),
              label: const Text('Open'),
            ),
            OutlinedButton.icon(
              onPressed: () => _perform(context, () async {
                await Clipboard.setData(ClipboardData(text: link.toString()));
                if (context.mounted) _message(context, 'URL copied.');
              }),
              icon: const Icon(Icons.content_copy, size: 15),
              label: const Text('Copy'),
            ),
            IconButton(
              tooltip: 'Share URL',
              onPressed: () => _perform(
                context,
                () => engine.platform.share(link.toString()),
              ),
              icon: const Icon(Icons.share_outlined, size: 18),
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
              icon: const Icon(Icons.qr_code, size: 18),
            ),
          ],
        ),
      ],
    ),
  );
}
