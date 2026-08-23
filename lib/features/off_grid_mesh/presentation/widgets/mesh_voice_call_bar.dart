import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Persistent call bar shown above the mesh screen's content whenever a live
/// voice call is ringing, outgoing, or active — visible regardless of which
/// tab/screen the user is on, since a call can arrive at any time. Shared by
/// the phone contacts/map view and the tablet tactical dashboard so both
/// surfaces get the same offline mesh calling UI.
class MeshVoiceCallBar extends StatelessWidget {
  const MeshVoiceCallBar({
    super.key,
    required this.peerName,
    required this.phase,
    required this.onAccept,
    required this.onEnd,
  });

  final String peerName;
  final EdgezVoiceCallPhase phase;
  final VoidCallback onAccept;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final String label = switch (phase) {
      EdgezVoiceCallPhase.outgoing => 'Calling $peerName…',
      EdgezVoiceCallPhase.incoming => '$peerName is calling…',
      EdgezVoiceCallPhase.active => 'On call with $peerName',
      EdgezVoiceCallPhase.idle => '',
    };
    return Container(
      width: double.infinity,
      color: AppColors.secondaryGreen.withValues(alpha: 0.9),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          const Icon(Icons.call, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
          if (phase == EdgezVoiceCallPhase.incoming)
            IconButton(
              icon: const Icon(Icons.call, color: Colors.greenAccent),
              tooltip: 'Accept',
              onPressed: onAccept,
            ),
          IconButton(
            icon: const Icon(Icons.call_end, color: Colors.redAccent),
            tooltip: phase == EdgezVoiceCallPhase.incoming ? 'Decline' : 'End call',
            onPressed: onEnd,
          ),
        ],
      ),
    );
  }
}

/// Full-screen mesh call UI, shown for the whole life of a call.
///
/// The persistent [MeshVoiceCallBar] stays for the case where the user
/// navigates away mid-call; this is the primary surface, matching the
/// dedicated call screen in the EdgeZ SDK example — large peer name, phase
/// label, live elapsed timer once the call goes active, and accept/decline or
/// end actions sized for use without looking.
class MeshVoiceCallScreen extends StatefulWidget {
  const MeshVoiceCallScreen({
    super.key,
    required this.session,
    required this.onAccept,
    required this.onEnd,
  });

  final EdgezMeshSession session;
  final Future<void> Function() onAccept;
  final Future<void> Function() onEnd;

  @override
  State<MeshVoiceCallScreen> createState() => _MeshVoiceCallScreenState();
}

class _MeshVoiceCallScreenState extends State<MeshVoiceCallScreen> {
  Timer? _ticker;
  DateTime? _activeSince;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    _syncTicker();
  }

  @override
  void dispose() {
    // Guards against a stuck-open mic if the widget goes away mid-hold —
    // dragging to another app, or the remote end hanging up under a finger
    // still on the button.
    if (_talking) unawaited(widget.session.setVoiceTransmit(false));
    widget.session.removeListener(_onChanged);
    _ticker?.cancel();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    final state = widget.session.state;
    final phase = state.voiceCall.phase;
    final isOpenManet =
        state.nodes[state.voiceCall.peerNodeNum ?? 0]?.isPublicChannel == true;
    if (phase == EdgezVoiceCallPhase.active && !isOpenManet && !_talking) {
      // Regular 1:1 calls transmit continuously — only OpenMANET channels
      // (broadcast, shared by everyone on the channel) keep hold-to-talk,
      // since those need explicit turn-taking the way the SDK's own example
      // does it. `_talking` guards this so it only fires once per call.
      _talking = true;
      unawaited(widget.session.setVoiceTransmit(true));
    }
    if (_talking && phase != EdgezVoiceCallPhase.active) {
      _talking = false;
      unawaited(widget.session.setVoiceTransmit(false));
    }
    setState(() {});
    _syncTicker();
  }

  /// Runs a 1s ticker only while the call is active, so the elapsed clock
  /// advances without rebuilding during ringing.
  void _syncTicker() {
    final phase = widget.session.state.voiceCall.phase;
    if (phase == EdgezVoiceCallPhase.active) {
      _activeSince ??= DateTime.now();
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
      _activeSince = null;
    }
  }

  String get _elapsed {
    final since = _activeSince;
    if (since == null) return '';
    final d = DateTime.now().difference(since);
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// True while the talk button is held, so it can be released even if the
  /// finger drags off the button — `onTapUp`/`onTapCancel` alone would leave
  /// the mic hot on a bad drag.
  bool _talking = false;

  void _setTransmit(bool enabled) {
    if (_talking == enabled) return;
    setState(() => _talking = enabled);
    unawaited(widget.session.setVoiceTransmit(enabled));
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final call = state.voiceCall;
    final peerNode = state.nodes[call.peerNodeNum ?? 0];
    final peer = peerNode?.resolvedDisplayName ?? 'Unknown contact';
    final incoming = call.phase == EdgezVoiceCallPhase.incoming;
    final active = call.phase == EdgezVoiceCallPhase.active;

    // Public channels (the SDK's built-in talkgroups) are broadcast, live
    // comms rather than a private call — the vendor's own example app labels
    // this exact case "OpenMANET Comms" instead of a normal voice call.
    final isOpenManet = peerNode?.isPublicChannel == true;

    final String status = switch (call.phase) {
      EdgezVoiceCallPhase.outgoing => 'Calling…',
      EdgezVoiceCallPhase.incoming =>
        isOpenManet ? 'Joining channel…' : 'Incoming mesh call',
      EdgezVoiceCallPhase.active =>
        active && isOpenManet && _talking ? 'Transmitting… $_elapsed' : _elapsed,
      EdgezVoiceCallPhase.idle => 'Call ended',
    };

    return PopScope(
      // A call must be ended deliberately, not swiped away.
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0F05),
        body: SafeArea(
          child: Column(
            children: [
              const Spacer(),
              CircleAvatar(
                radius: 48,
                backgroundColor: const Color(0xFF243808),
                child: isOpenManet
                    ? const Icon(Icons.campaign, color: Colors.white, size: 40)
                    : Text(
                        peer.isNotEmpty ? peer[0].toUpperCase() : '?',
                        style: GoogleFonts.poppins(
                            color: Colors.white,
                            fontSize: 36,
                            fontWeight: FontWeight.w600),
                      ),
              ),
              const SizedBox(height: 20),
              Text(
                peer,
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w600),
              ),
              if (isOpenManet)
                Text(
                  'OpenMANET Comms',
                  style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12),
                ),
              const SizedBox(height: 8),
              Text(
                status,
                style: GoogleFonts.poppins(
                  color: call.phase == EdgezVoiceCallPhase.active
                      ? AppColors.secondaryGreen
                      : Colors.white54,
                  fontSize: 16,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Off-grid mesh · no cellular or internet',
                style:
                    GoogleFonts.poppins(color: Colors.white24, fontSize: 11),
              ),
              const Spacer(),
              // Regular 1:1 calls transmit continuously as soon as they
              // connect (see `_onChanged`) — no button needed, just a mic-open
              // indicator. OpenMANET channels are shared broadcast, so those
              // still need the SDK's hold-to-talk turn-taking.
              if (active && isOpenManet)
                // Held, not tapped: releasing must always stop transmit, even
                // if the call ends or the finger drags off the button, so
                // onTapCancel is wired the same as onTapUp.
                GestureDetector(
                  onTapDown: (_) => _setTransmit(true),
                  onTapUp: (_) => _setTransmit(false),
                  onTapCancel: () => _setTransmit(false),
                  child: Container(
                    width: 96,
                    height: 96,
                    margin: const EdgeInsets.only(bottom: 24),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _talking
                          ? AppColors.secondaryGreen
                          : const Color(0xFF1E2413),
                      border: Border.all(
                        color: _talking ? AppColors.secondaryGreen : Colors.white24,
                        width: 2,
                      ),
                    ),
                    child: Icon(
                      Icons.mic,
                      color: _talking ? Colors.black : Colors.white70,
                      size: 36,
                    ),
                  ),
                )
              else if (active)
                Container(
                  width: 72,
                  height: 72,
                  margin: const EdgeInsets.only(bottom: 24),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.secondaryGreen.withValues(alpha: 0.15),
                    border: Border.all(color: AppColors.secondaryGreen, width: 2),
                  ),
                  child: const Icon(Icons.mic, color: AppColors.secondaryGreen, size: 30),
                ),
              if (active)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    isOpenManet ? 'Hold to talk on channel' : 'Mic open',
                    style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(bottom: 48),
                child: Row(
                  mainAxisAlignment: incoming
                      ? MainAxisAlignment.spaceEvenly
                      : MainAxisAlignment.center,
                  children: [
                    if (incoming)
                      _CallAction(
                        icon: Icons.call,
                        color: AppColors.secondaryGreen,
                        label: 'Accept',
                        onPressed: () => unawaited(widget.onAccept()),
                      ),
                    _CallAction(
                      icon: Icons.call_end,
                      color: Colors.redAccent,
                      label: incoming ? 'Decline' : 'End',
                      onPressed: () => unawaited(widget.onEnd()),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CallAction extends StatelessWidget {
  const _CallAction({
    required this.icon,
    required this.color,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final Color color;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Icon(icon, color: Colors.white, size: 30),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(label,
            style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12)),
      ],
    );
  }
}
