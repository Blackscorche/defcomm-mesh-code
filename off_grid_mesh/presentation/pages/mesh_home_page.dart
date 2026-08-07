import 'dart:async';

import 'package:defcomm/core/theme/app_colors.dart';
import 'package:defcomm/features/off_grid_mesh/data/kill_switch_service.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_callout.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_local_cache.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_marker_store.dart';
import 'package:defcomm/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_conversation_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_device_settings_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_driver_store_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_firmware_update_page.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_map_view.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/pages/mesh_tactical_dashboard.dart';
import 'package:defcomm/features/off_grid_mesh/presentation/widgets/mesh_voice_call_bar.dart';
import 'package:defcomm/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:get_storage/get_storage.dart';
import 'package:google_fonts/google_fonts.dart';

/// Entry screen for the off-grid EdgeZ mesh feature: connect to a paired
/// EdgeZ BLE radio, join a mesh, and see/chat with discovered nodes.
///
/// This talks over Bluetooth to a companion EdgeZ HaLow radio — it is not
/// phone-to-phone Bluetooth messaging. Every participant needs their own
/// paired EdgeZ hardware unit for messages to actually travel over HaLow.
class MeshHomePage extends StatefulWidget {
  const MeshHomePage({super.key});

  @override
  State<MeshHomePage> createState() => _MeshHomePageState();
}

class _MeshHomePageState extends State<MeshHomePage> with WidgetsBindingObserver {
  late final EdgezMeshSession _session;
  late final MeshLocalCache _cache;
  late final MeshMarkerStore _markerStore;
  late final MeshZoneStore _zoneStore;
  final _killSwitch = KillSwitchService();

  // Guards against re-applying a stale snapshot over live in-memory state
  // if the user leaves and re-opens this screen mid-session.
  static bool _cacheRestored = false;

  // Without this, EdgezMeshSession's _lastMeshConfig stays null until the
  // user manually opens Mesh Settings and hits Save — even with valid
  // settings already saved from a previous session. Every other mesh
  // operation (messaging, calls, location sharing, contacts) needs
  // _lastMeshConfig set, so a plain app relaunch would otherwise show
  // nothing at all until Settings gets manually re-opened. Guarded the same
  // way as the cache restore above: once per app lifetime, not per mount.
  static bool _meshAutoInitAttempted = false;

  bool _dirty = false;
  Timer? _persistTimer;
  bool _airplaneModeOn = false;

  @override
  void initState() {
    super.initState();
    _session = serviceLocator<EdgezMeshSession>();
    _cache = MeshLocalCache(serviceLocator<GetStorage>());
    _markerStore = MeshMarkerStore(_session, serviceLocator<GetStorage>());
    _zoneStore = MeshZoneStore(_session, serviceLocator<GetStorage>());

    if (!_cacheRestored) {
      _cacheRestored = true;
      _cache.restoreInto(_session);
    }

    if (!_meshAutoInitAttempted) {
      _meshAutoInitAttempted = true;
      final saved = _cache.readSettings();
      if (saved != null) unawaited(_initializeMesh(saved, silent: true));
    }

    _session.addListener(_onSessionChanged);
    _persistTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_dirty) {
        _dirty = false;
        unawaited(_cache.persist(_session.state));
      }
    });

    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshAirplaneModeStatus());
  }

  void _onSessionChanged() {
    _dirty = true;
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Airplane mode may have been toggled manually in system Settings after
    // the kill switch fell back to opening it — pick that up on return.
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshAirplaneModeStatus());
      unawaited(_session.refreshSharedLocation());
    }
  }

  Future<void> _refreshAirplaneModeStatus() async {
    final on = await _killSwitch.isAirplaneModeOn();
    if (mounted) setState(() => _airplaneModeOn = on);
  }

  Future<void> _confirmAndActivateKillSwitch() async {
    final activated = await confirmAndActivateKillSwitch(context, _killSwitch, _session);
    if (activated && mounted) setState(() => _airplaneModeOn = true);
  }

  /// See the matching helper in mesh_tactical_dashboard.dart — startVoiceCall
  /// throws (mic permission denied, peer unavailable, call in progress) and
  /// this shortcut button was firing it unawaited with nothing to catch the
  /// error, so a failed call silently did nothing in a release build.
  Future<void> _startVoiceCall(int nodeNum) async {
    try {
      await _session.startVoiceCall(nodeNum);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start call: $e')),
      );
    }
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
    final count = await sendMeshCallout(_session, text);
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_onSessionChanged);
    _persistTimer?.cancel();
    unawaited(_cache.persist(_session.state));
    _markerStore.dispose();
    _zoneStore.dispose();
    super.dispose();
  }

  Future<void> _openMeshSettings() async {
    final existing = _cache.readSettings();
    final result = await showModalBottomSheet<MeshJoinSettings>(
      context: context,
      backgroundColor: const Color(0xFF14180A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _MeshSettingsSheet(existing: existing),
    );
    if (result == null) return;
    await _cache.writeSettings(result);
    await _initializeMesh(result, silent: false);
  }

  /// Joins the mesh with [settings]. Used both when the user explicitly
  /// saves Mesh Settings, and to silently re-join on app startup using
  /// whatever was saved last time — see [_meshAutoInitAttempted].
  Future<void> _initializeMesh(MeshJoinSettings settings, {required bool silent}) async {
    try {
      final identity = await serviceLocator<EdgezIdentityStore>().getOrCreate();
      await _session.initializeMesh(
        EdgezMeshConfig(
          countryCode: settings.countryCode,
          meshId: settings.meshId,
          passphrase: settings.passphrase,
          maxHop: settings.maxHop,
          identity: identity,
          beacon: const EdgezBeaconConfig(
            shareLocation: true,
            intervalSeconds: 45,
          ),
        ),
      );
      // Android 13+ blocks all notifications, including the SDK's own
      // incoming-message/incoming-call alerts, until this is granted —
      // nothing in the SDK or this app asked for it before. Best-effort:
      // if the user declines, mesh still works, they just won't get
      // background alerts.
      unawaited(_session.sdk.requestNotificationPermission());
    } catch (e) {
      if (silent || !mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not save mesh settings: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).shortestSide >= 600) {
      return MeshTacticalDashboard(
        session: _session,
        markerStore: _markerStore,
        zoneStore: _zoneStore,
        killSwitch: _killSwitch,
        airplaneModeOn: _airplaneModeOn,
        onKillSwitchActivated: () => setState(() => _airplaneModeOn = true),
        onOpenMeshSettings: _openMeshSettings,
      );
    }
    final state = _session.state;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0F05),
        appBar: AppBar(
          backgroundColor: AppColors.tertiaryGreen,
          title: Text(
            'Off-Grid Mesh',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.campaign, color: Colors.orangeAccent),
              tooltip: 'Send callout to team',
              onPressed: _showCalloutDialog,
            ),
            IconButton(
              icon: Icon(
                Icons.sos,
                color: _airplaneModeOn ? Colors.redAccent : Colors.white,
              ),
              tooltip: 'Kill switch',
              onPressed: _confirmAndActivateKillSwitch,
            ),
            IconButton(
              icon: const Icon(Icons.system_update_alt, color: Colors.white),
              tooltip: 'Firmware update',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => MeshFirmwareUpdatePage(session: _session),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.sensors, color: Colors.white),
              tooltip: 'Sensor drivers',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const MeshDriverStorePage()),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.tune, color: Colors.white),
              tooltip: 'Device settings',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => MeshDeviceSettingsPage(session: _session),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.settings, color: Colors.white),
              tooltip: 'Mesh settings',
              onPressed: _openMeshSettings,
            ),
          ],
          bottom: TabBar(
            indicatorColor: Colors.white,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white60,
            tabs: const [
              Tab(icon: Icon(Icons.people), text: 'Contacts'),
              Tab(icon: Icon(Icons.map), text: 'Map'),
              Tab(icon: Icon(Icons.hub), text: 'Topology'),
            ],
          ),
        ),
        body: Column(
          children: [
            if (!state.voiceCall.isIdle)
              MeshVoiceCallBar(
                peerName: state.nodes[state.voiceCall.peerNodeNum]?.resolvedDisplayName ??
                    'Unknown contact',
                phase: state.voiceCall.phase,
                onAccept: () async {
                  try {
                    await _session.acceptVoiceCall();
                  } catch (e) {
                    if (!mounted) return;
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text('Could not accept call: $e')));
                  }
                },
                onEnd: () => unawaited(_session.endVoiceCall()),
              ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildContactsTab(),
                  MeshMapView(
                    session: _session,
                    markerStore: _markerStore,
                    zoneStore: _zoneStore,
                  ),
                  _TopologyTab(session: _session),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContactsTab() {
    final state = _session.state;
    return Column(
        children: [
          if (_airplaneModeOn)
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
            ),
          _StatusPanel(session: _session),
          const Divider(color: Colors.white12, height: 1),
          _BleDevicesPanel(session: _session),
          const Divider(color: Colors.white12, height: 1),
          Expanded(
            child: state.sortedNodes.isEmpty
                ? Center(
                    child: Text(
                      state.connection == EdgezConnectionType.none
                          ? 'Connect to your SignalX radio to see mesh contacts.'
                          : 'No mesh contacts discovered yet.',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.poppins(color: Colors.white54),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: state.sortedNodes.length,
                    separatorBuilder: (_, __) =>
                        const Divider(color: Colors.white12, height: 1),
                    itemBuilder: (context, index) {
                      final node = state.sortedNodes[index];
                      return _NodeTile(
                        node: node,
                        latestSample: state.sensorSamples[node.nodeNum]?.lastOrNull,
                        onTap: !node.opensConversation
                            ? null
                            : () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => MeshConversationPage(
                                      nodeNum: node.nodeNum,
                                    ),
                                  ),
                                );
                              },
                        onCall: !node.opensConversation || !state.voiceCall.isIdle
                            ? null
                            : () => _startVoiceCall(node.nodeNum),
                      );
                    },
                  ),
          ),
        ],
      );
  }
}

/// Shows the mesh routing topology — which nodes can directly hear each
/// other, and at what signal strength — so you can see how messages
/// actually hop across the mesh rather than just who's reachable.
class _TopologyTab extends StatefulWidget {
  const _TopologyTab({required this.session});

  final EdgezMeshSession session;

  @override
  State<_TopologyTab> createState() => _TopologyTabState();
}

class _TopologyTabState extends State<_TopologyTab> {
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

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final links = <String, EdgezTopologyLink>{};
    for (final link in state.topologyLinks) {
      links[link.undirectedKey] = link;
    }
    final sorted = links.values.toList()
      ..sort((a, b) => b.lastSeenMs.compareTo(a.lastSeenMs));

    if (sorted.isEmpty) {
      return Center(
        child: Text(
          'No routing links seen yet.',
          style: GoogleFonts.poppins(color: Colors.white54),
        ),
      );
    }

    String nameFor(int nodeNum) =>
        state.nodes[nodeNum]?.resolvedDisplayName ?? 'Node $nodeNum';

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: sorted.length,
      separatorBuilder: (_, __) => const Divider(color: Colors.white12, height: 1),
      itemBuilder: (context, index) {
        final link = sorted[index];
        final ageMs = DateTime.now().millisecondsSinceEpoch - link.lastSeenMs;
        final ageLabel = ageMs < 60000
            ? '${(ageMs / 1000).round()}s ago'
            : '${(ageMs / 60000).round()}m ago';
        return ListTile(
          leading: const Icon(Icons.hub, color: AppColors.secondaryGreen),
          title: Text(
            '${nameFor(link.reporterNodeNum)} ↔ ${nameFor(link.peerNodeNum)}',
            style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
          ),
          subtitle: Text(
            '${link.rssiDbm != null ? '${link.rssiDbm} dBm' : 'RSSI unknown'} · seen $ageLabel',
            style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
          ),
        );
      },
    );
  }
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({required this.session});

  final EdgezMeshSession session;

  @override
  Widget build(BuildContext context) {
    final state = session.state;
    final connected = state.connection == EdgezConnectionType.ble;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      color: AppColors.tertiaryGreen.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
                color: connected ? AppColors.secondaryGreen : Colors.white38,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                connected ? 'Connected to SignalX radio' : 'Not connected',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            state.statusLine,
            style: GoogleFonts.poppins(color: Colors.white60, fontSize: 12),
          ),
          if (state.status != null) ...[
            const SizedBox(height: 4),
            Text(
              'mesh=${state.status!.meshId.isEmpty ? '-' : state.status!.meshId}  '
              'link=${state.status!.linkUp ? 'up' : 'down'}  '
              'route=${state.status!.routeReady ? 'ready' : 'pending'}',
              style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }
}

class _BleDevicesPanel extends StatelessWidget {
  const _BleDevicesPanel({required this.session});

  final EdgezMeshSession session;

  @override
  Widget build(BuildContext context) {
    final state = session.state;
    final connected = state.connection == EdgezConnectionType.ble;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Nearby SignalX radios',
                style: GoogleFonts.poppins(color: Colors.white70, fontSize: 13),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: connected ? null : () => session.startBleScan(),
                icon: const Icon(Icons.search, size: 16, color: AppColors.secondaryGreen),
                label: Text(
                  'Scan',
                  style: GoogleFonts.poppins(color: AppColors.secondaryGreen, fontSize: 13),
                ),
              ),
              if (connected)
                TextButton.icon(
                  onPressed: () => session.disconnect(),
                  icon: const Icon(Icons.bluetooth_disabled, size: 16, color: Colors.redAccent),
                  label: Text(
                    'Disconnect',
                    style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 13),
                  ),
                ),
            ],
          ),
          if (!connected && state.sortedBleDevices.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: state.sortedBleDevices.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final device = state.sortedBleDevices[index];
                  return ActionChip(
                    backgroundColor: AppColors.tertiaryGreen,
                    label: Text(
                      device.label,
                      style: GoogleFonts.poppins(color: Colors.white, fontSize: 12),
                    ),
                    onPressed: () => session.connectBle(device.id),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _NodeTile extends StatelessWidget {
  const _NodeTile({
    required this.node,
    required this.onTap,
    this.latestSample,
    this.onCall,
  });

  final EdgezMeshNode node;
  final VoidCallback? onTap;
  final EdgezSensorSample? latestSample;
  final VoidCallback? onCall;

  String? get _sensorSummary {
    final data = latestSample?.data;
    if (data == null || !data.hasAnyValue) return null;
    final parts = <String>[
      if (data.temperature != null) '${data.temperature!.toStringAsFixed(1)}°C',
      if (data.humidity != null) '${data.humidity!.toStringAsFixed(0)}% RH',
      if (data.pressure != null) '${data.pressure!.toStringAsFixed(0)}hPa',
      if (data.vibrationAverage != null)
        'vib ${data.vibrationAverage!.toStringAsFixed(2)}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final sensorSummary = _sensorSummary;
    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: AppColors.tertiaryGreen,
        child: Text(
          node.resolvedDisplayName.isNotEmpty
              ? node.resolvedDisplayName[0].toUpperCase()
              : '?',
          style: const TextStyle(color: Colors.white),
        ),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              node.resolvedDisplayName,
              style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (node.geoFenceName.isNotEmpty) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.secondaryGreen.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                node.geoFenceName,
                style: GoogleFonts.poppins(color: AppColors.secondaryGreen, fontSize: 10),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        '${node.deviceType} · ${node.route}${node.sleeping ? ' · sleeping' : ''}'
        '${sensorSummary != null ? '\n$sensorSummary' : ''}',
        style: GoogleFonts.poppins(color: Colors.white54, fontSize: 12),
      ),
      isThreeLine: sensorSummary != null,
      trailing: onTap == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onCall != null)
                  IconButton(
                    icon: const Icon(Icons.call, color: AppColors.secondaryGreen, size: 20),
                    tooltip: 'Mesh call ${node.resolvedDisplayName}',
                    onPressed: onCall,
                  ),
                const Icon(Icons.chevron_right, color: Colors.white38),
              ],
            ),
    );
  }
}

class _MeshSettingsSheet extends StatefulWidget {
  const _MeshSettingsSheet({required this.existing});

  final MeshJoinSettings? existing;

  @override
  State<_MeshSettingsSheet> createState() => _MeshSettingsSheetState();
}

class _MeshSettingsSheetState extends State<_MeshSettingsSheet> {
  late final TextEditingController _countryController;
  late final TextEditingController _meshIdController;
  late final TextEditingController _passphraseController;
  late final TextEditingController _maxHopController;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _countryController = TextEditingController(text: existing?.countryCode ?? 'US');
    _meshIdController = TextEditingController(text: existing?.meshId ?? '');
    _passphraseController = TextEditingController(text: existing?.passphrase ?? '');
    _maxHopController = TextEditingController(text: '${existing?.maxHop ?? 3}');
  }

  @override
  void dispose() {
    _countryController.dispose();
    _meshIdController.dispose();
    _passphraseController.dispose();
    _maxHopController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Mesh Settings',
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 16),
          _field('Country code (2 letters)', _countryController),
          const SizedBox(height: 12),
          _field('Mesh ID', _meshIdController),
          const SizedBox(height: 12),
          _field('Passphrase', _passphraseController, obscure: true),
          const SizedBox(height: 12),
          _field('Max hop count', _maxHopController, isNumber: true),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.secondaryGreen,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () {
                final meshId = _meshIdController.text.trim();
                if (meshId.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Mesh ID is required')),
                  );
                  return;
                }
                Navigator.pop(
                  context,
                  MeshJoinSettings(
                    countryCode: _countryController.text.trim().isEmpty
                        ? 'US'
                        : _countryController.text.trim(),
                    meshId: meshId,
                    passphrase: _passphraseController.text,
                    maxHop: int.tryParse(_maxHopController.text.trim()) ?? 3,
                  ),
                );
              },
              child: Text(
                'Save',
                style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    bool obscure = false,
    bool isNumber = false,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: isNumber ? TextInputType.number : TextInputType.text,
      style: const TextStyle(color: Colors.white),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Colors.white54),
        enabledBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Colors.white24),
        ),
        focusedBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: AppColors.secondaryGreen),
        ),
      ),
    );
  }
}
