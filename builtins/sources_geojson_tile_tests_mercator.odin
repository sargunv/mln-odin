#+test
package mln_builtins

// Web Mercator, which puts lng/lat in the unit square with y down: the world
// square that the fixtures' expected tiles were cut in.

import "core:c/libc"
import "core:math"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// The position of longitude `x`, latitude `y` (in degrees). Latitudes past
// Web Mercator's limit (about ±85.05°) land on the square's top or bottom
// edge.
@(private = "file", require_results)
project :: proc(lng_lat: [2]f64) -> [2]f64 {
	sin := math.sin(lng_lat.y * math.PI / 180.0)
	y := 0.5 - 0.25 * libc.log((1.0 + sin) / (1.0 - sin)) / math.PI
	return {lng_lat.x / 360.0 + 0.5, support.clamp_nan(y, 0.0, 1.0)}
}

// `features`, in lng/lat, with every position in the unit square as
// `project` puts it. Takes ownership of `features`, which it moves in place, as
// the procs below do with what they take.
@(private, require_results)
project_features :: proc(features: Features) -> Features {
	for &feature in features {
		if geometry, ok := feature.geometry.?; ok {
			feature.geometry = project_geometry(geometry)
		}
	}
	return features
}

@(private = "file", require_results)
project_line :: proc(line: geo_types.Line_String(f64)) -> geo_types.Line_String(f64) {
	for &position in line.coords {
		position = project(position)
	}
	return line
}

@(private = "file", require_results)
project_polygon :: proc(polygon: geo_types.Polygon(f64)) -> geo_types.Polygon(f64) {
	exterior, interiors := geo_types.polygon_into_inner(polygon)
	for &interior in interiors {
		interior = project_line(interior)
	}
	return geo_types.polygon_make(project_line(exterior), interiors)
}

@(private = "file", require_results)
project_geometry :: proc(geometry: geo_types.Geometry(f64)) -> geo_types.Geometry(f64) {
	result: geo_types.Geometry(f64)
	switch g in geometry {
	case geo_types.Point(f64):
		result = geo_types.Point(f64){project(g.coord)}
	case geo_types.Line(f64):
		result = geo_types.Line(f64){project(g.start), project(g.end)}
	case geo_types.Line_String(f64):
		result = project_line(g)
	case geo_types.Polygon(f64):
		result = project_polygon(g)
	case geo_types.Multi_Point(f64):
		for &point in g.points {
			point = geo_types.Point(f64){project(point.coord)}
		}
		result = g
	case geo_types.Multi_Line_String(f64):
		for &line in g.lines {
			line = project_line(line)
		}
		result = g
	case geo_types.Multi_Polygon(f64):
		for &polygon in g.polygons {
			polygon = project_polygon(polygon)
		}
		result = g
	case geo_types.Geometry_Collection(f64):
		for &member in g.geometries {
			member = project_geometry(member)
		}
		result = g
	case geo_types.Rect(f64):
		result = geo_types.rect_make(project(g.min), project(g.max))
	case geo_types.Triangle(f64):
		triangle := g
		corners := geo_types.triangle_to_array(&triangle)
		result = geo_types.triangle_make(project(corners[0]), project(corners[1]), project(corners[2]))
	}
	return result
}
