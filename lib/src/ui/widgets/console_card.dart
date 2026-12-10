import 'package:flutter/material.dart';

import '../theme.dart';
import 'pulsing_dot.dart';

/// Sharp boxy panel with 1px hairline border on `#111114` surface.
class ConsoleCard extends StatelessWidget {
  const ConsoleCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color = ConsoleTokens.surface,
    this.borderColor = ConsoleTokens.border,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
  final Color borderColor;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      border: Border.all(color: borderColor),
      borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
    ),
    child: child,
  );
}

/// Uppercase tracked section header (`11px`, `letterSpacing: 0.8`).
class ConsoleSectionHeader extends StatelessWidget {
  const ConsoleSectionHeader(this.title, {super.key, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(title.toUpperCase(), style: ConsoleTokens.sectionHeader),
      ),
      if (trailing != null)
        Text(
          trailing!,
          style: ConsoleTokens.mono.copyWith(
            fontSize: 11,
            color: ConsoleTokens.textMuted,
          ),
        ),
    ],
  );
}

/// Sharp 4px-radius status pill with functional tint (`0.10` alpha) and border (`0.30` alpha).
class ConsoleBadge extends StatelessWidget {
  const ConsoleBadge(
    this.label,
    this.color, {
    super.key,
    this.pulse = false,
    this.mono = false,
  });

  final String label;
  final Color color;
  final bool pulse;
  final bool mono;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(ConsoleTokens.radiusSm),
      border: Border.all(color: color.withValues(alpha: 0.30)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PulsingDot(color: color, active: pulse, size: 6),
        const SizedBox(width: 6),
        Text(
          label,
          style: (mono ? ConsoleTokens.mono : const TextStyle()).copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            height: 1.2,
            color: color,
          ),
        ),
      ],
    ),
  );
}

/// Monospace metadata chip (`4px` radius, `#18181D` surface).
class ConsoleChip extends StatelessWidget {
  const ConsoleChip(this.label, {super.key, this.icon, this.color});

  final String label;
  final IconData? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? ConsoleTokens.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: ConsoleTokens.elevated,
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusSm),
        border: Border.all(color: ConsoleTokens.borderStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: ConsoleTokens.mono.copyWith(
              fontSize: 11,
              height: 1.2,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

/// Destructive / Stop action button with `#EF4444` tint and border.
class ConsoleDangerButton extends StatelessWidget {
  const ConsoleDangerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon = Icons.stop_rounded,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: 16, color: ConsoleTokens.error),
    label: Text(label),
    style: OutlinedButton.styleFrom(
      backgroundColor: ConsoleTokens.error.withValues(alpha: 0.10),
      foregroundColor: ConsoleTokens.error,
      side: BorderSide(color: ConsoleTokens.error.withValues(alpha: 0.35)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
      ),
    ),
  );
}
