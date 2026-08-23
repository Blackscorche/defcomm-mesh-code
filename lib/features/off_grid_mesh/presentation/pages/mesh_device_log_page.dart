import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// On-device diagnostic log viewer. Log lines arrive push-based over the
/// mesh event channel once a level is set on a connected radio — this page
/// doesn't poll, it just reads `session.state.debugLogs` reactively.
class MeshDeviceLogPage extends StatefulWidget {
  const MeshDeviceLogPage({
    super.key,
    required this.session,
    required this.logStore,
  });

  final EdgezMeshSession session;
  final EdgezDeviceLogStore logStore;

  @override
  State<MeshDeviceLogPage> createState() => _MeshDeviceLogPageState();
}

class _MeshDeviceLogPageState extends State<MeshDeviceLogPage> {
  final _configStore = EdgezBleConfigurationStore();
  final _scrollController = ScrollController();

  EdgezDeviceLogLevel _level = EdgezDeviceLogLevel.warning;
  bool _pruning = false;
  int _lastLogCount = 0;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    unawaited(widget.session.restoreDeviceLogs());
    unawaited(_loadPersistedLevel());
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadPersistedLevel() async {
    final config = await _configStore.load();
    if (mounted) setState(() => _level = config.logLevel);
  }

  void _onChanged() {
    if (!mounted) return;
    final logs = widget.session.state.debugLogs;
    final grew = logs.length > _lastLogCount;
    _lastLogCount = logs.length;
    setState(() {});
    if (grew) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      });
    }
  }

  Future<void> _setLevel(EdgezDeviceLogLevel level) async {
    setState(() => _level = level);
    await widget.session.configureLogLevel(level);
    if (widget.session.state.connection != EdgezConnectionType.none) {
      try {
        await widget.session.setDeviceLogLevel(level);
      } catch (_) {
        // Transport dropped between the check and the call — configureLogLevel
        // already persisted the preference, it'll reapply once reconnected.
      }
    }
    await _configStore.setLogLevel(level);
  }

  Future<void> _export() async {
    try {
      final file = await widget.logStore.export();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported to ${file.path}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    }
  }

  Future<void> _prune() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Prune logs?',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
        content: Text(
          'This permanently clears the log files and the current log view.',
          style: GoogleFonts.poppins(color: Colors.white60, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('Prune', style: GoogleFonts.poppins(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _pruning = true);
    try {
      await widget.session.pruneDeviceLogs();
    } finally {
      if (mounted) setState(() => _pruning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final logs = widget.session.state.debugLogs;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text('Device Logs',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<EdgezDeviceLogLevel>(
                    initialValue: _level,
                    dropdownColor: const Color(0xFF14180A),
                    style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: const Color(0xFF14180A),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: Colors.white24)),
                      focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: AppColors.secondaryGreen)),
                    ),
                    items: EdgezDeviceLogLevel.values
                        .map((l) => DropdownMenuItem(value: l, child: Text(l.label)))
                        .toList(),
                    onChanged: (l) {
                      if (l != null) unawaited(_setLevel(l));
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _export,
                  icon: const Icon(Icons.download, color: Colors.white70),
                  tooltip: 'Download',
                ),
                IconButton(
                  onPressed: _pruning ? null : _prune,
                  icon: _pruning
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70),
                        )
                      : const Icon(Icons.delete_sweep, color: Colors.white70),
                  tooltip: 'Prune',
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: logs.isEmpty
                  ? Center(
                      child: Text('No device logs received on this connection yet.',
                          style: GoogleFonts.poppins(color: Colors.white38, fontSize: 13)),
                    )
                  : Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF14180A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: ListView.builder(
                        controller: _scrollController,
                        itemCount: logs.length,
                        itemBuilder: (context, i) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: SelectableText(
                            logs[i],
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
