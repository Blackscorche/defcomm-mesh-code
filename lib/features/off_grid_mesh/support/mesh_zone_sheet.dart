import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Reviews and removes highlighted zones in a sheet over the live map.
///
/// Deliberately a sheet rather than a pushed screen: the zones themselves are
/// drawn on the map underneath, so keeping the map on screen is the whole
/// point. It also avoids ever mounting a second `EdgezOrganicMap` — the
/// Organic Maps native framework is a process-wide singleton and aborts with
/// `CHECK(!m_loadBookmarksCalled)` if it is initialised twice.
Future<void> showMeshZoneSheet({
  required BuildContext context,
  required MeshZoneStore zoneStore,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF10160A),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) {
        final zones = zoneStore.zones;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'ZONES (${zones.length})',
                        style: GoogleFonts.poppins(
                          color: Colors.white38,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                    if (zones.isNotEmpty)
                      TextButton(
                        onPressed: () {
                          zoneStore.clearAll();
                          setSheetState(() {});
                        },
                        child: Text('Clear all',
                            style: GoogleFonts.poppins(
                                color: Colors.redAccent, fontSize: 12)),
                      ),
                  ],
                ),
                if (zones.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'No zones yet. Close this and pick "Highlight zone" to '
                      'outline an area on the map.',
                      style: GoogleFonts.poppins(color: Colors.white38, fontSize: 13),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: zones.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final zone = zones[index];
                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF14180A),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: Color(zone.colorValue).withValues(alpha: 0.6)),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.terrain,
                                  color: Color(zone.colorValue), size: 20),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(zone.label,
                                        style: GoogleFonts.poppins(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600)),
                                    Text('${zone.points.length} points',
                                        style: GoogleFonts.poppins(
                                            color: Colors.white54, fontSize: 11)),
                                  ],
                                ),
                              ),
                              if (zone.mine)
                                IconButton(
                                  onPressed: () {
                                    zoneStore.removeZone(zone.id);
                                    setSheetState(() {});
                                  },
                                  icon: const Icon(Icons.delete_outline,
                                      color: Colors.white38, size: 18),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
