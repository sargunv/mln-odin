package mln_third_party_geojson

import "base:runtime"

import geo_types "mln:third_party/geo_types"

// The `geo_types` geometry of the value's kind, a `GeometryCollection` of its
// members' conversions. Polygon rings are closed as `geo_types.polygon_make`
// closes them. The caller keeps `value`.
//
// A position of fewer than two numbers is `Error_Position_Too_Short` with its
// length. The reader never makes a `Point` that short, but the members of the
// other kinds can be.
//
// Returns memory from `allocator`; free it with `geo_types.geometry_destroy`.
// On error nothing is left allocated.
geometry_try_from_geometry_value :: proc(
	value: ^Geometry_Value,
	allocator := context.allocator,
) -> (
	geometry: geo_types.Geometry(f64),
	err: Error,
) {
	switch &x in value {
	case Geometry_Value_Point:
		return create_geo_point(&x.coordinates) or_return, nil
	case Geometry_Value_Multi_Point:
		points := make([dynamic]geo_types.Point(f64), 0, len(x.coordinates), allocator)
		defer if err != nil {
			delete(points)
		}
		for &position in x.coordinates {
			append(&points, create_geo_point(&position) or_return)
		}
		return geo_types.Multi_Point(f64){points}, nil
	case Geometry_Value_Line_String:
		return create_geo_line_string(x.coordinates[:], allocator) or_return, nil
	case Geometry_Value_Multi_Line_String:
		return create_geo_multi_line_string(x.coordinates[:], allocator) or_return, nil
	case Geometry_Value_Polygon:
		return create_geo_polygon(x.coordinates[:], allocator) or_return, nil
	case Geometry_Value_Multi_Polygon:
		return create_geo_multi_polygon(x.coordinates[:], allocator) or_return, nil
	case Geometry_Value_Geometry_Collection:
		collection := geo_types.Geometry_Collection(f64) {
			geometries = make([dynamic]geo_types.Geometry(f64), 0, len(x.geometries), allocator),
		}
		defer if err != nil {
			geo_types.geometry_collection_destroy(&collection)
		}
		for &member in x.geometries {
			append(&collection.geometries, geometry_try_from_geometry(&member, allocator) or_return)
		}
		return collection, nil
	}
	return {}, nil
}

// `geometry_try_from_geometry_value` of the geometry's value; its `bbox` and
// foreign members are not kept. The caller keeps `geometry`. Returns memory
// from `allocator`; free it with `geo_types.geometry_destroy`.
geometry_try_from_geometry :: proc(
	geometry: ^Geometry,
	allocator := context.allocator,
) -> (
	geo_geometry: geo_types.Geometry(f64),
	err: Error,
) {
	return geometry_try_from_geometry_value(&geometry.value, allocator)
}

// The conversion of the feature's geometry, or `Error_Feature_Has_No_Geometry`
// pointing at a copy of the feature in temp memory. Takes ownership of `val`,
// whose memory came from `allocator`, and frees it. Returns memory from
// `allocator`; free it with `geo_types.geometry_destroy`.
geometry_try_from_feature :: proc(
	val: Feature,
	allocator := context.allocator,
) -> (
	geo_geometry: geo_types.Geometry(f64),
	err: Error,
) {
	val := val
	defer feature_destroy(&val, allocator)
	geom, ok := &val.geometry.?
	if !ok {
		boxed := new(Feature, context.temp_allocator)
		boxed^ = feature_clone(&val, context.temp_allocator)
		return {}, Error_Feature_Has_No_Geometry(boxed)
	}
	return geometry_try_from_geometry(geom, allocator)
}

@(private = "file")
create_geo_coordinate :: proc(position: ^Point_Type) -> (coord: [2]f64, err: Error) {
	numbers := position_as_slice(position)
	if len(numbers) < 2 {
		return {}, Error_Position_Too_Short(len(numbers))
	}
	return {numbers[0], numbers[1]}, nil
}

@(private = "file")
create_geo_point :: proc(position: ^Point_Type) -> (point: geo_types.Point(f64), err: Error) {
	return {create_geo_coordinate(position) or_return}, nil
}

@(private = "file")
create_geo_line_string :: proc(
	positions: []Position,
	allocator: runtime.Allocator,
) -> (
	line_string: geo_types.Line_String(f64),
	err: Error,
) {
	coords := make([dynamic][2]f64, 0, len(positions), allocator)
	defer if err != nil {
		delete(coords)
	}
	for &position in positions {
		append(&coords, create_geo_coordinate(&position) or_return)
	}
	return {coords}, nil
}

@(private = "file")
create_geo_multi_line_string :: proc(
	lines: []Line_String_Type,
	allocator: runtime.Allocator,
) -> (
	multi_line_string: geo_types.Multi_Line_String(f64),
	err: Error,
) {
	result := geo_types.Multi_Line_String(f64) {
		lines = make([dynamic]geo_types.Line_String(f64), 0, len(lines), allocator),
	}
	defer if err != nil {
		geo_types.multi_line_string_destroy(&result)
	}
	for line in lines {
		append(&result.lines, create_geo_line_string(line[:], allocator) or_return)
	}
	return result, nil
}

@(private = "file")
create_geo_polygon :: proc(
	rings: []Line_String_Type,
	allocator: runtime.Allocator,
) -> (
	polygon: geo_types.Polygon(f64),
	err: Error,
) {
	exterior: []Position
	interiors: []Line_String_Type
	if len(rings) > 0 {
		exterior, interiors = rings[0][:], rings[1:]
	}
	parts := geo_types.Polygon(f64) {
		exterior  = create_geo_line_string(exterior, allocator) or_return,
		interiors = make([dynamic]geo_types.Line_String(f64), 0, len(interiors), allocator),
	}
	defer if err != nil {
		geo_types.polygon_destroy(&parts)
	}
	for ring in interiors {
		append(&parts.interiors, create_geo_line_string(ring[:], allocator) or_return)
	}
	return geo_types.polygon_make(parts.exterior, parts.interiors), nil
}

@(private = "file")
create_geo_multi_polygon :: proc(
	polygons: []Polygon_Type,
	allocator: runtime.Allocator,
) -> (
	multi_polygon: geo_types.Multi_Polygon(f64),
	err: Error,
) {
	result := geo_types.Multi_Polygon(f64) {
		polygons = make([dynamic]geo_types.Polygon(f64), 0, len(polygons), allocator),
	}
	defer if err != nil {
		geo_types.multi_polygon_destroy(&result)
	}
	for rings in polygons {
		append(&result.polygons, create_geo_polygon(rings[:], allocator) or_return)
	}
	return result, nil
}

// The error of a conversion to one kind of geometry, `expected_type`, that is
// given another.
@(private)
mismatch_geom_err :: proc(expected_type: string, found: ^Geometry_Value) -> Error {
	return Error_Invalid_Geometry_Conversion {
		expected_type = expected_type,
		found_type = geometry_value_type_name(found),
	}
}
