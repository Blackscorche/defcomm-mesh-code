import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/foundation.dart';
import 'package:get_storage/get_storage.dart';

import 'mesh_group.dart';

/// Owns mesh groups: local persistence, roster sync between devices, and
/// fan-out of group text and push-to-talk audio.
///
/// Everything here rides the ordinary 1:1 mesh path, because that is all the
/// SDK exposes. "Send to group" is a loop, so delivery is sequential and a
/// large group takes visibly longer to reach its last member than its first.
class MeshGroupStore extends ChangeNotifier {
  MeshGroupStore(this._session, this._box) {
    _restore();
    _session.addListener(_onSessionChanged);
  }

  static const _groupsKey = 'edgez_mesh_groups_v1';
  static const _activeGroupKey = 'edgez_mesh_active_group_v1';

  final EdgezMeshSession _session;
  final GetStorage _box;

  final Map<String, MeshGroup> _groups = {};
  final Map<String, List<MeshGroupMessage>> _threads = {};
  final Set<String> _seenMessageKeys = {};

  List<MeshGroup> get groups {
    final list = _groups.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List.unmodifiable(list);
  }

  List<MeshGroupMessage> messagesFor(String groupId) =>
      List.unmodifiable(_threads[groupId] ?? const []);

  /// The group the operator is currently in. The floating map PTT transmits
  /// here, so it survives restarts — nobody should have to re-pick their team
  /// after the app is killed.
  String? get activeGroupId {
    final id = _box.read(_activeGroupKey);
    return id is String && _groups.containsKey(id) ? id : null;
  }

  MeshGroup? get activeGroup {
    final id = activeGroupId;
    return id == null ? null : _groups[id];
  }

  Future<void> setActiveGroup(String? id) async {
    await _box.write(_activeGroupKey, id);
    notifyListeners();
  }

  /// Who was last heard on a group, and when — drives the "someone is talking"
  /// indicator. Cleared once playback finishes.
  String? get speakingName => _speakingName;
  String? _speakingName;

  /// Members that can actually receive traffic. Relays and sensors are
  /// filtered because the SDK refuses conversation messages to them.
  List<EdgezMeshNode> membersOf(MeshGroup group) => _session.state.sortedNodes
      .where((n) =>
          group.memberNodeNums.contains(n.nodeNum) && n.opensConversation)
      .toList(growable: false);

  void _restore() {
    final raw = _box.read(_groupsKey);
    if (raw is! List) return;
    for (final entry in raw.whereType<Map>()) {
      final group = MeshGroup.fromJson(entry.cast<Object?, Object?>());
      if (group.id.isNotEmpty) _groups[group.id] = group;
    }
  }

  Future<void> _persist() => _box.write(
        _groupsKey,
        _groups.values.map((g) => g.toJson()).toList(),
      );

  /// Watches inbound traffic for group definitions and group messages.
  void _onSessionChanged() {
    var changed = false;
    for (final entry in _session.state.conversations.entries) {
      final fromNodeNum = entry.key;
      final fromName = _session.state.nodes[fromNodeNum]?.resolvedDisplayName ??
          'Mesh contact';
      for (final message in entry.value) {
        if (message.mine) continue;
        final key = message.messageUuid.isNotEmpty
            ? message.messageUuid
            : '$fromNodeNum-${message.timestampMs}-${message.text.hashCode}';
        if (_seenMessageKeys.contains(key)) continue;

        // Voice carries no group tag — `sendVoiceMessage` has no text field —
        // so a transmission is treated as group audio when it comes from a
        // member of the group the operator is currently in.
        if (message.isVoice) {
          _seenMessageKeys.add(key);
          final active = activeGroup;
          if (active != null && active.memberNodeNums.contains(fromNodeNum)) {
            _speakingName = fromName;
            changed = true;
            unawaited(_playInbound(message));
          }
          continue;
        }

        final group = tryDecodeMeshGroup(message.text);
        if (group != null) {
          _seenMessageKeys.add(key);
          // Last definition wins. Rosters are edited rarely and by agreement,
          // so a merge strategy would add complexity without much benefit.
          _groups[group.id] = group;
          unawaited(_persist());
          changed = true;
          continue;
        }

        final groupMessage = tryDecodeMeshGroupMessage(
          message.text,
          fromNodeNum: fromNodeNum,
          fromDisplayName: fromName,
          timestampMs: message.timestampMs,
        );
        if (groupMessage != null) {
          _seenMessageKeys.add(key);
          // Messages for an unknown group are kept: the definition may simply
          // not have arrived yet, and dropping them would lose traffic.
          (_threads[groupMessage.groupId] ??= []).add(groupMessage);
          changed = true;
        }
      }
    }
    if (changed) notifyListeners();
  }

  /// Plays inbound group audio straight away — a walkie-talkie that needs a tap
  /// to hear the message isn't a walkie-talkie — then clears the speaker
  /// indicator.
  Future<void> _playInbound(EdgezConversationMessage message) async {
    try {
      await _session.playVoiceMessage(message);
    } catch (_) {
      // Codec or playback failure; the indicator still needs clearing.
    }
    _speakingName = null;
    notifyListeners();
  }

  Future<MeshGroup> createGroup({
    required String name,
    required List<int> memberNodeNums,
  }) async {
    final group = MeshGroup(
      id: 'g${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      memberNodeNums: memberNodeNums,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _groups[group.id] = group;
    await _persist();
    notifyListeners();
    await broadcastDefinition(group);
    return group;
  }

  Future<void> updateGroup(MeshGroup group) async {
    _groups[group.id] = group;
    await _persist();
    notifyListeners();
    await broadcastDefinition(group);
  }

  Future<void> deleteGroup(String id) async {
    _groups.remove(id);
    _threads.remove(id);
    await _persist();
    notifyListeners();
  }

  /// Tells every member what the group looks like, so the roster converges
  /// without a server.
  Future<void> broadcastDefinition(MeshGroup group) async {
    final payload = encodeMeshGroup(group);
    for (final node in membersOf(group)) {
      unawaited(_session.sendTextMessage(toNode: node.nodeNum, text: payload));
    }
  }

  /// Sends [text] to every member, and records it locally so the sender sees
  /// their own message in the thread (group traffic is filtered out of the
  /// 1:1 views, so it would otherwise vanish).
  Future<int> sendGroupText(MeshGroup group, String text) async {
    final payload = encodeMeshGroupMessage(groupId: group.id, text: text);
    final members = membersOf(group);
    for (final node in members) {
      await _session.sendTextMessage(toNode: node.nodeNum, text: payload);
    }
    (_threads[group.id] ??= []).add(MeshGroupMessage(
      groupId: group.id,
      text: text,
      fromNodeNum: 0,
      fromDisplayName: 'You',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
    notifyListeners();
    return members.length;
  }

  /// Starts push-to-talk capture. Returns false when the microphone is
  /// unavailable, so the UI can avoid showing a recording state that isn't.
  Future<bool> startPushToTalk() => _session.startVoiceMessage();

  Future<void> cancelPushToTalk() => _session.cancelVoiceMessage();

  /// Stops capture and sends the *same* recording to each member.
  ///
  /// [EdgezMeshSession.finishVoiceMessage] cannot be used per member: it stops
  /// the recorder itself, so the second call would find nothing to send. The
  /// recorder is stopped once here and the bytes reused.
  Future<int> finishPushToTalk(MeshGroup group) async {
    final recording = await _session.sdk.stopVoiceRecording();
    if (recording == null || recording.bytes.isEmpty) return 0;
    final members = membersOf(group);
    for (final node in members) {
      await _session.sendVoiceMessage(
        toNode: node.nodeNum,
        bytes: recording.bytes,
        durationMs: recording.durationMs,
        codec: recording.codec,
      );
    }
    return members.length;
  }

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    super.dispose();
  }
}
