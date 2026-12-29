// Package geojson reads and writes GeoJSON (IETF RFC 7946), as the geojson
// crate 1.0.0 does (MIT or Apache-2.0).
//
// A GeoJSON object is one of three top-level objects, the members of
// `Geo_Json`:
//
// 1. A `Geometry` represents points, lines, and surfaces in coordinate space.
// 2. A `Feature` usually contains a `Geometry` and some associated data, for
//    example a "name" field or any other properties you'd like associated
//    with the `Geometry`.
// 3. A `Feature_Collection` is a list of `Feature`s.
//
// `geo_json_from_str` reads a text, as `geo_json_from_json_str` does with a
// `serde_json.Error`; `geo_json_from_json` reads a `serde_json.Value`,
// `geo_json_format` and `geo_json_to_json` write. The conversion files convert
// between a `Geometry_Value` and `geo_types.Geometry(f64)`.
//
// Foreign members (extra JSON fields beyond those the specification defines)
// are kept in the `foreign_members` of `Geometry`, `Feature` and
// `Feature_Collection`. Foreign member keys must not collide with the reserved
// GeoJSON fields for any object type, or they are silently consumed when
// parsing the reserved field rather than appearing in `foreign_members`:
// `coordinates`, `geometries`, `id`, `geometry`, `properties`, `features`.
//
// A tree of these types owns its arrays, strings and JSON values, all from one
// allocator, which each `_destroy` and `_clone` proc takes.
package mln_third_party_geojson

import serde_json "mln:third_party/serde_json"

// The numbers of a bounding box.
//
// [GeoJSON Format Specification § 5](https://tools.ietf.org/html/rfc7946#section-5)
Bbox :: [dynamic]f64

Point_Type :: Position
Line_String_Type :: [dynamic]Position
Polygon_Type :: [dynamic][dynamic]Position

Json_Value :: serde_json.Value
Json_Object :: serde_json.Object
