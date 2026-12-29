// Package geo_types has the geometry types of the OpenGIS Simple Feature Access
// standard, as JTS and GEOS have them. It follows the geo-types crate 0.7.21
// (MIT or Apache-2.0).
//
// - `Point`: a single point represented by one coordinate
// - `Multi_Point`: a collection of `Point`s
// - `Line`: a line segment represented by two coordinates
// - `Line_String`: a series of contiguous line segments represented by two or
//   more coordinates
// - `Multi_Line_String`: a collection of `Line_String`s
// - `Polygon`: a bounded area represented by one `Line_String` exterior ring,
//   and zero or more `Line_String` interior rings
// - `Multi_Polygon`: a collection of `Polygon`s
// - `Rect`: an axis-aligned bounded rectangle represented by minimum and
//   maximum coordinates
// - `Triangle`: a bounded area represented by three coordinates, its vertices
// - `Geometry_Collection`: a collection of `Geometry`s
// - `Geometry`: any of them
//
// A coordinate is a `[2]T`: `x` is typically the horizontal position, or
// longitude, and `y` the vertical position, or latitude. `T` is an integer or a
// float.
//
// `Line_String`, `Polygon`, the `Multi_*` types, `Geometry_Collection` and
// `Geometry` own `[dynamic]` arrays. A geometry tree is built from one
// allocator: its `_clone` procs take it, and its `_destroy` procs free each
// array, which records that allocator. `Point`, `Line`, `Rect` and `Triangle`
// own nothing.
//
// Compare geometries with their `_equal` procs, which compare coordinates
// number by number: one with a NaN equals nothing, itself included. Odin's `==`
// on a struct is true when both operands are the same variable or element,
// whatever they hold.
package mln_third_party_geo_types
