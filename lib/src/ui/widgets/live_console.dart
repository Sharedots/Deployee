import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Monospace `#0C0C0E` live console with wrap/copy/clear, level coloring,
/// and smart auto-scroll that pauses when the user scrolls up.
class LiveConsole extends StatefulWidget {
  const LiveConsole({
    super.key,
    required this.content,
    this.emptyText = 'No output yet.',
    this.title = 'Logs',
    this.onClear,
    this.maxHeight = 260,
  });

  final String content;
  final String emptyText;
  final String title;
  final VoidCallback? onClear;
  final double maxHeight;

  @override
  State<LiveConsole> createState() => _LiveConsoleState();
}

class _LiveConsoleState extends State<LiveConsole> {
  final _scroll = ScrollController();
  bool _wrap = true;
  bool _autoScroll = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant LiveConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.content != oldWidget.content && _autoScroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToBottom());
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    final atBottom = (_scroll.offset >= max - 24);
    if (atBottom != _autoScroll) {
      setState(() => _autoScroll = atBottom);
    }
  }

  void _jumpToBottom() {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    if (!_autoScroll && mounted) {
      setState(() => _autoScroll = true);
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  Color _lineColor(String line) {
    final lower = line.toLowerCase();
    if (lower.contains('error') ||
        lower.contains('fatal') ||
        lower.contains('failed') ||
        lower.contains('exception')) {
      return ConsoleTokens.error;
    }
    if (lower.contains('warn') || lower.contains('retry')) {
      return ConsoleTokens.booting;
    }
    if (lower.contains('ready') ||
        lower.contains('listening') ||
        lower.contains('healthy') ||
        lower.contains('http 200')) {
      return ConsoleTokens.live;
    }
    return ConsoleTokens.textSecondary;
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.content.trimRight().isEmpty
        ? const <String>[]
        : widget.content.trimRight().split('\n');
    return Container(
      decoration: BoxDecoration(
        color: ConsoleTokens.terminal,
        border: Border.all(color: ConsoleTokens.border),
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: const BoxDecoration(
              color: ConsoleTokens.surface,
              border: Border(bottom: BorderSide(color: ConsoleTokens.divider)),
            ),
            child: Row(
              children: [
                Text(
                  widget.title.toUpperCase(),
                  style: ConsoleTokens.sectionHeader.copyWith(fontSize: 10),
                ),
                const Spacer(),
                _ToolbarButton(
                  icon: _wrap ? Icons.wrap_text : Icons.notes,
                  tooltip: _wrap ? 'Disable wrap' : 'Enable wrap',
                  onTap: () => setState(() => _wrap = !_wrap),
                ),
                _ToolbarButton(
                  icon: Icons.copy,
                  tooltip: 'Copy logs',
                  onTap: widget.content.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(
                            ClipboardData(text: widget.content),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Logs copied.')),
                          );
                        },
                ),
                if (widget.onClear != null)
                  _ToolbarButton(
                    icon: Icons.delete_sweep_outlined,
                    tooltip: 'Clear logs',
                    onTap: widget.content.isEmpty ? null : widget.onClear,
                  ),
              ],
            ),
          ),
          Stack(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: 72,
                  maxHeight: widget.maxHeight,
                ),
                child: Scrollbar(
                  controller: _scroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    primary: false,
                    padding: const EdgeInsets.all(10),
                    scrollDirection: Axis.vertical,
                    child: _wrap
                        ? _linesColumn(lines)
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            primary: false,
                            child: _linesColumn(lines),
                          ),
                  ),
                ),
              ),
              if (!_autoScroll && lines.isNotEmpty)
                Positioned(
                  right: 10,
                  bottom: 10,
                  child: GestureDetector(
                    onTap: _jumpToBottom,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: ConsoleTokens.elevated,
                        border: Border.all(color: ConsoleTokens.borderStrong),
                        borderRadius: BorderRadius.circular(
                          ConsoleTokens.radiusSm,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.arrow_downward,
                            size: 12,
                            color: ConsoleTokens.textPrimary,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Jump to latest',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: ConsoleTokens.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _linesColumn(List<String> lines) {
    if (lines.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          widget.emptyText,
          style: ConsoleTokens.mono.copyWith(color: ConsoleTokens.textMuted),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          SelectableText(
            line,
            style: ConsoleTokens.mono.copyWith(color: _lineColor(line)),
          ),
      ],
    );
  }
}

class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    padding: const EdgeInsets.all(4),
    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    icon: Icon(
      icon,
      size: 15,
      color: onTap == null
          ? ConsoleTokens.textMuted
          : ConsoleTokens.textSecondary,
    ),
  );
}
