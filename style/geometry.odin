package mln_style

import geo_types "mln:third_party/geo_types"

// Helpers over the feature geometry of `geo_types`. A point of tile geometry
// or of the renderer is a `[2]T`, x then y.

// The kind of a feature's geometry.
Feature_Type :: enum u8 {
	Unknown     = 0,
	Point       = 1,
	Line_String = 2,
	Polygon     = 3,
}

// The feature type of `geometry`; nil, a feature's null geometry, is
// `.Unknown`.
@(require_results)
to_feature_type :: proc(geometry: ^geo_types.Geometry($T)) -> Feature_Type {
	if geometry == nil {
		return .Unknown
	}
	switch _ in geometry {
	case geo_types.Point(T), geo_types.Multi_Point(T):
		return .Point
	case geo_types.Line(T), geo_types.Line_String(T), geo_types.Multi_Line_String(T):
		return .Line_String
	case geo_types.Polygon(T), geo_types.Multi_Polygon(T), geo_types.Rect(T), geo_types.Triangle(T):
		return .Polygon
	case geo_types.Geometry_Collection(T):
		return .Unknown
	}
	return {}
}

// Calls `f` with every coordinate of `geometry`, in order, down through its
// rings, parts and collections. A polygon's exterior comes before its
// interiors.
for_each_point :: proc(geometry: ^geo_types.Geometry($T), f: proc(point: ^[2]T, data: $D), data: D) {
	each :: proc(coords: [][2]T, f: proc(point: ^[2]T, data: D), data: D) {
		for &coord in coords {
			f(&coord, data)
		}
	}
	switch &g in geometry {
	case geo_types.Point(T):
		f(&g.coord, data)
	case geo_types.Line(T):
		coords := [2][2]T{g.start, g.end}
		each(coords[:], f, data)
	case geo_types.Line_String(T):
		each(g.coords[:], f, data)
	case geo_types.Multi_Point(T):
		for &p in g.points {
			f(&p.coord, data)
		}
	case geo_types.Multi_Line_String(T):
		for &line in g.lines {
			each(line.coords[:], f, data)
		}
	case geo_types.Polygon(T):
		each(g.exterior.coords[:], f, data)
		for &ring in g.interiors {
			each(ring.coords[:], f, data)
		}
	case geo_types.Multi_Polygon(T):
		for &polygon in g.polygons {
			each(polygon.exterior.coords[:], f, data)
			for &ring in polygon.interiors {
				each(ring.coords[:], f, data)
			}
		}
	case geo_types.Geometry_Collection(T):
		for &part in g.geometries {
			for_each_point(&part, f, data)
		}
	case geo_types.Rect(T):
		polygon := geo_types.rect_to_polygon(g, context.temp_allocator)
		each(polygon.exterior.coords[:], f, data)
	case geo_types.Triangle(T):
		coords := geo_types.triangle_to_array(&g)
		each(coords[:], f, data)
	}
}
