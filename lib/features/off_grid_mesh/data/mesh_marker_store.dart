import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/foundation.dart';
import 'package:get_storage/get_storage.dart';

import 'mesh_marker.dart';

/// Tracks dropped mesh markers ("meeting place"/waypoint pins): keeps a
/// local list, persists it, broadcasts new local markers to every
/// currently-known contact, and ingests markers other contacts broadcast to
/// us — all piggybacked on the SDK's normal per-node text-message channel
/// since there's no native "send a waypoint" call.
class MeshMarkerStore extends ChangeNotifier {
  MeshMarkerStore(this._session, this._box) {
    _restore();
    _session.addListener(_onSessionChanged);
  }

  final EdgezMeshSession _session;
  final GetStorage _box;
  static const _storageKey = 'edgez_mesh_markers_v1';

  final Map<String, MeshMarker> _markers = {};
  final Set<String> _seenMessageUuids = {};

  List<MeshMarker> get markers {
    final sorted = _markers.values.toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List<MeshMarker>.unmodifiable(sorted);
  }

  void _restore() {
    try {
      final raw = _box.read(_storageKey);
      if (raw is! List) return;
      for (final entry in raw) {
        if (entry is! Map) continue;
        final marker = MeshMarker.fromMap(entry.cast<Object?, Object?>());
        if (marker.id.isNotEmpty) _markers[marker.id] = marker;
      }
    } catch (e) {
      debugPrint('MeshMarkerStore: restore failed, starting fresh: $e');
    }
  }

  Future<void> _persist() async {
    try {
      await _box.write(
        _storageKey,
        _markers.values.map((m) => m.toMap()).toList(growable: false),
      );
    } catch (e) {
      debugPrint('MeshMarkerStore: persist failed: $e');
    }
  }

  void _onSessionChanged() {
    var changed = false;
    for (final entry in _session.state.conversations.entries) {
      final fromNodeNum = entry.key;
      final fromDisplayName =
          _session.state.nodes[fromNodeNum]?.resolvedDisplayName ?? 'Unknown contact';
      for (final message in entry.value) {
        if (message.mine) continue;
        final dedupeKey = message.messageUuid.isNotEmpty
            ? message.messageUuid
            : '$fromNodeNum-${message.timestampMs}-${message.text.hashCode}';
        if (_seenMessageUuids.contains(dedupeKey)) continue;
        _seenMessageUuids.add(dedupeKey);

        final marker = tryDecodeMeshMarker(
          message.text,
          fromNodeNum: fromNodeNum,
          fromDisplayName: fromDisplayName,
        );
        if (marker == null || _markers.containsKey(marker.id)) continue;
        _markers[marker.id] = marker;
        changed = true;
      }
    }
    if (changed) {
      unawaited(_persist());
      notifyListeners();
    }
  }

  /// Drops a new marker at [latitude]/[longitude], saves it locally, and
  /// broadcasts it to every currently-known contact that can hold a
  /// conversation.
  Future<MeshMarker> dropAndBroadcast({
    required String label,
    required double latitude,
    required double longitude,
  }) async {
    final marker = MeshMarker(
      id: 'm${DateTime.now().microsecondsSinceEpoch}',
      label: label,
      latitude: latitude,
      longitude: longitude,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _markers[marker.id] = marker;
    unawaited(_persist());
    notifyListeners();

    final payload = encodeMeshMarker(marker);
    for (final node in _session.state.sortedNodes) {
      if (!node.opensConversation) continue;
      unawaited(_session.sendTextMessage(toNode: node.nodeNum, text: payload));
    }
    return marker;
  }

  void removeMarker(String id) {
    if (_markers.remove(id) == null) return;
    unawaited(_persist());
    notifyListeners();
  }

  /// Clears every marker from this device only — like [removeMarker], this
  /// does not propagate to teammates (individual deletes don't sync today
  /// either; see [removeMarker]).
  void clearAll() {
    if (_markers.isEmpty) return;
    _markers.clear();
    unawaited(_persist());
    notifyListeners();
  }

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    super.dispose();
  }
}
