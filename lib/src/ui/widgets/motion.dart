import 'package:flutter/material.dart';

import '../theme.dart';

/// Motion curves inspired by Linear/Vercel Silk, Material 3, and Cupertino.
abstract final class ConsoleMotion {
  /// Exponential-out curve for glassy, unhurried deceleration.
  static const silkCurve = Cubic(0.16, 1.0, 0.3, 1.0);

  /// Quartic-out curve for calm tab switches and micro-scales.
  static const quartCurve = Cubic(0.25, 1.0, 0.5, 1.0);

  /// Emphasized decelerate curve for Material 3 Shared Axis transitions.
  static const emphasizedCurve = Cubic(0.2, 0.0, 0.0, 1.0);

  /// Clean exit curve for outgoing shared-axis content.
  static const exitCurve = Cubic(0.4, 0.0, 1.0, 1.0);
}

/// Material 3 Shared Axis switcher: outgoing clears early, incoming glides in.
class ConsoleSwitcher extends StatelessWidget {
  const ConsoleSwitcher({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = ConsoleTokens.motion(context, 300);
    final reverseDuration = ConsoleTokens.motion(context, 220);
    return AnimatedSwitcher(
      duration: duration,
      reverseDuration: reverseDuration,
      switchInCurve: ConsoleMotion.emphasizedCurve,
      switchOutCurve: ConsoleMotion.exitCurve,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.topCenter,
        children: [
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      transitionBuilder: (child, animation) {
        final fade = CurvedAnimation(
          parent: animation,
          curve: const Interval(0.22, 1.0, curve: Curves.easeOut),
          reverseCurve: const Interval(0.0, 0.42, curve: Curves.easeIn),
        );
        final slide = Tween<Offset>(
          begin: const Offset(0, 0.024),
          end: Offset.zero,
        ).animate(animation);
        final scale = Tween<double>(begin: 0.985, end: 1.0).animate(animation);
        return FadeTransition(
          opacity: fade,
          child: SlideTransition(
            position: slide,
            child: ScaleTransition(scale: scale, child: child),
          ),
        );
      },
      child: child,
    );
  }
}

/// Tactile press wrapper with subtle 0.98 scale feedback.
class TactilePress extends StatefulWidget {
  const TactilePress({
    super.key,
    required this.child,
    this.onTap,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  State<TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<TactilePress> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.onTap != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: active ? (_) => setState(() => _pressed = true) : null,
      onTapUp: active ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: active ? () => setState(() => _pressed = false) : null,
      onTap: active ? widget.onTap : null,
      child: AnimatedScale(
        scale: _pressed ? 0.975 : 1.0,
        duration: ConsoleTokens.motion(context, 120),
        curve: ConsoleMotion.silkCurve,
        child: widget.child,
      ),
    );
  }
}

/// Collapsible section with AnimatedSize + AnimatedRotation chevron.
class ConsoleDrawer extends StatelessWidget {
  const ConsoleDrawer({
    super.key,
    required this.title,
    required this.expanded,
    required this.onToggle,
    required this.child,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = ConsoleTokens.motion(context, 280);
    return Container(
      decoration: BoxDecoration(
        color: ConsoleTokens.surface,
        border: Border.all(color: ConsoleTokens.border),
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(ConsoleTokens.radiusMd),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: ConsoleTokens.textPrimary,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: const TextStyle(
                              fontSize: 11,
                              color: ConsoleTokens.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: duration,
                    curve: ConsoleMotion.silkCurve,
                    child: const Icon(
                      Icons.keyboard_arrow_down,
                      size: 18,
                      color: ConsoleTokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: duration,
            curve: ConsoleMotion.silkCurve,
            alignment: Alignment.topCenter,
            child: expanded
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: child,
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// Staggered entrance reveal for list items and cards.
class StaggeredReveal extends StatelessWidget {
  const StaggeredReveal({
    super.key,
    required this.index,
    required this.child,
  });

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final delayMs = (index.clamp(0, 6)) * 40;
    final duration = ConsoleTokens.motion(context, 260 + delayMs);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: ConsoleMotion.silkCurve,
      builder: (_, value, content) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 10),
          child: content,
        ),
      ),
      child: child,
    );
  }
}

/// Cupertino / Silk paired-parallax glide for pushing and popping sub-screens.
class ConsolePageRoute<T> extends PageRouteBuilder<T> {
  ConsolePageRoute({required WidgetBuilder builder, super.settings})
    : super(
        transitionDuration: const Duration(milliseconds: 340),
        reverseTransitionDuration: const Duration(milliseconds: 280),
        pageBuilder: (context, _, _) => builder(context),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (MediaQuery.disableAnimationsOf(context)) return child;
          final primary = CurvedAnimation(
            parent: animation,
            curve: ConsoleMotion.silkCurve,
            reverseCurve: ConsoleMotion.exitCurve,
          );
          final secondary = CurvedAnimation(
            parent: secondaryAnimation,
            curve: ConsoleMotion.silkCurve,
            reverseCurve: ConsoleMotion.exitCurve,
          );
          final primaryFade = CurvedAnimation(
            parent: animation,
            curve: const Interval(0.0, 0.62, curve: Curves.easeOut),
            reverseCurve: const Interval(0.25, 1.0, curve: Curves.easeIn),
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: Offset.zero,
              end: const Offset(-0.04, 0),
            ).animate(secondary),
            child: FadeTransition(
              opacity: Tween<double>(begin: 1.0, end: 0.90).animate(secondary),
              child: FadeTransition(
                opacity: primaryFade,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0.10, 0),
                    end: Offset.zero,
                  ).animate(primary),
                  child: child,
                ),
              ),
            ),
          );
        },
      );
}

/// Minimal fade-through + micro-scale motion for bottom-nav tab switches.
class TabMotionWrapper extends StatelessWidget {
  const TabMotionWrapper({
    super.key,
    required this.active,
    required this.child,
  });

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = ConsoleTokens.motion(context, 260);
    return AnimatedOpacity(
      opacity: active ? 1.0 : 0.0,
      duration: duration,
      curve: ConsoleMotion.quartCurve,
      child: AnimatedScale(
        scale: active ? 1.0 : 0.988,
        duration: duration,
        curve: ConsoleMotion.quartCurve,
        child: AnimatedSlide(
          offset: active ? Offset.zero : const Offset(0, 0.008),
          duration: duration,
          curve: ConsoleMotion.quartCurve,
          child: child,
        ),
      ),
    );
  }
}
