import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_offline_tiles.dart';

/// Downloads and manages offline map areas.
///
/// Map imagery cannot travel over the mesh, so it has to be on the device
/// before connectivity is lost. This is the only place that happens: pick the
/// area you are deploying into while you still have a network, and the map
/// keeps working once you are dark.
class MeshOfflineMapsPage extends StatefulWidget {
  const MeshOfflineMapsPage({
    super.key,
    required this.store,
    required this.style,
    required this.centerLat,
    required this.centerLon,
  });

  final MeshTileStore store;

  /// Base map currently shown on the map screen — downloads default to it,
  /// since satellite and street are separate tile sets.
  final MeshMapStyle style;

  /// Current map centre, used as the default download area.
  final double centerLat;
  final double centerLon;

  @override
  State<MeshOfflineMapsPage> createState() => _MeshOfflineMapsPageState();
}

class _MeshOfflineMapsPageState extends State<MeshOfflineMapsPage> {
  final _nameController = TextEditingController();

  late MeshMapStyle _style = widget.style;
  double _radiusKm = 5;
  int _minZoom = 12;
  int _maxZoom = 16;

  MeshTileDownloadProgress? _progress;
  bool _downloading = false;
  int _diskBytes = 0;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    _nameController.text = 'Area ${widget.store.regions.length + 1}';
    unawaited(_refreshDiskUsage());
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _nameController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshDiskUsage() async {
    final bytes = await widget.store.diskBytes();
    if (mounted) setState(() => _diskBytes = bytes);
  }

  /// Converts the radius slider into a lat/lon box. Longitude degrees shrink
  /// with latitude, so the box is corrected by cos(lat) — without it a 5km
  /// radius near the poles would download a far wider strip than intended.
  (double, double, double, double) get _bounds {
    const kmPerLatDegree = 111.32;
    final latSpan = _radiusKm / kmPerLatDegree;
    // Floored so an extreme latitude cannot blow the longitude span up to a
    // world-spanning strip.
    final cosLat =
        math.max(math.cos(widget.centerLat * math.pi / 180.0).abs(), 0.02);
    final lonSpan = _radiusKm / (kmPerLatDegree * cosLat);
    return (
      widget.centerLat - latSpan,
      widget.centerLat + latSpan,
      widget.centerLon - lonSpan,
      widget.centerLon + lonSpan,
    );
  }

  int get _tileEstimate {
    final (minLat, maxLat, minLon, maxLon) = _bounds;
    return estimateTileCount(
      minLat: minLat,
      maxLat: maxLat,
      minLon: minLon,
      maxLon: maxLon,
      minZoom: _minZoom,
      maxZoom: _maxZoom,
    );
  }

  /// ~18KB per tile is a reasonable working average for both providers; this
  /// is a warning aid, not an accounting figure.
  String get _sizeEstimate => MeshTileStore.formatBytes(_tileEstimate * 18000);

  Future<void> _startDownload() async {
    final (minLat, maxLat, minLon, maxLon) = _bounds;
    setState(() {
      _downloading = true;
      _progress = null;
    });
    await widget.store.downloadRegion(
      name: _nameController.text.trim().isEmpty
          ? 'Area'
          : _nameController.text.trim(),
      style: _style,
      minLat: minLat,
      maxLat: maxLat,
      minLon: minLon,
      maxLon: maxLon,
      minZoom: _minZoom,
      maxZoom: _maxZoom,
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    if (!mounted) return;
    setState(() => _downloading = false);
    await _refreshDiskUsage();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Offline area saved.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final regions = widget.store.regions;
    final estimate = _tileEstimate;
    final tooBig = estimate > 20000;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text('Offline Maps',
            style: GoogleFonts.poppins(
                color: Colors.white, fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF14180A),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline, color: Colors.white38, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Map images cannot travel over the mesh. Download the area '
                    'you are deploying into while you still have a network.',
                    style: GoogleFonts.poppins(
                        color: Colors.white54, fontSize: 11.5, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _label('DOWNLOAD AREA'),
          const SizedBox(height: 10),
          TextField(
            controller: _nameController,
            style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
            decoration: _fieldDecoration('Area name'),
          ),
          const SizedBox(height: 16),
          Text('Base map', style: _rowLabelStyle),
          const SizedBox(height: 6),
          SegmentedButton<MeshMapStyle>(
            segments: MeshMapStyle.values
                .map((s) => ButtonSegment<MeshMapStyle>(
                      value: s,
                      label: Text(s.label,
                          style: GoogleFonts.poppins(fontSize: 12)),
                    ))
                .toList(),
            selected: {_style},
            onSelectionChanged: _downloading
                ? null
                : (v) => setState(() => _style = v.first),
            style: SegmentedButton.styleFrom(
              backgroundColor: const Color(0xFF14180A),
              foregroundColor: Colors.white54,
              selectedBackgroundColor: AppColors.secondaryGreen,
              selectedForegroundColor: Colors.white,
              side: const BorderSide(color: Colors.white24),
            ),
          ),
          const SizedBox(height: 16),
          Text('Radius: ${_radiusKm.toStringAsFixed(0)} km around your position',
              style: _rowLabelStyle),
          Slider(
            value: _radiusKm,
            min: 1,
            max: 25,
            divisions: 24,
            activeColor: AppColors.secondaryGreen,
            label: '${_radiusKm.toStringAsFixed(0)} km',
            onChanged:
                _downloading ? null : (v) => setState(() => _radiusKm = v),
          ),
          Text('Detail: zoom $_minZoom to $_maxZoom', style: _rowLabelStyle),
          RangeSlider(
            values: RangeValues(_minZoom.toDouble(), _maxZoom.toDouble()),
            min: 8,
            max: 18,
            divisions: 10,
            activeColor: AppColors.secondaryGreen,
            labels: RangeLabels('$_minZoom', '$_maxZoom'),
            onChanged: _downloading
                ? null
                : (v) => setState(() {
                      _minZoom = v.start.round();
                      _maxZoom = v.end.round();
                    }),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(tooBig ? Icons.warning_amber : Icons.sd_storage,
                  size: 14, color: tooBig ? Colors.orangeAccent : Colors.white38),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '$estimate tiles · about $_sizeEstimate'
                  '${tooBig ? ' — consider a smaller radius or zoom range' : ''}',
                  style: GoogleFonts.poppins(
                    color: tooBig ? Colors.orangeAccent : Colors.white54,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_downloading) ...[
            LinearProgressIndicator(
              value: _progress?.fraction ?? 0,
              backgroundColor: Colors.white12,
              color: AppColors.secondaryGreen,
            ),
            const SizedBox(height: 8),
            Text(
              _progress == null
                  ? 'Starting…'
                  : '${_progress!.completed}/${_progress!.total} tiles · '
                      '${MeshTileStore.formatBytes(_progress!.bytes)}',
              style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: widget.store.cancelDownload,
              style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Colors.redAccent)),
              child: Text('Cancel',
                  style: GoogleFonts.poppins(color: Colors.redAccent)),
            ),
          ] else
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _startDownload,
                icon: const Icon(Icons.download, color: Colors.white),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.secondaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                label: Text('Download this area',
                    style: GoogleFonts.poppins(
                        color: Colors.white, fontWeight: FontWeight.w600)),
              ),
            ),
          const SizedBox(height: 28),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _label('SAVED AREAS (${regions.length})'),
              Text(MeshTileStore.formatBytes(_diskBytes),
                  style:
                      GoogleFonts.poppins(color: Colors.white38, fontSize: 11)),
            ],
          ),
          const SizedBox(height: 8),
          if (regions.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('Nothing downloaded yet.',
                  style: GoogleFonts.poppins(
                      color: Colors.white38, fontSize: 12)),
            )
          else
            ...regions.map(
              (r) => ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  r.styleId == 'satellite' ? Icons.satellite_alt : Icons.map,
                  color: AppColors.secondaryGreen,
                ),
                title: Text(r.name,
                    style: GoogleFonts.poppins(
                        color: Colors.white, fontSize: 14)),
                subtitle: Text(
                  'z${r.minZoom}-${r.maxZoom} · ${r.tileCount} tiles · '
                  '${MeshTileStore.formatBytes(r.bytes)}',
                  style: GoogleFonts.poppins(
                      color: Colors.white38, fontSize: 11),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.white38),
                  onPressed: () async {
                    await widget.store.deleteRegion(r.id);
                    await _refreshDiskUsage();
                  },
                ),
              ),
            ),
          if (regions.isNotEmpty) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () async {
                await widget.store.clearAllTiles();
                await _refreshDiskUsage();
              },
              icon: const Icon(Icons.delete_sweep, color: Colors.redAccent, size: 18),
              label: Text('Delete all offline tiles',
                  style: GoogleFonts.poppins(
                      color: Colors.redAccent, fontSize: 12)),
            ),
          ],
        ],
      ),
    );
  }

  TextStyle get _rowLabelStyle =>
      GoogleFonts.poppins(color: Colors.white70, fontSize: 12);

  Widget _label(String text) => Text(
        text,
        style: GoogleFonts.poppins(
          color: Colors.white38,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
      );

  InputDecoration _fieldDecoration(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: GoogleFonts.poppins(color: Colors.white38, fontSize: 13),
        filled: true,
        fillColor: const Color(0xFF14180A),
        contentPadding: const EdgeInsets.all(12),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Colors.white24),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.secondaryGreen),
        ),
      );
}
