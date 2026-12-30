package mln_builtins

import "base:runtime"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// Typed helpers for built-in GeoJSON and image sources on `mln_engine.Map`.

// Source settings that style JSON does not fix, applied by
// `map_set_style_source_options`. nil keeps a setting.
Source_Options :: struct {
	// Whether the source keeps its tiles out of the persistent cache.
	volatile:           Maybe(bool),
	// Whether a GeoJSON source builds its tiles while the map renders, in
	// place of the `synchronousUpdate` of its JSON.
	synchronous_tiling: Maybe(bool),
}

// The image content of an image source: a URL to load from, or decoded pixels.
//
// It holds no allocator: `image_source_content_clone` and
// `image_source_content_destroy` take the one of its URL.
Image_Source_Content :: union #no_nil {
	string, // Owned.
	mln_style.Premultiplied_Image, // Owned.
}

// Returns memory from `allocator`; free it with `image_source_content_destroy`.
@(require_results)
image_source_content_clone :: proc(
	self: ^Image_Source_Content,
	allocator := context.allocator,
) -> Image_Source_Content {
	switch &content in self {
	case string:
		return strings.clone(content, allocator)
	case mln_style.Premultiplied_Image:
		return mln_style.bitmap_image_clone(&content, allocator)
	}
	return {}
}

// `allocator` is the one that made a URL.
image_source_content_destroy :: proc(self: ^Image_Source_Content, allocator := context.allocator) {
	switch &content in self {
	case string:
		delete(content, allocator)
	case mln_style.Premultiplied_Image:
		mln_style.bitmap_image_destroy(&content)
	}
	self^ = {}
}

// The options of a GeoJSON source, which stay fixed for as long as the
// style holds it. The defaults, `geo_json_source_options_default`, are the
// style specification's.
Geo_Json_Source_Options :: struct {
	// The lowest zoom level that the source has tiles for.
	min_zoom:           u8,
	// The highest zoom level that the source has tiles for, at most 24.
	max_zoom:           u8,
	// How far geometry simplifies, in tile pixels: finite and not negative.
	tolerance:          f64,
	// How far each tile reaches past its edges, in tile pixels, at most 512.
	buffer:             u16,
	// Whether line features carry their length, for `line-progress`.
	line_metrics:       bool,
	// How line layers interpret Z coordinates in meters. The default, nil,
	// ignores Z. In a height mode a missing Z counts as zero.
	height_mode:        Maybe(mln_style.Height_Mode),
	// Whether points gather into clusters.
	cluster:            bool,
	// How far apart points cluster, in pixels, at most 4095.
	cluster_radius:     u16,
	// The highest zoom level that clusters points, at most 30.
	cluster_max_zoom:   u8,
	// How many points make a cluster.
	cluster_min_points: int,
	// The
	// [`clusterProperties`](https://maplibre.org/maplibre-style-spec/sources/#clusterproperties)
	// object as JSON text.
	cluster_properties: Maybe(string), // Owned.
	// Source attribution text, if any.
	attribution:        Maybe(string), // Owned.
	// The allocator of the strings.
	allocator:          runtime.Allocator,
}

// Returns memory from `allocator`; free it with
// `geo_json_source_options_destroy`.
@(require_results)
geo_json_source_options_clone :: proc(
	self: ^Geo_Json_Source_Options,
	allocator := context.allocator,
) -> Geo_Json_Source_Options {
	options := self^
	if cluster_properties, ok := self.cluster_properties.?; ok {
		options.cluster_properties = strings.clone(cluster_properties, allocator)
	}
	if attribution, ok := self.attribution.?; ok {
		options.attribution = strings.clone(attribution, allocator)
	}
	options.allocator = allocator
	return options
}

geo_json_source_options_destroy :: proc(self: ^Geo_Json_Source_Options) {
	if cluster_properties, ok := self.cluster_properties.?; ok {
		delete(cluster_properties, self.allocator)
	}
	if attribution, ok := self.attribution.?; ok {
		delete(attribution, self.allocator)
	}
	self^ = {}
}

// Whether both have the same options, whatever their allocators.
@(require_results)
geo_json_source_options_equal :: proc(a, b: ^Geo_Json_Source_Options) -> bool {
	return(
		a.min_zoom == b.min_zoom &&
		a.max_zoom == b.max_zoom &&
		a.tolerance == b.tolerance &&
		a.buffer == b.buffer &&
		a.line_metrics == b.line_metrics &&
		a.height_mode == b.height_mode &&
		a.cluster == b.cluster &&
		a.cluster_radius == b.cluster_radius &&
		a.cluster_max_zoom == b.cluster_max_zoom &&
		a.cluster_min_points == b.cluster_min_points &&
		a.cluster_properties == b.cluster_properties &&
		a.attribution == b.attribution \
	)
}

// The style specification's options. A string set on it comes from `allocator`;
// free it with `geo_json_source_options_destroy`.
@(require_results)
geo_json_source_options_default :: proc(allocator := context.allocator) -> Geo_Json_Source_Options {
	core := mln_style.geo_json_options_default(allocator)
	defer mln_style.geo_json_options_destroy(&core)
	return geo_json_source_options_from_core(&core, allocator)
}

// Converts `mln_style`'s `Geo_JSON_Options` into `Geo_Json_Source_Options`,
// serializing any `cluster_properties` back to JSON. Returns memory from
// `allocator`; free it with `geo_json_source_options_destroy`.
@(require_results)
geo_json_source_options_from_core :: proc(
	options: ^mln_style.Geo_JSON_Options,
	allocator := context.allocator,
) -> Geo_Json_Source_Options {
	attribution := options.attribution
	if text, ok := attribution.?; ok {
		attribution = strings.clone(text, allocator)
	}
	return {
		min_zoom = options.minzoom,
		max_zoom = options.maxzoom,
		tolerance = options.tolerance,
		buffer = options.buffer,
		line_metrics = options.line_metrics,
		height_mode = options.height_mode,
		cluster = options.cluster,
		cluster_radius = options.cluster_radius,
		cluster_max_zoom = options.cluster_max_zoom,
		cluster_min_points = options.cluster_min_points,
		cluster_properties = cluster_properties_json(options, allocator),
		attribution = attribution,
		allocator = allocator,
	}
}

// Fails with `mln_style.Error_Kind.Invalid_Argument` for an option out of
// range.
geo_json_source_options_check :: proc(self: ^Geo_Json_Source_Options) -> (err: mln_style.Error) {
	// Tiling stops at zoom 24, and a cluster ID holds its zoom level plus
	// one in five bits.
	if self.max_zoom > 24 {
		return mln_style.error_invalid_argument("max_zoom must be an integer within [0, 24]")
	}
	if self.cluster_max_zoom > 30 {
		return mln_style.error_invalid_argument("cluster_max_zoom must be an integer within [0, 30]")
	}
	if self.min_zoom > self.max_zoom {
		return mln_style.error_invalid_argument("min_zoom must be less than or equal to max_zoom")
	}
	if !support.is_finite(self.tolerance) || self.tolerance < 0.0 {
		return mln_style.error_invalid_argument("tolerance must be finite and non-negative")
	}
	if self.buffer > 512 {
		return mln_style.error_invalid_argument("buffer must be at most 512")
	}
	if self.cluster_radius > 4095 {
		return mln_style.error_invalid_argument("cluster_radius must be at most 4095")
	}
	return nil
}

// Converts these options to `mln_style`'s `Geo_JSON_Options`, validating bounds
// and parsing any `cluster_properties` expressions against `functions`, which
// it borrows. Returns memory from `allocator`; free it with
// `mln_style.geo_json_options_destroy`. The error lives in temp memory.
geo_json_source_options_to_core :: proc(
	self: ^Geo_Json_Source_Options,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	options: mln_style.Geo_JSON_Options,
	err: mln_style.Error,
) {
	geo_json_source_options_check(self) or_return
	parsed: Maybe(mln_style.Cluster_Properties)
	if json_, ok := self.cluster_properties.?; ok {
		parsed = parse_cluster_properties(json_, functions, allocator) or_return
	}
	options = mln_style.geo_json_options_default(allocator)
	options.minzoom = self.min_zoom
	options.maxzoom = self.max_zoom
	options.tolerance = self.tolerance
	options.buffer = self.buffer
	options.line_metrics = self.line_metrics
	options.height_mode = self.height_mode
	options.cluster = self.cluster
	options.cluster_radius = self.cluster_radius
	options.cluster_max_zoom = self.cluster_max_zoom
	options.cluster_min_points = self.cluster_min_points
	if cluster_properties, ok := parsed.?; ok {
		mln_style.sorted_map_destroy(&options.cluster_properties)
		options.cluster_properties = cluster_properties
	}
	if attribution, ok := self.attribution.?; ok {
		options.attribution = strings.clone(attribution, allocator)
	}
	return options, nil
}

// The `clusterProperties` of `options` as a JSON object, nil for none. Returns
// memory from `allocator`.
@(private = "file", require_results)
cluster_properties_json :: proc(
	options: ^mln_style.Geo_JSON_Options,
	allocator := context.allocator,
) -> Maybe(string) {
	if mln_style.sorted_map_is_empty(&options.cluster_properties) {
		return nil
	}
	members := serde_json.object_make(context.temp_allocator)
	it := mln_style.sorted_map_iter(&options.cluster_properties)
	for key, expressions in mln_style.sorted_map_iter_next(&it) {
		// The reduce expression, then the map expression.
		serialized := make([dynamic]mln_style.Feature_Value, 0, 2, context.temp_allocator)
		append(&serialized, mln_style.expr_serialize(&expressions.reduce_expression.expr, context.temp_allocator))
		append(&serialized, mln_style.expr_serialize(&expressions.map_expression.expr, context.temp_allocator))
		pair := mln_style.Feature_Value(serialized)
		serde_json.object_insert(
			&members,
			strings.clone(key, context.temp_allocator),
			mln_style.value_to_json(&pair, context.temp_allocator),
		)
	}
	return serde_json.to_string(members, allocator)
}

// Parses a `clusterProperties` object through the style's conversion of a
// GeoJSON source, as its one member. Fails with
// `mln_style.Error_Kind.Invalid_Argument`
// for text that isn't such an object. Returns memory from `allocator`; free it
// with `mln_style.sorted_map_destroy`.
@(private = "file")
parse_cluster_properties :: proc(
	json_: string,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	cluster_properties: mln_style.Cluster_Properties,
	err: mln_style.Error,
) {
	value, json_err := serde_json.from_str(json_, context.temp_allocator)
	if json_err != nil {
		return {}, mln_style.error_invalid_argumentf("cluster_properties is not valid JSON: %s", serde_json.error_text(json_err))
	}
	if _, ok := value.(serde_json.Object); !ok {
		return {}, mln_style.error_invalid_argument("cluster_properties must contain a JSON object")
	}
	members := serde_json.object_make(context.temp_allocator)
	serde_json.object_insert(&members, strings.clone("clusterProperties", context.temp_allocator), value)
	wrapper := serde_json.Value(members)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	convertible := mln_style.convertible_from_t(&wrapper)
	options, converted := mln_style.convert_geojson_options(&convertible, functions, &error, allocator)
	if !converted {
		return {}, mln_style.error_invalid_argumentf("GeoJSON source options: %s", error.message)
	}
	cluster_properties = options.cluster_properties
	options.cluster_properties = {}
	mln_style.geo_json_options_destroy(&options)
	return cluster_properties, nil
}

// Parses GeoJSON text (a feature collection, feature, or geometry).
//
// Fails with `mln_style.Error_Kind.Invalid_Argument`
// when `json_` is not valid JSON or not a valid GeoJSON object. Returns memory
// from `allocator`; free it with `geojson.geo_json_destroy`. The error lives in
// temp memory.
parse_geojson :: proc(
	json_: string,
	allocator := context.allocator,
) -> (
	geojson_: geojson.Geo_Json,
	err: mln_style.Error,
) {
	parsed, json_err := geojson.geo_json_from_json_str(json_, allocator)
	if json_err != nil {
		what := "invalid" if serde_json.error_is_data(json_err) else "not valid JSON"
		return {}, mln_style.error_invalid_argumentf("GeoJSON data is %s: %s", what, serde_json.error_text(json_err))
	}
	return parsed, nil
}

// Clustering reads a feature collection of points, so a clustered source
// refuses other data up front, naming what it found. An empty collection
// holds nothing to cluster. A source's filter (`filtered`) may drop non-point
// features, so the build checks those it keeps. The error lives in temp memory.
check_clusterable :: proc(geojson_: ^geojson.Geo_Json, filtered: bool) -> (err: mln_style.Error) {
	collection, is_collection := &geojson_.(geojson.Feature_Collection)
	if !is_collection {
		_, is_feature := geojson_.(geojson.Feature)
		found := "a single feature" if is_feature else "a bare geometry"
		return mln_style.error_invalid_argumentf(
			"clustered GeoJSON data requires a feature collection; the data is %s",
			found,
		)
	}
	if filtered {
		return nil
	}
	for &feature, index in collection.features {
		found := "no"
		if geometry, ok := &feature.geometry.?; ok {
			if _, is_point := geometry.value.(geojson.Geometry_Value_Point); is_point {
				continue
			}
			found = geojson.geometry_value_type_name(&geometry.value)
		}
		return mln_style.error_invalid_argumentf(
			"clustered GeoJSON data requires point geometry on every feature; feature %d has %s geometry",
			index,
			found,
		)
	}
	return nil
}

@(private = "file")
require_loaded :: proc(map_: ^mln_engine.Map) -> (err: mln_style.Error) {
	if map_.loader.document_loaded {
		return nil
	}
	return mln_style.error_invalid_state("style is not loaded")
}

@(private = "file")
require_new_source :: proc(map_: ^mln_engine.Map, id: string) -> (err: mln_style.Error) {
	require_loaded(map_) or_return
	if mln_engine.map_source(map_, id) != nil {
		return mln_style.error_already_existsf("source \"%s\" already exists", id)
	}
	return nil
}

// How lng/lat maps to the world square that `map_` draws in. Borrowed: valid
// until the map is next changed.
@(private = "file", require_results)
map_world :: proc(map_: ^mln_engine.Map) -> ^mln_style.World_Mapping {
	return mln_engine.view_world(&map_.transform.state.view)
}

// Sets `data` as that of the source `id`. Takes ownership of a strong reference
// to `data`, also on an error.
@(private = "file")
map_edit_data :: proc(map_: ^mln_engine.Map, id: string, data: ^Geo_JSON_Data) -> (err: mln_style.Error) {
	edit := mln_engine.map_edit_style(map_)
	return mln_style.style_apply(edit.style, set_data(id, data, edit.style.allocator))
}

// The immediate children of a cluster in `sources`, which may be nil. Returns
// memory from `allocator`; free it with `features_destroy`. The error lives in
// temp memory.
cluster_children :: proc(
	sources: ^mln_style.Source_List,
	source_id: string,
	cluster_id: u32,
	allocator := context.allocator,
) -> (
	children: Features,
	err: mln_style.Error,
) {
	data: ^Geo_JSON_Data
	data, children = find_cluster(sources, source_id, cluster_id, allocator) or_return
	geo_json_data_release(data)
	return children, nil
}

// A page of a cluster's leaf points in `sources`, which may be nil. Returns
// memory from `allocator`; free it with `features_destroy`. The error lives in
// temp memory.
cluster_leaves :: proc(
	sources: ^mln_style.Source_List,
	source_id: string,
	cluster_id: u32,
	page: Page,
	allocator := context.allocator,
) -> (
	leaves: Features,
	err: mln_style.Error,
) {
	data, children := find_cluster(sources, source_id, cluster_id, allocator) or_return
	defer geo_json_data_release(data)
	defer features_destroy(&children)
	return cluster_queries_leaves(geo_json_data_clusters(data), cluster_id, page, allocator)
}

// The first zoom where a cluster in `sources`, which may be nil, splits. The
// error lives in temp memory.
cluster_expansion_zoom :: proc(
	sources: ^mln_style.Source_List,
	source_id: string,
	cluster_id: u32,
) -> (
	zoom: u8,
	err: mln_style.Error,
) {
	data, children := find_cluster(sources, source_id, cluster_id) or_return
	defer geo_json_data_release(data)
	defer features_destroy(&children)
	return cluster_queries_expansion_zoom(geo_json_data_clusters(data), cluster_id)
}

// The data of the clustered GeoJSON source `source_id` in `sources` (from the
// most recent render attempt, or nil), which has the cluster `cluster_id`, and
// the cluster's direct children, of which there is at least one.
//
// `data` is a new reference: release it with `geo_json_data_release`. The
// children's memory comes from `allocator`; free them with `features_destroy`.
// The error lives in temp memory.
@(private = "file")
find_cluster :: proc(
	sources: ^mln_style.Source_List,
	source_id: string,
	cluster_id: u32,
	allocator := context.allocator,
) -> (
	data: ^Geo_JSON_Data,
	children: Features,
	err: mln_style.Error,
) {
	ZOOM_BITS :: u32(0x1F)

	source := mln_style.source_list_get(sources, source_id) if sources != nil else nil
	if source == nil {
		return nil, {}, mln_style.error_not_foundf("the session's last render has no source named %s", source_id)
	}
	geojson_ := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	if geojson_ == nil {
		return nil, {}, mln_style.error_invalid_argumentf("source %s is not a GeoJSON source", source_id)
	}
	if !geojson_.options.options.cluster {
		return nil, {}, mln_style.error_invalid_argumentf("GeoJSON source %s does not cluster", source_id)
	}
	description := mln_style.source_data_description(geojson_, ^Geo_JSON_Data)
	if description != nil && description^ != nil && cluster_id & ZOOM_BITS != 0 {
		if clusters := geo_json_data_clusters(description^); clusters != nil {
			children_err: mln_style.Error
			children, children_err = cluster_queries_children(clusters, cluster_id, allocator)
			if children_err == nil && len(children) != 0 {
				return geo_json_data_retain(description^), children, nil
			}
			features_destroy(&children)
		}
	}
	return nil, {}, mln_style.error_not_foundf("the source has no cluster with ID %d", cluster_id)
}

// Prepared build job for a GeoJSON source, suitable for running on a worker
// thread and installing back onto the map via `coalesced_geo_json_finish`.
//
// Lives only in a box, which its `allocator` made: `geo_json_build_job_build`
// uses the box up, or `geo_json_build_job_destroy` frees it. Crosses threads.
Geo_Json_Build_Job :: struct {
	source_id: string, // Owned.
	build_id:  u64,
	load:      u64,
	options:   ^mln_style.Geo_JSON_Options, // Strong.
	world:     mln_style.World_Mapping, // Owned.
	geojson:   Geo_Json_Build_Job_Geojson, // Owned.
	// The allocator of the box, the source ID and the GeoJSON.
	allocator: runtime.Allocator,
}

// The type of `Geo_Json_Build_Job.geojson`, whose name hides the import.
@(private = "file")
Geo_Json_Build_Job_Geojson :: geojson.Geo_Json

// Takes ownership of what `job` holds. Returns memory from its `allocator`;
// free it with `geo_json_build_job_destroy`, or build it.
@(private = "file", require_results)
geo_json_build_job_create :: proc(job: Geo_Json_Build_Job) -> ^Geo_Json_Build_Job {
	return new_clone(job, job.allocator)
}

// Frees a job that no thread built, with its box. Nil is allowed.
geo_json_build_job_destroy :: proc(self: ^Geo_Json_Build_Job) {
	if self == nil {
		return
	}
	allocator := self.allocator
	delete(self.source_id, allocator)
	support.arc_release(self.options)
	mln_style.world_mapping_destroy(&self.world)
	geojson.geo_json_destroy(&self.geojson, allocator)
	free(self, allocator)
}

// The data that a job built, or its error.
@(private = "file")
Geo_JSON_Data_Result :: struct {
	value: ^Geo_JSON_Data, // Strong.
	// Owned, from the allocator of the `Geo_Json_Built`, as it crosses threads;
	// nil when the data was built.
	err:   mln_style.Error,
}

// Completed background GeoJSON build ready for `coalesced_geo_json_finish`.
//
// Free one that isn't finished with `geo_json_built_destroy`. Crosses threads.
Geo_Json_Built :: struct {
	source_id: string, // Owned.
	build_id:  u64,
	load:      u64,
	data:      Geo_JSON_Data_Result, // Owned.
	// The allocator of the source ID and the error.
	allocator: runtime.Allocator,
}

geo_json_built_destroy :: proc(self: ^Geo_Json_Built) {
	delete(self.source_id, self.allocator)
	geo_json_data_release(self.data.value)
	mln_style.error_destroy(&self.data.err, self.allocator)
	self^ = {}
}

// Builds the tiled/clustered GeoJSON data on any thread. Takes ownership of
// the job and frees its box. Returns memory from the job's allocator; pass it
// to `coalesced_geo_json_finish`, or free it with `geo_json_built_destroy`.
@(require_results)
geo_json_build_job_build :: proc(self: ^Geo_Json_Build_Job) -> Geo_Json_Built {
	data, err := create_geojson_data_in(self.geojson, self.options, &self.world, self.allocator)
	built := Geo_Json_Built {
		source_id = self.source_id,
		build_id = self.build_id,
		load = self.load,
		data = {value = data, err = mln_style.error_clone(err, self.allocator)},
		allocator = self.allocator,
	}
	// The GeoJSON and the source ID moved; the rest goes with the box.
	self.geojson = {}
	self.source_id = ""
	geo_json_build_job_destroy(self)
	return built
}

// `destroy_c` is nil when `C` owns nothing.
@(private = "file")
callback_destroy :: proc(callback: ^$C, destroy_c: proc(callback: ^C)) {
	if destroy_c != nil {
		destroy_c(callback)
	}
}

@(private = "file")
callbacks_destroy :: proc(callbacks: ^[dynamic]$C, destroy_c: proc(callback: ^C)) {
	for &callback in callbacks {
		callback_destroy(&callback, destroy_c)
	}
	delete(callbacks^)
	callbacks^ = nil
}

// Outcome of submitting a GeoJSON update to `Coalesced_Geo_Json`.
//
// Whoever handles it takes the job, the callbacks and the lists over; free one
// that isn't handled with `geo_json_submission_destroy`.
Geo_Json_Submission :: union($C: typeid) #no_nil {
	Geo_Json_Submission_Installed(C),
	Geo_Json_Submission_Start(C),
	Geo_Json_Submission_Queued(C),
}

// Source has synchronous tiling enabled: data was built and installed
// immediately, superseding any earlier in-flight or waiting builds for
// this source (`cancelled`).
Geo_Json_Submission_Installed :: struct($C: typeid) {
	callback:  C, // Owned.
	cancelled: [dynamic]C, // Owned.
}

// A background build should be spawned on a thread pool, superseding any
// stale callbacks (`cancelled`) if the source was replaced under the same
// ID before `coalesced_geo_json_reconcile` ran.
Geo_Json_Submission_Start :: struct($C: typeid) {
	job:       ^Geo_Json_Build_Job, // Owned.
	cancelled: [dynamic]C, // Owned.
}

// A build is already in flight; this data is now queued as the latest
// waiter. Contains any previously waiting callback that was superseded.
Geo_Json_Submission_Queued :: struct($C: typeid) {
	superseded: Maybe(C), // Owned.
}

// `destroy_c` destroys a callback; nil when `C` owns nothing. A job or list
// moved out of `self` is left zero.
geo_json_submission_destroy :: proc(self: ^Geo_Json_Submission($C), destroy_c: proc(callback: ^C)) {
	switch &submission in self {
	case Geo_Json_Submission_Installed(C):
		callback_destroy(&submission.callback, destroy_c)
		callbacks_destroy(&submission.cancelled, destroy_c)
	case Geo_Json_Submission_Start(C):
		geo_json_build_job_destroy(submission.job)
		callbacks_destroy(&submission.cancelled, destroy_c)
	case Geo_Json_Submission_Queued(C):
		if superseded, ok := submission.superseded.?; ok {
			callback_destroy(&superseded, destroy_c)
		}
	}
	self^ = Geo_Json_Submission_Queued(C){}
}

// The callback of a finished build, and how the build went.
Geo_Json_Finished_Finished :: struct($C: typeid) {
	callback: C, // Owned.
	// nil when the data was installed; the error lives in temp memory.
	err:      mln_style.Error,
}

// Outcome of completing a background build in `coalesced_geo_json_finish`.
//
// Whoever handles it takes the callbacks and the job over; free one that isn't
// handled with `geo_json_finished_destroy`.
Geo_Json_Finished :: struct($C: typeid) {
	// Callback of the finished build and whether installing it succeeded.
	finished:          Maybe(Geo_Json_Finished_Finished(C)), // Owned.
	// Next coalesced build to spawn, if a waiting update was queued while this
	// build ran, or nil.
	next:              ^Geo_Json_Build_Job, // Owned.
	// Waiting callback cancelled because the source left the style before it
	// could start.
	cancelled_waiting: Maybe(C), // Owned.
}

// `destroy_c` destroys a callback; nil when `C` owns nothing.
geo_json_finished_destroy :: proc(self: ^Geo_Json_Finished($C), destroy_c: proc(callback: ^C)) {
	if finished, ok := self.finished.?; ok {
		callback_destroy(&finished.callback, destroy_c)
	}
	geo_json_build_job_destroy(self.next)
	if cancelled_waiting, ok := self.cancelled_waiting.?; ok {
		callback_destroy(&cancelled_waiting, destroy_c)
	}
	self^ = {}
}

// The ID of a build that runs, and its callback.
@(private = "file")
Geo_Json_Entry_Building :: struct($C: typeid) {
	build_id: u64,
	callback: C, // Owned.
}

// The data that waits for the build that runs, and its callback.
@(private = "file")
Geo_Json_Entry_Waiting :: struct($C: typeid) {
	geojson:  geojson.Geo_Json, // Owned.
	callback: C, // Owned.
}

@(private = "file")
Geo_Json_Entry :: struct($C: typeid) {
	instance: mln_style.Source_Instance,
	building: Maybe(Geo_Json_Entry_Building(C)), // Owned.
	waiting:  Maybe(Geo_Json_Entry_Waiting(C)), // Owned.
}

// `destroy_c` destroys a callback; nil when `C` owns nothing. `allocator` is
// the one that made the waiting data.
@(private = "file")
geo_json_entry_destroy :: proc(
	self: ^Geo_Json_Entry($C),
	destroy_c: proc(callback: ^C),
	allocator: runtime.Allocator,
) {
	if building, ok := self.building.?; ok {
		callback_destroy(&building.callback, destroy_c)
	}
	if waiting, ok := self.waiting.?; ok {
		geojson.geo_json_destroy(&waiting.geojson, allocator)
		callback_destroy(&waiting.callback, destroy_c)
	}
	self^ = {}
}

// Latest-wins background GeoJSON tiling coordinator for one `mln_engine.Map`.
//
// While a source is building GeoJSON data on a background thread, only the
// newest queued update waits behind it; older waiting updates are superseded.
// Synchronous sources (`synchronousUpdate: true`) build and install inline,
// superseding any earlier in-flight or waiting updates for the same source.
//
// It owns the callbacks it tracks. Make one with `coalesced_geo_json_default`,
// never the zero value; free it with `coalesced_geo_json_destroy`.
Coalesced_Geo_Json :: struct($C: typeid) {
	entries:       map[string]Geo_Json_Entry(C), // Owned, with its keys.
	next_build_id: u64,
	// Drops a callback that it drops; nil when `C` owns nothing.
	destroy_c:     proc(callback: ^C),
	// What its memory, that of its jobs and that of the data it installs is
	// from: any thread can free to it.
	allocator:     runtime.Allocator,
}

coalesced_geo_json_destroy :: proc(self: ^Coalesced_Geo_Json($C)) {
	for source_id, &entry in self.entries {
		geo_json_entry_destroy(&entry, self.destroy_c, self.allocator)
		delete(source_id, self.allocator)
	}
	delete(self.entries)
	self^ = {}
}

// Appends the building and the waiting callback, in that order, to `out`, which
// owns them from then on, and frees the waiting data, made in `allocator`.
@(private = "file")
geo_json_entry_drain_callbacks :: proc(self: ^Geo_Json_Entry($C), out: ^[dynamic]C, allocator: runtime.Allocator) {
	if building, ok := self.building.?; ok {
		self.building = nil
		append(out, building.callback)
	}
	if waiting, ok := self.waiting.?; ok {
		self.waiting = nil
		geojson.geo_json_destroy(&waiting.geojson, allocator)
		append(out, waiting.callback)
	}
}

// Tracks nothing yet. `destroy_c` destroys a callback; nil when `C` owns
// nothing. Returns memory from `allocator`, which any thread can free to; free
// it with `coalesced_geo_json_destroy`.
@(require_results)
coalesced_geo_json_default :: proc(
	$C: typeid,
	destroy_c: proc(callback: ^C),
	allocator := context.allocator,
) -> Coalesced_Geo_Json(C) {
	return {entries = make(map[string]Geo_Json_Entry(C), allocator), destroy_c = destroy_c, allocator = allocator}
}

@(private = "file", require_results)
coalesced_geo_json_next_build_id :: proc(self: ^Coalesced_Geo_Json($C)) -> u64 {
	id := self.next_build_id
	self.next_build_id += 1
	return id
}

// Takes the entry of `source_id` out, if there is one, and frees its key. What
// the entry owns is the caller's.
@(private = "file")
coalesced_geo_json_remove :: proc(
	self: ^Coalesced_Geo_Json($C),
	source_id: string,
) -> (
	entry: Geo_Json_Entry(C),
	ok: bool,
) #optional_ok {
	if source_id not_in self.entries {
		return {}, false
	}
	key: string
	key, entry = delete_key(&self.entries, source_id)
	delete(key, self.allocator)
	return entry, true
}

// Submits raw GeoJSON `json_` for `source_id`.
//
// Parses and validates the GeoJSON on the calling thread; returns `err`, in
// temp memory, on failure and the callback as `refused`, so that the caller can
// deliver the error (`Not_Found`
// when no such source exists, `Invalid_State` when no style is loaded, or
// `Invalid_Argument` when the source is not GeoJSON or `json_` is invalid).
//
// Takes ownership of `callback`; `refused`, which only means something with an
// `err`, gives it back. The submission is the caller's
// (`geo_json_submission_destroy`); with an `err` it owns nothing.
@(require_results)
coalesced_geo_json_submit :: proc(
	self: ^Coalesced_Geo_Json($C),
	map_: ^mln_engine.Map,
	source_id: string,
	json_: string,
	callback: C,
) -> (
	submission: Geo_Json_Submission(C),
	refused: C,
	err: mln_style.Error,
) {
	submission = Geo_Json_Submission_Queued(C){}
	if err = require_loaded(map_); err != nil {
		return submission, callback, err
	}
	source := mln_engine.map_source(map_, source_id)
	if source == nil {
		err = mln_style.error_not_foundf("source \"%s\" does not exist", source_id)
		return submission, callback, err
	}
	data := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	if data == nil {
		err = mln_style.error_invalid_argumentf("source \"%s\" is not a GeoJSON source", source_id)
		return submission, callback, err
	}
	geojson_: geojson.Geo_Json
	geojson_, err = parse_geojson(json_, self.allocator)
	if err != nil {
		return submission, callback, err
	}
	if data.options.options.cluster {
		if err = check_clusterable(&geojson_, data.options.options.filter != nil); err != nil {
			geojson.geo_json_destroy(&geojson_, self.allocator)
			return submission, callback, err
		}
	}
	instance := source.instance
	// Borrowed until the edit below: a job takes its own.
	options := data.options.options
	world := map_world(map_)
	load := data.load
	if data.options.synchronous_update {
		built: ^Geo_JSON_Data
		built, err = create_geojson_data_in(geojson_, options, world, self.allocator)
		if err != nil {
			return submission, callback, err
		}
		if err = map_edit_data(map_, source_id, built); err != nil {
			return submission, callback, err
		}
		cancelled := make([dynamic]C, self.allocator)
		if existing, ok := coalesced_geo_json_remove(self, source_id); ok {
			geo_json_entry_drain_callbacks(&existing, &cancelled, self.allocator)
		}
		return Geo_Json_Submission_Installed(C){callback = callback, cancelled = cancelled}, {}, nil
	}
	stale_cancelled := make([dynamic]C, self.allocator)
	if existing, ok := &self.entries[source_id]; ok && existing.instance != instance {
		stale, _ := coalesced_geo_json_remove(self, source_id)
		geo_json_entry_drain_callbacks(&stale, &stale_cancelled, self.allocator)
	}
	existing, ok := &self.entries[source_id]
	if !ok || existing.building == nil {
		build_id := coalesced_geo_json_next_build_id(self)
		if !ok {
			self.entries[strings.clone(source_id, self.allocator)] = {}
			existing = &self.entries[source_id]
		}
		existing.instance = instance
		existing.building = Geo_Json_Entry_Building(C){build_id, callback}
		job := geo_json_build_job_create(
			{
				source_id = strings.clone(source_id, self.allocator),
				build_id = build_id,
				load = load,
				options = support.arc_clone(options),
				world = mln_style.world_mapping_clone(world),
				geojson = geojson_,
				allocator = self.allocator,
			},
		)
		return Geo_Json_Submission_Start(C){job = job, cancelled = stale_cancelled}, {}, nil
	}
	// The entry is the one that builds, so nothing stale was drained.
	delete(stale_cancelled)
	superseded: Maybe(C)
	if replaced, waits := existing.waiting.?; waits {
		geojson.geo_json_destroy(&replaced.geojson, self.allocator)
		superseded = replaced.callback
	}
	existing.waiting = Geo_Json_Entry_Waiting(C){geojson_, callback}
	return Geo_Json_Submission_Queued(C){superseded = superseded}, {}, nil
}

// Cancels any waiting update for `source_id` (for example after setting a URL).
// The callback it returns is the caller's.
coalesced_geo_json_cancel_waiting :: proc(
	self: ^Coalesced_Geo_Json($C),
	source_id: string,
) -> (
	callback: C,
	ok: bool,
) {
	entry := (&self.entries[source_id]) or_return
	waiting := entry.waiting.? or_return
	entry.waiting = nil
	geojson.geo_json_destroy(&waiting.geojson, self.allocator)
	return waiting.callback, true
}

// Cancels all in-flight/waiting updates for sources that left the style. The
// list, from `self`'s allocator, and its callbacks are the caller's.
@(require_results)
coalesced_geo_json_reconcile :: proc(self: ^Coalesced_Geo_Json($C), map_: ^mln_engine.Map) -> []C {
	cancelled := make([dynamic]C, self.allocator)
	// A map doesn't change while a loop walks it.
	left := make([dynamic]string, context.temp_allocator)
	for id, &entry in self.entries {
		if found := mln_engine.map_source(map_, id); found != nil && found.instance == entry.instance {
			continue
		}
		geo_json_entry_drain_callbacks(&entry, &cancelled, self.allocator)
		append(&left, id)
	}
	for id in left {
		coalesced_geo_json_remove(self, id)
	}
	return cancelled[:]
}

// Cancels and returns every tracked callback (for example on map release). The
// list, from `self`'s allocator, and its callbacks are the caller's.
@(require_results)
coalesced_geo_json_drain_all :: proc(self: ^Coalesced_Geo_Json($C)) -> []C {
	cancelled := make([dynamic]C, self.allocator)
	for source_id, &entry in self.entries {
		geo_json_entry_drain_callbacks(&entry, &cancelled, self.allocator)
		delete(source_id, self.allocator)
	}
	clear(&self.entries)
	return cancelled[:]
}

// The data of the source `id` of `map_` while it is still the source
// `instance`, and a GeoJSON source; else nil. Borrowed: valid until the map's
// style changes.
@(private = "file", require_results)
map_geojson_instance :: proc(
	map_: ^mln_engine.Map,
	id: string,
	instance: mln_style.Source_Instance,
) -> ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type) {
	source := mln_engine.map_source(map_, id)
	if source == nil || source.instance != instance {
		return nil
	}
	return mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
}

// Installs the result of a completed background build, returning its
// callback outcome plus any next coalesced build to spawn.
//
// Takes ownership of `built` on every path. The outcome is the caller's
// (`geo_json_finished_destroy`).
@(require_results)
coalesced_geo_json_finish :: proc(
	self: ^Coalesced_Geo_Json($C),
	map_: ^mln_engine.Map,
	built: Geo_Json_Built,
) -> Geo_Json_Finished(C) {
	built := built
	defer geo_json_built_destroy(&built)
	entry, ok := &self.entries[built.source_id]
	if !ok {
		return {}
	}
	building, builds := entry.building.?
	if !builds || building.build_id != built.build_id {
		return {}
	}
	entry.building = nil
	instance := entry.instance
	current := map_geojson_instance(map_, built.source_id, instance)
	installed: mln_style.Error
	if built.data.err != nil {
		installed = mln_style.error_clone(built.data.err, context.temp_allocator)
	} else if current == nil || current.load != built.load {
		installed = mln_style.error_cancelled("the source's data was replaced before this data was ready")
	} else {
		data := built.data.value
		built.data.value = nil // It moved.
		installed = map_edit_data(map_, built.source_id, data)
	}
	finished := Geo_Json_Finished(C) {
		finished = Geo_Json_Finished_Finished(C){building.callback, installed},
	}
	current = map_geojson_instance(map_, built.source_id, instance)
	waiting, waits := entry.waiting.?
	entry.waiting = nil
	if waits && current != nil {
		next_id := coalesced_geo_json_next_build_id(self)
		entry.building = Geo_Json_Entry_Building(C){next_id, waiting.callback}
		finished.next = geo_json_build_job_create(
			{
				source_id = strings.clone(built.source_id, self.allocator),
				build_id = next_id,
				load = current.load,
				options = support.arc_clone(current.options.options),
				world = mln_style.world_mapping_clone(map_world(map_)),
				geojson = waiting.geojson,
				allocator = self.allocator,
			},
		)
		return finished
	}
	if waits {
		geojson.geo_json_destroy(&waiting.geojson, self.allocator)
		finished.cancelled_waiting = waiting.callback
	}
	coalesced_geo_json_remove(self, built.source_id)
	return finished
}

// The clusters and points directly under `cluster_id` in the clustered
// GeoJSON source `source_id` from the attached target's most recent render
// attempt. Returns memory from `allocator`; free it with `features_destroy`.
map_cluster_children :: proc(
	self: ^mln_engine.Map,
	source_id: string,
	cluster_id: u32,
	allocator := context.allocator,
) -> (
	children: Features,
	err: mln_style.Error,
) {
	sources := mln_engine.map_rendered_sources(self) or_return
	return cluster_children(sources, source_id, cluster_id, allocator)
}

// A page of the points in `cluster_id` from the attached target's most recent
// render attempt. Returns memory from `allocator`; free it with
// `features_destroy`.
map_cluster_leaves :: proc(
	self: ^mln_engine.Map,
	source_id: string,
	cluster_id: u32,
	page: Page,
	allocator := context.allocator,
) -> (
	leaves: Features,
	err: mln_style.Error,
) {
	sources := mln_engine.map_rendered_sources(self) or_return
	return cluster_leaves(sources, source_id, cluster_id, page, allocator)
}

// The zoom level where `cluster_id` from the attached target's most
// recent render attempt splits into two or more clusters or points.
map_cluster_expansion_zoom :: proc(
	self: ^mln_engine.Map,
	source_id: string,
	cluster_id: u32,
) -> (
	zoom: u8,
	err: mln_style.Error,
) {
	sources := mln_engine.map_rendered_sources(self) or_return
	return cluster_expansion_zoom(sources, source_id, cluster_id)
}

// Adds a GeoJSON source `id` holding `data`, tiled or clustered in the
// map's current projection according to `options`.
//
// Fails with `mln_style.Error_Kind.Invalid_State` when no style is loaded,
// `.Already_Exists` when `id` already exists, and `.Invalid_Argument`
// when `options` or `data` are invalid.
//
// Takes ownership of `data`, whose memory came from `allocator`, on every path.
// The source's memory comes from `allocator` too: any thread can free to it.
map_add_geojson_source :: proc(
	self: ^mln_engine.Map,
	id: string,
	data: geojson.Geo_Json,
	options: ^Geo_Json_Source_Options,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	data := data
	defer geojson.geo_json_destroy(&data, allocator)
	require_new_source(self, id) or_return
	functions := self.style.style.registry.parser.functions
	core := geo_json_source_options_to_core(options, functions, allocator) or_return
	core_options := support.arc_create(core, mln_style.geo_json_options_destroy, allocator)
	defer support.arc_release(core_options)
	if core_options.cluster {
		check_clusterable(&data, core_options.filter != nil) or_return
	}
	moved := data
	data = {}
	tiled := create_geojson_data_in(moved, core_options, map_world(self), allocator) or_return
	description := support.arc_erased_create(
		support.erased_make(
			tiled,
			proc(description: ^^Geo_JSON_Data) {geo_json_data_release(description^)},
			allocator,
		),
		allocator,
	)
	source_data := mln_style.Source_Data(mln_style.Geo_Json_Source_Type) {
		options     = mln_style.geo_json_source_options_make(support.arc_clone(core_options), allocator),
		description = description,
	}
	return mln_engine.map_add_source(self, mln_style.source_make(id, source_data, allocator))
}

// Replaces the data of an existing GeoJSON source `id` with `data`,
// tiled or clustered in the map's current projection with the source's
// options.
//
// Fails with `mln_style.Error_Kind.Invalid_State` when no style is loaded,
// `.Not_Found` when `id` does not exist, and `.Invalid_Argument`
// when `id` is not a GeoJSON source or `data` cannot be tiled or clustered.
//
// Takes ownership of `data`, whose memory came from `allocator`, on every path.
// The new data's memory comes from `allocator` too: any thread can free to it.
map_set_geojson_source_data :: proc(
	self: ^mln_engine.Map,
	id: string,
	data: geojson.Geo_Json,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	data := data
	defer geojson.geo_json_destroy(&data, allocator)
	require_loaded(self) or_return
	source := mln_engine.map_source(self, id)
	if source == nil {
		return mln_style.error_not_foundf("source \"%s\" does not exist", id)
	}
	source_data := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	if source_data == nil {
		return mln_style.error_invalid_argumentf("source \"%s\" is not a GeoJSON source", id)
	}
	// Borrowed until the edit below.
	core_options := source_data.options.options
	if core_options.cluster {
		check_clusterable(&data, core_options.filter != nil) or_return
	}
	moved := data
	data = {}
	tiled := create_geojson_data_in(moved, core_options, map_world(self), allocator) or_return
	return map_edit_data(self, id, tiled)
}

// Adds an image source `id` showing `image` at `coordinates`, its four
// corners clockwise from the top left.
//
// Fails with `mln_style.Error_Kind.Invalid_State` when no style is loaded and
// `.Already_Exists` when `id` already exists.
//
// Takes ownership of `image` on every path. The source's memory comes from
// `allocator`, which any thread can free to.
map_add_image_source :: proc(
	self: ^mln_engine.Map,
	id: string,
	image: mln_style.Premultiplied_Image,
	coordinates: [4]mln_style.Lat_Lng,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	require_new_source(self, id) or_return
	options := mln_style.Image_Source_Options {
		coordinates = coordinates,
		allocator   = allocator,
	}
	shared := mln_style.shared_premultiplied_image_create(image, allocator)
	image = {}
	description := support.arc_erased_create(
		support.erased_make(shared, proc(description: ^^mln_style.Shared_Premultiplied_Image) {
				support.arc_release(description^)
			}, allocator),
		allocator,
	)
	source_data := mln_style.Source_Data(mln_style.Image_Source_Type) {
		options     = options,
		description = description,
	}
	return mln_engine.map_add_source(self, mln_style.source_make(id, source_data, allocator))
}

// Replaces the image of an existing image source `id`.
//
// Fails with `mln_style.Error_Kind.Invalid_State` when no style is loaded,
// `.Not_Found` when `id` does not exist, and `.Invalid_Argument`
// when `id` is not an image source.
//
// Takes ownership of `image` on every path, and shares it in memory from the
// style's allocator.
map_set_image_source :: proc(
	self: ^mln_engine.Map,
	id: string,
	image: mln_style.Premultiplied_Image,
) -> (
	err: mln_style.Error,
) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	require_loaded(self) or_return
	edit := mln_engine.map_edit_style(self)
	moved := image
	image = {}
	return mln_style.style_apply(edit.style, set_image(id, moved, edit.style.allocator))
}

// Changes runtime source settings (`volatile`, GeoJSON `synchronous_tiling`).
map_set_style_source_options :: proc(
	self: ^mln_engine.Map,
	id: string,
	options: Source_Options,
) -> (
	err: mln_style.Error,
) {
	require_loaded(self) or_return
	source := mln_engine.map_source(self, id)
	if source == nil {
		return mln_style.error_not_foundf("source \"%s\" does not exist", id)
	}
	common := source.common
	if options.synchronous_tiling != nil &&
	   mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source) == nil {
		return mln_style.error_invalid_argumentf("source \"%s\" is not a GeoJSON source", id)
	}
	style := mln_engine.map_edit_style(self).style
	if volatile, ok := options.volatile.?; ok {
		common.volatile = volatile
		edit := mln_style.Edit_Set_Source_Common {
			id     = strings.clone(id, style.allocator),
			common = common,
		}
		mln_style.style_apply(style, edit) or_return
	}
	if enabled, ok := options.synchronous_tiling.?; ok {
		edit := mln_style.geo_json_source_type_set_synchronous(id, enabled, style.allocator)
		return mln_style.style_apply(style, edit)
	}
	return nil
}

// Makes an existing GeoJSON source `id` load its data from `url`, which it
// copies.
map_set_geojson_source_url :: proc(self: ^mln_engine.Map, id: string, url: string) -> (err: mln_style.Error) {
	require_loaded(self) or_return
	style := mln_engine.map_edit_style(self).style
	return mln_style.style_apply(style, mln_style.geo_json_source_type_set_url(id, url, style.allocator))
}

// Updates an existing image source's corner coordinates and/or image content.
//
// Takes ownership of `content`, whose URL came from `allocator`, on every path.
// An image it sets is shared in memory from the style's allocator.
map_update_image_source :: proc(
	self: ^mln_engine.Map,
	id: string,
	coordinates: Maybe([4]mln_style.Lat_Lng),
	content: Maybe(Image_Source_Content),
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	content := content
	defer if owned, ok := &content.?; ok {
		image_source_content_destroy(owned, allocator)
	}
	require_loaded(self) or_return
	source := mln_engine.map_source(self, id)
	if source == nil {
		return mln_style.error_not_foundf("source \"%s\" does not exist", id)
	}
	if mln_style.source_data_recover(mln_style.Image_Source_Type, source) == nil {
		return mln_style.error_invalid_argumentf("source \"%s\" is not an image source", id)
	}
	style := mln_engine.map_edit_style(self).style
	if corners, ok := coordinates.?; ok {
		mln_style.style_apply(
			style,
			mln_style.image_source_type_set_coordinates(id, corners, style.allocator),
		) or_return
	}
	given, ok := &content.?
	if !ok {
		return nil
	}
	edit: mln_style.Edit
	switch &c in given {
	case string:
		edit = mln_style.image_source_type_set_url(id, c, style.allocator)
	case mln_style.Premultiplied_Image:
		edit = set_image(id, c, style.allocator)
		c = {} // It moved.
	}
	return mln_style.style_apply(style, edit)
}
