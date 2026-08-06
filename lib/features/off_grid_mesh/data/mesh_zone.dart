import 'dart:convert';

/// A team-visible highlighted area on the off-grid mesh map — a danger
/// zone, a search sector, a rally area, an AO boundary. Same broadcast
/// trick as [MeshMarker] (piggybacked on the per-node text-message
/// channel, tagged so it never renders as a chat message) but carries a
/// polygon instead of a single point.
class MeshZone {
  const MeshZone({
    required this.id,
    required this.label,
    required this.points,
    required this.colorValue,
    required this.createdAtMs,
    this.fromNodeNum = 0,
    this.fromDisplayName = 'Me',
  });

  final String id;
  final String label;

  /// Polygon vertices as [latitude, longitude] pairs, in order.
  final List<(double, double)> points;

  /// ARGB color the zone is filled/outlined with, so "danger" (red) reads
  /// differently from "rally point" (green) at a glance.
  final int colorValue;
  final int createdAtMs;

  /// 0 if this zone was drawn by this device.
  final int fromNodeNum;
  final String fromDisplayName;

  bool get mine => fromNodeNum == 0;

  Map<String, Object?> toMap() => {
        'id': id,
        'label': label,
        'points': points.map((p) => [p.$1, p.$2]).toList(),
        'colorValue': colorValue,
        'createdAtMs': createdAtMs,
        'fromNodeNum': fromNodeNum,
        'fromDisplayName': fromDisplayName,
      };

  factory MeshZone.fromMap(Map<Object?, Object?> map) => MeshZone(
        id: map['id'] as String? ?? '',
        label: map['label'] as String? ?? 'Zone',
        points: _decodePoints(map['points']),
        colorValue: map['colorValue'] as int? ?? 0xFFFF9800,
        createdAtMs: map['createdAtMs'] as int? ?? 0,
        fromNodeNum: map['fromNodeNum'] as int? ?? 0,
        fromDisplayName: map['fromDisplayName'] as String? ?? '',
      );

  static List<(double, double)> _decodePoints(Object? raw) {
    if (raw is! List) return const [];
    final points = <(double, double)>[];
    for (final entry in raw) {
      if (entry is! List || entry.length != 2) continue;
      final lat = (entry[0] as num?)?.toDouble();
      final lng = (entry[1] as num?)?.toDouble();
      if (lat == null || lng == null) continue;
      points.add((lat, lng));
    }
    return points;
  }
}

const _tag = 'EDGEZ_ZONE_V1';

/// True if [text] is a zone broadcast payload rather than a normal chat
/// message — keeps zone JSON out of the 1:1 conversation view.
bool isMeshZonePayload(String text) => text.startsWith(_tag);

/// Wire representation — deliberately excludes provenance, same reasoning
/// as [MeshMarker]: who a zone came from is derived from which contact's
/// conversation it arrived in, not trusted from the payload body.
String encodeMeshZone(MeshZone zone) => _tag +
    jsonEncode({
      'id': zone.id,
      'label': zone.label,
      'points': zone.points.map((p) => [p.$1, p.$2]).toList(),
      'colorValue': zone.colorValue,
      'createdAtMs': zone.createdAtMs,
    });

MeshZone? tryDecodeMeshZone(
  String text, {
  required int fromNodeNum,
  required String fromDisplayName,
}) {
  if (!isMeshZonePayload(text)) return null;
  try {
    final raw = jsonDecode(text.substring(_tag.length));
    if (raw is! Map) return null;
    final id = raw['id'] as String?;
    if (id == null || id.isEmpty) return null;
    final points = MeshZone._decodePoints(raw['points']);
    if (points.length < 3) return null;
    return MeshZone(
      id: id,
      label: raw['label'] as String? ?? 'Zone',
      points: points,
      colorValue: raw['colorValue'] as int? ?? 0xFFFF9800,
      createdAtMs: raw['createdAtMs'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      fromNodeNum: fromNodeNum,
      fromDisplayName: fromDisplayName,
    );
  } catch (_) {
    return null;
  }
}
