import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/kill_switch_service.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_callout.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_local_cache.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_zone_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_conversation_page.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_map_view.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_tactical_dashboard.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_topology_screen.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/widgets/mesh_voice_call_bar.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_config_sync.dart';
import 'package:off_grid_mesh/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_storage/get_storage.dart';
import 'package:google_fonts/google_fonts.dart';

/// Entry screen for the off-grid EdgeZ mesh feature: connect to a paired
/// EdgeZ BLE radio, join a mesh, and see/chat with discovered nodes.
///
/// This talks over Bluetooth to a companion EdgeZ HaLow radio — it is not
/// phone-to-phone Bluetooth messaging. Every participant needs their own
/// paired EdgeZ hardware unit for messages to actually travel over HaLow.
class MeshHomePage extends StatefulWidget {
  const MeshHomePage({
    super.key,
    this.appsBuilder,
    this.messagingBuilder,
    this.recentCallsBuilder,
    this.profileBuilder,
    this.settingsBuilder,
  });

  /// Host-owned screens forwarded to [MeshTacticalDashboard] on tablets.
  /// Null keeps the standalone placeholders — see that widget for details.
  final WidgetBuilder? appsBuilder;
  final WidgetBuilder? messagingBuilder;
  final WidgetBuilder? recentCallsBuilder;
  final WidgetBuilder? profileBuilder;
  final WidgetBuilder? settingsBuilder;

  @override
  State<MeshHomePage> createState() => _MeshHomePageState();
}

class _MeshHomePageState extends State<MeshHomePage> with WidgetsBindingObserver {
  late final EdgezMeshSession _session;
  late final MeshLocalCache _cache;
  late final MeshMarkerStore _markerStore;
  late final MeshZoneStore _zoneStore;
  late final MeshGroupStore _groupStore;
  final _killSwitch = KillSwitchService();

  // Guards against re-applying a stale snapshot over live in-memory state
  // if the user leaves and re-opens this screen mid-session.
  static bool _cacheRestored = false;

  bool _dirty = false;
  Timer? _persistTimer;
  bool _airplaneModeOn = false;
  final EdgezBleConfigurationStore _bleConfigStore = EdgezBleConfigurationStore();

  /// Tracks the presented full-screen call route so it can be removed exactly
  /// once when the call ends, without disturbing anything else on the stack.
  Route<void>? _callRoute;
  EdgezVoiceCallPhase _lastCallPhase = EdgezVoiceCallPhase.idle;

  /// Whether mesh join settings have ever been entered. Without them the radio
  /// can connect over BLE but never joins a mesh, so no contacts appear — the
  /// empty state needs to say so rather than blaming discovery.
  bool _meshConfigured = false;

  @override
  void initState() {
    super.initState();
    // The tactical map is designed for a wide viewport (side rail + docked
    // Tools panel) — lock landscape for the life of this screen and hand
    // orientation control back to the rest of the app on the way out.
    //
    // Deferred to after the first frame on purpose. Requesting the rotation
    // during initState rotates the window while the opening frame is still
    // being laid out, and the native map's SurfaceView pins the stale
    // metrics: the UI ends up laid out at the portrait width inside a
    // landscape window, leaving a dead band down one side and overlapping
    // chrome. Letting the first frame settle first makes the rotation a
    // normal metrics change that Flutter re-lays out cleanly.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]));
    });
    _session = serviceLocator<EdgezMeshSession>();
    _cache = MeshLocalCache(serviceLocator<GetStorage>());
    _markerStore = MeshMarkerStore(_session, serviceLocator<GetStorage>());
    _zoneStore = MeshZoneStore(_session, serviceLocator<GetStorage>());
    _groupStore = MeshGroupStore(_session, serviceLocator<GetStorage>());

    if (!_cacheRestored) {
      _cacheRestored = true;
      _cache.restoreInto(_session);
    }

    // Join a mesh and reconnect the last radio without waiting on the user.
    unawaited(_bootstrapMesh());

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
    _syncCallScreen();
  }

  /// Presents the full-screen call UI for the whole life of a call and takes
  /// it away once the call goes idle, so a call is never something the user
  /// has to go looking for. Works for both layouts, since the tablet
  /// dashboard is built by this page.
  void _syncCallScreen() {
    final phase = _session.state.voiceCall.phase;
    if (phase == _lastCallPhase) return;
    _lastCallPhase = phase;
    if (!mounted) return;

    if (phase != EdgezVoiceCallPhase.idle && _callRoute == null) {
      final route = MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => MeshVoiceCallScreen(
          session: _session,
          onAccept: () async {
            await _session.sdk.cancelIncomingCallNotification();
            await _session.acceptVoiceCall();
          },
          onEnd: () async {
            await _session.sdk.cancelIncomingCallNotification();
            await _session.endVoiceCall();
          },
        ),
      );
      _callRoute = route;
      unawaited(
        Navigator.of(context).push(route).whenComplete(() => _callRoute = null),
      );
    } else if (phase == EdgezVoiceCallPhase.idle && _callRoute != null) {
      final route = _callRoute!;
      _callRoute = null;
      // Hand the lock screen back once the call is over.
      unawaited(_session.sdk.clearCallLockScreenPresentation());
      Navigator.of(context).removeRoute(route);
    }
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
    final count = await sendMeshCallout(
      _session,
      text,
      markerStore: _markerStore,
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

  @override
  void dispose() {
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    WidgetsBinding.instance.removeObserver(this);
    // Guide: stop scanning when the selection screen closes. The BLE scan is
    // a battery and radio drain that would otherwise outlive this page.
    unawaited(_session.stopBleScan());
    _session.removeListener(_onSessionChanged);
    _persistTimer?.cancel();
    unawaited(_cache.persist(_session.state));
    _markerStore.dispose();
    _zoneStore.dispose();
    _groupStore.dispose();
    super.dispose();
  }

  Future<void> _bootstrapMesh() async {
    if (mounted) setState(() => _meshConfigured = true);
    try {
      await applyMeshConfig(_session, resolveMeshJoinSettings(_cache));
    } catch (e) {
      debugPrint('⚠️ Could not apply mesh config: $e');
      return;
    }
    await _autoConnectLastRadio();
  }

  /// Reconnects whichever radio was used last, matching the SDK example's
  /// auto-connect behaviour. First run still needs one manual pick.
  Future<void> _autoConnectLastRadio() async {
    if (_session.state.connection != EdgezConnectionType.none) return;
    try {
      final config = await _bleConfigStore.load();
      if (!config.autoConnect || !config.hasSelectedDevice) return;
      await _connectRadio(config.deviceId);
    } catch (e) {
      debugPrint('⚠️ Mesh auto-connect skipped: $e');
    }
  }

  /// Remembers the chosen radio so the next launch reconnects on its own.
  Future<void> _rememberRadio(EdgezBleDevice device) async {
    try {
      await _bleConfigStore.saveSelectedDevice(device);
      await _bleConfigStore.setAutoConnect(true);
    } catch (e) {
      debugPrint('⚠️ Could not remember radio: $e');
    }
  }

  /// The single connect path. Notification permission is requested here rather
  /// than at first use, because it has to be granted *before* connecting for
  /// backgrounded message and call notifications to be allowed to appear.
  /// Connects to an EdgeZ radio over BLE.
  ///
  /// Re-applies the mesh config immediately before `connectBle`, matching the
  /// SDK example's `_connectBleDevice` exactly (its comment: "Match the
  /// Android flow: make the current mesh configuration available before BLE
  /// service discovery emits its ready event."). [_bootstrapMesh] already
  /// applies it once at launch, but that can be seconds or minutes before a
  /// manual device pick from the BLE list — reapplying here removes that gap
  /// so config is never stale relative to the connection that races it. A
  /// connection that wins that race would leave the radio connected but
  /// never joined: BLE devices show up, but no contacts ever appear.
  Future<void> _connectRadio(String deviceId) async {
    try {
      await applyMeshConfig(_session, resolveMeshJoinSettings(_cache));
    } catch (e) {
      debugPrint('⚠️ Could not refresh mesh config before connect: $e');
    }
    try {
      await _session.sdk.requestNotificationPermission();
    } catch (_) {
      // Older native build, or the user declined — connecting still works.
    }
    await _session.connectBle(deviceId);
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
    if (mounted) setState(() => _meshConfigured = result.meshId.trim().isNotEmpty);
    try {
      await applyMeshConfig(_session, result);
    } catch (e) {
      if (!mounted) return;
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
        groupStore: _groupStore,
        appsBuilder: widget.appsBuilder,
        messagingBuilder: widget.messagingBuilder,
        recentCallsBuilder: widget.recentCallsBuilder,
        profileBuilder: widget.profileBuilder,
        settingsBuilder: widget.settingsBuilder,
      );
    }
    final state = _session.state;
    // Map-first phone entry, matching a tactical-awareness map app's
    // layout: full-screen map with floating chrome (status/tool chips, a
    // side zoom/locate rail, a Tools drawer) instead of a tabbed contact
    // list. Contacts and Topology move to pushed pages reachable from the
    // Tools drawer / bottom Chat button rather than being separate tabs.
    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      body: SafeArea(
        bottom: false,
        child: Column(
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
              child: MeshMapView(
                session: _session,
                markerStore: _markerStore,
                zoneStore: _zoneStore,
                groupStore: _groupStore,
                killSwitch: _killSwitch,
                airplaneModeOn: _airplaneModeOn,
                onKillSwitchActivated: () => setState(() => _airplaneModeOn = true),
                onOpenMeshSettings: _openMeshSettings,
                onOpenCallout: _showCalloutDialog,
                onOpenContacts: _openContactsPage,
                onOpenTopology: _openTopologyPage,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openContactsPage() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xFF0B0F05),
          appBar: AppBar(
            backgroundColor: AppColors.tertiaryGreen,
            iconTheme: const IconThemeData(color: Colors.white),
            title: Text('Contacts',
                style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
          ),
          // Without this, the page is a one-time snapshot of
          // `_session.state` taken when it was pushed: the outer
          // MeshHomePage's setState (from `_onSessionChanged`) rebuilds the
          // screen *behind* this route, not this pushed one, so a
          // newly-discovered node never appears here even after it shows up
          // in `_session.state.sortedNodes` — the exact "tablet echoes,
          // phone doesn't" gap, since the tablet's contact list lives
          // directly in the main tree instead of a pushed route.
          body: AnimatedBuilder(
            animation: _session,
            builder: (context, _) => _buildContactsTab(),
          ),
        ),
      ),
    );
  }

  /// Mesh topology + BATMAN routing table, using the SDK example's
  /// `TopologyScreen` verbatim so the two stay in lockstep.
  void _openTopologyPage() {
    unawaited(
      _session.requestRoutingTable().catchError((Object error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Routing table request failed: $error')),
        );
      }),
    );
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xFF0B0F05),
          body: AnimatedBuilder(
            animation: _session,
            builder: (context, _) {
              final meshState = _session.state;
              return TopologyScreen(
                users: meshState.sortedNodes,
                links: meshState.topologyLinks,
                routes: meshState.routingTable,
                loading: meshState.routingTableLoading,
                onRefresh: _session.requestRoutingTable,
                onBack: () => Navigator.of(context).pop(),
              );
            },
          ),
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
          _BleDevicesPanel(
            session: _session,
            onDeviceSelected: (device) => unawaited(() async {
              await _rememberRadio(device);
              // Guide order: stop scanning, then connect.
              await _session.stopBleScan();
              await _connectRadio(device.id);
            }()),
          ),
          const Divider(color: Colors.white12, height: 1),
          Expanded(
            child: Builder(builder: (context) {
              // `sortedNodes` always includes the SDK's 5 built-in public
              // channels (`EdgezPublicChannels.nodes`) — they are seeded into
              // session state unconditionally, not discovered, so the list is
              // never actually empty. Checking `.isEmpty` on it meant the
              // "connect to your radio" guidance could never show, and the 5
              // channels with no real peer behind them read as "devices
              // connected" when nothing had. Split real nodes from channels,
              // and check emptiness against the real ones only.
              final realNodes =
                  state.sortedNodes.where((n) => !n.isPublicChannel).toList();
              final channels =
                  state.sortedNodes.where((n) => n.isPublicChannel).toList();

              Widget buildTile(EdgezMeshNode node) => _NodeTile(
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
                        : () => _session.startVoiceCall(node.nodeNum),
                  );

              return ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  if (realNodes.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                      child: Text(
                        !_meshConfigured
                            ? 'No mesh joined yet.\nOpen Mesh settings and enter the same\ncountry, mesh ID and passphrase as your team.'
                            : state.connection == EdgezConnectionType.none
                                ? 'Connect to your SignalX radio to see mesh contacts.'
                                : 'No mesh contacts discovered yet.',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.poppins(color: Colors.white54),
                      ),
                    )
                  else
                    for (final node in realNodes) ...[
                      buildTile(node),
                      const Divider(color: Colors.white12, height: 1),
                    ],
                  if (channels.isNotEmpty)
                    Theme(
                      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        initiallyExpanded: false,
                        leading: const Icon(Icons.campaign_outlined, color: Colors.white54),
                        title: Text('Public channels',
                            style: GoogleFonts.poppins(color: Colors.white70, fontSize: 14)),
                        subtitle: Text(
                          '${channels.length} built-in — always available, not connected devices',
                          style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11),
                        ),
                        children: [for (final node in channels) buildTile(node)],
                      ),
                    ),
                ],
              );
            }),
          ),
        ],
      );
  }
}

/// Shows the mesh routing topology — which nodes can directly hear each
/// other, and at what signal strength — so you can see how messages
/// actually hop across the mesh rather than just who's reachable.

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
  const _BleDevicesPanel({required this.session, required this.onDeviceSelected});

  final EdgezMeshSession session;

  /// Lets the page record the pick so the next launch reconnects on its own.
  final ValueChanged<EdgezBleDevice> onDeviceSelected;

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
                    onPressed: () => onDeviceSelected(device),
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
