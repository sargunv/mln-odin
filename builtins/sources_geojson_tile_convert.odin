package mln_builtins

import "core:c/libc"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// Takes GeoJSON features in the world square apart into the tiler's
// geometry, and ranks their lines' points for simplification.

// The features of `features`, whose positions are in the world square,
// simplified with `tolerance` (in the world square). A feature without
// geometry or points has none. A geometry collection becomes a feature for
// each of its geometries, and, with `line_metrics`, a multi line string one
// for each line, so that each line has its own metrics.
//
// Borrows `features`, whose properties it copies. Returns memory from
// `allocator`; free each feature with `feature_destroy`, then the list.
@(private, require_results)
convert :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	tolerance: f64,
	line_metrics: bool,
	allocator := context.allocator,
) -> [dynamic]Feature {
	converted := make([dynamic]Feature, 0, len(features), allocator)
	for &f in features {
		geometry := (&f.geometry.?) or_continue
		properties := mln_style.shared_property_map_create(property_map_clone(&f.properties, allocator), allocator)
		defer support.arc_release(properties)
		converter := Converter {
			tolerance    = tolerance,
			line_metrics = line_metrics,
			properties   = properties,
			id           = &f.id,
			features     = &converted,
		}
		converter_geometry(&converter, geometry)
	}
	return converted
}

// Takes one feature apart into `features`, whose allocator what it makes comes
// from. Stack-built; never stored.
@(private = "file")
Converter :: struct {
	tolerance:    f64,
	line_metrics: bool,
	properties:   ^mln_style.Shared_Property_Map, // Borrowed: valid for the conversion.
	id:           ^mln_style.Identifier, // Borrowed: valid for the conversion.
	features:     ^[dynamic]Feature, // Borrowed: valid for the conversion.
}

@(private = "file")
converter_geometry :: proc(self: ^Converter, geometry: ^geo_types.Geometry(f64)) {
	allocator := self.features.allocator
	switch &g in geometry {
	case geo_types.Point(f64):
		converter_push(self, parts_of_one(vertex(g.coord)))
	case geo_types.Multi_Point(f64):
		points := parts_make(Vertex, len(g.points), allocator)
		for point in g.points {
			parts_push(&points, vertex(point.coord), allocator)
		}
		converter_push(self, points)
	case geo_types.Line(f64):
		converter_push(self, converter_one_line(self, {g.start, g.end}))
	case geo_types.Line_String(f64):
		converter_push(self, converter_one_line(self, g.coords[:]))
	case geo_types.Multi_Line_String(f64):
		if self.line_metrics {
			for line_ in g.lines {
				converter_push(self, converter_one_line(self, line_.coords[:]))
			}
			return
		}
		lines := parts_make(Line, len(g.lines), allocator)
		for line_ in g.lines {
			parts_push(&lines, converter_line(self, line_.coords[:]), allocator)
		}
		converter_push(self, lines)
	case geo_types.Polygon(f64):
		converter_push(self, converter_one_polygon(self, &g))
	case geo_types.Multi_Polygon(f64):
		polygons := parts_make(Polygon, len(g.polygons), allocator)
		for &polygon in g.polygons {
			parts_push(&polygons, converter_polygon(self, &polygon), allocator)
		}
		converter_push(self, polygons)
	case geo_types.Rect(f64):
		polygon := geo_types.rect_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&polygon)
		converter_push(self, converter_one_polygon(self, &polygon))
	case geo_types.Triangle(f64):
		polygon := geo_types.triangle_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&polygon)
		converter_push(self, converter_one_polygon(self, &polygon))
	case geo_types.Geometry_Collection(f64):
		for &member in g.geometries {
			converter_geometry(self, &member)
		}
	}
}

// Takes ownership of `geometry`.
@(private = "file")
converter_push :: proc(self: ^Converter, geometry: Geometry) {
	allocator := self.features.allocator
	id := mln_style.identifier_clone(self.id, allocator)
	if feature, ok := feature_make(geometry, support.arc_clone(self.properties), id, allocator); ok {
		append(self.features, feature)
	}
}

@(private = "file", require_results)
converter_one_line :: proc(self: ^Converter, coords: [][2]f64) -> Geometry {
	return parts_of_one(converter_line(self, coords))
}

@(private = "file", require_results)
converter_one_polygon :: proc(self: ^Converter, polygon: ^geo_types.Polygon(f64)) -> Geometry {
	return parts_of_one(converter_polygon(self, polygon))
}

// Free the result with `line_destroy`.
@(private = "file", require_results)
converter_line :: proc(self: ^Converter, coords: [][2]f64) -> Line {
	points := make([dynamic]Vertex, 0, len(coords), self.features.allocator)
	for c_ in coords {
		append(&points, vertex(c_))
	}
	length := f64(0.0)
	for i in 1 ..< len(points) {
		length += libc.hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
	}
	simplify(points[:], self.tolerance)
	return {points = points, length = length, end = length}
}

// A ring of `coords`, closed if it isn't. Free it with `ring_destroy`.
@(private = "file", require_results)
converter_ring :: proc(self: ^Converter, coords: [][2]f64) -> Ring {
	points := make([dynamic]Vertex, 0, len(coords), self.features.allocator)
	for c_ in coords {
		append(&points, vertex(c_))
	}
	if len(points) > 0 {
		first := points[0]
		if !vertex_same_position(first, points[len(points) - 1]) {
			append(&points, first)
		}
	}
	area := f64(0.0)
	for i in 1 ..< len(points) {
		area += points[i - 1].x * points[i].y - points[i].x * points[i - 1].y
	}
	area = abs(area) / 2.0
	simplify(points[:], self.tolerance)
	return {points = points, area = area}
}

// Free the result with `polygon_destroy`.
@(private = "file", require_results)
converter_polygon :: proc(self: ^Converter, polygon: ^geo_types.Polygon(f64)) -> Polygon {
	interiors := polygon.interiors[:]
	rings := make([dynamic]Ring, 0, 1 + len(interiors), self.features.allocator)
	append(&rings, converter_ring(self, polygon.exterior.coords[:]))
	for interior in interiors {
		append(&rings, converter_ring(self, interior.coords[:]))
	}
	return {rings = rings}
}

@(private = "file", require_results)
vertex :: proc(c_: [2]f64) -> Vertex {
	return {x = c_.x, y = c_.y}
}
