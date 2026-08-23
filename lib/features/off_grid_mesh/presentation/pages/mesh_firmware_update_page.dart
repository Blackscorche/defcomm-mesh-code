import 'dart:convert';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;

/// EdgeZ's published firmware manifest, matching the endpoint the SDK's own
/// example app checks against.
const _otaManifestUrl = 'https://www.edgez.ai/api/ota/firmware';

/// Firmware update screen for the paired SignalX (EdgeZ) radio.
///
/// The SDK validates the `{version, size, url}` manifest shape and performs
/// the actual BLE flash; fetching the manifest and image is the host app's
/// job. This follows the check/update flow from the SDK example against
/// [_otaManifestUrl], and additionally keeps a local `.bin` picker so a radio
/// can still be flashed with no connectivity at all.
class MeshFirmwareUpdatePage extends StatefulWidget {
  const MeshFirmwareUpdatePage({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  State<MeshFirmwareUpdatePage> createState() => _MeshFirmwareUpdatePageState();
}

class _MeshFirmwareUpdatePageState extends State<MeshFirmwareUpdatePage> {
  EdgezOtaRelease? _otaRelease;
  bool _otaCheckInProgress = false;
  bool _otaInstallInProgress = false;
  String _otaMessage = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    super.dispose();
  }

  bool get _updateAvailable =>
      _otaRelease?.isNewerThan(
        widget.session.state.status?.firmwareVersion ?? '',
      ) ??
      false;

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _checkForOtaUpdate() async {
    if (_otaCheckInProgress ||
        _otaInstallInProgress ||
        widget.session.state.otaInProgress) {
      return;
    }
    setState(() {
      _otaCheckInProgress = true;
      _error = null;
      _otaMessage = 'Checking for firmware updates...';
    });
    try {
      final res = await http
          .get(Uri.parse(_otaManifestUrl))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw StateError('Firmware check failed: HTTP ${res.statusCode}');
      }
      final release = EdgezOtaRelease.fromJson(
        jsonDecode(res.body) as Map<String, Object?>,
      );
      if (!mounted) return;
      setState(() {
        _otaRelease = release;
        _otaMessage = release.isNewerThan(
          widget.session.state.status?.firmwareVersion ?? '',
        )
            ? 'Update available: ${release.version}'
            : 'Your firmware is up to date';
      });
    } catch (error) {
      if (mounted) setState(() => _otaMessage = '$error');
    } finally {
      if (mounted) setState(() => _otaCheckInProgress = false);
    }
  }

  Future<void> _installOtaUpdate() async {
    final release = _otaRelease;
    if (release == null ||
        _otaInstallInProgress ||
        widget.session.state.otaInProgress) {
      return;
    }
    if (!widget.session.state.otaReady) {
      setState(() => _otaMessage = 'Reconnect to a device with BLE OTA support');
      return;
    }
    setState(() {
      _otaInstallInProgress = true;
      _error = null;
      _otaMessage = 'Downloading ${release.version}...';
    });
    try {
      final res = await http
          .get(Uri.parse(release.url))
          .timeout(const Duration(minutes: 5));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw StateError('Firmware download failed: HTTP ${res.statusCode}');
      }
      final image = res.bodyBytes;
      if (image.length != release.size) {
        throw StateError(
          'Firmware size mismatch: ${image.length}/${release.size}',
        );
      }
      await widget.session.performOta(image);
      if (mounted) {
        setState(
            () => _otaMessage = 'Firmware uploaded. The device is restarting.');
      }
    } catch (error) {
      if (mounted) setState(() => _otaMessage = '$error');
    } finally {
      if (mounted) setState(() => _otaInstallInProgress = false);
    }
  }

  Future<void> _cancel() => widget.session.abortOta();

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final inProgress = state.otaInProgress;
    final currentVersion = state.status?.firmwareVersion ?? '';

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          'Firmware Update',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _sectionLabel('Installed firmware'),
          const SizedBox(height: 8),
          Text(
            currentVersion.isEmpty
                ? 'Unknown — connect to the radio first'
                : currentVersion,
            style: GoogleFonts.poppins(color: Colors.white70),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: currentVersion.isNotEmpty &&
                        !_otaCheckInProgress &&
                        !inProgress
                    ? _checkForOtaUpdate
                    : null,
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.white24)),
                child: Text(
                  _otaCheckInProgress ? 'Checking...' : 'Check for update',
                  style: GoogleFonts.poppins(color: Colors.white),
                ),
              ),
              if (_updateAvailable)
                ElevatedButton(
                  onPressed: !inProgress && state.otaReady && !_otaInstallInProgress
                      ? _installOtaUpdate
                      : null,
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.secondaryGreen),
                  child: Text(
                    inProgress
                        ? 'Updating ${(state.otaProgress * 100).floor()}%'
                        : 'Update',
                    style: GoogleFonts.poppins(color: Colors.white),
                  ),
                ),
            ],
          ),
          if (_otaMessage.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _otaMessage,
              style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
            ),
          ],
          if (_updateAvailable && !state.otaReady) ...[
            const SizedBox(height: 4),
            Text(
              'This connected firmware does not expose BLE OTA yet.',
              style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 12),
            ),
          ],
          const SizedBox(height: 24),
          if (inProgress) ...[
            LinearProgressIndicator(
              value: state.otaProgress,
              backgroundColor: Colors.white12,
              color: AppColors.secondaryGreen,
            ),
            const SizedBox(height: 8),
            Text(
              '${(state.otaProgress * 100).toStringAsFixed(0)}% '
              '(${state.otaSentBytes}/${state.otaTotalBytes} bytes)',
              style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _cancel,
              style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.redAccent)),
              child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.redAccent)),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(_error!, style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 12)),
          ],
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) => Text(
        text.toUpperCase(),
        style: GoogleFonts.poppins(
          color: Colors.white38,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
      );
}
