import 'dart:async';

import 'package:defcomm/core/theme/app_colors.dart';
import 'package:defcomm/features/off_grid_mesh/data/kill_switch_service.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_callout.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_marker_store.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_zone.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_conversation_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_device_settings_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_driver_store_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_firmware_update_page.dart';
import 'package:defcomm/features/home/presentation/pages/tactical_home_screen.dart';
import 'package:defcomm/features/messaging/presentation/pages/messaging_screen.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/widgets/mesh_voice_call_bar.dart';
import 'package:defcomm/features/profile/presentation/pages/profile.dart';
import 'package:defcomm/features/recent_calls/presentation/pages/recent_calls_screen.dart';
import 'package:defcomm/features/settings/presentation/pages/settings.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:google_fonts/google_fonts.dart';

/// ATAK-style command dashboard shown for the Off-Grid Mesh feature on
/// tablet-sized screens: a real map (OpenStreetMap / Esri satellite tiles —
/// no API key needed, same keyless approach as the EdgeZ Android reference
/// app's Organic Maps integration) with team/mission markers, a team roster
/// + missions sidebar, map tools/layers, and a bottom action bar — all
/// backed by the same [EdgezMeshSession] / [MeshMarkerStore] the phone
/// layout uses, just laid out for the extra screen real estate.
class MeshTacticalDashboard extends StatefulWidget {
  const MeshTacticalDashboard({
    super.key,
    required this.session,
    required this.markerStore,
    required this.zoneStore,
    required this.killSwitch,
    required this.airplaneModeOn,
    required this.onKillSwitchActivated,
    required this.onOpenMeshSettings,
  });

  final EdgezMeshSession session;
  final MeshMarkerStore markerStore;
  final MeshZoneStore zoneStore;
  final KillSwitchService killSwitch;
  final bool airplaneModeOn;
  final VoidCallback onKillSwitchActivated;
  final VoidCallback onOpenMeshSettings;

  @override
  State<MeshTacticalDashboard> createState() => _MeshTacticalDashboardState();
}

enum _DashTab { map, team, missions, assets, settings }

class _MeshTacticalDashboardState extends State<MeshTacticalDashboard> {
  _DashTab _tab = _DashTab.map;
  final MapController _mapController = MapController();
  bool _satelliteBaseMap = true;
  bool _showTeamMarkers = true;
  bool _showMissionMarkers = true;
  bool _measuring = false;
  bool _placingMarker = false;
  final List<LatLng> _measurePoints = [];
  bool _zoneDrawing = false;
  final List<LatLng> _zonePoints = [];
  bool _showZones = true;
  final Set<int> _selectedNodeNums = {};
  bool _leftSidebarCollapsed = false;
  bool _rightSidebarCollapsed = false;

  Position? _selfPosition;
  String? _locationError;
  StreamSubscription<Position>? _positionSub;
  bool _recordingPtt = false;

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
      if (mounted) setState(() => _selfPosition = initial);
      unawaited(widget.session.refreshSharedLocation());
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        ),
      ).listen((pos) {
        if (mounted) setState(() => _selfPosition = pos);
        unawaited(widget.session.refreshSharedLocation());
      });
    } catch (e) {
      if (mounted) setState(() => _locationError = 'Could not get location: $e');
    }
  }

  LatLng? get _center {
    if (_selfPosition != null) {
      return LatLng(_selfPosition!.latitude, _selfPosition!.longitude);
    }
    final withLocation = widget.session.state.sortedNodes.where((n) => n.hasLocation);
    if (withLocation.isNotEmpty) {
      final n = withLocation.first;
      return LatLng(n.latitude!, n.longitude!);
    }
    return null;
  }

  void _toggleNodeSelection(int nodeNum) {
    setState(() {
      if (!_selectedNodeNums.remove(nodeNum)) _selectedNodeNums.add(nodeNum);
    });
  }

  /// Quick shortcut — drops a marker at your own current position. Used by
  /// the Missions tab's FAB, where there's no map on screen to tap.
  Future<void> _dropMarkerAtSelf() async {
    final pos = _selfPosition;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Waiting for your GPS position…')),
      );
      return;
    }
    await _dropMarkerAt(LatLng(pos.latitude, pos.longitude));
  }

  /// Drops a marker at an arbitrary map point — used by the "Mark" tool's
  /// tap-to-place flow (see [_handleMapTap]), so a meeting point can be set
  /// anywhere on the map, not just at your own position.
  Future<void> _dropMarkerAt(LatLng point) async {
    final controller = TextEditingController(text: 'Meeting point');
    final label = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Drop marker here?',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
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
            child: Text('Drop & broadcast',
                style: GoogleFonts.poppins(
                    color: AppColors.secondaryGreen, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    if (label == null || !mounted) return;
    final contactCount =
        widget.session.state.sortedNodes.where((n) => n.opensConversation).length;
    await widget.markerStore.dropAndBroadcast(
      label: label,
      latitude: point.latitude,
      longitude: point.longitude,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Dropped "$label" — sent to $contactCount contact(s).')),
    );
  }

  /// [EdgezMeshSession.startVoiceCall] throws (mic permission denied, peer
  /// unavailable, call already in progress) — the button that triggers it
  /// was firing that Future unawaited with nothing to catch the error, so
  /// in a release build a failed call attempt looked like the button just
  /// silently did nothing. Surfacing it here instead.
  Future<void> _startVoiceCall(int nodeNum) async {
    try {
      await widget.session.startVoiceCall(nodeNum);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start call: $e')),
      );
    }
  }

  Future<void> _messageSelected() async {
    if (_selectedNodeNums.isEmpty) return;
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Message ${_selectedNodeNums.length} contact(s)',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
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
            child: Text('Send',
                style: GoogleFonts.poppins(
                    color: AppColors.secondaryGreen, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    final targets = List<int>.from(_selectedNodeNums);
    for (final nodeNum in targets) {
      unawaited(widget.session.sendTextMessage(toNode: nodeNum, text: text));
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Sent to ${targets.length} contact(s).')),
    );
  }

  Future<void> _pttPressStart() async {
    if (_selectedNodeNums.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select team members on the map first.')),
      );
      return;
    }
    final started = await widget.session.startVoiceMessage();
    if (mounted) setState(() => _recordingPtt = started);
  }

  Future<void> _pttPressEnd() async {
    if (!_recordingPtt) return;
    setState(() => _recordingPtt = false);
    final recording = await widget.session.sdk.stopVoiceRecording();
    if (recording == null || recording.bytes.isEmpty || !mounted) return;
    final targets = List<int>.from(_selectedNodeNums);
    for (final nodeNum in targets) {
      unawaited(widget.session.sendVoiceMessage(
        toNode: nodeNum,
        bytes: recording.bytes,
        durationMs: recording.durationMs,
        codec: recording.codec,
      ));
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Voice message sent to ${targets.length} contact(s).')),
    );
  }

  void _handleMapTap(LatLng point) {
    if (_placingMarker) {
      setState(() => _placingMarker = false);
      unawaited(_dropMarkerAt(point));
      return;
    }
    if (_zoneDrawing) {
      setState(() => _zonePoints.add(point));
      return;
    }
    if (!_measuring) return;
    setState(() {
      if (_measurePoints.length >= 2) _measurePoints.clear();
      _measurePoints.add(point);
    });
  }

  double? get _measureMeters {
    if (_measurePoints.length != 2) return null;
    return Geolocator.distanceBetween(
      _measurePoints[0].latitude,
      _measurePoints[0].longitude,
      _measurePoints[1].latitude,
      _measurePoints[1].longitude,
    );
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

  static const _zoneColorChoices = <(String, int)>[
    ('Danger', 0xFFE53935),
    ('Rally point', 0xFF43A047),
    ('Search sector', 0xFFFFB300),
    ('Restricted', 0xFF8E24AA),
  ];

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
                  enabledBorder: const UnderlineInputBorder(
                      borderSide: BorderSide(color: Colors.white24)),
                  focusedBorder: const UnderlineInputBorder(
                      borderSide: BorderSide(color: AppColors.secondaryGreen)),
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
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.secondaryGreen),
              onPressed: () {
                final label = controller.text.trim();
                Navigator.pop(
                  dialogContext,
                  (label.isEmpty ? _zoneColorChoices.firstWhere((c) => c.$2 == selectedColor).$1 : label, selectedColor),
                );
              },
              child: const Text('Highlight zone'),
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

  List<Marker> _buildMarkers() {
    final state = widget.session.state;
    final markers = <Marker>[];
    if (_selfPosition != null) {
      markers.add(Marker(
        point: LatLng(_selfPosition!.latitude, _selfPosition!.longitude),
        width: 34,
        height: 34,
        child: _pin(Colors.purpleAccent, icon: Icons.navigation),
      ));
    }
    if (_showTeamMarkers) {
      for (final node in state.sortedNodes.where((n) => n.hasLocation)) {
        final selected = _selectedNodeNums.contains(node.nodeNum);
        markers.add(Marker(
          point: LatLng(node.latitude!, node.longitude!),
          width: 34,
          height: 34,
          child: GestureDetector(
            onTap: () => _toggleNodeSelection(node.nodeNum),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  decoration: selected
                      ? const BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.fromBorderSide(BorderSide(color: Colors.white, width: 2)),
                        )
                      : null,
                  child: _pin(_colorFor(node.marker)),
                ),
              ],
            ),
          ),
        ));
      }
    }
    if (_showMissionMarkers) {
      for (final marker in widget.markerStore.markers) {
        markers.add(Marker(
          point: LatLng(marker.latitude, marker.longitude),
          width: 30,
          height: 30,
          child: _pin(marker.mine ? Colors.orangeAccent : Colors.cyanAccent, icon: Icons.push_pin),
        ));
      }
    }
    return markers;
  }

  @override
  Widget build(BuildContext context) {
    final voiceCall = widget.session.state.voiceCall;
    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(),
            if (!voiceCall.isIdle)
              MeshVoiceCallBar(
                peerName: widget.session.state.nodes[voiceCall.peerNodeNum]
                        ?.resolvedDisplayName ??
                    'Unknown contact',
                phase: voiceCall.phase,
                onAccept: () async {
                  try {
                    await widget.session.acceptVoiceCall();
                  } catch (e) {
                    if (!mounted) return;
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text('Could not accept call: $e')));
                  }
                },
                onEnd: () => unawaited(widget.session.endVoiceCall()),
              ),
            Expanded(
              child: switch (_tab) {
                _DashTab.map => _buildMapTab(),
                _DashTab.team => _buildTeamTab(),
                _DashTab.missions => _buildMissionsTab(),
                _DashTab.assets => _buildAssetsTab(),
                _DashTab.settings => _buildSettingsTab(),
              },
            ),
            _buildBottomBar(),
          ],
        ),
      ),
    );
  }

  // ── Top bar ────────────────────────────────────────────────────────────
  Widget _buildTopBar() {
    final state = widget.session.state;
    final connected = state.connection == EdgezConnectionType.ble;
    return Container(
      color: const Color(0xFF10160A),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Image.asset('images/defcomm_logo_1.png', height: 22, width: 22),
          const SizedBox(width: 10),
          Text('DEFCOMM MESH',
              style: GoogleFonts.poppins(
                  color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15)),
          const SizedBox(width: 24),
          // Scrolls instead of overflowing on narrower widths — the trailing
          // apps/help/connection-status icons must always stay visible, so
          // the tab buttons give way first.
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final entry in const [
                    (_DashTab.map, Icons.map, 'MAP'),
                    (_DashTab.team, Icons.people, 'TEAM'),
                    (_DashTab.missions, Icons.push_pin, 'MISSIONS'),
                    (_DashTab.assets, Icons.sensors, 'ASSETS'),
                    (_DashTab.settings, Icons.settings, 'SETTINGS'),
                  ])
                    _TopTabButton(
                      icon: entry.$2,
                      label: entry.$3,
                      selected: _tab == entry.$1,
                      onTap: () => setState(() => _tab = entry.$1),
                    ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.apps, color: Colors.white60, size: 20),
            tooltip: 'Secure comms & apps (Messaging, Calls, Walkie-Talkie, Dialer…)',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => TacticalHomeScreen(
                  // Standalone push (not embedded in HomeNavr's tab stack),
                  // so "switch tab" instead means "push the actual screen".
                  onNavigateToTab: (index) => _openHomeNavTab(context, index),
                  onOpenCallsDialer: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const RecentCallsScreen()),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.help_outline, color: Colors.white60, size: 20),
            tooltip: 'How this screen works',
            onPressed: _showHelp,
          ),
          Icon(connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
              color: connected ? AppColors.secondaryGreen : Colors.white38, size: 18),
          const SizedBox(width: 6),
          Text(connected ? 'BLE CONNECTED' : 'DISCONNECTED',
              style: GoogleFonts.poppins(
                  color: connected ? AppColors.secondaryGreen : Colors.white38,
                  fontSize: 11,
                  fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  // ── Map tab ────────────────────────────────────────────────────────────
  bool get _sidebarsCollapsed => _leftSidebarCollapsed && _rightSidebarCollapsed;

  void _toggleSidebars() {
    setState(() {
      final collapse = !_sidebarsCollapsed;
      _leftSidebarCollapsed = collapse;
      _rightSidebarCollapsed = collapse;
    });
  }

  Widget _buildMapTab() {
    return Stack(
      children: [
        Row(
          children: [
            ClipRect(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                width: _leftSidebarCollapsed ? 0 : 300,
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 300,
                  maxWidth: 300,
                  child: _buildLeftSidebar(),
                ),
              ),
            ),
            Expanded(child: _buildMapArea()),
            ClipRect(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                width: _rightSidebarCollapsed ? 0 : 250,
                child: OverflowBox(
                  alignment: Alignment.centerRight,
                  minWidth: 250,
                  maxWidth: 250,
                  child: _buildRightSidebar(),
                ),
              ),
            ),
          ],
        ),
        // Only needed once collapsed — while expanded, the sidebars'
        // own content (Mark/Measure, team roster, etc.) covers this
        // corner, so a restore button there would just sit on top of it.
        if (_sidebarsCollapsed)
          Positioned(
            top: 10,
            right: 10,
            child: Material(
              color: const Color(0xFF10160A),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _toggleSidebars,
                child: const Padding(
                  padding: EdgeInsets.all(10),
                  child: Icon(Icons.dock_outlined, color: AppColors.secondaryGreen, size: 20),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildMapArea() {
    final center = _center;
    return Stack(
      children: [
        if (center == null)
          Container(
            color: const Color(0xFF0B0F05),
            child: Center(
              child: Text(
                _locationError ??
                    'No position yet — waiting for GPS, or for a contact\nwith a shared location to appear.',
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
              // Neither MapOptions nor TileLayer had a max zoom before —
              // pinching past what the tile providers actually serve
              // (both ArcGIS World_Imagery and OSM top out around 19) left
              // the camera zoomed into empty/blank tiles with nothing to
              // show. Bounding it keeps the camera within what can
              // actually render.
              minZoom: 3,
              maxZoom: 19,
              onTap: (_, point) => _handleMapTap(point),
              // Long-press the map itself to go full-screen — collapses
              // both sidebars at once. The restore button (top-right,
              // only shown while collapsed) is the only way back.
              onLongPress: (_, __) {
                if (!_sidebarsCollapsed) {
                  setState(() {
                    _leftSidebarCollapsed = true;
                    _rightSidebarCollapsed = true;
                    // These tools' hints/controls live in the sidebar that's
                    // about to disappear, and their on-map hint chips share
                    // the same top-right corner as the restore button below
                    // — going full-screen cleanly means leaving tool mode.
                    _measuring = false;
                    _measurePoints.clear();
                    _placingMarker = false;
                    _zoneDrawing = false;
                    _zonePoints.clear();
                  });
                }
              },
            ),
            children: [
              TileLayer(
                urlTemplate: _satelliteBaseMap
                    ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                    : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.example.defcomm',
              ),
              if (_showZones)
                PolygonLayer(polygons: [
                  for (final zone in widget.zoneStore.zones)
                    Polygon(
                      points: [for (final p in zone.points) LatLng(p.$1, p.$2)],
                      color: Color(zone.colorValue).withValues(alpha: 0.25),
                      borderColor: Color(zone.colorValue),
                      borderStrokeWidth: 2,
                      label: zone.label,
                      labelStyle: GoogleFonts.poppins(
                          color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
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
              if (_zoneDrawing)
                MarkerLayer(markers: [
                  for (final p in _zonePoints)
                    Marker(
                      point: p,
                      width: 10,
                      height: 10,
                      child: Container(
                        decoration: const BoxDecoration(
                            color: Colors.cyanAccent, shape: BoxShape.circle),
                      ),
                    ),
                ]),
              if (_measurePoints.length == 2)
                PolylineLayer(polylines: [
                  Polyline(points: _measurePoints, color: Colors.amberAccent, strokeWidth: 3),
                ]),
              MarkerLayer(markers: _buildMarkers()),
              const RichAttributionWidget(attributions: [
                TextSourceAttribution('OpenStreetMap / Esri'),
              ]),
            ],
          ),
        Positioned(
          top: 10,
          left: 10,
          child: _InfoChip(
            label:
                '${widget.session.state.sortedNodes.where((n) => n.hasLocation).length} contacts on map',
          ),
        ),
        if (_measuring)
          Positioned(
            top: 10,
            right: 10,
            child: _InfoChip(
              label: _measureMeters == null
                  ? 'Tap two points to measure'
                  : '${_measureMeters!.toStringAsFixed(0)} m',
              color: Colors.amberAccent,
            ),
          ),
        if (_placingMarker)
          const Positioned(
            top: 10,
            right: 10,
            child: _InfoChip(
              label: 'Tap the map to drop a marker',
              color: Colors.orangeAccent,
            ),
          ),
        if (_selectedNodeNums.isNotEmpty)
          Positioned(
            bottom: 14,
            left: 14,
            right: 14,
            child: Row(
              children: [
                _InfoChip(label: '${_selectedNodeNums.length} selected'),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: _messageSelected,
                  icon: const Icon(Icons.send, size: 16),
                  label: const Text('Message'),
                  style: ElevatedButton.styleFrom(backgroundColor: AppColors.secondaryGreen),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => setState(() => _selectedNodeNums.clear()),
                  child: Text('Clear', style: GoogleFonts.poppins(color: Colors.white70)),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildLeftSidebar() {
    final state = widget.session.state;
    final contacts = state.sortedNodes.where((n) => n.opensConversation).toList();
    final markers = widget.markerStore.markers;
    return Container(
      color: const Color(0xFF0D1207),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SidebarHeader('TEAM MEMBERS (${contacts.length})'),
          Expanded(
            flex: 3,
            child: contacts.isEmpty
                ? Center(
                    child: Text('No contacts yet',
                        style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12)))
                : ListView.builder(
                    itemCount: contacts.length,
                    itemBuilder: (_, i) {
                      final node = contacts[i];
                      final selected = _selectedNodeNums.contains(node.nodeNum);
                      return ListTile(
                        dense: true,
                        leading: CircleAvatar(
                          radius: 14,
                          backgroundColor: const Color(0xFF243808),
                          child: Text(
                            node.resolvedDisplayName.isNotEmpty
                                ? node.resolvedDisplayName[0].toUpperCase()
                                : '?',
                            style: const TextStyle(color: Colors.white, fontSize: 12),
                          ),
                        ),
                        title: Text(node.resolvedDisplayName,
                            style: GoogleFonts.poppins(color: Colors.white, fontSize: 13)),
                        subtitle: Text(
                          node.hasLocation ? node.deviceType : '${node.deviceType} · no fix',
                          style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11),
                        ),
                        trailing: node.hasLocation
                            ? Checkbox(
                                value: selected,
                                activeColor: AppColors.secondaryGreen,
                                onChanged: (_) => _toggleNodeSelection(node.nodeNum),
                              )
                            : null,
                        onTap: () {
                          if (node.hasLocation) {
                            _mapController.move(
                              LatLng(node.latitude!, node.longitude!),
                              _mapController.camera.zoom,
                            );
                          } else {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => MeshConversationPage(nodeNum: node.nodeNum),
                              ),
                            );
                          }
                        },
                      );
                    },
                  ),
          ),
          const Divider(color: Colors.white12, height: 1),
          _SidebarHeader('MISSIONS (${markers.length})'),
          Expanded(
            flex: 2,
            child: markers.isEmpty
                ? Center(
                    child: Text('No markers dropped',
                        style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12)))
                : ListView.builder(
                    itemCount: markers.length,
                    itemBuilder: (_, i) {
                      final marker = markers[i];
                      return ListTile(
                        dense: true,
                        leading: Icon(Icons.push_pin,
                            size: 18,
                            color: marker.mine ? Colors.orangeAccent : Colors.cyanAccent),
                        title: Text(marker.label,
                            style: GoogleFonts.poppins(color: Colors.white, fontSize: 13)),
                        subtitle: Text(marker.mine ? 'You' : marker.fromDisplayName,
                            style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11)),
                        onTap: () => _mapController.move(
                          LatLng(marker.latitude, marker.longitude),
                          _mapController.camera.zoom,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRightSidebar() {
    return Container(
      color: const Color(0xFF0D1207),
      child: ListView(
        children: [
          _SidebarHeader('MAP TOOLS'),
          _ToolButton(
            icon: Icons.push_pin,
            label: 'Mark',
            selected: _placingMarker,
            onTap: () => setState(() => _placingMarker = !_placingMarker),
          ),
          if (_placingMarker)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Text(
                'Tap the map where you want to drop the marker',
                style: GoogleFonts.poppins(color: Colors.white54, fontSize: 11),
              ),
            ),
          _ToolButton(
            icon: Icons.straighten,
            label: 'Measure',
            selected: _measuring,
            onTap: () => setState(() {
              _measuring = !_measuring;
              _measurePoints.clear();
            }),
          ),
          _ToolButton(
            icon: Icons.terrain,
            label: 'Highlight zone',
            selected: _zoneDrawing,
            onTap: () => setState(() {
              _zoneDrawing = !_zoneDrawing;
              _zonePoints.clear();
            }),
          ),
          if (_zoneDrawing)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _zonePoints.length < 3
                        ? 'Tap the map to add points (${_zonePoints.length}/3 min)'
                        : '${_zonePoints.length} points placed',
                    style: GoogleFonts.poppins(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: _zonePoints.isEmpty ? null : _undoLastZonePoint,
                        style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Colors.white24)),
                        child: const Text('Undo'),
                      ),
                      OutlinedButton(
                        onPressed: _cancelZoneDrawing,
                        style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Colors.white24)),
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        onPressed: _zonePoints.length < 3 ? null : _finishZoneDrawing,
                        // Same white-seeded-ColorScheme disabled-color issue
                        // as the BLE device chips above.
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.secondaryGreen,
                          disabledBackgroundColor: AppColors.secondaryGreen,
                        ),
                        child: const Text('Finish'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          const Divider(color: Colors.white12, height: 24),
          _SidebarHeader('LAYERS'),
          _LayerSwitch(
            label: 'Satellite base map',
            value: _satelliteBaseMap,
            onChanged: (v) => setState(() => _satelliteBaseMap = v),
          ),
          _LayerSwitch(
            label: 'Team markers',
            value: _showTeamMarkers,
            onChanged: (v) => setState(() => _showTeamMarkers = v),
          ),
          _LayerSwitch(
            label: 'Mission markers',
            value: _showMissionMarkers,
            onChanged: (v) => setState(() => _showMissionMarkers = v),
          ),
          _LayerSwitch(
            label: 'Highlighted zones',
            value: _showZones,
            onChanged: (v) => setState(() => _showZones = v),
          ),
        ],
      ),
    );
  }

  // ── Team tab ───────────────────────────────────────────────────────────
  Widget _buildTeamTab() {
    // Show every discovered node here, not just ones that open a
    // conversation — matches the phone's contacts tab. Filtering to
    // opensConversation before building the list meant a node whose
    // deviceType didn't cleanly match "user" (sensor/relay nodes, or an
    // unexpected string from real hardware) vanished entirely here while
    // still showing up on phone, which just disables tapping instead.
    final contacts = widget.session.state.sortedNodes;
    if (contacts.isEmpty) {
      return Center(
        child: Text('No mesh contacts discovered yet.',
            style: GoogleFonts.poppins(color: Colors.white54)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: contacts.length,
      separatorBuilder: (_, __) => const Divider(color: Colors.white12, height: 1),
      itemBuilder: (_, i) {
        final node = contacts[i];
        final canConverse = node.opensConversation;
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: const Color(0xFF243808),
            child: Text(
              node.resolvedDisplayName.isNotEmpty ? node.resolvedDisplayName[0].toUpperCase() : '?',
              style: const TextStyle(color: Colors.white),
            ),
          ),
          title: Text(node.resolvedDisplayName,
              style: GoogleFonts.poppins(color: Colors.white, fontSize: 15)),
          subtitle: Text('${node.deviceType} · ${node.route}${node.sleeping ? ' · sleeping' : ''}',
              style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: Icon(Icons.call,
                    color: canConverse ? AppColors.secondaryGreen : Colors.white24, size: 20),
                tooltip: 'Mesh call ${node.resolvedDisplayName}',
                onPressed: canConverse && widget.session.state.voiceCall.isIdle
                    ? () => _startVoiceCall(node.nodeNum)
                    : null,
              ),
              Icon(Icons.chevron_right, color: canConverse ? Colors.white38 : Colors.white12),
            ],
          ),
          onTap: !canConverse
              ? null
              : () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => MeshConversationPage(nodeNum: node.nodeNum)),
                  ),
        );
      },
    );
  }

  // ── Missions tab ───────────────────────────────────────────────────────
  Widget _buildMissionsTab() {
    final markers = widget.markerStore.markers;
    final zones = widget.zoneStore.zones;
    return Stack(
      children: [
        if (markers.isEmpty && zones.isEmpty)
          Center(
            child: Text('No mission markers or zones yet.',
                style: GoogleFonts.poppins(color: Colors.white54)),
          )
        else
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 80),
            children: [
              if (markers.isNotEmpty) ...[
                _SidebarHeader('MARKERS (${markers.length})'),
                for (final marker in markers) ...[
                  ListTile(
                    leading: Icon(Icons.push_pin,
                        color: marker.mine ? Colors.orangeAccent : Colors.cyanAccent),
                    title: Text(marker.label,
                        style: GoogleFonts.poppins(color: Colors.white, fontSize: 15)),
                    subtitle: Text(
                      '${marker.mine ? 'Dropped by you' : 'From ${marker.fromDisplayName}'} · '
                      '${marker.latitude.toStringAsFixed(4)}, ${marker.longitude.toStringAsFixed(4)}',
                      style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
                    ),
                    trailing: marker.mine
                        ? IconButton(
                            icon: const Icon(Icons.delete_outline, color: Colors.white38),
                            onPressed: () => widget.markerStore.removeMarker(marker.id),
                          )
                        : null,
                    onTap: () {
                      setState(() => _tab = _DashTab.map);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _mapController.move(
                          LatLng(marker.latitude, marker.longitude),
                          _mapController.camera.zoom,
                        );
                      });
                    },
                  ),
                  const Divider(color: Colors.white12, height: 1),
                ],
              ],
              if (zones.isNotEmpty) ...[
                _SidebarHeader('HIGHLIGHTED ZONES (${zones.length})'),
                for (final zone in zones) ...[
                  ListTile(
                    leading: Icon(Icons.terrain, color: Color(zone.colorValue)),
                    title: Text(zone.label,
                        style: GoogleFonts.poppins(color: Colors.white, fontSize: 15)),
                    subtitle: Text(
                      '${zone.mine ? 'Drawn by you' : 'From ${zone.fromDisplayName}'} · '
                      '${zone.points.length} points',
                      style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
                    ),
                    trailing: zone.mine
                        ? IconButton(
                            icon: const Icon(Icons.delete_outline, color: Colors.white38),
                            onPressed: () => widget.zoneStore.removeZone(zone.id),
                          )
                        : null,
                    onTap: () {
                      setState(() => _tab = _DashTab.map);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _mapController.move(_zoneCentroid(zone), _mapController.camera.zoom);
                      });
                    },
                  ),
                  const Divider(color: Colors.white12, height: 1),
                ],
              ],
            ],
          ),
        Positioned(
          bottom: 16,
          right: 16,
          child: FloatingActionButton.extended(
            onPressed: _dropMarkerAtSelf,
            backgroundColor: AppColors.secondaryGreen,
            icon: const Icon(Icons.add_location_alt),
            label: const Text('Drop marker'),
          ),
        ),
      ],
    );
  }

  LatLng _zoneCentroid(MeshZone zone) {
    var lat = 0.0, lng = 0.0;
    for (final p in zone.points) {
      lat += p.$1;
      lng += p.$2;
    }
    return LatLng(lat / zone.points.length, lng / zone.points.length);
  }

  // ── Assets tab ─────────────────────────────────────────────────────────
  Widget _buildAssetsTab() {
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
                backgroundColor: AppColors.tertiaryGreen,
                disabledColor: AppColors.tertiaryGreen,
                label: Text(device.label, style: const TextStyle(color: Colors.white, fontSize: 12)),
                // A null onPressed doesn't just stop taps — Material 3
                // renders a disabled chip with its own theme-derived
                // colors/opacity that ignore backgroundColor entirely. With
                // this app's white-seeded ColorScheme that came out as a
                // near-invisible white-on-white chip once already
                // connected. Keeping a real (no-op-when-connected)
                // callback keeps the chip fully opaque and legible.
                onPressed: connected ? () {} : () => widget.session.connectBle(device.id),
              ),
            ActionChip(
              backgroundColor: const Color(0xFF243808),
              disabledColor: const Color(0xFF243808),
              avatar: const Icon(Icons.search, size: 16, color: AppColors.secondaryGreen),
              label: const Text('Scan', style: TextStyle(color: Colors.white, fontSize: 12)),
              onPressed: connected ? () {} : () => widget.session.startBleScan(),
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
                style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white24)),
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
                style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white24)),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Settings tab ───────────────────────────────────────────────────────
  Widget _buildSettingsTab() {
    final state = widget.session.state;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _SettingsRow(
          icon: Icons.tune,
          title: 'Mesh settings',
          subtitle: 'Mesh ID, passphrase, hop count',
          onTap: widget.onOpenMeshSettings,
        ),
        _SettingsRow(
          icon: Icons.settings_input_antenna,
          title: 'Device settings',
          subtitle: 'Radio configuration',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => MeshDeviceSettingsPage(session: widget.session)),
          ),
        ),
        _SettingsRow(
          icon: Icons.sos,
          title: 'Kill switch',
          subtitle: widget.airplaneModeOn ? 'Airplane mode ON' : 'Airplane mode OFF',
          iconColor: widget.airplaneModeOn ? Colors.redAccent : Colors.white,
          onTap: () async {
            final activated = await confirmAndActivateKillSwitch(context, widget.killSwitch, widget.session);
            if (activated) widget.onKillSwitchActivated();
          },
        ),
        const Divider(color: Colors.white12, height: 32),
        Text('Mesh status',
            style: GoogleFonts.poppins(
                color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15)),
        const SizedBox(height: 8),
        Text(state.statusLine, style: GoogleFonts.poppins(color: Colors.white60, fontSize: 13)),
        if (state.status != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'mesh=${state.status!.meshId.isEmpty ? '-' : state.status!.meshId}  '
              'link=${state.status!.linkUp ? 'up' : 'down'}  '
              'route=${state.status!.routeReady ? 'ready' : 'pending'}',
              style: GoogleFonts.poppins(color: Colors.white38, fontSize: 12),
            ),
          ),
      ],
    );
  }

  // ── Bottom bar ─────────────────────────────────────────────────────────
  Widget _buildBottomBar() {
    final state = widget.session.state;
    return Container(
      color: const Color(0xFF10160A),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          _BottomAction(
            icon: Icons.apps,
            label: 'QUICK ACTIONS',
            onTap: _showQuickActions,
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onLongPressStart: (_) => _pttPressStart(),
            onLongPressEnd: (_) => _pttPressEnd(),
            child: _BottomAction(
              icon: Icons.mic,
              label: _recordingPtt ? 'RECORDING…' : 'HOLD TO TALK',
              color: _recordingPtt ? Colors.redAccent : AppColors.secondaryGreen,
              filled: true,
            ),
          ),
          const SizedBox(width: 10),
          _BottomAction(
            icon: Icons.chat_bubble_outline,
            label: 'CHAT',
            onTap: () => setState(() => _tab = _DashTab.team),
          ),
          const SizedBox(width: 10),
          _BottomAction(
            icon: Icons.warning_amber_rounded,
            label: 'SOS',
            color: Colors.redAccent,
            filled: true,
            onTap: () async {
              final activated = await confirmAndActivateKillSwitch(context, widget.killSwitch, widget.session);
              if (activated) widget.onKillSwitchActivated();
            },
          ),
          const Spacer(),
          _InfoChip(label: _selfPosition != null ? 'GPS LOCKED' : 'GPS SEARCHING'),
          const SizedBox(width: 8),
          _InfoChip(
            label: state.status?.linkUp == true ? 'MESH LINK UP' : 'MESH LINK DOWN',
            color: state.status?.linkUp == true ? AppColors.secondaryGreen : Colors.white38,
          ),
        ],
      ),
    );
  }

  void _showHelp() {
    Widget legendDot(Color color, String label) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(label,
                    style: GoogleFonts.poppins(color: Colors.white70, fontSize: 13)),
              ),
            ],
          ),
        );
    Widget section(String title, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: GoogleFonts.poppins(
                      color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 4),
              Text(body, style: GoogleFonts.poppins(color: Colors.white60, fontSize: 12, height: 1.4)),
            ],
          ),
        );

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF14180A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        maxChildSize: 0.9,
        minChildSize: 0.4,
        expand: false,
        builder: (_, scrollController) => ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 30),
          children: [
            Text('How the map works',
                style: GoogleFonts.poppins(
                    color: Colors.white, fontWeight: FontWeight.w700, fontSize: 17)),
            const SizedBox(height: 16),
            section(
              'Getting to the rest of the app',
              'This mesh dashboard is your tablet home screen, but nothing else is a tap '
                  'away: use the bottom nav bar for Messaging, Calls, Profile, and Settings, '
                  'or the apps icon (top-right, next to the ? you tapped) for Walkie-Talkie, '
                  'Dialer, SMS, and everything else the phone app has.',
            ),
            Text('MAP MARKERS',
                style: GoogleFonts.poppins(
                    color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.6)),
            const SizedBox(height: 8),
            legendDot(Colors.purple, 'You — your current GPS position'),
            legendDot(Colors.blue, 'Team member (default marker color)'),
            legendDot(Colors.green, 'Team member marked green'),
            legendDot(Colors.red, 'Team member marked red / alert'),
            legendDot(Colors.orange, 'Waypoint you dropped'),
            legendDot(Colors.cyan, 'Waypoint a contact sent you'),
            const SizedBox(height: 16),
            section(
              'Selecting team members',
              'Tap a team marker on the map (or its checkbox in the TEAM list) to select it. '
                  'Selected contacts are who "Message" and PTT (hold to talk) send to.',
            ),
            section(
              'Mark',
              'Drops a waypoint at your current GPS position and broadcasts it to every '
                  'connected contact. Shows up under MISSIONS for everyone.',
            ),
            section(
              'Measure',
              'Tap it on, then tap two points on the map to see the straight-line distance '
                  'between them in meters. Tap a third point to start a new measurement.',
            ),
            section(
              'Layers',
              'Toggle satellite vs. plain base map, and show/hide team or mission markers '
                  'without losing the underlying data.',
            ),
            section(
              'PTT (hold to talk)',
              'Hold to record a voice message, release to send it to every selected contact. '
                  'Requires at least one contact selected on the map first.',
            ),
            section(
              'SOS',
              'Your emergency kill switch — flips the device to Airplane Mode after you confirm.',
            ),
            section(
              'Map tiles blank?',
              'The map uses free OpenStreetMap / Esri satellite tiles — no API key needed, but it '
                  'does need an internet connection to download tiles. No signal means no imagery, '
                  'though your own position, team, and mission markers still work offline.',
            ),
          ],
        ),
      ),
    );
  }

  void _showQuickActions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF14180A),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.campaign, color: Colors.orangeAccent),
              title: Text('Send callout to team', style: GoogleFonts.poppins(color: Colors.white)),
              subtitle: Text('Broadcasts one message to every mesh contact',
                  style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12)),
              onTap: () {
                Navigator.pop(context);
                _showCalloutDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.system_update_alt, color: Colors.white),
              title: Text('Firmware update', style: GoogleFonts.poppins(color: Colors.white)),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => MeshFirmwareUpdatePage(session: widget.session)),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.sensors, color: Colors.white),
              title: Text('Sensor drivers', style: GoogleFonts.poppins(color: Colors.white)),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MeshDriverStorePage()),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.tune, color: Colors.white),
              title: Text('Mesh settings', style: GoogleFonts.poppins(color: Colors.white)),
              onTap: () {
                Navigator.pop(context);
                widget.onOpenMeshSettings();
              },
            ),
          ],
        ),
      ),
    );
  }

  // Mirrors HomeNavr's tab indices (0=home, 1=messaging, 2=calls, 4=profile,
  // 5=settings) for the handful of indices TacticalHomeScreen's quick
  // actions actually navigate to, since this instance is pushed standalone
  // rather than embedded in HomeNavr's own tab stack.
  void _openHomeNavTab(BuildContext context, int index) {
    final Widget? page = switch (index) {
      1 => const MessagingScreen(),
      2 => const RecentCallsScreen(),
      4 => const Profile(),
      5 => const Settings(),
      _ => null,
    };
    if (page == null) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  Future<void> _showCalloutDialog() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Send callout to team',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'e.g. Fall back to rally point',
            hintStyle: GoogleFonts.poppins(color: Colors.white38, fontSize: 13),
            enabledBorder: const UnderlineInputBorder(
                borderSide: BorderSide(color: Colors.white24)),
            focusedBorder: const UnderlineInputBorder(
                borderSide: BorderSide(color: AppColors.secondaryGreen)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.secondaryGreen),
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    final count = await sendMeshCallout(widget.session, text);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count == 0
              ? 'No mesh contacts to reach yet'
              : 'Callout sent to $count team member${count == 1 ? '' : 's'}',
        ),
      ),
    );
  }
}

class _TopTabButton extends StatelessWidget {
  const _TopTabButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.secondaryGreen.withValues(alpha: 0.25) : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: selected ? Border.all(color: AppColors.secondaryGreen) : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: selected ? AppColors.secondaryGreen : Colors.white60),
            const SizedBox(width: 6),
            Text(label,
                style: GoogleFonts.poppins(
                  color: selected ? Colors.white : Colors.white60,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                )),
          ],
        ),
      ),
    );
  }
}

class _SidebarHeader extends StatelessWidget {
  const _SidebarHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      child: Text(text,
          style: GoogleFonts.poppins(
              color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.6)),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      leading: Icon(icon, size: 18, color: selected ? AppColors.secondaryGreen : Colors.white70),
      title: Text(label,
          style: GoogleFonts.poppins(
              color: selected ? AppColors.secondaryGreen : Colors.white, fontSize: 13)),
      onTap: onTap,
    );
  }
}

class _LayerSwitch extends StatelessWidget {
  const _LayerSwitch({required this.label, required this.value, required this.onChanged});

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      dense: true,
      value: value,
      onChanged: onChanged,
      activeThumbColor: AppColors.secondaryGreen,
      title: Text(label, style: GoogleFonts.poppins(color: Colors.white, fontSize: 13)),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label, this.color});
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF10160A).withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: (color ?? Colors.white24)),
      ),
      child: Text(label,
          style: GoogleFonts.poppins(
              color: color ?? Colors.white70, fontSize: 11, fontWeight: FontWeight.w600)),
    );
  }
}

class _BottomAction extends StatelessWidget {
  const _BottomAction({
    required this.icon,
    required this.label,
    this.onTap,
    this.color,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Colors.white;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: filled ? c.withValues(alpha: 0.18) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.withValues(alpha: 0.6)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: c),
            const SizedBox(width: 6),
            Text(label,
                style: GoogleFonts.poppins(color: c, fontSize: 11, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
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

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: iconColor ?? Colors.white),
      title: Text(title, style: GoogleFonts.poppins(color: Colors.white, fontSize: 15)),
      subtitle: Text(subtitle, style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12)),
      trailing: const Icon(Icons.chevron_right, color: Colors.white38),
      onTap: onTap,
    );
  }
}
