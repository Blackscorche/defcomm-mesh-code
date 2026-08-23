import 'dart:async';
import 'dart:convert';

import 'package:off_grid_mesh/core/navigation/app_navigator.dart';
import 'package:off_grid_mesh/core/notification/local_notification_service.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:off_grid_mesh/features/off_grid_mesh/presentation/pages/mesh_conversation_page.dart';

import 'mesh_active_conversation.dart';
import 'mesh_callout.dart';
import 'mesh_group.dart';
import 'mesh_marker.dart';
import 'mesh_zone.dart';

/// Surfaces a system/local notification for mesh activity that happens
/// while the user isn't looking at the relevant screen: an inbound text or
/// voice message, an incoming voice call, or a new contact joining the mesh.
///
/// The SDK only exposes this as in-memory `ChangeNotifier` state
/// (`EdgezMeshSession`), so without this bridge nothing surfaces outside of
/// `MeshHomePage`/`MeshConversationPage` being actively mounted.
class MeshNotificationBridge {
  MeshNotificationBridge({
    required this.session,
    required this.notifications,
    GlobalKey<NavigatorState>? navigator,
  }) : navigator = navigator ?? navigatorKey;

  final EdgezMeshSession session;
  final LocalNotificationService notifications;

  /// Navigator used to surface interrupting SOS/callout dialogs. Defaults to
  /// this project's own key, which is what the standalone app attaches to its
  /// `MaterialApp`. A host app that owns its navigator must pass that key in,
  /// otherwise there is no live `Navigator` behind the default and the
  /// broadcast modals silently never appear.
  final GlobalKey<NavigatorState> navigator;

  final Map<int, int> _lastMessageTsByNode = {};

  /// Latest position each contact has broadcast, so an SOS or callout can be
  /// shown with *where* the sender was. Positions arrive as marker payloads on
  /// the same conversation stream, and are attributed by transport rather than
  /// by anything claimed in the message body.
  final Map<int, MeshMarker> _lastMarkerByNode = {};
  Set<int> _knownNodeNums = {};
  EdgezVoiceCallPhase _lastCallPhase = EdgezVoiceCallPhase.idle;
  bool _started = false;

  /// Begin watching. Seeds baselines from current state first so restoring
  /// a cached session on app launch doesn't fire notifications for things
  /// that were already there.
  void start() {
    if (_started) return;
    _started = true;

    final state = session.state;
    _knownNodeNums = state.nodes.keys.toSet();
    for (final entry in state.conversations.entries) {
      if (entry.value.isEmpty) continue;
      _lastMessageTsByNode[entry.key] = entry.value
          .map((m) => m.timestampMs)
          .reduce((a, b) => a > b ? a : b);
    }
    _lastCallPhase = state.voiceCall.phase;

    session.addListener(_onChanged);
  }

  void _onChanged() {
    final state = session.state;
    _checkIncomingCall(state);
    _checkNewMessages(state);
    _checkNewContacts(state);
  }

  void _checkIncomingCall(EdgezMeshState state) {
    final phase = state.voiceCall.phase;
    if (phase == EdgezVoiceCallPhase.incoming &&
        _lastCallPhase != EdgezVoiceCallPhase.incoming) {
      final peerNodeNum = state.voiceCall.peerNodeNum ?? 0;
      final peer = state.nodes[peerNodeNum]?.resolvedDisplayName ?? 'Unknown contact';
      unawaited(notifications.showNotification(
        id: _idFor('call', peerNodeNum),
        title: 'Incoming mesh call',
        body: '$peer is calling…',
        payload: jsonEncode({'kind': 'mesh_home'}),
      ));
    }
    _lastCallPhase = phase;
  }

  void _checkNewMessages(EdgezMeshState state) {
    for (final entry in state.conversations.entries) {
      final nodeNum = entry.key;
      final messages = entry.value;
      if (messages.isEmpty) continue;

      final lastSeenTs = _lastMessageTsByNode[nodeNum] ?? 0;
      var maxTs = lastSeenTs;
      for (final message in messages) {
        if (message.timestampMs > maxTs) maxTs = message.timestampMs;
        if (message.timestampMs <= lastSeenTs) continue;
        if (message.mine) continue;

        // Marker and zone broadcasts travel as ordinary text messages. Record
        // the position (it is how an SOS/callout carries "where"), then stop —
        // otherwise the raw JSON surfaces as a notification.
        final marker = tryDecodeMeshMarker(
          message.text,
          fromNodeNum: nodeNum,
          fromDisplayName:
              state.nodes[nodeNum]?.resolvedDisplayName ?? 'Mesh contact',
        );
        if (marker != null) {
          _lastMarkerByNode[nodeNum] = marker;
          continue;
        }
        if (isMeshZonePayload(message.text)) continue;

        // Group traffic is surfaced by the group screen, and a raw control
        // payload in the notification tray helps nobody.
        final groupMessage = tryDecodeMeshGroupMessage(
          message.text,
          fromNodeNum: nodeNum,
          fromDisplayName:
              state.nodes[nodeNum]?.resolvedDisplayName ?? 'Mesh contact',
          timestampMs: message.timestampMs,
        );
        if (groupMessage != null) {
          unawaited(notifications.showNotification(
            id: _idFor('group', nodeNum),
            title: groupMessage.fromDisplayName,
            body: groupMessage.text,
            payload: jsonEncode({'kind': 'mesh_home'}),
          ));
          continue;
        }
        if (isMeshGroupPayload(message.text)) continue;

        if (MeshActiveConversation.currentNodeNum == nodeNum) continue;

        final name = state.nodes[nodeNum]?.resolvedDisplayName ?? 'Mesh contact';
        final isSos = !message.isVoice && isMeshSos(message.text);
        final isCallout = !isSos && !message.isVoice && isMeshCallout(message.text);

        unawaited(notifications.showNotification(
          id: _idFor('msg', nodeNum),
          title: isSos
              ? '🆘 SOS from $name'
              : (isCallout ? '📢 Team callout from $name' : name),
          body: isSos
              ? stripMeshSosPrefix(message.text)
              : (isCallout
                  ? stripMeshCalloutPrefix(message.text)
                  : (message.isVoice ? 'Voice message' : message.text)),
          payload: jsonEncode({'kind': 'mesh_conversation', 'nodeNum': nodeNum}),
        ));

        // SOS and callouts are meant to interrupt, the way an incoming call
        // does — don't let one sit quietly in a chat thread nobody's
        // looking at.
        if (isSos) {
          _showBroadcastModal(
            nodeNum: nodeNum,
            fromName: name,
            text: stripMeshSosPrefix(message.text),
            title: 'SOS — $name needs help',
            icon: Icons.sos,
            color: Colors.redAccent,
          );
        } else if (isCallout) {
          _showBroadcastModal(
            nodeNum: nodeNum,
            fromName: name,
            text: stripMeshCalloutPrefix(message.text),
            title: 'Team callout',
            icon: Icons.campaign,
            color: Colors.orangeAccent,
          );
        }
      }
      _lastMessageTsByNode[nodeNum] = maxTs;
    }
  }

  void _showBroadcastModal({
    required int nodeNum,
    required String fromName,
    required String text,
    required String title,
    required IconData icon,
    required Color color,
  }) {
    final context = navigator.currentContext;
    if (context == null) return;
    final marker = _lastMarkerByNode[nodeNum];
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF14180A),
        icon: Icon(icon, color: color, size: 32),
        title: Text(title,
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w700)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Who sent it leads — in a distress case that is the first thing
            // the reader needs, ahead of the message body.
            Row(
              children: [
                Icon(Icons.person, color: color, size: 16),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    fromName,
                    style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(text, style: GoogleFonts.poppins(color: Colors.white, fontSize: 15)),
            if (marker != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(Icons.place, color: Colors.white38, size: 14),
                  const SizedBox(width: 6),
                  Text(
                    '${marker.latitude.toStringAsFixed(5)}, '
                    '${marker.longitude.toStringAsFixed(5)}',
                    style: GoogleFonts.poppins(
                        color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ] else ...[
              const SizedBox(height: 12),
              Text('No position shared',
                  style:
                      GoogleFonts.poppins(color: Colors.white24, fontSize: 11)),
            ],
          ],
        ),
        actions: [
          if (marker != null)
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                meshMapFocus.value = MeshMapTarget(
                  latitude: marker.latitude,
                  longitude: marker.longitude,
                  label: fromName,
                );
              },
              child: const Text('Show on map'),
            ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              navigator.currentState?.push(
                MaterialPageRoute(builder: (_) => MeshConversationPage(nodeNum: nodeNum)),
              );
            },
            child: const Text('Message back'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: color),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Acknowledge'),
          ),
        ],
      ),
    );
  }

  void _checkNewContacts(EdgezMeshState state) {
    for (final node in state.nodes.values) {
      if (_knownNodeNums.contains(node.nodeNum)) continue;
      _knownNodeNums.add(node.nodeNum);
      if (!node.opensConversation) continue;

      unawaited(notifications.showNotification(
        id: _idFor('node', node.nodeNum),
        title: 'New mesh contact',
        body: '${node.resolvedDisplayName} joined the mesh',
        payload: jsonEncode({'kind': 'mesh_home'}),
      ));
    }
  }

  int _idFor(String kind, int nodeNum) => (kind.hashCode ^ nodeNum) & 0x7fffffff;
}
