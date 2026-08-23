import 'dart:convert';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Manages sensor drivers installed on the paired SignalX (EdgeZ) radio.
///
/// The SDK deliberately only validates and stores a driver bundle —
/// "Resolving marketplace links and downloading remote assets belongs to
/// the host application" per its own docs — and we don't have EdgeZ's real
/// marketplace API contract yet, so `edgez://drivers/install` links can't
/// be resolved here. What *is* fully functional: importing a driver bundle
/// from a manifest.json + driver.lua pair you already have on the device.
class MeshDriverStorePage extends StatefulWidget {
  const MeshDriverStorePage({super.key});

  @override
  State<MeshDriverStorePage> createState() => _MeshDriverStorePageState();
}

class _MeshDriverStorePageState extends State<MeshDriverStorePage> {
  final _store = EdgezDriverStore();
  List<EdgezDriverBundle> _drivers = const [];
  bool _loading = true;
  bool _installing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final drivers = await _store.load();
      if (mounted) setState(() => _drivers = drivers);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load installed drivers: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _importDriver() async {
    setState(() => _error = null);
    try {
      final manifestResult = await FilePicker.platform.pickFiles(
        withData: true,
        type: FileType.custom,
        allowedExtensions: const ['json'],
        dialogTitle: 'Pick driver manifest.json',
      );
      final manifestFile = manifestResult?.files.single;
      if (manifestFile?.bytes == null) return;

      final scriptResult = await FilePicker.platform.pickFiles(
        withData: true,
        type: FileType.custom,
        allowedExtensions: const ['lua'],
        dialogTitle: 'Pick driver.lua',
      );
      final scriptFile = scriptResult?.files.single;
      if (scriptFile?.bytes == null) return;

      final manifest = jsonDecode(utf8.decode(manifestFile!.bytes!)) as Map<String, Object?>;
      if (manifest['format'] != 'edgez-driver/v1') {
        throw const FormatException('Not a recognized driver manifest (expected format edgez-driver/v1)');
      }
      final connector = switch (manifest['interface']) {
        'uart_i2c' => EdgezSensorConnector.uartI2c,
        'rs485' => EdgezSensorConnector.rs485,
        _ => null,
      };
      if (connector == null) {
        throw const FormatException('Manifest interface must be "uart_i2c" or "rs485"');
      }
      final scriptId = (manifest['scriptId'] as num?)?.toInt() ?? 0;
      final version = (manifest['version'] as num?)?.toInt() ?? 0;
      final driverId = manifest['driverId'] as String? ?? '';
      final name = manifest['name'] as String? ?? '';
      final script = utf8.decode(scriptFile!.bytes!);

      setState(() => _installing = true);
      final bundle = EdgezDriverBundle(
        driverId: driverId,
        key: (manifest['key'] as String?)?.trim().isNotEmpty == true
            ? manifest['key'] as String
            : '$scriptId-$version',
        scriptId: scriptId,
        version: version,
        name: name,
        connector: connector,
        script: script,
        description: manifest['description'] as String? ?? '',
        globalBufferSize: (manifest['globalBufferSize'] as num?)?.toInt() ?? 4096,
        mimeType: manifest['bufferMimeType'] as String? ?? 'application/x-lua',
      );
      await _store.save(bundle);
      await _refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Installed "${bundle.name}".')),
      );
    } catch (e) {
      setState(() => _error = 'Import failed: $e');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          'Sensor Drivers',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _installing ? null : _importDriver,
        backgroundColor: AppColors.secondaryGreen,
        icon: _installing
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.add),
        label: Text('Import driver', style: GoogleFonts.poppins(color: Colors.white)),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            color: AppColors.tertiaryGreen.withValues(alpha: 0.2),
            child: Text(
              'No EdgeZ marketplace connection is configured yet, so drivers '
              'can\'t be installed from a link. Import one from a manifest.json '
              '+ driver.lua pair instead.',
              style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12),
            ),
          ),
          if (_error != null)
            Container(
              width: double.infinity,
              color: Colors.redAccent.withValues(alpha: 0.18),
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
              child: Text(
                _error!,
                style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: AppColors.secondaryGreen))
                : _drivers.isEmpty
                    ? Center(
                        child: Text(
                          'No sensor drivers installed yet.',
                          style: GoogleFonts.poppins(color: Colors.white38),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                        itemCount: _drivers.length,
                        separatorBuilder: (_, __) => const Divider(color: Colors.white12, height: 1),
                        itemBuilder: (context, index) {
                          final driver = _drivers[index];
                          return ListTile(
                            leading: const Icon(Icons.sensors, color: AppColors.secondaryGreen),
                            title: Text(
                              driver.name,
                              style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '${driver.connector == EdgezSensorConnector.rs485 ? 'RS-485' : 'UART/I2C'} '
                              '· v${driver.version}'
                              '${driver.description.isNotEmpty ? '\n${driver.description}' : ''}',
                              style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
                            ),
                            isThreeLine: driver.description.isNotEmpty,
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
