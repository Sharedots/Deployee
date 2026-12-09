import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../deploy/artifacts.dart';
import '../deploy/backend_runner.dart';
import '../deploy/engine.dart';
import '../deploy/github.dart';
import '../deploy/hosting.dart';
import '../deploy/platform.dart';

part 'deploy_screen.dart';
part 'backend/backend_screen.dart';
part 'projects.dart';

const _background = Color(0xff08090a);
const _surface = Color(0xff101315);
const _card = Color(0xff171d20);
const _border = Color(0xff293236);
const _text = Color(0xfff5fafa);
const _muted = Color(0xffa4b2b6);
const _accent = Color(0xff00e5f2);
const _sky = Color(0xff7ef4fc);
const _green = Color(0xff22c55e);
const _amber = Color(0xfff59e0b);
const _red = Color(0xffef4444);

const _mono = TextStyle(
  fontFamily: 'JetBrains Mono',
  fontSize: 12,
  height: 1.45,
);
const _mutedStyle = TextStyle(color: _muted, height: 1.42);

ThemeData _theme() => ThemeData(
  fontFamily: 'Inter',
  useMaterial3: true,
  brightness: Brightness.dark,
  colorScheme: const ColorScheme.dark(
    primary: _accent,
    onPrimary: _background,
    secondary: _sky,
    surface: _surface,
    error: _red,
    onSurface: _text,
    outline: _border,
  ),
  scaffoldBackgroundColor: _background,
  appBarTheme: const AppBarTheme(
    backgroundColor: _background,
    surfaceTintColor: Colors.transparent,
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: _surface,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: _border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: _border),
    ),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      backgroundColor: _accent,
      foregroundColor: _background,
      minimumSize: const Size(0, 46),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  ),
  dividerColor: _border,
  dividerTheme: const DividerThemeData(color: _border, thickness: 1),
);

class LaunchApp extends StatelessWidget {
  const LaunchApp({super.key, this.error});
  final String? error;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: _theme(),
    home: Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: .84, end: 1),
                duration: _motion(context, 280),
                curve: Curves.easeOutCubic,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: const _Mark(size: 94, bordered: false),
              ),
              const SizedBox(height: 18),
              const Text(
                'DePloyee',
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 16),
              if (error == null)
                const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Text(error!, textAlign: TextAlign.center, style: _mutedStyle),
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
    theme: _theme(),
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
    ).push<bool>(MaterialPageRoute(builder: (_) => _GitHubSetup(engine.auth)));
    if (changed == true && mounted) setState(() => accountError = null);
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
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 13),
            child: Row(
              children: [
                const _Mark(size: 42),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'DePloyee',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.6,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                ListenableBuilder(
                  listenable: engine,
                  builder: (_, _) => _Status(
                    engine.sites.isEmpty ? 'Standby' : 'Hosting',
                    engine.sites.isEmpty ? _muted : _green,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                _Overview(
                  engine,
                  () => _select(2),
                  () => _select(1),
                  () => _select(4),
                ),
                _Projects(engine, () => _select(2)),
                _DeployScreen(engine, _connect),
                _Activity(engine),
                _Settings(engine, _connect, _logout, accountError),
              ],
            ),
          ),
        ],
      ),
    ),
    bottomNavigationBar: SafeArea(
      top: false,
      child: Container(
        decoration: const BoxDecoration(
          color: _surface,
          border: Border(top: BorderSide(color: _border)),
        ),
        child: Row(
          children: [
            _nav(0, Icons.space_dashboard_outlined, 'Overview'),
            _nav(1, Icons.layers_outlined, 'Projects'),
            _nav(2, Icons.arrow_upward_rounded, 'Deploy'),
            _nav(3, Icons.monitor_heart_outlined, 'Activity'),
            _nav(4, Icons.tune_rounded, 'Settings'),
          ],
        ),
      ),
    ),
  );

  Widget _nav(int index, IconData icon, String title) {
    final selected = _tab == index;
    final height = max(
      68.0,
      44 + MediaQuery.textScalerOf(context).scale(10) * 2.4,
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
                AnimatedContainer(
                  duration: _motion(context, 200),
                  curve: Curves.easeOutCubic,
                  width: selected || index == 2 ? 46 : 35,
                  height: 30,
                  decoration: BoxDecoration(
                    color: index == 2
                        ? _accent
                        : selected
                        ? _accent.withValues(alpha: .15)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    icon,
                    size: 20,
                    color: index == 2
                        ? _background
                        : selected
                        ? _sky
                        : _muted,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? _text : _muted,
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
      borderRadius: BorderRadius.circular(size * .24),
      border: bordered ? Border.all(color: _border) : null,
    ),
    child: Image.asset(
      'assets/brand/deployee_logo.png',
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    ),
  );
}

Duration _motion(BuildContext context, int milliseconds) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: milliseconds);

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(17),
    decoration: BoxDecoration(
      color: _surface,
      border: Border.all(color: _border),
      borderRadius: BorderRadius.circular(16),
    ),
    child: child,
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
          fontSize: 33,
          height: 1.13,
          fontWeight: FontWeight.w800,
          letterSpacing: -1.25,
        ),
      ),
      const SizedBox(height: 7),
      Text(description, style: _mutedStyle),
    ],
  );
}

class _Section extends StatelessWidget {
  const _Section(this.title, {this.trailing});
  final String title;
  final String? trailing;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
      if (trailing != null)
        Text(trailing!, style: _mono.copyWith(color: _muted)),
    ],
  );
}

class _Status extends StatelessWidget {
  const _Status(this.title, this.color);
  final String title;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: color.withValues(alpha: .09),
      borderRadius: BorderRadius.circular(30),
      border: Border.all(color: color.withValues(alpha: .24)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.circle, size: 6, color: color),
        const SizedBox(width: 6),
        Text(
          title,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    ),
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
      final battery = engine.metrics['battery'];
      final charging = engine.metrics['charging'] == true;
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 25),
        children: [
          const _Heading('Overview', 'Host static websites from this phone.'),
          const SizedBox(height: 21),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(19),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xff102b30), Color(0xff122022), _surface],
              ),
              border: Border.all(color: const Color(0xff25474d)),
            ),
            padding: const EdgeInsets.all(17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.dns_outlined,
                      color: Color(0xff7ef4fc),
                      size: 21,
                    ),
                    const SizedBox(width: 9),
                    const Expanded(
                      child: Text(
                        'On-device hosting',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                AnimatedSwitcher(
                  duration: _motion(context, 230),
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...previous, if (current != null) current],
                  ),
                  child: Text(
                    key: ValueKey(amount),
                    amount == 0
                        ? 'Deploy a website'
                        : '$amount hosted ${amount == 1 ? 'site' : 'sites'}',
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.8,
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  amount == 0
                      ? 'Paste a public repository URL or choose a GitHub project.'
                      : 'Check the hosting notification to see what’s running when you leave the app.',
                  style: _mutedStyle,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      onPressed: deploy,
                      icon: const Icon(Icons.arrow_upward, size: 18),
                      label: const Text('New deployment'),
                    ),
                    if (amount > 0)
                      TextButton(
                        onPressed: projects,
                        child: const Text('Manage sites'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (amount > 0 && engine.metrics['batteryExempt'] == false)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: settings,
                icon: const Icon(Icons.battery_saver_outlined, size: 16),
                label: const Text('Background hosting settings'),
              ),
            ),
          const SizedBox(height: 21),
          const _Section('Traffic', trailing: 'THIS SESSION'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              children: [
                _Traffic(
                  'Requests',
                  '${engine.requestCount}',
                  engine.samples,
                  _sky,
                ),
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 14),
                _Traffic(
                  'Response body sent',
                  _bytes(engine.bytesSent),
                  engine.bytesSamples,
                  const Color(0xff7ef4fc),
                ),
              ],
            ),
          ),
          const SizedBox(height: 21),
          const _Section('Device health'),
          const SizedBox(height: 10),
          _Panel(
            child: Wrap(
              spacing: 18,
              runSpacing: 15,
              children: [
                _metric(
                  Icons.battery_charging_full,
                  'Battery',
                  battery == null
                      ? 'Unavailable'
                      : '$battery%${charging ? ' · charging' : ''}',
                ),
                _metric(
                  Icons.wifi,
                  'Network',
                  '${engine.metrics['network'] ?? 'Unavailable'}',
                ),
                _metric(
                  Icons.storage,
                  'Storage free',
                  _bytes(engine.metrics['storage'] as int?),
                ),
                _metric(
                  Icons.memory,
                  'App memory (PSS)',
                  _bytes(engine.metrics['memory'] as int?),
                ),
              ],
            ),
          ),
          const SizedBox(height: 21),
          const _Section('Recent activity'),
          const SizedBox(height: 9),
          if (engine.events.isEmpty)
            const _Panel(
              child: Text(
                'Deployment events will appear here.',
                style: _mutedStyle,
              ),
            )
          else
            _Panel(
              child: Column(
                children: engine.events.reversed
                    .take(3)
                    .map((event) => _EventRow(event))
                    .toList(),
              ),
            ),
        ],
      );
    },
  );

  Widget _metric(IconData icon, String label, String value) => SizedBox(
    width: 132,
    child: Row(
      children: [
        Icon(icon, size: 18, color: _sky),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(color: _muted, fontSize: 11)),
              Text(value, style: _mono.copyWith(fontWeight: FontWeight.w700)),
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
            Text(label, style: _mutedStyle),
            Text(
              value,
              style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: -.5,
              ),
            ),
          ],
        ),
      ),
      SizedBox(
        width: 108,
        height: 40,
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
      ..color = _border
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
        ..strokeWidth = 1.7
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
      padding: const EdgeInsets.all(20),
      children: [
        const _Heading(
          'Activity',
          'Deployment steps and tunnel events from this session.',
        ),
        const SizedBox(height: 20),
        _Panel(
          child: engine.events.isEmpty
              ? const Text('No activity yet.', style: _mutedStyle)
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
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Icon(Icons.circle, size: 7, color: _sky),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(event.message),
              Text(
                '${_time(event.timestamp)} · ${event.project}',
                style: _mono.copyWith(color: _muted, fontSize: 10),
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
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const _Heading(
            'Settings',
            'Manage your GitHub connection and Android hosting settings.',
          ),
          const SizedBox(height: 22),
          const _Section('GitHub account'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: _card,
                      foregroundImage:
                          avatar?.scheme == 'https' &&
                              avatar?.host == 'avatars.githubusercontent.com'
                          ? NetworkImage(avatar.toString())
                          : null,
                      child: const Icon(Icons.person_outline),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        profile == null ? 'Signed out' : '@${profile['login']}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (profile != null)
                      TextButton(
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
                      style: const TextStyle(color: _amber),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const _Section('Hosting'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Pinggy · temporary HTTPS',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 5),
                const Text(
                  'The free tunnel can expire after 60 minutes. If it reconnects, share the new URL.',
                  style: _mutedStyle,
                ),
                const Divider(height: 24),
                Text(
                  '${_bytes(engine.projects.fold<int>(0, (total, project) => total + project.revisions.fold<int>(0, (bytes, revision) => bytes + revision.bytes)))} in saved website revisions',
                  style: _mono,
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const _Section('Background hosting'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Hosting stays active when you lock the screen or swipe DePloyee out of Recents.',
                  style: _mutedStyle,
                ),
                const SizedBox(height: 10),
                if (engine.metrics['batteryExempt'] case final bool exempt) ...[
                  _Status(
                    exempt
                        ? 'Battery optimization off'
                        : 'Battery optimization on',
                    exempt ? _green : _amber,
                  ),
                  const SizedBox(height: 10),
                ],
                const Text(
                  'For longer idle periods, allow DePloyee to run without battery optimization. On HyperOS, choose No restrictions in app battery settings.',
                  style: _mutedStyle,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: [
                    TextButton.icon(
                      onPressed: () =>
                          _perform(context, engine.platform.powerSettings),
                      icon: const Icon(Icons.battery_saver_outlined),
                      label: const Text('Battery optimization'),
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
          const SizedBox(height: 22),
          const _Section('About DePloyee'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'DePloyee 0.1.0',
                  style: TextStyle(fontWeight: FontWeight.w700),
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
