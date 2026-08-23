import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_local_cache.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_driver_store_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_firmware_update_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_config_sync.dart';
import 'package:off_grid_mesh/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:get_storage/get_storage.dart';
import 'package:google_fonts/google_fonts.dart';

/// Nearby-radio connect list plus sensor telemetry — "Assets" on the tablet
/// dashboard's tab bar, and reached from Tools on the phone map. Shared by
/// both so there is exactly one BLE-connect code path to keep in sync with
/// [applyMeshConfig], instead of two screens quietly drifting apart (which is
/// exactly what happened before this file existed: the tablet's own copy of
/// this list was missing the config-reapply-before-connect step that the
/// phone screen had, so its contacts never populated).
class MeshAssetsView extends StatefulWidget {
  const MeshAssetsView({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  State<MeshAssetsView> createState() => _MeshAssetsViewState();
}

class _MeshAssetsViewState extends State<MeshAssetsView> {
  final _bleConfigStore = EdgezBleConfigurationStore();
  final _cache = MeshLocalCache(serviceLocator<GetStorage>());

  /// Remembers the radio so the next launch reconnects on its own.
  Future<void> _rememberRadio(EdgezBleDevice device) async {
    try {
      await _bleConfigStore.saveSelectedDevice(device);
      await _bleConfigStore.setAutoConnect(true);
    } catch (e) {
      debugPrint('⚠️ Could not remember radio: $e');
    }
  }

  Future<void> _connect(EdgezBleDevice device) async {
    await _rememberRadio(device);
    // Guide order: stop scanning, then connect.
    await widget.session.stopBleScan();
    try {
      // Reapplies the current mesh config immediately before connecting —
      // without this a fast native "ready" event races ahead of
      // configuration: BLE connects but the radio never actually joins the
      // mesh, so real contacts never appear (only the SDK's built-in public
      // channels, which don't need a join).
      await applyMeshConfig(widget.session, resolveMeshJoinSettings(_cache));
    } catch (e) {
      debugPrint('⚠️ Could not refresh mesh config before connect: $e');
    }
    try {
      // Must be granted before connecting for background message/call
      // notifications to be permitted.
      await widget.session.sdk.requestNotificationPermission();
    } catch (_) {}
    await widget.session.connectBle(device.id);
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final connected = state.connection == EdgezConnectionType.ble;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Nearby SignalX radios',
            style: GoogleFonts.poppins(
                color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15)),
        const SizedBox(height: 8),
        if (!connected && state.sortedBleDevices.isEmpty)
          Text('No radios found yet — tap scan.',
              style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final device in state.sortedBleDevices)
              ActionChip(
                // The host app's root theme is a *light* Material 3 scheme
                // (`ColorScheme.fromSeed(seedColor: Colors.white)` in the
                // app's main.dart) — every mesh screen hardcodes its own dark
                // colors to work around that, but a disabled chip with no
                // explicit `disabledColor`/label color falls through to that
                // light theme's defaults: a near-white chip with near-white
                // label text, unreadable. Setting both explicitly here —
                // dimmed rather than lit up, since a disabled chip should
                // read as "not tappable right now", not draw the eye — is
                // what "connect, then this button turns white with white
                // text" was.
                backgroundColor: AppColors.tertiaryGreen,
                disabledColor: const Color(0xFF171C0D),
                label: Text(
                  device.label,
                  style: TextStyle(
                    color: connected ? Colors.white30 : Colors.white,
                    fontSize: 12,
                  ),
                ),
                onPressed: connected ? null : () => unawaited(_connect(device)),
              ),
            ActionChip(
              backgroundColor: AppColors.tertiaryGreen,
              disabledColor: const Color(0xFF171C0D),
              side: BorderSide(
                  color: connected
                      ? Colors.white12
                      : AppColors.secondaryGreen.withValues(alpha: 0.5)),
              avatar: Icon(Icons.search,
                  size: 16, color: connected ? Colors.white30 : Colors.white),
              label: Text('Scan',
                  style: TextStyle(
                    color: connected ? Colors.white30 : Colors.white,
                    fontSize: 12,
                  )),
              onPressed: connected ? null : () => widget.session.startBleScan(),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Text('Sensor telemetry',
            style: GoogleFonts.poppins(
                color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15)),
        const SizedBox(height: 8),
        if (state.sensorSamples.isEmpty)
          Text('No sensor data received yet.',
              style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12))
        else
          for (final entry in state.sensorSamples.entries)
            if (entry.value.isNotEmpty)
              _SensorTile(
                name: state.nodes[entry.key]?.resolvedDisplayName ?? 'Node ${entry.key}',
                sample: entry.value.last,
              ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MeshDriverStorePage()),
                ),
                icon: const Icon(Icons.sensors, color: Colors.white),
                label: Text('Sensor drivers', style: GoogleFonts.poppins(color: Colors.white)),
                style: OutlinedButton.styleFrom(
                  backgroundColor: AppColors.tertiaryGreen,
                  side: BorderSide(color: AppColors.secondaryGreen.withValues(alpha: 0.5)),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => MeshFirmwareUpdatePage(session: widget.session)),
                ),
                icon: const Icon(Icons.system_update_alt, color: Colors.white),
                label: Text('Firmware update', style: GoogleFonts.poppins(color: Colors.white)),
                style: OutlinedButton.styleFrom(
                  backgroundColor: AppColors.tertiaryGreen,
                  side: BorderSide(color: AppColors.secondaryGreen.withValues(alpha: 0.5)),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SensorTile extends StatelessWidget {
  const _SensorTile({required this.name, required this.sample});

  final String name;
  final EdgezSensorSample sample;

  @override
  Widget build(BuildContext context) {
    final data = sample.data;
    final parts = <String>[
      if (data.temperature != null) '${data.temperature!.toStringAsFixed(1)}°C',
      if (data.humidity != null) '${data.humidity!.toStringAsFixed(0)}% RH',
      if (data.pressure != null) '${data.pressure!.toStringAsFixed(0)}hPa',
      if (data.vibrationAverage != null) 'vib ${data.vibrationAverage!.toStringAsFixed(2)}',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          const Icon(Icons.thermostat, size: 16, color: Colors.white38),
          const SizedBox(width: 8),
          Expanded(
            child: Text('$name — ${parts.isEmpty ? 'no readings' : parts.join(' · ')}',
                style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
