import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import 'mesh_callout.dart';
import 'mesh_marker_store.dart';

enum KillSwitchResult {
  /// Airplane mode was flipped on directly (privileged install only).
  enabled,

  /// Not privileged enough to flip it directly — system Airplane Mode
  /// settings screen was opened instead (device-owner installs only), needs
  /// one manual tap to confirm.
  settingsOpened,

  /// Not privileged, and not a device-owner install (the normal case) — the
  /// native side deliberately did NOT navigate away from the app for this.
  /// The caller shows in-app instructions and polls [isAirplaneModeOn]
  /// instead.
  notPrivileged,

  /// The platform call itself failed (channel/platform error).
  failed,
}

/// Wraps the native `come.deffcom.chatapp/system_settings` channel's
/// airplane-mode methods (see MainActivity.kt: isAirplaneModeOn /
/// activateKillSwitch).
class KillSwitchService {
  static const _channel = MethodChannel('come.deffcom.chatapp/system_settings');

  Future<bool> isAirplaneModeOn() async {
    try {
      return await _channel.invokeMethod<bool>('isAirplaneModeOn') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<KillSwitchResult> activate() async {
    try {
      final status = await _channel.invokeMethod<String>('activateKillSwitch');
      switch (status) {
        case 'enabled':
          return KillSwitchResult.enabled;
        case 'settings_opened':
          return KillSwitchResult.settingsOpened;
        case 'not_privileged':
          return KillSwitchResult.notPrivileged;
        default:
          return KillSwitchResult.failed;
      }
    } catch (_) {
      return KillSwitchResult.failed;
    }
  }
}

/// Shared kill-switch confirm dialog + activation flow, used from both the
/// Off-Grid Mesh screen's app bar and the ALL APPLICATIONS quick-launch tile
/// so the UX (and copy) stays identical everywhere it's triggered from.
///
/// Broadcasts an SOS alert to every mesh contact *before* attempting to
/// activate Airplane Mode — deliberately not awaited, since a device about
/// to go dark may not get a second chance to send, and waiting on a BLE
/// round trip per contact would work against "go dark fast".
///
/// Returns true if Airplane Mode ended up on (direct activation), false
/// otherwise (cancelled, settings opened for manual confirm, or failed).
Future<bool> confirmAndActivateKillSwitch(
  BuildContext context,
  KillSwitchService killSwitch,
  EdgezMeshSession session, {
  /// Supplied so the SOS carries the sender's last-known position. Optional so
  /// callers without a marker store still get the alert itself.
  MeshMarkerStore? markerStore,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => AlertDialog(
      backgroundColor: const Color(0xFF14180A),
      title: Text(
        'Activate kill switch?',
        style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
      ),
      content: Text(
        'This broadcasts an SOS to your mesh team, then puts the device '
        'into Airplane Mode immediately — cutting cellular and Wi-Fi. '
        'Bluetooth (including the SignalX mesh link) may also drop. Use '
        'this to go dark fast.',
        style: GoogleFonts.poppins(color: Colors.white70),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(
            'Activate',
            style: GoogleFonts.poppins(color: Colors.redAccent, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;

  unawaited(sendMeshSosAlert(session, markerStore: markerStore));

  final result = await killSwitch.activate();
  if (!context.mounted) return false;
  switch (result) {
    case KillSwitchResult.enabled:
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kill switch activated — Airplane Mode is on.')),
      );
      return true;
    case KillSwitchResult.settingsOpened:
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Opened Airplane Mode settings — tap the switch to confirm.'),
        ),
      );
      return false;
    case KillSwitchResult.notPrivileged:
      // Stays in-app: no Settings.ACTION_AIRPLANE_MODE_SETTINGS navigation.
      // The quick-settings shade the instructions point at is an overlay,
      // not a screen change, so polling isAirplaneModeOn() while this sheet
      // is open is enough to detect the manual toggle without ever leaving
      // Defcomm.
      return _showManualAirplaneModeSheet(context, killSwitch);
    case KillSwitchResult.failed:
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not activate the kill switch.')),
      );
      return false;
  }
}

Future<bool> _showManualAirplaneModeSheet(
  BuildContext context,
  KillSwitchService killSwitch,
) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    backgroundColor: const Color(0xFF14180A),
    builder: (sheetContext) => _ManualAirplaneModeSheet(killSwitch: killSwitch),
  );
  return result ?? false;
}

class _ManualAirplaneModeSheet extends StatefulWidget {
  const _ManualAirplaneModeSheet({required this.killSwitch});
  final KillSwitchService killSwitch;

  @override
  State<_ManualAirplaneModeSheet> createState() => _ManualAirplaneModeSheetState();
}

class _ManualAirplaneModeSheetState extends State<_ManualAirplaneModeSheet> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (await widget.killSwitch.isAirplaneModeOn() && mounted) {
        Navigator.of(context).pop(true);
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.airplanemode_active, color: Colors.redAccent, size: 26),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Turn on Airplane Mode',
                    style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 16),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'This install isn\'t privileged to flip Airplane Mode automatically. '
              'Swipe down from the top of the screen and tap the Airplane Mode '
              'icon in Quick Settings — this stays open and confirms it for you '
              'automatically.',
              style: GoogleFonts.poppins(color: Colors.white70, fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white38),
                ),
                const SizedBox(width: 10),
                Text('Waiting for confirmation…',
                    style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
