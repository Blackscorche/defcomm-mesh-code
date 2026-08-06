import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_local_cache.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:off_grid_mesh/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get_storage/get_storage.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:latlong2/latlong.dart';

/// Real-map tab for the Off-Grid Mesh feature: plots mesh contacts (who
/// share their position via the SDK's location beacon) and dropped markers
/// on free OpenStreetMap / Esri satellite tiles — no API key needed. Tiles
/// need connectivity to download; your own position and mesh markers still
/// work with zero connectivity, same as the rest of the mesh feature.
class MeshMapView extends StatefulWidget {
  const MeshMapView({
    super.key,
    required this.session,
    required this.markerStore,
    required this.zoneStore,
  });

  final EdgezMeshSession session;
  final MeshMarkerStore markerStore;
  final MeshZoneStore zoneStore;

  @override
  State<MeshMapView> createState() => _MeshMapViewState();
}

class _MeshMapViewState extends State<MeshMapView> {
  final MapController _mapController = MapController();
  Position? _selfPosition;
  String? _locationError;
  StreamSubscription<Position>? _positionSub;
  Timer? _beaconPushTimer;
  final Set<int> _selectedNodeNums = {};
  bool _satelliteBaseMap = true;
  bool _zoneDrawing = false;
  final List<LatLng> _zonePoints = [];

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    widget.markerStore.addListener(_onChanged);
    widget.zoneStore.addListener(_onChanged);
    unawaited(_initLocation());
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    widget.markerStore.removeListener(_onChanged);
    widget.zoneStore.removeListener(_onChanged);
    _positionSub?.cancel();
    _beaconPushTimer?.cancel();
    _mapController.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _initLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          setState(() => _locationError = 'Turn on Location services to see your position.');
        }
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) setState(() => _locationError = 'Location permission denied.');
        return;
      }

      final initial = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      if (mounted) {
        setState(() {
          _selfPosition = initial;
          _locationError = null;
        });
      }
      unawaited(_pushLocationBeacon(initial));

      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        ),
      ).listen((pos) {
        if (mounted) setState(() => _selfPosition = pos);
      });

      // Re-push our own fix periodically so contacts see a roughly-fresh
      // position — the SDK's own beacon loop keeps resending the *last*
      // value it was given, it doesn't read a live location on its own.
      _beaconPushTimer = Timer.periodic(const Duration(seconds: 45), (_) {
        final pos = _selfPosition;
        if (pos != null) unawaited(_pushLocationBeacon(pos));
      });
    } catch (e) {
      if (mounted) setState(() => _locationError = 'Could not get location: $e');
    }
  }

  Future<void> _pushLocationBeacon(Position pos) async {
    if (widget.session.state.connection != EdgezConnectionType.ble) return;
    try {
      final cache = MeshLocalCache(serviceLocator<GetStorage>());
      final settings = cache.readSettings();
      if (settings == null) return;
      final identity = await serviceLocator<EdgezIdentityStore>().getOrCreate();
      await widget.session.initializeMesh(
        EdgezMeshConfig(
          countryCode: settings.countryCode,
          meshId: settings.meshId,
          passphrase: settings.passphrase,
          maxHop: settings.maxHop,
          identity: identity,
          beacon: EdgezBeaconConfig(
            shareLocation: true,
            latitude: pos.latitude,
            longitude: pos.longitude,
            locationTimestampMs: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    } catch (_) {
      // Best-effort — the local tactical grid still works without it.
    }
  }

  void _toggleSelect(int nodeNum) {
    setState(() {
      if (!_selectedNodeNums.remove(nodeNum)) _selectedNodeNums.add(nodeNum);
    });
  }

  Future<void> _dropMarkerAtSelf() async {
    final pos = _selfPosition;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Waiting for your GPS position…')),
      );
      return;
    }
    final label = await _promptForLabel();
    if (label == null || !mounted) return;
    final contactCount =
        widget.session.state.sortedNodes.where((n) => n.opensConversation).length;
    await widget.markerStore.dropAndBroadcast(
      label: label,
      latitude: pos.latitude,
      longitude: pos.longitude,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Dropped "$label" — sent to $contactCount contact(s).')),
    );
  }

  Future<String?> _promptForLabel() {
    final controller = TextEditingController(text: 'Meeting point');
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text(
          'Drop marker here?',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            labelText: 'Label',
            labelStyle: TextStyle(color: Colors.white54),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              controller.text.trim().isEmpty ? 'Meeting point' : controller.text.trim(),
            ),
            child: Text(
              'Drop & broadcast',
              style: GoogleFonts.poppins(color: AppColors.secondaryGreen, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _messageSelected() async {
    if (_selectedNodeNums.isEmpty) return;
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text(
          'Message ${_selectedNodeNums.length} contact(s)',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'Message…',
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(
              'Send',
              style: GoogleFonts.poppins(color: AppColors.secondaryGreen, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    final targets = List<int>.from(_selectedNodeNums);
    for (final nodeNum in targets) {
      unawaited(widget.session.sendTextMessage(toNode: nodeNum, text: text));
    }
    setState(() => _selectedNodeNums.clear());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Sent to ${targets.length} contact(s).')),
    );
  }

  void _handleMapTap(LatLng point) {
    if (!_zoneDrawing) return;
    setState(() => _zonePoints.add(point));
  }

  void _undoLastZonePoint() {
    if (_zonePoints.isEmpty) return;
    setState(() => _zonePoints.removeLast());
  }

  void _cancelZoneDrawing() {
    setState(() {
      _zoneDrawing = false;
      _zonePoints.clear();
    });
  }

  static const _zoneColorChoices = <(String, int)>[
    ('Danger', 0xFFE53935),
    ('Rally point', 0xFF43A047),
    ('Search sector', 0xFFFFB300),
    ('Restricted', 0xFF8E24AA),
  ];

  Future<void> _finishZoneDrawing() async {
    if (_zonePoints.length < 3) return;
    final points = List<LatLng>.of(_zonePoints);
    final result = await _showZoneNameDialog();
    if (result == null || !mounted) return;
    setState(() {
      _zoneDrawing = false;
      _zonePoints.clear();
    });
    await widget.zoneStore.drawAndBroadcast(
      label: result.$1,
      points: points.map((p) => (p.latitude, p.longitude)).toList(),
      colorValue: result.$2,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Zone highlighted and shared with the team.')),
    );
  }

  Future<(String, int)?> _showZoneNameDialog() {
    final controller = TextEditingController();
    int selectedColor = _zoneColorChoices.first.$2;
    return showDialog<(String, int)>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF14180A),
          title: Text('Name this zone',
              style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'e.g. North ridge — hostile contact',
                  hintStyle: GoogleFonts.poppins(color: Colors.white38, fontSize: 13),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final choice in _zoneColorChoices)
                    ChoiceChip(
                      label: Text(choice.$1),
                      selected: selectedColor == choice.$2,
                      selectedColor: Color(choice.$2).withValues(alpha: 0.4),
                      backgroundColor: const Color(0xFF10160A),
                      labelStyle: GoogleFonts.poppins(color: Colors.white, fontSize: 12),
                      side: BorderSide(color: Color(choice.$2)),
                      onSelected: (_) => setDialogState(() => selectedColor = choice.$2),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
            ),
            TextButton(
              onPressed: () {
                final label = controller.text.trim();
                Navigator.pop(
                  dialogContext,
                  (label.isEmpty ? _zoneColorChoices.firstWhere((c) => c.$2 == selectedColor).$1 : label, selectedColor),
                );
              },
              child: Text('Highlight zone',
                  style: GoogleFonts.poppins(
                      color: AppColors.secondaryGreen, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }

  Color _colorFor(String marker) {
    switch (marker) {
      case 'red':
        return Colors.redAccent;
      case 'green':
        return Colors.greenAccent;
      case 'orange':
        return Colors.orangeAccent;
      case 'yellow':
        return Colors.yellowAccent;
      default:
        return Colors.lightBlueAccent;
    }
  }

  Widget _pin(Color color, {double size = 30, IconData icon = Icons.location_on}) {
    return Icon(icon, color: color, size: size, shadows: const [
      Shadow(color: Colors.black87, blurRadius: 4),
    ]);
  }

  List<Marker> _buildMarkers(List<EdgezMeshNode> nodes, List<MeshMarker> markers) {
    final built = <Marker>[];
    if (_selfPosition != null) {
      built.add(Marker(
        point: LatLng(_selfPosition!.latitude, _selfPosition!.longitude),
        width: 34,
        height: 34,
        child: _pin(Colors.purpleAccent, icon: Icons.navigation),
      ));
    }
    for (final node in nodes) {
      final selected = _selectedNodeNums.contains(node.nodeNum);
      built.add(Marker(
        point: LatLng(node.latitude!, node.longitude!),
        width: 34,
        height: 34,
        child: GestureDetector(
          onTap: () => _toggleSelect(node.nodeNum),
          child: Container(
            decoration: selected
                ? const BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.fromBorderSide(BorderSide(color: Colors.white, width: 2)),
                  )
                : null,
            child: _pin(_colorFor(node.marker)),
          ),
        ),
      ));
    }
    for (final marker in markers) {
      built.add(Marker(
        point: LatLng(marker.latitude, marker.longitude),
        width: 30,
        height: 30,
        child: _pin(marker.mine ? Colors.orangeAccent : Colors.cyanAccent, icon: Icons.push_pin),
      ));
    }
    return built;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final connected = state.connection == EdgezConnectionType.ble;
    final nodes = state.sortedNodes.where((n) => n.hasLocation).toList();
    final markers = widget.markerStore.markers;
    final center = _selfPosition != null
        ? LatLng(_selfPosition!.latitude, _selfPosition!.longitude)
        : (nodes.isNotEmpty ? LatLng(nodes.first.latitude!, nodes.first.longitude!) : null);

    return Column(
      children: [
        if (_locationError != null)
          Container(
            width: double.infinity,
            color: Colors.orangeAccent.withValues(alpha: 0.18),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Text(
              _locationError!,
              style: GoogleFonts.poppins(color: Colors.orangeAccent, fontSize: 12),
            ),
          ),
        if (_zoneDrawing)
          Container(
            width: double.infinity,
            color: Colors.cyanAccent.withValues(alpha: 0.12),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _zonePoints.length < 3
                        ? 'Tap the map to outline a zone (${_zonePoints.length}/3 min)'
                        : '${_zonePoints.length} points placed',
                    style: GoogleFonts.poppins(color: Colors.cyanAccent, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: _zonePoints.isEmpty ? null : _undoLastZonePoint,
                  child: const Text('Undo'),
                ),
                TextButton(
                  onPressed: _cancelZoneDrawing,
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: _zonePoints.length < 3 ? null : _finishZoneDrawing,
                  child: Text('Finish',
                      style: TextStyle(
                          color: _zonePoints.length < 3 ? Colors.white38 : Colors.cyanAccent)),
                ),
              ],
            ),
          ),
        Expanded(
          child: Stack(
            children: [
              if (center == null)
                Container(
                  color: const Color(0xFF0B0F05),
                  child: Center(
                    child: Text(
                      'No position yet — waiting for GPS, or for a contact\n'
                      'with a shared location to appear.',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.poppins(color: Colors.white54),
                    ),
                  ),
                )
              else
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: center,
                    initialZoom: 16,
                    onTap: (_, point) => _handleMapTap(point),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: _satelliteBaseMap
                          ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                          : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.defcomm',
                    ),
                    PolygonLayer(polygons: [
                      for (final zone in widget.zoneStore.zones)
                        Polygon(
                          points: [for (final p in zone.points) LatLng(p.$1, p.$2)],
                          color: Color(zone.colorValue).withValues(alpha: 0.25),
                          borderColor: Color(zone.colorValue),
                          borderStrokeWidth: 2,
                          label: zone.label,
                          labelStyle: GoogleFonts.poppins(
                              color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                    ]),
                    if (_zoneDrawing && _zonePoints.length >= 2)
                      PolygonLayer(polygons: [
                        Polygon(
                          points: _zonePoints,
                          color: Colors.cyanAccent.withValues(alpha: 0.2),
                          borderColor: Colors.cyanAccent,
                          borderStrokeWidth: 2,
                        ),
                      ]),
                    MarkerLayer(markers: _buildMarkers(nodes, markers)),
                    const RichAttributionWidget(attributions: [
                      TextSourceAttribution('OpenStreetMap / Esri'),
                    ]),
                  ],
                ),
              Positioned(
                top: 10,
                left: 10,
                child: _StatusChip(
                  label: connected ? 'BLE CONNECTED' : 'DISCONNECTED',
                  color: connected ? AppColors.secondaryGreen : Colors.white38,
                ),
              ),
              Positioned(
                top: 10,
                right: 10,
                child: GestureDetector(
                  onTap: () => setState(() => _satelliteBaseMap = !_satelliteBaseMap),
                  child: _StatusChip(
                    label: _satelliteBaseMap ? 'SATELLITE' : 'STREET',
                    icon: Icons.layers,
                  ),
                ),
              ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                IconButton(
                  tooltip: _zoneDrawing ? 'Cancel zone' : 'Highlight a zone',
                  onPressed: () => setState(() {
                    _zoneDrawing = !_zoneDrawing;
                    _zonePoints.clear();
                  }),
                  icon: Icon(Icons.terrain,
                      color: _zoneDrawing ? Colors.cyanAccent : Colors.white),
                  style: IconButton.styleFrom(
                    side: BorderSide(color: _zoneDrawing ? Colors.cyanAccent : Colors.white24),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _dropMarkerAtSelf,
                    icon: const Icon(Icons.push_pin, size: 18, color: Colors.white),
                    label: Text('Drop marker', style: GoogleFonts.poppins(color: Colors.white)),
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white24)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _selectedNodeNums.isEmpty ? null : _messageSelected,
                    icon: const Icon(Icons.send, size: 18),
                    label: Text('Message (${_selectedNodeNums.length})'),
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.secondaryGreen),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, this.color, this.icon});
  final String label;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF10160A).withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color ?? Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color ?? Colors.white70),
            const SizedBox(width: 4),
          ],
          Text(label,
              style: GoogleFonts.poppins(
                  color: color ?? Colors.white70, fontSize: 11, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
