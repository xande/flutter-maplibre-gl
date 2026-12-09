package org.maplibre.maplibregl

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.maplibre.android.style.sources.CustomGeometrySource
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Draining a custom geometry source's worker threads before MapLibre frees
 * the native source: nothing a worker does may come after the drain.
 */
class CustomGeometryWorkersTest {

    /** Stands in for MapLibre's pool of four request threads. */
    private val pool = ThreadPoolExecutor(4, 4, 0L, TimeUnit.MILLISECONDS, LinkedBlockingQueue())
    private val main = Executors.newSingleThreadExecutor()

    @After
    fun tearDown() {
        pool.shutdownNow()
        main.shutdownNow()
    }

    @Test
    fun thePinnedMapLibreKeepsItsPoolWhereTheDrainLooks() {
        assertTrue(CustomGeometryWorkers.available)
        val field = CustomGeometrySource::class.java.getDeclaredField("executor")
        assertEquals(ThreadPoolExecutor::class.java, field.type)
    }

    @Test
    fun theDrainReturnsOnlyAfterEveryWorkerHasFinished() {
        // Each worker waits for the wake, ignoring interrupts as a provider might,
        // then hands its tile on: the step that must not outlive the source.
        val wake = CountDownLatch(1)
        val started = CountDownLatch(4)
        val handedOn = AtomicInteger()
        repeat(4) {
            pool.execute {
                started.countDown()
                while (true) {
                    try {
                        wake.await()
                        break
                    } catch (e: InterruptedException) {
                        // keep waiting
                    }
                }
                Thread.sleep(50)
                handedOn.incrementAndGet()
            }
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))

        assertTrue(CustomGeometryWorkers.drain(pool, wake = { wake.countDown() }))
        assertEquals(4, handedOn.get())
    }

    @Test
    fun theDrainGivesUpAfterItsTimeout() {
        val never = CountDownLatch(1)
        val started = CountDownLatch(1)
        pool.execute {
            started.countDown()
            while (never.count > 0) {
                try {
                    never.await()
                } catch (e: InterruptedException) {
                    // keep waiting
                }
            }
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))

        val begun = System.nanoTime()
        assertFalse(CustomGeometryWorkers.drain(pool, wake = {}, timeoutMs = 200))
        val tookMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - begun)
        assertTrue("took $tookMs ms", tookMs < 2000)
        never.countDown()
    }

    @Test
    fun aGuardedPoolDropsWorkAfterItsShutdown() {
        CustomGeometryWorkers.guard(pool)
        pool.shutdownNow()
        // MapLibre re-queues the next request for a tile this way; unguarded, it throws.
        pool.execute { error("must not run") }
        assertTrue(pool.awaitTermination(5, TimeUnit.SECONDS))
    }

    @Test
    fun closingTheTilesWakesAWorkerWaitingForDart() {
        val tiles = CustomGeometryTiles(
            sourceId = "s",
            timeoutMs = 30_000,
            main = main,
            isMainThread = { false },
            ask = { _, _, _, _ -> /* Dart never replies */ },
            onError = { _, _, _, _, _ -> },
        )
        val asked = CountDownLatch(1)
        val features = AtomicInteger(-1)
        pool.execute {
            asked.countDown()
            features.set(tiles.features(3, 1, 2).size)
        }
        assertTrue(asked.await(5, TimeUnit.SECONDS))

        val begun = System.nanoTime()
        assertTrue(CustomGeometryWorkers.drain(pool, wake = tiles::close))
        val tookMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - begun)
        assertTrue("took $tookMs ms", tookMs < CustomGeometryWorkers.DRAIN_TIMEOUT_MS)
        assertEquals(0, features.get())
    }
}
