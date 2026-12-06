# Fixture replies for the custom geometry reply format
# (maplibre_gl/doc/custom-geometry-reply.md).
#
# The fixtures are committed and the tests read the committed bytes. This
# script exists to show how each one was made and to regenerate them:
#
#     python3 -I generate.py <output_dir>
#
# Every fixture is a pair: <name>.bin (the reply) and <name>.json (what a
# reader must produce, or the rule from the format document it breaks).
# Standard library only; all numbers are little-endian.

import json
import os
import struct
import sys

OUTER, INNER, LINE = 1, 2, 3
T_STRING, T_DOUBLE, T_INT, T_BOOL = 1, 2, 3, 4

# ---------------------------------------------------------------- bytes


def u8(v):
    return struct.pack("<B", v)


def u16(v):
    return struct.pack("<H", v)


def u32(v):
    return struct.pack("<I", v)


def i64(v):
    return struct.pack("<q", v)


def f64(v):
    return struct.pack("<d", v)


def header(count, magic=b"MLCG", version=1):
    return magic + u8(version) + u32(count)


def attr_raw(key_bytes, type_byte, value_bytes):
    return u16(len(key_bytes)) + key_bytes + u8(type_byte) + value_bytes


def a_str(key, value):
    raw = value.encode("utf-8")
    return attr_raw(key.encode("utf-8"), T_STRING, u32(len(raw)) + raw)


def a_dbl(key, value):
    return attr_raw(key.encode("utf-8"), T_DOUBLE, f64(value))


def a_int(key, value):
    return attr_raw(key.encode("utf-8"), T_INT, i64(value))


def a_bool(key, value):
    return attr_raw(key.encode("utf-8"), T_BOOL, u8(1 if value else 0))


def ring(kind, points, point_count=None):
    n = len(points) if point_count is None else point_count
    body = b"".join(f64(x) + f64(y) for x, y in points)
    return u8(kind) + u32(n) + body


def feature(attrs, rings, ring_count=None):
    n = len(rings) if ring_count is None else ring_count
    return u16(len(attrs)) + b"".join(attrs) + u32(n) + b"".join(rings)


def reply(features):
    return header(len(features)) + b"".join(features)


# ---------------------------------------------------------------- json


def pts(points):
    return [[x, y] for x, y in points]


def prop(kind, value):
    # Every int is a decimal string so no JSON double can lose it.
    return {"type": kind, "value": str(value) if kind == "int" else value}


def polygon(*rings):
    return {"type": "Polygon", "coordinates": [pts(r) for r in rings]}


def multipolygon(*polys):
    return {"type": "MultiPolygon",
            "coordinates": [[pts(r) for r in p] for p in polys]}


def linestring(points):
    return {"type": "LineString", "coordinates": pts(points)}


def multilinestring(*lines):
    return {"type": "MultiLineString", "coordinates": [pts(l) for l in lines]}


def jfeature(geometry, properties):
    return {"geometry": geometry, "properties": properties}


# ------------------------------------------------------------ shapes

SQUARE = [(10.0, 50.0), (11.0, 50.0), (11.0, 51.0), (10.0, 51.0), (10.0, 50.0)]
HOLE = [(10.25, 50.25), (10.25, 50.75), (10.75, 50.75), (10.75, 50.25),
        (10.25, 50.25)]
SQUARE2 = [(12.0, 50.0), (13.0, 50.0), (13.0, 51.0), (12.0, 51.0), (12.0, 50.0)]
HOLE2 = [(12.25, 50.25), (12.25, 50.75), (12.75, 50.75), (12.75, 50.25),
         (12.25, 50.25)]
LINE2 = [(10.0, 50.0), (10.5, 50.5)]
LINE3 = [(10.0, 50.0), (10.5, 50.25), (11.0, 50.0)]
TRI = [(14.0, 50.0), (15.0, 50.0), (14.5, 51.0), (14.0, 50.0)]

fixtures = {}  # name -> (bytes, json-able)


def accept(name, features, jfeatures):
    fixtures[name] = (reply(features), {"features": jfeatures})


def reject(name, data, rule, why):
    fixtures[name] = (data, {"reject": rule, "why": why})


def one_ok_feature():
    return feature([a_str("name", "x")], [ring(LINE, LINE2)])


# ---------------------------------------------------------- accepted

accept("empty_features", [], [])

accept(
    "one_polygon",
    [feature([a_str("name", "café"), a_dbl("height", 12.5),
              a_int("count", 42), a_bool("visible", True)],
             [ring(OUTER, SQUARE)])],
    [jfeature(polygon(SQUARE),
              {"name": prop("string", "café"), "height": prop("double", 12.5),
               "count": prop("int", 42), "visible": prop("bool", True)})])

accept(
    "polygon_with_hole",
    [feature([a_str("kind", "lake")],
             [ring(OUTER, SQUARE), ring(INNER, HOLE)])],
    [jfeature(polygon(SQUARE, HOLE), {"kind": prop("string", "lake")})])

accept(
    "multipolygon",
    [feature([a_int("count", 2)],
             [ring(OUTER, SQUARE), ring(OUTER, SQUARE2), ring(INNER, HOLE2)])],
    [jfeature(multipolygon([SQUARE], [SQUARE2, HOLE2]),
              {"count": prop("int", 2)})])

accept(
    "one_line",
    [feature([a_str("name", "path")], [ring(LINE, LINE2)])],
    [jfeature(linestring(LINE2), {"name": prop("string", "path")})])

accept(
    "multi_line",
    [feature([a_bool("visible", False)],
             [ring(LINE, LINE2), ring(LINE, LINE3)])],
    [jfeature(multilinestring(LINE2, LINE3),
              {"visible": prop("bool", False)})])

accept(
    "several_features",
    [feature([a_str("name", "a"), a_int("count", 1)], [ring(OUTER, SQUARE)]),
     feature([], [ring(LINE, LINE3)]),
     feature([a_dbl("height", 3.25)],
             [ring(OUTER, SQUARE2), ring(INNER, HOLE2), ring(OUTER, TRI)])],
    [jfeature(polygon(SQUARE),
              {"name": prop("string", "a"), "count": prop("int", 1)}),
     jfeature(linestring(LINE3), {}),
     jfeature(multipolygon([SQUARE2, HOLE2], [TRI]),
              {"height": prop("double", 3.25)})])

TINY = 5e-324  # smallest positive subnormal
accept(
    "int64_extremes",
    [feature([a_int("min", -2**63), a_int("max", 2**63 - 1),
              a_dbl("tiny", TINY), a_dbl("negzero", -0.0),
              a_str("empty", "")],
             [ring(OUTER, SQUARE)])],
    [jfeature(polygon(SQUARE),
              {"min": prop("int", -2**63), "max": prop("int", 2**63 - 1),
               "tiny": prop("double", TINY), "negzero": prop("double", -0.0),
               "empty": prop("string", "")})])

AM = [(179.5, 84.0), (181.5, 84.0), (181.5, 85.06), (179.5, 85.06),
      (179.5, 84.0)]
accept(
    "antimeridian",
    [feature([a_str("name", "edge")], [ring(OUTER, AM)])],
    [jfeature(polygon(AM), {"name": prop("string", "edge")})])

# ---------------------------------------------------------- rejected

good = reply([one_ok_feature()])

reject("zero_bytes", b"", 1, "A reply of zero bytes is malformed.")
reject("bad_magic", header(0, magic=b"MLCX"), 1, "The magic is not MLCG.")
reject("version_2", header(0, version=2), 1, "Version 2 is not known.")
reject("truncated_header", b"MLCG" + u8(1), 1,
       "The header ends before featureCount.")
reject("trailing_byte", good + b"\x00", 1,
       "A byte follows the last feature.")
reject("truncated_in_point", good[:-5], 2,
       "The last point needs 16 bytes and only 11 are left.")
reject("feature_count_too_large",
       header(0xFFFFFFFF) + feature([], [ring(LINE, LINE2)]), 2,
       "featureCount 4294967295 cannot fit in the bytes left.")
reject("point_count_too_large",
       reply([feature([], [ring(LINE, LINE2, point_count=0x7FFFFFFF)])]), 2,
       "pointCount 2147483647 cannot fit in the bytes left.")
reject("string_length_too_large",
       reply([feature([attr_raw(b"name", T_STRING, u32(0x00FFFFFF) + b"abc")],
                      [ring(LINE, LINE2)])]), 2,
       "The string length is larger than the bytes left.")

reject("empty_key",
       reply([feature([attr_raw(b"", T_BOOL, u8(1))], [ring(LINE, LINE2)])]),
       3, "A key has length 0.")
reject("duplicate_key",
       reply([feature([a_int("count", 1), a_int("count", 2)],
                      [ring(LINE, LINE2)])]),
       3, "The key count appears twice in one feature.")
reject("canonically_equal_keys",
       reply([feature([attr_raw(b"\xc3\xa9", T_BOOL, u8(1)),
                       attr_raw(b"e\xcc\x81", T_BOOL, u8(0))],
                      [ring(LINE, LINE2)])]),
       3, "The keys U+00E9 and U+0065 U+0301 are the same text in two spellings.")
reject("invalid_utf8_key",
       reply([feature([attr_raw(b"\xff\xfe", T_BOOL, u8(1))],
                      [ring(LINE, LINE2)])]),
       3, "The key bytes FF FE are not UTF-8.")
reject("invalid_utf8_value",
       reply([feature([attr_raw(b"name", T_STRING, u32(2) + b"\xc3\x28")],
                      [ring(LINE, LINE2)])]),
       3, "The string value bytes C3 28 are not UTF-8.")
reject("nan_double_attribute",
       reply([feature([a_dbl("height", float("nan"))], [ring(LINE, LINE2)])]),
       3, "A double attribute is NaN.")
reject("bool_value_2",
       reply([feature([attr_raw(b"visible", T_BOOL, u8(2))],
                      [ring(LINE, LINE2)])]),
       3, "A boolean byte is 2.")
reject("unknown_attribute_type",
       reply([feature([attr_raw(b"kind", 5, u8(0))], [ring(LINE, LINE2)])]),
       3, "Attribute type 5 does not exist.")

reject("no_rings", reply([feature([a_str("name", "x")], [])]), 4,
       "A feature has ringCount 0.")
reject("inner_first",
       reply([feature([], [ring(INNER, HOLE), ring(OUTER, SQUARE)])]), 4,
       "An inner ring comes before any outer ring.")
reject("line_mixed_with_outer",
       reply([feature([], [ring(OUTER, SQUARE), ring(LINE, LINE2)])]), 4,
       "A line is mixed with an outer ring.")
reject("unknown_ring_kind", reply([feature([], [ring(4, SQUARE)])]), 4,
       "Ring kind 4 does not exist.")

reject("open_ring",
       reply([feature([], [ring(OUTER, SQUARE[:-1] + [(10.0, 50.5)])])]), 5,
       "The last point of the outer ring differs from its first.")
reject("short_ring",
       reply([feature([], [ring(OUTER, [(10.0, 50.0), (11.0, 50.0),
                                        (10.0, 50.0)])])]), 5,
       "An outer ring has 3 points; at least 4 are needed.")
reject("short_line", reply([feature([], [ring(LINE, [(10.0, 50.0)])])]), 5,
       "A line has 1 point; at least 2 are needed.")

reject("nan_coordinate",
       reply([feature([], [ring(LINE, [(10.0, 50.0), (float("nan"), 50.5)])])]),
       6, "A longitude is NaN.")
reject("latitude_out_of_range",
       reply([feature([], [ring(LINE, [(10.0, 50.0), (10.5, 90.5)])])]), 6,
       "A latitude of 90.5 is outside [-90, 90].")
reject("longitude_out_of_range",
       reply([feature([], [ring(LINE, [(10.0, 50.0), (361.0, 50.5)])])]), 6,
       "A longitude of 361 is outside [-360, 360].")

# -------------------------------------------------------------- write


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: python3 -I generate.py <output_dir>")
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, (data, expected) in fixtures.items():
        with open(os.path.join(out, name + ".bin"), "wb") as f:
            f.write(data)
        with open(os.path.join(out, name + ".json"), "w",
                  encoding="utf-8", newline="\n") as f:
            json.dump(expected, f, ensure_ascii=False, indent=2)
            f.write("\n")


main()
