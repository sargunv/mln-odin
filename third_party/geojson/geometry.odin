package mln_third_party_geojson

import "base:runtime"
import "core:slice"
import "core:strings"

import "mln:support"
import serde_json "mln:third_party/serde_json"

// The underlying value for a `Geometry`, tagged by its `type` member in JSON.
// conversion_from_geo_types.odin makes one from the geometries of `geo_types`.
//
// A tree owns its arrays, all from one allocator: free it with
// `geometry_value_destroy`, copy it with `geometry_value_clone`.
Geometry_Value :: union #no_nil {
	Geometry_Value_Point,
	Geometry_Value_Multi_Point,
	Geometry_Value_Line_String,
	Geometry_Value_Multi_Line_String,
	Geometry_Value_Polygon,
	Geometry_Value_Multi_Polygon,
	Geometry_Value_Geometry_Collection,
}
// Point
//
// [GeoJSON Format Specification § 3.1.2](https://tools.ietf.org/html/rfc7946#section-3.1.2)
Geometry_Value_Point :: struct {
	coordinates: Point_Type, // Owned.
}
// MultiPoint
//
// [GeoJSON Format Specification § 3.1.3](https://tools.ietf.org/html/rfc7946#section-3.1.3)
Geometry_Value_Multi_Point :: struct {
	coordinates: [dynamic]Point_Type, // Owned.
}
// LineString
//
// [GeoJSON Format Specification § 3.1.4](https://tools.ietf.org/html/rfc7946#section-3.1.4)
Geometry_Value_Line_String :: struct {
	coordinates: Line_String_Type, // Owned.
}
// MultiLineString
//
// [GeoJSON Format Specification § 3.1.5](https://tools.ietf.org/html/rfc7946#section-3.1.5)
Geometry_Value_Multi_Line_String :: struct {
	coordinates: [dynamic]Line_String_Type, // Owned.
}
// Polygon
//
// [GeoJSON Format Specification § 3.1.6](https://tools.ietf.org/html/rfc7946#section-3.1.6)
Geometry_Value_Polygon :: struct {
	coordinates: Polygon_Type, // Owned.
}
// MultiPolygon
//
// [GeoJSON Format Specification § 3.1.7](https://tools.ietf.org/html/rfc7946#section-3.1.7)
Geometry_Value_Multi_Polygon :: struct {
	coordinates: [dynamic]Polygon_Type, // Owned.
}
// GeometryCollection
//
// [GeoJSON Format Specification § 3.1.8](https://tools.ietf.org/html/rfc7946#section-3.1.8)
Geometry_Value_Geometry_Collection :: struct {
	geometries: [dynamic]Geometry, // Owned.
}

geometry_value_type_name :: proc(v: ^Geometry_Value) -> string {
	switch _ in v {
	case Geometry_Value_Point:
		return "Point"
	case Geometry_Value_Multi_Point:
		return "MultiPoint"
	case Geometry_Value_Line_String:
		return "LineString"
	case Geometry_Value_Multi_Line_String:
		return "MultiLineString"
	case Geometry_Value_Polygon:
		return "Polygon"
	case Geometry_Value_Multi_Polygon:
		return "MultiPolygon"
	case Geometry_Value_Geometry_Collection:
		return "GeometryCollection"
	}
	return "Point"
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_make_line_string :: proc(value: []Position, allocator := context.allocator) -> Geometry_Value {
	coordinates := make([dynamic]Position, 0, len(value), allocator)
	append(&coordinates, ..value)
	return Geometry_Value_Line_String{coordinates = coordinates}
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_make_multi_point :: proc(value: []Position, allocator := context.allocator) -> Geometry_Value {
	coordinates := make([dynamic]Position, 0, len(value), allocator)
	append(&coordinates, ..value)
	return Geometry_Value_Multi_Point{coordinates = coordinates}
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_make_multi_line_string :: proc(value: [][]Position, allocator := context.allocator) -> Geometry_Value {
	return Geometry_Value_Multi_Line_String{coordinates = collect_lines(value, allocator)}
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_make_polygon :: proc(value: [][]Position, allocator := context.allocator) -> Geometry_Value {
	return Geometry_Value_Polygon{coordinates = collect_lines(value, allocator)}
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_make_multi_polygon :: proc(value: [][][]Position, allocator := context.allocator) -> Geometry_Value {
	coordinates := make([dynamic]Polygon_Type, 0, len(value), allocator)
	for polygon in value {
		append(&coordinates, collect_lines(polygon, allocator))
	}
	return Geometry_Value_Multi_Polygon{coordinates = coordinates}
}

// Takes ownership of the geometries of `value`. Returns memory from
// `allocator`; free it with `geometry_value_destroy`.
geometry_value_make_collection :: proc(value: []Geometry, allocator := context.allocator) -> Geometry_Value {
	geometries := make([dynamic]Geometry, 0, len(value), allocator)
	append(&geometries, ..value)
	return Geometry_Value_Geometry_Collection{geometries = geometries}
}

@(private = "file")
collect_lines :: proc(value: [][]Position, allocator: runtime.Allocator) -> [dynamic]Line_String_Type {
	lines := make([dynamic]Line_String_Type, 0, len(value), allocator)
	for line in value {
		coordinates := make([dynamic]Position, 0, len(line), allocator)
		append(&coordinates, ..line)
		append(&lines, coordinates)
	}
	return lines
}

// Writes the value as compact GeoJSON.
geometry_value_format :: proc(b: ^strings.Builder, v: ^Geometry_Value) {
	s := serde_json.Serializer {
		b = b,
	}
	geometry_value_to_json(&s, v)
}

// Returns memory from `allocator`; free it with `geometry_value_destroy`.
geometry_value_clone :: proc(v: ^Geometry_Value, allocator := context.allocator) -> Geometry_Value {
	switch &x in v {
	case Geometry_Value_Point:
		return Geometry_Value_Point{coordinates = position_clone(&x.coordinates, allocator)}
	case Geometry_Value_Multi_Point:
		return Geometry_Value_Multi_Point{coordinates = positions_clone(x.coordinates[:], allocator)}
	case Geometry_Value_Line_String:
		return Geometry_Value_Line_String{coordinates = positions_clone(x.coordinates[:], allocator)}
	case Geometry_Value_Multi_Line_String:
		return Geometry_Value_Multi_Line_String{coordinates = lines_clone(x.coordinates[:], allocator)}
	case Geometry_Value_Polygon:
		return Geometry_Value_Polygon{coordinates = lines_clone(x.coordinates[:], allocator)}
	case Geometry_Value_Multi_Polygon:
		coordinates := make([dynamic]Polygon_Type, 0, len(x.coordinates), allocator)
		for polygon in x.coordinates {
			append(&coordinates, lines_clone(polygon[:], allocator))
		}
		return Geometry_Value_Multi_Polygon{coordinates = coordinates}
	case Geometry_Value_Geometry_Collection:
		geometries := make([dynamic]Geometry, 0, len(x.geometries), allocator)
		for &g in x.geometries {
			append(&geometries, geometry_clone(&g, allocator))
		}
		return Geometry_Value_Geometry_Collection{geometries = geometries}
	}
	return {}
}

geometry_value_equal :: proc(a, b: ^Geometry_Value) -> bool {
	switch &x in a {
	case Geometry_Value_Point:
		y, ok := &b.(Geometry_Value_Point)
		return ok && position_equal(&x.coordinates, &y.coordinates)
	case Geometry_Value_Multi_Point:
		y, ok := &b.(Geometry_Value_Multi_Point)
		return ok && positions_equal(x.coordinates[:], y.coordinates[:])
	case Geometry_Value_Line_String:
		y, ok := &b.(Geometry_Value_Line_String)
		return ok && positions_equal(x.coordinates[:], y.coordinates[:])
	case Geometry_Value_Multi_Line_String:
		y, ok := &b.(Geometry_Value_Multi_Line_String)
		return ok && lines_equal(x.coordinates[:], y.coordinates[:])
	case Geometry_Value_Polygon:
		y, ok := &b.(Geometry_Value_Polygon)
		return ok && lines_equal(x.coordinates[:], y.coordinates[:])
	case Geometry_Value_Multi_Polygon:
		y, ok := &b.(Geometry_Value_Multi_Polygon)
		if !ok || len(x.coordinates) != len(y.coordinates) {
			return false
		}
		for polygon, i in x.coordinates {
			if !lines_equal(polygon[:], y.coordinates[i][:]) {
				return false
			}
		}
		return true
	case Geometry_Value_Geometry_Collection:
		y, ok := &b.(Geometry_Value_Geometry_Collection)
		if !ok || len(x.geometries) != len(y.geometries) {
			return false
		}
		for &g, i in x.geometries {
			if !geometry_equal(&g, &y.geometries[i]) {
				return false
			}
		}
		return true
	}
	return false
}

// Frees everything `v` owns, which came from `allocator`, and leaves an empty
// point.
geometry_value_destroy :: proc(v: ^Geometry_Value, allocator := context.allocator) {
	switch &x in v {
	case Geometry_Value_Point:
		position_destroy(&x.coordinates)
	case Geometry_Value_Multi_Point:
		positions_destroy(&x.coordinates)
	case Geometry_Value_Line_String:
		positions_destroy(&x.coordinates)
	case Geometry_Value_Multi_Line_String:
		lines_destroy(&x.coordinates)
	case Geometry_Value_Polygon:
		lines_destroy(&x.coordinates)
	case Geometry_Value_Multi_Polygon:
		polygons_destroy(&x.coordinates)
	case Geometry_Value_Geometry_Collection:
		geometries_destroy(&x.geometries, allocator)
	}
	v^ = Geometry_Value_Point{}
}

// Writes the `type` member, then the value's.
geometry_value_to_json :: proc(s: ^serde_json.Serializer, v: ^Geometry_Value) {
	serde_json.serializer_begin_object(s)
	geometry_value_fields_to_json(s, v)
	serde_json.serializer_end_object(s)
}

// Writes the members of `v` inside an object that the caller opened.
@(private = "file")
geometry_value_fields_to_json :: proc(s: ^serde_json.Serializer, v: ^Geometry_Value) {
	serde_json.serializer_key(s, "type")
	serde_json.serializer_str(s, geometry_value_type_name(v))
	switch &x in v {
	case Geometry_Value_Point:
		serde_json.serializer_key(s, "coordinates")
		position_to_json(s, &x.coordinates)
	case Geometry_Value_Multi_Point:
		serde_json.serializer_key(s, "coordinates")
		positions_to_json(s, x.coordinates[:])
	case Geometry_Value_Line_String:
		serde_json.serializer_key(s, "coordinates")
		positions_to_json(s, x.coordinates[:])
	case Geometry_Value_Multi_Line_String:
		serde_json.serializer_key(s, "coordinates")
		lines_to_json(s, x.coordinates[:])
	case Geometry_Value_Polygon:
		serde_json.serializer_key(s, "coordinates")
		lines_to_json(s, x.coordinates[:])
	case Geometry_Value_Multi_Polygon:
		serde_json.serializer_key(s, "coordinates")
		serde_json.serializer_begin_array(s)
		for polygon in x.coordinates {
			serde_json.serializer_element(s)
			lines_to_json(s, polygon[:])
		}
		serde_json.serializer_end_array(s)
	case Geometry_Value_Geometry_Collection:
		serde_json.serializer_key(s, "geometries")
		serde_json.serializer_begin_array(s)
		for &g in x.geometries {
			serde_json.serializer_element(s)
			geometry_to_json(s, &g)
		}
		serde_json.serializer_end_array(s)
	}
}

// Sets the members of `v` in `object`; a key it has keeps its place and takes
// the new value.
@(private = "file")
geometry_value_fields_to_value :: proc(object: ^Json_Object, v: ^Geometry_Value, allocator: runtime.Allocator) {
	object_set(object, "type", serde_json.value_from_str(geometry_value_type_name(v), allocator), allocator)
	switch &x in v {
	case Geometry_Value_Point:
		object_set(object, "coordinates", position_to_value(position_as_slice(&x.coordinates), allocator), allocator)
	case Geometry_Value_Multi_Point:
		object_set(object, "coordinates", positions_to_value(x.coordinates[:], allocator), allocator)
	case Geometry_Value_Line_String:
		object_set(object, "coordinates", positions_to_value(x.coordinates[:], allocator), allocator)
	case Geometry_Value_Multi_Line_String:
		object_set(object, "coordinates", lines_to_value(x.coordinates[:], allocator), allocator)
	case Geometry_Value_Polygon:
		object_set(object, "coordinates", lines_to_value(x.coordinates[:], allocator), allocator)
	case Geometry_Value_Multi_Polygon:
		polygons := make(serde_json.Array, 0, len(x.coordinates), allocator)
		for polygon in x.coordinates {
			append(&polygons, lines_to_value(polygon[:], allocator))
		}
		object_set(object, "coordinates", polygons, allocator)
	case Geometry_Value_Geometry_Collection:
		geometries := make(serde_json.Array, 0, len(x.geometries), allocator)
		for &g in x.geometries {
			append(&geometries, geometry_to_value(&g, allocator))
		}
		object_set(object, "geometries", geometries, allocator)
	}
}

// The object of `bbox`, the value's members, then the foreign members, a later
// member replacing the value of an earlier one with its name.
@(private)
geometry_to_value :: proc(g: ^Geometry, allocator: runtime.Allocator) -> Json_Value {
	object := serde_json.object_make(allocator)
	if bbox, ok := g.bbox.?; ok {
		object_set(&object, "bbox", position_to_value(bbox[:], allocator), allocator)
	}
	geometry_value_fields_to_value(&object, &g.value, allocator)
	if foreign_members, ok := g.foreign_members.?; ok {
		for m in foreign_members {
			object_set(&object, m.key, serde_json.value_clone(m.value, allocator), allocator)
		}
	}
	return object
}

// Sets the member `key`, which is copied, to `value`, which it takes, freeing
// the value it replaces.
@(private)
object_set :: proc(object: ^Json_Object, key: string, value: Json_Value, allocator: runtime.Allocator) {
	if old, replaced := serde_json.object_insert(object, strings.clone(key, allocator), value); replaced {
		serde_json.value_destroy(&old, allocator)
	}
}

@(private)
position_to_value :: proc(numbers: []f64, allocator: runtime.Allocator) -> Json_Value {
	array := make(serde_json.Array, 0, len(numbers), allocator)
	for x in numbers {
		append(&array, serde_json.value_from_f64(x))
	}
	return array
}

@(private = "file")
positions_to_value :: proc(positions: []Position, allocator: runtime.Allocator) -> Json_Value {
	array := make(serde_json.Array, 0, len(positions), allocator)
	for &p in positions {
		append(&array, position_to_value(position_as_slice(&p), allocator))
	}
	return array
}

@(private = "file")
lines_to_value :: proc(lines: []Line_String_Type, allocator: runtime.Allocator) -> Json_Value {
	array := make(serde_json.Array, 0, len(lines), allocator)
	for line in lines {
		append(&array, positions_to_value(line[:], allocator))
	}
	return array
}

@(private = "file")
positions_to_json :: proc(s: ^serde_json.Serializer, positions: []Position) {
	serde_json.serializer_begin_array(s)
	for &p in positions {
		serde_json.serializer_element(s)
		position_to_json(s, &p)
	}
	serde_json.serializer_end_array(s)
}

@(private = "file")
lines_to_json :: proc(s: ^serde_json.Serializer, lines: []Line_String_Type) {
	serde_json.serializer_begin_array(s)
	for line in lines {
		serde_json.serializer_element(s)
		positions_to_json(s, line[:])
	}
	serde_json.serializer_end_array(s)
}

@(private = "file")
positions_clone :: proc(positions: []Position, allocator: runtime.Allocator) -> [dynamic]Position {
	c := make([dynamic]Position, 0, len(positions), allocator)
	for &p in positions {
		append(&c, position_clone(&p, allocator))
	}
	return c
}

@(private = "file")
lines_clone :: proc(lines: []Line_String_Type, allocator: runtime.Allocator) -> [dynamic]Line_String_Type {
	c := make([dynamic]Line_String_Type, 0, len(lines), allocator)
	for line in lines {
		append(&c, positions_clone(line[:], allocator))
	}
	return c
}

@(private = "file")
positions_equal :: proc(a, b: []Position) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &p, i in a {
		if !position_equal(&p, &b[i]) {
			return false
		}
	}
	return true
}

@(private = "file")
lines_equal :: proc(a, b: []Line_String_Type) -> bool {
	if len(a) != len(b) {
		return false
	}
	for line, i in a {
		if !positions_equal(line[:], b[i][:]) {
			return false
		}
	}
	return true
}

@(private)
positions_destroy :: proc(positions: ^[dynamic]Position) {
	support.destroy_all(positions[:], position_destroy)
	delete(positions^)
	positions^ = nil
}

@(private)
lines_destroy :: proc(lines: ^[dynamic]Line_String_Type) {
	support.destroy_all(lines[:], positions_destroy)
	delete(lines^)
	lines^ = nil
}

@(private)
polygons_destroy :: proc(polygons: ^[dynamic]Polygon_Type) {
	support.destroy_all(polygons[:], lines_destroy)
	delete(polygons^)
	polygons^ = nil
}

@(private)
geometries_destroy :: proc(geometries: ^[dynamic]Geometry, allocator: runtime.Allocator) {
	support.destroy_all(geometries[:], geometry_destroy, allocator)
	delete(geometries^)
	geometries^ = nil
}

// Geometry Object
//
// [GeoJSON Format Specification § 3.1](https://tools.ietf.org/html/rfc7946#section-3.1)
//
// ## Examples
//
// Constructing a `Geometry` (the long way):
//
//	geometry := Geometry {
//		// `value` corresponds to the 'type' and 'coordinates' field.
//		value = Geometry_Value_Point{coordinates = position_from_array2_f64({7.428959, 1.513394})},
//	}
//
// Constructors make this more concise: `geometry_make_point(position_from_array2_f64({1.23, 3.45}))`.
//
// `geometry_format` writes a `Geometry` as a GeoJSON string
// (`{"type":"Point","coordinates":[1.23,3.45]}`), `geometry_from_str`
// reads one.
//
// A tree owns its arrays, strings and JSON values, all from one allocator:
// free it with `geometry_destroy`, copy it with `geometry_clone`.
Geometry :: struct {
	// Bounding Box
	//
	// [GeoJSON Format Specification § 5](https://tools.ietf.org/html/rfc7946#section-5)
	bbox:            Maybe(Bbox), // Owned.
	value:           Geometry_Value, // Owned.
	// Foreign Members
	//
	// [GeoJSON Format Specification § 6](https://tools.ietf.org/html/rfc7946#section-6.1)
	//
	// See the package's foreign members documentation (lib.odin) for
	// details, including limitations on key names.
	foreign_members: Maybe(Json_Object), // Owned.
}

// Takes ownership of `value`.
geometry_make_point :: proc(value: Position) -> Geometry {
	return Geometry{value = Geometry_Value_Point{coordinates = value}}
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_destroy`.
geometry_make_line_string :: proc(value: []Position, allocator := context.allocator) -> Geometry {
	return Geometry{value = geometry_value_make_line_string(value, allocator)}
}

// Takes ownership of the positions of `value`. Returns memory from
// `allocator`; free it with `geometry_destroy`.
geometry_make_multi_point :: proc(value: []Position, allocator := context.allocator) -> Geometry {
	return Geometry{value = geometry_value_make_multi_point(value, allocator)}
}

// Takes ownership of the geometries of `value`. Returns memory from
// `allocator`; free it with `geometry_destroy`.
geometry_make_collection :: proc(value: []Geometry, allocator := context.allocator) -> Geometry {
	return Geometry{value = geometry_value_make_collection(value, allocator)}
}

// Reads the JSON text `s`. Returns memory from `allocator`; free it with
// `geometry_destroy`.
geometry_from_str :: proc(s: string, allocator := context.allocator) -> (geometry: Geometry, err: Error) {
	json_err: serde_json.Error
	geometry, json_err = geometry_from_json_str(s, allocator)
	return geometry, error_from_serde_json_error(json_err)
}

// Returns memory from `allocator`; free it with `geometry_destroy`.
geometry_clone :: proc(g: ^Geometry, allocator := context.allocator) -> Geometry {
	c: Geometry
	if bbox, ok := g.bbox.?; ok {
		c.bbox = bbox_clone(bbox[:], allocator)
	}
	c.value = geometry_value_clone(&g.value, allocator)
	if foreign_members, ok := g.foreign_members.?; ok {
		c.foreign_members = object_clone(foreign_members, allocator)
	}
	return c
}

geometry_equal :: proc(a, b: ^Geometry) -> bool {
	return(
		maybe_bbox_equal(a.bbox, b.bbox) &&
		geometry_value_equal(&a.value, &b.value) &&
		maybe_object_equal(a.foreign_members, b.foreign_members) \
	)
}

// Frees everything `g` owns, which came from `allocator`.
geometry_destroy :: proc(g: ^Geometry, allocator := context.allocator) {
	maybe_bbox_destroy(&g.bbox)
	geometry_value_destroy(&g.value, allocator)
	maybe_object_destroy(&g.foreign_members, allocator)
	g^ = {}
}

// Writes `bbox` when it is set, the value's members, then the foreign members
// when they are set.
geometry_to_json :: proc(s: ^serde_json.Serializer, g: ^Geometry) {
	serde_json.serializer_begin_object(s)
	if bbox, ok := g.bbox.?; ok {
		serde_json.serializer_key(s, "bbox")
		f64_seq_to_json(s, bbox[:])
	}
	geometry_value_fields_to_json(s, &g.value)
	if foreign_members, ok := g.foreign_members.?; ok {
		foreign_members_to_json(s, foreign_members)
	}
	serde_json.serializer_end_object(s)
}

// Returns memory from `allocator`; free it with `geometry_destroy`.
geometry_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator := context.allocator,
) -> (
	geometry: Geometry,
	err: serde_json.Error,
) {
	raw := deserialize_raw_geometry_deserialize(d, allocator) or_return
	geometry_err: Error
	geometry, geometry_err = geometry_try_from_raw_geometry(raw, allocator)
	return geometry, error_as_custom(geometry_err)
}

// Returns memory from `allocator`; free it with `geometry_destroy`.
geometry_from_json :: proc(
	v: serde_json.Value,
	allocator := context.allocator,
) -> (
	geometry: Geometry,
	err: serde_json.Error,
) {
	raw := deserialize_raw_geometry_from_json(v, allocator) or_return
	geometry_err: Error
	geometry, geometry_err = geometry_try_from_raw_geometry(raw, allocator)
	return geometry, error_as_custom(geometry_err)
}

// Reads the JSON text `s`: one geometry, and only whitespace after it. Returns
// memory from `allocator`; free it with `geometry_destroy`.
geometry_from_json_str :: proc(
	s: string,
	allocator := context.allocator,
) -> (
	geometry: Geometry,
	err: serde_json.Error,
) {
	d := serde_json.deserializer_from_str(s, allocator)
	defer serde_json.deserializer_destroy(&d)
	geometry = geometry_deserialize(&d, allocator) or_return
	if err = serde_json.deserializer_end(&d); err != nil {
		geometry_destroy(&geometry, allocator)
		return {}, err
	}
	return geometry, nil
}

// `err` as a reader's error: its text, and no position yet. Nil stays nil.
@(private)
error_as_custom :: proc(err: Error) -> serde_json.Error {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return serde_json.error_custom(strings.to_string(b))
}

@(private)
foreign_members_to_json :: proc(s: ^serde_json.Serializer, foreign_members: Json_Object) {
	for m in foreign_members {
		serde_json.serializer_key(s, m.key)
		serde_json.serializer_value(s, m.value)
	}
}

@(private)
bbox_clone :: proc(bbox: []f64, allocator: runtime.Allocator) -> Bbox {
	c := make(Bbox, len(bbox), len(bbox), allocator)
	copy(c[:], bbox)
	return c
}

@(private)
object_clone :: proc(object: Json_Object, allocator: runtime.Allocator) -> Json_Object {
	c, _ := serde_json.value_clone(object, allocator).(serde_json.Object)
	return c
}

@(private)
maybe_bbox_equal :: proc(a, b: Maybe(Bbox)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	return x_ok == y_ok && slice.equal(x[:], y[:])
}

@(private)
maybe_object_equal :: proc(a, b: Maybe(Json_Object)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	return x_ok == y_ok && serde_json.value_equal(x, y)
}

@(private)
maybe_bbox_destroy :: proc(bbox: ^Maybe(Bbox)) {
	if b, ok := &bbox.?; ok {
		delete(b^)
	}
	bbox^ = nil
}

@(private)
maybe_object_destroy :: proc(object: ^Maybe(Json_Object), allocator: runtime.Allocator) {
	if o, ok := &object.?; ok {
		serde_json.object_destroy(o, allocator)
	}
	object^ = nil
}

Deserialize_Geometry_Type :: enum u8 {
	Point,
	Line_String,
	Polygon,
	Multi_Point,
	Multi_Line_String,
	Multi_Polygon,
	Geometry_Collection,
}

// The names in JSON, in the order that errors list them.
@(private = "file", rodata)
deserialize_geometry_type_names := [Deserialize_Geometry_Type]string {
	.Point               = "Point",
	.Line_String         = "LineString",
	.Polygon             = "Polygon",
	.Multi_Point         = "MultiPoint",
	.Multi_Line_String   = "MultiLineString",
	.Multi_Polygon       = "MultiPolygon",
	.Geometry_Collection = "GeometryCollection",
}

// Writes the type's name in JSON.
deserialize_geometry_type_format :: proc(b: ^strings.Builder, t: Deserialize_Geometry_Type) {
	strings.write_string(b, deserialize_geometry_type_names[t])
}

// The coordinates of a geometry whose type is not known yet: zero-dimensional
// (a `Position`), one-dimensional (`[dynamic]Position`), two- and
// three-dimensional.
@(private)
Deserialize_Coordinates :: union #no_nil {
	Position,
	[dynamic]Position,
	[dynamic][dynamic]Position,
	[dynamic][dynamic][dynamic]Position,
}

@(private)
deserialize_coordinates_dimensions :: proc(coordinates: ^Deserialize_Coordinates) -> u8 {
	switch _ in coordinates {
	case Position:
		return 0
	case [dynamic]Position:
		return 1
	case [dynamic][dynamic]Position:
		return 2
	case [dynamic][dynamic][dynamic]Position:
		return 3
	}
	return 0
}

@(private)
deserialize_coordinates_destroy :: proc(coordinates: ^Deserialize_Coordinates) {
	switch &x in coordinates {
	case Position:
		position_destroy(&x)
	case [dynamic]Position:
		positions_destroy(&x)
	case [dynamic][dynamic]Position:
		lines_destroy(&x)
	case [dynamic][dynamic][dynamic]Position:
		polygons_destroy(&x)
	}
}

// While parsing the coordinates field, the next element will be either an
// individual Float or a (potentially nested) sequence of floats.
@(private = "file")
Coords_Element :: union #no_nil {
	f64,
	Deserialize_Coordinates,
}

@(private = "file")
COORDS_ELEMENT_EXPECTING :: "a coordinate element (number or array)"

@(private)
deserialize_coordinates_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	coordinates: Deserialize_Coordinates,
	err: serde_json.Error,
) {
	element := coords_element_deserialize(d, allocator) or_return
	ok: bool
	if coordinates, ok = element.(Deserialize_Coordinates); !ok {
		return {}, serde_json.error_custom("expected array, got number")
	}
	return coordinates, nil
}

// A number, or an array of numbers or of such arrays.
@(private = "file")
coords_element_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	element: Coords_Element,
	err: serde_json.Error,
) {
	c, ok := serde_json.deserializer_parse_whitespace(d)
	if !ok {
		return {}, serde_json.deserializer_peek_error(d, .Eof_While_Parsing_Value)
	}
	visit_err: serde_json.Error
	switch c {
	case 'n':
		serde_json.deserializer_eat_char(d)
		serde_json.deserializer_parse_ident(d, "ull") or_return
		visit_err = serde_json.error_invalid_type(serde_json.Unexpected_Unit{}, COORDS_ELEMENT_EXPECTING)
	case 't':
		serde_json.deserializer_eat_char(d)
		serde_json.deserializer_parse_ident(d, "rue") or_return
		visit_err = serde_json.error_invalid_type(true, COORDS_ELEMENT_EXPECTING)
	case 'f':
		serde_json.deserializer_eat_char(d)
		serde_json.deserializer_parse_ident(d, "alse") or_return
		visit_err = serde_json.error_invalid_type(false, COORDS_ELEMENT_EXPECTING)
	case '-':
		serde_json.deserializer_eat_char(d)
		n := serde_json.deserializer_parse_any_number(d, false) or_return
		x, _ := serde_json.value_as_f64(n)
		return x, nil
	case '0' ..= '9':
		n := serde_json.deserializer_parse_any_number(d, true) or_return
		x, _ := serde_json.value_as_f64(n)
		return x, nil
	case '"':
		serde_json.deserializer_eat_char(d)
		s := serde_json.deserializer_parse_str(d, context.temp_allocator) or_return
		visit_err = serde_json.error_invalid_type(serde_json.Unexpected_Str(s), COORDS_ELEMENT_EXPECTING)
	case '[':
		serde_json.deserializer_enter_recursion(d) or_return
		serde_json.deserializer_eat_char(d)
		coords: Deserialize_Coordinates
		coords, visit_err = coords_element_visit_seq(d, allocator)
		serde_json.deserializer_leave_recursion(d)
		end_err := serde_json.deserializer_end_seq(d)
		if visit_err == nil {
			if end_err == nil {
				return coords, nil
			}
			deserialize_coordinates_destroy(&coords)
			visit_err = end_err
		}
	case '{':
		serde_json.deserializer_enter_recursion(d) or_return
		serde_json.deserializer_eat_char(d)
		// None of the object is read.
		visit_err = serde_json.error_invalid_type(serde_json.Unexpected_Map{}, COORDS_ELEMENT_EXPECTING)
		serde_json.deserializer_leave_recursion(d)
		_ = serde_json.deserializer_end_map(d)
	case:
		visit_err = serde_json.deserializer_peek_error(d, .Expected_Some_Value)
	}
	return {}, serde_json.deserializer_fix_position(d, visit_err)
}

// The elements of an array, read by what its first element is.
@(private = "file")
coords_element_visit_seq :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	coords: Deserialize_Coordinates,
	err: serde_json.Error,
) {
	first := true
	more := serde_json.deserializer_seq_has_next_element(d, &first) or_return
	if !more {
		// Empty array [] - treat as OneDimensional([])
		return make([dynamic]Position, allocator), nil
	}
	element := coords_element_deserialize(d, allocator) or_return
	switch e in element {
	case f64:
		// First element is a float -> this is a position [x, y, ...]
		position: Position
		position_push(&position, e, allocator)
		if err = position_deserialize_rest(d, &first, &position, allocator); err != nil {
			position_destroy(&position)
			return {}, err
		}
		return position, nil
	case Deserialize_Coordinates:
		// First element is a sequence, collect the rest of the elements.
		switch c in e {
		case Position:
			positions_1d := make([dynamic]Position, allocator)
			append(&positions_1d, c)
			if err = deserialize_seq_rest(d, &first, &positions_1d, position_deserialize, allocator); err != nil {
				positions_destroy(&positions_1d)
				return {}, err
			}
			return positions_1d, nil
		case [dynamic]Position:
			positions_2d := make([dynamic][dynamic]Position, allocator)
			append(&positions_2d, c)
			if err = deserialize_seq_rest(d, &first, &positions_2d, deserialize_line_element, allocator); err != nil {
				lines_destroy(&positions_2d)
				return {}, err
			}
			return positions_2d, nil
		case [dynamic][dynamic]Position:
			positions_3d := make([dynamic][dynamic][dynamic]Position, allocator)
			append(&positions_3d, c)
			if err = deserialize_seq_rest(d, &first, &positions_3d, deserialize_lines_element, allocator); err != nil {
				polygons_destroy(&positions_3d)
				return {}, err
			}
			return positions_3d, nil
		case [dynamic][dynamic][dynamic]Position:
			too_deep := c
			polygons_destroy(&too_deep)
			return {}, serde_json.error_custom("coordinate nesting too deep")
		}
	}
	return {}, nil
}

// Appends the array's other elements to `items`. On error the caller frees
// `items`.
@(private)
deserialize_seq_rest :: proc(
	d: ^serde_json.Deserializer,
	first: ^bool,
	items: ^[dynamic]$T,
	read: proc(d: ^serde_json.Deserializer, allocator: runtime.Allocator) -> (T, serde_json.Error),
	allocator: runtime.Allocator,
) -> serde_json.Error {
	for serde_json.deserializer_seq_has_next_element(d, first) or_return {
		item := read(d, allocator) or_return
		append(items, item)
	}
	return nil
}

// An array, each element read by `read` and, on error, freed by `destroy`.
// Returns memory from `allocator`.
@(private)
deserialize_list :: proc(
	d: ^serde_json.Deserializer,
	read: proc(d: ^serde_json.Deserializer, allocator: runtime.Allocator) -> ($T, serde_json.Error),
	destroy: proc(item: ^T, allocator: runtime.Allocator),
	allocator: runtime.Allocator,
) -> (
	items: [dynamic]T,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_seq(d, "a sequence") or_return
	items = make([dynamic]T, allocator)
	first := true
	visit_err := deserialize_seq_rest(d, &first, &items, read, allocator)
	if err = serde_json.deserializer_finish_seq(d, visit_err); err != nil {
		for &item in items {
			destroy(&item, allocator)
		}
		delete(items)
		return nil, err
	}
	return items, nil
}

// An array, each element read by `read` and, on error, freed by `destroy`.
// Returns memory from `allocator`.
@(private)
list_from_json :: proc(
	v: serde_json.Value,
	read: proc(v: serde_json.Value, allocator: runtime.Allocator) -> ($T, serde_json.Error),
	destroy: proc(item: ^T, allocator: runtime.Allocator),
	allocator: runtime.Allocator,
) -> (
	items: [dynamic]T,
	err: serde_json.Error,
) {
	array, ok := v.(serde_json.Array)
	if !ok {
		return nil, serde_json.error_invalid_type(serde_json.value_unexpected(v), "a sequence")
	}
	items = make([dynamic]T, 0, len(array), allocator)
	for element in array {
		item, item_err := read(element, allocator)
		if item_err != nil {
			for &x in items {
				destroy(&x, allocator)
			}
			delete(items)
			return nil, item_err
		}
		append(&items, item)
	}
	return items, nil
}

@(private = "file")
deserialize_line_element :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	[dynamic]Position,
	serde_json.Error,
) {
	return deserialize_list(d, position_deserialize, position_destroy_with, allocator)
}

@(private = "file")
deserialize_lines_element :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	[dynamic][dynamic]Position,
	serde_json.Error,
) {
	return deserialize_list(d, deserialize_line_element, line_destroy_with, allocator)
}

@(private = "file")
position_destroy_with :: proc(p: ^Position, _: runtime.Allocator) {
	position_destroy(p)
}

@(private = "file")
line_destroy_with :: proc(line: ^[dynamic]Position, _: runtime.Allocator) {
	positions_destroy(line)
}

@(private)
deserialize_coordinates_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	coordinates: Deserialize_Coordinates,
	err: serde_json.Error,
) {
	element := coords_element_from_json(v, allocator) or_return
	ok: bool
	if coordinates, ok = element.(Deserialize_Coordinates); !ok {
		return {}, serde_json.error_custom("expected array, got number")
	}
	return coordinates, nil
}

@(private = "file")
coords_element_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	element: Coords_Element,
	err: serde_json.Error,
) {
	switch x in v {
	case nil:
		return {}, serde_json.error_invalid_type(serde_json.Unexpected_Unit{}, COORDS_ELEMENT_EXPECTING)
	case bool:
		return {}, serde_json.error_invalid_type(x, COORDS_ELEMENT_EXPECTING)
	case u64:
		return f64(x), nil
	case i64:
		return f64(x), nil
	case f64:
		return x, nil
	case string:
		return {}, serde_json.error_invalid_type(serde_json.Unexpected_Str(x), COORDS_ELEMENT_EXPECTING)
	case serde_json.Array:
		return coords_element_visit_seq_from_json(x[:], allocator) or_return, nil
	case serde_json.Object:
		return {}, serde_json.error_invalid_type(serde_json.Unexpected_Map{}, COORDS_ELEMENT_EXPECTING)
	}
	return {}, nil
}

// The elements of an array, read by what its first element is.
@(private = "file")
coords_element_visit_seq_from_json :: proc(
	elements: []serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	coords: Deserialize_Coordinates,
	err: serde_json.Error,
) {
	if len(elements) == 0 {
		// Empty array [] - treat as OneDimensional([])
		return make([dynamic]Position, allocator), nil
	}
	element := coords_element_from_json(elements[0], allocator) or_return
	rest := elements[1:]
	switch e in element {
	case f64:
		// First element is a float -> this is a position [x, y, ...]
		position: Position
		position_push(&position, e, allocator)
		if err = position_extend_from_json(&position, rest, allocator); err != nil {
			position_destroy(&position)
			return {}, err
		}
		return position, nil
	case Deserialize_Coordinates:
		// First element is a sequence, collect the rest of the elements.
		switch c in e {
		case Position:
			positions_1d := make([dynamic]Position, allocator)
			append(&positions_1d, c)
			if err = json_rest(rest, &positions_1d, position_from_json, allocator); err != nil {
				positions_destroy(&positions_1d)
				return {}, err
			}
			return positions_1d, nil
		case [dynamic]Position:
			positions_2d := make([dynamic][dynamic]Position, allocator)
			append(&positions_2d, c)
			if err = json_rest(rest, &positions_2d, line_element_from_json, allocator); err != nil {
				lines_destroy(&positions_2d)
				return {}, err
			}
			return positions_2d, nil
		case [dynamic][dynamic]Position:
			positions_3d := make([dynamic][dynamic][dynamic]Position, allocator)
			append(&positions_3d, c)
			if err = json_rest(rest, &positions_3d, lines_element_from_json, allocator); err != nil {
				polygons_destroy(&positions_3d)
				return {}, err
			}
			return positions_3d, nil
		case [dynamic][dynamic][dynamic]Position:
			too_deep := c
			polygons_destroy(&too_deep)
			return {}, serde_json.error_custom("coordinate nesting too deep")
		}
	}
	return {}, nil
}

// Appends the elements `rest` to `items`, each read by `read`. On error the
// caller frees `items`.
@(private = "file")
json_rest :: proc(
	rest: []serde_json.Value,
	items: ^[dynamic]$T,
	read: proc(v: serde_json.Value, allocator: runtime.Allocator) -> (T, serde_json.Error),
	allocator: runtime.Allocator,
) -> serde_json.Error {
	for next in rest {
		item := read(next, allocator) or_return
		append(items, item)
	}
	return nil
}

@(private = "file")
line_element_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	[dynamic]Position,
	serde_json.Error,
) {
	return list_from_json(v, position_from_json, position_destroy_with, allocator)
}

@(private = "file")
lines_element_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	[dynamic][dynamic]Position,
	serde_json.Error,
) {
	return list_from_json(v, line_element_from_json, line_destroy_with, allocator)
}

// What a geometry object can have, read before it is known to be valid. Owns
// its fields, all from one allocator; free it with
// `deserialize_raw_geometry_destroy`.
@(private)
Deserialize_Raw_Geometry :: struct {
	type:            Deserialize_Geometry_Type `debug:"r#type"`,
	coordinates:     Maybe(Deserialize_Coordinates), // Owned.
	geometries:      Maybe([dynamic]Geometry), // Owned.
	bbox:            Maybe(Bbox), // Owned.
	// All other members
	foreign_members: Maybe(Json_Object), // Owned.
}

// Frees everything `raw` owns, which came from `allocator`.
@(private)
deserialize_raw_geometry_destroy :: proc(raw: ^Deserialize_Raw_Geometry, allocator: runtime.Allocator) {
	if c, ok := &raw.coordinates.?; ok {
		deserialize_coordinates_destroy(c)
	}
	if g, ok := &raw.geometries.?; ok {
		geometries_destroy(g, allocator)
	}
	maybe_bbox_destroy(&raw.bbox)
	maybe_object_destroy(&raw.foreign_members, allocator)
	raw^ = {}
}

@(private)
deserialize_raw_geometry_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	raw: Deserialize_Raw_Geometry,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_map(d, "Geometry object") or_return
	visit_err := raw_geometry_visit_map(d, &raw, allocator)
	if err = serde_json.deserializer_finish_map(d, visit_err); err != nil {
		deserialize_raw_geometry_destroy(&raw, allocator)
		return {}, err
	}
	return raw, nil
}

@(private = "file")
raw_geometry_visit_map :: proc(
	d: ^serde_json.Deserializer,
	raw: ^Deserialize_Raw_Geometry,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_coordinates, has_geometries, has_bbox: bool
	collect := make([dynamic]serde_json.Member, allocator)
	defer flat_map_destroy(&collect, allocator)
	first := true
	for serde_json.deserializer_map_has_next_key(d, &first) or_return {
		key := serde_json.deserializer_map_key(d) or_return
		switch key {
		case "type":
			if has_type {
				return serde_json.error_duplicate_field("type")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			raw.type = serde_json.read_enum(d, &deserialize_geometry_type_names) or_return
			has_type = true
		case "coordinates":
			if has_coordinates {
				return serde_json.error_duplicate_field("coordinates")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			if serde_json.deserializer_option(d) or_return {
				raw.coordinates = deserialize_coordinates_deserialize(d, allocator) or_return
			}
			has_coordinates = true
		case "geometries":
			if has_geometries {
				return serde_json.error_duplicate_field("geometries")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			if serde_json.deserializer_option(d) or_return {
				raw.geometries = deserialize_geometries(d, allocator) or_return
			}
			has_geometries = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			raw.bbox = read_maybe_bbox(d, allocator) or_return
			has_bbox = true
		case:
			deserialize_flat_map_entry(d, &collect, key, allocator) or_return
		}
	}
	if !has_type {
		return serde_json.error_missing_field("type")
	}
	raw.foreign_members = flat_map_take(&collect, allocator)
	return nil
}

@(private)
deserialize_raw_geometry_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	raw: Deserialize_Raw_Geometry,
	err: serde_json.Error,
) {
	object, ok := v.(serde_json.Object)
	if !ok {
		return {}, serde_json.error_invalid_type(serde_json.value_unexpected(v), "Geometry object")
	}
	if err = raw_geometry_visit_object(object, &raw, allocator); err != nil {
		deserialize_raw_geometry_destroy(&raw, allocator)
		return {}, err
	}
	return raw, nil
}

@(private = "file")
raw_geometry_visit_object :: proc(
	object: serde_json.Object,
	raw: ^Deserialize_Raw_Geometry,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_coordinates, has_geometries, has_bbox: bool
	collect := make([dynamic]serde_json.Member, allocator)
	defer flat_map_destroy(&collect, allocator)
	for m in object {
		switch m.key {
		case "type":
			if has_type {
				return serde_json.error_duplicate_field("type")
			}
			raw.type = serde_json.read_enum(m.value, &deserialize_geometry_type_names) or_return
			has_type = true
		case "coordinates":
			if has_coordinates {
				return serde_json.error_duplicate_field("coordinates")
			}
			if m.value != nil {
				raw.coordinates = deserialize_coordinates_from_json(m.value, allocator) or_return
			}
			has_coordinates = true
		case "geometries":
			if has_geometries {
				return serde_json.error_duplicate_field("geometries")
			}
			if m.value != nil {
				raw.geometries = geometries_from_json(m.value, allocator) or_return
			}
			has_geometries = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			raw.bbox = read_maybe_bbox(m.value, allocator) or_return
			has_bbox = true
		case:
			flat_map_entry_from_json(&collect, m, allocator)
		}
	}
	if !has_type {
		return serde_json.error_missing_field("type")
	}
	raw.foreign_members = flat_map_take(&collect, allocator)
	return nil
}

// The numbers of a `bbox` member, nil for a null.
@(private)
read_maybe_bbox :: proc(
	source: serde_json.Source,
	allocator: runtime.Allocator,
) -> (
	bbox: Maybe(Bbox),
	err: serde_json.Error,
) {
	if !(serde_json.read_option(source) or_return) {
		return nil, nil
	}
	return serde_json.read_list(source, serde_json.read_f64, nil, allocator) or_return, nil
}

@(private)
deserialize_geometries :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	geometries: [dynamic]Geometry,
	err: serde_json.Error,
) {
	return deserialize_list(d, geometry_deserialize, geometry_destroy, allocator)
}

@(private)
geometries_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	geometries: [dynamic]Geometry,
	err: serde_json.Error,
) {
	return list_from_json(v, geometry_from_json, geometry_destroy, allocator)
}

// Appends a copy of `key` and its value, which it reads, to the foreign members
// `collect`.
@(private)
deserialize_flat_map_entry :: proc(
	d: ^serde_json.Deserializer,
	collect: ^[dynamic]serde_json.Member,
	key: string,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	serde_json.deserializer_parse_object_colon(d) or_return
	value := serde_json.deserializer_any_value(d) or_return
	append(collect, serde_json.Member{key = strings.clone(key, allocator), value = value})
	return nil
}

// Appends a copy of `m` to the foreign members `collect`.
@(private)
flat_map_entry_from_json :: proc(
	collect: ^[dynamic]serde_json.Member,
	m: serde_json.Member,
	allocator: runtime.Allocator,
) {
	append(
		collect,
		serde_json.Member{key = strings.clone(m.key, allocator), value = serde_json.value_clone(m.value, allocator)},
	)
}

// The foreign members, taken out of `collect`: never nil, and empty when there
// are none. A key named twice keeps its first place and its last value.
@(private)
flat_map_take :: proc(collect: ^[dynamic]serde_json.Member, allocator: runtime.Allocator) -> Maybe(Json_Object) {
	object := serde_json.object_from_iter(collect[:], allocator)
	clear(collect)
	return object
}

// Frees the members left in `collect`, and `collect`.
@(private)
flat_map_destroy :: proc(collect: ^[dynamic]serde_json.Member, allocator: runtime.Allocator) {
	for &m in collect {
		delete(m.key, allocator)
		serde_json.value_destroy(&m.value, allocator)
	}
	delete(collect^)
	collect^ = nil
}

// Checks `raw`, and moves its fields into a `Geometry`. Takes ownership of
// `raw`, whose fields came from `allocator`. Returns memory from `allocator`;
// free it with `geometry_destroy`.
@(private)
geometry_try_from_raw_geometry :: proc(
	raw: Deserialize_Raw_Geometry,
	allocator := context.allocator,
) -> (
	geometry: Geometry,
	err: Error,
) {
	raw := raw
	defer deserialize_raw_geometry_destroy(&raw, allocator)
	normalize_foreign_members(&raw.foreign_members, allocator)

	value: Geometry_Value
	if raw.type == .Geometry_Collection {
		geometries, ok := raw.geometries.?
		if !ok {
			return {}, Error_Geometry_Collection_Without_Geometries_Key{}
		}
		raw.geometries = nil
		value = Geometry_Value_Geometry_Collection{geometries}
	} else {
		value = geometry_value_take_coordinates(&raw, allocator) or_return
	}

	geometry = Geometry {
		bbox            = raw.bbox,
		value           = value,
		foreign_members = raw.foreign_members,
	}
	raw.bbox = nil
	raw.foreign_members = nil
	return geometry, nil
}

// The value of a geometry that is no collection, whose coordinates it takes
// out of `raw`. Empty coordinates read as one-dimensional, whatever the type.
// Returns memory from `allocator`, which is also where `raw`'s came from.
@(private = "file")
geometry_value_take_coordinates :: proc(
	raw: ^Deserialize_Raw_Geometry,
	allocator: runtime.Allocator,
) -> (
	value: Geometry_Value,
	err: Error,
) {
	coordinates, ok := raw.coordinates.?
	if !ok {
		return {}, Error_Geometry_Without_Coordinates_Key{raw.type}
	}
	// A geometry with `geometries` as well is refused.
	if raw.geometries == nil {
		switch &c in coordinates {
		case Position:
			if raw.type == .Point {
				if count := position_len(&c); count < 2 {
					return {}, Error_Position_Too_Short(count)
				}
				raw.coordinates = nil
				return Geometry_Value_Point{c}, nil
			}
		case [dynamic]Position:
			#partial switch raw.type {
			case .Line_String:
				raw.coordinates = nil
				return Geometry_Value_Line_String{c}, nil
			case .Multi_Point:
				raw.coordinates = nil
				return Geometry_Value_Multi_Point{c}, nil
			}
			if len(c) == 0 {
				#partial switch raw.type {
				case .Point:
					return {}, Error_Position_Too_Short(0)
				case .Polygon:
					return Geometry_Value_Polygon{make(Polygon_Type, allocator)}, nil
				case .Multi_Line_String:
					return Geometry_Value_Multi_Line_String{make([dynamic]Line_String_Type, allocator)}, nil
				case .Multi_Polygon:
					return Geometry_Value_Multi_Polygon{make([dynamic]Polygon_Type, allocator)}, nil
				}
			}
		case [dynamic][dynamic]Position:
			#partial switch raw.type {
			case .Polygon:
				raw.coordinates = nil
				return Geometry_Value_Polygon{c}, nil
			case .Multi_Line_String:
				raw.coordinates = nil
				return Geometry_Value_Multi_Line_String{c}, nil
			}
		case [dynamic][dynamic][dynamic]Position:
			if raw.type == .Multi_Polygon {
				raw.coordinates = nil
				return Geometry_Value_Multi_Polygon{c}, nil
			}
		}
	}
	return {}, Error_Invalid_Geometry_Dimensions{raw.type, deserialize_coordinates_dimensions(&coordinates)}
}
