package mln_plugin_sdk

// How a feature transform behaves when its auxiliary source yields no
// matching features for a tile.
Empty_Aux :: enum {
	// Leave the target layer untouched without invoking
	// `Feature_Transform_Type.transform`.
	Pass_Through,
	// Invoke `Feature_Transform_Type.transform` even when the auxiliary tile has
	// zero matching features (for example, an intersection / keep-inside mask).
	Run,
}

// Optional auxiliary geometry input for a feature transform attachment.
// The zero value is `Transform_Aux_None`.
Transform_Aux :: union #no_nil {
	// No auxiliary source; transforms the target layer's features on their own.
	Transform_Aux_None,
	// Layer: reads features from the named style layer's `source`,
	// `source-layer`, `filter`, and `[minzoom, maxzoom]` range. Borrowed:
	// valid until the call it is passed to returns.
	string,
	// Reads features directly from `(source, source_layer)` without a filter.
	Transform_Aux_Source,
}
Transform_Aux_None :: struct {}
Transform_Aux_Source :: struct {
	source:       string, // Borrowed: valid until the call it is passed to returns.
	source_layer: string, // Borrowed: valid until the call it is passed to returns.
}

// Collector passed to `Feature_Transform_Type.plan` for attaching transforms to
// target layers in a style. Never stored: valid until the callback it is passed
// to returns.
Transform_Plan :: struct {
	using vtable: ^Transform_Plan_VTable,
}

// Attaches this transform to `target_layer`, optionally fed by `aux`, with
// opaque `config` bytes serialized to tile workers.
transform_plan_attach :: proc(
	plan: ^Transform_Plan,
	target_layer: string,
	aux: Transform_Aux,
	config: []u8,
	empty_aux: Empty_Aux,
) -> Error {
	return plan->attach(target_layer, aux, config, empty_aux)
}

// Metadata and bounding box for a loaded feature inside `Feature_Transform_Cx`.
// Its `id` owns memory: free with `transform_feature_info_destroy`.
Transform_Feature_Info :: struct {
	feature_index: int,
	feature_type:  Feature_Type,
	ring_count:    int,
	id:            Maybe(Feature_Id), // Owned.
	// Axis-aligned bounding box `[min_x, min_y, max_x, max_y]` in tile units,
	// or nil when the feature has no vertices.
	bounds:        Maybe([4]i16),
}

// Returns memory from `allocator`; free with `transform_feature_info_destroy`.
@(require_results)
transform_feature_info_clone :: proc(
	info: ^Transform_Feature_Info,
	allocator := context.allocator,
) -> Transform_Feature_Info {
	clone := info^
	if id, ok := &info.id.?; ok {
		clone.id = feature_id_clone(id, allocator)
	}
	return clone
}

// Frees `info`'s id, which was made in `allocator`.
transform_feature_info_destroy :: proc(info: ^Transform_Feature_Info, allocator := context.allocator) {
	if id, ok := &info.id.?; ok {
		feature_id_destroy(id, allocator)
	}
	info^ = {}
}

@(require_results)
transform_feature_info_equal :: proc(a, b: ^Transform_Feature_Info) -> bool {
	return a^ == b^
}

// Tile-worker read context passed to `Feature_Transform_Type.transform`. Never
// stored: valid until the callback it is passed to returns.
Feature_Transform_Cx :: struct {
	using vtable: ^Feature_Transform_Cx_VTable,
}

// Tile being laid out.
@(require_results)
feature_transform_cx_tile_id :: proc(cx: ^Feature_Transform_Cx) -> Tile_Id {
	return cx->tile_id()
}

// Layout zoom level: the tile's `overscaled_z`.
@(require_results)
feature_transform_cx_zoom :: proc(cx: ^Feature_Transform_Cx) -> f64 {
	return cx->zoom()
}

// Opaque configuration bytes supplied by `transform_plan_attach`. The result
// borrows `cx`.
@(require_results)
feature_transform_cx_config :: proc(cx: ^Feature_Transform_Cx) -> []u8 {
	return cx->config()
}

// Number of target features available to inspect.
@(require_results)
feature_transform_cx_feature_count :: proc(cx: ^Feature_Transform_Cx) -> int {
	return cx->feature_count()
}

// Loads target feature `index` (0..`feature_transform_cx_feature_count`) as the
// active target feature for `feature_transform_cx_feature_ring`. Returns memory
// from `allocator`; free with `transform_feature_info_destroy`.
feature_transform_cx_load_feature :: proc(
	cx: ^Feature_Transform_Cx,
	index: int,
	allocator := context.allocator,
) -> (
	info: Transform_Feature_Info,
	err: Error,
) {
	return cx->load_feature(index, allocator)
}

// Ring `ring_index` of the currently loaded target feature, in tile units; false
// when it has none, which an empty ring is not. The ring is borrowed until the
// next feature loads, or lives in temp memory.
@(require_results)
feature_transform_cx_feature_ring :: proc(cx: ^Feature_Transform_Cx, ring_index: int) -> (ring: [][2]i16, ok: bool) {
	return cx->feature_ring(ring_index)
}

// Number of auxiliary features available for this tile (0 when no
// auxiliary source was attached or none matched).
@(require_results)
feature_transform_cx_aux_feature_count :: proc(cx: ^Feature_Transform_Cx) -> int {
	return cx->aux_feature_count()
}

// Loads auxiliary feature `index` (0..`feature_transform_cx_aux_feature_count`)
// as the active auxiliary feature for `feature_transform_cx_aux_feature_ring`.
// Returns memory from `allocator`; free with `transform_feature_info_destroy`.
feature_transform_cx_load_aux_feature :: proc(
	cx: ^Feature_Transform_Cx,
	index: int,
	allocator := context.allocator,
) -> (
	info: Transform_Feature_Info,
	err: Error,
) {
	return cx->load_aux_feature(index, allocator)
}

// Ring `ring_index` of the currently loaded auxiliary feature, in tile units;
// false when it has none, which an empty ring is not. The ring is borrowed until
// the next feature loads, or lives in temp memory.
@(require_results)
feature_transform_cx_aux_feature_ring :: proc(
	cx: ^Feature_Transform_Cx,
	ring_index: int,
) -> (
	ring: [][2]i16,
	ok: bool,
) {
	return cx->aux_feature_ring(ring_index)
}

// Sparse edit collector passed to `Feature_Transform_Type.transform`.
//
// Any target feature index that is neither dropped nor replaced passes through
// unchanged with zero copying. Never stored: valid until the callback it is
// passed to returns.
Feature_Transform_Builder :: struct {
	using vtable: ^Feature_Transform_Builder_VTable,
}

// Removes target feature `index` (0..`feature_transform_cx_feature_count`).
feature_transform_builder_drop_feature :: proc(builder: ^Feature_Transform_Builder, index: int) -> Error {
	return builder->drop_feature(index)
}

// Replaces the geometry of target feature `index` with `rings` of
// `feature_type`, in tile units. Passing empty `rings` drops the feature.
feature_transform_builder_replace_geometry :: proc(
	builder: ^Feature_Transform_Builder,
	index: int,
	feature_type: Feature_Type,
	rings: [][][2]i16,
) -> Error {
	return builder->replace_geometry(index, feature_type, rings)
}

// Transforms features of other layers (built-in or plugin) during tile layout.
//
// Register via `plugin_registrar_add_feature_transform_plugin`.
//
// Implemented by a plugin over its own type `T`. Crosses threads.
Feature_Transform_Type :: struct($T: typeid) {
	// Unique transform identifier (for example `"org.maplibre.mlnrs.plugin.clip"`), used to
	// dispatch worker jobs across threads, Web Workers, and the C Plugin ABI.
	// Borrowed: valid as long as the table.
	name:      string,
	// Inspects `style` on the render thread and attaches transforms to target
	// layers on `plan`.
	plan:      proc(feature_transform: ^T, style: ^Style_View, plan: ^Transform_Plan),
	// Runs on a tile worker to transform a target layer's features for one tile.
	transform: proc(feature_transform: ^T, cx: ^Feature_Transform_Cx, out: ^Feature_Transform_Builder) -> Error,
	// nil when `T` owns nothing.
	destroy:   proc(feature_transform: ^T),
}
