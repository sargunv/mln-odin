package mln_builtins

import "base:runtime"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// GeoJSON sources: features from GeoJSON data that the style or the API
// gives, or that the source's URL points to, cut into tiles or clustered.
// A source's description is its data, indexed for tiling or clustered as it
// loads; its tiles take their features from it, cut off the tiles' thread
// unless the source updates synchronously. `Tile_Index` cuts features into
// vector tiles, as geojson-vt does, and `Clusters` groups a clustered
// source's points into clusters for each zoom, as supercluster does.
//
// The data is tiled and clustered in the world square of the map that
// draws the source, Mercator's or a registered projection's. Data tiled for
// another projection than the map's draws nothing until the map has tiled
// the source's GeoJSON again in its own, as it does when the projection
// changes from the source's URL or the style; data set on the source warns
// once that it must be set again.

// The log targets of the GeoJSON sources' events.
@(private = "file")
PARSE_STYLE :: "mln_builtins::parse_style"
@(private)
GENERAL :: "mln_builtins::general"

// The engine half of the GeoJSON source type, whose style half is
// `mln_style.Geo_Json_Source_Type`. Its description is a strong
// `^Geo_JSON_Data`.
@(rodata)
geo_json_source_type := mln_engine.Source_Type_Type(mln_style.Geo_Json_Source_Type, ^Geo_JSON_Data) {
	DESCRIBES_IN_BACKGROUND = true,
	DESCRIBES_IN_WORLD      = true,
	load                    = geo_json_source_load,
	describe                = geo_json_source_describe,
	attribution             = geo_json_source_attribution,
	offline                 = geo_json_source_offline,
	supply                  = geo_json_source_supply,
	query_feature_extension = query_feature_extension,
	destroy_description     = geo_json_source_destroy_description,
}

// The GeoJSON at the source's URL, or the GeoJSON the style gives,
// which the source indexes as it describes it.
@(private = "file")
geo_json_source_load :: proc(
	source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	allocator: runtime.Allocator,
) -> mln_engine.Source_Loading_Load(^Geo_JSON_Data) {
	switch input in source.options.input {
	case string:
		return mln_engine.Fetch(mln_engine.Fetch_Source(strings.clone(input, allocator)))
	case ^mln_style.Inline_Geo_Json:
		return mln_engine.Source_Loading_Load_Describe{}
	}
	return mln_engine.Source_Loading_Load_Done{}
}

// Builds the fetched GeoJSON, or the GeoJSON the style gives, in the
// world square of `world`. Data that doesn't build is logged and
// describes an empty source, so that its tiles don't wait for data.
//
// Takes ownership of `data`, if there is any, and `respond` on every path.
@(private = "file")
geo_json_source_describe :: proc(
	options: ^mln_style.Geo_Json_Source_Options,
	world: ^mln_style.World_Mapping,
	data: mln_engine.Data,
	respond: support.Task(mln_engine.Described(^Geo_JSON_Data)),
) {
	respond := respond
	described: mln_engine.Described(^Geo_JSON_Data)
	if data != nil {
		described.value = build_geojson(data.bytes[:], options, world)
		support.arc_release(data)
	} else if inline, ok := options.input.(^mln_style.Inline_Geo_Json); ok {
		described.value = build_inline(inline, options, world)
	} else {
		described.err = mln_style.error_failed("unexpectedly empty GeoJSON")
	}
	support.task_run(&respond, described)
}

@(private = "file")
geo_json_source_attribution :: proc(
	source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	allocator: runtime.Allocator,
) -> (
	text: string,
	ok: bool,
) {
	attribution := source.options.options.attribution.? or_return
	return strings.clone(attribution, allocator), true
}

@(private = "file")
geo_json_source_offline :: proc(
	source: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type),
	allocator: runtime.Allocator,
) -> mln_engine.Offline_Resources {
	if url, ok := source.options.input.(string); ok {
		return mln_engine.Offline_Resources_Source{url = strings.clone(url, allocator)}
	}
	return mln_engine.Offline_Resources_None{}
}

@(private = "file")
geo_json_source_supply :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> mln_engine.Supply {
	return mln_engine.supply_tiles(Geo_Json_Origin{}, &geo_json_origin_type, allocator)
}

@(private = "file")
geo_json_source_destroy_description :: proc(description: ^^Geo_JSON_Data) {
	geo_json_data_release(description^)
	description^ = nil
}

// The features of tile `id`: a new strong reference, never nil. A tile past the
// maximum zoom or the last row is logged, and empty.
@(private = "file", require_results)
tile_features :: proc(index: ^Tile_Index, id: mln_style.Canonical_Tile_ID) -> ^mln_engine.Feature_Parts {
	parts, err := tile_index_parts(index, id.z, id.x, id.y)
	if err != nil {
		tile := strings.builder_make(context.temp_allocator)
		mln_style.canonical_tile_id_format(&tile, id)
		text := strings.builder_make(context.temp_allocator)
		tile_error_format(&text, err)
		support.log_event(
			.Error,
			GENERAL,
			"Failed to build GeoJSON tile data",
			{"tile", strings.to_string(tile)},
			{"error", strings.to_string(text)},
		)
		return feature_parts_default(index.allocator)
	}
	return parts
}

// A `Tile_Index`'s tiles, which it cuts as they are asked for.
//
// Lives only behind its refcount, as the implementation of its `Geo_JSON_Data`.
// Crosses threads.
@(private = "file")
Index_Data :: struct {
	using arc:     support.Arc,
	geo_json_data: Geo_JSON_Data,
	index:         Tile_Index, // Owned.
	height_range:  Maybe(mln_style.Range(f32)),
	// How lng/lat maps to the world square the data is tiled in.
	world:         mln_style.World_Mapping, // Owned.
}

@(private = "file")
index_data_destroy :: proc(self: ^Index_Data) {
	tile_index_destroy(&self.index)
	mln_style.world_mapping_destroy(&self.world)
}

@(private = "file", rodata)
index_data_vtable := Geo_JSON_Data_VTable {
	height_range   = index_data_height_range,
	tile           = index_data_tile,
	tile_data      = index_data_tile_data,
	cuts_on_demand = index_data_cuts_on_demand,
	world          = index_data_world,
}

@(private = "file")
index_data_height_range :: proc(self: ^Geo_JSON_Data) -> Maybe(mln_style.Range(f32)) {
	return container_of(self, Index_Data, "geo_json_data").height_range
}

@(private = "file")
index_data_tile :: proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> ^Shared_Tile_Features {
	parts := tile_features(&container_of(self, Index_Data, "geo_json_data").index, id)
	defer support.arc_release(parts)
	return support.arc_clone(parts.features)
}

@(private = "file")
index_data_tile_data :: proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> mln_engine.Tile_Tile_Data {
	return tile_features(&container_of(self, Index_Data, "geo_json_data").index, id)
}

@(private = "file")
index_data_cuts_on_demand :: proc(self: ^Geo_JSON_Data) -> bool {
	return true
}

@(private = "file")
index_data_world :: proc(self: ^Geo_JSON_Data) -> ^mln_style.World_Mapping {
	return &container_of(self, Index_Data, "geo_json_data").world
}

// Lives only behind its refcount, as the implementation of its `Geo_JSON_Data`
// and `Cluster_Queries`. Crosses threads.
@(private = "file")
Cluster_Data :: struct {
	using arc:       support.Arc,
	geo_json_data:   Geo_JSON_Data,
	cluster_queries: Cluster_Queries,
	clusters:        Clusters, // Owned.
	// How lng/lat maps to the world square the points were clustered in.
	world:           mln_style.World_Mapping, // Owned.
}

@(private = "file")
cluster_data_destroy :: proc(self: ^Cluster_Data) {
	clusters_destroy(&self.clusters)
	mln_style.world_mapping_destroy(&self.world)
}

@(private = "file", rodata)
cluster_data_geo_json_data_vtable := Geo_JSON_Data_VTable {
	tile     = cluster_data_tile,
	clusters = cluster_data_clusters,
	world    = cluster_data_world,
}

@(private = "file", rodata)
cluster_data_cluster_queries_vtable := Cluster_Queries_VTable {
	children       = cluster_data_children,
	leaves         = cluster_data_leaves,
	expansion_zoom = cluster_data_expansion_zoom,
}

@(private = "file")
cluster_data_tile :: proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> ^Shared_Tile_Features {
	data := container_of(self, Cluster_Data, "geo_json_data")
	allocator := data.arc.allocator
	return mln_engine.shared_geo_json_features_create(
		clusters_tile(&data.clusters, id.z, id.x, id.y, allocator),
		allocator,
	)
}

@(private = "file")
cluster_data_clusters :: proc(self: ^Geo_JSON_Data) -> ^Cluster_Queries {
	return &container_of(self, Cluster_Data, "geo_json_data").cluster_queries
}

@(private = "file")
cluster_data_world :: proc(self: ^Geo_JSON_Data) -> ^mln_style.World_Mapping {
	return &container_of(self, Cluster_Data, "geo_json_data").world
}

@(private = "file")
cluster_data_children :: proc(
	self: ^Cluster_Queries,
	cluster_id: u32,
	allocator: runtime.Allocator,
) -> (
	children: Features,
	err: mln_style.Error,
) {
	data := container_of(self, Cluster_Data, "cluster_queries")
	found, cluster_err := clusters_children(&data.clusters, cluster_id, allocator)
	return found, cluster_not_found(cluster_err)
}

@(private = "file")
cluster_data_leaves :: proc(
	self: ^Cluster_Queries,
	cluster_id: u32,
	page: Page,
	allocator: runtime.Allocator,
) -> (
	leaves: Features,
	err: mln_style.Error,
) {
	data := container_of(self, Cluster_Data, "cluster_queries")
	found, cluster_err := clusters_leaves(&data.clusters, cluster_id, page, allocator)
	return found, cluster_not_found(cluster_err)
}

@(private = "file")
cluster_data_expansion_zoom :: proc(self: ^Cluster_Queries, cluster_id: u32) -> (zoom: u8, err: mln_style.Error) {
	data := container_of(self, Cluster_Data, "cluster_queries")
	split_zoom, cluster_err := clusters_expansion_zoom(&data.clusters, cluster_id)
	return split_zoom, cluster_not_found(cluster_err)
}

// The text of `err`, in temp memory.
@(private = "file", require_results)
cluster_error_text :: proc(err: Cluster_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	cluster_error_format(&b, err)
	return strings.to_string(b)
}

// `err` as a not-found error; nil for nil. The error lives in temp memory.
@(private = "file", require_results)
cluster_not_found :: proc(err: Cluster_Error) -> mln_style.Error {
	if err == nil {
		return nil
	}
	return mln_style.error_not_found(cluster_error_text(err))
}

// `accumulated` may be nil. Returns memory from `allocator`; free it with
// `mln_style.feature_value_destroy`.
@(private = "file", require_results)
evaluate_feature :: proc(
	f: ^mln_style.Feature(f64, mln_style.Property_Map),
	expression: ^mln_style.Shared_Expr,
	accumulated: ^mln_style.Feature_Value,
	allocator := context.allocator,
) -> mln_style.Feature_Value {
	result, err := mln_style.evaluate_accumulated(&expression.expr, accumulated, f, allocator)
	if err != nil {
		return mln_style.Feature_Value_Null{}
	}
	defer mln_style.expression_value_destroy(&result, allocator)
	return mln_style.from_expression_value(mln_style.Feature_Value, &result, allocator) or_else {}
}

// A source's `clusterProperties`: each property's map expression evaluated
// on a point, folded with its reduce expression. Stack-built, as the
// implementation of its `Aggregate`.
@(private = "file")
Cluster_Expressions :: struct {
	aggregate:  Aggregate,
	properties: ^mln_style.Cluster_Properties, // Borrowed: valid while the points cluster.
}

@(private = "file", rodata)
cluster_expressions_vtable := Aggregate_VTable {
	map_   = cluster_expressions_map,
	reduce = cluster_expressions_reduce,
}

@(private = "file")
cluster_expressions_map :: proc(
	self: ^Aggregate,
	properties: ^mln_style.Property_Map,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	expressions := container_of(self, Cluster_Expressions, "aggregate")
	mapped := mln_style.value_object_make(allocator)
	// Borrows `properties`: the expressions only read them.
	feature := mln_style.Feature(f64, mln_style.Property_Map) {
		properties = properties^,
	}
	it := mln_style.sorted_map_iter(expressions.properties)
	for key, pair in mln_style.sorted_map_iter_next(&it) {
		value := evaluate_feature(&feature, pair.map_expression, nil, allocator)
		mln_style.sorted_map_insert(&mapped, strings.clone(key, allocator), value)
	}
	return mapped
}

@(private = "file")
cluster_expressions_reduce :: proc(
	self: ^Aggregate,
	accumulated: ^mln_style.Property_Map,
	other: ^mln_style.Property_Map,
) {
	expressions := container_of(self, Cluster_Expressions, "aggregate")
	allocator := accumulated.allocator
	// Borrows `other`: the expressions only read it.
	feature := mln_style.Feature(f64, mln_style.Property_Map) {
		properties = other^,
	}
	it := mln_style.sorted_map_iter(expressions.properties)
	for key, pair in mln_style.sorted_map_iter_next(&it) {
		if !mln_style.sorted_map_contains_key(other, key) {
			continue
		}
		null := mln_style.Feature_Value(mln_style.Feature_Value_Null{})
		so_far := mln_style.sorted_map_get(accumulated, key) or_else &null
		value := evaluate_feature(&feature, pair.reduce_expression, so_far, allocator)
		old, replaced := mln_style.sorted_map_insert(accumulated, strings.clone(key, allocator), value)
		if replaced {
			mln_style.feature_value_destroy(&old, allocator)
		}
	}
}

// The data of `features`, in lng/lat, tiled or clustered at their places
// in the world square of `world`. Only the features of a feature
// collection (`collection`) cluster.
//
// Takes ownership of `features`, whose memory came from `allocator`, on every
// path. A new strong reference, from `allocator`; the error lives in temp
// memory.
@(private)
create_geojson_index_data :: proc(
	features: mln_style.Source_Features,
	collection: bool,
	options: ^mln_style.Geo_JSON_Options,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> (
	data: ^Geo_JSON_Data,
	err: mln_style.Error,
) {
	features := features
	scale := f64(mln_style.EXTENT) / mln_style.TILE_SIZE_D
	if options.cluster && collection && len(features.features) > 0 {
		cluster_options := Cluster_Options {
			max_zoom    = options.cluster_max_zoom,
			extent      = u16(mln_style.EXTENT),
			radius      = scale * f64(options.cluster_radius),
			min_points  = options.cluster_min_points,
			generate_id = options.generate_id && options.promote_id == nil,
		}
		expressions := Cluster_Expressions {
			aggregate = {vtable = &cluster_expressions_vtable},
			properties = &options.cluster_properties,
		}
		aggregate := nil if mln_style.sorted_map_is_empty(&options.cluster_properties) else &expressions.aggregate
		clusters, cluster_err := clusters_make(
			mln_style.source_features_into_features(features),
			world,
			cluster_options,
			aggregate,
			allocator,
		)
		if cluster_err != nil {
			return nil, mln_style.error_invalid_argument(cluster_error_text(cluster_err))
		}
		clustered := support.arc_create(
			Cluster_Data{clusters = clusters, world = mln_style.world_mapping_clone(world)},
			cluster_data_destroy,
			allocator,
		)
		clustered.geo_json_data = {
			owner  = &clustered.arc,
			vtable = &cluster_data_geo_json_data_vtable,
		}
		clustered.cluster_queries = {
			vtable = &cluster_data_cluster_queries_vtable,
		}
		return &clustered.geo_json_data, nil
	}

	tile_options := GEOJSON_TILE_OPTIONS_DEFAULT
	tile_options.max_zoom = options.maxzoom
	tile_options.tile = {
		extent       = u16(mln_style.EXTENT),
		buffer       = support.saturating_cast(u16, support.round(scale * f64(options.buffer))),
		tolerance    = scale * options.tolerance,
		line_metrics = options.line_metrics,
	}
	tile_options.wrap = mln_style.world_mapping_wraps(world)
	features = mln_style.source_features_into_world(features, world, allocator)
	defer mln_style.source_features_destroy(&features)
	height_range: Maybe(mln_style.Range(f32))
	if list, ok := features.heights.?; ok {
		bounds: mln_style.Range(f32)
		for &heights in list {
			mln_style.heights_extend_range(&heights, &bounds)
		}
		height_range = bounds
	}
	index := tile_index_from_source(&features, world, tile_options, allocator)
	indexed := support.arc_create(
		Index_Data{index = index, height_range = height_range, world = mln_style.world_mapping_clone(world)},
		index_data_destroy,
		allocator,
	)
	indexed.geo_json_data = {
		owner  = &indexed.arc,
		vtable = &index_data_vtable,
	}
	return &indexed.geo_json_data, nil
}

// A tile's features, in tile coordinates. Features that come from one
// source feature share its property map.
//
// Its features' memory comes from the list's allocator; free it with
// `tile_features_destroy`.
Tile_Features :: [dynamic]mln_style.Feature(i16, ^mln_style.Shared_Property_Map)

// Shared features of a tile, which `mln_engine.Tile_Tile_Data` and
// `mln_engine.Feature_Parts` hold too:
// `mln_engine.shared_geo_json_features_create` makes one of a `Tile_Features`,
// and `support.arc_release` releases it.
Shared_Tile_Features :: mln_engine.Shared_Geo_Json_Features

// Features in lng/lat, or in the world square. Their memory comes from the
// list's allocator; free it with `features_destroy`.
Features :: [dynamic]mln_style.Feature(f64, mln_style.Property_Map)

// Frees each feature and the list.
@(private)
tile_features_destroy :: proc(self: ^Tile_Features) {
	support.destroy_all(self[:], mln_engine.geo_json_feature_destroy, self.allocator)
	delete(self^)
	self^ = nil
}

// Frees each feature and the list.
features_destroy :: proc(self: ^Features) {
	for &feature in self {
		mln_style.feature_destroy(&feature, self.allocator)
	}
	delete(self^)
	self^ = nil
}

// A deep copy. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`. Also the `clone_p` of a `mln_style.Feature`
// that holds one by value.
@(private, require_results)
property_map_clone :: proc(
	properties: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> mln_style.Property_Map {
	return mln_style.value_object_clone(properties, allocator)
}

// The `destroy_p` of a `mln_style.Feature` that holds one by value.
@(private)
property_map_destroy :: proc(properties: ^mln_style.Property_Map) {
	mln_style.sorted_map_destroy(properties)
}

// A GeoJSON source's data, tiled or clustered.
//
// An interface whose implementation holds the refcount (`owner`), shared with
// `geo_json_data_retain` and `geo_json_data_release`. Crosses threads.
Geo_JSON_Data :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Geo_JSON_Data_VTable,
}

// The methods of `Geo_JSON_Data`. The slots that may be nil say what the data
// then answers.
Geo_JSON_Data_VTable :: struct {
	// nil: the geometry has no Z coordinates.
	height_range:   proc(self: ^Geo_JSON_Data) -> Maybe(mln_style.Range(f32)),
	tile:           proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> ^Shared_Tile_Features,
	// nil: the features of `tile`.
	tile_data:      proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> mln_engine.Tile_Tile_Data,
	// nil: false.
	cuts_on_demand: proc(self: ^Geo_JSON_Data) -> bool,
	// nil: the data isn't clustered.
	clusters:       proc(self: ^Geo_JSON_Data) -> ^Cluster_Queries,
	world:          proc(self: ^Geo_JSON_Data) -> ^mln_style.World_Mapping,
}

// Adds a strong reference. Nil is allowed.
geo_json_data_retain :: proc(self: ^Geo_JSON_Data) -> ^Geo_JSON_Data {
	return support.arc_clone(self)
}

// Releases one strong reference; the last frees the data. Nil is allowed.
geo_json_data_release :: proc(self: ^Geo_JSON_Data) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Bounds of the geometry's Z coordinates in meters, including zero. They let a
// pitched view load tiles whose footprints are offscreen.
@(require_results)
geo_json_data_height_range :: proc(self: ^Geo_JSON_Data) -> Maybe(mln_style.Range(f32)) {
	return self.vtable.height_range(self) if self.vtable.height_range != nil else nil
}

// The features of tile `id`, made on the calling thread. The data may
// keep them, and hand them out again.
//
// A new strong reference, never nil, from the data's own allocator; release it
// with `support.arc_release`.
@(require_results)
geo_json_data_tile :: proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> ^Shared_Tile_Features {
	return self.vtable.tile(self, id)
}

// Tile `id`'s data: its features (`geo_json_data_tile`), with the
// polygons whole that the data cut the tile through, if it keeps them
// (`mln_engine.Feature_Parts`). Free it with
// `mln_engine.tile_tile_data_destroy`.
@(require_results)
geo_json_data_tile_data :: proc(self: ^Geo_JSON_Data, id: mln_style.Canonical_Tile_ID) -> mln_engine.Tile_Tile_Data {
	if self.vtable.tile_data == nil {
		return geo_json_data_tile(self, id)
	}
	return self.vtable.tile_data(self, id)
}

// Whether `geo_json_data_tile` cuts the tile from the features
// as it is asked, work worth taking off the caller's thread, rather
// than reading it from an index made with the data, as clusters do.
@(require_results)
geo_json_data_cuts_on_demand :: proc(self: ^Geo_JSON_Data) -> bool {
	return self.vtable.cuts_on_demand != nil && self.vtable.cuts_on_demand(self)
}

// The data's clusters; nil for data that isn't clustered. Borrowed: valid while
// the data lives.
@(require_results)
geo_json_data_clusters :: proc(self: ^Geo_JSON_Data) -> ^Cluster_Queries {
	return self.vtable.clusters(self) if self.vtable.clusters != nil else nil
}

// How lng/lat maps to the world square the data is tiled in, where it
// draws. Borrowed: valid while the data lives.
@(require_results)
geo_json_data_world :: proc(self: ^Geo_JSON_Data) -> ^mln_style.World_Mapping {
	return self.vtable.world(self)
}

// A page of a cluster's leaves: up to `limit` of them after skipping
// `offset`.
Page :: struct {
	limit:  u32,
	offset: u32,
}

// The clusters of clustered data. A cluster ID the data doesn't have
// fails with `mln_style.Error_Kind.Not_Found`.
//
// An interface embedded in its implementation, which `geo_json_data_clusters`
// lends.
Cluster_Queries :: struct {
	vtable: ^Cluster_Queries_VTable,
}

Cluster_Queries_VTable :: struct {
	children:       proc(
		self: ^Cluster_Queries,
		cluster_id: u32,
		allocator: runtime.Allocator,
	) -> (
		children: Features,
		err: mln_style.Error,
	),
	leaves:         proc(
		self: ^Cluster_Queries,
		cluster_id: u32,
		page: Page,
		allocator: runtime.Allocator,
	) -> (
		leaves: Features,
		err: mln_style.Error,
	),
	expansion_zoom: proc(self: ^Cluster_Queries, cluster_id: u32) -> (zoom: u8, err: mln_style.Error),
}

// The clusters and points that cluster `cluster_id` splits into at the
// next zoom level. Returns memory from `allocator`; free it with
// `features_destroy`. The error lives in temp memory.
cluster_queries_children :: proc(
	self: ^Cluster_Queries,
	cluster_id: u32,
	allocator := context.allocator,
) -> (
	children: Features,
	err: mln_style.Error,
) {
	return self.vtable.children(self, cluster_id, allocator)
}

// The points of cluster `cluster_id` on `page`. Returns memory from
// `allocator`; free it with `features_destroy`. The error lives in temp memory.
cluster_queries_leaves :: proc(
	self: ^Cluster_Queries,
	cluster_id: u32,
	page: Page,
	allocator := context.allocator,
) -> (
	leaves: Features,
	err: mln_style.Error,
) {
	return self.vtable.leaves(self, cluster_id, page, allocator)
}

// The zoom level at which cluster `cluster_id` splits into two or more
// clusters or points. The error lives in temp memory.
cluster_queries_expansion_zoom :: proc(self: ^Cluster_Queries, cluster_id: u32) -> (zoom: u8, err: mln_style.Error) {
	return self.vtable.expansion_zoom(self, cluster_id)
}

// Prepares GeoJSON for tiling in Mercator's world square, where a map in a
// built-in projection draws it, keeping only the features that pass the
// source's filter, evaluated at zoom 0. GeoJSON whose geometry `geo_types`
// can't hold (a position of fewer than two numbers), or that can't be
// clustered, such as a non-point feature, fails with
// `mln_style.Error_Kind.Invalid_Argument`.
//
// Takes ownership of `geojson_`, whose memory came from `allocator`, on every
// path; borrows `options`. The data is a new strong reference, from
// `allocator`, which any thread can use; release it with
// `geo_json_data_release`. The error lives in temp memory.
create_geojson_data :: proc(
	geojson_: geojson.Geo_Json,
	options: ^mln_style.Geo_JSON_Options,
	allocator := context.allocator,
) -> (
	data: ^Geo_JSON_Data,
	err: mln_style.Error,
) {
	world: mln_style.World_Mapping
	return create_geojson_data_in(geojson_, options, &world, allocator)
}

// `create_geojson_data`, tiled or clustered in the world square of
// `world`, which it clones: in that of the map that draws a source
// (`mln_engine.view_world`), the data draws
// there. Cluster children and leaves come back in lng/lat.
create_geojson_data_in :: proc(
	geojson_: geojson.Geo_Json,
	options: ^mln_style.Geo_JSON_Options,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> (
	data: ^Geo_JSON_Data,
	err: mln_style.Error,
) {
	_, collection := geojson_.(geojson.Feature_Collection)
	features, features_err := mln_style.source_features_make(geojson_, options, allocator)
	if features_err != nil {
		text := strings.builder_make(context.temp_allocator)
		geojson.error_format(&text, features_err)
		return nil, mln_style.error_invalid_argument(strings.to_string(text))
	}
	return create_geojson_index_data(features, collection, options, world, allocator)
}

// The data of GeoJSON text `data`, built with `options`. Text that isn't
// GeoJSON, or GeoJSON that can't be built, is logged and builds nothing (nil).
// A new strong reference, from `allocator`.
@(private = "file", require_results)
build_geojson :: proc(
	data: []u8,
	options: ^mln_style.Geo_Json_Source_Options,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> ^Geo_JSON_Data {
	if err, ok := support.utf8_validate(data); !ok {
		support.log_event(.Error, PARSE_STYLE, "Failed to parse GeoJSON data", {"error", support.utf8_error_text(err)})
		return nil
	}
	geojson_, err := geojson.geo_json_from_json_str(string(data), allocator)
	if err != nil {
		support.log_event(.Error, PARSE_STYLE, "Failed to parse GeoJSON data", {"error", serde_json.error_text(err)})
		return nil
	}
	return build_logged(geojson_, options, world, allocator)
}

// The data of `inline`, the GeoJSON a style gives, built with `options` in
// `world`, as `build_geojson` builds fetched GeoJSON. Borrows `inline`.
@(private = "file", require_results)
build_inline :: proc(
	inline: ^mln_style.Inline_Geo_Json,
	options: ^mln_style.Geo_Json_Source_Options,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> ^Geo_JSON_Data {
	if err, failed := inline.err.?; failed {
		support.log_event(.Error, PARSE_STYLE, "Failed to parse GeoJSON data", {"error", err})
		return nil
	}
	return build_logged(geojson.geo_json_clone(&inline.value, allocator), options, world, allocator)
}

// The data of `geojson_` built with `options` in the world square of
// `world`, or nil, logged, for GeoJSON that can't be built. Takes ownership of
// `geojson_`, whose memory came from `allocator`. A new strong reference, from
// `allocator`.
@(private = "file", require_results)
build_logged :: proc(
	geojson_: geojson.Geo_Json,
	options: ^mln_style.Geo_Json_Source_Options,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> ^Geo_JSON_Data {
	data, err := create_geojson_data_in(geojson_, options.options, world, allocator)
	if err != nil {
		support.log_event(.Error, PARSE_STYLE, "Failed to parse GeoJSON data", {"error", err.message})
		return nil
	}
	return data
}

// A GeoJSON source's tiles: the data they were made from, and whether they
// were made with synchronous updates. Free it with `geo_json_origin_destroy`.
@(private = "file")
Geo_Json_Origin :: struct {
	data:        ^Geo_JSON_Data, // Strong; may be nil.
	// Counts the changes of `data`, so that a tile tells whether its load
	// is of the data the source has now.
	version:     u64,
	// Where tiles of data that cuts them on demand are cut, off the tiles'
	// thread: a lane of its own, which takes turns with the workers' other
	// work.
	cuts:        Maybe(mln_engine.Task_Group), // Owned.
	synchronous: bool,
	// The data tiled for another projection that the origin warned about, if
	// any.
	warned:      support.Weak(Geo_JSON_Data), // Weak.
}

@(private = "file")
geo_json_origin_destroy :: proc(self: ^Geo_Json_Origin) {
	geo_json_data_release(self.data)
	if cuts, ok := &self.cuts.?; ok {
		mln_engine.task_group_destroy(cuts)
	}
	support.weak_release(&self.warned)
	self^ = {}
}

// What a `Geo_Json_Origin` keeps of a tile: the version of the data its latest
// load is of, and whether that load's cut is still to answer.
@(private = "file")
Tile_Load :: struct {
	version: u64,
	cutting: bool,
}

// Whether `data`, the data of the source `id` of `options`, is tiled in
// `world`, the map's, where it draws. Data tiled for another one would
// draw in the wrong place; when the source has no GeoJSON to tile in the
// map's, the origin warns once that the data must be set again.
@(private = "file", require_results)
geo_json_origin_draws :: proc(
	self: ^Geo_Json_Origin,
	id: string,
	options: ^mln_style.Geo_Json_Source_Options,
	world: ^mln_style.World_Mapping,
	data: ^Geo_JSON_Data,
) -> bool {
	if mln_style.world_mapping_equal(geo_json_data_world(data)^, world^) {
		return true
	}
	// The weak reference keeps the address from being another data's.
	warned := self.warned.ptr == data
	if !mln_style.geo_json_source_options_tiles_again(options) && !warned {
		support.log_event(
			.Warn,
			GENERAL,
			"GeoJSON source has data tiled for another projection and draws nothing; set its data again after " +
			"changing the projection.",
			{"source_id", id},
		)
		support.weak_release(&self.warned)
		self.warned = support.arc_downgrade(data)
	}
	return false
}

// Loads the tile from the source's data: cut on the pool unless the
// source updates synchronously. With `relayout`, the tile first drops
// its data and style.
@(private = "file")
geo_json_origin_load :: proc(self: ^Geo_Json_Origin, tile: ^Tile_Load, cx: ^mln_engine.Load_Context, relayout: bool) {
	if self.data == nil {
		return
	}
	if relayout {
		mln_engine.load_context_reset(cx)
	}
	replier := mln_engine.load_context_begin_load(cx)
	tile.version = self.version
	cuts: ^mln_engine.Task_Group
	if group, ok := &self.cuts.?; ok && !self.synchronous {
		cuts = group
	}
	features, answered := request_tile(self.data, mln_engine.load_context_id(cx).canonical, replier, cuts)
	if answered {
		tile.cutting = false
		mln_engine.load_context_deliver(cx, mln_engine.Tile_Payload(mln_engine.Tile_Payload_Geometry{features}))
	} else {
		tile.cutting = true
	}
}

// Loads the tile again if its load is of older data than the source
// has, once the tile has cut and laid out what it was given. New data
// would throw that work away: data that changes faster than a tile
// finishes would never show, while waiting shows each data a tile
// takes and folds the changes made meanwhile into the latest.
// Synchronous tiles finish within the update, and take new data at once.
@(private = "file")
geo_json_origin_refresh_tile :: proc(
	self: ^Geo_Json_Origin,
	tile: ^Tile_Load,
	cx: ^mln_engine.Load_Context,
	relayout: bool,
) -> bool {
	if tile.version == self.version {
		return true
	}
	if !self.synchronous && (tile.cutting || mln_engine.load_context_is_pipeline_active(cx)) {
		return false
	}
	if self.data == nil {
		tile.version = self.version
		return true
	}
	geo_json_origin_load(self, tile, cx, relayout)
	return true
}

@(private = "file", rodata)
geo_json_origin_type := mln_engine.Tile_Origin_Type(Geo_Json_Origin, Tile_Load, mln_engine.Tile_Tile_Data) {
	kind           = geo_json_origin_kind,
	source_version = geo_json_origin_source_version,
	update         = geo_json_origin_update,
	start          = geo_json_origin_start,
	receive        = geo_json_origin_receive,
	refresh        = geo_json_origin_refresh,
	destroy        = geo_json_origin_destroy,
	destroy_reply  = mln_engine.tile_tile_data_destroy,
}

@(private = "file")
geo_json_origin_kind :: proc(self: ^Geo_Json_Origin) -> mln_engine.Tile_Kind {
	return .Geometry
}

@(private = "file")
geo_json_origin_source_version :: proc(self: ^Geo_Json_Origin) -> u64 {
	return self.version
}

@(private = "file")
geo_json_origin_update :: proc(self: ^Geo_Json_Origin, update: ^mln_engine.Origin_Update) -> Maybe(mln_engine.Cover) {
	mln_engine.origin_update_set_sparse(update, false)
	style_source := mln_engine.origin_update_source(update)
	source := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, style_source)
	if source == nil {
		return nil
	}
	// A tile lays out in the mode it was created with, so a mode change
	// recreates the tiles.
	synchronous := source.options.synchronous_update
	if synchronous != self.synchronous {
		self.synchronous = synchronous
		mln_engine.origin_update_clear_tiles(update)
	}
	id := mln_style.source_id(style_source)
	described := geojson_data(style_source)
	map_ := mln_engine.origin_update_map(update)
	data := described
	if data != nil && !geo_json_origin_draws(self, id, &source.options, &map_.world, data) {
		data = nil
	}
	if self.data != data {
		old := self.data
		self.data = geo_json_data_retain(data)
		geo_json_data_release(old)
		self.version += 1
		if data != nil && self.cuts == nil {
			self.cuts = mln_engine.task_group_make(mln_engine.origin_update_pool(update))
		}
		// Tiles of data tiled for another projection would draw in the
		// wrong place, unlike those of data that went.
		tiled_elsewhere := data == nil && described != nil
		if map_.mode != .Continuous || tiled_elsewhere {
			// Clearing the tiles in order to avoid render tests being
			// flaky.
			mln_engine.origin_update_clear_tiles(update)
		} else if data != nil {
			mln_engine.origin_update_clear_cache(update)
			Refresh :: struct {
				origin:   ^Geo_Json_Origin,
				max_z:    u8,
				relayout: bool,
			}
			refresh := Refresh {
				origin   = self,
				max_z    = mln_style.geo_json_source_options_zoom_range(&source.options).max,
				relayout = mln_engine.origin_update_needs_relayout(update),
			}
			mln_engine.origin_update_update_tiles(
				update,
				proc(id: mln_engine.Data_Tile_ID, refresh: ^Refresh) -> bool {return id.canonical.z <= refresh.max_z},
				proc(tile: ^Tile_Load, cx: ^mln_engine.Load_Context, refresh: ^Refresh) {
					geo_json_origin_refresh_tile(refresh.origin, tile, cx, refresh.relayout)
				},
				&refresh,
			)
		}
	}
	if data == nil {
		return nil
	}
	mln_engine.origin_update_set_height_range(update, "", geo_json_data_height_range(data))
	return mln_engine.Cover {
		tile_size = mln_style.TILE_SIZE_I,
		zoom_range = mln_style.geo_json_source_options_zoom_range(&source.options),
		overscale = true,
		synchronous = synchronous,
	}
}

@(private = "file")
geo_json_origin_start :: proc(self: ^Geo_Json_Origin, cx: ^mln_engine.Load_Context) -> Tile_Load {
	tile: Tile_Load
	geo_json_origin_load(self, &tile, cx, false)
	return tile
}

// Takes ownership of `features`.
@(private = "file")
geo_json_origin_receive :: proc(
	self: ^Geo_Json_Origin,
	tile: ^Tile_Load,
	features: mln_engine.Tile_Tile_Data,
	cx: ^mln_engine.Load_Context,
) {
	tile.cutting = false
	mln_engine.load_context_deliver(cx, mln_engine.Tile_Payload(mln_engine.Tile_Payload_Geometry{features}))
}

@(private = "file")
geo_json_origin_refresh :: proc(self: ^Geo_Json_Origin, tile: ^Tile_Load, cx: ^mln_engine.Load_Context) -> bool {
	return geo_json_origin_refresh_tile(self, tile, cx, false)
}

// Asks GeoJSON `data` for tile `id`'s features, cut in `cuts` if it isn't nil
// and the data cuts its tiles on demand: returns them if they answer before
// this returns, else `replier` sends them (`ok` is false).
//
// Borrows `data` and `cuts`; takes ownership of `replier`. Free the features
// with `mln_engine.tile_tile_data_destroy`.
@(private, require_results)
request_tile :: proc(
	data: ^Geo_JSON_Data,
	id: mln_style.Canonical_Tile_ID,
	replier: mln_engine.Replier,
	cuts: ^mln_engine.Task_Group,
) -> (
	features: mln_engine.Tile_Tile_Data,
	ok: bool,
) {
	replier := replier
	if cuts == nil || !geo_json_data_cuts_on_demand(data) {
		features = geo_json_data_tile_data(data, id)
		mln_engine.replier_destroy(&replier)
		return features, true
	}
	allocator := support.process_allocator()
	slot := support.arc_create(Request_Tile_Slot{}, proc(self: ^Request_Tile_Slot) {
			answered_destroy(&self.answered)
		}, allocator)
	defer support.arc_release(slot)
	// What the task captures.
	Cut :: struct {
		data:    ^Geo_JSON_Data, // Strong.
		id:      mln_style.Canonical_Tile_ID,
		slot:    ^Request_Tile_Slot, // Strong.
		replier: mln_engine.Replier, // Owned.
	}
	cut := Cut {
		data    = geo_json_data_retain(data),
		id      = id,
		slot    = support.arc_clone(slot),
		replier = replier,
	}
	mln_engine.task_group_spawn(cuts, support.job_make(cut, proc(cut: ^Cut) {
				data := geo_json_data_tile_data(cut.data, cut.id)
				later: bool
				if sync.guard(&cut.slot.mutex) {
					_, later = cut.slot.answered.(Answered_Later)
					if !later {
						cut.slot.answered = Answered_Now{data}
					}
				}
				if later {
					mln_engine.replier_send(&cut.replier, data, mln_engine.tile_tile_data_destroy)
				}
			}, proc(cut: ^Cut) {
				geo_json_data_release(cut.data)
				support.arc_release(cut.slot)
				mln_engine.replier_destroy(&cut.replier)
			}, allocator))
	sync.guard(&slot.mutex)
	now, answered := slot.answered.(Answered_Now)
	slot.answered = Answered_Later{}
	return now.tile_data, answered
}

// What a request of a tile and the task that cuts it share. Lives only behind
// its refcount. Crosses threads.
@(private = "file")
Request_Tile_Slot :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	answered:  Answered, // Owned; guarded by mutex.
}

// When a tile cut off the tiles' thread answered: before its request returned,
// or after.
@(private = "file")
Answered :: union #no_nil {
	Answered_Pending,
	Answered_Now,
	Answered_Later,
}

@(private = "file")
Answered_Pending :: struct {}

@(private = "file")
Answered_Now :: struct {
	tile_data: mln_engine.Tile_Tile_Data, // Owned.
}

@(private = "file")
Answered_Later :: struct {}

@(private = "file")
answered_destroy :: proc(self: ^Answered) {
	if now, ok := &self.(Answered_Now); ok {
		mln_engine.tile_tile_data_destroy(&now.tile_data)
	}
	self^ = Answered_Pending{}
}

// The "supercluster" extension: a cluster feature's "children", "leaves"
// (`args` "limit", default 10, and "offset", default 0) or "expansion-zoom". A
// null value for anything else, for a source of another type and for data
// without clusters. `args` may be nil. Returns memory from `allocator`; free it
// with `mln_engine.feature_extension_value_destroy`. The error lives in temp
// memory.
@(private = "file")
query_feature_extension :: proc(
	source: ^mln_style.Source,
	feature: ^mln_engine.Tile_Feature,
	extension: string,
	extension_field: string,
	args: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> (
	value: mln_engine.Feature_Extension_Value,
	err: mln_style.Error,
) {
	if extension != "supercluster" {
		return {}, nil
	}
	cluster_id, ok := uint_property(&feature.properties, "cluster_id")
	if !ok {
		return {}, nil
	}
	data := geojson_data(source)
	clusters := geo_json_data_clusters(data) if data != nil else nil
	if clusters == nil {
		return {}, nil
	}
	id, fits := support.try_int_cast(u32, cluster_id)
	if !fits {
		return {}, cluster_not_found(Cluster_Error_No_Such_Cluster{})
	}
	return supercluster_extension(clusters, extension_field, id, args, allocator)
}

// The property `name`, if it is an unsigned integer.
@(private = "file", require_results)
uint_property :: proc(properties: ^mln_style.Property_Map, name: string) -> (value: u64, ok: bool) {
	found := mln_style.sorted_map_get(properties, name) or_return
	return found.(u64)
}

// The `extension_field` of cluster `cluster_id`: a null value for a field it
// doesn't have. `args` may be nil. Returns memory from `allocator`; free it
// with `mln_engine.feature_extension_value_destroy`. The error lives in temp
// memory.
@(private = "file")
supercluster_extension :: proc(
	clusters: ^Cluster_Queries,
	extension_field: string,
	cluster_id: u32,
	args: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> (
	value: mln_engine.Feature_Extension_Value,
	err: mln_style.Error,
) {
	switch extension_field {
	case "children":
		return cluster_queries_children(clusters, cluster_id, allocator)
	case "leaves":
		// Offset cannot be set without limit.
		saturate :: proc(value: u64) -> u32 {
			return u32(min(value, u64(max(u32))))
		}
		page := Page {
			limit = 10,
		}
		if args != nil {
			if limit, ok := uint_property(args, "limit"); ok {
				page.limit = saturate(limit)
				page.offset = saturate(uint_property(args, "offset") or_else 0)
			}
		}
		return cluster_queries_leaves(clusters, cluster_id, page, allocator)
	case "expansion-zoom":
		zoom, zoom_err := cluster_queries_expansion_zoom(clusters, cluster_id)
		return mln_engine.Feature_Extension_Value_Value{u64(zoom)}, zoom_err
	}
	return {}, nil
}

// The data of `source`, if it's a GeoJSON source with data, else nil. Borrowed:
// valid while the source's data lives; a keeper retains it with
// `geo_json_data_retain`.
@(require_results)
geojson_data :: proc(source: ^mln_style.Source) -> ^Geo_JSON_Data {
	data := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	if data == nil {
		return nil
	}
	description := mln_style.source_data_description(data, ^Geo_JSON_Data)
	return description^ if description != nil else nil
}

// The edit that replaces the data of the GeoJSON source `id`, which no
// longer loads it from a URL or the style. The data draws in the world
// square it was tiled in alone (`create_geojson_data_in`).
//
// Copies `id`; takes ownership of a strong reference to `data`, which may be
// nil. Returns memory from `allocator`; free it with `mln_style.edit_destroy`.
@(require_results)
set_data :: proc(id: string, data: ^Geo_JSON_Data, allocator := context.allocator) -> mln_style.Edit {
	return mln_style.edit_update_source(
		mln_style.Geo_Json_Source_Type,
		id,
		"a GeoJSON source",
		data,
		proc(geojson_: ^^Geo_JSON_Data, data: ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type)) -> bool {
			options := &data.options
			mln_style.geo_json_source_options_set_input(options, nil)
			support.arc_release(data.description)
			data.description = nil
			if geojson_^ != nil {
				data.description = support.arc_erased_create(
					support.erased_make(geojson_^, geo_json_source_destroy_description, options.allocator),
					options.allocator,
				)
				geojson_^ = nil // It moved.
			}
			data.load += 1
			return true
		},
		geo_json_source_destroy_description,
		allocator,
	)
}
