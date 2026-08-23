import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';

import 'mesh_marker_store.dart';

/// Marks a mesh text message as a team-wide callout rather than an ordinary
/// 1:1 message, so the receiving end can surface it as an interrupting
/// modal instead of just a chat bubble. Shared between [sendMeshCallout]
/// (sender side) and [MeshNotificationBridge] (receiver side, in
/// mesh_notification_bridge.dart) so both agree on the exact marker.
const String meshCalloutPrefix = '📢 CALLOUT: ';

/// True if [text] is a callout rather than a regular message.
bool isMeshCallout(String text) => text.startsWith(meshCalloutPrefix);

/// Strips the marker back off for display.
String stripMeshCalloutPrefix(String text) =>
    isMeshCallout(text) ? text.substring(meshCalloutPrefix.length) : text;

/// Marks a mesh text message as a distress/SOS alert — same broadcast
/// mechanism as a callout, but tagged separately so the receiving end can
/// treat it as maximum-priority (different modal styling, distinct from an
/// ordinary team callout).
const String meshSosPrefix = '🆘 SOS: ';

bool isMeshSos(String text) => text.startsWith(meshSosPrefix);

String stripMeshSosPrefix(String text) =>
    isMeshSos(text) ? text.substring(meshSosPrefix.length) : text;

/// Sends [text] (already tagged with [meshCalloutPrefix] or [meshSosPrefix])
/// to every currently known mesh contact that can hold a conversation.
///
/// The mesh radio protocol has no single "send to everyone" packet exposed
/// by the SDK — [EdgezMeshSession.sendTextMessage] always targets one node —
/// so this fans the same message out individually. Entirely offline: it's
/// just repeated calls to the same BLE/HaLow send path used for a normal
/// 1:1 message, no network involved.
///
/// Returns the number of team members the message was sent to.
Future<int> _broadcastToTeam(EdgezMeshSession session, String taggedText) async {
  final recipients = session.state.nodes.values
      .where((node) => node.opensConversation)
      .toList(growable: false);
  for (final node in recipients) {
    await session.sendTextMessage(toNode: node.nodeNum, text: taggedText);
  }
  return recipients.length;
}

/// Broadcasts the sender's current position as a map marker alongside a
/// callout or SOS, so recipients see *where* as well as *what*.
///
/// This deliberately reuses the marker pipeline rather than writing
/// coordinates into the alert text: [MeshMarker] excludes provenance from its
/// payload and the receiving side stamps the sender from the transport, so a
/// position that arrives this way cannot be spoofed by the message body.
///
/// Best-effort throughout — an alert that reaches the team without a position
/// is far better than one delayed or dropped while chasing a GPS fix.
Future<void> _pingLocation(
  EdgezMeshSession session,
  MeshMarkerStore? markerStore, {
  required String badge,
  required String? senderName,
  required bool allowRefresh,
}) async {
  if (markerStore == null) return;
  try {
    // Skipped for the kill switch: the radio is about to go dark and waiting
    // on a fresh fix can cost us the transmission entirely.
    if (allowRefresh) await session.refreshSharedLocation();
    final location = await session.sdk.getBestKnownLocation();
    if (location == null) return;
    // Resolved here rather than threaded through every caller — the identity
    // store is backed by shared preferences, so a fresh instance is cheap.
    final name = senderName ??
        await EdgezIdentityStore()
            .getOrCreate()
            .then((i) => i.name)
            .catchError((_) => 'Teammate');
    await markerStore.dropAndBroadcast(
      label: '$badge $name',
      latitude: location.latitude,
      longitude: location.longitude,
    );
  } catch (_) {
    // No fix, no permission, or the radio dropped — the alert still went out.
  }
}

/// Sends a team-wide callout ("fall back to rally point", "contact north
/// ridge", etc.) — see [_broadcastToTeam].
///
/// When [markerStore] is supplied the sender's position is pinged too, tagged
/// with [senderName] so recipients can tell whose pin it is at a glance.
Future<int> sendMeshCallout(
  EdgezMeshSession session,
  String text, {
  MeshMarkerStore? markerStore,
  String? senderName,
}) async {
  final count = await _broadcastToTeam(session, '$meshCalloutPrefix$text');
  await _pingLocation(
    session,
    markerStore,
    badge: '📢',
    senderName: senderName,
    allowRefresh: true,
  );
  return count;
}

/// Sends a distress alert to every mesh contact. [note] is optional context
/// ("pinned down", "medic needed") appended after the default message.
///
/// Callers MUST NOT await this before doing anything that could cut the
/// radio (like flipping Airplane Mode) — fire it and let it race, since a
/// device that's about to go dark may not get a second chance to send.
Future<int> sendMeshSosAlert(
  EdgezMeshSession session, {
  String? note,
  MeshMarkerStore? markerStore,
  String? senderName,
}) {
  final text = (note == null || note.trim().isEmpty)
      ? 'Emergency — kill switch activated, going dark now.'
      : 'Emergency — kill switch activated, going dark now. ${note.trim()}';
  final sent = _broadcastToTeam(session, '$meshSosPrefix$text');
  // Fired alongside, not awaited, and using last-known position only — see
  // [_pingLocation]. Knowing roughly where someone was is the whole point of
  // an SOS, but not at the cost of the SOS itself.
  unawaited(_pingLocation(
    session,
    markerStore,
    badge: '🆘',
    senderName: senderName,
    allowRefresh: false,
  ));
  return sent;
}
