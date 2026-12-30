package mln_style

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// GeoJSON sources: features from GeoJSON data that the style or the API
// gives, or that the source's URL points to, cut into tiles or clustered.
//
// The data is tiled and clustered in the world square of the map that
// draws the source, Mercator's or a registered projection's; it stays
// lng/lat to the app. When the style's projection changes, the map tiles a
// source's data again in the new one from its URL's GeoJSON or the
// style's. A source keeps no GeoJSON set on it, in any projection.

// A `clusterProperties` member: its map expression, then its reduce expression.
Cluster_Expression :: struct {
	map_expression:    ^Shared_Expr, // Strong.
	reduce_expression: ^Shared_Expr, // Strong.
}

// Owned keys and values.
Cluster_Properties :: Sorted_Map(string, Cluster_Expression)

// The `destroy_v` of a `Cluster_Properties`: releases both expressions.
@(private = "file")
cluster_expression_destroy :: proc(value: ^Cluster_Expression) {
	support.arc_release(value.map_expression)
	support.arc_release(value.reduce_expression)
	value^ = {}
}

// The `clone_v` of a `Cluster_Properties` for `sorted_map_clone`: shares both
// expressions, whatever `allocator` is.
@(private = "file")
cluster_expression_clone :: proc(value: ^Cluster_Expression, allocator: runtime.Allocator) -> Cluster_Expression {
	return Cluster_Expression{support.arc_clone(value.map_expression), support.arc_clone(value.reduce_expression)}
}

// A GeoJSON source's options.
//
// Make one with `geo_json_options_default`, and free it with
// `geo_json_options_destroy`. Sources share theirs by refcount; `arc` is zero
// when it is held by value.
Geo_JSON_Options :: struct {
	using arc:          support.Arc,
	// GeoJSON-VT options
	minzoom:            u8,
	maxzoom:            u8,
	tile_size:          u16,
	buffer:             u16,
	tolerance:          f64,
	line_metrics:       bool,
	// How line layers interpret Z coordinates in meters. With nil (the
	// default), all positions draw in 2D. A missing Z counts as zero.
	// Absolute Z is an altitude. Ground Z is added to the exaggerated
	// terrain elevation. Terrain exaggeration never scales Z itself.
	height_mode:        Maybe(Height_Mode),

	// Clustering options
	cluster:            bool,
	cluster_radius:     u16,
	cluster_max_zoom:   u8,
	cluster_min_points: int,
	cluster_properties: Cluster_Properties, // Owned.

	// Feature ids
	// Whether each feature's id is its index in the data, in place of the
	// id it has.
	generate_id:        bool,
	// The property whose value is each feature's id, in place of the id it
	// has or `generate_id` gives it. A feature without the property has no
	// id.
	promote_id:         Maybe(string), // Owned.

	// The filter a feature must pass, evaluated at zoom 0, to be tiled or
	// clustered, and to take an index under `generate_id`.
	filter:             Maybe(Filter), // Owned.

	// Update options
	synchronous_update: bool,

	// The style's attribution for the source, reported by the map.
	attribution:        Maybe(string), // Owned.
	contents_allocator: runtime.Allocator,
}

// The specification's defaults, with no cluster properties. Returns memory from
// `allocator`; free it with `geo_json_options_destroy`.
@(require_results)
geo_json_options_default :: proc(allocator := context.allocator) -> Geo_JSON_Options {
	return Geo_JSON_Options {
		maxzoom = 18,
		tile_size = TILE_SIZE_I,
		buffer = 128,
		tolerance = 0.375,
		cluster_radius = 50,
		cluster_max_zoom = 17,
		cluster_min_points = 2,
		cluster_properties = sorted_map_make(
			string,
			Cluster_Expression,
			value_object_destroy_key,
			cluster_expression_destroy,
			allocator = allocator,
		),
		contents_allocator = allocator,
	}
}

// The copy shares the cluster properties' expressions. Returns memory from
// `allocator`; free it with `geo_json_options_destroy`.
@(require_results)
geo_json_options_clone :: proc(self: ^Geo_JSON_Options, allocator := context.allocator) -> Geo_JSON_Options {
	options := self^
	options.arc = {}
	options.cluster_properties = sorted_map_clone(
		&self.cluster_properties,
		value_object_clone_key,
		cluster_expression_clone,
		allocator,
	)
	if promote_id, ok := self.promote_id.?; ok {
		options.promote_id = strings.clone(promote_id, allocator)
	}
	if filter, ok := &self.filter.?; ok {
		options.filter = filter_clone(filter, allocator)
	}
	if attribution, ok := self.attribution.?; ok {
		options.attribution = strings.clone(attribution, allocator)
	}
	options.contents_allocator = allocator
	return options
}

// Frees what the options own. Leaves the zero value but for `arc`.
geo_json_options_destroy :: proc(self: ^Geo_JSON_Options) {
	sorted_map_destroy(&self.cluster_properties)
	if promote_id, ok := self.promote_id.?; ok {
		delete(promote_id, self.contents_allocator)
	}
	if filter, ok := &self.filter.?; ok {
		filter_destroy(filter)
	}
	if attribution, ok := self.attribution.?; ok {
		delete(attribution, self.contents_allocator)
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Writes `GeoJSONOptions { minzoom: .., .. }`, the cluster properties as their
// names and the filter as its serialized value.
geo_json_options_debug_format :: proc(b: ^strings.Builder, self: ^Geo_JSON_Options) {
	fmt.sbprintf(
		b,
		"GeoJSONOptions {{ minzoom: %d, maxzoom: %d, tile_size: %d, buffer: %d, tolerance: ",
		self.minzoom,
		self.maxzoom,
		self.tile_size,
		self.buffer,
	)
	support.write_rust_debug_f64(b, self.tolerance)
	fmt.sbprintf(b, ", line_metrics: %v, height_mode: ", self.line_metrics)
	if mode, ok := self.height_mode.?; ok {
		fmt.sbprintf(b, "Some(%v)", mode)
	} else {
		strings.write_string(b, "None")
	}
	fmt.sbprintf(
		b,
		", cluster: %v, cluster_radius: %d, cluster_max_zoom: %d, cluster_min_points: %d",
		self.cluster,
		self.cluster_radius,
		self.cluster_max_zoom,
		self.cluster_min_points,
	)
	strings.write_string(b, ", cluster_properties: [")
	for name, i in sorted_map_keys(&self.cluster_properties) {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, name)
	}
	fmt.sbprintf(b, "], generate_id: %v, promote_id: ", self.generate_id)
	support.write_rust_debug_maybe(b, self.promote_id, support.write_rust_debug_str)
	strings.write_string(b, ", filter: ")
	if filter, ok := &self.filter.?; ok {
		serialized := filter_serialize(filter, context.temp_allocator)
		strings.write_string(b, "Some(")
		feature_value_debug_format(b, &serialized)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	fmt.sbprintf(b, ", synchronous_update: %v, attribution: ", self.synchronous_update)
	support.write_rust_debug_maybe(b, self.attribution, support.write_rust_debug_str)
	strings.write_string(b, " }")
}

// A source's filtered features in input order. When a height mode is set, each
// feature has one height per position, including ring closures.
//
// Free them with `source_features_destroy`.
Source_Features :: struct {
	features: [dynamic]Feature(f64, Property_Map), // Owned.
	// The heights in feature order, nil for a two-dimensional source.
	heights:  Maybe([dynamic]Heights), // Owned.
}

// The features of `data`, filtered in lng/lat before `options` generates or
// promotes ids. With a height mode they keep their heights; those that are
// missing or that an `f32` can't hold count as zero meters.
//
// Takes ownership of `data`, whose memory came from `allocator`. Returns memory
// from `allocator`; free it with `source_features_destroy`. The error lives in
// temp memory.
source_features_make :: proc(
	data: geojson.Geo_Json,
	options: ^Geo_JSON_Options,
	allocator := context.allocator,
) -> (
	self: Source_Features,
	err: geojson.Error,
) {
	// Whether `feature` passes the filter, evaluated at zoom 0.
	passes :: proc(filter: ^Filter, feature: ^Feature(f64, Property_Map)) -> bool {
		params := Evaluation_Context {
			zoom = 0.0,
		}
		view := geo_json_feature_placed(feature, params)
		defer geo_json_feature_destroy(&view)
		cx := evaluation_context_with_geo_json_feature(params, &view)
		return filter_evaluate(filter, &cx)
	}
	input := geojson_features(data, allocator)
	defer geojson_features_destroy(&input, allocator)
	defer if err != nil {
		source_features_destroy(&self)
	}
	self.features = make([dynamic]Feature(f64, Property_Map), 0, len(input), allocator)
	height_mode, raised := options.height_mode.?
	if raised {
		self.heights = make([dynamic]Heights, 0, len(input), allocator)
	}
	for &slot in input {
		heights := Heights {
			mode   = height_mode,
			meters = make([dynamic]f32, allocator),
		}
		f := slot
		slot = {}
		feature, feature_err := feature_from_geojson(f, &heights.meters if raised else nil, allocator)
		if feature_err != nil {
			heights_destroy(&heights)
			return self, feature_err
		}
		if filter, ok := &options.filter.?; ok && !passes(filter, &feature) {
			heights_destroy(&heights)
			feature_destroy(&feature, allocator)
			continue
		}
		if property, ok := options.promote_id.?; ok {
			value, _ := sorted_map_get(&feature.properties, property)
			id := identifier_promoted(value, allocator)
			identifier_destroy(&feature.id, allocator)
			feature.id = id
		} else if options.generate_id {
			identifier_destroy(&feature.id, allocator)
			feature.id = u64(len(self.features))
		}
		append(&self.features, feature)
		if list, ok := &self.heights.?; ok {
			append(list, heights)
		}
	}
	return self, nil
}

source_features_destroy :: proc(self: ^Source_Features) {
	for &feature in self.features {
		feature_destroy(&feature, self.features.allocator)
	}
	delete(self.features)
	if heights, ok := &self.heights.?; ok {
		for &h in heights {
			heights_destroy(&h)
		}
		delete(heights^)
	}
	self^ = {}
}

// The features without heights, as used for point clustering. Takes ownership
// of `self`; free each feature with `feature_destroy`, then the array.
@(require_results)
source_features_into_features :: proc(self: Source_Features) -> [dynamic]Feature(f64, Property_Map) {
	self := self
	features := self.features
	self.features = nil
	source_features_destroy(&self)
	return features
}

@(private = "file")
default_options_once: sync.Once

@(private = "file")
default_options_static: ^Geo_JSON_Options // Strong; written once, under default_options_once

// The default options, as one shared instance, made on first use from
// `support.process_allocator()`: a new strong reference (release it with
// `support.arc_release`).
@(require_results)
geo_json_options_default_options :: proc() -> ^Geo_JSON_Options {
	sync.once_do(&default_options_once, proc() {
		allocator := support.process_allocator()
		default_options_static = support.arc_create(
			geo_json_options_default(allocator),
			geo_json_options_destroy,
			allocator,
		)
	})
	return support.arc_clone(default_options_static)
}

// The GeoJSON source type.
//
// Never a value: `Source_Data(Geo_Json_Source_Type)` reads the type of its
// field.
Geo_Json_Source_Type :: struct {
	options: Geo_Json_Source_Options,
}

// GeoJSON that the style gives as a source's `data`, or why it isn't
// GeoJSON, which fails the source as it loads rather than the style.
//
// The GeoJSON when `err` is nil, else the message. Lives only behind its
// refcount; the last `support.arc_release` destroys the GeoJSON and the
// message. Crosses threads.
Inline_Geo_Json :: struct {
	using arc: support.Arc,
	value:     geojson.Geo_Json, // Owned.
	err:       Maybe(string), // Owned.
}

// Where a GeoJSON source gets its data. Nil if the source is empty, or if the
// app set its data directly.
Geo_Json_Input :: union {
	// A URL to load the GeoJSON from.
	string, // Owned.
	// GeoJSON written directly in the style.
	^Inline_Geo_Json, // Strong.
}

// A GeoJSON source's options.
//
// Free one with `geo_json_source_options_destroy`.
Geo_Json_Source_Options :: struct {
	options:            ^Geo_JSON_Options, // Strong.
	// Set it with `geo_json_source_options_set_input`.
	input:              Geo_Json_Input, // Owned.
	// `options.synchronous_update` until the source's override replaces it.
	synchronous_update: bool,
	allocator:          runtime.Allocator,
}

// The copy shares `options` and the inline GeoJSON. Returns memory from
// `allocator`; free it with `geo_json_source_options_destroy`.
@(require_results)
geo_json_source_options_clone :: proc(
	self: ^Geo_Json_Source_Options,
	allocator := context.allocator,
) -> Geo_Json_Source_Options {
	options := Geo_Json_Source_Options {
		options            = support.arc_clone(self.options),
		synchronous_update = self.synchronous_update,
		allocator          = allocator,
	}
	switch input in self.input {
	case string:
		options.input = strings.clone(input, allocator)
	case ^Inline_Geo_Json:
		options.input = support.arc_clone(input)
	}
	return options
}

geo_json_source_options_destroy :: proc(self: ^Geo_Json_Source_Options) {
	support.arc_release(self.options)
	geo_json_source_options_set_input(self, nil)
	self^ = {}
}

// Replaces where the source gets its data. Takes ownership of `input`, whose
// URL comes from the options' `allocator`.
geo_json_source_options_set_input :: proc(self: ^Geo_Json_Source_Options, input: Geo_Json_Input) {
	switch replaced in self.input {
	case string:
		delete(replaced, self.allocator)
	case ^Inline_Geo_Json:
		support.arc_release(replaced)
	}
	self.input = input
}

// A source's options of `options`, with neither a URL nor GeoJSON. Takes
// ownership of `options` (a strong reference). The URL it later gets comes
// from `allocator`; free the result with `geo_json_source_options_destroy`.
@(require_results)
geo_json_source_options_make :: proc(
	options: ^Geo_JSON_Options,
	allocator := context.allocator,
) -> Geo_Json_Source_Options {
	return Geo_Json_Source_Options {
		options = options,
		synchronous_update = options.synchronous_update,
		allocator = allocator,
	}
}

// Whether the source has GeoJSON to tile again when the style's projection
// changes: a URL to request it from, or the style's.
@(require_results)
geo_json_source_options_tiles_again :: proc(self: ^Geo_Json_Source_Options) -> bool {
	return self.input != nil
}

@(require_results)
geo_json_source_options_zoom_range :: proc(self: ^Geo_Json_Source_Options) -> Range(u8) {
	return Range(u8){min = self.options.minzoom, max = self.options.maxzoom}
}

GEO_JSON_SOURCE_TYPE_INFO :: Source_Type_Info {
	name       = "geojson",
	layer_kind = .Geometry,
	from_json  = true,
}

@(private = "file", rodata)
geo_json_style_vtable := Style_Source_Type_VTable(Geo_Json_Source_Type) {
	info            = GEO_JSON_SOURCE_TYPE_INFO,
	from_json       = convert_geojson_source,
	serialize       = geo_json_source_type_serialize,
	clone_options   = geo_json_source_options_clone,
	destroy_options = geo_json_source_options_destroy,
}

// The GeoJSON source type's style half, which the group
// `style_source_type_vtable` finds for `Geo_Json_Source_Type`.
// impl(StyleSourceType)
@(private)
geo_json_source_type_vtable :: proc($T: typeid) -> ^Style_Source_Type_VTable(T) where T == Geo_Json_Source_Type {
	return &geo_json_style_vtable
}

// Writes every option, and as `data` the source's URL. A source without
// a URL has no `data`, whether its GeoJSON came from its style JSON or
// the API, so that reading a source never copies its GeoJSON; adding
// the object back makes an empty source.
@(private = "file")
geo_json_source_type_serialize :: proc(source: ^Geo_Json_Source_Options, out: ^Json_Object) {
	allocator := out.allocator
	if url, ok := source.input.(string); ok {
		json_object_put(out, "data", serde_json.value_from_str(url, allocator))
	}
	options := source.options
	json_object_put(out, "minzoom", u64(options.minzoom))
	json_object_put(out, "maxzoom", u64(options.maxzoom))
	json_object_put(out, "buffer", u64(options.buffer))
	json_object_put(out, "tolerance", serde_json.value_from_f64(options.tolerance))
	json_object_put(out, "lineMetrics", options.line_metrics)
	if mode, ok := options.height_mode.?; ok {
		json_object_put(out, "heightMode", serde_json.value_from_str(style_enum_name(mode), allocator))
	}
	json_object_put(out, "cluster", options.cluster)
	json_object_put(out, "clusterRadius", u64(options.cluster_radius))
	json_object_put(out, "clusterMaxZoom", u64(options.cluster_max_zoom))
	json_object_put(out, "clusterMinPoints", serde_json.value_from_i64(i64(options.cluster_min_points)))
	if !sorted_map_is_empty(&options.cluster_properties) {
		properties := serde_json.object_make(allocator)
		it := sorted_map_iter(&options.cluster_properties)
		for name, expressions in sorted_map_iter_next(&it) {
			map_, reduce := expressions.map_expression, expressions.reduce_expression
			elements := make([dynamic]Feature_Value, 0, 2, context.temp_allocator)
			append(
				&elements,
				expr_serialize(&reduce.expr, context.temp_allocator),
				expr_serialize(&map_.expr, context.temp_allocator),
			)
			pair := Feature_Value(elements)
			json_object_put(&properties, name, value_to_json(&pair, allocator))
		}
		json_object_put(out, "clusterProperties", properties)
	}
	json_object_put(out, "generateId", options.generate_id)
	if property, ok := options.promote_id.?; ok {
		json_object_put(out, "promoteId", serde_json.value_from_str(property, allocator))
	}
	if filter, ok := &options.filter.?; ok {
		serialized := filter_serialize(filter, context.temp_allocator)
		json_object_put(out, "filter", value_to_json(&serialized, allocator))
	}
	json_object_put(out, "synchronousUpdate", source.synchronous_update)
	if attribution, ok := options.attribution.?; ok {
		json_object_put(out, "attribution", serde_json.value_from_str(attribution, allocator))
	}
}

// The edit that makes the GeoJSON source `id` load its data from `url`. Its
// data stays until the URL's arrives. Copies `id` and `url` into memory from
// `allocator`; free the result with `edit_destroy`.
@(require_results)
geo_json_source_type_set_url :: proc(id: string, url: string, allocator := context.allocator) -> Edit {
	Url :: struct {
		url:       string, // Owned.
		allocator: runtime.Allocator,
	}
	return edit_update_source(
		Geo_Json_Source_Type,
		id,
		"a GeoJSON source",
		Url{strings.clone(url, allocator), allocator},
		proc(captured: ^Url, data: ^Source_Data(Geo_Json_Source_Type)) -> bool {
			options := &data.options
			geo_json_source_options_set_input(options, strings.clone(captured.url, options.allocator))
			data.load += 1
			return true
		},
		proc(captured: ^Url) {delete(captured.url, captured.allocator)},
		allocator,
	)
}

// The edit that sets whether the tiles of the GeoJSON source `id` lay out
// in the call that asks for them, in place of its `synchronous_update`
// option. Copies `id` into memory from `allocator`; free the result with
// `edit_destroy`.
@(require_results)
geo_json_source_type_set_synchronous :: proc(id: string, synchronous: bool, allocator := context.allocator) -> Edit {
	return edit_update_source(
		Geo_Json_Source_Type,
		id,
		"a GeoJSON source",
		synchronous,
		proc(synchronous: ^bool, data: ^Source_Data(Geo_Json_Source_Type)) -> bool {
			changed := data.options.synchronous_update != synchronous^
			data.options.synchronous_update = synchronous^
			return changed
		},
		allocator = allocator,
	)
}

// A GeoJSON source with `options` and no data until it gets some or a URL.
// Copies `id`; takes ownership of `options` (a strong reference). Returns
// memory from `allocator`; free it with `source_destroy`.
@(require_results)
geojson_source :: proc(id: string, options: ^Geo_JSON_Options, allocator := context.allocator) -> Source {
	return source_make(
		id,
		Source_Data(Geo_Json_Source_Type){options = geo_json_source_options_make(options, allocator)},
		allocator,
	)
}
