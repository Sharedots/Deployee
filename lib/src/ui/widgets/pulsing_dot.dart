import 'package:flutter/material.dart';

/// Smoothly pulsing status dot with explicit ticker lifecycle management.
///
/// Only repeats when [active] is true and platform animations are enabled,
/// stopping cleanly on update and disposal so widget tests never leak tickers.
class PulsingDot extends StatefulWidget {
  const PulsingDot({
    super.key,
    required this.color,
    this.active = false,
    this.size = 7,
  });

  final Color color;
  final bool active;
  final double size;

  @override
  State<PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<PulsingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant PulsingDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (widget.active && !reduceMotion && tickerEnabled) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      _controller.value = 1.0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) {
      return _dot(1.0);
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) {
        final t = Curves.easeInOut.transform(_controller.value);
        return _dot(0.45 + 0.55 * t);
      },
    );
  }

  Widget _dot(double opacity) => Container(
    width: widget.size,
    height: widget.size,
    decoration: BoxDecoration(
      color: widget.color.withValues(alpha: opacity),
      shape: BoxShape.circle,
      boxShadow: widget.active
          ? [
              BoxShadow(
                color: widget.color.withValues(alpha: 0.35 * opacity),
                blurRadius: 6,
                spreadRadius: 1,
              ),
            ]
          : null,
    ),
  );
}
