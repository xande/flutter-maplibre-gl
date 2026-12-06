# Custom geometry reply format, version 1

A custom geometry source (`MapLibreMapController.addCustomGeometrySource`)
asks Dart for each tile it needs. Dart answers with the bytes described here,
or with `null` for a tile with no features. The Android and iOS readers check
the whole reply against this format before they build a single feature: a
reply that breaks any rule below gives an empty tile and a tile error
(`CustomGeometryTileErrorKind.malformedReply`), never part of the features.

The fixture replies in `test/fixtures/custom_geometry/` are the executable
form of this text: each `.bin` file is a reply and the `.json` file of the
same name gives the features it must build, or the rule it breaks. Both
readers are tested against every one of them.

## Encoding

All numbers are little-endian. `u8`, `u16`, `u32` are unsigned integers,
`i64` a two's complement integer, `f64` an IEEE 754 double. There is no
padding and no alignment.

```text
Reply     := Header Feature{featureCount}       nothing may follow the last feature
Header    := magic        u8[4]  = 'M' 'L' 'C' 'G' (4D 4C 43 47)
             version      u8     = 1
             featureCount u32
Feature   := attributeCount u16
             Attribute{attributeCount}
             ringCount      u32                  at least 1
             Ring{ringCount}
Attribute := keyLength u16                       at least 1
             key       u8[keyLength]             UTF-8
             type      u8
             value                               by type, below
Ring      := kind       u8                       1 outer, 2 inner, 3 line
             pointCount u32
             Point{pointCount}
Point     := longitude f64, latitude f64         degrees
```

Attribute values by `type`:

| type | value | bytes |
|---|---|---|
| 1 | string | `u32` length, then that many bytes of UTF-8 |
| 2 | double | `f64`, finite |
| 3 | integer | `i64` |
| 4 | boolean | `u8`, 0 or 1 |

## Rules

A reply is malformed when any of these fails:

1. It starts with the magic and version 1, and ends right after its last
   feature. A reply of zero bytes is malformed; a tile with no features is
   `null` or a reply with `featureCount` 0.
2. Every count and length fits in the bytes that are left, checked before
   anything is read or allocated for it: a count fits when the count times
   the fewest bytes one of its elements takes is no more than the bytes left.
   Those fewest bytes are 6 for a feature (no attribute, the ring count),
   5 for an attribute (a 1-byte key, a boolean), 5 for a ring (its kind and
   point count) and 16 for a point. A reply that ends inside a value also
   breaks this rule, except inside the header (rule 1).
3. Keys are 1 or more bytes of valid UTF-8, and unique within a feature:
   no two keys of a feature are the same text once normalized to Unicode
   NFC, so `é` as one code point and as `e` with a combining accent are
   the same key. String values are valid UTF-8. Doubles are finite. Booleans are 0 or 1.
   No other attribute type exists.
4. A feature has at least one ring. Its rings are either all lines, or outer
   and inner rings with an outer ring first; an inner ring is a hole in the
   outer ring before it.
5. An outer or inner ring has at least 4 points and its last point equals
   its first. A line has at least 2 points.
6. Every coordinate is finite, the latitude within [-90, 90] and the
   longitude within [-360, 360] (a buffered tile next to the antimeridian
   reaches past 180).

The readers do not check winding order, self-intersection or whether a hole
lies inside its outer ring; MapLibre draws what it is given.

## Features built

| Rings | Geometry |
|---|---|
| one outer, with its inner rings | Polygon |
| several outer, each with its inner rings | MultiPolygon |
| one line | LineString |
| several lines | MultiLineString |

The attributes become the feature's properties, with their types kept: a
string, a number (double or integer) or a boolean. Features have no id.

On Android, MapLibre turns every number into a double when it takes the
features, so an integer beyond 2^53 in magnitude reaches the style rounded.
Keep such values as strings.

## Versions

A reader rejects a version it does not know. A change to this format raises
the version, and the readers then accept the versions they list.
