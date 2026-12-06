package org.maplibre.maplibregl

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.PI
import kotlin.math.atan
import kotlin.math.exp

/**
 * The bounded wait of a custom geometry source's tile requests: what each
 * reply, failure and teardown gives MapLibre's worker thread, and that the
 * thread never waits past the timeout.
 */
class CustomGeometryTilesTest {

    /** Stands in for the platform thread. */
    private val main = Executors.newSingleThreadExecutor()
    private val mainThread: Thread = main.submit<Thread> { Thread.currentThread() }.get()

    /** Stands in for MapLibre's pool of four request threads. */
    private val pool = Executors.newFixedThreadPool(4)

    private val errors = Collections.synchronizedList(ArrayList<Pair<TileErrorKind, String>>())
    private val asks = AtomicInteger()

    @After
    fun tearDown() {
        pool.shutdownNow()
        main.shutdownNow()
    }

    private fun fixture(name: String): ByteArray {
        var dir: File? = File(System.getProperty("user.dir")!!).absoluteFile
        while (dir != null) {
            for (path in listOf("maplibre_gl/test/fixtures/custom_geometry", "test/fixtures/custom_geometry")) {
                val f = File(File(dir, path), "$name.bin")
                if (f.isFile) return f.readBytes()
            }
            dir = dir.parentFile
        }
        error("fixture $name not found")
    }

    private fun tiles(
        timeoutMs: Long = 2000,
        ask: (Int, Int, Int, (Result<ByteArray?>) -> Unit) -> Unit,
    ) = CustomGeometryTiles(
        sourceId = "s",
        timeoutMs = timeoutMs,
        main = main,
        isMainThread = { Thread.currentThread() === mainThread },
        ask = { z, x, y, reply ->
            assertTrue("ask runs on the platform thread", Thread.currentThread() === mainThread)
            asks.incrementAndGet()
            ask(z, x, y, reply)
        },
        onError = { _, _, _, kind, message ->
            assertTrue("errors are reported on the platform thread", Thread.currentThread() === mainThread)
            errors.add(kind to message)
        },
    )

    /** Waits until the platform thread has run everything posted so far. */
    private fun drainMain() = main.submit {}.get(5, TimeUnit.SECONDS)

    @Test
    fun aValidReplyGivesItsFeatures() {
        val t = tiles { _, _, _, reply -> reply(Result.success(fixture("several_features"))) }
        val features = pool.submit<List<*>> { t.features(3, 1, 2) }.get(5, TimeUnit.SECONDS)
        assertEquals(3, features.size)
        drainMain()
        assertTrue(errors.isEmpty())
    }

    @Test
    fun theAskCarriesTheTile() {
        val seen = ArrayList<Triple<Int, Int, Int>>()
        val t = tiles { z, x, y, reply -> seen.add(Triple(z, x, y)); reply(Result.success(null)) }
        pool.submit { t.features(14, 8714, 5686) }.get(5, TimeUnit.SECONDS)
        assertEquals(listOf(Triple(14, 8714, 5686)), seen)
    }

    @Test
    fun aNullReplyIsAnEmptyTileWithNoError() {
        val t = tiles { _, _, _, reply -> reply(Result.success(null)) }
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        drainMain()
        assertTrue(errors.isEmpty())
    }

    @Test
    fun anErrorReplyIsAnEmptyTileAndAnError() {
        val t = tiles { _, _, _, reply -> reply(Result.failure(RuntimeException("the answerer threw"))) }
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        drainMain()
        assertEquals(listOf(TileErrorKind.REPLY_ERROR to "the answerer threw"), errors.toList())
    }

    @Test
    fun anAskThatThrowsIsAnEmptyTileAndAnError() {
        val t = tiles { _, _, _, _ -> throw IllegalStateException("detached") }
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        drainMain()
        assertEquals(TileErrorKind.REPLY_ERROR, errors.single().first)
    }

    @Test
    fun aMalformedReplyIsAnEmptyTileAndAnError() {
        val t = tiles { _, _, _, reply -> reply(Result.success(fixture("open_ring"))) }
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        drainMain()
        assertEquals(TileErrorKind.MALFORMED_REPLY, errors.single().first)
        assertTrue(errors.single().second, errors.single().second.startsWith("rule 5"))
    }

    @Test
    fun noReplyEndsAtTheTimeoutAndALateReplyIsDropped() {
        var late: ((Result<ByteArray?>) -> Unit)? = null
        val t = tiles(timeoutMs = 200) { _, _, _, reply -> late = reply }
        val start = System.nanoTime()
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        val ms = (System.nanoTime() - start) / 1_000_000
        assertTrue("waited $ms ms", ms in 190..1500)
        drainMain()
        assertEquals(TileErrorKind.TIMEOUT, errors.single().first)
        // The reply comes after all: nothing happens.
        main.submit { late!!(Result.success(fixture("one_polygon"))) }.get(5, TimeUnit.SECONDS)
        drainMain()
        assertEquals(1, errors.size)
    }

    @Test
    fun closeReleasesAWaitingRequestAtOnceWithNoError() {
        val asked = CountDownLatch(1)
        val t = tiles(timeoutMs = 60_000) { _, _, _, _ -> asked.countDown() }
        val request = pool.submit<List<*>> { t.features(0, 0, 0) }
        assertTrue(asked.await(5, TimeUnit.SECONDS))
        val start = System.nanoTime()
        t.close()
        assertTrue(request.get(5, TimeUnit.SECONDS).isEmpty())
        assertTrue((System.nanoTime() - start) / 1_000_000 < 1000)
        drainMain()
        assertTrue(errors.isEmpty())
    }

    @Test
    fun aRequestAfterCloseIsEmptyAndAsksNothing() {
        val t = tiles { _, _, _, reply -> reply(Result.success(fixture("one_polygon"))) }
        t.close()
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        drainMain()
        assertEquals(0, asks.get())
        assertTrue(errors.isEmpty())
    }

    @Test
    fun anErrorStillQueuedWhenTheSourceClosesIsNotReported() {
        // The platform thread is busy until the request has queued its error
        // and the source has closed.
        val gate = CountDownLatch(1)
        val t = tiles { _, _, _, reply ->
            reply(Result.failure(RuntimeException("no data")))
            gate.await(5, TimeUnit.SECONDS)
        }
        assertTrue(pool.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        t.close()
        gate.countDown()
        drainMain()
        assertTrue(errors.isEmpty())
    }

    @Test
    fun anInterruptedRequestIsEmptyAtOnceAndKeepsTheInterrupt() {
        // MapLibre's releaseThreads calls shutdownNow on its pool.
        val asked = CountDownLatch(1)
        val t = tiles(timeoutMs = 60_000) { _, _, _, _ -> asked.countDown() }
        val interrupted = AtomicInteger(-1)
        val thread = Thread {
            val f = t.features(0, 0, 0)
            interrupted.set(if (f.isEmpty() && Thread.currentThread().isInterrupted) 1 else 0)
        }
        thread.start()
        assertTrue(asked.await(5, TimeUnit.SECONDS))
        thread.interrupt()
        thread.join(5000)
        assertFalse(thread.isAlive)
        assertEquals(1, interrupted.get())
        drainMain()
        assertTrue(errors.isEmpty())
    }

    @Test
    fun aRequestOnThePlatformThreadIsEmptyAndAsksNothing() {
        val t = tiles { _, _, _, reply -> reply(Result.success(fixture("one_polygon"))) }
        assertTrue(main.submit<List<*>> { t.features(0, 0, 0) }.get(5, TimeUnit.SECONDS).isEmpty())
        assertEquals(0, asks.get())
    }

    @Test
    fun manyRequestsRacingAClosingSourceAllEndInTime() {
        // 200 rounds: four threads ask, the replies come late, early or never,
        // and close comes at a random moment. Every request ends within the
        // timeout plus a margin, and no error follows the close.
        val random = java.util.Random(7)
        repeat(200) { round ->
            errors.clear()
            val t = tiles(timeoutMs = 300) { _, _, _, reply ->
                when (random.nextInt(3)) {
                    0 -> reply(Result.success(fixture("one_polygon")))
                    1 -> pool.execute { Thread.sleep(random.nextInt(5).toLong()); reply(Result.success(null)) }
                    else -> Unit // never answered
                }
            }
            val requests: List<Future<List<*>>> = (0 until 4).map { i -> pool.submit<List<*>> { t.features(5, i, round % 32) } }
            Thread.sleep(random.nextInt(3).toLong())
            t.close()
            for (r in requests) r.get(2, TimeUnit.SECONDS)
            drainMain()
            assertTrue("round $round: ${errors.toList()}", errors.none { it.first == TileErrorKind.TIMEOUT })
        }
    }

    @Test
    fun tileOfFindsTheTileWhoseBoundsMapLibreGives() {
        // LatLngBounds.from(z, x, y), as MapLibre computes it for the provider.
        fun lon(x: Int, z: Int) = x.toDouble() / (1 shl z) * 360.0 - 180.0
        fun lat(y: Int, z: Int): Double {
            val n = PI - 2.0 * PI * y / (1 shl z)
            return Math.toDegrees(atan(0.5 * (exp(n) - exp(-n))))
        }
        for (z in listOf(0, 1, 2, 5, 10, 14, 18, 22)) {
            val n = 1 shl z
            for ((x, y) in listOf(0 to 0, n - 1 to 0, 0 to n - 1, n - 1 to n - 1, n / 2 to n / 3, n / 3 to n / 2)) {
                val got = CustomGeometryTiles.tileOf(z, lon(x, z), lat(y + 1, z), lon(x + 1, z), lat(y, z))
                assertEquals("z$z", x to y, got)
            }
        }
    }
}
