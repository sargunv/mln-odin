package mln_ffi_c

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// `query.h`: the features that a render session drew or loaded, and the
// clusters of its clustered GeoJSON sources.

@(private, require_results)
point :: proc(point_: mln_screen_point) -> mln_engine.Screen_Coordinate {
	return {point_.x, point_.y}
}

// The runtime's form of a caller's query geometry. The runtime checks its
// points. Returns memory from `allocator`; free it with
// `mln_engine.rendered_query_geometry_destroy`.
//
// `geometry` is null or points to a readable struct of the size it
// declares, whose line string points are valid.
@(private)
query_geometry :: proc(
	geometry: ^mln_rendered_query_geometry,
	allocator := context.allocator,
) -> (
	result: mln_engine.Rendered_Query_Geometry,
	err: Error,
) {
	geometry := read_sized(geometry) or_return
	#partial switch geometry.type {
	case .POINT:
		return point(geometry.data.point), nil
	case .BOX:
		screen_box := geometry.data.box
		return mln_engine.Rendered_Query_Geometry_Box{min = point(screen_box.min), max = point(screen_box.max)}, nil
	case .LINE_STRING:
		line := geometry.data.line_string
		if line.point_count == 0 {
			return {}, error_invalid_argument("query line string must contain points")
		}
		if line.points == nil {
			return {}, error_invalid_argument("query line string points must not be null")
		}
		points := make([dynamic]mln_engine.Screen_Coordinate, 0, int(line.point_count), allocator)
		for point_ in slice.from_ptr(line.points, int(line.point_count)) {
			append(&points, point(point_))
		}
		return points, nil
	}
	return {}, error_invalid_argument("rendered query geometry type is invalid")
}

// Frees the texts, which are from the list's allocator, and the list, and
// leaves nil.
@(private = "file")
texts_destroy :: proc(values: ^[dynamic]string) {
	for text in values {
		delete(text, values.allocator)
	}
	delete(values^)
	values^ = nil
}

// The texts of `count` views at `views`, which `name` names: copies. Returns
// memory from `allocator`; free each string, then the array.
//
// `views` is null or points to `count` readable views, each valid for
// `buffer_text`.
@(private = "file")
texts :: proc(
	views: ^mln_buffer_view,
	count: uint,
	name: string,
	allocator := context.allocator,
) -> (
	result: [dynamic]string,
	err: Error,
) {
	if count == 0 {
		return make([dynamic]string, allocator), nil
	}
	if views == nil {
		return nil, error_invalid_argumentf("%s must not be null", name)
	}
	values := make([dynamic]string, 0, int(count), allocator)
	defer if err != nil {
		texts_destroy(&values)
	}
	for view in slice.from_ptr(views, int(count)) {
		if view.data == nil && view.size != 0 {
			return nil, error_invalid_argumentf("%s has a view without bytes", name)
		}
		text := buffer_text(view, name) or_return
		append(&values, strings.clone(text, allocator))
	}
	return values, nil
}

// The filter that a caller's JSON names, parsed against `functions` on the
// parse thread, or nil for an empty view. Borrows `functions`. Returns memory
// from `allocator`; free it with `mln_style.filter_destroy`.
//
// As for `buffer_text`.
@(private = "file")
filter :: proc(
	view: mln_buffer_view,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	result: Maybe(mln_style.Filter),
	err: Error,
) {
	Captures :: struct {
		// Borrowed: valid until `run`, which waits, returns.
		json:      string,
		functions: ^mln_style.Functions,
		allocator: runtime.Allocator,
	}
	Parsed :: struct {
		value: mln_style.Filter, // Owned.
		err:   Error,
	}
	parse :: proc(
		json_: string,
		functions: ^mln_style.Functions,
		allocator: runtime.Allocator,
	) -> (
		value: mln_style.Filter,
		err: Error,
	) {
		document, json_err := serde_json.from_str(json_, allocator)
		if json_err != nil {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "query filter is not valid JSON: ")
			serde_json.error_format(&b, json_err)
			return {}, error_invalid_argument(strings.to_string(b))
		}
		defer serde_json.value_destroy(&document, allocator)
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		convertible := mln_style.convertible_from_t(&document)
		converted, ok := mln_style.convert_filter(&convertible, functions, &error, allocator)
		if !ok {
			return {}, error_invalid_argumentf("query filter is invalid: %s", error.message)
		}
		return converted, nil
	}
	json_ := buffer_text(view, "query filter") or_return
	if json_ == "" {
		return nil, nil
	}
	parsed := run(support.task_make(Captures{json_, functions, allocator}, proc(captures: ^Captures, out: ^Parsed) {
			out.value, out.err = parse(captures.json, captures.functions, captures.allocator)
		})) or_return
	parsed.err or_return
	return parsed.value, nil
}

// The options that `options` names, its filter parsed against `functions`, which
// it borrows. Returns memory from `allocator`; free it with
// `mln_engine.rendered_query_options_destroy`.
//
// `options` is null or points to a readable struct of the size it
// declares, whose views are valid.
@(private)
rendered_options :: proc(
	options: ^mln_rendered_feature_query_options,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	result: mln_engine.Rendered_Query_Options,
	err: Error,
) {
	if options == nil {
		return {}, nil
	}
	options := read_sized(options) or_return
	fields := check_fields(
		options.fields,
		KNOWN_RENDERED_FEATURE_QUERY_OPTION_FIELDS,
		"mln_rendered_feature_query_options.fields",
	) or_return
	layer_ids: Maybe([dynamic]string)
	if .LAYER_IDS in fields {
		layer_ids = texts(options.layer_ids, options.layer_id_count, "query layer IDs", allocator) or_return
	}
	defer if err != nil {
		if ids, ok := &layer_ids.?; ok {
			texts_destroy(ids)
		}
	}
	filter_ := filter(options.filter, functions, allocator) or_return
	return mln_engine.rendered_query_options_make(layer_ids, filter_, allocator), nil
}

// The options that `options` names, its filter parsed against `functions`, which
// it borrows. Returns memory from `allocator`; free it with
// `mln_engine.source_query_options_destroy`.
//
// `options` is null or points to a readable struct of the size it
// declares, whose views are valid.
@(private = "file")
source_options :: proc(
	options: ^mln_source_feature_query_options,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	result: mln_engine.Source_Query_Options,
	err: Error,
) {
	if options == nil {
		return {}, nil
	}
	options := read_sized(options) or_return
	fields := check_fields(
		options.fields,
		KNOWN_SOURCE_FEATURE_QUERY_OPTION_FIELDS,
		"mln_source_feature_query_options.fields",
	) or_return
	source_layers: Maybe([dynamic]string)
	if .SOURCE_LAYER_IDS in fields {
		source_layers = texts(
			options.source_layer_ids,
			options.source_layer_id_count,
			"query source layer IDs",
			allocator,
		) or_return
	}
	defer if err != nil {
		if ids, ok := &source_layers.?; ok {
			texts_destroy(ids)
		}
	}
	filter_ := filter(options.filter, functions, allocator) or_return
	return mln_engine.source_query_options_make(source_layers, filter_, allocator), nil
}

// A source ID that a query names, which must not be empty. A copy: returns
// memory from `allocator`.
//
// As for `buffer_text`.
@(private)
source_id :: proc(view: mln_buffer_view, allocator := context.allocator) -> (id: string, err: Error) {
	borrowed := buffer_text(view, "source_id") or_return
	if borrowed == "" {
		return "", error_invalid_argument("source_id must not be empty")
	}
	return strings.clone(borrowed, allocator), nil
}

// Returns memory from `allocator`; free it with `lent_text_destroy`.
@(private = "file", require_results)
feature_json :: proc(feature: ^mln_engine.Tile_Feature, allocator := context.allocator) -> Lent_Text {
	base := mln_engine.tile_feature_to_geojson_feature(feature, allocator)
	defer mln_style.feature_destroy(&base, allocator)
	converted := mln_style.feature_from_feature(&base, allocator)
	defer geojson.feature_destroy(&converted, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	geojson.feature_format(&b, &converted)
	return lent_text_make(strings.to_string(b), allocator)
}

// The texts of rendered features, which their result lends. Free it with
// `rendered_features_destroy`.
@(private = "file")
Rendered_Features :: distinct [dynamic][5]Lent_Text // Of each feature: its JSON, layer, source, source layer and state. Owned.

// Borrows `features`. Returns memory from `allocator`; free it with
// `rendered_features_destroy`.
@(private = "file", require_results)
rendered_features_make :: proc(
	features: []mln_engine.Tile_Feature,
	allocator := context.allocator,
) -> Rendered_Features {
	values := make([dynamic][5]Lent_Text, 0, len(features), allocator)
	for &feature in features {
		state: Lent_Text
		if !mln_style.sorted_map_is_empty(&feature.state) {
			// Borrows the state: only its text is kept.
			state_ := mln_style.Feature_Value(&feature.state)
			document := mln_style.value_to_json(&state_, allocator)
			defer serde_json.value_destroy(&document, allocator)
			text := serde_json.to_string(document, allocator)
			defer delete(text, allocator)
			state = lent_text_make(text, allocator)
		}
		append(
			&values,
			[5]Lent_Text {
				feature_json(&feature, allocator),
				lent_text_make(feature.layer, allocator),
				lent_text_make(feature.source, allocator),
				lent_text_make(feature.source_layer, allocator),
				state,
			},
		)
	}
	return Rendered_Features(values)
}

@(private = "file")
rendered_features_destroy :: proc(self: ^Rendered_Features) {
	for &texts_ in self {
		support.destroy_all(texts_[:], lent_text_destroy)
	}
	delete(self^)
	self^ = nil
}

// `value` points to the `mln_rendered_feature`s. `data` is a
// `^Rendered_Features`.
@(private = "file")
rendered_features_lend :: proc(data: rawptr) -> Strided {
	features := (^Rendered_Features)(data)
	items := make([dynamic]mln_rendered_feature, 0, len(features), context.temp_allocator)
	for &texts_ in features {
		append(
			&items,
			mln_rendered_feature {
				feature = lent_text_view(&texts_[0]),
				layer_id = lent_text_view(&texts_[1]),
				source_id = lent_text_view(&texts_[2]),
				source_layer_id = lent_text_view(&texts_[3]),
				state = lent_text_view(&texts_[4]),
			},
		)
	}
	return strided_make(items[:])
}

// `completion_value_make(features, &rendered_features_vtable, allocator)` is the
// completion's value.
@(private = "file", rodata)
rendered_features_vtable := Completion_Value_VTable {
	lend = rendered_features_lend,
	destroy = proc(data: rawptr) {rendered_features_destroy((^Rendered_Features)(data))},
}

// The texts of source features, which their result lends. Free it with
// `source_features_destroy`.
@(private = "file")
Source_Features :: distinct [dynamic][2]Lent_Text // Of each feature: its JSON and source layer. Owned.

@(private = "file")
source_features_destroy :: proc(self: ^Source_Features) {
	for &texts_ in self {
		support.destroy_all(texts_[:], lent_text_destroy)
	}
	delete(self^)
	self^ = nil
}

// `value` points to the `mln_source_feature`s. `data` is a `^Source_Features`.
@(private = "file")
source_features_lend :: proc(data: rawptr) -> Strided {
	features := (^Source_Features)(data)
	items := make([dynamic]mln_source_feature, 0, len(features), context.temp_allocator)
	for &texts_ in features {
		append(
			&items,
			mln_source_feature{feature = lent_text_view(&texts_[0]), source_layer_id = lent_text_view(&texts_[1])},
		)
	}
	return strided_make(items[:])
}

// `completion_value_make(features, &source_features_vtable, allocator)` is the
// completion's value.
@(private = "file", rodata)
source_features_vtable := Completion_Value_VTable {
	lend = source_features_lend,
	destroy = proc(data: rawptr) {source_features_destroy((^Source_Features)(data))},
}

// The features as the text of one GeoJSON feature collection. Borrows
// `features`. Returns memory from `allocator`; free it with `lent_text_destroy`.
@(private, require_results)
feature_collection :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	allocator := context.allocator,
) -> Lent_Text {
	// Not `geojson.feature_collection_from_iter`: it gives an empty collection
	// the bounding box `[]`, which isn't valid GeoJSON.
	collection := geojson.Feature_Collection {
		features = make([dynamic]geojson.Feature, 0, len(features), allocator),
	}
	defer geojson.feature_collection_destroy(&collection, allocator)
	for &feature in features {
		append(&collection.features, mln_style.feature_from_feature(&feature, allocator))
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	geojson.feature_collection_format(&b, &collection)
	return lent_text_make(strings.to_string(b), allocator)
}

// Frees the features and the list, and leaves nil.
@(private = "file")
tile_features_destroy :: proc(features: ^[dynamic]mln_engine.Tile_Feature) {
	support.destroy_all(features[:], mln_engine.tile_feature_destroy)
	delete(features^)
	features^ = nil
}

// The expression functions of the registry of `map_`: a new strong reference,
// which the caller releases with `support.arc_release`.
@(private = "file")
map_functions :: proc(map_: mln_map) -> (functions: ^mln_style.Functions, err: Error) {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	return support.arc_clone(mln_engine.registry_functions(mln_runtime.map_registry(&object.map_))), nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_query_rendered_features :: proc(
	map_: mln_map,
	geometry: ^mln_rendered_query_geometry,
	options: ^mln_rendered_feature_query_options,
	completion: ^mln_completion,
) -> Error {
	functions := map_functions(map_) or_return
	defer support.arc_release(functions)
	geometry := query_geometry(geometry) or_return
	defer mln_engine.rendered_query_geometry_destroy(&geometry)
	options := rendered_options(options, functions) or_return
	defer mln_engine.rendered_query_options_destroy(&options)
	object, reply := query_begin(
		[dynamic]mln_engine.Tile_Feature,
		map_,
		completion,
		proc(features: [dynamic]mln_engine.Tile_Feature) -> Completion_Value {
			features := features
			defer tile_features_destroy(&features)
			return completion_value_make(rendered_features_make(features[:]), &rendered_features_vtable)
		},
	) or_return
	defer support.arc_release(object)
	// The query takes both.
	taken_geometry, taken_options := geometry, options
	geometry, options = {}, {}
	return error_from_error(
		mln_runtime.map_query_rendered_features(&object.map_, taken_geometry, taken_options, reply),
	)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_query_source_features :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	options: ^mln_source_feature_query_options,
	completion: ^mln_completion,
) -> Error {
	functions := map_functions(map_) or_return
	defer support.arc_release(functions)
	id := source_id(source_id_, context.temp_allocator) or_return
	options := source_options(options, functions) or_return
	defer mln_engine.source_query_options_destroy(&options)
	object, reply := query_begin(
		[dynamic]mln_engine.Tile_Feature,
		map_,
		completion,
		proc(features: [dynamic]mln_engine.Tile_Feature) -> Completion_Value {
			features := features
			defer tile_features_destroy(&features)
			values := make([dynamic][2]Lent_Text, 0, len(features))
			for &feature in features {
				append(&values, [2]Lent_Text{feature_json(&feature), lent_text_make(feature.source_layer)})
			}
			return completion_value_make(Source_Features(values), &source_features_vtable)
		},
	) or_return
	defer support.arc_release(object)
	taken := options
	options = {}
	return error_from_error(mln_runtime.map_query_source_features(&object.map_, id, taken, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_cluster_features :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	cluster_id: u32,
	selection: ^mln_cluster_feature_selection,
	completion: ^mln_completion,
) -> Error {
	id := source_id(source_id_, context.temp_allocator) or_return
	selection := read_sized(selection) or_return
	leaves: Maybe(mln_cluster_leaf_page)
	#partial switch selection.kind {
	case .CHILDREN:
	case .LEAVES:
		leaves = selection.data.leaves
	case:
		return error_invalid_argumentf("cluster feature kind %d is invalid", u32(selection.kind))
	}
	object, reply := query_begin(
		mln_builtins.Features,
		map_,
		completion,
		proc(features: mln_builtins.Features) -> Completion_Value {
			features := features
			defer mln_builtins.features_destroy(&features)
			return lent_text_completion_value(feature_collection(features[:]))
		},
	) or_return
	defer support.arc_release(object)
	page, paged := leaves.?
	if !paged {
		return error_from_error(mln_runtime.map_cluster_children(&object.map_, id, cluster_id, reply))
	}
	return error_from_error(
		mln_runtime.map_cluster_leaves(
			&object.map_,
			id,
			cluster_id,
			mln_builtins.Page{limit = page.limit, offset = page.offset},
			reply,
		),
	)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_cluster_expansion_zoom :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	cluster_id: u32,
	completion: ^mln_completion,
) -> Error {
	id := source_id(source_id_, context.temp_allocator) or_return
	object, reply := query_begin(
		u8,
		map_,
		completion,
		proc(zoom: u8) -> Completion_Value {return u32_completion_value(u32(zoom))},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_cluster_expansion_zoom(&object.map_, id, cluster_id, reply))
}
