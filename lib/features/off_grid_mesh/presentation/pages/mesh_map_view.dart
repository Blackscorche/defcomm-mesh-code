import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/kill_switch_service.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_walkie_talkie_bridge.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_device_log_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_assets_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_device_settings_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_driver_store_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_firmware_update_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_groups_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_speed_test_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_usb_pairing_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_map_interaction_layer.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_map_projection.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_marker_color.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_zone_sheet.dart';
import 'package:off_grid_mesh/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:walkie_talkie/screens/channels_screen.dart';
import 'package:walkie_talkie/services/offline_transport.dart';
import 'package:walkie_talkie/widgets/walkie_talkie_asset_scope.dart';

/// Live tactical map tab for the Off-Grid Mesh feature: plots mesh contacts
/// (who share their position via the SDK's location beacon) and dropped
/// markers on the SDK's bundled, fully offline Organic Maps widget — no
/// tiles to fetch, no API key, works with zero connectivity like the rest of
/// the mesh feature.
///
/// Zone drawing/highlighting lives on a separate screen
/// ([showMeshZoneSheet]) because this native map widget has no
/// shape-drawing or tap-callback API — see that file's doc comment.
class MeshMapView extends StatefulWidget {
  const MeshMapView({
    super.key,
    required this.session,
    required this.markerStore,
    required this.zoneStore,
    required this.groupStore,
    required this.killSwitch,
    required this.airplaneModeOn,
    required this.onKillSwitchActivated,
    required this.onOpenMeshSettings,
    required this.onOpenCallout,
    required this.onOpenContacts,
    required this.onOpenTopology,
  });

  final EdgezMeshSession session;
  final MeshMarkerStore markerStore;
  final MeshZoneStore zoneStore;
  final MeshGroupStore groupStore;
  final KillSwitchService killSwitch;
  final bool airplaneModeOn;
  final VoidCallback onKillSwitchActivated;
  final VoidCallback onOpenMeshSettings;
  final VoidCallback onOpenCallout;
  final VoidCallback onOpenContacts;
  final VoidCallback onOpenTopology;

  @override
  State<MeshMapView> createState() => _MeshMapViewState();
}

class _MeshMapViewState extends State<MeshMapView> {
  EdgezOrganicMapController? _mapController;
  EdgezLocation? _selfPosition;
  String? _locationError;
  Timer? _locationPollTimer;
  final Set<int> _selectedNodeNums = {};
  bool _is3d = false;
  bool _isNight = false;
  bool _toolsOpen = false;
  String? _downloadableRegion;
  EdgezMapDownloadUpdate? _downloadUpdate;
  Timer? _downloadStatusClearTimer;

  /// Live camera from the native map, needed to project taps and markers.
  /// Null until the map reports its first camera.
  EdgezMapCamera? _camera;

  /// Destination of the CoD-style range line, in geographic coordinates.
  ({double latitude, double longitude})? _measureTarget;

  /// True while the user is picking a spot after tapping "Mark". Taps only
  /// drop markers in this mode, so ordinary panning/inspection never fires a
  /// marker dialog by accident.
  bool _markMode = false;

  /// Zone outlining happens on this map rather than on a separate screen:
  /// Organic Maps is a singleton native framework, so a second
  /// [EdgezOrganicMap] mounted over this one aborts the process inside
  /// `initNativeFramework` (observed as a SIGABRT in `nativeLoadBookmarks`).
  bool _zoneDrawing = false;
  final List<(double, double)> _zonePoints = [];

  /// Re-reads the native camera. The map only reports it on finger-up (and a
  /// fling keeps moving after that), so the interaction layer asks for this
  /// while a gesture settles.
  Future<void> _syncCamera() async {
    final controller = _mapController;
    if (controller == null) return;
    try {
      final camera = await controller.getCamera();
      if (camera != null && mounted && camera != _camera) {
        setState(() => _camera = camera);
      }
    } catch (_) {
      // Platform view may be tearing down; the next sync will pick it up.
    }
  }

  /// Annotations drawn over the basemap: dropped markers plus teammates that
  /// share a position. Rendered Flutter-side (rather than as SDK map nodes) so
  /// they can carry live distance and clamp to the screen edge when off-view.
  List<MeshMapAnnotation> _buildAnnotations() {
    final annotations = <MeshMapAnnotation>[];
    for (final marker in widget.markerStore.markers) {
      annotations.add(MeshMapAnnotation(
        id: 'marker-${marker.id}',
        label: marker.label,
        latitude: marker.latitude,
        longitude: marker.longitude,
        color: marker.mine ? Colors.orangeAccent : Colors.cyanAccent,
        icon: Icons.push_pin,
        mine: marker.mine,
        onTap: marker.mine ? () => unawaited(_removeMarker(marker.id)) : null,
      ));
    }
    for (final node in widget.session.state.sortedNodes.where((n) => n.hasLocation)) {
      annotations.add(MeshMapAnnotation(
        id: 'node-${node.nodeNum}',
        label: node.resolvedDisplayName,
        latitude: node.latitude!,
        longitude: node.longitude!,
        color: meshMarkerColor(node.marker),
        icon: Icons.person_pin_circle,
      ));
    }
    return annotations;
  }

  Future<void> _removeMarker(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Remove this marker?',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
        content: Text(
          'This only removes it from your own device — teammates keep their copy.',
          style: GoogleFonts.poppins(color: Colors.white60, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('Remove', style: GoogleFonts.poppins(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirmed == true) widget.markerStore.removeMarker(id);
  }

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    widget.markerStore.addListener(_onChanged);
    meshMapFocus.addListener(_onMapFocusRequested);
    unawaited(_initLocation());
  }

  /// Opens the host app's real walkie-talkie UI (the same
  /// ChannelsScreen/VoiceRecordingScreen used for the online PTT feature),
  /// routed over the mesh radio via [MeshWalkieTalkieBridge] instead of the
  /// internet API — see that file's doc comment for why this reuses the
  /// real screens rather than the mesh-specific floating PTT widget.
  void _openWalkieTalkie() {
    WalkieTalkieOffline.transport = MeshWalkieTalkieBridge(widget.groupStore);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const WalkieTalkieAssetScope(child: ChannelsScreen()),
      ),
    );
  }

  /// Tap on the offline map → drop a labeled marker at that exact point.
  ///
  /// The native map has no tap callback of its own, so the gesture is caught
  /// by a transparent overlay and converted with [MeshMapProjection]. Gated
  /// on 2D because the projection assumes a north-up, untilted camera.
  /// Tapping the map offers to mark that spot.
  ///
  /// While "Mark" is armed from the tools panel the tap goes straight to
  /// naming (the user already declared intent); otherwise it first asks, so
  /// an exploratory tap never silently creates a broadcast marker.
  Future<void> _handleMapTap(Offset localPosition, Size size) async {
    if (_is3d) {
      if (_markMode || _zoneDrawing) _showMapInteractionUnavailable();
      return;
    }
    final camera = _camera;
    if (camera == null) return;
    final projected =
        MeshMapProjection(camera: camera, size: size).toLatLon(localPosition);

    // Outlining a zone: every tap is a vertex.
    if (_zoneDrawing) {
      setState(() => _zonePoints.add((projected.latitude, projected.longitude)));
      return;
    }

    final armed = _markMode;
    if (armed) setState(() => _markMode = false);
    final point = projected;

    if (!armed) {
      final confirmed = await _confirmSetMarkerHere(point.latitude, point.longitude);
      if (confirmed != true || !mounted) return;
    }
    await _dropMarkerAtPoint(point.latitude, point.longitude);
  }

  /// "Do you want to set a marker here?" — includes distance/bearing so the
  /// spot can be sanity-checked before it goes out to the team.
  Future<bool?> _confirmSetMarkerHere(double latitude, double longitude) {
    final self = _selfPosition;
    final detail = self == null
        ? null
        : '${meshFormatDistance(meshDistanceMeters(self.latitude, self.longitude, latitude, longitude))} '
            '${meshCompassPoint(meshBearingDegrees(self.latitude, self.longitude, latitude, longitude))} of you';
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Set a marker here?',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
        content: Text(
          detail == null
              ? 'This point will be shared with your team.'
              : '$detail.\nThis point will be shared with your team.',
          style: GoogleFonts.poppins(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('Yes, mark it',
                style: GoogleFonts.poppins(
                    color: AppColors.secondaryGreen, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  /// Arms the two-step mark flow: "Select a place to mark" → tap → name it.
  void _startMarkMode() {
    if (_is3d) {
      _showMapInteractionUnavailable();
      return;
    }
    setState(() => _markMode = true);
  }

  // ── Zone highlighting ──────────────────────────────────────────────────

  void _startZoneDrawing() {
    if (_is3d) {
      _showMapInteractionUnavailable();
      return;
    }
    setState(() {
      _markMode = false;
      _zoneDrawing = true;
      _zonePoints.clear();
    });
  }

  void _cancelZoneDrawing() => setState(() {
        _zoneDrawing = false;
        _zonePoints.clear();
      });

  void _undoZonePoint() {
    if (_zonePoints.isEmpty) return;
    setState(() => _zonePoints.removeLast());
  }

  void _openZonesSheet() => unawaited(
        showMeshZoneSheet(context: context, zoneStore: widget.zoneStore),
      );

  List<MeshMapPolygon> _buildPolygons() => [
        for (final zone in widget.zoneStore.zones)
          MeshMapPolygon(
            id: zone.id,
            label: zone.label,
            points: zone.points,
            color: Color(zone.colorValue),
          ),
      ];

  static const _zoneColorChoices = <(String, int)>[
    ('Danger', 0xFFE53935),
    ('Rally point', 0xFF43A047),
    ('Search sector', 0xFFFFB300),
    ('Restricted', 0xFF8E24AA),
  ];

  Future<void> _finishZoneDrawing() async {
    if (_zonePoints.length < 3) return;
    final points = List<(double, double)>.of(_zonePoints);
    final result = await _showZoneNameDialog();
    if (result == null || !mounted) return;
    setState(() {
      _zoneDrawing = false;
      _zonePoints.clear();
    });
    await widget.zoneStore.drawAndBroadcast(
      label: result.$1,
      points: points,
      colorValue: result.$2,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Zone highlighted and shared with the team.')),
    );
  }

  Future<(String, int)?> _showZoneNameDialog() {
    final controller = TextEditingController();
    var selectedColor = _zoneColorChoices.first.$2;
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
                  (
                    label.isEmpty
                        ? _zoneColorChoices.firstWhere((c) => c.$2 == selectedColor).$1
                        : label,
                    selectedColor,
                  ),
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

  /// Toolbar shown while outlining, so the flow is completable without
  /// leaving the map.
  Widget _buildZoneDrawingBar() {
    return Container(
      width: double.infinity,
      color: Colors.cyanAccent.withValues(alpha: 0.12),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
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
            onPressed: _zonePoints.isEmpty ? null : _undoZonePoint,
            child: const Text('Undo'),
          ),
          TextButton(onPressed: _cancelZoneDrawing, child: const Text('Cancel')),
          TextButton(
            onPressed: _zonePoints.length < 3 ? null : () => unawaited(_finishZoneDrawing()),
            child: Text('Finish',
                style: TextStyle(
                    color: _zonePoints.length < 3 ? Colors.white38 : Colors.cyanAccent)),
          ),
        ],
      ),
    );
  }

  /// Long-press on the offline map → range line from you to that point.
  void _handleMapLongPress(Offset localPosition, Size size) {
    if (_is3d) {
      _showMapInteractionUnavailable();
      return;
    }
    final camera = _camera;
    if (camera == null) return;
    if (_selfPosition == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Can't measure yet — waiting for your GPS position."),
        ),
      );
      return;
    }
    final point = MeshMapProjection(camera: camera, size: size).toLatLon(localPosition);
    setState(() => _measureTarget = point);
  }

  void _showMapInteractionUnavailable() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Switch back to 2D to mark or measure on the map.'),
      ),
    );
  }

  Future<void> _dropMarkerAtPoint(double latitude, double longitude) async {
    final label = await _promptForLabel();
    if (label == null || !mounted) return;
    final contactCount =
        widget.session.state.sortedNodes.where((n) => n.opensConversation).length;
    await widget.markerStore.dropAndBroadcast(
      label: label,
      latitude: latitude,
      longitude: longitude,
    );
    if (!mounted) return;
    final self = _selfPosition;
    final detail = self == null
        ? ''
        : ' · ${meshFormatDistance(meshDistanceMeters(self.latitude, self.longitude, latitude, longitude))} '
            '${meshCompassPoint(meshBearingDegrees(self.latitude, self.longitude, latitude, longitude))}';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Dropped "$label"$detail — sent to $contactCount contact(s).')),
    );
  }

  Future<void> _confirmKillSwitch() async {
    final activated = await confirmAndActivateKillSwitch(
      context,
      widget.killSwitch,
      widget.session,
      markerStore: widget.markerStore,
    );
    if (activated) widget.onKillSwitchActivated();
  }

  Future<void> _clearMarkers() async {
    if (widget.markerStore.markers.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        title: Text('Clear all markers?',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
        content: Text('This removes every dropped marker from this device only.',
            style: GoogleFonts.poppins(color: Colors.white60, fontSize: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('Clear', style: GoogleFonts.poppins(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirmed == true) widget.markerStore.clearAll();
  }

  /// Zooms by [delta] around the current camera position — the native map
  /// exposes no direct zoomIn/zoomOut, so this reads the live camera and
  /// re-issues it one level in/out.
  Future<void> _zoomBy(int delta) async {
    final controller = _mapController;
    if (controller == null) return;
    final camera = await controller.getCamera();
    final current = camera?.zoom ?? 16;
    await controller.setCamera(
      latitude: camera?.latitude ?? _selfPosition?.latitude ?? 0,
      longitude: camera?.longitude ?? _selfPosition?.longitude ?? 0,
      zoom: (current + delta).clamp(1, 20),
    );
  }

  Future<void> _recenterOnSelf() async {
    final pos = _selfPosition;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Waiting for your GPS position…')),
      );
      return;
    }
    await _mapController?.setCamera(latitude: pos.latitude, longitude: pos.longitude, zoom: 16);
  }

  void _openToolsSheet() => setState(() => _toolsOpen = !_toolsOpen);

  void _runTool(VoidCallback action) {
    setState(() => _toolsOpen = false);
    action();
  }

  /// Docked panel on the right edge of the map, matching a tactical-awareness
  /// map app's Tools drawer — not a modal bottom sheet, so the map stays
  /// visible and the panel reads the same in portrait or landscape.
  Widget _buildToolsPanel() {
    return Container(
      width: 260,
      decoration: BoxDecoration(
        color: const Color(0xFF10160A).withValues(alpha: 0.97),
        border: const Border(left: BorderSide(color: Colors.white24)),
      ),
      child: SafeArea(
        left: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text('TOOLS',
                        style: GoogleFonts.poppins(
                            color: Colors.white38, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
                  ),
                  IconButton(
                    onPressed: () => setState(() => _toolsOpen = false),
                    icon: const Icon(Icons.close, color: Colors.white54, size: 20),
                    constraints: const BoxConstraints(),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                child: GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 3,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 6,
                  childAspectRatio: 0.85,
                  children: [
                    _ToolTile(icon: Icons.push_pin, label: 'Mark',
                        onTap: () => _runTool(_startMarkMode)),
                    _ToolTile(icon: Icons.my_location, label: 'Mark my spot',
                        onTap: () => _runTool(() => unawaited(_dropMarkerAtSelf()))),
                    _ToolTile(icon: Icons.terrain, label: 'Highlight zone',
                        onTap: () => _runTool(_startZoneDrawing)),
                    _ToolTile(icon: Icons.layers, label: 'Manage zones',
                        onTap: () => _runTool(_openZonesSheet)),
                    _ToolTile(icon: Icons.send, label: 'Message contacts',
                        onTap: () => _runTool(() => unawaited(_openContactPicker()))),
                    _ToolTile(icon: Icons.groups, label: 'Groups',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshGroupsPage(session: widget.session, store: widget.groupStore),
                            )))),
                    _ToolTile(icon: Icons.hub, label: 'Topology',
                        onTap: () => _runTool(widget.onOpenTopology)),
                    _ToolTile(icon: Icons.campaign, label: 'Alert',
                        onTap: () => _runTool(widget.onOpenCallout)),
                    _ToolTile(icon: Icons.delete_sweep, label: 'Clear markers',
                        onTap: () => _runTool(() => unawaited(_clearMarkers()))),
                    _ToolTile(icon: Icons.settings, label: 'Mesh settings',
                        onTap: () => _runTool(widget.onOpenMeshSettings)),
                    _ToolTile(icon: Icons.sensors, label: 'Assets',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshAssetsPage(session: widget.session),
                            )))),
                    _ToolTile(icon: Icons.tune, label: 'Device settings',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshDeviceSettingsPage(session: widget.session),
                            )))),
                    _ToolTile(icon: Icons.system_update_alt, label: 'Firmware',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshFirmwareUpdatePage(session: widget.session),
                            )))),
                    _ToolTile(icon: Icons.sensors, label: 'Drivers',
                        onTap: () => _runTool(() => Navigator.push(
                            context, MaterialPageRoute(builder: (_) => const MeshDriverStorePage())))),
                    _ToolTile(icon: Icons.usb, label: 'USB pairing',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshUsbPairingPage(session: widget.session),
                            )))),
                    _ToolTile(icon: Icons.speed, label: 'Speed test',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshSpeedTestPage(session: widget.session),
                            )))),
                    _ToolTile(icon: Icons.article_outlined, label: 'Device logs',
                        onTap: () => _runTool(() => Navigator.push(context, MaterialPageRoute(
                              builder: (_) => MeshDeviceLogPage(
                                session: widget.session,
                                logStore: serviceLocator<EdgezDeviceLogStore>(),
                              ),
                            )))),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Centres on a position requested by the SOS / callout alert.
  void _onMapFocusRequested() {
    final target = meshMapFocus.value;
    if (target == null || !mounted) return;
    unawaited(_mapController?.setCamera(
      latitude: target.latitude,
      longitude: target.longitude,
      zoom: 17,
    ));
    meshMapFocus.value = null;
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    widget.markerStore.removeListener(_onChanged);
    meshMapFocus.removeListener(_onMapFocusRequested);
    _locationPollTimer?.cancel();
    _downloadStatusClearTimer?.cancel();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Uses the SDK's own [EdgezMeshSdk.getBestKnownLocation] — Android's raw
  /// `LocationManager.GPS_PROVIDER`, not Google Play Services — instead of
  /// the `geolocator` package. It self-handles the permission prompt natively
  /// (requests `ACCESS_FINE_LOCATION` if missing, resumes once answered) and
  /// always resolves, with a native-side timeout, rather than hanging
  /// indefinitely the way `Geolocator.getCurrentPosition()` could when no fix
  /// was ever available. Polled instead of streamed since the native call is
  /// single-shot (`requestSingleUpdate`, not continuous updates).
  Future<void> _initLocation() async {
    unawaited(_refreshSelfLocation());
    _locationPollTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_refreshSelfLocation()),
    );
  }

  Future<void> _refreshSelfLocation() async {
    try {
      final location = await widget.session.sdk.getBestKnownLocation();
      if (!mounted) return;
      setState(() {
        if (location != null) {
          _selfPosition = location;
          _locationError = null;
        } else if (_selfPosition == null) {
          _locationError = 'Waiting for a GPS fix — make sure Location is turned on.';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _locationError = 'Could not get location: $e');
    }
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

  /// The native map has no tap callback (confirmed against the SDK's Kotlin
  /// source — see the project plan), so contact selection for bulk
  /// messaging moved from "tap a pin" to this list-based picker.
  Future<void> _openContactPicker() async {
    final nodes = widget.session.state.sortedNodes.where((n) => n.hasLocation).toList();
    if (nodes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No contacts are sharing a location yet.')),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF10160A),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Select contacts to message',
                    style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
              ),
              ...nodes.map((node) {
                final selected = _selectedNodeNums.contains(node.nodeNum);
                return CheckboxListTile(
                  value: selected,
                  activeColor: AppColors.secondaryGreen,
                  title: Text(node.resolvedDisplayName,
                      style: GoogleFonts.poppins(color: Colors.white, fontSize: 14)),
                  onChanged: (checked) {
                    setState(() {
                      if (checked == true) {
                        _selectedNodeNums.add(node.nodeNum);
                      } else {
                        _selectedNodeNums.remove(node.nodeNum);
                      }
                    });
                    setSheetState(() {});
                  },
                );
              }),
              const SizedBox(height: 8),
            ],
          ),
        ),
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

  Future<void> _checkDownloadableRegion() async {
    final controller = _mapController;
    if (controller == null) return;
    final regionId = await controller.findDownloadableRegion();
    if (!mounted) return;
    setState(() {
      _downloadUpdate = null;
      _downloadableRegion = regionId;
    });
    if (regionId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This area is already downloaded, or zoom in further.')),
      );
    }
  }

  /// Auto-clears the finished/failed download status a few seconds after
  /// landing — there's no dismiss button on this banner (unlike the
  /// available-region prompt), so it needs to go away on its own.
  void _scheduleDownloadStatusClear() {
    _downloadStatusClearTimer?.cancel();
    _downloadStatusClearTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _downloadUpdate = null);
    });
  }

  Future<void> _downloadRegion(String regionId) async {
    setState(() {
      _downloadableRegion = null;
      _downloadUpdate = EdgezMapDownloadUpdate(
        regionId: regionId,
        status: 'Preparing map download: $regionId',
      );
    });
    try {
      await _mapController?.downloadRegion(regionId);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadUpdate = EdgezMapDownloadUpdate(
          regionId: regionId,
          status: 'Map download failed: $e',
          failed: true,
        );
      });
      _scheduleDownloadStatusClear();
    }
  }

  List<EdgezMapNode> _buildNodes(List<EdgezMeshNode> nodes, List<MeshMarker> markers) {
    final built = <EdgezMapNode>[];
    if (_selfPosition != null) {
      built.add(EdgezMapNode(
        id: 'self',
        label: 'You',
        latitude: _selfPosition!.latitude,
        longitude: _selfPosition!.longitude,
        marker: 'purple',
      ));
    }
    for (final node in nodes) {
      built.add(EdgezMapNode(
        id: node.nodeId,
        label: node.resolvedDisplayName,
        latitude: node.latitude!,
        longitude: node.longitude!,
        marker: node.marker,
      ));
    }
    for (final marker in markers) {
      built.add(EdgezMapNode(
        id: 'marker-${marker.id}',
        label: marker.label,
        latitude: marker.latitude,
        longitude: marker.longitude,
        marker: marker.mine ? 'orange' : 'cyan',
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
    final mapNodes = _buildNodes(nodes, markers);
    final center = _selfPosition != null
        ? (lat: _selfPosition!.latitude, lon: _selfPosition!.longitude)
        : (nodes.isNotEmpty ? (lat: nodes.first.latitude!, lon: nodes.first.longitude!) : null);

    // Every banner slot is ALWAYS present (collapsing to zero height when
    // inactive) so the map's index in this Column never changes.
    //
    // `EdgezOrganicMap` is an Android platform view over the Organic Maps
    // native framework, which is a process-wide singleton — re-entering its
    // init aborts the process with
    // `CHECK(!m_loadBookmarksCalled) LoadBookmarks should be called only once`.
    // With `if (...)` children, the first time a banner appeared (e.g. the
    // GPS notice while a fix is still resolving) every following child
    // shifted index, Flutter tore down the `Expanded` subtree holding the
    // platform view, and recreating it killed the app on launch.
    return Column(
      children: [
        if (widget.airplaneModeOn)
          Container(
            width: double.infinity,
            color: Colors.redAccent.withValues(alpha: 0.18),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Row(
              children: [
                const Icon(Icons.flight, color: Colors.redAccent, size: 16),
                const SizedBox(width: 8),
                Text(
                  'Airplane Mode is on — kill switch active.',
                  style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 12),
                ),
              ],
            ),
          )
        else
          const SizedBox.shrink(),
        if (_locationError != null)
          Container(
            width: double.infinity,
            color: Colors.orangeAccent.withValues(alpha: 0.18),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Text(
              _locationError!,
              style: GoogleFonts.poppins(color: Colors.orangeAccent, fontSize: 12),
            ),
          )
        else
          const SizedBox.shrink(),
        if (_zoneDrawing) _buildZoneDrawingBar() else const SizedBox.shrink(),
        Expanded(
          child: Stack(
            children: [
              // The map is ALWAYS rendered — never gated behind a GPS fix.
              // `centerLatitude`/`centerLongitude` are nullable by design:
              // per the SDK, "when no explicit center is supplied, the initial
              // camera uses the device location, or the first node if location
              // permission is unavailable". Gating on a Dart-side fix (as this
              // did before) showed a placeholder instead of the map whenever
              // GPS was slow or unavailable — which read as "the map is
              // broken". Matches the vendor example (`map_tab.dart`), which
              // passes `widget.camera?.latitude` straight through.
              EdgezOrganicMap(
                  nodes: mapNodes,
                  centerLatitude: center?.lat,
                  centerLongitude: center?.lon,
                  zoom: center == null ? 9 : 16,
                  enableMapDownloads: true,
                  useHybridComposition: true,
                  onMapCreated: (controller) => _mapController = controller,
                  onCameraChanged: (camera) {
                    if (mounted) setState(() => _camera = camera);
                  },
                  onMapRegionAvailable: (regionId) {
                    if (mounted) setState(() => _downloadableRegion = regionId);
                  },
                  onMapDownloadUpdate: (update) {
                    if (!mounted) return;
                    setState(() {
                      _downloadableRegion = null;
                      _downloadUpdate = update;
                    });
                    if (update.finished || update.failed) {
                      _scheduleDownloadStatusClear();
                    }
                  },
                ),
              // Interaction/annotation layer over the native map. Must sit
              // directly above it and below the floating chrome so the chips
              // and side rail stay tappable.
              Positioned.fill(
                child: MeshMapInteractionLayer(
                  camera: _camera,
                  selfPosition: _selfPosition,
                  annotations: _buildAnnotations(),
                  polygons: _buildPolygons(),
                  drawingPoints: _zoneDrawing ? _zonePoints : const [],
                  markMode: _markMode || _zoneDrawing,
                  onRequestCameraSync: () => unawaited(_syncCamera()),
                  measureTarget: _measureTarget,
                  onTap: (offset, size) => unawaited(_handleMapTap(offset, size)),
                  onLongPress: _handleMapLongPress,
                  onClearMeasure: () => setState(() => _measureTarget = null),
                ),
              ),
              // Hidden while the Tools panel is open — it docks from the top
              // of the screen too, so the status chips floating on top of it
              // just cluttered the header instead of reading as chrome.
              if (!_toolsOpen)
                Positioned(
                  top: 10,
                  left: 10,
                  child: _StatusChip(
                    label: connected ? 'BLE CONNECTED' : 'DISCONNECTED',
                    color: connected ? AppColors.secondaryGreen : Colors.white38,
                  ),
                ),
              if (!_toolsOpen)
                Positioned(
                  top: 10,
                  right: 10,
                  child: Row(
                  children: [
                    GestureDetector(
                      onTap: _openWalkieTalkie,
                      child: const _StatusChip(label: 'PTT', icon: Icons.mic),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () async {
                        final next = !_is3d;
                        await _mapController?.setPerspective3d(next);
                        if (mounted) setState(() => _is3d = next);
                      },
                      child: _StatusChip(
                        label: _is3d ? '3D' : '2D',
                        color: _is3d ? AppColors.secondaryGreen : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () async {
                        final next = !_isNight;
                        await _mapController?.setMapTheme(
                          next ? EdgezMapTheme.night : EdgezMapTheme.day,
                        );
                        if (mounted) setState(() => _isNight = next);
                      },
                      child: _StatusChip(
                        label: _isNight ? 'NIGHT' : 'DAY',
                        icon: _isNight ? Icons.dark_mode : Icons.light_mode,
                        color: _isNight ? AppColors.secondaryGreen : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: _checkDownloadableRegion,
                      child: const _StatusChip(label: 'OFFLINE', icon: Icons.download_for_offline),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: _openToolsSheet,
                      child: const _StatusChip(label: 'TOOLS', icon: Icons.apps),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 10,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _MapSideRail(
                    onLocate: _recenterOnSelf,
                    onZoomIn: () => _zoomBy(1),
                    onZoomOut: () => _zoomBy(-1),
                  ),
                ),
              ),
              if (_toolsOpen)
                Positioned(
                  top: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildToolsPanel(),
                ),
              if (_downloadUpdate case final update?)
                Positioned(
                  top: 56,
                  left: 12,
                  right: 12,
                  child: Card(
                    color: const Color(0xFF14180A),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            update.status,
                            style: GoogleFonts.poppins(
                              color: update.failed ? Colors.redAccent : Colors.white,
                              fontSize: 13,
                            ),
                          ),
                          if (update.progress case final progress?) ...[
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: progress,
                                backgroundColor: Colors.white12,
                                color: AppColors.secondaryGreen,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              if (_downloadableRegion case final regionId?)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: Card(
                    color: const Color(0xFF14180A),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text('Download map: $regionId?',
                                style: GoogleFonts.poppins(color: Colors.white, fontSize: 13)),
                          ),
                          TextButton(
                            onPressed: () => _downloadRegion(regionId),
                            child: Text('Download',
                                style: GoogleFonts.poppins(color: AppColors.secondaryGreen)),
                          ),
                          TextButton(
                            onPressed: () => setState(() => _downloadableRegion = null),
                            child: Text('Not now', style: GoogleFonts.poppins(color: Colors.white54)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (_selectedNodeNums.isNotEmpty)
          SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_selectedNodeNums.length} contact(s) selected',
                      style: GoogleFonts.poppins(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _selectedNodeNums.clear()),
                    child: Text('Cancel', style: GoogleFonts.poppins(color: Colors.white54)),
                  ),
                  ElevatedButton.icon(
                    onPressed: _messageSelected,
                    icon: const Icon(Icons.send, size: 16),
                    label: const Text('Message'),
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.secondaryGreen),
                  ),
                ],
              ),
            ),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: _BottomBarButton(
                    icon: Icons.apps,
                    label: _toolsOpen ? 'Close' : 'Quick actions',
                    color: _toolsOpen ? AppColors.secondaryGreen : null,
                    onTap: _openToolsSheet,
                  ),
                ),
                // The other actions hide while the Tools panel is open — with
                // the panel now at half the screen width in landscape, there
                // isn't room for four buttons plus the panel without
                // crowding, and Quick actions already reopens/closes it.
                if (!_toolsOpen) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _BottomBarButton(
                      icon: Icons.mic,
                      label: 'Hold to talk',
                      color: AppColors.secondaryGreen,
                      onTap: _openWalkieTalkie,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _BottomBarButton(
                      icon: Icons.chat_bubble_outline,
                      label: 'Chat',
                      onTap: widget.onOpenContacts,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _BottomBarButton(
                      icon: Icons.warning_amber_rounded,
                      label: 'SOS',
                      color: Colors.redAccent,
                      onTap: _confirmKillSwitch,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MapSideRail extends StatelessWidget {
  const _MapSideRail({required this.onLocate, required this.onZoomIn, required this.onZoomOut});

  final VoidCallback onLocate;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF10160A).withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _railButton(Icons.my_location, onLocate),
          const Divider(color: Colors.white24, height: 1),
          _railButton(Icons.add, onZoomIn),
          const Divider(color: Colors.white24, height: 1),
          _railButton(Icons.remove, onZoomOut),
        ],
      ),
    );
  }

  Widget _railButton(IconData icon, VoidCallback onTap) => IconButton(
        onPressed: onTap,
        icon: Icon(icon, color: Colors.white, size: 20),
        constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
        padding: EdgeInsets.zero,
      );
}

class _BottomBarButton extends StatelessWidget {
  const _BottomBarButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: color ?? Colors.white24),
        padding: const EdgeInsets.symmetric(vertical: 10),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color ?? Colors.white, size: 18),
          const SizedBox(height: 4),
          Text(
            label,
            style: GoogleFonts.poppins(color: color ?? Colors.white, fontSize: 10, fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: const Color(0xFF14180A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white24),
            ),
            child: Icon(icon, color: Colors.white70, size: 26),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: GoogleFonts.poppins(color: Colors.white70, fontSize: 11),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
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
