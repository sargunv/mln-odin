package mln_third_party_fast_mvt

import "base:runtime"
import "core:strings"

import "mln:support"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// A layer's extent, never 0.
Mvt_Extent :: u32

// A position in a layer's extent, x then y.
Mvt_Coord :: [2]i32

Mvt_Line_String :: geo_types.Line_String(i32)

Mvt_Geometry :: geo_types.Geometry(i32)

// The extent of a layer that gives none.
DEFAULT_EXTENT :: Mvt_Extent(4096)

// A decoded tile. Free it with `mvt_tile_destroy`.
Mvt_Tile :: struct {
	layers: [dynamic]Mvt_Layer, // Owned.
}

// A decoded layer. All it owns is from `allocator`; free it with
// `mvt_layer_destroy`.
Mvt_Layer :: struct {
	name:      string, // Owned.
	extent:    Mvt_Extent, // Never 0.
	features:  [dynamic]Mvt_Feature, // Owned.
	allocator: runtime.Allocator,
}

// A decoded feature. All it owns is from one allocator, its layer's; free it
// with `mvt_feature_destroy`.
Mvt_Feature :: struct {
	id:         Maybe(u64),
	geometry:   Mvt_Geometry, // Owned.
	properties: [dynamic]Mvt_Feature_Property, // Owned.
}

// A property's key and value.
Mvt_Feature_Property :: struct {
	key:   string, // Owned.
	value: Mvt_Value, // Owned.
}

// Frees the tile's layers.
mvt_tile_destroy :: proc(t: ^Mvt_Tile) {
	support.destroy_list(&t.layers, mvt_layer_destroy)
	t^ = {}
}

// Frees the layer's name and features.
mvt_layer_destroy :: proc(l: ^Mvt_Layer) {
	delete(l.name, l.allocator)
	support.destroy_list(&l.features, mvt_feature_destroy, l.allocator)
	l^ = {}
}

// Frees the feature's geometry and properties, which came from `allocator`.
mvt_feature_destroy :: proc(f: ^Mvt_Feature, allocator := context.allocator) {
	geo_types.geometry_destroy(&f.geometry)
	for &property in f.properties {
		delete(property.key, allocator)
		mvt_value_destroy(&property.value, allocator)
	}
	delete(f.properties)
	f^ = {}
}

// An owned property value.
Mvt_Value :: union #no_nil {
	string, // Owned.
	f32,
	f64,
	Mvt_Value_Int,
	u64,
	Mvt_Value_S_Int,
	bool,
	Mvt_Value_Null,
}

// An `int_value`.
Mvt_Value_Int :: distinct i64

// A `sint_value`.
Mvt_Value_S_Int :: distinct i64

// A value message with no known field set.
Mvt_Value_Null :: struct {}

// Frees the value's string, which came from `allocator`.
mvt_value_destroy :: proc(v: ^Mvt_Value, allocator := context.allocator) {
	if s, ok := v.(string); ok {
		delete(s, allocator)
	}
	v^ = {}
}

// Why an `Mvt_Value` cannot become JSON. `.None` is success.
Mvt_Json_Value_Error :: enum u8 {
	None,
	Non_Finite_Float,
	Invalid_Json_Number,
	Unsupported_Json_Array,
	Unsupported_Json_Object,
}

// Writes `err`'s message to `b`; nothing for `.None`.
mvt_json_value_error_format :: proc(b: ^strings.Builder, err: Mvt_Json_Value_Error) {
	switch err {
	case .None:
	case .Non_Finite_Float:
		strings.write_string(b, "non-finite float cannot be represented as JSON")
	case .Invalid_Json_Number:
		strings.write_string(b, "invalid JSON number")
	case .Unsupported_Json_Array:
		strings.write_string(b, "JSON array cannot be represented as an MVT value")
	case .Unsupported_Json_Object:
		strings.write_string(b, "JSON object cannot be represented as an MVT value")
	}
}

// The value as JSON. A non-finite float cannot be.
//
// Takes ownership of `value`: its string becomes the result's, which a caller
// frees with `serde_json.value_destroy` and the allocator it came from.
value_try_from_mvt_value :: proc(value: Mvt_Value) -> (json_: serde_json.Value, err: Mvt_Json_Value_Error) {
	switch v in value {
	case string:
		return v, .None
	case f32:
		return json_number(f64(v))
	case f64:
		return json_number(v)
	case Mvt_Value_Int:
		return serde_json.value_from_i64(i64(v)), .None
	case Mvt_Value_S_Int:
		return serde_json.value_from_i64(i64(v)), .None
	case u64:
		return v, .None
	case bool:
		return v, .None
	case Mvt_Value_Null:
		return nil, .None
	}
	return nil, .None
}

// The number as JSON, which must be finite.
@(private = "file")
json_number :: proc(value: f64) -> (json_: serde_json.Value, err: Mvt_Json_Value_Error) {
	json_ = serde_json.value_from_f64(value)
	return json_, .None if json_ != nil else .Non_Finite_Float
}

// A borrowed `Mvt_Value`, as read from a tile.
Mvt_Value_Ref :: union #no_nil {
	string, // Borrowed: valid until the tile's bytes are freed.
	f32,
	f64,
	Mvt_Value_Ref_Int,
	u64,
	Mvt_Value_Ref_S_Int,
	bool,
	Mvt_Value_Ref_Null,
}

// An `int_value`.
Mvt_Value_Ref_Int :: distinct i64

// A `sint_value`.
Mvt_Value_Ref_S_Int :: distinct i64

// A value message with no known field set.
Mvt_Value_Ref_Null :: struct {}

// The value as an owned `Mvt_Value`. A string is copied: returns memory from
// `allocator`; free it with `mvt_value_destroy`.
@(require_results)
mvt_value_ref_clone :: proc(value: Mvt_Value_Ref, allocator := context.allocator) -> Mvt_Value {
	switch v in value {
	case string:
		return strings.clone(v, allocator)
	case f32:
		return v
	case f64:
		return v
	case Mvt_Value_Ref_Int:
		return Mvt_Value_Int(v)
	case u64:
		return v
	case Mvt_Value_Ref_S_Int:
		return Mvt_Value_S_Int(v)
	case bool:
		return v
	case Mvt_Value_Ref_Null:
		return Mvt_Value_Null{}
	}
	return Mvt_Value_Null{}
}
