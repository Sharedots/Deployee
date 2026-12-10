import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/failures.dart';
import '../deploy/artifacts.dart';
import '../deploy/backend_runner.dart';
import '../deploy/engine.dart';
import '../deploy/github.dart';
import '../deploy/hosting.dart';
import '../deploy/platform.dart';
import '../deploy/templates.dart';
import 'theme.dart';
import 'widgets/console_card.dart';
import 'widgets/live_console.dart';
import 'widgets/motion.dart';
import 'widgets/pipeline_stepper.dart';
import 'widgets/pulsing_dot.dart';

part 'deploy_screen.dart';
part 'backend/backend_screen.dart';
part 'projects.dart';

class LaunchApp extends StatelessWidget {
  const LaunchApp({super.key, this.error});
  final String? error;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ConsoleTokens.buildTheme(),
    home: Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: .88, end: 1),
                duration: ConsoleTokens.motion(context, 240),
                curve: Curves.easeOutCubic,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: const _Mark(size: 76, bordered: true),
              ),
              const SizedBox(height: 16),
              const Text(
                'DePloyee',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 14),
              if (error == null)
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Text(
                  error!,
                  textAlign: TextAlign.center,
                  style: ConsoleTokens.bodyMuted,
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class DePloyeeApp extends StatelessWidget {
  const DePloyeeApp(this.engine, {super.key});
  final DeploymentEngine engine;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'DePloyee',
    theme: ConsoleTokens.buildTheme(),
    home: _Home(engine),
  );
}

class _Home extends StatefulWidget {
  const _Home(this.engine);
  final DeploymentEngine engine;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int _tab = 0;
  String? accountError;
  DeploymentEngine get engine => widget.engine;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      await engine.auth.restore();
    } catch (error) {
      accountError = DeploymentEngine.friendlyError(error);
    }
    if (mounted) setState(() {});
  }

  void _select(int index) {
    if (_tab == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(HapticFeedback.selectionClick());
    setState(() => _tab = index);
  }

  Future<void> _connect() async {
    final changed = await Navigator.of(
      context,
    ).push<bool>(ConsolePageRoute(builder: (_) => _GitHubSetup(engine.auth)));
    if (changed == true && mounted) setState(() => accountError = null);
  }

  void _openBackend() {
    Navigator.of(context).push<void>(
      ConsolePageRoute(builder: (_) => _BackendScreen(engine: engine)),
    );
  }

  Future<void> _logout() async {
    await _perform(context, engine.auth.logout);
    if (mounted) setState(() => accountError = null);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: const BoxDecoration(
              color: ConsoleTokens.canvas,
              border: Border(bottom: BorderSide(color: ConsoleTokens.divider)),
            ),
            child: ListenableBuilder(
              listenable: engine,
              builder: (_, _) {
                final hosting = engine.sites.isNotEmpty;
                final profile = engine.auth.profile;
                final battery = engine.metrics['battery'] as int?;
                final batteryExempt = engine.metrics['batteryExempt'] as bool?;
                final lowBattery = battery != null && battery < 20;
                return Row(
                  children: [
                    const _Mark(size: 30),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'DePloyee',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (lowBattery || batteryExempt == false) ...[
                      Tooltip(
                        message: lowBattery
                            ? 'Battery low ($battery%)'
                            : 'Battery optimization active',
                        child: InkWell(
                          onTap: () => _select(4),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: ConsoleTokens.booting.withValues(
                                alpha: 0.10,
                              ),
                              borderRadius: BorderRadius.circular(
                                ConsoleTokens.radiusSm,
                              ),
                              border: Border.all(
                                color: ConsoleTokens.booting.withValues(
                                  alpha: 0.30,
                                ),
                              ),
                            ),
                            child: Icon(
                              lowBattery
                                  ? Icons.battery_alert
                                  : Icons.battery_saver_outlined,
                              size: 13,
                              color: ConsoleTokens.booting,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (profile != null) ...[
                      InkWell(
                        onTap: () => _select(4),
                        borderRadius: BorderRadius.circular(
                          ConsoleTokens.radiusSm,
                        ),
                        child: ConsoleChip('@${profile['login']}'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    InkWell(
                      onTap: _openBackend,
                      borderRadius: BorderRadius.circular(
                        ConsoleTokens.radiusSm,
                      ),
                      child: const ConsoleChip('Docker'),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () => _select(1),
                      borderRadius: BorderRadius.circular(
                        ConsoleTokens.radiusSm,
                      ),
                      child: ConsoleBadge(
                        hosting ? 'Hosting' : 'Standby',
                        hosting ? ConsoleTokens.live : ConsoleTokens.textMuted,
                        pulse: hosting,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                TabMotionWrapper(
                  active: _tab == 0,
                  child: _Overview(
                    engine,
                    () => _select(2),
                    () => _select(1),
                    () => _select(4),
                  ),
                ),
                TabMotionWrapper(
                  active: _tab == 1,
                  child: _Projects(engine, () => _select(2), _openBackend),
                ),
                TabMotionWrapper(
                  active: _tab == 2,
                  child: _DeployScreen(engine, _connect),
                ),
                TabMotionWrapper(
                  active: _tab == 3,
                  child: _Activity(engine),
                ),
                TabMotionWrapper(
                  active: _tab == 4,
                  child: _Settings(engine, _connect, _logout, accountError),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
    bottomNavigationBar: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: engine,
        builder: (_, _) {
          final liveCount = engine.sites.length;
          final activeJobs = engine.projects.any(
            (p) => engine.job(p)?.finished == false,
          );
          return Container(
            decoration: const BoxDecoration(
              color: ConsoleTokens.surface,
              border: Border(top: BorderSide(color: ConsoleTokens.divider)),
            ),
            child: Row(
              children: [
                _nav(0, Icons.space_dashboard_outlined, 'Overview'),
                _nav(
                  1,
                  Icons.layers_outlined,
                  'Projects',
                  badgeCount: liveCount,
                ),
                _nav(2, Icons.arrow_upward_rounded, 'Deploy'),
                _nav(
                  3,
                  Icons.terminal_outlined,
                  'Activity',
                  showDot: activeJobs,
                ),
                _nav(4, Icons.tune_rounded, 'Settings'),
              ],
            ),
          );
        },
      ),
    ),
  );

  Widget _nav(
    int index,
    IconData icon,
    String title, {
    int badgeCount = 0,
    bool showDot = false,
  }) {
    final selected = _tab == index;
    final height = max(
      62.0,
      40 + MediaQuery.textScalerOf(context).scale(10) * 2.2,
    );
    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: () => _select(index),
          child: SizedBox(
            height: height,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedContainer(
                      duration: ConsoleTokens.motion(context, 160),
                      curve: Curves.easeOutCubic,
                      width: selected ? 42 : 34,
                      height: 26,
                      decoration: BoxDecoration(
                        color: selected
                            ? ConsoleTokens.textPrimary
                            : index == 2
                            ? ConsoleTokens.elevated
                            : Colors.transparent,
                        border: index == 2 && !selected
                            ? Border.all(color: ConsoleTokens.borderStrong)
                            : null,
                        borderRadius: BorderRadius.circular(
                          ConsoleTokens.radiusSm,
                        ),
                      ),
                      child: Icon(
                        icon,
                        size: 17,
                        color: selected
                            ? ConsoleTokens.canvas
                            : ConsoleTokens.textSecondary,
                      ),
                    ),
                    if (badgeCount > 0)
                      Positioned(
                        right: -4,
                        top: -3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: ConsoleTokens.live,
                            borderRadius: BorderRadius.circular(
                              ConsoleTokens.radiusSm,
                            ),
                          ),
                          child: Text(
                            '$badgeCount',
                            style: const TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: ConsoleTokens.canvas,
                            ),
                          ),
                        ),
                      )
                    else if (showDot)
                      Positioned(
                        right: -2,
                        top: -2,
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: ConsoleTokens.booting,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? ConsoleTokens.textPrimary
                        : ConsoleTokens.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark({required this.size, this.bordered = true});
  final double size;
  final bool bordered;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: Colors.black,
      borderRadius: BorderRadius.circular(ConsoleTokens.radiusSm),
      border: bordered ? Border.all(color: ConsoleTokens.borderStrong) : null,
    ),
    child: Image.asset(
      'assets/brand/deployee_logo.png',
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.description);
  final String title, description;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: 24,
          height: 1.15,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.7,
          color: ConsoleTokens.textPrimary,
        ),
      ),
      const SizedBox(height: 5),
      Text(description, style: ConsoleTokens.bodyMuted),
    ],
  );
}

class _Overview extends StatelessWidget {
  const _Overview(this.engine, this.deploy, this.projects, this.settings);
  final DeploymentEngine engine;
  final VoidCallback deploy, projects, settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) {
      final amount = engine.sites.length;
      final battery = engine.metrics['battery'] as int?;
      final charging = engine.metrics['charging'] == true;
      final batteryExempt = engine.metrics['batteryExempt'];
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
        children: [
          const _Heading(
            'Overview',
            'Self-host static sites and ARM64 Docker services from this device.',
          ),
          const SizedBox(height: 16),
          ConsoleCard(
            borderColor: amount > 0
                ? ConsoleTokens.live.withValues(alpha: 0.30)
                : ConsoleTokens.border,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.dns_outlined,
                      color: ConsoleTokens.textSecondary,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'ON-DEVICE HOSTING',
                        style: ConsoleTokens.sectionHeader,
                      ),
                    ),
                    ConsoleBadge(
                      amount > 0 ? '$amount LIVE' : 'IDLE',
                      amount > 0 ? ConsoleTokens.live : ConsoleTokens.textMuted,
                      pulse: amount > 0,
                      mono: true,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                ConsoleSwitcher(
                  child: Align(
                    key: ValueKey(amount),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      amount == 0
                          ? 'Deploy a website or backend'
                          : '$amount hosted ${amount == 1 ? 'site' : 'sites'}',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.6,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  amount == 0
                      ? 'Paste a GitHub repository URL, choose a container image, or launch a 1-click ARM64 template.'
                      : 'Foreground hosting remains active when you lock the screen or leave DePloyee.',
                  style: ConsoleTokens.bodyMuted,
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TactilePress(
                      onTap: deploy,
                      child: FilledButton.icon(
                        onPressed: deploy,
                        icon: const Icon(Icons.arrow_upward, size: 16),
                        label: const Text('New deployment'),
                      ),
                    ),
                    if (amount > 0)
                      OutlinedButton(
                        onPressed: projects,
                        child: const Text('Manage sites'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if ((amount > 0 && batteryExempt == false) ||
              (battery != null && battery < 20)) ...[
            const SizedBox(height: 10),
            ConsoleCard(
              color: ConsoleTokens.booting.withValues(alpha: 0.08),
              borderColor: ConsoleTokens.booting.withValues(alpha: 0.30),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.battery_alert,
                    size: 16,
                    color: ConsoleTokens.booting,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      battery != null && battery < 20
                          ? 'Battery at $battery%. Connect power for 24/7 hosting.'
                          : 'Battery optimization is active and may pause background hosting.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: ConsoleTokens.booting,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: settings,
                    child: const Text('Background hosting settings'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          const ConsoleSectionHeader('Traffic', trailing: 'THIS SESSION'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: Column(
              children: [
                _Traffic(
                  'Requests',
                  '${engine.requestCount}',
                  engine.samples,
                  ConsoleTokens.live,
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 12),
                _Traffic(
                  'Response body sent',
                  _bytes(engine.bytesSent),
                  engine.bytesSamples,
                  ConsoleTokens.textPrimary,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const ConsoleSectionHeader('Device health'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: Wrap(
              spacing: 16,
              runSpacing: 14,
              children: [
                _metric(
                  Icons.battery_charging_full,
                  'BATTERY',
                  battery == null
                      ? 'Unavailable'
                      : '$battery%${charging ? ' · charging' : ''}',
                ),
                _metric(
                  Icons.wifi,
                  'NETWORK',
                  '${engine.metrics['network'] ?? 'Unavailable'}',
                ),
                _metric(
                  Icons.storage,
                  'STORAGE FREE',
                  _bytes(engine.metrics['storage'] as int?),
                ),
                _metric(
                  Icons.memory,
                  'APP MEMORY (PSS)',
                  _bytes(engine.metrics['memory'] as int?),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const ConsoleSectionHeader('Recent activity'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: engine.events.isEmpty
                ? const Text(
                    'Deployment events will appear here.',
                    style: ConsoleTokens.bodyMuted,
                  )
                : Column(
                    children: engine.events.reversed
                        .take(4)
                        .map((event) => _EventRow(event))
                        .toList(),
                  ),
          ),
        ],
      );
    },
  );

  Widget _metric(IconData icon, String label, String value) => SizedBox(
    width: 138,
    child: Row(
      children: [
        Icon(icon, size: 16, color: ConsoleTokens.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: ConsoleTokens.sectionHeader.copyWith(fontSize: 10),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: ConsoleTokens.mono.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Traffic extends StatelessWidget {
  const _Traffic(this.label, this.value, this.data, this.color);
  final String label, value;
  final List<int> data;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: ConsoleTokens.bodyMuted),
            const SizedBox(height: 2),
            Text(
              value,
              style: ConsoleTokens.mono.copyWith(
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
      SizedBox(
        width: 108,
        height: 36,
        child: CustomPaint(painter: _Sparkline(data.toList(), color)),
      ),
    ],
  );
}

class _Sparkline extends CustomPainter {
  _Sparkline(this.samples, this.color);
  final List<int> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = ConsoleTokens.divider
      ..strokeWidth = 1;
    for (var i = 1; i <= 3; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (samples.length < 2) return;
    final maxValue = samples.fold<int>(1, max);
    final shape = Path();
    for (var i = 0; i < samples.length; i++) {
      final x = size.width * i / (samples.length - 1);
      final y = size.height - 3 - samples[i] / maxValue * (size.height - 6);
      if (i == 0) {
        shape.moveTo(x, y);
      } else {
        shape.lineTo(x, y);
      }
    }
    canvas.drawPath(
      shape,
      Paint()
        ..color = color
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _Sparkline oldDelegate) => true;
}

class _Activity extends StatelessWidget {
  const _Activity(this.engine);
  final DeploymentEngine engine;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) => ListView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
      children: [
        const _Heading(
          'Activity',
          'Deployment steps and tunnel events from this session.',
        ),
        const SizedBox(height: 16),
        ConsoleCard(
          child: engine.events.isEmpty
              ? const Text('No activity yet.', style: ConsoleTokens.bodyMuted)
              : Column(
                  children: engine.events.reversed
                      .map((event) => _EventRow(event))
                      .toList(),
                ),
        ),
      ],
    ),
  );
}

class _EventRow extends StatelessWidget {
  const _EventRow(this.event);
  final DeploymentEvent event;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 5),
          child: PulsingDot(color: ConsoleTokens.textSecondary, size: 5),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                event.message,
                style: const TextStyle(
                  fontSize: 13,
                  color: ConsoleTokens.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${_time(event.timestamp)} · ${event.project}',
                style: ConsoleTokens.mono.copyWith(
                  color: ConsoleTokens.textMuted,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Settings extends StatelessWidget {
  const _Settings(this.engine, this.connect, this.logout, this.accountError);
  final DeploymentEngine engine;
  final VoidCallback connect, logout;
  final String? accountError;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (_, _) {
      final profile = engine.auth.profile;
      final avatar = Uri.tryParse('${profile?['avatar_url'] ?? ''}');
      final battery = engine.metrics['battery'] as int?;
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
        children: [
          const _Heading(
            'Settings',
            'Manage your GitHub connection and Android hosting environment.',
          ),
          const SizedBox(height: 18),
          const ConsoleSectionHeader('GitHub account'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: ConsoleTokens.elevated,
                        border: Border.all(color: ConsoleTokens.borderStrong),
                        borderRadius: BorderRadius.circular(
                          ConsoleTokens.radiusSm,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child:
                          avatar?.scheme == 'https' &&
                              avatar?.host == 'avatars.githubusercontent.com'
                          ? Image.network(avatar.toString(), fit: BoxFit.cover)
                          : const Icon(Icons.person_outline, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        profile == null ? 'Signed out' : '@${profile['login']}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (profile != null)
                      OutlinedButton(
                        onPressed: logout,
                        child: const Text('Sign out'),
                      )
                    else
                      FilledButton(
                        onPressed: connect,
                        child: const Text('Connect'),
                      ),
                  ],
                ),
                if (accountError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      accountError!,
                      style: const TextStyle(
                        color: ConsoleTokens.booting,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const ConsoleSectionHeader('Hosting'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Pinggy · temporary HTTPS',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                const Text(
                  'The free tunnel can expire after 60 minutes. If it reconnects, share the new URL.',
                  style: ConsoleTokens.bodyMuted,
                ),
                const Divider(height: 20),
                Text(
                  '${_bytes(engine.projects.fold<int>(0, (total, project) => total + project.revisions.fold<int>(0, (bytes, revision) => bytes + revision.bytes)))} in saved website revisions',
                  style: ConsoleTokens.mono,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const ConsoleSectionHeader('Background hosting'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Hosting stays active when you lock the screen or swipe DePloyee out of Recents.',
                  style: ConsoleTokens.bodyMuted,
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (engine.metrics['batteryExempt'] case final bool exempt)
                      ConsoleBadge(
                        exempt
                            ? 'Battery optimization off'
                            : 'Battery optimization on',
                        exempt ? ConsoleTokens.live : ConsoleTokens.booting,
                      ),
                    if (battery != null && battery < 20)
                      ConsoleBadge(
                        'Low battery ($battery%)',
                        ConsoleTokens.error,
                        mono: true,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'For 24/7 server reliability, allow DePloyee to run without battery optimization. On HyperOS, choose No restrictions in app battery settings.',
                  style: ConsoleTokens.bodyMuted,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () =>
                          _perform(context, engine.platform.powerSettings),
                      icon: const Icon(Icons.battery_saver_outlined, size: 16),
                      label: const Text('Battery optimization'),
                    ),
                    OutlinedButton(
                      onPressed: () => _perform(
                        context,
                        engine.platform.requestIgnoreBatteryOptimization,
                      ),
                      child: const Text('Request exemption'),
                    ),
                    TextButton(
                      onPressed: () =>
                          _perform(context, engine.platform.batterySettings),
                      child: const Text('App settings'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const ConsoleSectionHeader('About DePloyee'),
          const SizedBox(height: 8),
          ConsoleCard(
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'DePloyee 0.1.0',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton(
                  onPressed: () => showLicensePage(
                    context: context,
                    applicationName: 'DePloyee',
                  ),
                  child: const Text('Open-source licenses'),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

String _bytes(int? value) {
  if (value == null) return 'Unavailable';
  if (value < 1024) return '$value B';
  if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KiB';
  if (value < 1024 * 1024 * 1024) {
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  return '${(value / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
}

String _time(DateTime value) {
  String two(int n) => n.toString().padLeft(2, '0');
  final local = value.toLocal();
  return '${two(local.hour)}:${two(local.minute)}';
}

void _message(BuildContext context, String value) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
}

Future<void> _perform(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (error) {
    if (context.mounted) {
      _message(context, DeploymentEngine.friendlyError(error));
    }
  }
}

Future<void> _open(BuildContext context, Uri link) =>
    _perform(context, () async {
      if (!await launchUrl(link, mode: LaunchMode.externalApplication)) {
        throw const DeploymentFailure('Android could not open the browser.');
      }
    });
