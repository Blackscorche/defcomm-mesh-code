import 'dart:convert';

import 'package:flutter/foundation.dart';

/// A user-dropped point of interest ("meeting place", waypoint, rally
/// point) on the off-grid mesh map.
///
/// The EdgeZ SDK has no native "send a waypoint" call, so a marker is
/// broadcast by piggybacking on the normal per-node text-message channel,
/// tagged so it never gets rendered as an ordinary chat message.
class MeshMarker {
  const MeshMarker({
    required this.id,
    required this.label,
    required this.latitude,
    required this.longitude,
    required this.createdAtMs,
    this.fromNodeNum = 0,
    this.fromDisplayName = 'Me',
  });

  final String id;
  final String label;
  final double latitude;
  final double longitude;
  final int createdAtMs;

  /// 0 if this marker was dropped by this device.
  final int fromNodeNum;
  final String fromDisplayName;

  bool get mine => fromNodeNum == 0;

  /// Full representation used for local persistence (includes provenance).
  Map<String, Object?> toMap() => {
        'id': id,
        'label': label,
        'latitude': latitude,
        'longitude': longitude,
        'createdAtMs': createdAtMs,
        'fromNodeNum': fromNodeNum,
        'fromDisplayName': fromDisplayName,
      };

  factory MeshMarker.fromMap(Map<Object?, Object?> map) => MeshMarker(
        id: map['id'] as String? ?? '',
        label: map['label'] as String? ?? 'Marker',
        latitude: (map['latitude'] as num?)?.toDouble() ?? 0,
        longitude: (map['longitude'] as num?)?.toDouble() ?? 0,
        createdAtMs: map['createdAtMs'] as int? ?? 0,
        fromNodeNum: map['fromNodeNum'] as int? ?? 0,
        fromDisplayName: map['fromDisplayName'] as String? ?? '',
      );
}

const _tag = 'EDGEZ_MARKER_V1';

/// True if [text] is a marker broadcast payload rather than a normal chat
/// message — used to keep marker JSON out of the 1:1 conversation view.
bool isMeshMarkerPayload(String text) => text.startsWith(_tag);

/// Wire representation — deliberately excludes provenance (from-fields):
/// who a marker actually came from is derived from which mesh contact's
/// conversation it arrived in, not trusted from the payload body itself.
String encodeMeshMarker(MeshMarker marker) => _tag +
    jsonEncode({
      'id': marker.id,
      'label': marker.label,
      'latitude': marker.latitude,
      'longitude': marker.longitude,
      'createdAtMs': marker.createdAtMs,
    });

/// Decodes an incoming payload, stamping it with the transport-derived
/// sender identity ([fromNodeNum]/[fromDisplayName]) rather than anything
/// claimed inside the payload.
MeshMarker? tryDecodeMeshMarker(
  String text, {
  required int fromNodeNum,
  required String fromDisplayName,
}) {
  if (!isMeshMarkerPayload(text)) return null;
  try {
    final raw = jsonDecode(text.substring(_tag.length));
    if (raw is! Map) return null;
    final id = raw['id'] as String?;
    if (id == null || id.isEmpty) return null;
    return MeshMarker(
      id: id,
      label: raw['label'] as String? ?? 'Marker',
      latitude: (raw['latitude'] as num?)?.toDouble() ?? 0,
      longitude: (raw['longitude'] as num?)?.toDouble() ?? 0,
      createdAtMs: raw['createdAtMs'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      fromNodeNum: fromNodeNum,
      fromDisplayName: fromDisplayName,
    );
  } catch (_) {
    return null;
  }
}

/// One-shot request to centre the map on a position.
///
/// The notification bridge can surface an SOS/callout from anywhere in the
/// app, including over a screen that owns no map controller. Rather than
/// plumb a controller through the alert path, the bridge publishes a target
/// here and whichever map is currently mounted consumes it.
final ValueNotifier<MeshMapTarget?> meshMapFocus =
    ValueNotifier<MeshMapTarget?>(null);

class MeshMapTarget {
  const MeshMapTarget({
    required this.latitude,
    required this.longitude,
    required this.label,
  });

  final double latitude;
  final double longitude;
  final String label;
}
