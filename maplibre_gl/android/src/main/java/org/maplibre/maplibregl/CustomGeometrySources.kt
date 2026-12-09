package org.maplibre.maplibregl

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.Style
import org.maplibre.android.style.sources.CustomGeometrySource
import org.maplibre.android.style.sources.CustomGeometrySourceOptions
import org.maplibre.android.style.sources.GeometryTileProvider
import org.maplibre.geojson.FeatureCollection

/**
 * The custom geometry sources of one map, whose tiles MapLibre asks of Dart
 * through [flutterApi]. Used on the platform thread only, except by the tile
 * requests, which [CustomGeometryTiles] serves on MapLibre's own threads.
 *
 * An add made without a loaded style waits for the next style load. A source
 * leaves this registry when it is removed, when the style that holds it is
 * replaced and when the map is torn down; its waiting requests then end at
 * once with an empty tile, and its worker threads are drained before MapLibre
 * frees the native source (see [CustomGeometryWorkers]). Every caller that
 * replaces the style or destroys the map view calls [styleDropped] or
 * [tornDown] first.
 */
internal class CustomGeometrySources(private val flutterApi: MapLibreMapFlutterApi) {

    private class OnMap(val source: CustomGeometrySource, val tiles: CustomGeometryTiles)

    private class Queued(val options: PgCustomGeometrySourceOptions, val result: MethodChannel.Result)

    private val main = Handler(Looper.getMainLooper())
    private val onMap = HashMap<String, OnMap>()
    private val queued = LinkedHashMap<String, Queued>()

    /** Adds the source now, or at the next style load when [style] is not loaded. */
    fun add(style: Style?, sourceId: String, options: PgCustomGeometrySourceOptions, result: MethodChannel.Result) {
        if (queued.containsKey(sourceId)) {
            alreadyExists(sourceId, result)
            return
        }
        if (style == null || !style.isFullyLoaded) {
            queued[sourceId] = Queued(options, result)
            return
        }
        addNow(style, sourceId, options)
        result.success(null)
    }

    /** A style finished loading: the queued adds go to it, in the order they were made. */
    fun styleLoaded(style: Style) {
        val adds = queued.toList()
        queued.clear()
        for ((sourceId, add) in adds) {
            if (style.getSource(sourceId) != null) {
                alreadyExists(sourceId, add.result)
            } else {
                addNow(style, sourceId, add.options)
                add.result.success(null)
            }
        }
    }

    /**
     * The style that holds the sources is about to go (replaced, or the map view
     * destroyed). Called before MapLibre frees the sources: their workers are
     * drained here.
     */
    fun styleDropped() {
        val entries = onMap.values.toList()
        onMap.clear()
        for (entry in entries) drain(entry)
    }

    /** The map is torn down: every source goes, and every queued add answers [code]. */
    fun tornDown(code: String, message: String) {
        styleDropped()
        val adds = queued.values.toList()
        queued.clear()
        for (add in adds) add.result.error(code, message, null)
    }

    /**
     * Ends a queued add of [sourceId] with SOURCE_REMOVED. True when there was one, so the remove
     * needs no style.
     */
    fun cancelQueued(sourceId: String): Boolean {
        val add = queued.remove(sourceId) ?: return false
        add.result.error("SOURCE_REMOVED", "The source '$sourceId' was removed before a style loaded.", null)
        return true
    }

    /**
     * The style removed the source [sourceId]. The native source outlives the
     * removal, so draining after it is in time.
     */
    fun removed(sourceId: String) {
        onMap.remove(sourceId)?.let { drain(it) }
    }

    fun invalidate(sourceId: String, bounds: PgLatLngBounds?, result: MethodChannel.Result) {
        if (queued.containsKey(sourceId)) {
            // No tile has been asked for yet.
            result.success(null)
            return
        }
        val entry = onMap[sourceId]
        if (entry == null) {
            result.error("SOURCE_NOT_FOUND", "No custom geometry source '$sourceId' on the map.", null)
            return
        }
        entry.source.invalidateRegion(
            if (bounds == null) {
                WORLD
            } else {
                LatLngBounds.from(
                    bounds.northeast.latitude,
                    bounds.northeast.longitude,
                    bounds.southwest.latitude,
                    bounds.southwest.longitude,
                )
            },
        )
        result.success(null)
    }

    private fun addNow(style: Style, sourceId: String, options: PgCustomGeometrySourceOptions) {
        val tiles = CustomGeometryTiles(
            sourceId = sourceId,
            timeoutMs = options.replyTimeoutMs,
            main = { main.post(it) },
            isMainThread = { Looper.myLooper() == Looper.getMainLooper() },
            ask = { z, x, y, reply ->
                flutterApi.customGeometrySourceTile(sourceId, z.toLong(), x.toLong(), y.toLong(), reply)
            },
            onError = { z, x, y, kind, message ->
                flutterApi.customGeometrySourceOnTileError(
                    PgCustomGeometryTileError(sourceId, z.toLong(), x.toLong(), y.toLong(), errorKind(kind), message),
                    PigeonReplies.IGNORE,
                )
            },
        )
        val provider = object : GeometryTileProvider {
            override fun getFeaturesForBounds(bounds: LatLngBounds, zoom: Int): FeatureCollection {
                val (x, y) = CustomGeometryTiles.tileOf(
                    zoom, bounds.getLonWest(), bounds.getLatSouth(), bounds.getLonEast(), bounds.getLatNorth(),
                )
                return FeatureCollection.fromFeatures(tiles.features(zoom, x, y))
            }
        }
        val sourceOptions = CustomGeometrySourceOptions()
            .withMinZoom(options.minZoom.toInt())
            .withMaxZoom(options.maxZoom.toInt())
            .withBuffer(options.buffer.toInt())
            .withTolerance(options.tolerance.toFloat())
            .withClip(options.clip)
            .withWrap(options.wrap)
        val source = CustomGeometrySource(sourceId, sourceOptions, provider)
        options.prefetchZoomDelta?.let { source.prefetchZoomDelta = it.toInt() }
        style.addSource(source)
        val pool = CustomGeometryWorkers.of(source)
        if (pool == null) {
            Log.e(TAG, "Cannot reach the worker threads of '$sourceId'; replacing the style may crash the app.")
        } else {
            CustomGeometryWorkers.guard(pool)
        }
        onMap[sourceId] = OnMap(source, tiles)
    }

    /** Ends [entry]'s requests and waits for its worker threads. */
    private fun drain(entry: OnMap) {
        val pool = CustomGeometryWorkers.of(entry.source)
        if (pool == null) {
            entry.tiles.close()
            return
        }
        if (!CustomGeometryWorkers.drain(pool, wake = entry.tiles::close)) {
            Log.e(TAG, "The worker threads of a custom geometry source did not stop in time.")
        }
    }

    private fun alreadyExists(sourceId: String, result: MethodChannel.Result) =
        result.error("SOURCE_ALREADY_EXISTS", "Source already exists", "Source with id $sourceId already exists.")

    private fun errorKind(kind: TileErrorKind) = when (kind) {
        TileErrorKind.TIMEOUT -> PgCustomGeometryTileErrorKind.TIMEOUT
        TileErrorKind.REPLY_ERROR -> PgCustomGeometryTileErrorKind.REPLY_ERROR
        TileErrorKind.MALFORMED_REPLY -> PgCustomGeometryTileErrorKind.MALFORMED_REPLY
    }

    private companion object {
        const val TAG = "CustomGeometrySources"

        /** Every tile: the latitudes of Web Mercator's square, every longitude. */
        val WORLD: LatLngBounds = LatLngBounds.from(85.05112878, 180.0, -85.05112878, -180.0)
    }
}
