import 'package:flutter/material.dart';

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

class _MicButtonState extends State<MicButton> {
  /// Horizontal drag past this many logical pixels discards the recording.
  static const double _cancelThreshold = 70;

  double _dragDistance = 0;
  bool get _willCancel => _dragDistance > _cancelThreshold;

  void _handleStart() {
    if (!widget.enabled) return;
    _dragDistance = 0;
    widget.onStart();
  }

  void _handleEnd() {
    if (!widget.recording) return;
    if (_willCancel) {
      widget.onCancel();
    } else {
      widget.onFinish();
    }
    setState(() => _dragDistance = 0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recording = widget.recording;

    return GestureDetector(
      onLongPressStart: (_) => _handleStart(),
      onLongPressEnd: (_) => _handleEnd(),
      onLongPressMoveUpdate: (details) {
        if (!recording) return;
        // Only leftward travel counts, so scrolling the transcript upward
        // during a recording doesn't discard it.
        final distance = -details.offsetFromOrigin.dx;
        setState(() => _dragDistance = distance.clamp(0, 200));
      },
      child: Material(
        color: recording
            ? (_willCancel ? scheme.error : scheme.primary)
            : Colors.transparent,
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
