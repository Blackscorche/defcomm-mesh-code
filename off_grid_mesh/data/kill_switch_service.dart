import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import 'mesh_callout.dart';

enum KillSwitchResult {
  /// Airplane mode was flipped on directly (privileged install only).
  enabled,

  /// Not privileged enough to flip it directly — system Airplane Mode
  /// settings screen was opened instead, needs one manual tap to confirm.
  settingsOpened,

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
  EdgezMeshSession session,
) async {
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

  unawaited(sendMeshSosAlert(session));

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
    case KillSwitchResult.failed:
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not activate the kill switch.')),
      );
      return false;
  }
}
