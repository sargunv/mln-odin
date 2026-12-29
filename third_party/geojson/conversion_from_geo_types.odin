package mln_third_party_geojson

import "base:runtime"

import geo_types "mln:third_party/geo_types"

// A `Point`, which holds no memory of its own.
geometry_value_from_point :: proc(point: geo_types.Point(f64)) -> Geometry_Value {
	return Geometry_Value_Point{position_from_array2_f64(point.coord)}
}

// A `MultiPoint`. Returns memory from `allocator`; free it with
// `geometry_value_destroy`.
geometry_value_from_multi_point :: proc(
	multi_point: ^geo_types.Multi_Point(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	coords := make([dynamic]Position, 0, len(multi_point.points), allocator)
	for point in multi_point.points {
		append(&coords, position_from_array2_f64(point.coord))
	}
	return Geometry_Value_Multi_Point{coords}
}

// A `LineString`. Returns memory from `allocator`; free it with
// `geometry_value_destroy`.
geometry_value_from_line_string :: proc(
	line_string: ^geo_types.Line_String(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	return Geometry_Value_Line_String{create_line_string_type(line_string, allocator)}
}

// A `LineString` of the line's start and end. Returns memory from `allocator`;
// free it with `geometry_value_destroy`.
geometry_value_from_line :: proc(line: ^geo_types.Line(f64), allocator := context.allocator) -> Geometry_Value {
	coords := make(Line_String_Type, 0, 2, allocator)
	append(&coords, position_from_array2_f64(line.start), position_from_array2_f64(line.end))
	return Geometry_Value_Line_String{coords}
}

// A `Polygon` of `geo_types.triangle_to_polygon`'s ring. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_from_triangle :: proc(
	triangle: ^geo_types.Triangle(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	polygon := geo_types.triangle_to_polygon(triangle^, allocator)
	defer geo_types.polygon_destroy(&polygon)
	return geometry_value_from_polygon(&polygon, allocator)
}

// A `Polygon` of `geo_types.rect_to_polygon`'s ring. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_from_rect :: proc(rect: ^geo_types.Rect(f64), allocator := context.allocator) -> Geometry_Value {
	polygon := geo_types.rect_to_polygon(rect^, allocator)
	defer geo_types.polygon_destroy(&polygon)
	return geometry_value_from_polygon(&polygon, allocator)
}

// A `MultiLineString`. Returns memory from `allocator`; free it with
// `geometry_value_destroy`.
geometry_value_from_multi_line_string :: proc(
	multi_line_string: ^geo_types.Multi_Line_String(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	return Geometry_Value_Multi_Line_String{create_multi_line_string_type(multi_line_string, allocator)}
}

// A `Polygon`, its exterior ring first; a polygon with an empty exterior
// becomes one with no rings (`"coordinates":[]`), its interiors left out.
// Returns memory from `allocator`; free it with `geometry_value_destroy`.
geometry_value_from_polygon :: proc(
	polygon: ^geo_types.Polygon(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	return Geometry_Value_Polygon{create_polygon_type(polygon, allocator)}
}

// A `MultiPolygon`, each polygon as `geometry_value_from_polygon` writes it.
// Returns memory from `allocator`; free it with `geometry_value_destroy`.
geometry_value_from_multi_polygon :: proc(
	multi_polygon: ^geo_types.Multi_Polygon(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	return Geometry_Value_Multi_Polygon{create_multi_polygon_type(multi_polygon, allocator)}
}

// A `GeometryCollection` of each member as a `Geometry` with no `bbox` or
// foreign members. Returns memory from `allocator`; free it with
// `geometry_value_destroy`.
geometry_value_from_geometry_collection :: proc(
	geometry_collection: ^geo_types.Geometry_Collection(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	values := make([dynamic]Geometry, 0, len(geometry_collection.geometries), allocator)
	for &geometry in geometry_collection.geometries {
		append(&values, Geometry{value = geometry_value_from_geometry(&geometry, allocator)})
	}
	return Geometry_Value_Geometry_Collection{values}
}

// The conversion of the geometry's kind. Returns memory from `allocator`; free
// it with `geometry_value_destroy`.
geometry_value_from_geometry :: proc(
	geometry: ^geo_types.Geometry(f64),
	allocator := context.allocator,
) -> Geometry_Value {
	switch &x in geometry {
	case geo_types.Point(f64):
		return geometry_value_from_point(x)
	case geo_types.Multi_Point(f64):
		return geometry_value_from_multi_point(&x, allocator)
	case geo_types.Line_String(f64):
		return geometry_value_from_line_string(&x, allocator)
	case geo_types.Line(f64):
		return geometry_value_from_line(&x, allocator)
	case geo_types.Triangle(f64):
		return geometry_value_from_triangle(&x, allocator)
	case geo_types.Rect(f64):
		return geometry_value_from_rect(&x, allocator)
	case geo_types.Geometry_Collection(f64):
		return geometry_value_from_geometry_collection(&x, allocator)
	case geo_types.Multi_Line_String(f64):
		return geometry_value_from_multi_line_string(&x, allocator)
	case geo_types.Polygon(f64):
		return geometry_value_from_polygon(&x, allocator)
	case geo_types.Multi_Polygon(f64):
		return geometry_value_from_multi_polygon(&x, allocator)
	}
	return {}
}

@(private = "file")
create_line_string_type :: proc(
	line_string: ^geo_types.Line_String(f64),
	allocator: runtime.Allocator,
) -> Line_String_Type {
	coords := make(Line_String_Type, 0, len(line_string.coords), allocator)
	for coord in line_string.coords {
		append(&coords, position_from_array2_f64(coord))
	}
	return coords
}

@(private = "file")
create_multi_line_string_type :: proc(
	multi_line_string: ^geo_types.Multi_Line_String(f64),
	allocator: runtime.Allocator,
) -> [dynamic]Line_String_Type {
	lines := make([dynamic]Line_String_Type, 0, len(multi_line_string.lines), allocator)
	for &line_string in multi_line_string.lines {
		append(&lines, create_line_string_type(&line_string, allocator))
	}
	return lines
}

@(private = "file")
create_polygon_type :: proc(polygon: ^geo_types.Polygon(f64), allocator: runtime.Allocator) -> Polygon_Type {
	exterior := create_line_string_type(&polygon.exterior, allocator)

	// If exterior is empty, return early to avoid creating [[]]
	if len(exterior) == 0 {
		delete(exterior)
		return make(Polygon_Type, allocator)
	}

	coords := make(Polygon_Type, 0, 1 + len(polygon.interiors), allocator)
	append(&coords, exterior)
	for &interior in polygon.interiors {
		append(&coords, create_line_string_type(&interior, allocator))
	}
	return coords
}

@(private = "file")
create_multi_polygon_type :: proc(
	multi_polygon: ^geo_types.Multi_Polygon(f64),
	allocator: runtime.Allocator,
) -> [dynamic]Polygon_Type {
	polygons := make([dynamic]Polygon_Type, 0, len(multi_polygon.polygons), allocator)
	for &polygon in multi_polygon.polygons {
		append(&polygons, create_polygon_type(&polygon, allocator))
	}
	return polygons
}
