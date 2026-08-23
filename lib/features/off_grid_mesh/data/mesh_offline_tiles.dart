import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:get_storage/get_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Which base map a tile belongs to. Satellite and street tiles are different
/// images for the same coordinates, so they are stored — and downloaded —
/// separately.
enum MeshMapStyle {
  satellite,
  street;

  String get id => this == MeshMapStyle.satellite ? 'satellite' : 'street';

  String get label =>
      this == MeshMapStyle.satellite ? 'Satellite' : 'Street map';

  /// Note the axis order differs between providers: Esri serves `{z}/{y}/{x}`
  /// while OSM serves `{z}/{x}/{y}`. Getting this wrong silently downloads
  /// the wrong part of the world, so both live in one place.
  String tileUrl(int z, int x, int y) => this == MeshMapStyle.satellite
      ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/$z/$y/$x'
      : 'https://tile.openstreetmap.org/$z/$x/$y.png';
}

/// A downloaded area, kept so the user can see what is available offline and
/// reclaim the space later.
class MeshOfflineRegion {
  const MeshOfflineRegion({
    required this.id,
    required this.name,
    required this.styleId,
    required this.minLat,
    required this.maxLat,
    required this.minLon,
    required this.maxLon,
    required this.minZoom,
    required this.maxZoom,
    required this.tileCount,
    required this.bytes,
    required this.createdAtMs,
  });

  factory MeshOfflineRegion.fromJson(Map<Object?, Object?> raw) =>
      MeshOfflineRegion(
        id: raw['id'] as String? ?? '',
        name: raw['name'] as String? ?? 'Region',
        styleId: raw['styleId'] as String? ?? 'street',
        minLat: (raw['minLat'] as num?)?.toDouble() ?? 0,
        maxLat: (raw['maxLat'] as num?)?.toDouble() ?? 0,
        minLon: (raw['minLon'] as num?)?.toDouble() ?? 0,
        maxLon: (raw['maxLon'] as num?)?.toDouble() ?? 0,
        minZoom: (raw['minZoom'] as num?)?.toInt() ?? 12,
        maxZoom: (raw['maxZoom'] as num?)?.toInt() ?? 16,
        tileCount: (raw['tileCount'] as num?)?.toInt() ?? 0,
        bytes: (raw['bytes'] as num?)?.toInt() ?? 0,
        createdAtMs: (raw['createdAtMs'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String name;
  final String styleId;
  final double minLat;
  final double maxLat;
  final double minLon;
  final double maxLon;
  final int minZoom;
  final int maxZoom;
  final int tileCount;
  final int bytes;
  final int createdAtMs;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'styleId': styleId,
        'minLat': minLat,
        'maxLat': maxLat,
        'minLon': minLon,
        'maxLon': maxLon,
        'minZoom': minZoom,
        'maxZoom': maxZoom,
        'tileCount': tileCount,
        'bytes': bytes,
        'createdAtMs': createdAtMs,
      };
}

/// Progress of an in-flight region download.
class MeshTileDownloadProgress {
  const MeshTileDownloadProgress({
    required this.completed,
    required this.total,
    required this.bytes,
  });

  final int completed;
  final int total;
  final int bytes;

  double get fraction => total == 0 ? 0 : completed / total;
}

/// Slippy-map tile arithmetic. Kept as free functions so the download planner
/// and the estimate shown in the UI cannot drift apart.
int lonToTileX(double lon, int zoom) =>
    ((lon + 180.0) / 360.0 * (1 << zoom)).floor().clamp(0, (1 << zoom) - 1);

int latToTileY(double lat, int zoom) {
  final rad = lat * math.pi / 180.0;
  final value =
      (1.0 - math.log(math.tan(rad) + 1 / math.cos(rad)) / math.pi) / 2.0;
  return (value * (1 << zoom)).floor().clamp(0, (1 << zoom) - 1);
}

/// Number of tiles a bounds/zoom selection will produce — used to warn before
/// a download rather than after several hundred megabytes.
int estimateTileCount({
  required double minLat,
  required double maxLat,
  required double minLon,
  required double maxLon,
  required int minZoom,
  required int maxZoom,
}) {
  var total = 0;
  for (var z = minZoom; z <= maxZoom; z++) {
    final x1 = lonToTileX(minLon, z);
    final x2 = lonToTileX(maxLon, z);
    final y1 = latToTileY(maxLat, z); // north edge is the smaller Y
    final y2 = latToTileY(minLat, z);
    total += ((x2 - x1).abs() + 1) * ((y2 - y1).abs() + 1);
  }
  return total;
}

/// On-disk store for map tiles, so the map keeps working with no network.
///
/// Tiles live as plain files under the app support directory
/// (`mesh_tiles/{style}/{z}/{x}/{y}`), which keeps them out of the user's
/// gallery and lets the OS reclaim them if storage runs critically low. The
/// region index is small metadata and rides in [GetStorage] alongside the rest
/// of the mesh cache.
class MeshTileStore extends ChangeNotifier {
  MeshTileStore(this._box);

  static const _regionsKey = 'mesh_offline_regions';

  final GetStorage _box;
  Directory? _root;
  final Set<String> _inFlight = <String>{};
  bool _cancelRequested = false;

  bool get isReady => _root != null;

  List<MeshOfflineRegion> get regions {
    final raw = _box.read(_regionsKey);
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => MeshOfflineRegion.fromJson(e.cast<Object?, Object?>()))
        .toList(growable: false);
  }

  /// Resolves the storage root. Must complete before the map renders for
  /// cached tiles to be found, so callers await this during page init.
  Future<void> init() async {
    if (_root != null) return;
    try {
      final dir = await getApplicationSupportDirectory();
      _root = Directory('${dir.path}/mesh_tiles');
      await _root!.create(recursive: true);
      notifyListeners();
    } catch (e) {
      debugPrint('⚠️ Offline tile store unavailable: $e');
    }
  }

  /// Synchronous lookup — the tile provider runs inside `build`, so it cannot
  /// await. Returns null before [init] completes.
  File? tileFile(MeshMapStyle style, int z, int x, int y) {
    final root = _root;
    if (root == null) return null;
    return File('${root.path}/${style.id}/$z/$x/$y');
  }

  bool hasTile(MeshMapStyle style, int z, int x, int y) =>
      tileFile(style, z, x, y)?.existsSync() ?? false;

  /// Fetches a single tile and stores it. Used both by the region download and
  /// opportunistically while browsing online, so an area you have already
  /// looked at survives going offline.
  Future<int> fetchAndStore(MeshMapStyle style, int z, int x, int y) async {
    final file = tileFile(style, z, x, y);
    if (file == null) return 0;
    final key = '${style.id}/$z/$x/$y';
    if (_inFlight.contains(key)) return 0;
    if (file.existsSync()) return 0;
    _inFlight.add(key);
    try {
      final res = await http
          .get(Uri.parse(style.tileUrl(z, x, y)),
              headers: const {'User-Agent': 'defcomm-mesh/1.0'})
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) return 0;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(res.bodyBytes, flush: false);
      return res.bodyBytes.length;
    } catch (_) {
      return 0;
    } finally {
      _inFlight.remove(key);
    }
  }

  void cancelDownload() => _cancelRequested = true;

  /// Downloads every tile covering [minLat]..[maxLat] / [minLon]..[maxLon]
  /// across the zoom range, reporting progress as it goes.
  ///
  /// Tiles are fetched a few at a time: a single stream is needlessly slow over
  /// a phone hotspot, and full parallelism gets you rate-limited by the tile
  /// server.
  Future<MeshOfflineRegion?> downloadRegion({
    required String name,
    required MeshMapStyle style,
    required double minLat,
    required double maxLat,
    required double minLon,
    required double maxLon,
    required int minZoom,
    required int maxZoom,
    void Function(MeshTileDownloadProgress progress)? onProgress,
  }) async {
    await init();
    if (_root == null) return null;
    _cancelRequested = false;

    final coords = <List<int>>[];
    for (var z = minZoom; z <= maxZoom; z++) {
      final x1 = math.min(lonToTileX(minLon, z), lonToTileX(maxLon, z));
      final x2 = math.max(lonToTileX(minLon, z), lonToTileX(maxLon, z));
      final y1 = math.min(latToTileY(minLat, z), latToTileY(maxLat, z));
      final y2 = math.max(latToTileY(minLat, z), latToTileY(maxLat, z));
      for (var x = x1; x <= x2; x++) {
        for (var y = y1; y <= y2; y++) {
          coords.add([z, x, y]);
        }
      }
    }

    var completed = 0;
    var bytes = 0;
    const concurrency = 6;
    for (var i = 0; i < coords.length; i += concurrency) {
      if (_cancelRequested) break;
      final batch = coords.skip(i).take(concurrency);
      final results = await Future.wait(
        batch.map((c) => fetchAndStore(style, c[0], c[1], c[2])),
      );
      completed += results.length;
      bytes += results.fold<int>(0, (a, b) => a + b);
      onProgress?.call(MeshTileDownloadProgress(
        completed: completed,
        total: coords.length,
        bytes: bytes,
      ));
    }

    final region = MeshOfflineRegion(
      id: 'r${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      styleId: style.id,
      minLat: minLat,
      maxLat: maxLat,
      minLon: minLon,
      maxLon: maxLon,
      minZoom: minZoom,
      maxZoom: maxZoom,
      tileCount: completed,
      bytes: bytes,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _box.write(
      _regionsKey,
      [...regions.map((r) => r.toJson()), region.toJson()],
    );
    notifyListeners();
    return region;
  }

  /// Forgets a region. Tiles are left on disk when another region overlaps
  /// them; working out exact ownership per tile would cost more than the space
  /// it saves, so [clearAllTiles] is offered for a real reclaim.
  Future<void> deleteRegion(String id) async {
    await _box.write(
      _regionsKey,
      regions.where((r) => r.id != id).map((r) => r.toJson()).toList(),
    );
    notifyListeners();
  }

  Future<void> clearAllTiles() async {
    final root = _root;
    if (root != null && root.existsSync()) {
      await root.delete(recursive: true);
      await root.create(recursive: true);
    }
    await _box.write(_regionsKey, <Object?>[]);
    notifyListeners();
  }

  /// Actual bytes on disk, which can differ from the sum of region sizes once
  /// regions overlap or a download was cancelled part way.
  Future<int> diskBytes() async {
    final root = _root;
    if (root == null || !root.existsSync()) return 0;
    var total = 0;
    await for (final entity in root.list(recursive: true)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
    return total;
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// Serves map tiles from [store] first and only falls back to the network.
///
/// When a tile is missing and the device is online it is also written to disk
/// in the background, so panning around an area while connected leaves it
/// usable once connectivity is gone.
class MeshOfflineTileProvider extends TileProvider {
  MeshOfflineTileProvider({required this.store, required this.style});

  final MeshTileStore store;
  final MeshMapStyle style;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final file = store.tileFile(style, coordinates.z, coordinates.x, coordinates.y);
    if (file != null && file.existsSync()) {
      return FileImage(file);
    }
    // Opportunistic cache-fill; harmless if it fails or we are offline.
    unawaited(
      store.fetchAndStore(style, coordinates.z, coordinates.x, coordinates.y),
    );
    return NetworkImage(
      style.tileUrl(coordinates.z, coordinates.x, coordinates.y),
      headers: const {'User-Agent': 'defcomm-mesh/1.0'},
    );
  }
}

/// JSON helper kept next to the store so region export/import can be added
/// later without reshaping the model.
String encodeRegions(List<MeshOfflineRegion> regions) =>
    jsonEncode(regions.map((r) => r.toJson()).toList());
