package org.maplibre.maplibregl

import org.maplibre.android.style.sources.CustomGeometrySource
import java.lang.reflect.Field
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * The pool of worker threads behind a [CustomGeometrySource], which MapLibre
 * Android keeps private.
 *
 * MapLibre stops that pool with `shutdownNow()` when it frees the native
 * source and does not wait for it. A worker still in the tile provider then
 * hands its tile to the freed source: an "invalid native peer" exception or a
 * native crash. A worker that finishes after the shutdown also re-queues the
 * next request for its tile on the stopped pool, which throws. So before the
 * native source goes, [drain] stops the pool, wakes the blocked workers and
 * waits for them; and [guard] makes the pool drop work it can no longer run.
 *
 * MapLibre fixes this itself in maplibre-native pull request 5134; once a
 * release has it, this object goes. Checked against MapLibre Android 13.8.0,
 * whose source is the same here as 13.7.1's.
 */
internal object CustomGeometryWorkers {

    /** How long the platform thread waits for the woken workers. */
    const val DRAIN_TIMEOUT_MS = 1000L

    /** `CustomGeometrySource.executor`; null when this MapLibre has no such field. */
    private val executorField: Field? = try {
        CustomGeometrySource::class.java.getDeclaredField("executor").apply { isAccessible = true }
    } catch (e: ReflectiveOperationException) {
        null
    } catch (e: RuntimeException) {
        null
    }

    /** False when this MapLibre build hides the pool; the sources then cannot be drained. */
    val available: Boolean get() = executorField != null

    /** The pool of [source], started when the source was added to a style. */
    fun of(source: CustomGeometrySource): ThreadPoolExecutor? =
        executorField?.get(source) as? ThreadPoolExecutor

    /** Makes [pool] drop a request it gets after its shutdown instead of throwing. */
    fun guard(pool: ThreadPoolExecutor) {
        pool.rejectedExecutionHandler = ThreadPoolExecutor.DiscardPolicy()
    }

    /**
     * Stops [pool], runs [wake] to release workers blocked in the tile provider,
     * and waits up to [timeoutMs] for every worker to finish. True when they all
     * did.
     */
    fun drain(pool: ThreadPoolExecutor, wake: () -> Unit, timeoutMs: Long = DRAIN_TIMEOUT_MS): Boolean {
        guard(pool)
        pool.shutdownNow()
        wake()
        return try {
            pool.awaitTermination(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
    }
}
