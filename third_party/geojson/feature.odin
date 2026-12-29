package mln_third_party_geojson

import "base:runtime"
import "core:strings"

import serde_json "mln:third_party/serde_json"

// Feature Object
//
// [GeoJSON Format Specification § 3.2](https://tools.ietf.org/html/rfc7946#section-3.2)
//
// `feature_format` writes a feature:
// `{"type":"Feature","geometry":{"type":"Point","coordinates":[1.0,2.0]},"properties":null}`.
// `feature_from_str` reads one, and `properties` may be left out.
//
// A tree owns its arrays, strings and JSON values, all from one allocator: free
// it with `feature_destroy`, copy it with `feature_clone`.
Feature :: struct {
	// Bounding Box
	//
	// [GeoJSON Format Specification § 5](https://tools.ietf.org/html/rfc7946#section-5)
	bbox:            Maybe(Bbox), // Owned.
	// Geometry
	//
	// [GeoJSON Format Specification § 3.2](https://tools.ietf.org/html/rfc7946#section-3.2)
	geometry:        Maybe(Geometry), // Owned.
	// Identifier
	//
	// [GeoJSON Format Specification § 3.2](https://tools.ietf.org/html/rfc7946#section-3.2)
	id:              Maybe(Id), // Owned.
	// Properties
	//
	// [GeoJSON Format Specification § 3.2](https://tools.ietf.org/html/rfc7946#section-3.2)
	//
	// NOTE: This package will permissively parse a Feature whose json is
	// missing a `properties` key. Because the spec implies that the
	// `properties` key must be present, we will always include the
	// `properties` key when serializing.
	properties:      Maybe(Json_Object), // Owned.
	// Foreign Members
	//
	// [GeoJSON Format Specification § 6](https://tools.ietf.org/html/rfc7946#section-6.1)
	//
	// See the package's foreign members documentation (lib.odin) for
	// details, including limitations on key names.
	foreign_members: Maybe(Json_Object), // Owned.
}

// The `type` a feature must have: any other, such as `"type": "Point"`, is an
// error.
@(private = "file", rodata)
deserialize_feature_type_variants := []string{"Feature"}

@(private = "file")
feature_visit_map :: proc(
	d: ^serde_json.Deserializer,
	feature: ^Feature,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_bbox, has_geometry, has_id, has_properties: bool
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
			_ = serde_json.read_unit_variant(d, deserialize_feature_type_variants) or_return
			has_type = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			feature.bbox = read_maybe_bbox(d, allocator) or_return
			has_bbox = true
		case "geometry":
			if has_geometry {
				return serde_json.error_duplicate_field("geometry")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			feature.geometry = deserialize_maybe_geometry(d, allocator) or_return
			has_geometry = true
		case "id":
			if has_id {
				return serde_json.error_duplicate_field("id")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			feature.id = deserialize_maybe_id(d, allocator) or_return
			has_id = true
		case "properties":
			if has_properties {
				return serde_json.error_duplicate_field("properties")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			feature.properties = deserialize_maybe_json_object(d, allocator) or_return
			has_properties = true
		case:
			deserialize_flat_map_entry(d, &collect, key, allocator) or_return
		}
	}
	if !has_type {
		return serde_json.error_missing_field("type")
	}
	feature.foreign_members = flat_map_take(&collect, allocator)
	normalize_foreign_members(&feature.foreign_members, allocator)
	return nil
}

@(private = "file")
feature_visit_object :: proc(
	object: serde_json.Object,
	feature: ^Feature,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_bbox, has_geometry, has_id, has_properties: bool
	collect := make([dynamic]serde_json.Member, allocator)
	defer flat_map_destroy(&collect, allocator)
	for m in object {
		switch m.key {
		case "type":
			if has_type {
				return serde_json.error_duplicate_field("type")
			}
			_ = serde_json.read_unit_variant(m.value, deserialize_feature_type_variants) or_return
			has_type = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			feature.bbox = read_maybe_bbox(m.value, allocator) or_return
			has_bbox = true
		case "geometry":
			if has_geometry {
				return serde_json.error_duplicate_field("geometry")
			}
			feature.geometry = maybe_geometry_from_json(m.value, allocator) or_return
			has_geometry = true
		case "id":
			if has_id {
				return serde_json.error_duplicate_field("id")
			}
			feature.id = maybe_id_from_json(m.value, allocator) or_return
			has_id = true
		case "properties":
			if has_properties {
				return serde_json.error_duplicate_field("properties")
			}
			feature.properties = maybe_json_object_from_json(m.value, allocator) or_return
			has_properties = true
		case:
			flat_map_entry_from_json(&collect, m, allocator)
		}
	}
	if !has_type {
		return serde_json.error_missing_field("type")
	}
	feature.foreign_members = flat_map_take(&collect, allocator)
	normalize_foreign_members(&feature.foreign_members, allocator)
	return nil
}

// A feature of `geom`, with copies of its `bbox` and foreign members. Takes
// ownership of `geom`, whose memory came from `allocator`. Returns memory from
// `allocator`; free it with `feature_destroy`.
feature_from_geometry :: proc(geom: Geometry, allocator := context.allocator) -> Feature {
	f: Feature
	if bbox, ok := geom.bbox.?; ok {
		f.bbox = bbox_clone(bbox[:], allocator)
	}
	if foreign_members, ok := geom.foreign_members.?; ok {
		f.foreign_members = object_clone(foreign_members, allocator)
	}
	f.geometry = geom
	return f
}

// Reads the JSON text `s`. Returns memory from `allocator`; free it with
// `feature_destroy`.
feature_from_str :: proc(s: string, allocator := context.allocator) -> (feature: Feature, err: Error) {
	json_err: serde_json.Error
	feature, json_err = feature_from_json_str(s, allocator)
	return feature, error_from_serde_json_error(json_err)
}

// The feature as a JSON object with the members `feature_to_json` writes, a
// foreign member named like an earlier member replacing its value in place.
// Returns memory from `allocator`; free it with `serde_json.object_destroy`.
json_object_from_feature :: proc(feature: ^Feature, allocator := context.allocator) -> Json_Object {
	object := serde_json.object_make(allocator)
	object_set(&object, "type", serde_json.value_from_str("Feature", allocator), allocator)
	if bbox, ok := feature.bbox.?; ok {
		object_set(&object, "bbox", position_to_value(bbox[:], allocator), allocator)
	}
	if geometry, ok := &feature.geometry.?; ok {
		object_set(&object, "geometry", geometry_to_value(geometry, allocator), allocator)
	} else {
		object_set(&object, "geometry", nil, allocator)
	}
	if id, ok := feature.id.?; ok {
		id_value: Json_Value
		switch x in id {
		case string:
			id_value = serde_json.value_from_str(x, allocator)
		case u64:
			id_value = x
		case i64:
			id_value = x
		case f64:
			id_value = serde_json.value_from_f64(x)
		}
		object_set(&object, "id", id_value, allocator)
	}
	if properties, ok := feature.properties.?; ok {
		object_set(&object, "properties", serde_json.value_clone(properties, allocator), allocator)
	} else {
		object_set(&object, "properties", nil, allocator)
	}
	if foreign_members, ok := feature.foreign_members.?; ok {
		for m in foreign_members {
			object_set(&object, m.key, serde_json.value_clone(m.value, allocator), allocator)
		}
	}
	return object
}

// Returns memory from `allocator`; free it with `feature_destroy`.
feature_clone :: proc(f: ^Feature, allocator := context.allocator) -> Feature {
	c: Feature
	if bbox, ok := f.bbox.?; ok {
		c.bbox = bbox_clone(bbox[:], allocator)
	}
	if geometry, ok := &f.geometry.?; ok {
		c.geometry = geometry_clone(geometry, allocator)
	}
	if id, ok := &f.id.?; ok {
		c.id = id_clone(id, allocator)
	}
	if properties, ok := f.properties.?; ok {
		c.properties = object_clone(properties, allocator)
	}
	if foreign_members, ok := f.foreign_members.?; ok {
		c.foreign_members = object_clone(foreign_members, allocator)
	}
	return c
}

feature_equal :: proc(a, b: ^Feature) -> bool {
	if !maybe_bbox_equal(a.bbox, b.bbox) || a.id != b.id {
		return false
	}
	x, x_ok := &a.geometry.?
	y, y_ok := &b.geometry.?
	if x_ok != y_ok || (x_ok && !geometry_equal(x, y)) {
		return false
	}
	return maybe_object_equal(a.properties, b.properties) && maybe_object_equal(a.foreign_members, b.foreign_members)
}

// Frees everything `f` owns, which came from `allocator`.
feature_destroy :: proc(f: ^Feature, allocator := context.allocator) {
	maybe_bbox_destroy(&f.bbox)
	maybe_geometry_destroy(&f.geometry, allocator)
	maybe_id_destroy(&f.id, allocator)
	maybe_object_destroy(&f.properties, allocator)
	maybe_object_destroy(&f.foreign_members, allocator)
	f^ = {}
}

// Writes `"type": "Feature"`, `bbox` and `id` when they are set, `geometry` and
// `properties` always (null when unset), then the foreign members when they are
// set.
feature_to_json :: proc(s: ^serde_json.Serializer, f: ^Feature) {
	serde_json.serializer_begin_object(s)
	serde_json.serializer_key(s, "type")
	serde_json.serializer_str(s, "Feature")
	if bbox, ok := f.bbox.?; ok {
		serde_json.serializer_key(s, "bbox")
		f64_seq_to_json(s, bbox[:])
	}
	serde_json.serializer_key(s, "geometry")
	if geometry, ok := &f.geometry.?; ok {
		geometry_to_json(s, geometry)
	} else {
		serde_json.serializer_null(s)
	}
	if id, ok := &f.id.?; ok {
		serde_json.serializer_key(s, "id")
		id_to_json(s, id)
	}
	serde_json.serializer_key(s, "properties")
	if properties, ok := f.properties.?; ok {
		serde_json.serializer_value(s, properties)
	} else {
		serde_json.serializer_null(s)
	}
	if foreign_members, ok := f.foreign_members.?; ok {
		foreign_members_to_json(s, foreign_members)
	}
	serde_json.serializer_end_object(s)
}

// Returns memory from `allocator`; free it with `feature_destroy`.
feature_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator := context.allocator,
) -> (
	feature: Feature,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_map(d, "struct DeserializeFeatureHelper") or_return
	visit_err := feature_visit_map(d, &feature, allocator)
	if err = serde_json.deserializer_finish_map(d, visit_err); err != nil {
		feature_destroy(&feature, allocator)
		return {}, err
	}
	return feature, nil
}

// Returns memory from `allocator`; free it with `feature_destroy`.
feature_from_json :: proc(
	v: serde_json.Value,
	allocator := context.allocator,
) -> (
	feature: Feature,
	err: serde_json.Error,
) {
	object, ok := v.(serde_json.Object)
	if !ok {
		return {}, serde_json.error_invalid_type(serde_json.value_unexpected(v), "struct DeserializeFeatureHelper")
	}
	if err = feature_visit_object(object, &feature, allocator); err != nil {
		feature_destroy(&feature, allocator)
		return {}, err
	}
	return feature, nil
}

// Reads the JSON text `s`: one feature, and only whitespace after it. Returns
// memory from `allocator`; free it with `feature_destroy`.
feature_from_json_str :: proc(s: string, allocator := context.allocator) -> (feature: Feature, err: serde_json.Error) {
	d := serde_json.deserializer_from_str(s, allocator)
	defer serde_json.deserializer_destroy(&d)
	feature = feature_deserialize(&d, allocator) or_return
	if err = serde_json.deserializer_end(&d); err != nil {
		feature_destroy(&feature, allocator)
		return {}, err
	}
	return feature, nil
}

// Nil for a null.
@(private)
deserialize_maybe_geometry :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	geometry: Maybe(Geometry),
	err: serde_json.Error,
) {
	if !(serde_json.deserializer_option(d) or_return) {
		return nil, nil
	}
	return geometry_deserialize(d, allocator) or_return, nil
}

// Nil for a null.
@(private)
maybe_geometry_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	geometry: Maybe(Geometry),
	err: serde_json.Error,
) {
	if v == nil {
		return nil, nil
	}
	return geometry_from_json(v, allocator) or_return, nil
}

@(private)
maybe_geometry_destroy :: proc(geometry: ^Maybe(Geometry), allocator: runtime.Allocator) {
	if g, ok := &geometry.?; ok {
		geometry_destroy(g, allocator)
	}
	geometry^ = nil
}

// The members of an object, a key named twice keeping its first place and its
// last value. Returns memory from `allocator`.
@(private)
deserialize_json_object :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	object: Json_Object,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_map(d, "a map") or_return
	object = serde_json.object_make(allocator)
	visit_err := json_object_visit_map(d, &object, allocator)
	if err = serde_json.deserializer_finish_map(d, visit_err); err != nil {
		serde_json.object_destroy(&object, allocator)
		return nil, err
	}
	return object, nil
}

@(private = "file")
json_object_visit_map :: proc(
	d: ^serde_json.Deserializer,
	object: ^Json_Object,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	first := true
	for serde_json.deserializer_map_has_next_key(d, &first) or_return {
		key := serde_json.deserializer_map_key(d) or_return
		serde_json.deserializer_parse_object_colon(d) or_return
		value := serde_json.deserializer_any_value(d) or_return
		object_set(object, key, value, allocator)
	}
	return nil
}

// Nil for a null.
@(private)
deserialize_maybe_json_object :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	object: Maybe(Json_Object),
	err: serde_json.Error,
) {
	if !(serde_json.deserializer_option(d) or_return) {
		return nil, nil
	}
	return deserialize_json_object(d, allocator) or_return, nil
}

// Nil for a null.
@(private)
maybe_json_object_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	object: Maybe(Json_Object),
	err: serde_json.Error,
) {
	if v == nil {
		return nil, nil
	}
	o, ok := v.(serde_json.Object)
	if !ok {
		return nil, serde_json.error_invalid_type(serde_json.value_unexpected(v), "a map")
	}
	return object_clone(o, allocator), nil
}

// Feature identifier
//
// [GeoJSON Format Specification § 3.2](https://tools.ietf.org/html/rfc7946#section-3.2)
//
// A number is held as `serde_json.Value` holds it: `u64` for an integer from 0
// up, `i64` for a negative one, `f64` for any other, always finite. Owns its
// string; free it with `id_destroy`.
Id :: union #no_nil {
	string,
	u64,
	i64,
	f64,
}

// Returns memory from `allocator`; free it with `id_destroy`.
id_clone :: proc(id: ^Id, allocator := context.allocator) -> Id {
	if s, ok := id.(string); ok {
		return strings.clone(s, allocator)
	}
	return id^
}

// Numbers are equal when they are of the same kind and value.
id_equal :: proc(a, b: ^Id) -> bool {
	return a^ == b^
}

// Frees the string `id` owns, which came from `allocator`.
id_destroy :: proc(id: ^Id, allocator := context.allocator) {
	if s, ok := id.(string); ok {
		delete(s, allocator)
	}
	id^ = ""
}

id_to_json :: proc(s: ^serde_json.Serializer, id: ^Id) {
	switch x in id {
	case string:
		serde_json.serializer_str(s, x)
	case u64:
		serde_json.serializer_u64(s, x)
	case i64:
		serde_json.serializer_i64(s, x)
	case f64:
		serde_json.serializer_f64(s, x)
	}
}

// A string or a number, else an error. Returns memory from `allocator`; free it
// with `id_destroy`.
id_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator := context.allocator,
) -> (
	id: Id,
	err: serde_json.Error,
) {
	content := serde_json.deserializer_any_value(d) or_return
	return id_from_content(content, allocator)
}

// Returns memory from `allocator`; free it with `id_destroy`.
id_from_json :: proc(v: serde_json.Value, allocator := context.allocator) -> (id: Id, err: serde_json.Error) {
	return id_from_content(serde_json.value_clone(v, allocator), allocator)
}

// Takes ownership of `content`, which came from `allocator`.
@(private = "file")
id_from_content :: proc(content: serde_json.Value, allocator: runtime.Allocator) -> (id: Id, err: serde_json.Error) {
	content := content
	switch x in content {
	case string:
		return x, nil
	case u64:
		return x, nil
	case i64:
		return x, nil
	case f64:
		return x, nil
	case nil, bool, serde_json.Array, serde_json.Object:
	}
	serde_json.value_destroy(&content, allocator)
	return "", serde_json.error_custom("Feature 'id' must be a string or a number")
}

// Nil for a null.
@(private)
deserialize_maybe_id :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	id: Maybe(Id),
	err: serde_json.Error,
) {
	if !(serde_json.deserializer_option(d) or_return) {
		return nil, nil
	}
	return id_deserialize(d, allocator) or_return, nil
}

// Nil for a null.
@(private)
maybe_id_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	id: Maybe(Id),
	err: serde_json.Error,
) {
	if v == nil {
		return nil, nil
	}
	return id_from_json(v, allocator) or_return, nil
}

@(private)
maybe_id_destroy :: proc(id: ^Maybe(Id), allocator: runtime.Allocator) {
	if i, ok := &id.?; ok {
		id_destroy(i, allocator)
	}
	id^ = nil
}
