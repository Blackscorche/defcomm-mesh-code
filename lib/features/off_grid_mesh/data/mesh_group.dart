import 'dart:convert';

/// A named set of mesh contacts that can be addressed at once.
///
/// The EdgeZ SDK has no group primitive — `sendTextMessage` and
/// `sendVoiceMessage` both target a single node — so a group is an app-side
/// address book entry, and "sending to a group" means fanning the same payload
/// out to each member over the ordinary 1:1 path.
class MeshGroup {
  const MeshGroup({
    required this.id,
    required this.name,
    required this.memberNodeNums,
    required this.createdAtMs,
  });

  factory MeshGroup.fromJson(Map<Object?, Object?> raw) => MeshGroup(
        id: raw['id'] as String? ?? '',
        name: raw['name'] as String? ?? 'Group',
        memberNodeNums: (raw['members'] as List?)
                ?.map((e) => (e as num).toInt())
                .toList(growable: false) ??
            const <int>[],
        createdAtMs: (raw['createdAtMs'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String name;
  final List<int> memberNodeNums;
  final int createdAtMs;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'members': memberNodeNums,
        'createdAtMs': createdAtMs,
      };

  MeshGroup copyWith({String? name, List<int>? memberNodeNums}) => MeshGroup(
        id: id,
        name: name ?? this.name,
        memberNodeNums: memberNodeNums ?? this.memberNodeNums,
        createdAtMs: createdAtMs,
      );
}

const _definitionTag = 'EDGEZ_GROUP_V1';
const _messageTag = 'EDGEZ_GMSG_V1';

/// True if [text] carries a group definition rather than a chat message.
bool isMeshGroupPayload(String text) => text.startsWith(_definitionTag);

/// True if [text] is a message addressed to a group.
bool isMeshGroupMessage(String text) => text.startsWith(_messageTag);

/// Any group control/message traffic — used to keep this JSON out of the 1:1
/// conversation view and out of notifications, the same way markers and zones
/// are filtered.
bool isMeshGroupTraffic(String text) =>
    isMeshGroupPayload(text) || isMeshGroupMessage(text);

/// Shares a group definition so every member sees the same roster.
///
/// Like [MeshMarker] and [MeshZone], the payload carries no claim about who
/// sent it: provenance comes from the conversation the message arrived on.
String encodeMeshGroup(MeshGroup group) =>
    _definitionTag + jsonEncode(group.toJson());

MeshGroup? tryDecodeMeshGroup(String text) {
  if (!isMeshGroupPayload(text)) return null;
  try {
    final raw = jsonDecode(text.substring(_definitionTag.length));
    if (raw is! Map) return null;
    final group = MeshGroup.fromJson(raw.cast<Object?, Object?>());
    if (group.id.isEmpty) return null;
    return group;
  } catch (_) {
    return null;
  }
}

/// A group-addressed text message on the wire.
String encodeMeshGroupMessage({required String groupId, required String text}) =>
    _messageTag + jsonEncode({'g': groupId, 't': text});

/// Decoded group message. [fromNodeNum] is supplied by the caller from the
/// transport, never read from the payload.
class MeshGroupMessage {
  const MeshGroupMessage({
    required this.groupId,
    required this.text,
    required this.fromNodeNum,
    required this.fromDisplayName,
    required this.timestampMs,
  });

  final String groupId;
  final String text;
  final int fromNodeNum;
  final String fromDisplayName;
  final int timestampMs;
}

MeshGroupMessage? tryDecodeMeshGroupMessage(
  String text, {
  required int fromNodeNum,
  required String fromDisplayName,
  required int timestampMs,
}) {
  if (!isMeshGroupMessage(text)) return null;
  try {
    final raw = jsonDecode(text.substring(_messageTag.length));
    if (raw is! Map) return null;
    final groupId = raw['g'] as String?;
    final body = raw['t'] as String?;
    if (groupId == null || groupId.isEmpty || body == null) return null;
    return MeshGroupMessage(
      groupId: groupId,
      text: body,
      fromNodeNum: fromNodeNum,
      fromDisplayName: fromDisplayName,
      timestampMs: timestampMs,
    );
  } catch (_) {
    return null;
  }
}
