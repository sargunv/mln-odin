#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
@(require) import geo_types "mln:third_party/geo_types" // feature: mlt
@(require) import mlt_core "mln:third_party/mlt_core" // feature: mlt
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// In temp memory.
encode_value :: proc(value: ^mln_style.Feature_Value) -> [dynamic]u8 {
	out := make([dynamic]u8, context.temp_allocator)
	#partial switch v in value {
	case string:
		bytes_field(&out, 1, transmute([]u8)v)
	case f64:
		varint(&out, (3 << 3) | 1)
		bits := transmute([8]u8)u64le(transmute(u64)v)
		append(&out, ..bits[:])
	case i64:
		varint_field(&out, 6, u64((v << 1) ~ (v >> 63)))
	case u64:
		varint_field(&out, 5, v)
	case bool:
		varint_field(&out, 7, u64(v))
	case:
		panic("no other values in these tiles")
	}
	return out
}

// A road network as one MVT layer "roads": few distinct values over
// many features, keys some features lack, a column of mixed types, a
// key unique to each feature, equal values at distinct value indices,
// a key twice in the key table and a feature with a key twice. Returns memory from
// `context.allocator`.
roads :: proc() -> [dynamic]u8 {
	Tag :: struct {
		key:   string,
		value: mln_style.Feature_Value,
	}
	temp := context.temp_allocator
	classes := [4]string{"motorway", "primary", "minor", "path"}
	geom_types := [6]u64{2, 2, 2, 3, 1, 0}
	keys := make([dynamic]string, temp)
	values := make([dynamic][dynamic]u8, temp)
	value_index := make(map[string]u32, temp)
	features := make([dynamic][dynamic]u8, temp)
	for i in u64(0) ..< 400 {
		tags := make([dynamic]Tag, temp)
		append(&tags, Tag{"class", classes[i % 4]})
		append(&tags, Tag{"layer", i64(i) % 5 - 2})
		append(&tags, Tag{"ramp", i % 11 == 0})
		append(&tags, Tag{"mixed", mln_style.Feature_Value(u64(1)) if i % 2 == 0 else mln_style.Feature_Value("1")})
		append(&tags, Tag{"width", f64(i % 3) + 1.5})
		append(&tags, Tag{"name", fmt.aprintf("road %d", i, allocator = temp)})
		append(&tags, Tag{"prefix", "cl"})
		if i % 3 == 0 {
			append(&tags, Tag{"brunnel", "bridge"})
		}
		if i % 13 == 0 {
			// A repeated key: the first tag wins.
			inject_at(&tags, 0, Tag{"class", "ferry"})
		}
		packed_tags := make([dynamic]u8, temp)
		for &tag, n in tags {
			// "class" is in the key table twice; features alternate.
			key_at := -1
			skip := (int(i) + n) % 2
			for k, at in keys {
				if k == tag.key {
					if skip == 0 {
						key_at = at
						break
					}
					skip -= 1
				}
			}
			if key_at < 0 {
				append(&keys, tag.key)
				key_at = len(keys) - 1
			}
			encoded := encode_value(&tag.value)
			value_at, known := value_index[string(encoded[:])]
			if !known || i % 37 == 0 {
				append(&values, encoded)
				value_at = u32(len(values) - 1)
				if !known {
					value_index[string(encoded[:])] = value_at
				}
			}
			varint(&packed_tags, u64(key_at))
			varint(&packed_tags, u64(value_at))
		}
		geom_type := geom_types[i % 6]
		geometry: []u8
		switch geom_type {
		case 1:
			geometry = {9, 2, 2}
		case 2:
			geometry = {9, 0, 0, 10, 2, 2}
		case 3:
			geometry = {9, 0, 0, 26, 2, 0, 0, 2, 1, 1, 15}
		case:
			geometry = {}
		}
		feature := make([dynamic]u8, temp)
		varint_field(&feature, 1, i)
		bytes_field(&feature, 2, packed_tags[:])
		varint_field(&feature, 3, geom_type)
		bytes_field(&feature, 4, geometry)
		append(&features, feature)
	}
	layer_bytes := make([dynamic]u8, temp)
	varint_field(&layer_bytes, 15, 2)
	name := "roads"
	bytes_field(&layer_bytes, 1, transmute([]u8)name)
	for feature in features {
		bytes_field(&layer_bytes, 2, feature[:])
	}
	for key in keys {
		bytes_field(&layer_bytes, 3, transmute([]u8)key)
	}
	for value in values {
		bytes_field(&layer_bytes, 4, value[:])
	}
	varint_field(&layer_bytes, 5, 4096)
	tile := make([dynamic]u8)
	bytes_field(&tile, 3, layer_bytes[:])
	return tile
}

// The tile of `roads`.
roads_data :: proc() -> Tile_Tile_Data {
	return mvt_tile_create(mln_wire.shared_bytes_create(roads()))
}

// Free it with `mln_style.filter_destroy`.
parse_filter :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> mln_style.Filter {
	value, json_err := serde_json.from_str(json_)
	defer serde_json.value_destroy(&value)
	testing.expectf(t, json_err == nil, "%s: %v", json_, json_err, loc = loc)
	convertible := mln_style.convertible_from_t(&value)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	filter, ok := mln_style.convert_filter(&convertible, functions, &error)
	testing.expectf(t, ok, "filter %s: %s", json_, error.message, loc = loc)
	return filter
}

// A global state of `key` with the string `value`. Free it with
// `mln_style.sorted_map_destroy`.
global_state_of :: proc(key, value: string) -> mln_style.Global_State_Map {
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	mln_style.sorted_map_insert(&state, strings.clone(key), mln_style.Feature_Value(strings.clone(value)))
	return state
}

// The layer `roads` of `data`; not ok after a failed check. Free it with
// `tile_layer_destroy`.
roads_layer :: proc(t: ^testing.T, data: ^Tile_Tile_Data, loc := #caller_location) -> (layer: Tile_Layer, ok: bool) {
	has_layer: bool
	err: Tile_Error
	layer, has_layer, err = tile_tile_data_layer(data, "roads")
	ok = testing.expect(t, err == nil && has_layer, "the layer roads", loc = loc)
	return layer, ok
}

// The filter that `passes` evaluates, and what it evaluates with apart from the
// feature.
Passes_Env :: struct {
	filter:   ^mln_style.Filter,
	context_: mln_style.Evaluation_Context,
}

// Whether the filter of `env` passes `feature`.
passes :: proc(feature: ^mln_style.Geometry_Tile_Feature, env: ^Passes_Env) -> bool {
	context_ := env.context_
	context_.feature = feature
	return mln_style.filter_evaluate(env.filter, &context_)
}

// Whether each feature of `layer` passes, in temp memory.
each_feature :: proc(t: ^testing.T, layer: ^Tile_Layer, env: ^Passes_Env, loc := #caller_location) -> []bool {
	result := make([]bool, tile_layer_len(layer), context.temp_allocator)
	for &passed, i in result {
		feature, err := tile_layer_feature(layer, i)
		defer tile_data_feature_destroy(&feature)
		if !testing.expectf(t, err == nil, "feature %d", i, loc = loc) {
			return result
		}
		passed = passes(&feature.geometry_tile_feature, env)
	}
	return result
}

// The features that `selected` contains, in temp memory.
as_bools :: proc(selected: ^Selected, len_: int) -> []bool {
	result := make([]bool, len_, context.temp_allocator)
	for &contained, i in result {
		contained = selected_contains(selected, i)
	}
	return result
}

// The features that `selected` gives, in temp memory.
as_indices :: proc(selected: ^Selected, len_: int) -> []int {
	result := make([dynamic]int, context.temp_allocator)
	it := selected_candidates(selected, len_)
	for index in selected_iter_next(&it) {
		append(&result, index)
	}
	return result[:]
}

// The indices of the `true`s of `passing`, in temp memory.
indices_of :: proc(passing: []bool) -> []int {
	result := make([dynamic]int, context.temp_allocator)
	for passed, i in passing {
		if passed {
			append(&result, i)
		}
	}
	return result[:]
}

// Asserts that filters select the same features of `layer`, the source
// layer `name`, in groups or by index as one by one, at each zoom: the
// `grouped` ones in groups or by index, the `per_feature` ones (which
// read more of a feature) by index if they are equalities, and one by
// one otherwise. Returns the groups, which the caller frees with
// `filter_groups_destroy`.
check_selection :: proc(
	t: ^testing.T,
	name: string,
	layer: ^Tile_Layer,
	grouped, per_feature: []string,
) -> Filter_Groups {
	global_state := global_state_of("class", "primary")
	defer mln_style.sorted_map_destroy(&global_state)
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	groups := filter_groups_default()
	for n in 0 ..< len(grouped) + len(per_feature) {
		expect_grouped := n < len(grouped)
		text := grouped[n] if expect_grouped else per_feature[n - len(grouped)]
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		filter := parse_filter(t, text)
		defer mln_style.filter_destroy(&filter)
		for zoom in ([2]f64{10.0, 14.0}) {
			context_ := mln_style.Evaluation_Context {
				zoom         = zoom,
				canonical    = &canonical,
				global_state = &global_state,
			}
			env := Passes_Env{&filter, context_}
			one_by_one := each_feature(t, layer, &env)
			selects_none := false
			for word in ([3]string{"nothing", "within", "zoom"}) {
				selects_none ||= strings.contains(text, word)
			}
			testing.expect(t, slice.contains(one_by_one, true) || selects_none, text)
			selected, ok := filter_groups_select(&groups, name, layer, &filter, &context_, passes, &env)
			defer selected_destroy(&selected)
			_, is_equality := mln_style.filter_equality(&filter)
			if expect_grouped || is_equality {
				if !testing.expectf(t, ok, "%s at %v", text, zoom) {
					continue
				}
				testing.expectf(
					t,
					slice.equal(as_bools(&selected, tile_layer_len(layer)), one_by_one),
					"%s at %v",
					text,
					zoom,
				)
				expected_indices := indices_of(one_by_one)
				actual_indices := as_indices(&selected, tile_layer_len(layer))
				testing.expectf(
					t,
					slice.equal(actual_indices, expected_indices),
					"candidates mismatch for %s at %v",
					text,
					zoom,
				)
			} else {
				testing.expect(t, !ok, text)
			}
		}
	}
	return groups
}

// The number of groups for `keys`, if the layer gave groups.
group_count :: proc(t: ^testing.T, groups: ^Filter_Groups, keys: []string, loc := #caller_location) -> Maybe(int) {
	for &set in groups.sets {
		if slice.equal(set.keys, keys) {
			if g, ok := &set.groups.?; ok {
				return len(g.first)
			}
			return nil
		}
	}
	testing.expect(t, false, "grouped", loc = loc)
	return nil
}

// Filters select the same features of an MVT layer in groups as one by
// one; those that read more of a feature evaluate each feature.
@(test)
layer__filter_groups__tests__grouped_selection_matches_each_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := roads_data()
	defer tile_tile_data_destroy(&data)
	layer, ok := roads_layer(t, &data)
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	grouped := [?]string {
		`["==", ["get", "class"], "motorway"]`,
		`["==", ["get", "class"], "ferry"]`,
		`["all", ["==", "$type", "LineString"], ["!=", "brunnel", "bridge"]]`,
		`["match", ["get", "class"], ["primary", "minor"], ["<", ["get", "layer"], 0], false]`,
		`["any", ["get", "ramp"], ["has", "brunnel"]]`,
		`["!has", "brunnel"]`,
		`["has", "nothing"]`,
		`["in", "class", "path", "minor"]`,
		`[">=", "layer", 0]`,
		`[">", ["get", "width"], 2]`,
		`["==", ["get", "mixed"], 1]`,
		`["to-boolean", ["get", "mixed"]]`,
		`["==", ["geometry-type"], "Polygon"]`,
		`["in", "$type", "Point", "Polygon"]`,
		`["==", ["get", ["concat", "cl", "ass"]], "path"]`,
		`["all", [">=", ["zoom"], 12], ["==", ["get", "class"], "path"]]`,
		`["step", ["zoom"], ["==", ["get", "class"], "minor"], 12, ["has", "brunnel"]]`,
		`["==", ["get", "class"], ["global-state", "class"]]`,
		`["let", "c", ["get", "class"], ["==", ["var", "c"], "minor"]]`,
	}
	per_feature := [?]string {
		`["<", ["id"], 30]`,
		`["has", "$id"]`,
		`["==", ["get", ["concat", ["get", "prefix"], "ass"]], "path"]`,
		`["==", ["get", "class", ["properties"]], "path"]`,
		`["==", ["get", "name"], "road 7"]`,
		`["within", {"type": "Polygon", "coordinates": [[[0, 0], [0, 1], [1, 1], [0, 0]]]}]`,
		`[">", ["distance", {"type": "Point", "coordinates": [0, 0]}], 0]`,
		`["<", ["get", "name"], "road 7"]`,
		`["==", ["%", ["number", ["id"]], 7], 3]`,
	}
	groups := check_selection(t, "roads", &layer, grouped[:], per_feature[:])
	defer filter_groups_destroy(&groups)
	// 400 roads in about 4 classes by 4 geometry types, plus the few
	// values at a second index.
	classes, has_groups := group_count(t, &groups, {"class"}).?
	testing.expectf(t, has_groups && classes < 50, "%v", classes)
	// A key unique to each feature gives no groups.
	testing.expect_value(t, group_count(t, &groups, {"name"}), nil)
}

// Planned keys let overlapping filter key subsets on an MVT layer reuse
// one extracted column table instead of rescanning the layer per subset.
@(test)
layer__filter_groups__tests__planned_mvt_keys_serve_overlapping_subsets_and_equalities :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := roads_data()
	defer tile_tile_data_destroy(&data)
	layer, ok := roads_layer(t, &data)
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	keys := make([dynamic]string)
	for key in ([4]string{"class", "brunnel", "ramp", "layer"}) {
		append(&keys, strings.clone(key))
	}
	planned := make(map[string][dynamic]string)
	planned[strings.clone("roads")] = keys
	groups := filter_groups_with_planned_keys(planned)
	defer filter_groups_destroy(&groups)
	context_ := mln_style.Evaluation_Context {
		zoom = 14.0,
	}
	texts := [?]string {
		`["==", ["get", "class"], "motorway"]`,
		`["==", ["get", "class"], "absent-class"]`,
		`["all", ["==", "$type", "LineString"], ["!=", "brunnel", "bridge"]]`,
		`["any", ["get", "ramp"], ["has", "brunnel"]]`,
		`["match", ["get", "class"], ["primary", "minor"], ["<", ["get", "layer"], 0], false]`,
	}
	for text in texts {
		filter := parse_filter(t, text)
		defer mln_style.filter_destroy(&filter)
		env := Passes_Env{&filter, context_}
		expected := indices_of(each_feature(t, &layer, &env))
		selected, has_selected := filter_groups_select(&groups, "roads", &layer, &filter, &context_, passes, &env)
		defer selected_destroy(&selected)
		if !testing.expect(t, has_selected, text) {
			continue
		}
		actual := as_indices(&selected, tile_layer_len(&layer))
		testing.expect(t, slice.equal(actual, expected), text)
	}
	testing.expect(t, len(groups.planned_keys) == 0)
	testing.expect_value(t, len(groups.mvt_codes), 1)
}

// An equality index serves only evaluations with the same inputs: the
// layouts of one tile evaluate with different ones.
@(test)
layer__filter_groups__tests__equality_index_is_per_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := roads_data()
	defer tile_tile_data_destroy(&data)
	layer, ok := roads_layer(t, &data)
	defer tile_layer_destroy(&layer)
	if !ok {
		return
	}
	filter := parse_filter(t, `["==", ["concat", ["get", "class"], ["global-state", "suffix"]], "minor-a"]`)
	defer mln_style.filter_destroy(&filter)
	a := global_state_of("suffix", "-a")
	defer mln_style.sorted_map_destroy(&a)
	b := global_state_of("suffix", "-b")
	defer mln_style.sorted_map_destroy(&b)
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	groups := filter_groups_default()
	defer filter_groups_destroy(&groups)
	for global_state in ([3]^mln_style.Global_State_Map{&a, &b, &a}) {
		context_ := mln_style.Evaluation_Context {
			zoom         = 14.0,
			canonical    = &canonical,
			global_state = global_state,
		}
		env := Passes_Env{&filter, context_}
		one_by_one := each_feature(t, &layer, &env)
		selected, has_selected := filter_groups_select(&groups, "roads", &layer, &filter, &context_, passes, &env)
		defer selected_destroy(&selected)
		if !testing.expect(t, has_selected) {
			continue
		}
		testing.expect(t, slice.equal(as_bools(&selected, tile_layer_len(&layer)), one_by_one))
	}
	testing.expect_value(t, len(groups.indexes), 2)
}

// Filters select the same features among more groups than a `u64` has bits, and
// among a layer whose last feature ends a word of the bitset or not.
@(test)
port__layer__filter_groups__selects_among_more_than_64_groups :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Points of one layer "points", whose "n" is their index modulo `modulus`.
	points :: proc(count, modulus: int) -> [dynamic]u8 {
		temp := context.temp_allocator
		layer_bytes := make([dynamic]u8, temp)
		varint_field(&layer_bytes, 15, 2)
		bytes_field(&layer_bytes, 1, transmute([]u8)string("points"))
		for i in 0 ..< count {
			feature := make([dynamic]u8, temp)
			tags := make([dynamic]u8, temp)
			varint(&tags, 0)
			varint(&tags, u64(i % modulus))
			bytes_field(&feature, 2, tags[:])
			varint_field(&feature, 3, 1)
			bytes_field(&feature, 4, {9, 2, 2})
			bytes_field(&layer_bytes, 2, feature[:])
		}
		bytes_field(&layer_bytes, 3, transmute([]u8)string("n"))
		for i in 0 ..< modulus {
			value := mln_style.Feature_Value(u64(i))
			encoded := encode_value(&value)
			bytes_field(&layer_bytes, 4, encoded[:])
		}
		varint_field(&layer_bytes, 5, 4096)
		tile := make([dynamic]u8)
		bytes_field(&tile, 3, layer_bytes[:])
		return tile
	}
	grouped := [?]string {
		`["<", ["get", "n"], 37]`,
		`[">=", ["get", "n"], 99]`,
		`["any", ["==", ["get", "n"], 5], ["==", ["get", "n"], 70]]`,
		`["has", "n"]`,
		`["has", "nothing"]`,
	}
	for count in ([3]int{448, 400, 401}) {
		data := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(points(count, 100))))
		defer tile_tile_data_destroy(&data)
		layer, has_layer, err := tile_tile_data_layer(&data, "points")
		defer tile_layer_destroy(&layer)
		if !testing.expect(t, err == nil && has_layer, "the layer points") {
			return
		}
		groups := check_selection(t, "points", &layer, grouped[:], {})
		defer filter_groups_destroy(&groups)
		testing.expect_value(t, group_count(t, &groups, {"n"}), 100)
	}
}

when FEATURE_MLT {
	// A road network as one MLT layer "roads", a column per key and type:
	// few distinct values over many features, keys some features lack, a
	// key unique to each feature, and every v1 geometry type. Returns memory from
	// `context.allocator`.
	roads_mlt :: proc() -> (tile: [dynamic]u8, err: mlt_core.Mlt_Error) {
		classes := [4]string{"motorway", "primary", "minor", "path"}
		names: [400]string
		for &name, i in names {
			name = fmt.aprintf("road %d", i, allocator = context.temp_allocator)
		}
		layer := mlt_core.layer_writer_make("roads", 4096) or_return
		defer mlt_core.layer_writer_destroy(&layer)
		class := mlt_core.layer_writer_add_property(&layer, "class", .Str) or_return
		level := mlt_core.layer_writer_add_property(&layer, "layer", .I32) or_return
		ramp := mlt_core.layer_writer_add_property(&layer, "ramp", .Bool) or_return
		width := mlt_core.layer_writer_add_property(&layer, "width", .F64) or_return
		height := mlt_core.layer_writer_add_property(&layer, "height", .F32) or_return
		osm_id := mlt_core.layer_writer_add_property(&layer, "osm_id", .I64) or_return
		rank := mlt_core.layer_writer_add_property(&layer, "rank", .U64) or_return
		admin := mlt_core.layer_writer_add_property(&layer, "admin", .U32) or_return
		name := mlt_core.layer_writer_add_property(&layer, "name", .Str) or_return
		prefix := mlt_core.layer_writer_add_property(&layer, "prefix", .Str) or_return
		brunnel := mlt_core.layer_writer_add_property(&layer, "brunnel", .Str) or_return
		types := [?]mlt_core.Geometry_Type {
			.Line_String,
			.Line_String,
			.Multi_Line_String,
			.Polygon,
			.Point,
			.Multi_Point,
			.Multi_Polygon,
		}
		for i in u32(0) ..< 400 {
			geometry_type := types[int(i) % len(types)]
			feature := mlt_core.layer_writer_feature(&layer, geometry_type)
			defer mlt_core.feature_writer_destroy(&feature)
			x := i32(i % 64) * 64
			line := [2][2]i32{{x, 0}, {x + 32, 32}}
			ring := [3][2]i32{{x, 0}, {x + 32, 0}, {x + 32, 32}}
			switch geometry_type {
			case .Point:
				mlt_core.feature_writer_points(&feature, line[:1]) or_return
			case .Multi_Point:
				mlt_core.feature_writer_points(&feature, line[:]) or_return
			case .Line_String, .Multi_Line_String:
				mlt_core.feature_writer_line(&feature, line[:]) or_return
			case .Polygon, .Multi_Polygon:
				mlt_core.feature_writer_exterior_ring(&feature, ring[:]) or_return
			case .Mesh:
				unreachable()
			}
			mlt_core.feature_writer_id(&feature, u64(i))
			if i % 17 != 0 {
				mlt_core.feature_writer_property(&feature, class, classes[i % 4]) or_return
			}
			mlt_core.feature_writer_property(&feature, level, i32(i) % 5 - 2) or_return
			mlt_core.feature_writer_property(&feature, ramp, i % 11 == 0) or_return
			mlt_core.feature_writer_property(&feature, width, f64(i % 3) + 1.5) or_return
			mlt_core.feature_writer_property(&feature, height, f32(i % 4) * 0.75 + 1.0) or_return
			mlt_core.feature_writer_property(&feature, osm_id, i64(4_000_000_000) + i64(i % 3)) or_return
			mlt_core.feature_writer_property(&feature, rank, u64(i % 7)) or_return
			mlt_core.feature_writer_property(&feature, admin, i % 4) or_return
			mlt_core.feature_writer_property(&feature, name, names[i]) or_return
			mlt_core.feature_writer_property(&feature, prefix, "cl") or_return
			if i % 3 == 0 {
				mlt_core.feature_writer_property(&feature, brunnel, "bridge") or_return
			}
			mlt_core.feature_writer_finish(&feature) or_return
		}
		cfg := mlt_core.encoder_config_from_profile(mlt_core.Profile_Native(.Cellular4_G))
		return mlt_core.layer_writer_encode(&layer, cfg)
	}

	// Filters select the same features of an MLT layer in groups as one by
	// one; those that read more of a feature evaluate each feature.
	@(test)
	layer__filter_groups__tests__grouped_mlt_selection_matches_each_feature :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		tile, encode_err := roads_mlt()
		if !testing.expectf(t, encode_err == nil, "%v", encode_err) {
			delete(tile)
			return
		}
		data := Tile_Tile_Data(mlt_tile_create(mln_wire.shared_bytes_create(tile)))
		defer tile_tile_data_destroy(&data)
		layer, ok := roads_layer(t, &data)
		defer tile_layer_destroy(&layer)
		if !ok {
			return
		}
		grouped := [?]string {
			`["==", ["get", "class"], "motorway"]`,
			`["!has", "class"]`,
			`["all", ["==", "$type", "LineString"], ["!=", "brunnel", "bridge"]]`,
			`["match", ["get", "class"], ["primary", "minor"], ["<", ["get", "layer"], 0], false]`,
			`["any", ["get", "ramp"], ["has", "brunnel"]]`,
			`["has", "nothing"]`,
			`["in", "class", "path", "minor"]`,
			`[">=", "layer", 0]`,
			`[">", ["get", "width"], 2]`,
			`["<", ["get", "height"], 2.5]`,
			`["==", ["get", "osm_id"], 4000000001]`,
			`["<", ["get", "rank"], 3]`,
			`["==", ["get", "admin"], 2]`,
			`["==", ["geometry-type"], "Polygon"]`,
			`["in", "$type", "Point", "Polygon"]`,
			`["==", ["get", ["concat", "cl", "ass"]], "path"]`,
			`["all", [">=", ["zoom"], 12], ["==", ["get", "class"], "path"]]`,
			`["step", ["zoom"], ["==", ["get", "class"], "minor"], 12, ["has", "brunnel"]]`,
			`["==", ["get", "class"], ["global-state", "class"]]`,
			`["let", "c", ["get", "class"], ["==", ["var", "c"], "minor"]]`,
		}
		per_feature := [?]string {
			`["<", ["id"], 30]`,
			`["has", "$id"]`,
			`["==", ["get", ["concat", ["get", "prefix"], "ass"]], "path"]`,
			`["==", ["get", "class", ["properties"]], "path"]`,
			`["==", ["get", "name"], "road 7"]`,
			`["within", {"type": "Polygon", "coordinates": [[[0, 0], [0, 1], [1, 1], [0, 0]]]}]`,
			`[">", ["distance", {"type": "Point", "coordinates": [0, 0]}], 0]`,
			`["<", ["get", "name"], "road 7"]`,
			`["==", ["%", ["number", ["id"]], 7], 3]`,
		}
		groups := check_selection(t, "roads", &layer, grouped[:], per_feature[:])
		defer filter_groups_destroy(&groups)
		// 400 roads in 4 classes or none, by 3 geometry types.
		testing.expect_value(t, group_count(t, &groups, {"class"}), 15)
		// A key unique to each feature gives no groups.
		testing.expect_value(t, group_count(t, &groups, {"name"}), nil)
	}
}

// A layer "l" of points with one key "n" or none, whose values `values` lists by
// feature: nil for a feature without the key. `malformed` adds a feature that names a
// value the layer lacks. Free it with `tile_tile_data_destroy`.
valued_points :: proc(values: []Maybe(mln_style.Feature_Value), malformed := false) -> Tile_Tile_Data {
	temp := context.temp_allocator
	layer_bytes := make([dynamic]u8, temp)
	varint_field(&layer_bytes, 15, 2)
	bytes_field(&layer_bytes, 1, transmute([]u8)string("l"))
	encoded_values := make([dynamic]u8, temp)
	known: u64
	point :: proc(layer_bytes: ^[dynamic]u8, value_at: Maybe(u64)) {
		feature := make([dynamic]u8, context.temp_allocator)
		if at, ok := value_at.?; ok {
			tags := make([dynamic]u8, context.temp_allocator)
			varint(&tags, 0)
			varint(&tags, at)
			bytes_field(&feature, 2, tags[:])
		}
		varint_field(&feature, 3, 1)
		bytes_field(&feature, 4, {9, 2, 2})
		bytes_field(layer_bytes, 2, feature[:])
	}
	for value in values {
		if own, ok := value.?; ok {
			encoded := encode_value(&own)
			bytes_field(&encoded_values, 4, encoded[:])
			point(&layer_bytes, known)
			known += 1
		} else {
			point(&layer_bytes, nil)
		}
	}
	if malformed {
		point(&layer_bytes, 99)
	}
	bytes_field(&layer_bytes, 3, transmute([]u8)string("n"))
	append(&layer_bytes, ..encoded_values[:])
	varint_field(&layer_bytes, 5, 4096)
	tile := make([dynamic]u8)
	bytes_field(&tile, 3, layer_bytes[:])
	return mvt_tile_create(mln_wire.shared_bytes_create(tile))
}

// Groups for the layer "l", whose keys are planned or not. Free them with
// `filter_groups_destroy`.
groups_of :: proc(planned: bool) -> Filter_Groups {
	if !planned {
		return filter_groups_default()
	}
	keys := make([dynamic]string)
	append(&keys, strings.clone("n"))
	planned_keys := make(map[string][dynamic]string)
	planned_keys[strings.clone("l")] = keys
	return filter_groups_with_planned_keys(planned_keys)
}

// Equalities with a literal of each type select what each feature's evaluation
// does, whether the operand is a property or is evaluated, and whether its key is
// planned or not; both zeros are equal, and NaN equals nothing.
@(test)
port__layer__filter_groups__equalities_select_values_of_each_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	Value :: mln_style.Feature_Value
	data := valued_points(
		{
			Value(true),
			Value(false),
			Value(f64(-0.0)),
			Value(u64(0)),
			Value(i64(-3)),
			Value(math.nan_f64()),
			Value("x"),
			nil,
		},
	)
	defer tile_tile_data_destroy(&data)
	layer, has_layer, err := tile_tile_data_layer(&data, "l")
	defer tile_layer_destroy(&layer)
	if !testing.expect(t, err == nil && has_layer, "the layer l") {
		return
	}
	Case :: struct {
		text:     string,
		selected: []int,
	}
	cases := [?]Case {
		{`["==", ["get", "n"], null]`, {7}},
		{`["==", ["get", "n"], true]`, {0}},
		{`["==", ["get", "n"], false]`, {1}},
		{`["==", ["get", "n"], 0]`, {2, 3}},
		{`["==", ["get", "n"], -0.0]`, {2, 3}},
		{`["==", ["get", "n"], -3]`, {4}},
		{`["==", ["get", "n"], "x"]`, {6}},
		{`["==", ["get", "n"], "y"]`, {}},
		// An operand without a column, and ones that are evaluated.
		{`["==", ["get", "other"], null]`, {0, 1, 2, 3, 4, 5, 6, 7}},
		{`["==", ["coalesce", ["get", "n"], null], null]`, {7}},
		{`["==", ["coalesce", ["get", "n"], null], true]`, {0}},
		{`["==", ["coalesce", ["get", "n"], null], false]`, {1}},
		{`["==", ["coalesce", ["get", "n"], null], 0]`, {2, 3}},
		{`["==", ["coalesce", ["get", "n"], null], "x"]`, {6}},
		// One that gives an array where the key is missing.
		{`["==", ["coalesce", ["get", "n"], ["literal", [1, 2]]], "x"]`, {6}},
	}
	for planned in ([2]bool{false, true}) {
		groups := groups_of(planned)
		defer filter_groups_destroy(&groups)
		for c in cases {
			filter := parse_filter(t, c.text)
			defer mln_style.filter_destroy(&filter)
			context_ := mln_style.Evaluation_Context {
				zoom = 14.0,
			}
			env := Passes_Env{&filter, context_}
			selected, has_selected := filter_groups_select(&groups, "l", &layer, &filter, &context_, passes, &env)
			defer selected_destroy(&selected)
			if !testing.expectf(t, has_selected, "%s", c.text) {
				continue
			}
			actual := as_indices(&selected, tile_layer_len(&layer))
			testing.expectf(t, slice.equal(actual, c.selected), "%s, planned %v: %v", c.text, planned, actual)
			one_by_one := indices_of(each_feature(t, &layer, &env))
			testing.expectf(t, slice.equal(actual, one_by_one), "%s: %v, not %v", c.text, actual, one_by_one)
			_, is_all := selected.(Selected_All)
			testing.expectf(t, is_all == (len(c.selected) == 8), "%s", c.text)
			_, is_empty := selected.(Selected_Empty)
			testing.expectf(t, is_empty == (len(c.selected) == 0), "%s", c.text)
		}
	}

	// A literal that no value equals is left to the filter.
	filter := parse_filter(t, `["==", ["get", "n"], ["/", 0, 0]]`)
	defer mln_style.filter_destroy(&filter)
	groups := filter_groups_default()
	defer filter_groups_destroy(&groups)
	context_ := mln_style.Evaluation_Context {
		zoom = 14.0,
	}
	env := Passes_Env{&filter, context_}
	_, selects := filter_groups_select(&groups, "l", &layer, &filter, &context_, passes, &env)
	testing.expect(t, !selects)
	testing.expect_value(t, len(groups.indexes), 0)
}

// An index serves the same operand over the same layer with the same inputs, and
// another where any of them differs; a transformed layer has none.
@(test)
port__layer__filter_groups__an_index_serves_one_layer_operand_and_set_of_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := valued_points({mln_style.Feature_Value("x"), nil})
	defer tile_tile_data_destroy(&data)
	layer, has_layer, err := tile_tile_data_layer(&data, "l")
	defer tile_layer_destroy(&layer)
	if !testing.expect(t, err == nil && has_layer, "the layer l") {
		return
	}
	filter := parse_filter(t, `["==", ["get", "n"], "x"]`)
	defer mln_style.filter_destroy(&filter)
	other_literal := parse_filter(t, `["==", ["get", "n"], "y"]`)
	defer mln_style.filter_destroy(&other_literal)
	other_operand := parse_filter(t, `["==", ["get", "m"], "x"]`)
	defer mln_style.filter_destroy(&other_operand)
	groups := filter_groups_default()
	defer filter_groups_destroy(&groups)

	base := mln_style.Evaluation_Context {
		zoom = 14.0,
	}
	zoom := mln_style.Evaluation_Context {
		zoom = 15.0,
	}
	no_zoom := base
	no_zoom.zoom = nil
	tiles := [3]mln_style.Canonical_Tile_ID{{0, 0, 0}, {1, 0, 0}, {1, 1, 0}}
	in_tile, in_tile_1, in_tile_2 := base, base, base
	in_tile.canonical = &tiles[0]
	in_tile_1.canonical = &tiles[1]
	in_tile_2.canonical = &tiles[2]
	mercator: mln_style.World_Mapping
	flat := identity()
	defer mln_style.world_mapping_destroy(&flat)
	in_mercator, in_flat := base, base
	in_mercator.world = &mercator
	in_flat.world = &flat
	coverage: mln_style.Font_Coverage_VTable
	faces: [2]u8
	fonts, other_fonts := base, base
	fonts.font_faces = {
		vtable = &coverage,
		data   = &faces[0],
	}
	other_fonts.font_faces = {
		vtable = &coverage,
		data   = &faces[1],
	}
	image_sets := [2]mln_style.Sorted_Set(string) {
		mln_style.sorted_set_make(string, nil),
		mln_style.sorted_set_make(string, nil),
	}
	defer for &set in image_sets {
		mln_style.sorted_set_destroy(&set)
	}
	images, other_images := base, base
	images.available_images = &image_sets[0]
	other_images.available_images = &image_sets[1]

	Case :: struct {
		name:     string,
		filter:   ^mln_style.Filter,
		context_: ^mln_style.Evaluation_Context,
	}
	cases := [?]Case {
		{"l", &filter, &base},
		{"m", &filter, &base},
		{"l", &other_operand, &base},
		{"l", &filter, &zoom},
		{"l", &filter, &no_zoom},
		{"l", &filter, &in_tile},
		{"l", &filter, &in_tile_1},
		{"l", &filter, &in_tile_2},
		{"l", &filter, &in_mercator},
		{"l", &filter, &in_flat},
		{"l", &filter, &fonts},
		{"l", &filter, &other_fonts},
		{"l", &filter, &images},
		{"l", &filter, &other_images},
	}
	select :: proc(groups: ^Filter_Groups, layer: ^Tile_Layer, case_: Case) -> bool {
		env := Passes_Env{case_.filter, case_.context_^}
		selected, has_selected := filter_groups_select(
			groups,
			case_.name,
			layer,
			case_.filter,
			case_.context_,
			passes,
			&env,
		)
		selected_destroy(&selected)
		return has_selected
	}
	for c, i in cases {
		testing.expectf(t, select(&groups, &layer, c), "case %d", i)
		testing.expect_value(t, len(groups.indexes), i + 1)
	}
	for c, i in cases {
		testing.expectf(t, select(&groups, &layer, c), "case %d again", i)
	}
	// Another literal reads the same index, and an equal mapping is the same world.
	mercator_too: mln_style.World_Mapping
	in_mercator.world = &mercator_too
	testing.expect(t, select(&groups, &layer, {"l", &filter, &in_mercator}))
	testing.expect(t, select(&groups, &layer, {"l", &other_literal, &base}))
	testing.expect_value(t, len(groups.indexes), len(cases))

	// Sets of keys are told apart by their source layers too.
	grouped := parse_filter(t, `["has", "n"]`)
	defer mln_style.filter_destroy(&grouped)
	for name, i in ([3]string{"l", "m", "l"}) {
		testing.expect(t, select(&groups, &layer, {name, &grouped, &base}))
		testing.expect_value(t, len(groups.sets), min(i + 1, 2))
	}

	edits := support.arc_create(Transformed_Features{}, transformed_features_destroy)
	base_layer, _, _ := tile_tile_data_layer(&data, "l")
	transformed := tile_layer_with_edits(base_layer, edits)
	defer tile_layer_destroy(&transformed)
	testing.expect(t, !select(&groups, &transformed, {"l", &filter, &base}))
	testing.expect(t, !select(&groups, &transformed, {"l", &grouped, &base}))
}

// A layer with a malformed feature gives no selection, by index or in groups, and
// what it kept says so the next time.
@(test)
port__layer__filter_groups__a_malformed_feature_leaves_the_filter_to_each_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := valued_points({mln_style.Feature_Value("x"), nil}, malformed = true)
	defer tile_tile_data_destroy(&data)
	layer, has_layer, err := tile_tile_data_layer(&data, "l")
	defer tile_layer_destroy(&layer)
	if !testing.expect(t, err == nil && has_layer, "the layer l") {
		return
	}
	texts := [?]string{`["==", ["get", "n"], "x"]`, `["==", ["coalesce", ["get", "n"], null], "x"]`, `["has", "n"]`}
	for planned in ([2]bool{false, true}) {
		groups := groups_of(planned)
		defer filter_groups_destroy(&groups)
		for text in texts {
			filter := parse_filter(t, text)
			defer mln_style.filter_destroy(&filter)
			context_ := mln_style.Evaluation_Context {
				zoom = 14.0,
			}
			env := Passes_Env{&filter, context_}
			for _ in 0 ..< 2 {
				selected, has_selected := filter_groups_select(&groups, "l", &layer, &filter, &context_, passes, &env)
				defer selected_destroy(&selected)
				testing.expectf(t, !has_selected, "%s, planned %v", text, planned)
			}
		}
		testing.expect_value(t, len(groups.indexes), 2)
		testing.expect_value(t, len(groups.sets), 1)
		codes, extracted := groups.mvt_codes["l"]
		testing.expect(t, extracted == planned && codes == nil)
	}
}

// A few passing groups are the one group's features, sorted, or a bitset.
@(test)
port__layer__filter_groups__a_selection_is_stored_sparsely :: proc(t: ^testing.T) {
	testkit.begin(t)
	Value :: mln_style.Feature_Value
	values: [130]Maybe(Value)
	for &value, i in values {
		value = Value(u64(i % 3))
	}
	data := valued_points(values[:])
	defer tile_tile_data_destroy(&data)
	layer, has_layer, err := tile_tile_data_layer(&data, "l")
	defer tile_layer_destroy(&layer)
	if !testing.expect(t, err == nil && has_layer, "the layer l") {
		return
	}
	// Grouping gives up past a quarter of the features and 8, as here each has a
	// value index of its own.
	filter := parse_filter(t, `["<", ["get", "n"], 1]`)
	defer mln_style.filter_destroy(&filter)
	groups := filter_groups_default()
	defer filter_groups_destroy(&groups)
	context_ := mln_style.Evaluation_Context {
		zoom = 14.0,
	}
	env := Passes_Env{&filter, context_}
	_, selects := filter_groups_select(&groups, "l", &layer, &filter, &context_, passes, &env)
	testing.expect(t, !selects)

	roads := roads_data()
	defer tile_tile_data_destroy(&roads)
	roads_, ok := roads_layer(t, &roads)
	defer tile_layer_destroy(&roads_)
	if !ok {
		return
	}
	Shape :: enum {
		Empty,
		All,
		Slice,
		Bits,
	}
	Case :: struct {
		text:  string,
		shape: Shape,
	}
	cases := [?]Case {
		{`["has", "nothing"]`, .Empty},
		{`["has", "class"]`, .All},
		{`["==", ["geometry-type"], "Point"]`, .Slice},
		{`["match", ["geometry-type"], "Point", true, false]`, .Slice},
		{`["in", "$type", "Point", "Polygon"]`, .Bits},
	}
	for c in cases {
		own := parse_filter(t, c.text)
		defer mln_style.filter_destroy(&own)
		own_env := Passes_Env{&own, context_}
		selected, has_selected := filter_groups_select(&groups, "roads", &roads_, &own, &context_, passes, &own_env)
		defer selected_destroy(&selected)
		shape: Shape
		switch _ in selected {
		case Selected_Empty:
			shape = .Empty
		case Selected_All:
			shape = .All
		case Selected_Slice:
			shape = .Slice
		case [dynamic]u64:
			shape = .Bits
		}
		testing.expectf(t, has_selected && shape == c.shape, "%s: %v", c.text, shape)

		copy_ := selected_clone(&selected)
		defer selected_destroy(&copy_)
		testing.expect(
			t,
			slice.equal(as_bools(&copy_, tile_layer_len(&roads_)), as_bools(&selected, tile_layer_len(&roads_))),
		)
	}
}

// The last of 64 and of 65 groups, a `u64`'s bits and one more, passes alone; and a
// filter reads a key that wasn't planned beside those that were.
@(test)
port__layer__filter_groups__the_last_group_of_a_full_mask_passes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for count in ([2]int{64, 65}) {
		// Each value once: enough features without the key let the layer group.
		values := make([]Maybe(mln_style.Feature_Value), 4 * count, context.temp_allocator)
		for i in 0 ..< count - 1 {
			values[i] = mln_style.Feature_Value(u64(i))
		}
		data := valued_points(values)
		defer tile_tile_data_destroy(&data)
		layer, has_layer, err := tile_tile_data_layer(&data, "l")
		defer tile_layer_destroy(&layer)
		if !testing.expect(t, err == nil && has_layer, "the layer l") {
			return
		}
		keys := make([dynamic]string)
		append(&keys, strings.clone("m"))
		planned_keys := make(map[string][dynamic]string)
		planned_keys[strings.clone("l")] = keys
		groups := filter_groups_with_planned_keys(planned_keys)
		defer filter_groups_destroy(&groups)
		filter := parse_filter(t, `["any", ["==", ["get", "n"], 3], ["!", ["has", "n"]]]`)
		defer mln_style.filter_destroy(&filter)
		last := parse_filter(t, `["!", ["has", "n"]]`)
		defer mln_style.filter_destroy(&last)
		for own in ([2]^mln_style.Filter{&filter, &last}) {
			context_ := mln_style.Evaluation_Context {
				zoom = 14.0,
			}
			env := Passes_Env{own, context_}
			selected, has_selected := filter_groups_select(&groups, "l", &layer, own, &context_, passes, &env)
			defer selected_destroy(&selected)
			testing.expect(t, has_selected)
			testing.expect(
				t,
				slice.equal(as_indices(&selected, tile_layer_len(&layer)), indices_of(each_feature(t, &layer, &env))),
			)
		}
		testing.expect_value(t, group_count(t, &groups, {"n"}), count)
	}
}

// The candidates of a bitset end with the features asked for, whatever its last
// word holds past them.
@(test)
port__layer__filter_groups__a_bitsets_candidates_stop_at_the_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	bits := make([dynamic]u64)
	append(&bits, 0b1001, 0, 0b101)
	selected := Selected(bits)
	defer selected_destroy(&selected)
	testing.expect(t, slice.equal(as_indices(&selected, 192), []int{0, 3, 128, 130}))
	testing.expect(t, slice.equal(as_indices(&selected, 130), []int{0, 3, 128}))
	testing.expect(t, slice.equal(as_indices(&selected, 3), []int{0}))
	testing.expect(t, !selected_contains(&selected, 192))
}

// Shares a list of indices and copies a bitset. Returns memory from
// `allocator`; free it with `selected_destroy`.
@(require_results)
selected_clone :: proc(self: ^Selected, allocator := context.allocator) -> Selected {
	switch &s in self {
	case Selected_Empty, Selected_All:
	case Selected_Slice:
		return Selected_Slice{support.arc_clone(s.indices), s.range}
	case [dynamic]u64:
		return slice.clone_to_dynamic(s[:], allocator)
	}
	return self^
}
