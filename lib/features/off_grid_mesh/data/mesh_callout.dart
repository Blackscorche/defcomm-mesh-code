import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';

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

/// Sends a team-wide callout ("fall back to rally point", "contact north
/// ridge", etc.) — see [_broadcastToTeam].
Future<int> sendMeshCallout(EdgezMeshSession session, String text) =>
    _broadcastToTeam(session, '$meshCalloutPrefix$text');

/// Sends a distress alert to every mesh contact. [note] is optional context
/// ("pinned down", "medic needed") appended after the default message.
///
/// Callers MUST NOT await this before doing anything that could cut the
/// radio (like flipping Airplane Mode) — fire it and let it race, since a
/// device that's about to go dark may not get a second chance to send.
Future<int> sendMeshSosAlert(EdgezMeshSession session, {String? note}) {
  final text = (note == null || note.trim().isEmpty)
      ? 'Emergency — kill switch activated, going dark now.'
      : 'Emergency — kill switch activated, going dark now. ${note.trim()}';
  return _broadcastToTeam(session, '$meshSosPrefix$text');
}
