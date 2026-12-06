package org.maplibre.maplibregl

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.maplibre.geojson.Feature
import org.maplibre.geojson.LineString
import org.maplibre.geojson.MultiLineString
import org.maplibre.geojson.MultiPolygon
import org.maplibre.geojson.Point
import org.maplibre.geojson.Polygon
import java.io.File

/**
 * Every fixture reply of `test/fixtures/custom_geometry/` against what its
 * `.json` file says it must give: the features, or the rule it breaks. The
 * iOS reader is tested against the same files.
 */
class CustomGeometryReplyTest {

    private val fixtures: File = run {
        var dir: File? = File(System.getProperty("user.dir")!!).absoluteFile
        while (dir != null) {
            val candidate = File(dir, "maplibre_gl/test/fixtures/custom_geometry")
            if (candidate.isDirectory) return@run candidate
            val sibling = File(dir, "test/fixtures/custom_geometry")
            if (sibling.isDirectory) return@run sibling
            dir = dir.parentFile
        }
        error("test/fixtures/custom_geometry not found above ${System.getProperty("user.dir")}")
    }

    private fun names(): List<String> =
        fixtures.listFiles()!!.filter { it.name.endsWith(".bin") }.map { it.name.removeSuffix(".bin") }.sorted()

    @Test
    fun everyFixtureGivesWhatItsJsonSays() {
        val names = names()
        assertTrue("expected the fixtures, found ${names.size}", names.size >= 30)
        for (name in names) {
            val bytes = File(fixtures, "$name.bin").readBytes()
            val expected = JsonParser.parseString(File(fixtures, "$name.json").readText()).asJsonObject
            if (expected.has("reject")) {
                val rule = expected["reject"].asInt
                try {
                    val features = CustomGeometryReply.read(bytes)
                    fail("$name: expected a reject under rule $rule, read ${features.size} features")
                } catch (e: MalformedReplyException) {
                    assertEquals("$name: ${e.message}", rule, e.rule)
                }
            } else {
                val features = try {
                    CustomGeometryReply.read(bytes)
                } catch (e: MalformedReplyException) {
                    throw AssertionError("$name: rejected under rule ${e.rule}: ${e.message}")
                }
                val want = expected["features"].asJsonArray
                assertEquals("$name: feature count", want.size(), features.size)
                for (i in 0 until want.size()) {
                    checkFeature("$name feature $i", want[i].asJsonObject, features[i])
                }
            }
        }
    }

    @Test
    fun aRejectAfterGoodFeaturesGivesNone() {
        // A valid first feature, then a second one that breaks rule 5: the
        // reader returns no features at all, not the first one.
        val good = File(fixtures, "one_polygon.bin").readBytes()
        val open = File(fixtures, "open_ring.bin").readBytes()
        val reply = good.copyOfRange(0, 5) + byteArrayOf(2, 0, 0, 0) +
            good.copyOfRange(9, good.size) + open.copyOfRange(9, open.size)
        try {
            CustomGeometryReply.read(reply)
            fail("expected a reject")
        } catch (e: MalformedReplyException) {
            assertEquals(5, e.rule)
        }
    }

    @Test
    fun everyTruncationOfAGoodReplyIsRejected() {
        for (name in listOf("one_polygon", "multipolygon", "several_features")) {
            val bytes = File(fixtures, "$name.bin").readBytes()
            for (n in 0 until bytes.size) {
                try {
                    CustomGeometryReply.read(bytes.copyOf(n))
                    fail("$name cut to $n bytes was read")
                } catch (e: MalformedReplyException) {
                    assertTrue(e.rule == 1 || e.rule == 2)
                }
            }
        }
    }

    private fun checkFeature(what: String, want: JsonObject, got: Feature) {
        val geometry = want["geometry"].asJsonObject
        val coordinates = geometry["coordinates"].asJsonArray
        when (val type = geometry["type"].asString) {
            "Polygon" -> assertRings(what, coordinates, (got.geometry() as Polygon).coordinates())
            "MultiPolygon" -> {
                val polygons = (got.geometry() as MultiPolygon).coordinates()
                assertEquals(what, coordinates.size(), polygons.size)
                for (p in polygons.indices) assertRings("$what part $p", coordinates[p].asJsonArray, polygons[p])
            }
            "LineString" -> assertPoints(what, coordinates, (got.geometry() as LineString).coordinates())
            "MultiLineString" -> assertRings(what, coordinates, (got.geometry() as MultiLineString).coordinates())
            else -> fail("$what: unknown geometry type $type")
        }
        val wantProperties = want["properties"].asJsonObject
        val gotProperties = got.properties() ?: JsonObject()
        assertEquals("$what: property keys", wantProperties.keySet(), gotProperties.keySet())
        for ((key, spec) in wantProperties.entrySet()) {
            val value = spec.asJsonObject["value"]
            val prim = gotProperties[key].asJsonPrimitive
            when (val type = spec.asJsonObject["type"].asString) {
                "string" -> assertEquals("$what.$key", value.asString, prim.asString)
                "bool" -> assertEquals("$what.$key", value.asBoolean, prim.asBoolean)
                "int" -> {
                    // The reader keeps a Long; MapLibre's own conversion
                    // then makes it a double (doc/custom-geometry-reply.md).
                    assertTrue("$what.$key is ${prim.asNumber.javaClass}", prim.asNumber is Long)
                    assertEquals("$what.$key", value.asString.toLong(), prim.asLong)
                }
                "double" -> {
                    assertTrue("$what.$key is ${prim.asNumber.javaClass}", prim.asNumber is Double)
                    // Boxed equality tells -0.0 from 0.0.
                    assertEquals("$what.$key", value.asDouble as Any, prim.asDouble as Any)
                }
                else -> fail("$what.$key: unknown type $type")
            }
        }
    }

    private fun assertRings(what: String, want: JsonArray, got: List<List<Point>>) {
        assertEquals("$what: ring count", want.size(), got.size)
        for (i in got.indices) assertPoints("$what ring $i", want[i].asJsonArray, got[i])
    }

    private fun assertPoints(what: String, want: JsonArray, got: List<Point>) {
        assertEquals("$what: point count", want.size(), got.size)
        for (i in got.indices) {
            val p: JsonElement = want[i]
            assertEquals("$what point $i lon", p.asJsonArray[0].asDouble, got[i].longitude(), 0.0)
            assertEquals("$what point $i lat", p.asJsonArray[1].asDouble, got[i].latitude(), 0.0)
        }
    }
}
