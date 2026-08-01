import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Press-and-hold to talk, slide away to cancel.
///
/// The interaction mirrors what people already know from messaging apps: hold
/// to record, release to send, drag off the button to throw it away. Slide-to-
/// cancel matters here because a voice turn is destructive — releasing sends it
/// to the bot and persists both sides of the exchange.
class MicButton extends StatefulWidget {
  const MicButton({
    super.key,
    required this.recording,
    required this.enabled,
    required this.onStart,
    required this.onFinish,
    required this.onCancel,
    this.elapsed = Duration.zero,
  });

  final bool recording;
  final bool enabled;
  final Duration elapsed;

  final VoidCallback onStart;
  final VoidCallback onFinish;
  final VoidCallback onCancel;

  @override
  State<MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<MicButton>
    with SingleTickerProviderStateMixin {
  /// Horizontal drag past this many logical pixels discards the recording.
  static const double _cancelThreshold = 70;

  double _dragDistance = 0;
  bool get _willCancel => _dragDistance > _cancelThreshold;

  /// Finger is down but the long-press hasn't fired yet.
  ///
  /// A long press needs ~500ms of contact before [onLongPressStart] arrives.
  /// Without something in that gap the button feels dead on touch, which is
  /// indistinguishable from "my tap did nothing" — the exact confusion a
  /// hold-only control invites.
  bool _pressed = false;

  /// Drives the halo that breathes while recording, so a live microphone is
  /// obvious without looking at the timer.
  late final AnimationController _pulse;

  /// Tracks threshold crossings so the slide-to-cancel tick fires once per
  /// crossing rather than on every drag event.
  bool _lastWillCancel = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
  }

  @override
  void didUpdateWidget(covariant MicButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only animate while it would be visible — a permanently repeating
    // controller keeps the whole screen rebuilding for nothing.
    if (widget.recording && !oldWidget.recording) {
      _pulse.repeat(reverse: true);
    } else if (!widget.recording && oldWidget.recording) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _handleStart() {
    if (!widget.enabled) return;
    _dragDistance = 0;
    _lastWillCancel = false;
    // The moment of truth: recording has actually begun. Firmer than the
    // touch-down tick so the two are tellable apart without looking.
    HapticFeedback.mediumImpact();
    widget.onStart();
  }

  void _handleEnd() {
    setState(() => _pressed = false);
    if (!widget.recording) return;
    if (_willCancel) {
      HapticFeedback.heavyImpact();
      widget.onCancel();
    } else {
      HapticFeedback.lightImpact();
      widget.onFinish();
    }
    setState(() => _dragDistance = 0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recording = widget.recording;
    final accent = _willCancel ? scheme.error : scheme.primary;

    return GestureDetector(
      // Immediate acknowledgement of contact, before the long press resolves.
      onTapDown: widget.enabled
          ? (_) {
              setState(() => _pressed = true);
              HapticFeedback.selectionClick();
            }
          : null,
      onTapUp: (_) => setState(() => _pressed = false),
      // Fires when the long-press recognizer wins the arena, which is the
      // normal path into recording — not an error.
      onTapCancel: () => setState(() => _pressed = false),
      onLongPressStart: (_) => _handleStart(),
      onLongPressEnd: (_) => _handleEnd(),
      onLongPressMoveUpdate: (details) {
        if (!recording) return;
        // Only leftward travel counts, so scrolling the transcript upward
        // during a recording doesn't discard it.
        final distance = -details.offsetFromOrigin.dx;
        setState(() => _dragDistance = distance.clamp(0, 200));
        if (_willCancel != _lastWillCancel) {
          _lastWillCancel = _willCancel;
          // Arming (and disarming) cancel is worth feeling, since releasing in
          // the armed state throws the recording away.
          HapticFeedback.selectionClick();
        }
      },
      child: AnimatedScale(
        scale: recording ? 1.18 : (_pressed ? 1.10 : 1.0),
        duration: const Duration(milliseconds: 130),
        curve: Curves.easeOut,
        child: AnimatedBuilder(
          animation: _pulse,
          builder: (context, child) {
            return DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: recording
                    ? [
                        BoxShadow(
                          color: accent.withOpacity(0.45 - 0.30 * _pulse.value),
                          blurRadius: 6 + 10 * _pulse.value,
                          spreadRadius: 1 + 7 * _pulse.value,
                        ),
                      ]
                    : null,
              ),
              child: child,
            );
          },
          child: Material(
            color: recording
                ? accent
                : (_pressed
                    // A faint wash under the finger: enough to read as pressed,
                    // not enough to look like it started recording.
                    ? scheme.onSurface.withOpacity(0.10)
                    : Colors.transparent),
            shape: const CircleBorder(),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Icon(
                recording
                    ? (_willCancel ? Icons.delete_outline : Icons.mic)
                    : Icons.mic_none,
                size: 24,
                color: recording
                    ? scheme.onPrimary
                    : (widget.enabled
                        ? scheme.onSurface
                        : scheme.onSurface.withOpacity(0.3)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The overlay shown in place of the composer while recording.
class RecordingIndicator extends StatelessWidget {
  const RecordingIndicator({
    super.key,
    required this.elapsed,
    this.willCancel = false,
    this.partialTranscript,
  });

  final Duration elapsed;
  final bool willCancel;

  /// Live on-device transcription, when the handset supports it.
  final String? partialTranscript;

  String get _formatted {
    final minutes = elapsed.inMinutes.toString().padLeft(2, '0');
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final partial = partialTranscript?.trim() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(Icons.circle, size: 12, color: theme.colorScheme.error),
            const SizedBox(width: 10),
            Text(_formatted, style: theme.textTheme.bodyMedium),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                willCancel ? 'Release to cancel' : 'Slide left to cancel',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        if (partial.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            partial,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontStyle: FontStyle.italic,
              color: theme.colorScheme.onSurface.withOpacity(0.75),
            ),
          ),
        ],
      ],
    );
  }
}
