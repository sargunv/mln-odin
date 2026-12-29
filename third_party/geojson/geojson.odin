package mln_third_party_geojson

import "base:runtime"
import "core:strings"

import serde_json "mln:third_party/serde_json"

// GeoJSON Objects
//
// `geo_json_from_str` reads a Geometry, a Feature or a FeatureCollection,
// whichever the text holds; `feature_collection_try_from_geo_json` takes out
// a FeatureCollection.
//
// [GeoJSON Format Specification § 3](https://tools.ietf.org/html/rfc7946#section-3)
//
// A tree owns its arrays, strings and JSON values, all from one allocator:
// free it with `geo_json_destroy`, copy it with `geo_json_clone`.
Geo_Json :: union #no_nil {
	Geometry,
	Feature,
	Feature_Collection,
}

// A GeometryCollection of the geometries. Takes ownership of the geometries of
// `iter`. Returns memory from `allocator`; free it with `geo_json_destroy`.
geo_json_from_iter :: proc(iter: []Geometry, allocator := context.allocator) -> Geo_Json {
	return geometry_make_collection(iter, allocator)
}

// A FeatureCollection of the features, as `feature_collection_from_iter` makes
// it. Takes ownership of `features`, which came from `allocator`. Returns
// memory from `allocator`; free it with `geo_json_destroy`.
geo_json_from_features :: proc(features: [dynamic]Feature, allocator := context.allocator) -> Geo_Json {
	fc := feature_collection_from_iter(features[:], allocator)
	delete(features)
	return fc
}

// The FeatureCollection in `value`; another object is an error. Takes ownership
// of `value`, whose memory came from `allocator`; on error frees it.
feature_collection_try_from_geo_json :: proc(
	value: Geo_Json,
	allocator := context.allocator,
) -> (
	feature_collection: Feature_Collection,
	err: Error,
) {
	value := value
	switch f in value {
	case Geometry:
		geo_json_destroy(&value, allocator)
		return {}, Error_Expected_Type{expected = "FeatureCollection", actual = "Geometry"}
	case Feature:
		geo_json_destroy(&value, allocator)
		return {}, Error_Expected_Type{expected = "FeatureCollection", actual = "Feature"}
	case Feature_Collection:
		return f, nil
	}
	return {}, nil
}

// Reads the JSON text `s`. Returns memory from `allocator`; free it with
// `geo_json_destroy`.
geo_json_from_str :: proc(s: string, allocator := context.allocator) -> (geo_json: Geo_Json, err: Error) {
	json_err: serde_json.Error
	geo_json, json_err = geo_json_from_json_str(s, allocator)
	return geo_json, error_from_serde_json_error(json_err)
}

// Writes the object as compact GeoJSON.
geo_json_format :: proc(b: ^strings.Builder, g: ^Geo_Json) {
	s := serde_json.Serializer {
		b = b,
	}
	geo_json_to_json(&s, g)
}

// Writes the feature as compact GeoJSON.
feature_format :: proc(b: ^strings.Builder, f: ^Feature) {
	s := serde_json.Serializer {
		b = b,
	}
	feature_to_json(&s, f)
}

// Writes the geometry as compact GeoJSON.
geometry_format :: proc(b: ^strings.Builder, g: ^Geometry) {
	s := serde_json.Serializer {
		b = b,
	}
	geometry_to_json(&s, g)
}

// Writes the collection as compact GeoJSON.
feature_collection_format :: proc(b: ^strings.Builder, fc: ^Feature_Collection) {
	s := serde_json.Serializer {
		b = b,
	}
	feature_collection_to_json(&s, fc)
}

// Returns memory from `allocator`; free it with `geo_json_destroy`.
geo_json_clone :: proc(g: ^Geo_Json, allocator := context.allocator) -> Geo_Json {
	switch &x in g {
	case Geometry:
		return geometry_clone(&x, allocator)
	case Feature:
		return feature_clone(&x, allocator)
	case Feature_Collection:
		return feature_collection_clone(&x, allocator)
	}
	return {}
}

geo_json_equal :: proc(a, b: ^Geo_Json) -> bool {
	switch &x in a {
	case Geometry:
		y, ok := &b.(Geometry)
		return ok && geometry_equal(&x, y)
	case Feature:
		y, ok := &b.(Feature)
		return ok && feature_equal(&x, y)
	case Feature_Collection:
		y, ok := &b.(Feature_Collection)
		return ok && feature_collection_equal(&x, y)
	}
	return false
}

// Frees everything `g` owns, which came from `allocator`, and leaves an empty
// `Geometry`.
geo_json_destroy :: proc(g: ^Geo_Json, allocator := context.allocator) {
	switch &x in g {
	case Geometry:
		geometry_destroy(&x, allocator)
	case Feature:
		feature_destroy(&x, allocator)
	case Feature_Collection:
		feature_collection_destroy(&x, allocator)
	}
	g^ = Geometry{}
}

geo_json_to_json :: proc(s: ^serde_json.Serializer, g: ^Geo_Json) {
	switch &x in g {
	case Geometry:
		geometry_to_json(s, &x)
	case Feature:
		feature_to_json(s, &x)
	case Feature_Collection:
		feature_collection_to_json(s, &x)
	}
}

// Returns memory from `allocator`; free it with `geo_json_destroy`.
geo_json_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator := context.allocator,
) -> (
	geo_json: Geo_Json,
	err: serde_json.Error,
) {
	raw := deserialize_raw_geo_json_deserialize(d, allocator) or_return
	geo_json_err: Error
	geo_json, geo_json_err = geo_json_try_from_raw_geo_json(raw, allocator)
	return geo_json, error_as_custom(geo_json_err)
}

// Returns memory from `allocator`; free it with `geo_json_destroy`.
geo_json_from_json :: proc(
	v: serde_json.Value,
	allocator := context.allocator,
) -> (
	geo_json: Geo_Json,
	err: serde_json.Error,
) {
	raw := deserialize_raw_geo_json_from_json(v, allocator) or_return
	geo_json_err: Error
	geo_json, geo_json_err = geo_json_try_from_raw_geo_json(raw, allocator)
	return geo_json, error_as_custom(geo_json_err)
}

// Reads the JSON text `s`: one object, and only whitespace after it. Returns
// memory from `allocator`; free it with `geo_json_destroy`.
geo_json_from_json_str :: proc(
	s: string,
	allocator := context.allocator,
) -> (
	geo_json: Geo_Json,
	err: serde_json.Error,
) {
	d := serde_json.deserializer_from_str(s, allocator)
	defer serde_json.deserializer_destroy(&d)
	geo_json = geo_json_deserialize(&d, allocator) or_return
	if err = serde_json.deserializer_end(&d); err != nil {
		geo_json_destroy(&geo_json, allocator)
		return Geometry{}, err
	}
	return geo_json, nil
}

@(private)
Deserialize_Geo_Json_Type :: enum u8 {
	Feature,
	Feature_Collection,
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
deserialize_geo_json_type_names := [Deserialize_Geo_Json_Type]string {
	.Feature             = "Feature",
	.Feature_Collection  = "FeatureCollection",
	.Point               = "Point",
	.Line_String         = "LineString",
	.Polygon             = "Polygon",
	.Multi_Point         = "MultiPoint",
	.Multi_Line_String   = "MultiLineString",
	.Multi_Polygon       = "MultiPolygon",
	.Geometry_Collection = "GeometryCollection",
}

// The geometry's type, if this is one.
@(private)
deserialize_geo_json_type_as_geometry_type :: proc(t: Deserialize_Geo_Json_Type) -> (Deserialize_Geometry_Type, bool) {
	switch t {
	case .Point:
		return .Point, true
	case .Line_String:
		return .Line_String, true
	case .Polygon:
		return .Polygon, true
	case .Multi_Point:
		return .Multi_Point, true
	case .Multi_Line_String:
		return .Multi_Line_String, true
	case .Multi_Polygon:
		return .Multi_Polygon, true
	case .Geometry_Collection:
		return .Geometry_Collection, true
	case .Feature, .Feature_Collection:
		return {}, false
	}
	return {}, false
}

// What a GeoJSON object of any type can have, read before the object is known
// to be valid. Owns its fields, all from one allocator; free it with
// `deserialize_raw_geo_json_destroy`.
@(private)
Deserialize_Raw_Geo_Json :: struct {
	type:            Deserialize_Geo_Json_Type `debug:"r#type"`,
	bbox:            Maybe(Bbox), // Owned.
	// Of a geometry other than a GeometryCollection
	coordinates:     Maybe(Deserialize_Coordinates), // Owned.
	// Of a GeometryCollection
	geometries:      Maybe([dynamic]Geometry), // Owned.
	// Of a FeatureCollection
	features:        Maybe([dynamic]Feature), // Owned.
	// Of a Feature
	id:              Maybe(Id), // Owned.
	geometry:        Maybe(Geometry), // Owned.
	properties:      Maybe(Json_Object), // Owned.
	// All other members
	foreign_members: Maybe(Json_Object), // Owned.
}

// Frees everything `raw` owns, which came from `allocator`.
@(private)
deserialize_raw_geo_json_destroy :: proc(raw: ^Deserialize_Raw_Geo_Json, allocator: runtime.Allocator) {
	maybe_bbox_destroy(&raw.bbox)
	if c, ok := &raw.coordinates.?; ok {
		deserialize_coordinates_destroy(c)
	}
	if g, ok := &raw.geometries.?; ok {
		geometries_destroy(g, allocator)
	}
	if f, ok := &raw.features.?; ok {
		features_destroy(f, allocator)
	}
	maybe_id_destroy(&raw.id, allocator)
	maybe_geometry_destroy(&raw.geometry, allocator)
	maybe_object_destroy(&raw.properties, allocator)
	maybe_object_destroy(&raw.foreign_members, allocator)
	raw^ = {}
}

@(private)
deserialize_raw_geo_json_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	raw: Deserialize_Raw_Geo_Json,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_map(d, "GeoJson object") or_return
	visit_err := raw_geo_json_visit_map(d, &raw, allocator)
	if err = serde_json.deserializer_finish_map(d, visit_err); err != nil {
		deserialize_raw_geo_json_destroy(&raw, allocator)
		return {}, err
	}
	return raw, nil
}

@(private = "file")
raw_geo_json_visit_map :: proc(
	d: ^serde_json.Deserializer,
	raw: ^Deserialize_Raw_Geo_Json,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_bbox, has_coordinates, has_geometries, has_features, has_id, has_geometry, has_properties: bool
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
			raw.type = serde_json.read_enum(d, &deserialize_geo_json_type_names) or_return
			has_type = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			raw.bbox = read_maybe_bbox(d, allocator) or_return
			has_bbox = true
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
		case "features":
			if has_features {
				return serde_json.error_duplicate_field("features")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			if serde_json.deserializer_option(d) or_return {
				raw.features = deserialize_features(d, allocator) or_return
			}
			has_features = true
		case "id":
			if has_id {
				return serde_json.error_duplicate_field("id")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			raw.id = deserialize_maybe_id(d, allocator) or_return
			has_id = true
		case "geometry":
			if has_geometry {
				return serde_json.error_duplicate_field("geometry")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			raw.geometry = deserialize_maybe_geometry(d, allocator) or_return
			has_geometry = true
		case "properties":
			if has_properties {
				return serde_json.error_duplicate_field("properties")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			raw.properties = deserialize_maybe_json_object(d, allocator) or_return
			has_properties = true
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
deserialize_raw_geo_json_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	raw: Deserialize_Raw_Geo_Json,
	err: serde_json.Error,
) {
	object, ok := v.(serde_json.Object)
	if !ok {
		return {}, serde_json.error_invalid_type(serde_json.value_unexpected(v), "GeoJson object")
	}
	if err = raw_geo_json_visit_object(object, &raw, allocator); err != nil {
		deserialize_raw_geo_json_destroy(&raw, allocator)
		return {}, err
	}
	return raw, nil
}

@(private = "file")
raw_geo_json_visit_object :: proc(
	object: serde_json.Object,
	raw: ^Deserialize_Raw_Geo_Json,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_bbox, has_coordinates, has_geometries, has_features, has_id, has_geometry, has_properties: bool
	collect := make([dynamic]serde_json.Member, allocator)
	defer flat_map_destroy(&collect, allocator)
	for m in object {
		switch m.key {
		case "type":
			if has_type {
				return serde_json.error_duplicate_field("type")
			}
			raw.type = serde_json.read_enum(m.value, &deserialize_geo_json_type_names) or_return
			has_type = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			raw.bbox = read_maybe_bbox(m.value, allocator) or_return
			has_bbox = true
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
		case "features":
			if has_features {
				return serde_json.error_duplicate_field("features")
			}
			if m.value != nil {
				raw.features = features_from_json(m.value, allocator) or_return
			}
			has_features = true
		case "id":
			if has_id {
				return serde_json.error_duplicate_field("id")
			}
			raw.id = maybe_id_from_json(m.value, allocator) or_return
			has_id = true
		case "geometry":
			if has_geometry {
				return serde_json.error_duplicate_field("geometry")
			}
			raw.geometry = maybe_geometry_from_json(m.value, allocator) or_return
			has_geometry = true
		case "properties":
			if has_properties {
				return serde_json.error_duplicate_field("properties")
			}
			raw.properties = maybe_json_object_from_json(m.value, allocator) or_return
			has_properties = true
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

// Checks `raw`, and moves its fields into the object that its type says. Takes
// ownership of `raw`, whose fields came from `allocator`. Returns memory from
// `allocator`; free it with `geo_json_destroy`.
@(private)
geo_json_try_from_raw_geo_json :: proc(
	raw: Deserialize_Raw_Geo_Json,
	allocator: runtime.Allocator,
) -> (
	geo_json: Geo_Json,
	err: Error,
) {
	raw := raw
	defer deserialize_raw_geo_json_destroy(&raw, allocator)
	normalize_foreign_members(&raw.foreign_members, allocator)

	switch raw.type {
	case .Feature_Collection:
		features, has_features := raw.features.?
		if !has_features {
			return Geometry{}, Error_Malformed_Geo_Json(serde_json.error_missing_field("features"))
		}
		fc := Feature_Collection {
			bbox            = raw.bbox,
			features        = features,
			foreign_members = raw.foreign_members,
		}
		raw.bbox, raw.features, raw.foreign_members = nil, nil, nil
		return fc, nil

	case .Feature:
		f := Feature {
			bbox            = raw.bbox,
			geometry        = raw.geometry,
			id              = raw.id,
			properties      = raw.properties,
			foreign_members = raw.foreign_members,
		}
		raw.bbox, raw.geometry, raw.id, raw.properties, raw.foreign_members = nil, nil, nil, nil, nil
		return f, nil

	case .Point, .Line_String, .Polygon, .Multi_Point, .Multi_Line_String, .Multi_Polygon, .Geometry_Collection:
		geometry_type, _ := deserialize_geo_json_type_as_geometry_type(raw.type)
		raw_geom := Deserialize_Raw_Geometry {
			type            = geometry_type,
			coordinates     = raw.coordinates,
			geometries      = raw.geometries,
			bbox            = raw.bbox,
			foreign_members = raw.foreign_members,
		}
		raw.coordinates, raw.geometries, raw.bbox, raw.foreign_members = nil, nil, nil, nil
		return geometry_try_from_raw_geometry(raw_geom, allocator) or_return, nil
	}
	return Geometry{}, nil
}
