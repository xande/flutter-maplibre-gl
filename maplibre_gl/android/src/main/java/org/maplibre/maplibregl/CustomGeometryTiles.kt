package org.maplibre.maplibregl

import org.maplibre.geojson.Feature
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.PI
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.tan

/** Why a tile of a custom geometry source was drawn empty. */
internal enum class TileErrorKind { TIMEOUT, REPLY_ERROR, MALFORMED_REPLY }

/**
 * The tile requests of one custom geometry source: MapLibre's worker threads
 * ask Dart through [ask] and wait for the reply, never longer than
 * [timeoutMs].
 *
 * [main] runs work on the platform thread, where [ask] and [onError] must be
 * called. [ask] hands its reply to the given callback, on any thread, at most
 * once. A request made on the platform thread itself, after [close], or
 * interrupted (MapLibre interrupts its pool when it drops the source) gives
 * an empty tile at once and reports nothing. A late reply is dropped.
 */
internal class CustomGeometryTiles(
    private val sourceId: String,
    private val timeoutMs: Long,
    private val main: Executor,
    private val isMainThread: () -> Boolean,
    private val ask: (z: Int, x: Int, y: Int, reply: (Result<ByteArray?>) -> Unit) -> Unit,
    private val onError: (z: Int, x: Int, y: Int, kind: TileErrorKind, message: String) -> Unit,
) {
    /** A request that waits for its reply; released at most once. */
    private class Waiting {
        val done = CountDownLatch(1)
        val reply = AtomicReference<Result<ByteArray?>?>(null)

        fun release(result: Result<ByteArray?>?) {
            if (result != null) reply.compareAndSet(null, result)
            done.countDown()
        }
    }

    private val lock = Any()
    private var closed = false
    private val waiting = HashSet<Waiting>()

    /**
     * The features of tile [z]/[x]/[y]. Called on a MapLibre worker thread; it
     * blocks that thread for at most [timeoutMs].
     */
    fun features(z: Int, x: Int, y: Int): List<Feature> {
        if (isMainThread()) return emptyList()
        val request = Waiting()
        synchronized(lock) {
            if (closed) return emptyList()
            waiting.add(request)
        }
        try {
            main.execute {
                // Released before the platform thread got to it: nothing to ask.
                if (request.done.count == 0L) return@execute
                try {
                    ask(z, x, y) { request.release(it) }
                } catch (e: Exception) {
                    request.release(Result.failure(e))
                }
            }
            val answered = try {
                request.done.await(timeoutMs, TimeUnit.MILLISECONDS)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                return emptyList()
            }
            if (!answered) {
                report(z, x, y, TileErrorKind.TIMEOUT, "no reply within $timeoutMs ms")
                return emptyList()
            }
            // Released by close, with no reply.
            val reply = request.reply.get() ?: return emptyList()
            val bytes = reply.getOrElse {
                report(z, x, y, TileErrorKind.REPLY_ERROR, it.message ?: it.toString())
                return emptyList()
            } ?: return emptyList()
            return try {
                CustomGeometryReply.read(bytes)
            } catch (e: MalformedReplyException) {
                report(z, x, y, TileErrorKind.MALFORMED_REPLY, "rule ${e.rule}: ${e.message}")
                emptyList()
            }
        } finally {
            synchronized(lock) { waiting.remove(request) }
        }
    }

    /** Ends every waiting request with an empty tile, and every later one at once. */
    fun close() {
        val released: List<Waiting>
        synchronized(lock) {
            closed = true
            released = waiting.toList()
        }
        for (request in released) request.release(null)
    }

    private fun report(z: Int, x: Int, y: Int, kind: TileErrorKind, message: String) {
        synchronized(lock) { if (closed) return }
        main.execute {
            // Checked again: close may have come while this waited its turn.
            if (synchronized(lock) { closed }) return@execute
            onError(z, x, y, kind, message)
        }
    }

    companion object {
        /**
         * The x and y of the tile at zoom [z] whose bounds MapLibre gives: the
         * tile that holds their centre, which lies well inside it.
         */
        fun tileOf(z: Int, west: Double, south: Double, east: Double, north: Double): Pair<Int, Int> {
            val n = 1 shl z
            val lon = (west + east) / 2
            val lat = Math.toRadians((south + north) / 2)
            val x = floor((lon + 180.0) / 360.0 * n).toInt()
            val y = floor((1.0 - ln(tan(lat) + 1.0 / kotlin.math.cos(lat)) / PI) / 2.0 * n).toInt()
            return Pair(x.coerceIn(0, n - 1), y.coerceIn(0, n - 1))
        }
    }
}
