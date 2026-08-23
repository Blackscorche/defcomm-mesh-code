import 'dart:math' as math;

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/widgets.dart';

/// Web Mercator projection between screen offsets and geographic coordinates
/// for the SDK's native Organic Maps view.
///
/// The native map exposes no tap callback and no screen<->world conversion of
/// its own — it only reports its camera (`onCameraChanged`) and accepts a new
/// one (`setCamera`). That is enough: Organic Maps uses standard Web Mercator
/// at 256px tiles, the same scheme as every slippy map, so the conversion can
/// be done on the Dart side from the camera plus the widget's size. This is
/// what lets markers be dropped by tapping the *offline* map rather than
/// needing a separate network-tile map for interaction.
///
/// Accuracy note: this assumes a north-up 2D camera. Results are meaningless
/// while the map is tilted into 3D/perspective mode, so callers gate
/// interaction on 2D (see `MeshMapView`).
@immutable
class MeshMapProjection {
  const MeshMapProjection({required this.camera, required this.size});

  /// The map's current camera, from `onCameraChanged` / `getCamera()`.
  final EdgezMapCamera camera;

  /// Size of the map widget on screen, in logical pixels.
  final Size size;

  static const double _tileSize = 256;
  static const double _maxLatitude = 85.05112878;

  double get _worldSize => _tileSize * math.pow(2, camera.zoom).toDouble();

  /// Absolute world-pixel X for a longitude at the current zoom.
  double _worldX(double longitude) => (longitude + 180.0) / 360.0 * _worldSize;

  /// Absolute world-pixel Y for a latitude at the current zoom.
  double _worldY(double latitude) {
    final clamped = latitude.clamp(-_maxLatitude, _maxLatitude);
    final rad = clamped * math.pi / 180.0;
    final mercator = math.log(math.tan(math.pi / 4 + rad / 2));
    return (1.0 - mercator / math.pi) / 2.0 * _worldSize;
  }

  /// Screen offset (relative to the map widget) for a geographic point.
  /// Points outside the viewport return offsets outside `size` — callers
  /// should cull them rather than assume they are visible.
  Offset toScreen(double latitude, double longitude) {
    final centerX = _worldX(camera.longitude);
    final centerY = _worldY(camera.latitude);
    return Offset(
      _worldX(longitude) - centerX + size.width / 2,
      _worldY(latitude) - centerY + size.height / 2,
    );
  }

  /// Geographic point under a screen offset (relative to the map widget).
  ({double latitude, double longitude}) toLatLon(Offset screen) {
    final centerX = _worldX(camera.longitude);
    final centerY = _worldY(camera.latitude);
    final worldX = screen.dx - size.width / 2 + centerX;
    final worldY = screen.dy - size.height / 2 + centerY;

    final longitude = worldX / _worldSize * 360.0 - 180.0;
    final mercator = (1.0 - 2.0 * worldY / _worldSize) * math.pi;
    final latitude = (2.0 * math.atan(math.exp(mercator)) - math.pi / 2) * 180.0 / math.pi;

    return (
      latitude: latitude.clamp(-_maxLatitude, _maxLatitude),
      longitude: _normalizeLongitude(longitude),
    );
  }

  /// Whether a geographic point currently falls inside the viewport, with a
  /// margin so markers straddling the edge are still drawn (and clipped by
  /// the Stack) rather than popping in and out.
  bool isVisible(double latitude, double longitude, {double margin = 80}) {
    final offset = toScreen(latitude, longitude);
    return offset.dx >= -margin &&
        offset.dx <= size.width + margin &&
        offset.dy >= -margin &&
        offset.dy <= size.height + margin;
  }

  /// Wraps a longitude into [-180, 180] so panning past the antimeridian does
  /// not produce out-of-range coordinates the SDK's asserts would reject.
  static double _normalizeLongitude(double longitude) {
    var value = (longitude + 180.0) % 360.0;
    if (value < 0) value += 360.0;
    return value - 180.0;
  }
}

/// Great-circle distance in meters between two points (Haversine).
double meshDistanceMeters(
  double lat1,
  double lon1,
  double lat2,
  double lon2,
) {
  const earthRadiusMeters = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return earthRadiusMeters * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}

/// Compass bearing in degrees (0 = north) from one point to another, so a
/// marker can be called out as "340 m NE" the way a tactical map would.
double meshBearingDegrees(
  double lat1,
  double lon1,
  double lat2,
  double lon2,
) {
  final phi1 = lat1 * math.pi / 180;
  final phi2 = lat2 * math.pi / 180;
  final dLambda = (lon2 - lon1) * math.pi / 180;
  final y = math.sin(dLambda) * math.cos(phi2);
  final x = math.cos(phi1) * math.sin(phi2) -
      math.sin(phi1) * math.cos(phi2) * math.cos(dLambda);
  final bearing = math.atan2(y, x) * 180 / math.pi;
  return (bearing + 360) % 360;
}

/// Short human distance: meters under a kilometre, then one decimal of km.
String meshFormatDistance(double meters) {
  if (meters < 1000) return '${meters.round()} m';
  return '${(meters / 1000).toStringAsFixed(1)} km';
}

/// Eight-point compass label for a bearing.
String meshCompassPoint(double bearingDegrees) {
  const points = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  final index = ((bearingDegrees + 22.5) % 360 ~/ 45).toInt();
  return points[index];
}
