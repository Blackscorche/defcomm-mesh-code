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
