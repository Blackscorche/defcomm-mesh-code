import 'dart:async';
import 'dart:math' as math;

import 'package:off_grid_mesh/features/off_grid_mesh/support/mesh_map_projection.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// One thing drawn on top of the map: a dropped marker, a teammate, or you.
@immutable
class MeshMapAnnotation {
  const MeshMapAnnotation({
    required this.id,
    required this.label,
    required this.latitude,
    required this.longitude,
    required this.color,
    required this.icon,
    this.mine = false,
    this.onTap,
  });

  final String id;
  final String label;
  final double latitude;
  final double longitude;
  final Color color;
  final IconData icon;
  final bool mine;
  final VoidCallback? onTap;
}

/// A highlighted area drawn over the map (danger zone, search sector, …).
@immutable
class MeshMapPolygon {
  const MeshMapPolygon({
    required this.id,
    required this.label,
    required this.points,
    required this.color,
  });

  final String id;
  final String label;

  /// Vertices as (latitude, longitude) pairs, in order.
  final List<(double, double)> points;
  final Color color;
}

/// Transparent interaction + annotation layer over the native Organic Maps
/// view: tap to mark, long-press to measure, and Call-of-Duty-style pins that
/// stay pinned to the world, show live distance, and clamp to the screen edge
/// with a direction arrow when the point is off-screen.
///
/// ## Why this exists
/// The native map draws the basemap but exposes no tap callback and no
/// screen<->world conversion, so every Flutter-side annotation is projected
/// here with [MeshMapProjection].
///
/// ## Why it tracks drags itself
/// The native view only emits `mapCameraChanged` on `ACTION_UP`/`ACTION_CANCEL`
/// (see `EdgezOrganicMapView.createMap`), never mid-gesture. Redrawing purely
/// from that camera means the overlay sits still while the basemap slides
/// under it, then snaps on release — which reads as annotations drifting and
/// "scattering". So raw pointer movement is observed through a [Listener]
/// (passive: it never consumes the gesture, so native pan/pinch/double-tap
/// zoom still work) and applied as a live pixel offset, then reconciled when
/// the real camera finally arrives. Pinch is not compensated — scale cannot be
/// derived from pointer deltas reliably — so the overlay hides during
/// multi-touch instead of rendering at the wrong scale.
class MeshMapInteractionLayer extends StatefulWidget {
  const MeshMapInteractionLayer({
    super.key,
    required this.camera,
    required this.selfPosition,
    required this.annotations,
    required this.measureTarget,
    required this.markMode,
    this.polygons = const [],
    this.drawingPoints = const [],
    required this.onTap,
    required this.onLongPress,
    required this.onClearMeasure,
    required this.onRequestCameraSync,
    this.onDoubleTap,
  });

  final EdgezMapCamera? camera;
  final EdgezLocation? selfPosition;
  final List<MeshMapAnnotation> annotations;
  final ({double latitude, double longitude})? measureTarget;

  /// Highlighted zones already saved/received.
  final List<MeshMapPolygon> polygons;

  /// Vertices of the zone currently being outlined, as (lat, lon).
  final List<(double, double)> drawingPoints;

  /// When true the next tap picks a place instead of being ignored, and the
  /// map shows a "select a place" affordance.
  final bool markMode;

  final void Function(Offset localPosition, Size size) onTap;
  final void Function(Offset localPosition, Size size) onLongPress;
  final VoidCallback onClearMeasure;

  /// Asks the host to re-read `controller.getCamera()`. Called after gestures
  /// settle, because a fling keeps moving after the finger is already up.
  final VoidCallback onRequestCameraSync;

  final VoidCallback? onDoubleTap;

  @override
  State<MeshMapInteractionLayer> createState() => _MeshMapInteractionLayerState();
}

class _MeshMapInteractionLayerState extends State<MeshMapInteractionLayer> {
  /// Live pixel compensation for the in-progress drag, cleared once a fresh
  /// camera lands.
  Offset _dragOffset = Offset.zero;
  Offset? _lastPointerPosition;
  int _activePointers = 0;
  Timer? _resyncTimer;

  /// Suppresses the tap that ends a drag or pinch, so panning the map does not
  /// also drop a marker.
  bool _gestureWasMove = false;

  @override
  void didUpdateWidget(MeshMapInteractionLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A new camera means the native side has caught up with the gesture, so
    // the manual compensation is no longer needed.
    if (widget.camera != oldWidget.camera && _activePointers == 0) {
      _dragOffset = Offset.zero;
    }
  }

  @override
  void dispose() {
    _resyncTimer?.cancel();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    _activePointers++;
    _lastPointerPosition = event.localPosition;
    _gestureWasMove = false;
    _resyncTimer?.cancel();
  }

  void _onPointerMove(PointerMoveEvent event) {
    final last = _lastPointerPosition;
    _lastPointerPosition = event.localPosition;
    if (last == null) return;
    final delta = event.localPosition - last;
    // Ignore sub-pixel jitter so a slightly-shaky tap is still a tap.
    if (delta.distance > 1.5) _gestureWasMove = true;
    if (_activePointers != 1) return; // pinch: overlay is hidden anyway
    setState(() => _dragOffset += delta);
  }

  void _onPointerUp(PointerEvent event) {
    _activePointers = math.max(0, _activePointers - 1);
    if (_activePointers > 0) return;
    _lastPointerPosition = null;
    // The native camera event is delayed, and a fling keeps moving after
    // release, so poll for a short while until it settles.
    _resyncTimer?.cancel();
    var ticks = 0;
    _resyncTimer = Timer.periodic(const Duration(milliseconds: 120), (timer) {
      ticks++;
      widget.onRequestCameraSync();
      if (ticks >= 12) timer.cancel();
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final camera = widget.camera;
        final projection =
            camera == null ? null : MeshMapProjection(camera: camera, size: size);
        // Scale cannot be compensated from pointer deltas, so rather than draw
        // annotations at a wrong scale, drop them for the duration of a pinch.
        final pinching = _activePointers > 1;

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerUp,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapUp: (details) {
              if (_gestureWasMove) return;
              widget.onTap(details.localPosition, size);
            },
            // Long-press collapses the side panels for a full-bleed map.
            onLongPressStart: (details) {
              if (_gestureWasMove) return;
              widget.onLongPress(details.localPosition, size);
            },
            // Everything is clipped to the map's own box so a line or a pin
            // near the edge can never paint over the sidebars or the nav bar.
            child: ClipRect(
              child: SizedBox.expand(
                child: (projection == null || pinching)
                    ? const SizedBox.shrink()
                    : _buildAnnotations(projection, size),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildAnnotations(MeshMapProjection projection, Size size) {
    final self = widget.selfPosition;
    final target = widget.measureTarget;
    final showLine = self != null && target != null;

    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        if (widget.polygons.isNotEmpty || widget.drawingPoints.isNotEmpty)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _ZonePainter(
                  polygons: widget.polygons,
                  drawingPoints: widget.drawingPoints,
                  projection: projection,
                  offset: _dragOffset,
                ),
              ),
            ),
          ),
        for (final polygon in widget.polygons)
          _buildZoneLabel(projection, size, polygon),
        if (showLine)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _RangeLinePainter(
                  start: projection.toScreen(self.latitude, self.longitude) + _dragOffset,
                  end: projection.toScreen(target.latitude, target.longitude) + _dragOffset,
                ),
              ),
            ),
          ),
        for (final annotation in widget.annotations)
          _buildPin(projection, size, annotation),
        if (showLine) _buildRangeCallout(projection, size, self, target),
        if (widget.markMode)
          Positioned(
            left: 0,
            right: 0,
            top: 12,
            child: IgnorePointer(child: _buildMarkModeBanner()),
          ),
      ],
    );
  }

  /// Zone name, pinned at the polygon's centroid so a highlighted area is
  /// identifiable without tapping it.
  Widget _buildZoneLabel(
    MeshMapProjection projection,
    Size size,
    MeshMapPolygon polygon,
  ) {
    if (polygon.points.isEmpty) return const SizedBox.shrink();
    var sumLat = 0.0;
    var sumLon = 0.0;
    for (final point in polygon.points) {
      sumLat += point.$1;
      sumLon += point.$2;
    }
    final centroid = projection.toScreen(
          sumLat / polygon.points.length,
          sumLon / polygon.points.length,
        ) +
        _dragOffset;
    if (centroid.dx < -60 ||
        centroid.dx > size.width + 60 ||
        centroid.dy < -30 ||
        centroid.dy > size.height + 30) {
      return const SizedBox.shrink();
    }
    return Positioned(
      left: centroid.dx - 70,
      top: centroid.dy - 10,
      width: 140,
      child: IgnorePointer(
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              polygon.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.poppins(
                color: polygon.color,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMarkModeBanner() {
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.amberAccent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.touch_app, size: 16, color: Colors.black87),
            const SizedBox(width: 6),
            Text(
              'Select a place to mark',
              style: GoogleFonts.poppins(
                color: Colors.black87,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A single pin. On-screen it sits exactly on its coordinates; off-screen it
  /// is clamped to the border with an arrow pointing the way, so a teammate or
  /// objective outside the current view is still findable — the behaviour the
  /// CoD map ping has.
  Widget _buildPin(
    MeshMapProjection projection,
    Size size,
    MeshMapAnnotation annotation,
  ) {
    final raw = projection.toScreen(annotation.latitude, annotation.longitude) + _dragOffset;
    const inset = 26.0;
    final onScreen = raw.dx >= inset &&
        raw.dx <= size.width - inset &&
        raw.dy >= inset &&
        raw.dy <= size.height - inset;

    final self = widget.selfPosition;
    final distanceLabel = self == null
        ? null
        : meshFormatDistance(meshDistanceMeters(
            self.latitude,
            self.longitude,
            annotation.latitude,
            annotation.longitude,
          ));

    if (onScreen) {
      return Positioned(
        left: raw.dx - 70,
        top: raw.dy - 46,
        width: 140,
        child: GestureDetector(
          onTap: annotation.onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                annotation.icon,
                color: annotation.color,
                size: 28,
                shadows: const [Shadow(color: Colors.black87, blurRadius: 4)],
              ),
              const SizedBox(height: 2),
              _pinLabel(annotation, distanceLabel),
            ],
          ),
        ),
      );
    }

    // Off-screen: clamp into the viewport and rotate an arrow toward it.
    final center = Offset(size.width / 2, size.height / 2);
    final clamped = Offset(
      raw.dx.clamp(inset, size.width - inset),
      raw.dy.clamp(inset, size.height - inset),
    );
    final direction = raw - center;
    final angle = math.atan2(direction.dy, direction.dx);

    return Positioned(
      left: clamped.dx - 60,
      top: clamped.dy - 22,
      width: 120,
      child: GestureDetector(
        onTap: annotation.onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Transform.rotate(
              angle: angle + math.pi / 2,
              child: Icon(
                Icons.navigation,
                color: annotation.color.withValues(alpha: 0.85),
                size: 22,
                shadows: const [Shadow(color: Colors.black87, blurRadius: 4)],
              ),
            ),
            if (distanceLabel != null)
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  distanceLabel,
                  style: GoogleFonts.poppins(color: annotation.color, fontSize: 9),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pinLabel(MeshMapAnnotation annotation, String? distanceLabel) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: annotation.color.withValues(alpha: 0.6)),
      ),
      child: Text(
        distanceLabel == null
            ? annotation.label
            : '${annotation.label} · $distanceLabel',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: GoogleFonts.poppins(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildRangeCallout(
    MeshMapProjection projection,
    Size size,
    EdgezLocation self,
    ({double latitude, double longitude}) target,
  ) {
    final start = projection.toScreen(self.latitude, self.longitude) + _dragOffset;
    final end = projection.toScreen(target.latitude, target.longitude) + _dragOffset;
    final midpoint = Offset((start.dx + end.dx) / 2, (start.dy + end.dy) / 2);
    final meters = meshDistanceMeters(
      self.latitude,
      self.longitude,
      target.latitude,
      target.longitude,
    );
    final bearing = meshBearingDegrees(
      self.latitude,
      self.longitude,
      target.latitude,
      target.longitude,
    );

    // Keep the callout inside the map even when the midpoint is off-screen.
    final left =
        (midpoint.dx - 70).clamp(4.0, math.max(4.0, size.width - 144)).toDouble();
    final top =
        (midpoint.dy - 16).clamp(4.0, math.max(4.0, size.height - 40)).toDouble();

    return Positioned(
      left: left,
      top: top,
      width: 140,
      child: Center(
        child: GestureDetector(
          onTap: widget.onClearMeasure,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF10160A).withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.amberAccent),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${meshFormatDistance(meters)} ${meshCompassPoint(bearing)}',
                  style: GoogleFonts.poppins(
                    color: Colors.amberAccent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.close, size: 12, color: Colors.amberAccent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Fills and outlines highlighted zones, plus the polygon being drawn.
class _ZonePainter extends CustomPainter {
  const _ZonePainter({
    required this.polygons,
    required this.drawingPoints,
    required this.projection,
    required this.offset,
  });

  final List<MeshMapPolygon> polygons;
  final List<(double, double)> drawingPoints;
  final MeshMapProjection projection;
  final Offset offset;

  @override
  void paint(Canvas canvas, Size size) {
    for (final polygon in polygons) {
      if (polygon.points.length < 3) continue;
      _drawPolygon(
        canvas,
        polygon.points,
        fill: polygon.color.withValues(alpha: 0.22),
        stroke: polygon.color,
        closed: true,
      );
    }

    if (drawingPoints.isNotEmpty) {
      if (drawingPoints.length >= 2) {
        _drawPolygon(
          canvas,
          drawingPoints,
          fill: Colors.cyanAccent.withValues(alpha: 0.18),
          stroke: Colors.cyanAccent,
          closed: drawingPoints.length >= 3,
        );
      }
      // Vertex handles, so each placed corner is visible while outlining.
      final handle = Paint()..color = Colors.cyanAccent;
      final handleRing = Paint()
        ..color = Colors.black87
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      for (final point in drawingPoints) {
        final screen = projection.toScreen(point.$1, point.$2) + offset;
        canvas.drawCircle(screen, 5, handle);
        canvas.drawCircle(screen, 5, handleRing);
      }
    }
  }

  void _drawPolygon(
    Canvas canvas,
    List<(double, double)> points, {
    required Color fill,
    required Color stroke,
    required bool closed,
  }) {
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final screen = projection.toScreen(points[i].$1, points[i].$2) + offset;
      if (i == 0) {
        path.moveTo(screen.dx, screen.dy);
      } else {
        path.lineTo(screen.dx, screen.dy);
      }
    }
    if (closed) path.close();
    if (closed) canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(
      path,
      Paint()
        ..color = stroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
  }

  @override
  bool shouldRepaint(_ZonePainter oldDelegate) =>
      oldDelegate.polygons != polygons ||
      oldDelegate.drawingPoints != drawingPoints ||
      oldDelegate.offset != offset ||
      oldDelegate.projection.camera != projection.camera;
}

/// Dashed line between two screen points, drawn manually because Flutter's
/// Canvas has no dashed-stroke primitive.
class _RangeLinePainter extends CustomPainter {
  const _RangeLinePainter({required this.start, required this.end});

  final Offset start;
  final Offset end;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.amberAccent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;

    const dashLength = 12.0;
    const gapLength = 8.0;
    final delta = end - start;
    final total = delta.distance;
    if (total == 0 || !total.isFinite) return;
    final step = delta / total;

    var travelled = 0.0;
    while (travelled < total) {
      final segmentEnd = math.min(travelled + dashLength, total);
      canvas.drawLine(start + step * travelled, start + step * segmentEnd, paint);
      travelled = segmentEnd + gapLength;
    }

    canvas.drawCircle(
      end,
      6,
      Paint()
        ..color = Colors.amberAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_RangeLinePainter oldDelegate) =>
      oldDelegate.start != start || oldDelegate.end != end;
}
