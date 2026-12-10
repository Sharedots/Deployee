import 'dart:async';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'pulsing_dot.dart';

enum PipelineStageState { pending, active, done, error }

class PipelineStep {
  const PipelineStep(this.label, this.state);

  final String label;
  final PipelineStageState state;
}

/// 6-stage deployment pipeline stepper with live progress bar, speed, and elapsed timer.
class PipelineStepper extends StatefulWidget {
  const PipelineStepper({
    super.key,
    required this.steps,
    this.progress,
    this.detailText,
    this.active = false,
  });

  final List<PipelineStep> steps;
  final double? progress;
  final String? detailText;
  final bool active;

  @override
  State<PipelineStepper> createState() => _PipelineStepperState();
}

class _PipelineStepperState extends State<PipelineStepper> {
  Timer? _timer;
  DateTime? _startedAt;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant PipelineStepper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.active) {
      _startedAt ??= DateTime.now();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _startedAt == null) return;
        setState(() {
          _elapsedSeconds = DateTime.now().difference(_startedAt!).inSeconds;
        });
      });
    } else {
      _startedAt = null;
      _elapsedSeconds = 0;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pct = widget.progress == null
        ? null
        : '${(widget.progress!.clamp(0.0, 1.0) * 100).round()}%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final step in widget.steps) _StepChip(step),
          ],
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: widget.progress?.clamp(0.0, 1.0),
            minHeight: 4,
            backgroundColor: ConsoleTokens.divider,
            valueColor: const AlwaysStoppedAnimation<Color>(
              ConsoleTokens.booting,
            ),
          ),
        ),
        if (widget.detailText != null || pct != null || widget.active) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.detailText ?? '',
                  style: ConsoleTokens.mono.copyWith(
                    fontSize: 11,
                    color: ConsoleTokens.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (pct != null) ...[
                const SizedBox(width: 8),
                Text(
                  pct,
                  style: ConsoleTokens.mono.copyWith(
                    fontSize: 11,
                    color: ConsoleTokens.booting,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              if (widget.active) ...[
                const SizedBox(width: 8),
                Text(
                  '${_elapsedSeconds}s',
                  style: ConsoleTokens.mono.copyWith(
                    fontSize: 11,
                    color: ConsoleTokens.textMuted,
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

class _StepChip extends StatelessWidget {
  const _StepChip(this.step);

  final PipelineStep step;

  @override
  Widget build(BuildContext context) {
    final color = switch (step.state) {
      PipelineStageState.done => ConsoleTokens.live,
      PipelineStageState.active => ConsoleTokens.booting,
      PipelineStageState.error => ConsoleTokens.error,
      PipelineStageState.pending => ConsoleTokens.textMuted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: step.state == PipelineStageState.pending
            ? ConsoleTokens.elevated
            : color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(ConsoleTokens.radiusSm),
        border: Border.all(
          color: step.state == PipelineStageState.pending
              ? ConsoleTokens.border
              : color.withValues(alpha: 0.30),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (step.state == PipelineStageState.done)
            Icon(Icons.check, size: 11, color: color)
          else if (step.state == PipelineStageState.error)
            Icon(Icons.close, size: 11, color: color)
          else
            PulsingDot(
              color: color,
              active: step.state == PipelineStageState.active,
              size: 6,
            ),
          const SizedBox(width: 5),
          Text(
            step.label,
            style: ConsoleTokens.mono.copyWith(
              fontSize: 11,
              height: 1.2,
              color: step.state == PipelineStageState.pending
                  ? ConsoleTokens.textMuted
                  : color,
              fontWeight: step.state == PipelineStageState.active
                  ? FontWeight.w700
                  : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
