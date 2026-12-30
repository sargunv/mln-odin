package mln_style

import "core:math"
import "core:strings"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The `geojson` package's features as `Feature`s and back. Geometry goes
// through the package's own `geo_types` conversions. Properties become
// `Feature_Value`s, which keep JSON's unsigned, signed and floating-point
// numbers apart for the expression engine, and ids become `Identifier`s.

// The features of `geojson_`. A bare geometry is one feature without
// properties or id. Takes ownership of `geojson_`, whose memory came from
// `allocator`. Returns memory from `allocator`; free each feature with
// `feature_destroy`, then the array. The error lives in temp memory.
features :: proc(
	geojson_: geojson.Geo_Json,
	allocator := context.allocator,
) -> (
	result: [dynamic]Feature(f64, Property_Map),
	err: geojson.Error,
) {
	input := geojson_features(geojson_, allocator)
	defer geojson_features_destroy(&input, allocator)
	converted := make([dynamic]Feature(f64, Property_Map), 0, len(input), allocator)
	defer if err != nil {
		for &done in converted {
			feature_destroy(&done, allocator)
		}
		delete(converted)
	}
	for &slot in input {
		f := slot
		slot = {}
		append(&converted, feature_try_from_feature(f, allocator) or_return)
	}
	return converted, nil
}

// The `geojson` package's features of `geojson_`, in order: a bare geometry as
// one feature without properties or id. Takes ownership of `geojson_`, whose
// memory came from `allocator`. Returns memory from `allocator`; free it with
// `geojson_features_destroy`.
@(private, require_results)
geojson_features :: proc(geojson_: geojson.Geo_Json, allocator := context.allocator) -> [dynamic]geojson.Feature {
	geojson_ := geojson_
	// What isn't moved out: a collection's bounding box and foreign members.
	defer geojson.geo_json_destroy(&geojson_, allocator)
	one: geojson.Feature
	switch &g in geojson_ {
	case geojson.Geometry:
		one.geometry = g
		g = {}
	case geojson.Feature:
		one = g
		g = {}
	case geojson.Feature_Collection:
		list := g.features
		g.features = nil
		return list
	}
	list := make([dynamic]geojson.Feature, 0, 1, allocator)
	append(&list, one)
	return list
}

// Frees the features, from `allocator`, but for those that were moved out, and
// the list.
@(private)
geojson_features_destroy :: proc(list: ^[dynamic]geojson.Feature, allocator := context.allocator) {
	for &feature in list {
		geojson.feature_destroy(&feature, allocator)
	}
	delete(list^)
	list^ = nil
}

// `geometry_` as `geo_types`. Fails on a position of fewer than two
// numbers, which the package reads but its conversion can't take. Takes
// ownership of `geometry_`, whose memory came from `allocator`. Returns
// memory from `allocator`; free it with `geo_types.geometry_destroy`. The
// error lives in temp memory.
geometry :: proc(
	geometry_: geojson.Geometry,
	allocator := context.allocator,
) -> (
	result: geo_types.Geometry(f64),
	err: geojson.Error,
) {
	geometry_ := geometry_
	defer geojson.geometry_destroy(&geometry_, allocator)
	check_positions(&geometry_.value, nil) or_return
	return geojson.geometry_try_from_geometry(&geometry_, allocator)
}

// Fails on a position of fewer than two numbers. Adds the third coordinate of
// each position, in meters, to `meters`, unless it is nil: 0 for a position
// without one, or with one that isn't finite as an `f32`.
@(private = "file")
check_positions :: proc(value: ^geojson.Geometry_Value, meters: ^[dynamic]f32) -> geojson.Error {
	check :: proc(p: ^geojson.Position, meters: ^[dynamic]f32) -> geojson.Error {
		position := geojson.position_as_slice(p)
		if len(position) < 2 {
			return geojson.Error_Position_Too_Short(len(position))
		}
		if meters != nil {
			z := f32(position[2]) if len(position) > 2 else 0
			append(meters, z if support.is_finite(z) else 0)
		}
		return nil
	}
	// `geo_types.polygon_make` closes rings in x and y, each interior ring too.
	check_ring :: proc(positions: [dynamic]geojson.Position, meters: ^[dynamic]f32) -> geojson.Error {
		for &p in positions {
			check(&p, meters) or_return
		}
		if meters == nil || len(positions) == 0 {
			return nil
		}
		first := geojson.position_as_slice(&positions[0])
		last := geojson.position_as_slice(&positions[len(positions) - 1])
		if first[0] != last[0] || first[1] != last[1] {
			append(meters, meters[len(meters) - len(positions)])
		}
		return nil
	}
	switch &v in value {
	case geojson.Geometry_Value_Point:
		check(&v.coordinates, meters) or_return
	case geojson.Geometry_Value_Multi_Point:
		for &p in v.coordinates {
			check(&p, meters) or_return
		}
	case geojson.Geometry_Value_Line_String:
		for &p in v.coordinates {
			check(&p, meters) or_return
		}
	case geojson.Geometry_Value_Multi_Line_String:
		for line in v.coordinates {
			for &p in line {
				check(&p, meters) or_return
			}
		}
	case geojson.Geometry_Value_Polygon:
		for ring in v.coordinates {
			check_ring(ring, meters) or_return
		}
	case geojson.Geometry_Value_Multi_Polygon:
		for polygon in v.coordinates {
			for ring in polygon {
				check_ring(ring, meters) or_return
			}
		}
	case geojson.Geometry_Value_Geometry_Collection:
		for &g in v.geometries {
			check_positions(&g.value, meters) or_return
		}
	}
	return nil
}

// Converts a feature of the `geojson` package. Takes ownership of `feature`,
// whose memory came from `allocator`. Returns memory from `allocator`; free it
// with `feature_destroy`. The error lives in temp memory.
feature_try_from_feature :: proc(
	feature: geojson.Feature,
	allocator := context.allocator,
) -> (
	result: Feature(f64, Property_Map),
	err: geojson.Error,
) {
	return feature_from_geojson(feature, nil, allocator)
}

// `feature_try_from_feature`, which also adds the height of each position to
// `meters`, unless it is nil: its third coordinate, before the conversion to
// two-dimensional `geo_types`.
@(private)
feature_from_geojson :: proc(
	feature: geojson.Feature,
	meters: ^[dynamic]f32,
	allocator := context.allocator,
) -> (
	result: Feature(f64, Property_Map),
	err: geojson.Error,
) {
	feature := feature
	// What the conversion doesn't take: the bounding box, the foreign members,
	// and, when it fails, the rest.
	defer geojson.feature_destroy(&feature, allocator)

	if g, ok := &feature.geometry.?; ok {
		check_positions(&g.value, meters) or_return
		result.geometry = geojson.geometry_try_from_geometry(g, allocator) or_return
	}
	if properties, ok := feature.properties.?; ok {
		feature.properties = nil
		result.properties = property_map(properties, allocator)
	} else {
		result.properties = value_object_make(allocator)
	}
	if id, ok := feature.id.?; ok {
		feature.id = nil
		result.id = identifier_from_id(id)
	}
	result.destroy_p = property_map_destroy
	return result, nil
}

// The `geojson` package's feature, with an object of properties and no `id` for
// a null id or one JSON can't hold (NaN, infinite). Returns memory from
// `allocator`; free it with `geojson.feature_destroy`.
@(require_results)
feature_from_feature :: proc(feature: ^Feature(f64, Property_Map), allocator := context.allocator) -> geojson.Feature {
	id: Maybe(geojson.Id)
	switch v in feature.id {
	case Identifier_Null:
	case u64:
		id = geojson.Id(v)
	case i64:
		// A JSON number from 0 up is unsigned.
		id = geojson.Id(u64(v)) if v >= 0 else geojson.Id(v)
	case f64:
		if support.is_finite(v) {
			id = geojson.Id(v)
		}
	case string:
		id = geojson.Id(strings.clone(v, allocator))
	}
	geometry_: Maybe(geojson.Geometry)
	if g, ok := &feature.geometry.?; ok {
		geometry_ = geojson.Geometry {
			value = geojson.geometry_value_from_geometry(g, allocator),
		}
	}
	return geojson.Feature{geometry = geometry_, id = id, properties = json_object(&feature.properties, allocator)}
}

// Takes ownership of `id`'s string.
@(require_results)
identifier_from_id :: proc(id: geojson.Id) -> Identifier {
	switch i in id {
	case string:
		return i
	case u64:
		return identifier_from_number(i)
	case i64:
		return identifier_from_number(i)
	case f64:
		return identifier_from_number(i)
	}
	return {}
}

// The identifier of an id that is the number `n`.
@(private = "file")
identifier_from_number :: proc(n: serde_json.Value) -> Identifier {
	#partial switch v in number(n) {
	case u64:
		return v
	case i64:
		return v
	case f64:
		return v
	}
	return Identifier_Null{}
}

// A JSON number (the `u64`, `i64` or `f64` member of `n`) as `u64` if it is
// one, else `i64`, else `f64`.
@(private = "file")
number :: proc(n: serde_json.Value) -> Feature_Value {
	if u, ok := serde_json.value_as_u64(n); ok {
		return u
	}
	if i, ok := serde_json.value_as_i64(n); ok {
		return i
	}
	if d, ok := serde_json.value_as_f64(n); ok {
		return d
	}
	return math.nan_f64()
}

// Takes ownership of `object`, whose memory came from `allocator`; the map
// is made with `allocator`.
@(private = "file")
property_map :: proc(object: serde_json.Object, allocator := context.allocator) -> Property_Map {
	properties := value_object_make(allocator)
	reserve(&properties.keys, len(object))
	reserve(&properties.values, len(object))
	for member in object {
		old, replaced := sorted_map_insert(&properties, member.key, feature_value_from_json(member.value, allocator))
		if replaced {
			feature_value_destroy(&old, allocator)
		}
	}
	delete(object)
	return properties
}

// The `destroy_p` of the features made here.
@(private = "file")
property_map_destroy :: proc(properties: ^Property_Map) {
	sorted_map_destroy(properties)
}

// Converts a JSON value. Takes ownership of `json_`, whose memory came from
// `allocator`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
feature_value_from_json :: proc(json_: serde_json.Value, allocator := context.allocator) -> Feature_Value {
	switch v in json_ {
	case nil:
		return Feature_Value_Null{}
	case bool:
		return v
	case u64, i64, f64:
		return number(json_)
	case string:
		return v
	case serde_json.Array:
		array := make([dynamic]Feature_Value, 0, len(v), allocator)
		for element in v {
			append(&array, feature_value_from_json(element, allocator))
		}
		delete(v)
		return array
	case serde_json.Object:
		return feature_value_from_object(property_map(v, allocator), allocator)
	}
	return {}
}

// JSON of a value; NaN and infinite doubles, which JSON can't hold, are `null`.
// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(require_results)
json_from_value :: proc(value: ^Feature_Value, allocator := context.allocator) -> serde_json.Value {
	switch &v in value {
	case Feature_Value_Null:
		return nil
	case bool:
		return v
	case u64:
		return v
	case i64:
		return serde_json.value_from_i64(v)
	case f64:
		return serde_json.value_from_f64(v)
	case string:
		return strings.clone(v, allocator)
	case [dynamic]Feature_Value:
		array := make(serde_json.Array, 0, len(v), allocator)
		for &element in v {
			append(&array, json_from_value(&element, allocator))
		}
		return array
	case ^Value_Object:
		return json_object(v, allocator)
	}
	return {}
}

// JSON of an object, its members in key order.
@(private = "file")
json_object :: proc(object: ^Value_Object, allocator := context.allocator) -> serde_json.Object {
	members := make(serde_json.Object, 0, sorted_map_len(object), allocator)
	it := sorted_map_iter(object)
	for key, value in sorted_map_iter_next(&it) {
		append(
			&members,
			serde_json.Member{key = strings.clone(key, allocator), value = json_from_value(value, allocator)},
		)
	}
	return members
}
