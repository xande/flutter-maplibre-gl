package org.maplibre.maplibregl

import com.google.gson.JsonObject
import org.maplibre.geojson.Feature
import org.maplibre.geojson.LineString
import org.maplibre.geojson.MultiLineString
import org.maplibre.geojson.MultiPolygon
import org.maplibre.geojson.Point
import org.maplibre.geojson.Polygon
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.text.Normalizer

/** A reply that breaks rule [rule] of `doc/custom-geometry-reply.md`. */
internal class MalformedReplyException(val rule: Int, message: String) : Exception(message)

/**
 * Reads a custom geometry reply, version 1 of `doc/custom-geometry-reply.md`.
 *
 * The whole reply is checked before any feature is returned, so a malformed
 * reply gives no features at all.
 */
internal object CustomGeometryReply {
    private val MAGIC = byteArrayOf(0x4D, 0x4C, 0x43, 0x47)
    private const val VERSION: Int = 1

    private const val KIND_OUTER = 1
    private const val KIND_INNER = 2
    private const val KIND_LINE = 3

    private const val TYPE_STRING = 1
    private const val TYPE_DOUBLE = 2
    private const val TYPE_INT = 3
    private const val TYPE_BOOL = 4

    // The fewest bytes each element can take, to check a count before
    // anything is allocated for it (rule 2).
    private const val MIN_FEATURE = 2 + 4 // no attribute, the ring count
    private const val MIN_ATTRIBUTE = 2 + 1 + 1 + 1 // 1-byte key, a boolean
    private const val MIN_RING = 1 + 4
    private const val POINT = 16

    /** The features of [bytes], or [MalformedReplyException]. */
    @Throws(MalformedReplyException::class)
    fun read(bytes: ByteArray): List<Feature> {
        val r = Reader(ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN))
        r.need(MAGIC.size + 1 + 4L, 1, "the reply is shorter than its header")
        for (b in MAGIC) {
            if (r.buf.get() != b) throw MalformedReplyException(1, "the reply does not start with MLCG")
        }
        val version = r.u8()
        if (version != VERSION) throw MalformedReplyException(1, "unknown version $version")
        val count = r.count(MIN_FEATURE, "featureCount")
        val features = ArrayList<Feature>(count)
        repeat(count) { features.add(r.feature()) }
        if (r.buf.hasRemaining()) {
            throw MalformedReplyException(1, "${r.buf.remaining()} bytes follow the last feature")
        }
        return features
    }

    private class Reader(val buf: ByteBuffer) {
        fun need(n: Long, rule: Int, what: String) {
            if (n > buf.remaining()) throw MalformedReplyException(rule, what)
        }

        fun u8(): Int {
            need(1, 2, "the reply ends inside a value")
            return buf.get().toInt() and 0xFF
        }

        fun u16(): Int {
            need(2, 2, "the reply ends inside a value")
            return buf.short.toInt() and 0xFFFF
        }

        fun u32(): Long {
            need(4, 2, "the reply ends inside a value")
            return buf.int.toLong() and 0xFFFFFFFFL
        }

        fun f64(): Double {
            need(8, 2, "the reply ends inside a value")
            return buf.double
        }

        /** A u32 count of elements of at least [minSize] bytes each, checked against the bytes left. */
        fun count(minSize: Int, what: String): Int {
            val n = u32()
            need(n * minSize, 2, "$what $n does not fit in the ${buf.remaining()} bytes left")
            return n.toInt()
        }

        fun utf8(length: Int, what: String): String {
            need(length.toLong(), 2, "$what of $length bytes does not fit in the ${buf.remaining()} bytes left")
            val slice = buf.slice()
            slice.limit(length)
            buf.position(buf.position() + length)
            try {
                return StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(slice)
                    .toString()
            } catch (e: CharacterCodingException) {
                throw MalformedReplyException(3, "$what is not valid UTF-8")
            }
        }

        fun feature(): Feature {
            val attributeCount = u16()
            need(attributeCount.toLong() * MIN_ATTRIBUTE, 2, "attributeCount $attributeCount does not fit")
            val properties = JsonObject()
            val keys = HashSet<String>()
            repeat(attributeCount) { attribute(properties, keys) }
            val ringCount = count(MIN_RING, "ringCount")
            if (ringCount == 0) throw MalformedReplyException(4, "a feature has no rings")
            val polygons = ArrayList<MutableList<List<Point>>>()
            val lines = ArrayList<List<Point>>()
            repeat(ringCount) {
                val kind = u8()
                val points = ring(kind)
                when (kind) {
                    KIND_OUTER -> {
                        if (lines.isNotEmpty()) throw MalformedReplyException(4, "a feature mixes lines and rings")
                        polygons.add(mutableListOf(points))
                    }
                    KIND_INNER -> {
                        if (lines.isNotEmpty()) throw MalformedReplyException(4, "a feature mixes lines and rings")
                        val outer = polygons.lastOrNull()
                            ?: throw MalformedReplyException(4, "an inner ring comes before any outer ring")
                        outer.add(points)
                    }
                    else -> {
                        if (polygons.isNotEmpty()) throw MalformedReplyException(4, "a feature mixes lines and rings")
                        lines.add(points)
                    }
                }
            }
            val geometry = when {
                polygons.size == 1 -> Polygon.fromLngLats(polygons[0])
                polygons.size > 1 -> MultiPolygon.fromLngLats(polygons)
                lines.size == 1 -> LineString.fromLngLats(lines[0])
                else -> MultiLineString.fromLngLats(lines)
            }
            return Feature.fromGeometry(geometry, properties)
        }

        /** Reads an attribute into [properties]; [keys] holds the NFC forms of the keys read so far. */
        fun attribute(properties: JsonObject, keys: MutableSet<String>) {
            val keyLength = u16()
            if (keyLength == 0) throw MalformedReplyException(3, "an attribute key is empty")
            val key = utf8(keyLength, "an attribute key")
            // The same text in two spellings is the same key, as it is on iOS.
            if (!keys.add(Normalizer.normalize(key, Normalizer.Form.NFC))) {
                throw MalformedReplyException(3, "the attribute key '$key' comes twice")
            }
            when (val type = u8()) {
                TYPE_STRING -> {
                    val length = u32()
                    if (length > Int.MAX_VALUE) throw MalformedReplyException(2, "a string of $length bytes does not fit")
                    properties.addProperty(key, utf8(length.toInt(), "the value of '$key'"))
                }
                TYPE_DOUBLE -> {
                    val value = f64()
                    if (!value.isFinite()) throw MalformedReplyException(3, "the value of '$key' is not finite")
                    properties.addProperty(key, value)
                }
                TYPE_INT -> {
                    need(8, 2, "the reply ends inside a value")
                    properties.addProperty(key, buf.long)
                }
                TYPE_BOOL -> when (u8()) {
                    0 -> properties.addProperty(key, false)
                    1 -> properties.addProperty(key, true)
                    else -> throw MalformedReplyException(3, "the boolean '$key' is neither 0 nor 1")
                }
                else -> throw MalformedReplyException(3, "the attribute '$key' has the unknown type $type")
            }
        }

        fun ring(kind: Int): List<Point> {
            if (kind != KIND_OUTER && kind != KIND_INNER && kind != KIND_LINE) {
                throw MalformedReplyException(4, "unknown ring kind $kind")
            }
            val n = count(POINT, "pointCount")
            val points = ArrayList<Point>(n)
            repeat(n) {
                val lon = buf.double
                val lat = buf.double
                if (!lon.isFinite() || !lat.isFinite() || lat < -90.0 || lat > 90.0 || lon < -360.0 || lon > 360.0) {
                    throw MalformedReplyException(6, "the point ($lon, $lat) is out of range")
                }
                points.add(Point.fromLngLat(lon, lat))
            }
            if (kind == KIND_LINE) {
                if (n < 2) throw MalformedReplyException(5, "a line has $n points")
            } else {
                if (n < 4) throw MalformedReplyException(5, "a ring has $n points")
                val first = points[0]
                val last = points[n - 1]
                if (first.longitude() != last.longitude() || first.latitude() != last.latitude()) {
                    throw MalformedReplyException(5, "a ring is not closed")
                }
            }
            return points
        }
    }
}
