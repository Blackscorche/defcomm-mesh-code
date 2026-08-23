import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_assets_view.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Phone entry point for the same radio-connect + sensor-telemetry view the
/// tablet dashboard shows as its "Assets" tab.
class MeshAssetsPage extends StatelessWidget {
  const MeshAssetsPage({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: const Color(0xFF10160A),
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text('Assets', style: GoogleFonts.poppins(color: Colors.white)),
      ),
      body: AnimatedBuilder(
        animation: session,
        builder: (context, _) => MeshAssetsView(session: session),
      ),
    );
  }
}
