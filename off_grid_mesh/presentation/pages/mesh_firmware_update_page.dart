import 'dart:convert';
import 'dart:typed_data';

import 'package:defcomm/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;

/// Firmware update screen for the paired SignalX (EdgeZ) radio.
///
/// The SDK only validates a `{version, size, url}` manifest shape and
/// performs the actual BLE flash — resolving a *real* EdgeZ-hosted manifest
/// endpoint is left to the host app, and no such endpoint is wired up here
/// yet. Until one is available, picking a local `.bin` firmware file is the
/// practical path; the manifest-URL field is there for whenever that
/// endpoint is known, without needing another code change.
class MeshFirmwareUpdatePage extends StatefulWidget {
  const MeshFirmwareUpdatePage({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  State<MeshFirmwareUpdatePage> createState() => _MeshFirmwareUpdatePageState();
}

class _MeshFirmwareUpdatePageState extends State<MeshFirmwareUpdatePage> {
  final _manifestUrlController = TextEditingController();

  Uint8List? _firmwareBytes;
  String _firmwareSourceLabel = '';
  EdgezOtaRelease? _fetchedRelease;
  bool _checkingManifest = false;
  bool _downloading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    _manifestUrlController.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickLocalFile() async {
    setState(() => _error = null);
    try {
      final result = await FilePicker.platform.pickFiles(withData: true);
      final file = result?.files.single;
      if (file?.bytes == null) return;
      setState(() {
        _firmwareBytes = file!.bytes;
        _firmwareSourceLabel = file.name;
        _fetchedRelease = null;
      });
    } catch (e) {
      setState(() => _error = 'Could not read file: $e');
    }
  }

  Future<void> _checkManifest() async {
    final url = _manifestUrlController.text.trim();
    if (url.isEmpty) return;
    setState(() {
      _checkingManifest = true;
      _error = null;
      _fetchedRelease = null;
    });
    try {
      final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('Manifest fetch failed: HTTP ${res.statusCode}');
      }
      final release = EdgezOtaRelease.fromJson(
        jsonDecode(res.body) as Map<String, Object?>,
      );
      setState(() => _fetchedRelease = release);
    } catch (e) {
      setState(() => _error = 'Could not read manifest: $e');
    } finally {
      if (mounted) setState(() => _checkingManifest = false);
    }
  }

  Future<void> _downloadFromManifest() async {
    final release = _fetchedRelease;
    if (release == null) return;
    setState(() {
      _downloading = true;
      _error = null;
    });
    try {
      final res = await http
          .get(Uri.parse(release.url))
          .timeout(const Duration(minutes: 5));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('Download failed: HTTP ${res.statusCode}');
      }
      if (res.bodyBytes.length != release.size) {
        throw Exception(
          'Downloaded size (${res.bodyBytes.length}) does not match manifest (${release.size})',
        );
      }
      setState(() {
        _firmwareBytes = res.bodyBytes;
        _firmwareSourceLabel = 'v${release.version} (from manifest)';
      });
    } catch (e) {
      setState(() => _error = 'Download failed: $e');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _flash() async {
    final bytes = _firmwareBytes;
    if (bytes == null) return;
    setState(() => _error = null);
    final ready = await widget.session.isOtaReady;
    if (!ready) {
      setState(() => _error = 'Radio not ready for OTA — connect BLE and wait for it to be ready.');
      return;
    }
    try {
      await widget.session.performOta(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Firmware update complete.')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Firmware update failed: $e');
    }
  }

  Future<void> _cancel() => widget.session.abortOta();

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final inProgress = state.otaInProgress;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        title: Text(
          'Firmware Update',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _sectionLabel('Firmware source'),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: inProgress ? null : _pickLocalFile,
            icon: const Icon(Icons.folder_open, color: Colors.white),
            label: Text('Pick .bin file from device', style: GoogleFonts.poppins(color: Colors.white)),
            style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white24)),
          ),
          const SizedBox(height: 16),
          Text(
            'Or check a firmware manifest URL (JSON: version, size, url) — '
            'leave blank until you have EdgeZ\'s real manifest endpoint.',
            style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _manifestUrlController,
            enabled: !inProgress,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              hintText: 'https://…/firmware-manifest.json',
              hintStyle: const TextStyle(color: Colors.white38),
              filled: true,
              fillColor: const Color(0xFF14180A),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: inProgress || _checkingManifest ? null : _checkManifest,
            style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white24)),
            child: _checkingManifest
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : Text('Check manifest', style: GoogleFonts.poppins(color: Colors.white)),
          ),
          if (_fetchedRelease != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF14180A),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Manifest firmware v${_fetchedRelease!.version}',
                    style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${(_fetchedRelease!.size / 1024).toStringAsFixed(1)} KB',
                    style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  ElevatedButton(
                    onPressed: _downloading ? null : _downloadFromManifest,
                    // Disabled buttons ignore backgroundColor and fall back
                    // to a theme-derived color that, with this app's
                    // white-seeded ColorScheme, renders as a near-invisible
                    // white-on-white button — pin it explicitly.
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.secondaryGreen,
                      disabledBackgroundColor: AppColors.secondaryGreen,
                    ),
                    child: _downloading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Text('Download', style: GoogleFonts.poppins(color: Colors.white)),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          if (_firmwareBytes != null) ...[
            _sectionLabel('Ready to flash'),
            const SizedBox(height: 8),
            Text(
              '$_firmwareSourceLabel — ${(_firmwareBytes!.length / 1024).toStringAsFixed(1)} KB',
              style: GoogleFonts.poppins(color: Colors.white70),
            ),
            const SizedBox(height: 12),
          ],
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
          ] else if (_firmwareBytes != null)
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _flash,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.secondaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: Text(
                  'Flash firmware',
                  style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
                ),
              ),
            ),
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
