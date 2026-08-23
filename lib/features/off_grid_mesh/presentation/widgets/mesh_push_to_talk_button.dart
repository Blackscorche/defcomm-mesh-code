import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

/// Hold-to-talk control, matching the walkie-talkie PTT the app already ships.
///
/// Deliberately built on [Listener]/`onPointerDown` rather than
/// `GestureDetector.onLongPress*`: a long-press recogniser waits out its ~500ms
/// delay before firing, which on a radio swallows the first half-second of
/// every transmission. Pointer events start capture the instant the finger
/// lands, which is what a PTT key has to do.
class MeshPushToTalkButton extends StatefulWidget {
  const MeshPushToTalkButton({
    super.key,
    required this.onStart,
    required this.onStop,
    this.enabled = true,
    this.size = 92,
    this.showTimer = true,
  });

  /// Begin capture. Returning false (mic denied, no group) leaves the button in
  /// its idle state rather than showing a transmission that isn't happening.
  final Future<bool> Function() onStart;

  /// End capture. [send] is false when the gesture was cancelled — the finger
  /// slid off or the system took the pointer — so the recording is discarded.
  final Future<void> Function({required bool send}) onStop;

  final bool enabled;
  final double size;
  final bool showTimer;

  @override
  State<MeshPushToTalkButton> createState() => _MeshPushToTalkButtonState();
}

class _MeshPushToTalkButtonState extends State<MeshPushToTalkButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  bool _talking = false;
  int _talkSecs = 0;
  Timer? _timer;

  @override
  void dispose() {
    // A pointer-up that never arrives (widget torn down mid-transmission)
    // would otherwise leave the microphone open.
    if (_talking) unawaited(widget.onStop(send: false));
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (!widget.enabled || _talking) return;
    unawaited(HapticFeedback.mediumImpact());
    final started = await widget.onStart();
    if (!mounted) return;
    if (!started) {
      // Capture refused — make sure no transmitting state is left showing.
      setState(() => _talking = false);
      return;
    }
    setState(() {
      _talking = true;
      _talkSecs = 0;
    });
    _pulse.repeat(reverse: true);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _talkSecs++);
    });
  }

  Future<void> _stop({required bool send}) async {
    if (!_talking) return;
    unawaited(HapticFeedback.lightImpact());
    _timer?.cancel();
    _pulse.stop();
    _pulse.value = 0;
    setState(() => _talking = false);
    await widget.onStop(send: send);
  }

  String get _elapsed {
    final m = (_talkSecs ~/ 60).toString().padLeft(2, '0');
    final s = (_talkSecs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final disabled = !widget.enabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Listener(
          onPointerDown: disabled ? null : (_) => _start(),
          onPointerUp: disabled ? null : (_) => _stop(send: true),
          onPointerCancel: disabled ? null : (_) => _stop(send: false),
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (_, __) {
              final glow = _talking ? 20.0 + _pulse.value * 22.0 : 10.0;
              final spread = _talking ? 3.0 + _pulse.value * 9.0 : 2.0;
              final color = disabled
                  ? const Color(0xFF3A3A3A)
                  : _talking
                      ? const Color(0xFFCC2222)
                      : const Color(0xFF4CAF50);
              return Container(
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  boxShadow: disabled
                      ? const []
                      : [
                          BoxShadow(
                            color: (_talking
                                    ? const Color(0xFFE53935)
                                    : const Color(0xFF4CAF50))
                                .withValues(alpha: 0.55),
                            blurRadius: glow,
                            spreadRadius: spread,
                          ),
                        ],
                ),
                child: Icon(
                  disabled ? Icons.mic_off : Icons.mic,
                  color: disabled
                      ? Colors.white.withValues(alpha: 0.3)
                      : Colors.white,
                  size: widget.size * 0.43,
                ),
              );
            },
          ),
        ),
        if (widget.showTimer && _talking) ...[
          const SizedBox(height: 6),
          Text(
            _elapsed,
            style: GoogleFonts.poppins(
              color: const Color(0xFFE53935),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ],
    );
  }
}
