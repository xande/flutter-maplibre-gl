# Custom geometry reply fixtures

Replies for the format in `doc/custom-geometry-reply.md`. Each `<name>.bin` is
a reply; `<name>.json` is the features a reader must build, or `{"reject": n}`
with the rule number it breaks. Both are committed and the tests read them;
`generate.py` shows how they were made (`python3 -I generate.py <output_dir>`).

Accepted:

- `empty_features`: featureCount 0.
- `one_polygon`: one closed square with a string (non-ASCII), double, int and bool attribute.
- `polygon_with_hole`: one outer and one inner ring.
- `multipolygon`: two outer rings, the second with a hole.
- `one_line`: a line of 2 points.
- `multi_line`: two lines, of 2 and 3 points.
- `several_features`: three features of mixed kinds, one with no attributes.
- `int64_extremes`: ints at -2^63 and 2^63-1, a subnormal and a negative-zero double, an empty string.
- `antimeridian`: longitudes up to 181.5 and latitudes up to 85.06.

Rejected (rule 1):

- `zero_bytes`: an empty reply.
- `bad_magic`: wrong magic bytes.
- `version_2`: an unknown version.
- `truncated_header`: magic and version only.
- `trailing_byte`: a valid reply plus one extra byte.

Rejected (rule 2):

- `truncated_in_point`: cut in the middle of a coordinate.
- `feature_count_too_large`: featureCount 0xFFFFFFFF with a short body.
- `point_count_too_large`: pointCount 0x7FFFFFFF.
- `string_length_too_large`: a string length past the end of the reply.

Rejected (rule 3):

- `empty_key`: a key of length 0.
- `duplicate_key`: one key twice in a feature.
- `canonically_equal_keys`: two keys that are the same text in two spellings (NFC and NFD).
- `invalid_utf8_key`: a key that is not UTF-8.
- `invalid_utf8_value`: a string value that is not UTF-8.
- `nan_double_attribute`: a NaN double.
- `bool_value_2`: a boolean byte of 2.
- `unknown_attribute_type`: attribute type 5.

Rejected (rule 4):

- `no_rings`: ringCount 0.
- `inner_first`: an inner ring before the outer ring.
- `line_mixed_with_outer`: a line after an outer ring.
- `unknown_ring_kind`: ring kind 4.

Rejected (rule 5):

- `open_ring`: last point differs from the first.
- `short_ring`: an outer ring of 3 points.
- `short_line`: a line of 1 point.

Rejected (rule 6):

- `nan_coordinate`: a NaN longitude.
- `latitude_out_of_range`: latitude 90.5.
- `longitude_out_of_range`: longitude 361.
