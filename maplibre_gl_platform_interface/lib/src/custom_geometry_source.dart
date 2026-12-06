part of '../maplibre_gl_platform_interface.dart';

/// A tile that a custom geometry source asks for: zoom [z], column [x] and
/// row [y] of the Web Mercator tile grid, [x] and [y] counted from the
/// north-west corner.
@immutable
class CustomGeometryTile {
  const CustomGeometryTile(this.z, this.x, this.y);

  final int z;
  final int x;
  final int y;

  @override
  bool operator ==(Object other) =>
      other is CustomGeometryTile &&
      other.z == z &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(z, x, y);

  @override
  String toString() => 'CustomGeometryTile($z/$x/$y)';
}

/// Answers a tile of a custom geometry source with its features, packed in
/// the format of `doc/custom-geometry-reply.md` in the `maplibre_gl`
/// package, or with null for a tile with no features.
///
/// A future that fails, or that does not complete within the source's
/// [CustomGeometrySourceOptions.replyTimeout], gives an empty tile and a
/// [CustomGeometryTileError].
typedef CustomGeometryTileAnswer =
    Future<Uint8List?> Function(CustomGeometryTile tile);

/// Why a custom geometry source drew a tile empty.
enum CustomGeometryTileErrorKind {
  /// The answer did not come within the reply timeout. A late answer is
  /// dropped.
  timeout,

  /// The answer failed.
  replyError,

  /// The answer broke the reply format; none of its features were drawn.
  malformedReply,
}

/// A tile of a custom geometry source that was drawn empty. MapLibre keeps it
/// empty until the source is invalidated or MapLibre asks for the tile again.
@immutable
class CustomGeometryTileError {
  const CustomGeometryTileError({
    required this.sourceId,
    required this.tile,
    required this.kind,
    required this.message,
  });

  final String sourceId;
  final CustomGeometryTile tile;
  final CustomGeometryTileErrorKind kind;
  final String message;

  @override
  String toString() =>
      'CustomGeometryTileError($sourceId, $tile, ${kind.name}: $message)';
}

/// The options of a custom geometry source. Their defaults are MapLibre's,
/// but for [replyTimeout], which is this plugin's.
@immutable
class CustomGeometrySourceOptions {
  /// Throws [ArgumentError] for a value MapLibre cannot take.
  CustomGeometrySourceOptions({
    this.minZoom = 0,
    this.maxZoom = 18,
    this.buffer = 128,
    this.tolerance = 0.375,
    this.clip = false,
    this.wrap = false,
    this.prefetchZoomDelta,
    this.replyTimeout = const Duration(seconds: 5),
  }) {
    RangeError.checkValueInInterval(minZoom, 0, 25, 'minZoom');
    RangeError.checkValueInInterval(maxZoom, minZoom, 25, 'maxZoom');
    RangeError.checkValueInInterval(buffer, 0, 512, 'buffer');
    if (!tolerance.isFinite || tolerance < 0) {
      throw ArgumentError.value(tolerance, 'tolerance', 'must be 0 or more');
    }
    if (prefetchZoomDelta case final delta? when delta < 0 || delta > 255) {
      throw RangeError.range(delta, 0, 255, 'prefetchZoomDelta');
    }
    if (replyTimeout <= Duration.zero || replyTimeout > maxReplyTimeout) {
      throw ArgumentError.value(
        replyTimeout,
        'replyTimeout',
        'must be > 0 and at most $maxReplyTimeout',
      );
    }
  }

  /// The lowest zoom level the source asks for tiles at.
  final int minZoom;

  /// The highest zoom level the source asks for tiles at; MapLibre
  /// overzooms its tiles above it.
  final int maxZoom;

  /// The buffer on each side of a tile, in pixels of a 512-pixel tile: 0 is
  /// none, 512 is a buffer as wide as the tile.
  final int buffer;

  /// The Douglas-Peucker simplification tolerance, in pixels; 0 keeps every
  /// point.
  final double tolerance;

  /// Whether MapLibre clips the features to the tile and its buffer.
  final bool clip;

  /// Whether MapLibre wraps the features across the antimeridian.
  final bool wrap;

  /// Android only: how many zoom levels below the view this source also
  /// loads; null keeps the map's setting. iOS has only the map-wide switch,
  /// [MapLibrePlatform.setPrefetchZoomDelta].
  final int? prefetchZoomDelta;

  /// How long a tile request waits for the answer, at most
  /// [maxReplyTimeout]. A MapLibre worker thread waits that long at most; a
  /// later answer is dropped.
  final Duration replyTimeout;

  /// The longest [replyTimeout]: a longer wait would hold MapLibre's few
  /// worker threads, and with them every other tile of the source.
  static const maxReplyTimeout = Duration(seconds: 60);
}
