package mln_third_party_mlt_core

import "core:math"
import "core:strconv"
import "core:strings"

import "mln:support"
import fast_mvt "mln:third_party/fast_mvt"
import serde_json "mln:third_party/serde_json"

// Decode MVT bytes into `Feature_Collection` or row-oriented `Tile_Layer`s.

// Parse MVT bytes into a list of layers, each holding its raw features.
//
// Returns memory from `allocator`; free each layer with
// `fast_mvt.mvt_layer_destroy` and the array with `delete`.
@(private = "file")
read_mvt_layers :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	layers: [dynamic]fast_mvt.Mvt_Layer,
	err: Mlt_Error,
) {
	reader, reader_err := fast_mvt.mvt_reader_make(data, allocator)
	if reader_err != nil {
		return nil, mlt_error_from_mvt_error(reader_err)
	}
	defer fast_mvt.mvt_reader_destroy(&reader)
	tile, tile_err := fast_mvt.mvt_reader_to_tile(&reader, allocator)
	if tile_err != nil {
		return nil, mlt_error_from_mvt_error(tile_err)
	}
	layers = tile.layers
	tile.layers = nil
	fast_mvt.mvt_tile_destroy(&tile)
	for &layer in layers {
		if layer.name == "" {
			support.destroy_list(&layers, fast_mvt.mvt_layer_destroy)
			return nil, Mlt_Error_Missing_Layer_Name{}
		}
	}
	return layers, nil
}

// Parse MVT binary data and convert to a `Feature_Collection`.
//
// Returns memory from `allocator`; free it with `feature_collection_destroy`.
mvt_to_feature_collection :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	collection: Feature_Collection,
	err: Mlt_Error,
) {
	features := make([dynamic]Feature, allocator)
	defer if err != nil {
		support.destroy_list(&features, feature_destroy, allocator)
	}

	layers := read_mvt_layers(data, allocator) or_return
	// What the loop below did not move into features.
	defer {
		support.destroy_list(&layers, fast_mvt.mvt_layer_destroy)
	}
	for &layer in layers {
		for &feat in layer.features {
			properties := make(serde_json.Object, allocator)
			for &property in feat.properties {
				key := property.key
				property.key = ""
				json, json_err := fast_mvt.value_try_from_mvt_value(property.value)
				property.value = fast_mvt.Mvt_Value_Null{}
				if json_err != nil {
					delete(key, allocator)
					serde_json.object_destroy(&properties, allocator)
					return {}, mlt_error_from_mvt_json_value_error(json_err)
				}
				// A later duplicate key replaces the value.
				old, _ := feature_properties_insert(&properties, key, json)
				serde_json.value_destroy(&old, allocator)
			}
			old, _ := feature_properties_insert(
				&properties,
				strings.clone("_layer", allocator),
				strings.clone(layer.name, allocator),
			)
			serde_json.value_destroy(&old, allocator)
			old, _ = feature_properties_insert(&properties, strings.clone("_extent", allocator), u64(layer.extent))
			serde_json.value_destroy(&old, allocator)
			geometry := feat.geometry
			feat.geometry = {}
			append(
				&features,
				Feature {
					geometry = geometry,
					id = feat.id,
					properties = properties,
					ty = strings.clone("Feature", allocator),
				},
			)
		}
	}

	return Feature_Collection {
			features = features,
			ty = strings.clone("FeatureCollection", allocator),
			allocator = allocator,
		},
		nil
}

// Parse MVT binary data and convert each layer to a row-oriented `Tile_Layer`.
//
// Each MVT layer becomes one `Tile_Layer`.  Property column types are inferred
// from all features in the layer: the first non-null value seen for each column
// determines its type, with `I64`+`U64` widened to `I64`, and `F32`+`F64` or any
// integer+float mix widened to `F64` (integers beyond 2^53 lose precision); all
// other type conflicts fall back to `Str`.
//
// Returns memory from `allocator`; free each layer with `tile_layer_destroy`
// and the array with `delete`.
mvt_to_tile_layers :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	layers: [dynamic]Tile_Layer,
	err: Mlt_Error,
) {
	reader, reader_err := fast_mvt.mvt_reader_make(data, allocator)
	if reader_err != nil {
		return nil, mlt_error_from_mvt_error(reader_err)
	}
	defer fast_mvt.mvt_reader_destroy(&reader)
	layers = make([dynamic]Tile_Layer, allocator)
	it := fast_mvt.mvt_reader_layers(&reader)
	for layer_ref in fast_mvt.mvt_reader_layers_next(&it) {
		layer, layer_err := tile_layer_from_ref(layer_ref, allocator)
		if layer_err != nil {
			support.destroy_list(&layers, tile_layer_destroy)
			return nil, layer_err
		}
		append(&layers, layer)
	}
	return layers, nil
}

// Build a `Tile_Layer` straight from the borrowed reader.
//
// Returns memory from `allocator`; free it with `tile_layer_destroy`.
@(private = "file")
tile_layer_from_ref :: proc(
	layer: fast_mvt.Mvt_Layer_Ref,
	allocator := context.allocator,
) -> (
	tile_layer: Tile_Layer,
	err: Mlt_Error,
) {
	name := layer.layer.name
	if name == "" {
		return {}, Mlt_Error_Missing_Layer_Name{}
	}

	// First pass: collect property names (insertion-ordered) and infer column types.
	keys := fast_mvt.mvt_layer_ref_keys(layer)
	table := fast_mvt.mvt_layer_ref_values(layer)
	columns := column_inference_default(allocator)
	defer column_inference_destroy(&columns)
	// The column of each key-table entry, so no property is looked up by name.
	key_cols := make([]Maybe(int), len(keys), allocator)
	defer delete(key_cols, allocator)

	features := fast_mvt.mvt_layer_ref_features(layer)
	for feat in fast_mvt.mvt_layer_ref_features_next(&features) {
		tags := fast_mvt.mvt_feature_ref_tags(feat)
		for key_idx in fast_mvt.packed_u32_next(&tags) {
			value_idx, ok := fast_mvt.packed_u32_next(&tags)
			if !ok {
				return {}, mlt_error_from_mvt_error(fast_mvt.Mvt_Error_Invalid_Tags_Length(1))
			}
			if int(key_idx) >= len(keys) || int(key_idx) >= len(key_cols) {
				return {}, mlt_error_from_mvt_error(fast_mvt.Mvt_Error_Invalid_Key_Index(key_idx))
			}
			key := keys[key_idx]
			slot := &key_cols[key_idx]
			if int(value_idx) >= len(table) {
				return {}, mlt_error_from_mvt_error(fast_mvt.Mvt_Error_Invalid_Value_Index(value_idx))
			}
			value := table[value_idx]
			idx, resolved := slot.?
			if !resolved {
				idx = column_inference_column(&columns, key)
				slot^ = idx
			}
			column_inference_merge(&columns, idx, kind_of(value))
		}
	}
	col_names, col_kinds := column_inference_finish(&columns)
	defer delete(col_kinds, allocator)

	// Second pass: build Tile_Feature objects.
	tile_features := make([dynamic]Tile_Feature, 0, fast_mvt.mvt_layer_ref_feature_count(layer), allocator)
	defer if err != nil {
		support.destroy_list(&tile_features, tile_feature_destroy)
		for n in col_names {
			delete(n, allocator)
		}
		delete(col_names)
	}
	features = fast_mvt.mvt_layer_ref_features(layer)
	for feat in fast_mvt.mvt_layer_ref_features_next(&features) {
		// Start every slot with a typed null; fill in present values below.
		properties := make([dynamic]Prop_Value, 0, len(col_kinds), allocator)
		defer if err != nil {
			support.destroy_list(&properties, prop_value_destroy, allocator)
		}
		for k in col_kinds {
			append(&properties, prop_value_null(k))
		}
		tags := fast_mvt.mvt_feature_ref_tags(feat)
		for {
			key_idx := fast_mvt.packed_u32_next(&tags) or_break
			value_idx := fast_mvt.packed_u32_next(&tags) or_break
			value := table[value_idx]
			if _, ok := value.(fast_mvt.Mvt_Value_Ref_Null); ok {
				continue
			}
			// Never fails: the first pass resolved every key it accepted.
			idx, resolved := key_cols[key_idx].?
			if !resolved {
				return {}, mlt_error_from_mvt_error(fast_mvt.Mvt_Error_Invalid_Key_Index(key_idx))
			}
			prop_value_destroy(&properties[idx], allocator)
			properties[idx] = convert(col_kinds[idx], value, allocator)
		}
		geometry, geometry_err := fast_mvt.mvt_feature_ref_geometry(feat, allocator)
		if geometry_err != nil {
			return {}, mlt_error_from_mvt_error(geometry_err)
		}
		append(
			&tile_features,
			Tile_Feature{id = feat.feature.id, geometry = geometry, properties = properties, allocator = allocator},
		)
	}

	// `tile_layer_from_parts` takes the names and features, and frees them
	// when it fails.
	names, parts := col_names, tile_features
	col_names, tile_features = nil, nil
	return tile_layer_from_parts(name, fast_mvt.mvt_layer_ref_extent(layer), names, parts, allocator)
}

// The column kind a single MVT value asks for.
@(private = "file")
kind_of :: proc(val: fast_mvt.Mvt_Value_Ref) -> Inferred_Kind {
	switch _ in val {
	case bool:
		return .Bool
	case fast_mvt.Mvt_Value_Ref_Int, fast_mvt.Mvt_Value_Ref_S_Int:
		return .I64
	case u64:
		return .U64
	case f32:
		return .F32
	case f64:
		return .F64
	case string:
		return .Str
	case fast_mvt.Mvt_Value_Ref_Null:
		return .Unknown
	}
	return .Unknown
}

// Convert a borrowed `fast_mvt.Mvt_Value_Ref` into a `Prop_Value` of the column's kind.
//
// A `Str` result's string is memory from `allocator`; free it with
// `prop_value_destroy`.
@(private = "file")
convert :: proc(kind: Prop_Kind, val: fast_mvt.Mvt_Value_Ref, allocator := context.allocator) -> Prop_Value {
	switch v in val {
	case fast_mvt.Mvt_Value_Ref_Null:
		return prop_value_null(kind)
	case bool:
		if kind == .Bool {
			return Prop_Value_Bool(v)
		}
		// A column that mixes types keeps every value as its text form.
		return Prop_Value_Str(strings.clone(v ? "true" : "false", allocator))
	case fast_mvt.Mvt_Value_Ref_Int:
		return convert_signed(kind, i64(v), allocator)
	case fast_mvt.Mvt_Value_Ref_S_Int:
		return convert_signed(kind, i64(v), allocator)
	case u64:
		if kind == .I64 && v <= u64(max(i64)) {
			// At most `max(i64)` here.
			return Prop_Value_I64(i64(v))
		}
		if kind == .U64 {
			return Prop_Value_U64(v)
		}
		if kind == .F64 {
			// Integers in a float column are taken as floats.
			return Prop_Value_F64(f64(v))
		}
		buf: [32]u8
		return Prop_Value_Str(strings.clone(strconv.write_uint(buf[:], v, 10), allocator))
	case f32:
		if kind == .F32 {
			return Prop_Value_F32(v)
		}
		if kind == .F64 {
			return Prop_Value_F64(f64(v))
		}
		return Prop_Value_Str(compact_float_text(v, allocator))
	case f64:
		if kind == .F64 {
			return Prop_Value_F64(v)
		}
		return Prop_Value_Str(compact_float_text(v, allocator))
	case string:
		return Prop_Value_Str(strings.clone(v, allocator))
	}
	return prop_value_null(kind)
}

// `convert` of a signed integer.
@(private = "file")
convert_signed :: proc(kind: Prop_Kind, i: i64, allocator := context.allocator) -> Prop_Value {
	if kind == .I64 {
		return Prop_Value_I64(i)
	}
	if kind == .F64 {
		// Integers in a float column are taken as floats.
		return Prop_Value_F64(f64(i))
	}
	buf: [32]u8
	return Prop_Value_Str(strings.clone(strconv.write_int(buf[:], i, 10), allocator))
}

// `x` as text: `NaN`, `inf` and `-inf` by name, and a finite value as its
// shortest digits that read back the same, with at least one fraction digit
// (`0.1`, `-0.0`) or an exponent (`1e-7`, `1e+21`). Returns memory from
// `allocator`.
@(private = "file")
compact_float_text :: proc(x: $F, allocator := context.allocator) -> string where F == f64 || F == f32 {
	b := strings.builder_make(allocator)
	switch {
	case x != x:
		strings.write_string(&b, "NaN")
	case math.is_inf(x):
		strings.write_string(&b, "inf" if x > 0 else "-inf")
	case:
		when F == f64 {
			serde_json.write_f64(&b, x)
		} else {
			serde_json.write_f32(&b, x)
		}
	}
	return strings.to_string(b)
}
