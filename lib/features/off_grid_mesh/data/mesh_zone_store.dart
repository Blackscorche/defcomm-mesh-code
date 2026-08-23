import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/foundation.dart';
import 'package:get_storage/get_storage.dart';

import 'mesh_zone.dart';

/// Tracks highlighted mesh zones (danger areas, search sectors, rally
/// areas): keeps a local list, persists it, broadcasts new local zones to
/// every currently-known contact, and ingests zones other contacts
/// broadcast to us — all piggybacked on the SDK's normal per-node
/// text-message channel, mirroring [MeshMarkerStore]'s approach since
/// there's no native "send a shape" call either.
class MeshZoneStore extends ChangeNotifier {
  MeshZoneStore(this._session, this._box) {
    _restore();
    _session.addListener(_onSessionChanged);
  }

  final EdgezMeshSession _session;
  final GetStorage _box;
  static const _storageKey = 'edgez_mesh_zones_v1';

  final Map<String, MeshZone> _zones = {};
  final Set<String> _seenMessageUuids = {};

  List<MeshZone> get zones {
    final sorted = _zones.values.toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List<MeshZone>.unmodifiable(sorted);
  }

  void _restore() {
    try {
      final raw = _box.read(_storageKey);
      if (raw is! List) return;
      for (final entry in raw) {
        if (entry is! Map) continue;
        final zone = MeshZone.fromMap(entry.cast<Object?, Object?>());
        if (zone.id.isNotEmpty && zone.points.length >= 3) _zones[zone.id] = zone;
      }
    } catch (e) {
      debugPrint('MeshZoneStore: restore failed, starting fresh: $e');
    }
  }

  Future<void> _persist() async {
    try {
      await _box.write(
        _storageKey,
        _zones.values.map((z) => z.toMap()).toList(growable: false),
      );
    } catch (e) {
      debugPrint('MeshZoneStore: persist failed: $e');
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

        final zone = tryDecodeMeshZone(
          message.text,
          fromNodeNum: fromNodeNum,
          fromDisplayName: fromDisplayName,
        );
        if (zone == null || _zones.containsKey(zone.id)) continue;
        _zones[zone.id] = zone;
        changed = true;
      }
    }
    if (changed) {
      unawaited(_persist());
      notifyListeners();
    }
  }

  /// Saves a new zone locally and broadcasts it to every currently-known
  /// contact that can hold a conversation.
  Future<MeshZone> drawAndBroadcast({
    required String label,
    required List<(double, double)> points,
    required int colorValue,
  }) async {
    final zone = MeshZone(
      id: 'z${DateTime.now().microsecondsSinceEpoch}',
      label: label,
      points: points,
      colorValue: colorValue,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _zones[zone.id] = zone;
    unawaited(_persist());
    notifyListeners();

    final payload = encodeMeshZone(zone);
    for (final node in _session.state.sortedNodes) {
      if (!node.opensConversation) continue;
      unawaited(_session.sendTextMessage(toNode: node.nodeNum, text: payload));
    }
    return zone;
  }

  void removeZone(String id) {
    if (_zones.remove(id) == null) return;
    unawaited(_persist());
    notifyListeners();
  }

  /// Clears every zone from this device only — like [removeZone], this does
  /// not propagate to teammates (individual deletes don't sync today either;
  /// see [removeZone]).
  void clearAll() {
    if (_zones.isEmpty) return;
    _zones.clear();
    unawaited(_persist());
    notifyListeners();
  }

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    super.dispose();
  }
}
