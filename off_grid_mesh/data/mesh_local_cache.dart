import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/foundation.dart';
import 'package:get_storage/get_storage.dart';

/// Persists EdgeZ mesh nodes/conversations/join-settings to [GetStorage] so
/// off-grid chat history survives an app restart, the same way
/// `offline_prefetch_service.dart` caches the online chat history.
///
/// The SDK's own session state (`EdgezMeshSession`) is intentionally
/// in-memory only, so this class owns serialization on top of it.
class MeshLocalCache {
  MeshLocalCache(this._box);

  final GetStorage _box;

  static const _nodesKey = 'edgez_cached_nodes_v1';
  static const _conversationsKey = 'edgez_cached_conversations_v1';
  static const _settingsKey = 'edgez_mesh_settings_v1';

  /// Loads whatever was cached last session into [session]. Safe to call
  /// once, right after the session is created.
  void restoreInto(EdgezMeshSession session) {
    try {
      final nodes = <int, EdgezMeshNode>{};
      final rawNodes = _box.read(_nodesKey);
      if (rawNodes is List) {
        for (final entry in rawNodes) {
          if (entry is! Map) continue;
          final node = EdgezMeshNode.fromMap(entry.cast<Object?, Object?>());
          nodes[node.nodeNum] = node;
        }
      }

      final conversations = <int, List<EdgezConversationMessage>>{};
      final rawConversations = _box.read(_conversationsKey);
      if (rawConversations is List) {
        for (final entry in rawConversations) {
          if (entry is! Map) continue;
          final nodeNum = entry['nodeNum'] as int? ?? 0;
          final rawMessages = entry['messages'];
          if (nodeNum == 0 || rawMessages is! List) continue;
          final messages = rawMessages
              .whereType<Map>()
              .map(
                (m) => EdgezConversationMessage.fromMap(
                  m.cast<Object?, Object?>(),
                ),
              )
              .toList();
          if (messages.isNotEmpty) conversations[nodeNum] = messages;
        }
      }

      if (nodes.isNotEmpty || conversations.isNotEmpty) {
        session.restoreCachedMeshData(
          nodes: nodes,
          conversations: conversations,
        );
      }
    } catch (e) {
      debugPrint('MeshLocalCache: restore failed, starting fresh: $e');
    }
  }

  /// Snapshots the current session state to disk. Cheap enough to call after
  /// every relevant change — worst case is a small JSON write.
  Future<void> persist(EdgezMeshState state) async {
    try {
      await _box.write(
        _nodesKey,
        state.nodes.values.map(_nodeToMap).toList(growable: false),
      );
      await _box.write(
        _conversationsKey,
        state.conversations.entries
            .map(
              (e) => {
                'nodeNum': e.key,
                'messages': e.value.map(_messageToMap).toList(growable: false),
              },
            )
            .toList(growable: false),
      );
    } catch (e) {
      debugPrint('MeshLocalCache: persist failed: $e');
    }
  }

  Map<String, Object?> _nodeToMap(EdgezMeshNode node) => {
        'nodeNum': node.nodeNum,
        'userUuid': node.userUuid,
        'displayName': node.displayName,
        'route': node.route,
        'lastSeenMs': node.lastSeenMs,
        'marker': node.marker,
        'publicKey': node.publicKey,
        'latitude': node.latitude,
        'longitude': node.longitude,
        'deviceType': node.deviceType,
        'geoFenceName': node.geoFenceName,
        'geoIndex': node.geoIndex,
        'sleeping': node.sleeping,
      };

  Map<String, Object?> _messageToMap(EdgezConversationMessage message) => {
        'nodeNum': message.nodeNum,
        'text': message.text,
        'mine': message.mine,
        'timestampMs': message.timestampMs,
        'messageUuid': message.messageUuid,
        'status': message.status,
        'voiceBytes': message.voiceBytes,
        'voiceCodec': message.voiceCodec,
        'durationMs': message.durationMs,
      };

  /// Mesh join settings (country/mesh id/passphrase/max hop) — separate from
  /// the live node/conversation cache above, entered once via the settings
  /// sheet and reused on every reconnect.
  MeshJoinSettings? readSettings() {
    final raw = _box.read(_settingsKey);
    if (raw is! Map) return null;
    return MeshJoinSettings(
      countryCode: raw['countryCode'] as String? ?? '',
      meshId: raw['meshId'] as String? ?? '',
      passphrase: raw['passphrase'] as String? ?? '',
      maxHop: raw['maxHop'] as int? ?? 3,
    );
  }

  Future<void> writeSettings(MeshJoinSettings settings) {
    return _box.write(_settingsKey, {
      'countryCode': settings.countryCode,
      'meshId': settings.meshId,
      'passphrase': settings.passphrase,
      'maxHop': settings.maxHop,
    });
  }
}

class MeshJoinSettings {
  const MeshJoinSettings({
    required this.countryCode,
    required this.meshId,
    required this.passphrase,
    required this.maxHop,
  });

  final String countryCode;
  final String meshId;
  final String passphrase;
  final int maxHop;
}
