import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/kill_switch_service.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_callout.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_walkie_talkie_bridge.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_groups_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_conversation_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_device_settings_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_device_log_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_driver_store_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_firmware_update_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_speed_test_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_usb_pairing_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_assets_view.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/standalone_pages.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/widgets/mesh_voice_call_bar.dart';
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
    required this.groupStore,
    required this.airplaneModeOn,
    required this.onKillSwitchActivated,
    required this.onOpenMeshSettings,
    this.appsBuilder,
    this.messagingBuilder,
    this.recentCallsBuilder,
    this.profileBuilder,
    this.settingsBuilder,
  });

  final EdgezMeshSession session;
  final MeshMarkerStore markerStore;
  final MeshZoneStore zoneStore;
  final KillSwitchService killSwitch;
  final MeshGroupStore groupStore;
  final bool airplaneModeOn;
  final VoidCallback onKillSwitchActivated;
  final VoidCallback onOpenMeshSettings;

  /// Screens owned by the host application rather than by the mesh feature.
  /// Left null they fall back to the standalone placeholders, so running this
  /// project on its own behaves exactly as before; a host app that already has
  /// real messaging/calls/profile/settings passes them in here instead.
  final WidgetBuilder? appsBuilder;
  final WidgetBuilder? messagingBuilder;
  final WidgetBuilder? recentCallsBuilder;
  final WidgetBuilder? profileBuilder;
  final WidgetBuilder? settingsBuilder;

  @override
  State<MeshTacticalDashboard> createState() => _MeshTacticalDashboardState();
}

enum _DashTab { map, team, missions, assets, settings }

class _MeshTacticalDashboardState extends State<MeshTacticalDashboard> {
  _DashTab _tab = _DashTab.map;
  EdgezOrganicMapController? _mapController;
  bool _is3d = false;
  bool _isNight = false;
  String? _downloadableRegion;
  EdgezMapDownloadUpdate? _downloadUpdate;
  Timer? _downloadStatusClearTimer;

  /// Live camera from the native map, for projecting taps and the range line.
  EdgezMapCamera? _camera;
  ({double latitude, double longitude})? _measureTarget;

  /// Armed by the "Mark" tool: the next map tap picks the spot.
  bool _markMode = false;

  /// Zone outlining runs on this map — see [showMeshZoneSheet] for why a
  /// second native map cannot be mounted to do it.
  bool _zoneDrawing = false;
  final List<(double, double)> _zonePoints = [];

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

  /// Floating toolbar while outlining, so the flow completes without leaving
  /// the map. Sits inside the map Stack because the dashboard has no banner
  /// row of its own.
  Widget _buildZoneDrawingBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF10160A).withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.cyanAccent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _zonePoints.length < 3
                ? 'Tap to outline (${_zonePoints.length}/3)'
                : '${_zonePoints.length} points',
            style: GoogleFonts.poppins(color: Colors.cyanAccent, fontSize: 12),
          ),
          const SizedBox(width: 8),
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

  /// Re-reads the native camera; see `MeshMapView._syncCamera`.
  Future<void> _syncCamera() async {
    final controller = _mapController;
    if (controller == null) return;
    try {
      final camera = await controller.getCamera();
      if (camera != null && mounted && camera != _camera) {
        setState(() => _camera = camera);
      }
    } catch (_) {
      // Platform view tearing down; the next sync picks it up.
    }
  }

  void _startMarkMode() {
    if (_is3d) {
      _showMapInteractionUnavailable();
      return;
    }
    setState(() => _markMode = true);
  }

  /// Overlay annotations: dropped markers plus teammates sharing a position,
  /// honouring the Layers toggles in the right sidebar.
  List<MeshMapAnnotation> _buildAnnotations() {
    final annotations = <MeshMapAnnotation>[];
    if (_showMissionMarkers) {
      for (final marker in widget.markerStore.markers) {
        annotations.add(MeshMapAnnotation(
          id: 'marker-${marker.id}',
          label: marker.label,
          latitude: marker.latitude,
          longitude: marker.longitude,
          color: marker.mine ? Colors.orangeAccent : Colors.cyanAccent,
          icon: Icons.push_pin,
          mine: marker.mine,
        ));
      }
    }
    if (_showTeamMarkers) {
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
    }
    return annotations;
  }

  /// Long-pressing the map collapses the team/tools sidebars so the map gets
  /// the full width; a floating button over the map brings them back.
  bool _sidebarsHidden = false;

  bool _showTeamMarkers = true;
  bool _showMissionMarkers = true;
  final Set<int> _selectedNodeNums = {};

  EdgezLocation? _selfPosition;
  String? _locationError;
  Timer? _locationPollTimer;
  bool _recordingPtt = false;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    widget.markerStore.addListener(_onChanged);
    widget.zoneStore.addListener(_onChanged);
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

  /// Zones are reviewed in a sheet over the live map, not a pushed screen —
  /// the highlighted areas are drawn on the map underneath, and no second
  /// [EdgezOrganicMap] may ever be mounted (see [_buildMapTab]).
  void _openZonePlanning() {
    setState(() => _tab = _DashTab.map);
    unawaited(showMeshZoneSheet(context: context, zoneStore: widget.zoneStore));
  }

  /// Consumes "show this position on the map" requests raised by the SOS /
  /// callout alert, which is shown from the notification bridge and has no map
  /// controller of its own.
  void _onMapFocusRequested() {
    final target = meshMapFocus.value;
    if (target == null || !mounted) return;
    setState(() => _tab = _DashTab.map);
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
    widget.zoneStore.removeListener(_onChanged);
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
  /// and always resolves, with a native-side timeout, rather than hanging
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

  ({double lat, double lon})? get _center {
    if (_selfPosition != null) {
      return (lat: _selfPosition!.latitude, lon: _selfPosition!.longitude);
    }
    final withLocation = widget.session.state.sortedNodes.where(
      (node) => node.hasLocation,
    );
    if (withLocation.isNotEmpty) {
      final node = withLocation.first;
      return (lat: node.latitude!, lon: node.longitude!);
    }
    return null;
  }

  void _toggleNodeSelection(int nodeNum) {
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
    await _dropMarkerAt(pos.latitude, pos.longitude);
  }

  /// Tap on the offline map → drop a marker there. See
  /// `MeshMapView._handleMapTap` for why this is projected Dart-side.
  /// See `MeshMapView._handleMapTap` — armed taps name directly, loose taps
  /// confirm first.
  Future<void> _handleMapTap(Offset localPosition, Size size) async {
    if (_is3d) {
      if (_markMode || _zoneDrawing) _showMapInteractionUnavailable();
      return;
    }
    final camera = _camera;
    if (camera == null) return;
    final projected =
        MeshMapProjection(camera: camera, size: size).toLatLon(localPosition);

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
    await _dropMarkerAt(point.latitude, point.longitude);
  }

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

  /// Long-press collapses/restores both side panels for a full-bleed map.
  void _handleMapLongPress(Offset localPosition, Size size) {
    setState(() => _sidebarsHidden = !_sidebarsHidden);
  }

  void _showMapInteractionUnavailable() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Switch back to 2D to mark or measure on the map.')),
    );
  }

  Future<void> _dropMarkerAt(double latitude, double longitude) async {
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

  /// Auto-clears the finished/failed download status a few seconds after
  /// landing — there's no dismiss button on this banner (unlike the
  /// available-region prompt), so it needs to go away on its own.
  void _scheduleDownloadStatusClear() {
    _downloadStatusClearTimer?.cancel();
    _downloadStatusClearTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _downloadUpdate = null);
    });
  }

  List<EdgezMapNode> _buildMapNodes() {
    final state = widget.session.state;
    final nodes = <EdgezMapNode>[];
    if (_selfPosition != null) {
      nodes.add(EdgezMapNode(
        id: 'self',
        label: 'You',
        latitude: _selfPosition!.latitude,
        longitude: _selfPosition!.longitude,
        marker: 'purple',
      ));
    }
    if (_showTeamMarkers) {
      for (final node in state.sortedNodes.where((n) => n.hasLocation)) {
        nodes.add(EdgezMapNode(
          id: node.nodeId,
          label: node.resolvedDisplayName,
          latitude: node.latitude!,
          longitude: node.longitude!,
          marker: node.marker,
        ));
      }
    }
    if (_showMissionMarkers) {
      for (final marker in widget.markerStore.markers) {
        nodes.add(EdgezMapNode(
          id: 'marker-${marker.id}',
          label: marker.label,
          latitude: marker.latitude,
          longitude: marker.longitude,
          marker: marker.mine ? 'orange' : 'cyan',
        ));
      }
    }
    return nodes;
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
            // IndexedStack, not a `switch`, so the map tab stays mounted
            // while other tabs are shown. A `switch` disposed the platform
            // view on every tab change and recreated it on return, which
            // re-initialises the process-wide Organic Maps native framework
            // and aborts the app — see [_buildMapTab] for the full note.
            Expanded(
              child: IndexedStack(
                index: _DashTab.values.indexOf(_tab),
                sizing: StackFit.expand,
                children: [
                  _buildMapTab(),
                  _buildTeamTab(),
                  _buildMissionsTab(),
                  _buildAssetsTab(),
                  _buildSettingsTab(),
                ],
              ),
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
          // Host app's logo. Falls back to the generic shield when the asset
          // isn't in the bundle, so this project still runs standalone.
          Image.asset(
            'images/defcomm_logo_1.png',
            height: 22,
            width: 22,
            errorBuilder: (_, __, ___) => const Icon(
              Icons.shield,
              color: AppColors.secondaryGreen,
              size: 22,
            ),
          ),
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
                      onTap: () {
                        setState(() => _tab = entry.$1);
                        // Opening the map is the moment stale positions get
                        // noticed, so push a fresh fix rather than waiting for
                        // the next beacon tick.
                        if (entry.$1 == _DashTab.map) {
                          unawaited(widget.session.refreshSharedLocation());
                        }
                      },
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
                builder: widget.appsBuilder ??
                    (_) => TacticalHomeScreen(
                          // Standalone push (not embedded in HomeNavr's tab
                          // stack), so "switch tab" instead means "push the
                          // actual screen".
                          onNavigateToTab: (index) =>
                              _openHomeNavTab(context, index),
                          onOpenCallsDialer: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: widget.recentCallsBuilder ??
                                  (_) => const RecentCallsScreen(),
                            ),
                          ),
                        ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.groups, color: Colors.white60, size: 20),
            tooltip: 'Mesh groups & push-to-talk',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => MeshGroupsPage(
                  session: widget.session,
                  store: widget.groupStore,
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
  /// The map must keep the *same position in the widget tree* for the whole
  /// life of this screen.
  ///
  /// [EdgezOrganicMap] is an Android platform view backed by the Organic Maps
  /// native framework, which is a process-wide singleton: re-entering its
  /// init aborts the process with
  /// `CHECK(!m_loadBookmarksCalled) LoadBookmarks should be called only once`.
  /// Collapsing the sidebars used to swap between `return _buildMapArea()`
  /// and a `Row(...)` wrapping it — a different tree position, so Flutter
  /// disposed and recreated the platform view, re-initialising the native
  /// framework and killing the app. Keeping one stable `Row` and only
  /// zeroing the sidebar slots means the map element is never rebuilt.
  Widget _buildMapTab() {
    return Row(
      children: [
        SizedBox(
          width: _sidebarsHidden ? 0 : 300,
          child: _sidebarsHidden ? null : _buildLeftSidebar(),
        ),
        Expanded(child: _buildMapArea()),
        SizedBox(
          width: _sidebarsHidden ? 0 : 250,
          child: _sidebarsHidden ? null : _buildRightSidebar(),
        ),
      ],
    );
  }

  Widget _buildMapArea() {
    final center = _center;
    return Stack(
      children: [
        // Always render the map — see MeshMapView.build for why the center is
        // passed through nullable rather than gating the map on a GPS fix.
        EdgezOrganicMap(
            nodes: _buildMapNodes(),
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
        // Interaction/annotation layer over the native map — must sit
        // directly above it and below the floating chrome.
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
        if (_zoneDrawing)
          Positioned(
            left: 0,
            right: 0,
            bottom: 14,
            child: Center(child: _buildZoneDrawingBar()),
          ),
        // Non-blocking: the map stays visible underneath. Sits below the top
        // chip row so it never covers the sidebar toggle or contact count.
        if (_locationError case final error?)
          Positioned(
            top: 52,
            left: 14,
            right: 14,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.orangeAccent.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  error,
                  style: GoogleFonts.poppins(color: Colors.black87, fontSize: 12),
                ),
              ),
            ),
          ),
        Positioned(
          top: 10,
          left: 10,
          child: Row(
            children: [
              Material(
                color: const Color(0xFF10160A),
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setState(() => _sidebarsHidden = !_sidebarsHidden),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Icon(
                      _sidebarsHidden ? Icons.view_sidebar : Icons.view_sidebar_outlined,
                      color: AppColors.secondaryGreen,
                      size: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _InfoChip(
                label:
                    '${widget.session.state.sortedNodes.where((n) => n.hasLocation).length} contacts on map',
              ),
            ],
          ),
        ),
        Positioned(
          top: 10,
          right: 10,
          child: Row(
            children: [
              GestureDetector(
                onTap: () async {
                  final next = !_is3d;
                  await _mapController?.setPerspective3d(next);
                  if (mounted) setState(() => _is3d = next);
                },
                child: _InfoChip(label: _is3d ? '3D' : '2D', color: _is3d ? AppColors.secondaryGreen : null),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () async {
                  final next = !_isNight;
                  await _mapController?.setMapTheme(next ? EdgezMapTheme.night : EdgezMapTheme.day);
                  if (mounted) setState(() => _isNight = next);
                },
                child: _InfoChip(
                  label: _isNight ? 'NIGHT' : 'DAY',
                  color: _isNight ? AppColors.secondaryGreen : null,
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: _checkDownloadableRegion,
                child: const _InfoChip(label: 'OFFLINE'),
              ),
            ],
          ),
        ),
        if (_downloadUpdate case final update?)
          Positioned(
            top: 56,
            left: 14,
            right: 14,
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
            left: 14,
            right: 14,
            bottom: _selectedNodeNums.isNotEmpty ? 60 : 14,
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
                      child: Text('Download', style: GoogleFonts.poppins(color: AppColors.secondaryGreen)),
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
    final contacts = state.sortedNodes.toList();
    final markers = widget.markerStore.markers;
    return Container(
      color: const Color(0xFF0D1207),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Builder(builder: (context) {
            // `contacts` always includes the SDK's 5 built-in public
            // channels (`EdgezPublicChannels.nodes`, seeded into session
            // state unconditionally, not discovered) — so this list was
            // never actually empty and "No contacts yet" could never show.
            // Split them out into their own section, matching the vendor
            // example's "Public channels" `ExpansionTile`.
            final realNodes = contacts.where((n) => !n.isPublicChannel).toList();
            final channels = contacts.where((n) => n.isPublicChannel).toList();

            Widget buildTile(EdgezMeshNode node) {
              final selected = _selectedNodeNums.contains(node.nodeNum);
              final color = meshMarkerColor(node.marker, fallbackKey: node.nodeNum);
              return ListTile(
                dense: true,
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: color.withValues(alpha: 0.35),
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
                  // Non-user nodes (relay/sensor/beacon) are listed too
                  // now, so the type has to be readable rather than
                  // blank — the SDK reports user nodes as empty.
                  () {
                    final type = node.deviceType.trim().isEmpty
                        ? 'user'
                        : node.deviceType;
                    return node.hasLocation ? type : '$type · no fix';
                  }(),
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
                    unawaited(_mapController?.setCamera(
                      latitude: node.latitude!,
                      longitude: node.longitude!,
                      zoom: 16,
                    ));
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
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SidebarHeader('TEAM MEMBERS (${realNodes.length})'),
                Expanded(
                  flex: 3,
                  child: realNodes.isEmpty
                      ? Center(
                          child: Text('No contacts yet',
                              style:
                                  GoogleFonts.poppins(color: Colors.white38, fontSize: 12)))
                      : ListView.builder(
                          itemCount: realNodes.length,
                          itemBuilder: (_, i) => buildTile(realNodes[i]),
                        ),
                ),
                if (channels.isNotEmpty)
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      initiallyExpanded: false,
                      dense: true,
                      leading: const Icon(Icons.campaign_outlined,
                          color: Colors.white54, size: 18),
                      title: Text('Public channels',
                          style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12)),
                      subtitle: Text(
                        '${channels.length} built-in — not connected devices',
                        style: GoogleFonts.poppins(color: Colors.white38, fontSize: 10),
                      ),
                      children: [for (final node in channels) buildTile(node)],
                    ),
                  ),
              ],
            );
          }),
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
                        onTap: () => unawaited(_mapController?.setCamera(
                          latitude: marker.latitude,
                          longitude: marker.longitude,
                          zoom: 16,
                        )),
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
              onTap: _startMarkMode,
              selected: _markMode),
          _ToolButton(
              icon: Icons.my_location, label: 'Mark my spot', onTap: _dropMarkerAtSelf),
          _ToolButton(
            icon: Icons.mic,
            label: 'Push to talk',
            onTap: _openWalkieTalkie,
          ),
          // Zone drawing happens on this map via the projected interaction
          // layer; the separate screen is review/removal only, because a
          // second native map would abort the process (see
          // mesh_zone_sheet.dart's doc comment).
          _ToolButton(
            icon: Icons.terrain,
            label: 'Highlight zone',
            onTap: _startZoneDrawing,
            selected: _zoneDrawing,
          ),
          _ToolButton(
            icon: Icons.layers,
            label: 'Manage zones',
            onTap: _openZonePlanning,
          ),
          const Divider(color: Colors.white12, height: 24),
          _SidebarHeader('LAYERS'),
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
        ],
      ),
    );
  }

  // ── Team tab ───────────────────────────────────────────────────────────
  Widget _buildTeamTab() {
    final contacts = widget.session.state.sortedNodes.toList();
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
                icon: const Icon(Icons.call, color: AppColors.secondaryGreen, size: 20),
                tooltip: 'Mesh call ${node.resolvedDisplayName}',
                onPressed: widget.session.state.voiceCall.isIdle
                    ? () => widget.session.startVoiceCall(node.nodeNum)
                    : null,
              ),
              const Icon(Icons.chevron_right, color: Colors.white38),
            ],
          ),
          onTap: () => Navigator.push(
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
                    onTap: () => unawaited(_mapController?.setCamera(
                      latitude: marker.latitude,
                      longitude: marker.longitude,
                      zoom: 16,
                    )),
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
                      '${zone.points.length} points · view on Zone planning',
                      style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
                    ),
                    trailing: zone.mine
                        ? IconButton(
                            icon: const Icon(Icons.delete_outline, color: Colors.white38),
                            onPressed: () => widget.zoneStore.removeZone(zone.id),
                          )
                        : null,
                    onTap: _openZonePlanning,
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

  // ── Assets tab ─────────────────────────────────────────────────────────
  Widget _buildAssetsTab() => MeshAssetsView(session: widget.session);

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
          icon: Icons.usb,
          title: 'USB pairing',
          subtitle: 'Connect the radio over a wired USB link instead of BLE',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => MeshUsbPairingPage(session: widget.session)),
          ),
        ),
        _SettingsRow(
          icon: Icons.speed,
          title: 'Speed test',
          subtitle: 'Measure link speed and packet loss to a contact',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => MeshSpeedTestPage(session: widget.session)),
          ),
        ),
        _SettingsRow(
          icon: Icons.article_outlined,
          title: 'Device logs',
          subtitle: 'On-device diagnostic log stream',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => MeshDeviceLogPage(
                session: widget.session,
                logStore: serviceLocator<EdgezDeviceLogStore>(),
              ),
            ),
          ),
        ),
        _SettingsRow(
          icon: Icons.sos,
          title: 'Kill switch',
          subtitle: widget.airplaneModeOn ? 'Airplane mode ON' : 'Airplane mode OFF',
          iconColor: widget.airplaneModeOn ? Colors.redAccent : Colors.white,
          onTap: () async {
            final activated = await confirmAndActivateKillSwitch(
                context,
                widget.killSwitch,
                widget.session,
                markerStore: widget.markerStore,
              );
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
          // Listener/onPointerDown, not GestureDetector.onLongPress* — the
          // long-press gesture recognizer has an inherent ~500ms recognition
          // delay before it fires, which ate the first half-second of every
          // transmission. mesh_push_to_talk_button.dart already avoids this
          // the same way; this brings the dashboard's PTT trigger in line.
          Listener(
            onPointerDown: (_) => unawaited(_pttPressStart()),
            onPointerUp: (_) => unawaited(_pttPressEnd()),
            onPointerCancel: (_) => unawaited(_pttPressEnd()),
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
              final activated = await confirmAndActivateKillSwitch(
                context,
                widget.killSwitch,
                widget.session,
                markerStore: widget.markerStore,
              );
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
    final WidgetBuilder? builder = switch (index) {
      1 => widget.messagingBuilder ?? (_) => const MessagingScreen(),
      2 => widget.recentCallsBuilder ?? (_) => const RecentCallsScreen(),
      4 => widget.profileBuilder ?? (_) => const Profile(),
      5 => widget.settingsBuilder ?? (_) => const Settings(),
      _ => null,
    };
    if (builder == null) return;
    Navigator.push(context, MaterialPageRoute(builder: builder));
  }

  Future<void> _showCalloutDialog() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      // Anchored right so it sits beside the map instead of covering it — the
      // operator needs to keep seeing positions while writing the callout.
      builder: (dialogContext) => Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
          child: Material(
            color: const Color(0xFF14180A),
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: StatefulBuilder(
                builder: (context, setSheetState) {
                  final canSend = controller.text.trim().isNotEmpty;
                  return Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.campaign,
                                color: AppColors.secondaryGreen, size: 18),
                            const SizedBox(width: 8),
                            Text(
                              'Send callout to team',
                              style: GoogleFonts.poppins(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Interrupts every user node on the mesh, and shares '
                          'your current position.',
                          style: GoogleFonts.poppins(
                              color: Colors.white38, fontSize: 11.5, height: 1.4),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: controller,
                          autofocus: true,
                          maxLines: 3,
                          maxLength: 160,
                          textCapitalization: TextCapitalization.sentences,
                          onChanged: (_) => setSheetState(() {}),
                          style: GoogleFonts.poppins(
                              color: Colors.white, fontSize: 14, height: 1.4),
                          decoration: InputDecoration(
                            hintText: 'e.g. Fall back to rally point',
                            hintStyle: GoogleFonts.poppins(
                                color: Colors.white38, fontSize: 13),
                            filled: true,
                            fillColor: const Color(0xFF0B0F05),
                            counterStyle: GoogleFonts.poppins(
                                color: Colors.white24, fontSize: 10),
                            contentPadding: const EdgeInsets.all(12),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide:
                                  const BorderSide(color: Colors.white24),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: const BorderSide(
                                  color: AppColors.secondaryGreen),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialogContext),
                              child: Text('Cancel',
                                  style: GoogleFonts.poppins(
                                      color: Colors.white54)),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.secondaryGreen,
                                disabledBackgroundColor:
                                    AppColors.secondaryGreen.withValues(alpha: 0.3),
                              ),
                              onPressed: canSend
                                  ? () => Navigator.pop(
                                      dialogContext, controller.text.trim())
                                  : null,
                              icon: const Icon(Icons.send, size: 16),
                              label: Text('Send',
                                  style: GoogleFonts.poppins(
                                      fontWeight: FontWeight.w600)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    final count = await sendMeshCallout(
      widget.session,
      text,
      markerStore: widget.markerStore,
    );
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
