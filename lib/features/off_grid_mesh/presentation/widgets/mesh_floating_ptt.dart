import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/widgets/mesh_push_to_talk_button.dart';

/// Draggable push-to-talk that floats over the map, so the operator can talk
/// without leaving the tactical picture — which is exactly when PTT matters.
///
/// Drop this inside the map's [Stack]; it positions itself.
class MeshFloatingPtt extends StatefulWidget {
  const MeshFloatingPtt({
    super.key,
    required this.store,
    required this.onPickGroup,
    this.initialOffset,
  });

  final MeshGroupStore store;

  /// Opens the group picker when no group is active — the control is useless
  /// until one is chosen, so it offers the fix rather than just sitting dead.
  final VoidCallback onPickGroup;

  final Offset? initialOffset;

  @override
  State<MeshFloatingPtt> createState() => _MeshFloatingPttState();
}

class _MeshFloatingPttState extends State<MeshFloatingPtt> {
  Offset? _offset;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.store.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const cardWidth = 170.0;
        const cardHeight = 128.0;
        // Defaults to bottom-right, clear of the map's own chips top-left.
        final offset = _offset ??
            widget.initialOffset ??
            Offset(
              math.max(constraints.maxWidth - cardWidth - 16, 0),
              math.max(constraints.maxHeight - cardHeight - 16, 0),
            );

        final group = widget.store.activeGroup;
        final reachable =
            group == null ? 0 : widget.store.membersOf(group).length;
        final speaking = widget.store.speakingName;

        return Positioned(
          left: offset.dx,
          top: offset.dy,
          child: GestureDetector(
            // Drag the card body to reposition. The PTT button itself uses
            // pointer events, so pressing it never starts a drag.
            onPanUpdate: (details) {
              setState(() {
                _offset = Offset(
                  (offset.dx + details.delta.dx)
                      .clamp(0.0, math.max(constraints.maxWidth - cardWidth, 0)),
                  (offset.dy + details.delta.dy).clamp(
                      0.0, math.max(constraints.maxHeight - cardHeight, 0)),
                );
              });
            },
            child: Container(
              width: cardWidth,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF10160A).withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: speaking != null
                      ? const Color(0xFFE53935)
                      : Colors.white12,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.drag_indicator,
                          color: Colors.white24, size: 14),
                      const SizedBox(width: 4),
                      Expanded(
                        child: GestureDetector(
                          onTap: widget.onPickGroup,
                          child: Text(
                            group?.name ?? 'Pick a group',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.poppins(
                              color: group == null
                                  ? Colors.white38
                                  : Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    speaking != null
                        ? '$speaking is talking'
                        : group == null
                            ? 'Tap to choose'
                            : '$reachable on mesh',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.poppins(
                      color: speaking != null
                          ? const Color(0xFFE53935)
                          : Colors.white38,
                      fontSize: 10.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  MeshPushToTalkButton(
                    size: 64,
                    enabled: group != null && reachable > 0,
                    onStart: () async {
                      final active = widget.store.activeGroup;
                      if (active == null) return false;
                      return widget.store.startPushToTalk();
                    },
                    onStop: ({required bool send}) async {
                      final active = widget.store.activeGroup;
                      if (!send || active == null) {
                        await widget.store.cancelPushToTalk();
                        return;
                      }
                      await widget.store.finishPushToTalk(active);
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
