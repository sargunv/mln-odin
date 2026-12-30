package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Tile-layout feature transforms (`Feature_Transformer`): hooks that modify
// or drop features of other layers (built-in or plugin) while their tiles are
// built on tile workers.
//
// Planning runs on the render thread per style version, while execution runs
// on tile workers during layout and produces a sparse overlay so untouched
// features pay no copying or wire cost.

// How a `Feature_Transformer` behaves when its auxiliary source yields zero
// matching features for a tile.
// derive(Wire)
Empty_Aux_Behavior :: enum {
	// Leave the target layer untouched without invoking `transform`.
	Pass_Through,
	// Invoke `transform` even when the auxiliary tile has zero matching
	// features (for example, an intersection / keep-inside mask).
	Run,
}

// Optional auxiliary geometry source referenced during planning. The zero value
// is none.
Aux_Ref :: union #no_nil {
	Aux_Ref_None,
	// Another style layer whose `source`, `source-layer`, `filter`, and zoom
	// range supply auxiliary features. Borrowed: valid until the call it is
	// passed to returns.
	string,
	// A style source and source-layer directly, with no filter.
	Aux_Ref_Source,
}

Aux_Ref_None :: struct {}

Aux_Ref_Source :: struct {
	source:       string, // Borrowed: valid until the call it is passed to returns.
	source_layer: string, // Borrowed: valid until the call it is passed to returns.
}

// Metadata and bounding box for a feature loaded inside `Transform_Context`.
//
// Free it with `transform_feature_meta_destroy`.
Transform_Feature_Meta :: struct {
	feature_index: int,
	feature_type:  mln_style.Feature_Type,
	ring_count:    int,
	id:            mln_style.Identifier, // Owned.
	bounds:        Maybe([4]i16),
}

// The id came from `allocator`.
transform_feature_meta_destroy :: proc(self: ^Transform_Feature_Meta, allocator := context.allocator) {
	mln_style.identifier_destroy(&self.id, allocator)
	self^ = {}
}

@(require_results)
transform_feature_meta_equal :: proc(a, b: ^Transform_Feature_Meta) -> bool {
	return(
		a.feature_index == b.feature_index &&
		a.feature_type == b.feature_type &&
		a.ring_count == b.ring_count &&
		mln_style.identifier_equal(&a.id, &b.id) &&
		a.bounds == b.bounds \
	)
}

// A single sparse edit applied to a target feature by a transform.
//
// Free it with `feature_edit_destroy`.
Feature_Edit :: union #no_nil {
	Feature_Edit_Dropped,
	Feature_Edit_Geometry,
}

Feature_Edit_Dropped :: struct {}

Feature_Edit_Geometry :: struct {
	feature_type: mln_style.Feature_Type,
	rings:        mln_style.Tile_Feature_Geometry_Collection, // Owned.
}

// Returns memory from `allocator`; free it with `feature_edit_destroy`.
@(require_results)
feature_edit_clone :: proc(self: ^Feature_Edit, allocator := context.allocator) -> Feature_Edit {
	if geometry, ok := &self.(Feature_Edit_Geometry); ok {
		return Feature_Edit_Geometry {
			feature_type = geometry.feature_type,
			rings = mln_style.tile_feature_geometry_collection_clone(&geometry.rings, allocator),
		}
	}
	return Feature_Edit_Dropped{}
}

feature_edit_destroy :: proc(self: ^Feature_Edit) {
	if geometry, ok := &self.(Feature_Edit_Geometry); ok {
		mln_style.tile_feature_geometry_collection_destroy(&geometry.rings)
	}
	self^ = Feature_Edit_Dropped{}
}

@(require_results)
feature_edit_equal :: proc(a, b: ^Feature_Edit) -> bool {
	switch &x in a {
	case Feature_Edit_Dropped:
		_, ok := b.(Feature_Edit_Dropped)
		return ok
	case Feature_Edit_Geometry:
		y, ok := &b.(Feature_Edit_Geometry)
		return(
			ok &&
			x.feature_type == y.feature_type &&
			mln_style.tile_feature_geometry_collection_equal(&x.rings, &y.rings) \
		)
	}
	return false
}

@(private = "file", require_results)
feature_type_from_u8 :: proc(tag: u8) -> (type: mln_style.Feature_Type, ok: bool) {
	if tag >= len(mln_style.Feature_Type) {
		return {}, false
	}
	return mln_style.Feature_Type(tag), true
}

// impl(Wire)
feature_edit_write :: proc(self: ^Feature_Edit, w: ^mln_wire.Writer) {
	switch &edit in self {
	case Feature_Edit_Dropped:
		mln_wire.writer_push(w, 0)
	case Feature_Edit_Geometry:
		mln_wire.writer_push(w, 1)
		mln_wire.writer_push(w, u8(edit.feature_type))
		mln_style.tile_feature_geometry_collection_write(&edit.rings, w)
	}
}

// What the edit owns comes from `context.allocator`; free it with
// `feature_edit_destroy`.
// impl(Wire)
feature_edit_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Feature_Edit {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return Feature_Edit_Dropped{}, true
	case 1:
		feature_type := feature_type_from_u8(mln_wire.reader_byte(r) or_return) or_return
		rings := mln_style.tile_feature_geometry_collection_read(
			mln_style.Tile_Feature_Geometry_Collection,
			r,
		) or_return
		return Feature_Edit_Geometry{feature_type = feature_type, rings = rings}, true
	case:
		mln_wire.reader_fail_tag(r)
		return
	}
}

// The edit of the feature at an original index.
@(private)
Transformed_Features_Edit :: struct {
	feature_index: u32,
	edit:          Feature_Edit, // Owned.
}

// A copy of `edit` whose rings come from `allocator`.
@(private = "file", require_results)
transformed_features_edit_clone :: proc(
	edit: ^Transformed_Features_Edit,
	allocator: runtime.Allocator,
) -> Transformed_Features_Edit {
	return {edit.feature_index, feature_edit_clone(&edit.edit, allocator)}
}

// Whether any of `edits` drops its feature.
@(private = "file", require_results)
any_dropped :: proc(edits: []Transformed_Features_Edit) -> bool {
	for &edit in edits {
		if _, dropped := edit.edit.(Feature_Edit_Dropped); dropped {
			return true
		}
	}
	return false
}

// Sparse set of edits produced by running a layer group's transform chain on
// one tile's source layer. Kept sorted by original feature index.
//
// A shared one is a strong `^Transformed_Features`
// (`support.arc_create(features, transformed_features_destroy, allocator)`);
// one held by value has a zero header. Free it with
// `transformed_features_destroy`. Crosses threads.
Transformed_Features :: struct {
	using arc: support.Arc, // zero when held by value
	edits:     [dynamic]Transformed_Features_Edit, // Owned.
	has_drops: bool,
}

// A copy with a zero header. Returns memory from `allocator`; free it with
// `transformed_features_destroy`.
@(require_results)
transformed_features_clone :: proc(
	self: ^Transformed_Features,
	allocator := context.allocator,
) -> Transformed_Features {
	edits := make([dynamic]Transformed_Features_Edit, 0, len(self.edits), allocator)
	for &edit in self.edits {
		append(&edits, transformed_features_edit_clone(&edit, allocator))
	}
	return {edits = edits, has_drops = self.has_drops}
}

// Leaves the zero value but for `arc`.
transformed_features_destroy :: proc(self: ^Transformed_Features) {
	for &edit in self.edits {
		feature_edit_destroy(&edit.edit)
	}
	delete(self.edits)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
transformed_features_equal :: proc(a, b: ^Transformed_Features) -> bool {
	if len(a.edits) != len(b.edits) {
		return false
	}
	for &edit, i in a.edits {
		if edit.feature_index != b.edits[i].feature_index || !feature_edit_equal(&edit.edit, &b.edits[i].edit) {
			return false
		}
	}
	return a.has_drops == b.has_drops
}

// The edits sorted by index, the last of each index kept. Takes ownership of
// `edits`. Returns memory from the allocator of `edits`; free it with
// `transformed_features_destroy`.
@(private, require_results)
transformed_features_from_edits :: proc(edits: [dynamic]Transformed_Features_Edit) -> Transformed_Features {
	edits := edits
	mln_style.sort_by_key(edits[:], proc(item: ^Transformed_Features_Edit) -> u32 {return item.feature_index})
	// Keep the last edit for any index if written more than once.
	kept := 0
	for edit in edits {
		if kept > 0 && edits[kept - 1].feature_index == edit.feature_index {
			feature_edit_destroy(&edits[kept - 1].edit)
			edits[kept - 1].edit = edit.edit
		} else {
			edits[kept] = edit
			kept += 1
		}
	}
	resize(&edits, kept)
	return {edits = edits, has_drops = any_dropped(edits[:])}
}

@(private, require_results)
transformed_features_is_empty :: proc(self: ^Transformed_Features) -> bool {
	return len(self.edits) == 0
}

// The edit of the feature at `index`, nil for none. Borrowed: valid while
// `self` lives.
@(private, require_results)
transformed_features_get :: proc(self: ^Transformed_Features, index: int) -> ^Feature_Edit {
	wanted, ok := support.try_int_cast(u32, index)
	if !ok {
		return nil
	}
	at, found := slice.binary_search_by(
		self.edits[:],
		wanted,
		proc(edit: Transformed_Features_Edit, wanted: u32) -> slice.Ordering {return slice.cmp(
				edit.feature_index,
				wanted,
			)},
	)
	return &self.edits[at].edit if found else nil
}

@(private, require_results)
transformed_features_is_dropped :: proc(self: ^Transformed_Features, index: int) -> bool {
	edit := transformed_features_get(self, index)
	if edit == nil {
		return false
	}
	_, dropped := edit.(Feature_Edit_Dropped)
	return dropped
}

// Merges `next` on top of `self`, returning the combined sparse edit set. Takes
// ownership of `next`. Returns memory from `allocator` (`next` itself where
// `self` has no edits); free it with `transformed_features_destroy`.
@(private = "file", require_results)
transformed_features_merge :: proc(
	self: ^Transformed_Features,
	next: Transformed_Features,
	allocator := context.allocator,
) -> Transformed_Features {
	next := next
	if len(self.edits) == 0 {
		return next
	}
	if len(next.edits) == 0 {
		transformed_features_destroy(&next)
		return transformed_features_clone(self, allocator)
	}
	combined := make([dynamic]Transformed_Features_Edit, 0, len(self.edits) + len(next.edits), allocator)
	// The edits of `next` move, as the result has every one of them.
	i, j := 0, 0
	for i < len(self.edits) && j < len(next.edits) {
		switch slice.cmp(self.edits[i].feature_index, next.edits[j].feature_index) {
		case .Less:
			append(&combined, transformed_features_edit_clone(&self.edits[i], allocator))
			i += 1
		case .Greater:
			append(&combined, next.edits[j])
			j += 1
		case .Equal:
			append(&combined, next.edits[j])
			i += 1
			j += 1
		}
	}
	for &edit in self.edits[i:] {
		append(&combined, transformed_features_edit_clone(&edit, allocator))
	}
	append(&combined, ..next.edits[j:])
	delete(next.edits)
	return {edits = combined, has_drops = any_dropped(combined[:])}
}

// impl(Wire)
transformed_features_write :: proc(self: ^Transformed_Features, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(self.edits)))
	for &edit in self.edits {
		mln_wire.u32_write(&edit.feature_index, w)
		feature_edit_write(&edit.edit, w)
	}
}

// A value with a zero `arc`, from `context.allocator`; free it with
// `transformed_features_destroy`.
// impl(Wire)
transformed_features_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Transformed_Features {
	len_ := mln_wire.reader_length(r) or_return
	edits := make([dynamic]Transformed_Features_Edit, 0, len_)
	read: {
		for _ in 0 ..< len_ {
			index := mln_wire.u32_read(u32, r) or_break read
			edit := feature_edit_read(Feature_Edit, r) or_break read
			append(&edits, Transformed_Features_Edit{index, edit})
		}
		return transformed_features_from_edits(edits), true
	}
	for &edit in edits {
		feature_edit_destroy(&edit.edit)
	}
	delete(edits)
	return
}

// Sparse edit collector passed to `feature_transformer_transform`.
//
// Free it with `transform_edits_destroy` unless `transform_edits_finish` took
// it.
Transform_Edits :: struct {
	feature_count: int,
	height_mode:   Maybe(mln_style.Height_Mode),
	edits:         [dynamic]Transformed_Features_Edit, // Owned.
}

// Collects the edits of the features of `layer`. Returns memory from
// `allocator`; free it with `transform_edits_destroy`.
@(private, require_results)
transform_edits_make :: proc(layer: ^Tile_Layer, allocator := context.allocator) -> Transform_Edits {
	return {
		feature_count = tile_layer_len(layer),
		height_mode = tile_layer_height_mode(layer),
		edits = make([dynamic]Transformed_Features_Edit, allocator),
	}
}

transform_edits_destroy :: proc(self: ^Transform_Edits) {
	for &edit in self.edits {
		feature_edit_destroy(&edit.edit)
	}
	delete(self.edits)
	self^ = {}
}

// Removes target feature `index` (in `0..<feature_count`). The error lives in
// temp memory.
transform_edits_drop_feature :: proc(self: ^Transform_Edits, index: int) -> mln_style.Error {
	if index < 0 || index >= self.feature_count {
		return mln_style.error_invalid_argumentf("feature index %d out of range (count %d)", index, self.feature_count)
	}
	if idx, ok := support.try_int_cast(u32, index); ok {
		append(&self.edits, Transformed_Features_Edit{idx, Feature_Edit_Dropped{}})
	}
	return nil
}

// Replaces the geometry of target feature `index`. Empty `rings` drops it.
// A replacement in a layer with heights uses the same height mode.
// Positions supplied without heights have zero height in that mode.
// Takes ownership of `rings` on every path. The error lives in temp memory.
transform_edits_replace_geometry :: proc(
	self: ^Transform_Edits,
	index: int,
	feature_type: mln_style.Feature_Type,
	rings: mln_style.Tile_Feature_Geometry_Collection,
) -> mln_style.Error {
	rings := rings
	if index < 0 || index >= self.feature_count {
		mln_style.tile_feature_geometry_collection_destroy(&rings)
		return mln_style.error_invalid_argumentf("feature index %d out of range (count %d)", index, self.feature_count)
	}
	idx, ok := support.try_int_cast(u32, index)
	switch {
	case !ok:
		mln_style.tile_feature_geometry_collection_destroy(&rings)
	case len(rings.rings) == 0 || feature_type == .Unknown:
		mln_style.tile_feature_geometry_collection_destroy(&rings)
		append(&self.edits, Transformed_Features_Edit{idx, Feature_Edit_Dropped{}})
	case:
		mode, raised := self.height_mode.?
		if rings.heights != nil {
			if !raised || rings.heights.mode != mode {
				mln_style.tile_feature_geometry_collection_destroy(&rings)
				return mln_style.error_invalid_argument("a feature transform cannot change the layer's height mode")
			}
		} else if raised {
			count := 0
			for ring in rings.rings {
				count += len(ring)
			}
			heights := mln_style.Heights {
				mode   = mode,
				meters = make([dynamic]f32, count, self.edits.allocator),
			}
			if err := mln_style.tile_feature_geometry_collection_set_heights(&rings, heights); err != nil {
				mln_style.tile_feature_geometry_collection_destroy(&rings)
				return err
			}
		}
		append(
			&self.edits,
			Transformed_Features_Edit{idx, Feature_Edit_Geometry{feature_type = feature_type, rings = rings}},
		)
	}
	return nil
}

// The edits collected. Takes ownership of `self`: the caller zeroes its own.
// Returns memory from the collector's allocator; free it with
// `transformed_features_destroy`.
@(private = "file", require_results)
transform_edits_finish :: proc(self: Transform_Edits) -> Transformed_Features {
	return transformed_features_from_edits(self.edits)
}

// Computes `[min_x, min_y, max_x, max_y]` of `geometry`, or nil if empty.
@(private, require_results)
geometry_bounds :: proc(geometry: ^mln_style.Tile_Feature_Geometry_Collection) -> Maybe([4]i16) {
	bounds: Maybe([4]i16)
	for ring in geometry.rings {
		for p in ring {
			if b, ok := &bounds.?; ok {
				b^ = {min(b[0], p.x), min(b[1], p.y), max(b[2], p.x), max(b[3], p.y)}
			} else {
				bounds = [4]i16{p.x, p.y, p.x, p.y}
			}
		}
	}
	return bounds
}

// Active decoded feature cache for `Transform_Context`.
@(private = "file")
Loaded_Feature :: struct {
	geometry: mln_style.Tile_Feature_Geometry_Collection, // Owned.
}

@(private = "file")
loaded_feature_destroy :: proc(self: ^Loaded_Feature) {
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
}

// Frees the feature loaded before. Takes ownership of `geometry`.
@(private = "file")
loaded_feature_set :: proc(slot: ^Maybe(Loaded_Feature), geometry: mln_style.Tile_Feature_Geometry_Collection) {
	if loaded, ok := &slot.?; ok {
		loaded_feature_destroy(loaded)
	}
	slot^ = Loaded_Feature {
		geometry = geometry,
	}
}

// Loads feature `index` of `layer` into `slot`, its geometry from
// `geometry_allocator`. The metadata's id comes from `allocator`; the error
// lives in temp memory.
@(private = "file")
loaded_feature_load :: proc(
	slot: ^Maybe(Loaded_Feature),
	layer: ^Tile_Layer,
	index: int,
	geometry_allocator: runtime.Allocator,
	allocator: runtime.Allocator,
) -> (
	meta: Transform_Feature_Meta,
	err: mln_style.Error,
) {
	feature, feature_err := tile_layer_feature(layer, index, geometry_allocator)
	if feature_err != nil {
		return {}, error_from_tile_error(feature_err)
	}
	defer tile_data_feature_destroy(&feature)
	geometry, geometry_err := tile_data_feature_owned_geometry(&feature, geometry_allocator)
	if geometry_err != nil {
		return {}, error_from_tile_error(geometry_err)
	}
	meta = {
		feature_index = index,
		feature_type  = mln_style.geometry_tile_feature_feature_type(&feature.geometry_tile_feature),
		ring_count    = len(geometry.rings),
		id            = mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, allocator),
		bounds        = geometry_bounds(&geometry),
	}
	loaded_feature_set(slot, geometry)
	return meta, nil
}

// Ring `ring_index` of the feature in `slot`; `ok` false without one.
@(private = "file", require_results)
loaded_feature_ring :: proc(
	slot: ^Maybe(Loaded_Feature),
	ring_index: int,
) -> (
	ring: []mln_style.Geometry_Coordinate,
	ok: bool,
) {
	loaded := (&slot.?) or_return
	if ring_index < 0 || ring_index >= len(loaded.geometry.rings) {
		return nil, false
	}
	return loaded.geometry.rings[ring_index][:], true
}

// Tile-worker read context passed to `feature_transformer_transform`.
//
// Stack-built by `run_transform_chain`, which frees it with
// `transform_context_destroy`; never stored.
Transform_Context :: struct {
	tile_id:       Overscaled_Tile_ID,
	config:        []u8, // Borrowed: valid until the transform returns.
	target_layer:  ^Tile_Layer, // Borrowed: valid until the transform returns.
	prior_edits:   ^Transformed_Features, // Borrowed: valid until the transform returns. May be nil.
	aux_layer:     ^Tile_Layer, // Borrowed: valid until the transform returns. May be nil.
	aux_indices:   []int, // Borrowed: valid until the transform returns.
	loaded_target: Maybe(Loaded_Feature), // Owned.
	loaded_aux:    Maybe(Loaded_Feature), // Owned.
	allocator:     runtime.Allocator, // The loaded geometries'.
}

transform_context_destroy :: proc(self: ^Transform_Context) {
	if loaded, ok := &self.loaded_target.?; ok {
		loaded_feature_destroy(loaded)
	}
	if loaded, ok := &self.loaded_aux.?; ok {
		loaded_feature_destroy(loaded)
	}
	self^ = {}
}

@(require_results)
transform_context_zoom :: proc(self: ^Transform_Context) -> f64 {
	return f64(self.tile_id.overscaled_z)
}

@(require_results)
transform_context_feature_count :: proc(self: ^Transform_Context) -> int {
	return tile_layer_len(self.target_layer)
}

// Loads target feature `index`, as the transforms before this one left it, for
// `transform_context_feature_ring`. The metadata's id comes from `allocator`;
// free it with `transform_feature_meta_destroy`. The error lives in temp
// memory.
transform_context_load_feature :: proc(
	self: ^Transform_Context,
	index: int,
	allocator := context.allocator,
) -> (
	meta: Transform_Feature_Meta,
	err: mln_style.Error,
) {
	if index < 0 || index >= tile_layer_len(self.target_layer) {
		return {}, mln_style.error_invalid_argumentf("target feature index %d out of range (count %d)", index, tile_layer_len(self.target_layer))
	}
	edit := transformed_features_get(self.prior_edits, index) if self.prior_edits != nil else nil
	if edit == nil {
		return loaded_feature_load(&self.loaded_target, self.target_layer, index, self.allocator, allocator)
	}
	switch &prior in edit {
	case Feature_Edit_Dropped:
		loaded_feature_set(&self.loaded_target, {})
		meta = {
			feature_index = index,
			feature_type  = .Unknown,
			id            = mln_style.Identifier_Null{},
		}
	case Feature_Edit_Geometry:
		feature, feature_err := tile_layer_feature(self.target_layer, index, self.allocator)
		if feature_err != nil {
			return {}, error_from_tile_error(feature_err)
		}
		defer tile_data_feature_destroy(&feature)
		meta = {
			feature_index = index,
			feature_type  = prior.feature_type,
			ring_count    = len(prior.rings.rings),
			id            = mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, allocator),
			bounds        = geometry_bounds(&prior.rings),
		}
		loaded_feature_set(
			&self.loaded_target,
			mln_style.tile_feature_geometry_collection_clone(&prior.rings, self.allocator),
		)
	}
	return meta, nil
}

// Ring `ring_index` of the loaded target feature; `ok` false when it has none,
// which an empty ring is not. Borrowed: valid until the next
// `transform_context_load_feature`.
@(require_results)
transform_context_feature_ring :: proc(
	self: ^Transform_Context,
	ring_index: int,
) -> (
	ring: []mln_style.Geometry_Coordinate,
	ok: bool,
) {
	return loaded_feature_ring(&self.loaded_target, ring_index)
}

@(require_results)
transform_context_aux_feature_count :: proc(self: ^Transform_Context) -> int {
	return len(self.aux_indices)
}

// Loads auxiliary feature `index`, for `transform_context_aux_feature_ring`. The
// metadata's id comes from `allocator`; free it with
// `transform_feature_meta_destroy`. The error lives in temp memory.
transform_context_load_aux_feature :: proc(
	self: ^Transform_Context,
	index: int,
	allocator := context.allocator,
) -> (
	meta: Transform_Feature_Meta,
	err: mln_style.Error,
) {
	if index < 0 || index >= len(self.aux_indices) {
		return {}, mln_style.error_invalid_argumentf("auxiliary feature index %d out of range (count %d)", index, len(self.aux_indices))
	}
	orig_index := self.aux_indices[index]
	if self.aux_layer == nil {
		return {}, mln_style.error_invalid_state("auxiliary layer missing")
	}
	return loaded_feature_load(&self.loaded_aux, self.aux_layer, orig_index, self.allocator, allocator)
}

// Ring `ring_index` of the loaded auxiliary feature; `ok` false when it has
// none, which an empty ring is not. Borrowed: valid until the next
// `transform_context_load_aux_feature`.
@(require_results)
transform_context_aux_feature_ring :: proc(
	self: ^Transform_Context,
	ring_index: int,
) -> (
	ring: []mln_style.Geometry_Coordinate,
	ok: bool,
) {
	return loaded_feature_ring(&self.loaded_aux, ring_index)
}

// Engine-side feature transform hook registered on
// `registry_builder_add_feature_transform`.
//
// An interface, embedded in its implementation; share it with
// `feature_transformer_retain` and `feature_transformer_release`. Crosses
// threads.
Feature_Transformer :: struct {
	owner:  ^support.Arc, // the implementation's header; nil for one that lives as long as the process
	vtable: ^Feature_Transformer_VTable,
}

Feature_Transformer_VTable :: struct {
	// Unique transform name (e.g. `"org.maplibre.mlnrs.plugin.clip"`).
	// Borrowed: valid while the transformer lives.
	name:      proc(self: ^Feature_Transformer) -> string,
	// Render thread, per style version: attach transforms to target layers.
	plan:      proc(self: ^Feature_Transformer, style: ^mln_style.Style, plan: ^Transform_Planner),
	// Tile worker: transform a target layer's features for one tile. The error
	// lives in temp memory.
	transform: proc(self: ^Feature_Transformer, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error,
}

// Adds a strong reference. Nil is allowed.
feature_transformer_retain :: proc(self: ^Feature_Transformer) -> ^Feature_Transformer {
	return support.arc_clone(self)
}

// Nil is allowed.
feature_transformer_release :: proc(self: ^Feature_Transformer) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Unique transform name (e.g. `"org.maplibre.mlnrs.plugin.clip"`). Borrowed:
// valid while `self` lives.
@(require_results)
feature_transformer_name :: proc(self: ^Feature_Transformer) -> string {
	return self.vtable.name(self)
}

// Render thread, per style version: attach transforms to target layers.
feature_transformer_plan :: proc(self: ^Feature_Transformer, style: ^mln_style.Style, plan: ^Transform_Planner) {
	self.vtable.plan(self, style, plan)
}

// Tile worker: transform a target layer's features for one tile. The error
// lives in temp memory.
feature_transformer_transform :: proc(
	self: ^Feature_Transformer,
	cx: ^Transform_Context,
	out: ^Transform_Edits,
) -> mln_style.Error {
	return self.vtable.transform(self, cx, out)
}

// Collector passed to `feature_transformer_plan`.
//
// Free it with `transform_planner_destroy`.
Transform_Planner :: struct {
	attachments: [dynamic]Raw_Attachment, // Owned.
	allocator:   runtime.Allocator, // The attachments' contents'.
}

// No attachments. Returns memory from `allocator`; free it with
// `transform_planner_destroy`.
@(private = "file", require_results)
transform_planner_default :: proc(allocator := context.allocator) -> Transform_Planner {
	return {attachments = make([dynamic]Raw_Attachment, allocator), allocator = allocator}
}

transform_planner_destroy :: proc(self: ^Transform_Planner) {
	support.destroy_list(&self.attachments, raw_attachment_destroy, self.allocator)
	self^ = {}
}

// Holds no allocator: its planner's is that of what it owns.
@(private = "file")
Raw_Attachment :: struct {
	target_layer: string, // Owned.
	aux:          Owned_Aux, // Owned.
	config:       ^support.Shared_Slice(u8), // Strong.
	empty_aux:    Empty_Aux_Behavior,
}

// The strings came from `allocator`.
@(private = "file")
raw_attachment_destroy :: proc(self: ^Raw_Attachment, allocator: runtime.Allocator) {
	delete(self.target_layer, allocator)
	owned_aux_destroy(&self.aux, allocator)
	support.arc_release(self.config)
	self^ = {}
}

@(private = "file")
Owned_Aux :: union #no_nil {
	Owned_Aux_None,
	string, // A layer's ID. Owned.
	Owned_Aux_Source,
}

@(private = "file")
Owned_Aux_None :: struct {}

@(private = "file")
Owned_Aux_Source :: struct {
	source:       string, // Owned.
	source_layer: string, // Owned.
}

// The strings came from `allocator`.
@(private = "file")
owned_aux_destroy :: proc(self: ^Owned_Aux, allocator: runtime.Allocator) {
	switch aux in self {
	case Owned_Aux_None:
	case string:
		delete(aux, allocator)
	case Owned_Aux_Source:
		delete(aux.source, allocator)
		delete(aux.source_layer, allocator)
	}
	self^ = Owned_Aux_None{}
}

// Attaches the currently planning transformer to `target_layer`. Copies what it
// is given.
transform_planner_attach :: proc(
	self: ^Transform_Planner,
	target_layer: string,
	aux: Aux_Ref,
	config: []u8,
	empty_aux: Empty_Aux_Behavior,
) {
	owned_aux: Owned_Aux
	switch ref in aux {
	case Aux_Ref_None:
		owned_aux = Owned_Aux_None{}
	case string:
		owned_aux = strings.clone(ref, self.allocator)
	case Aux_Ref_Source:
		owned_aux = Owned_Aux_Source {
			source       = strings.clone(ref.source, self.allocator),
			source_layer = strings.clone(ref.source_layer, self.allocator),
		}
	}
	append(
		&self.attachments,
		Raw_Attachment {
			target_layer = strings.clone(target_layer, self.allocator),
			aux = owned_aux,
			config = support.shared_slice_create(config, nil, self.allocator),
			empty_aux = empty_aux,
		},
	)
}

// Resolved auxiliary input for a planned transform, by style source ID.
//
// Free it with `planned_aux_destroy`. Holds no allocator: its planning's is
// that of its strings.
@(private = "file")
Planned_Aux :: struct {
	source_id:    string, // Owned.
	source_layer: string, // Owned.
	filter:       ^mln_style.Shared_Filter, // Strong. May be nil.
	// Style-layer `[minzoom, maxzoom)` range for an auxiliary layer
	// (`Aux_Ref`'s `string`); nil for direct `Aux_Ref_Source` references.
	zoom_range:   Maybe([2]f64),
}

// Copies the strings and shares the filter. Returns memory from `allocator`;
// free it with `planned_aux_destroy`.
@(private = "file", require_results)
planned_aux_clone :: proc(self: ^Planned_Aux, allocator: runtime.Allocator) -> Planned_Aux {
	return {
		source_id = strings.clone(self.source_id, allocator),
		source_layer = strings.clone(self.source_layer, allocator),
		filter = support.arc_clone(self.filter),
		zoom_range = self.zoom_range,
	}
}

// The strings came from `allocator`.
@(private = "file")
planned_aux_destroy :: proc(self: ^Planned_Aux, allocator: runtime.Allocator) {
	delete(self.source_id, allocator)
	delete(self.source_layer, allocator)
	support.arc_release(self.filter)
	self^ = {}
}

// One validated transform attachment produced by `transform_planning_of`.
//
// Free it with `planned_transform_destroy`.
@(private = "file")
Planned_Transform :: struct {
	transformer: ^Feature_Transformer, // Strong.
	config:      ^support.Shared_Slice(u8), // Strong.
	empty_aux:   Empty_Aux_Behavior,
	aux:         Maybe(Planned_Aux), // Owned.
}

// A copy that shares the transformer and the config. Returns memory from
// `allocator`; free it with `planned_transform_destroy`.
@(private = "file", require_results)
planned_transform_clone :: proc(self: ^Planned_Transform, allocator: runtime.Allocator) -> Planned_Transform {
	copy_ := Planned_Transform {
		transformer = feature_transformer_retain(self.transformer),
		config      = support.arc_clone(self.config),
		empty_aux   = self.empty_aux,
	}
	if aux, ok := &self.aux.?; ok {
		copy_.aux = planned_aux_clone(aux, allocator)
	}
	return copy_
}

// The auxiliary input's strings came from `allocator`.
@(private = "file")
planned_transform_destroy :: proc(self: ^Planned_Transform, allocator: runtime.Allocator) {
	feature_transformer_release(self.transformer)
	support.arc_release(self.config)
	if aux, ok := &self.aux.?; ok {
		planned_aux_destroy(aux, allocator)
	}
	self^ = {}
}

// All validated transform attachments for one version of a style.
//
// Make it with `transform_planning_default` and free it with
// `transform_planning_destroy`.
@(private)
Transform_Planning :: struct {
	// By target layer ID, its ordered transform chain.
	by_layer:              map[string][dynamic]Planned_Transform, // Owned, keys and values.
	// By target source ID, the distinct auxiliary source IDs it depends on
	// (excluding itself).
	aux_sources_by_target: map[string][dynamic]string, // Owned, keys and values.
	// Distinct auxiliary source IDs referenced by any active attachment.
	all_aux_sources:       mln_style.Sorted_Set(string), // Owned.
	// Incompatible `(target_source, aux_source)` pairs already warned about
	// for this style version.
	warned_incompatible:   mln_style.Sorted_Set(Transform_Planning_Warned_Incompatible), // Owned.
	allocator:             runtime.Allocator,
}

@(private = "file")
Transform_Planning_Warned_Incompatible :: struct {
	target_source: string, // Owned.
	aux_source:    string, // Owned.
}

// By the target source, then the auxiliary source.
@(private = "file", require_results)
transform_planning_warned_incompatible_cmp :: proc(a, b: Transform_Planning_Warned_Incompatible) -> slice.Ordering {
	if ordering := slice.cmp(a.target_source, b.target_source); ordering != .Equal {
		return ordering
	}
	return slice.cmp(a.aux_source, b.aux_source)
}

// Frees the strings from `context.allocator`, which the set makes its own, the
// planning's, while it frees an item.
@(private = "file")
transform_planning_warned_incompatible_destroy :: proc(pair: ^Transform_Planning_Warned_Incompatible) {
	delete(pair.target_source)
	delete(pair.aux_source)
	pair^ = {}
}

// No attachments. Returns memory from `allocator`; free it with
// `transform_planning_destroy`.
@(private, require_results)
transform_planning_default :: proc(allocator := context.allocator) -> Transform_Planning {
	return {
		by_layer = make(map[string][dynamic]Planned_Transform, allocator),
		aux_sources_by_target = make(map[string][dynamic]string, allocator),
		all_aux_sources = mln_style.sorted_set_make(string, mln_style.value_object_destroy_key, allocator = allocator),
		warned_incompatible = mln_style.sorted_set_make(
			Transform_Planning_Warned_Incompatible,
			transform_planning_warned_incompatible_destroy,
			transform_planning_warned_incompatible_cmp,
			allocator,
		),
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with `transform_planning_destroy`.
@(private, require_results)
transform_planning_clone :: proc(self: ^Transform_Planning, allocator := context.allocator) -> Transform_Planning {
	copy_ := transform_planning_default(allocator)
	reserve(&copy_.by_layer, map_slots(len(self.by_layer)))
	for layer_id, &planned in self.by_layer {
		chain := make([dynamic]Planned_Transform, 0, len(planned), allocator)
		for &item in planned {
			append(&chain, planned_transform_clone(&item, allocator))
		}
		copy_.by_layer[strings.clone(layer_id, allocator)] = chain
	}
	reserve(&copy_.aux_sources_by_target, map_slots(len(self.aux_sources_by_target)))
	for target, sources in self.aux_sources_by_target {
		deps := make([dynamic]string, 0, len(sources), allocator)
		for source in sources {
			append(&deps, strings.clone(source, allocator))
		}
		copy_.aux_sources_by_target[strings.clone(target, allocator)] = deps
	}
	copy_.all_aux_sources = mln_style.sorted_set_clone(
		&self.all_aux_sources,
		mln_style.value_object_clone_key,
		allocator,
	)
	copy_.warned_incompatible = mln_style.sorted_set_clone(
		&self.warned_incompatible,
		proc(
			pair: ^Transform_Planning_Warned_Incompatible,
			allocator: runtime.Allocator,
		) -> Transform_Planning_Warned_Incompatible {
			return {strings.clone(pair.target_source, allocator), strings.clone(pair.aux_source, allocator)}
		},
		allocator,
	)
	return copy_
}

@(private)
transform_planning_destroy :: proc(self: ^Transform_Planning) {
	for layer_id, &planned in self.by_layer {
		delete(layer_id, self.allocator)
		support.destroy_list(&planned, planned_transform_destroy, self.allocator)
	}
	delete(self.by_layer)
	for target, sources in self.aux_sources_by_target {
		delete(target, self.allocator)
		for source in sources {
			delete(source, self.allocator)
		}
		delete(sources)
	}
	delete(self.aux_sources_by_target)
	mln_style.sorted_set_destroy(&self.all_aux_sources)
	mln_style.sorted_set_destroy(&self.warned_incompatible)
	self^ = {}
}

// Whether a transform auxiliary layer with `[min_zoom, max_zoom)` is active at
// camera `zoom`, matching `render_layer_supports_zoom`.
@(private = "file", require_results)
supports_zoom :: proc(min_zoom, max_zoom, zoom: f64) -> bool {
	zoom_or_zero := 0.0 if zoom < 0.0 else zoom
	return min_zoom <= zoom_or_zero && zoom < max_zoom
}

// Runs every registered transformer's `feature_transformer_plan` on `style` and
// validates each attachment. Returns memory from `allocator`; free it with
// `transform_planning_destroy`.
@(private, require_results)
transform_planning_of :: proc(
	transformers: []^Feature_Transformer,
	style: ^mln_style.Style,
	allocator := context.allocator,
) -> Transform_Planning {
	planning := transform_planning_default(allocator)
	if len(transformers) == 0 {
		return planning
	}
	for transformer in transformers {
		collector := transform_planner_default(allocator)
		defer transform_planner_destroy(&collector)
		feature_transformer_plan(transformer, style, &collector)
		for &raw in collector.attachments {
			target := mln_style.style_layer(style, raw.target_layer)
			if target == nil {
				support.log_event(
					.Warn,
					LOG_TARGET_STYLE,
					"Feature transform ignored: target layer does not exist",
					{"transform", support.Str(feature_transformer_name(transformer))},
					{"layer_id", support.Str(raw.target_layer)},
				)
				continue
			}
			target_base := mln_style.erased_layer_style_base(target.style)
			if mln_style.erased_layer_style_info(target.style).source != .Geometry {
				support.log_event(
					.Warn,
					LOG_TARGET_STYLE,
					"Feature transform ignored: target layer is not a geometry layer",
					{"transform", support.Str(feature_transformer_name(transformer))},
					{"layer_id", support.Str(raw.target_layer)},
				)
				continue
			}
			target_source_id := target_base.source
			if target_source_id == "" {
				continue
			}

			// What an attachment moves into the planning leaves its zero value
			// there, so that the collector frees only what stays.
			aux: Maybe(Planned_Aux)
			switch &ref in raw.aux {
			case Owned_Aux_None:
			case string:
				if ref == raw.target_layer {
					support.log_event(
						.Warn,
						LOG_TARGET_STYLE,
						"Feature transform ignored: layer cannot transform itself",
						{"transform", support.Str(feature_transformer_name(transformer))},
						{"layer_id", support.Str(raw.target_layer)},
					)
					continue
				}
				aux_layer := mln_style.style_layer(style, ref)
				if aux_layer == nil {
					support.log_event(
						.Warn,
						LOG_TARGET_STYLE,
						"Feature transform ignored: auxiliary layer does not exist",
						{"transform", support.Str(feature_transformer_name(transformer))},
						{"layer_id", support.Str(raw.target_layer)},
						{"aux_layer_id", support.Str(ref)},
					)
					continue
				}
				aux_style := aux_layer.style
				if mln_style.erased_layer_style_info(aux_style).source != .Geometry {
					support.log_event(
						.Warn,
						LOG_TARGET_STYLE,
						"Feature transform ignored: auxiliary layer is not a geometry layer",
						{"transform", support.Str(feature_transformer_name(transformer))},
						{"layer_id", support.Str(raw.target_layer)},
						{"aux_layer_id", support.Str(ref)},
					)
					continue
				}
				aux_base := mln_style.erased_layer_style_base(aux_style)
				if aux_base.visibility == .None {
					continue
				}
				if aux_base.source == "" || mln_style.style_source(style, aux_base.source) == nil {
					continue
				}
				filter: ^mln_style.Shared_Filter
				if aux_base.filter.expression != nil {
					filter = mln_style.shared_filter_create(
						mln_style.filter_clone(&aux_base.filter, allocator),
						allocator,
					)
				}
				aux = Planned_Aux {
					source_id    = strings.clone(aux_base.source, allocator),
					source_layer = strings.clone(aux_base.source_layer, allocator),
					filter       = filter,
					zoom_range   = [2]f64{aux_base.min_zoom, aux_base.max_zoom},
				}
			case Owned_Aux_Source:
				src := mln_style.style_source(style, ref.source)
				if src == nil {
					support.log_event(
						.Warn,
						LOG_TARGET_STYLE,
						"Feature transform ignored: auxiliary source does not exist",
						{"transform", support.Str(feature_transformer_name(transformer))},
						{"layer_id", support.Str(raw.target_layer)},
						{"source", support.Str(ref.source)},
					)
					continue
				}
				if mln_style.source_info(src).layer_kind != .Geometry {
					support.log_event(
						.Warn,
						LOG_TARGET_STYLE,
						"Feature transform ignored: auxiliary source is not a geometry source",
						{"transform", support.Str(feature_transformer_name(transformer))},
						{"layer_id", support.Str(raw.target_layer)},
						{"source", support.Str(ref.source)},
					)
					continue
				}
				aux = Planned_Aux {
					source_id    = ref.source,
					source_layer = ref.source_layer,
				}
				ref = {}
			}

			if aux_ref, ok := &aux.?; ok && aux_ref.source_id != target_source_id {
				deps, known := &planning.aux_sources_by_target[target_source_id]
				if !known {
					planning.aux_sources_by_target[strings.clone(target_source_id, allocator)] = make(
						[dynamic]string,
						allocator,
					)
					deps = &planning.aux_sources_by_target[target_source_id]
				}
				if !slice.contains(deps[:], aux_ref.source_id) {
					append(deps, strings.clone(aux_ref.source_id, allocator))
				}
				mln_style.sorted_set_insert(&planning.all_aux_sources, strings.clone(aux_ref.source_id, allocator))
			}

			chain, known := &planning.by_layer[raw.target_layer]
			if !known {
				planning.by_layer[raw.target_layer] = make([dynamic]Planned_Transform, allocator)
				chain = &planning.by_layer[raw.target_layer]
				raw.target_layer = ""
			}
			append(
				chain,
				Planned_Transform {
					transformer = feature_transformer_retain(transformer),
					config = raw.config,
					empty_aux = raw.empty_aux,
					aux = aux,
				},
			)
			raw.config = nil
		}
	}
	return planning
}

@(private, require_results)
transform_planning_is_empty :: proc(self: ^Transform_Planning) -> bool {
	return len(self.by_layer) == 0
}

// Whether `source_id` is read as an external auxiliary source by at least
// one active transform.
@(private, require_results)
transform_planning_is_aux_source :: proc(self: ^Transform_Planning, source_id: string) -> bool {
	return mln_style.sorted_set_contains(&self.all_aux_sources, source_id)
}

// External auxiliary source IDs depended on by `target_source_id`. Borrowed:
// valid while `self` lives.
@(private, require_results)
transform_planning_aux_sources_for :: proc(self: ^Transform_Planning, target_source_id: string) -> []string {
	return self.aux_sources_by_target[target_source_id][:]
}

// Whether any auxiliary layer filter attached to `layers` of a target source
// depends on a changed global-state key or invalidated host function. A nil set
// means that any may have changed.
@(private, require_results)
transform_planning_aux_filter_needs_relayout :: proc(
	self: ^Transform_Planning,
	layers: []^Erased_Evaluated_Layer,
	global_state_changed: bool,
	changed_global_state_keys: ^mln_style.Sorted_Set(string),
	host_changed: bool,
	invalidated_host_functions: ^mln_style.Sorted_Set(string),
) -> bool {
	if !global_state_changed && !host_changed {
		return false
	}
	for layer in layers {
		base := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer))
		planned := self.by_layer[base.id] or_continue
		for &item in planned {
			aux := (&item.aux.?) or_continue
			if aux.filter == nil || aux.filter.filter.expression == nil {
				continue
			}
			expr := &aux.filter.filter.expression.expr
			deps := expr.deps
			if global_state_changed && .Global_State in deps {
				if changed_global_state_keys == nil {
					return true
				}
				refs := mln_style.sorted_set_make(string, nil, allocator = context.temp_allocator)
				mln_style.collect_global_state_refs(expr, &refs)
				if mln_style.global_state_refs_intersect(&refs, changed_global_state_keys) {
					return true
				}
			}
			if host_changed && .Host in deps {
				if invalidated_host_functions == nil {
					return true
				}
				refs := mln_style.sorted_set_make(string, nil, allocator = context.temp_allocator)
				mln_style.collect_host_function_refs(expr, &refs)
				if mln_style.host_function_refs_intersect(&refs, invalidated_host_functions) {
					return true
				}
			}
		}
	}
	return false
}

// Resolves the active transform attachments for `layers` (all belonging to
// `target_source_id` / `target_source_key`) at camera `zoom`, translating
// source IDs to `Source_Key`s and rejecting incompatible zoom pairings
// where an external auxiliary source's minimum tile zoom exceeds the
// target source's maximum tile zoom.
//
// `aux_source` gives a source's key and its minimum tile zoom, and `ok` false
// for a source without tiles. Returns memory from `allocator`; free it with
// `source_transforms_destroy`.
@(private, require_results)
transform_planning_for_source :: proc(
	self: ^Transform_Planning,
	target_source_id: string,
	target_source_key: Source_Key,
	target_max_zoom: Maybe(u8),
	zoom: f64,
	layers: []^Erased_Evaluated_Layer,
	aux_source: proc(id: string, data: $D) -> (key: Source_Key, min_zoom: Maybe(u8), ok: bool),
	data: D,
	allocator := context.allocator,
) -> Source_Transforms {
	transforms := source_transforms_default(allocator)
	if len(self.by_layer) == 0 {
		return transforms
	}
	for layer in layers {
		layer_id := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer)).id
		planned := self.by_layer[layer_id] or_continue
		chain := make([dynamic]Attached_Transform, 0, len(planned), allocator)
		for &item in planned {
			attached_aux: Maybe(Attached_Aux)
			if aux, has_aux := &item.aux.?; has_aux {
				if range, has_range := aux.zoom_range.?; has_range && !supports_zoom(range[0], range[1], zoom) {
					continue
				}
				key, aux_min_zoom := aux_source(aux.source_id, data) or_continue
				if key != target_source_key {
					target_max, has_target_max := target_max_zoom.?
					aux_min, has_aux_min := aux_min_zoom.?
					if has_target_max && has_aux_min && aux_min > target_max {
						pair := Transform_Planning_Warned_Incompatible {
							strings.clone(target_source_id, self.allocator),
							strings.clone(aux.source_id, self.allocator),
						}
						if mln_style.sorted_set_insert(&self.warned_incompatible, pair) {
							support.log_event(
								.Warn,
								LOG_TARGET_STYLE,
								"Feature transform ignored: auxiliary source minzoom exceeds target source maxzoom",
								{"transform", support.Str(feature_transformer_name(item.transformer))},
								{"layer_id", support.Str(layer_id)},
								{"target_source", support.Str(target_source_id)},
								{"target_max_zoom", u64(target_max)},
								{"aux_source", support.Str(aux.source_id)},
								{"aux_min_zoom", u64(aux_min)},
							)
						}
						continue
					}
					if !slice.contains(transforms.external_aux[:], key) {
						append(&transforms.external_aux, key)
					}
					if item.empty_aux == .Run && !slice.contains(transforms.runs_on_empty_aux[:], key) {
						append(&transforms.runs_on_empty_aux, key)
					}
				}
				attached_aux = Attached_Aux {
					source       = key,
					source_layer = strings.clone(aux.source_layer, allocator),
					filter       = support.arc_clone(aux.filter),
					allocator    = allocator,
				}
			}
			append(
				&chain,
				Attached_Transform {
					transformer = feature_transformer_retain(item.transformer),
					config = support.arc_clone(item.config),
					empty_aux = item.empty_aux,
					aux = attached_aux,
				},
			)
		}
		if len(chain) != 0 {
			source_transforms_insert(&transforms, strings.clone(layer_id, allocator), chain)
		} else {
			delete(chain)
		}
	}
	return transforms
}

// Wire-serializable auxiliary input on an `Attached_Transform`.
//
// Compared with `attached_aux_equal` and hashed with `attached_aux_hash`; free
// it with `attached_aux_destroy`. Crosses threads.
@(private)
Attached_Aux :: struct {
	source:       Source_Key,
	source_layer: string, // Owned.
	filter:       ^mln_style.Shared_Filter, // Strong. May be nil.
	allocator:    runtime.Allocator, // `source_layer`'s.
}

@(private)
attached_aux_destroy :: proc(self: ^Attached_Aux) {
	delete(self.source_layer, self.allocator)
	support.arc_release(self.filter)
	self^ = {}
}

// Equal sources and source layers, and filters that are the same one, share an
// expression or have equal expressions.
@(private, require_results)
attached_aux_equal :: proc(a, b: ^Attached_Aux) -> bool {
	if a.source != b.source || a.source_layer != b.source_layer {
		return false
	}
	if a.filter == nil || b.filter == nil {
		return a.filter == b.filter
	}
	return a.filter == b.filter || mln_style.filter_equal(&a.filter.filter, &b.filter.filter)
}

// Hashes the source, the source layer and the filter's
// `mln_style.filter_expression_hash`.
@(private)
attached_aux_hash :: proc(self: ^Attached_Aux, h: ^support.Hasher) {
	support.hasher_write_u64(h, u64(self.source))
	support.hasher_write_string(h, self.source_layer)
	// 1 and the value, or 0 for none.
	if self.filter != nil {
		support.hasher_write_u64(h, 1)
		support.hasher_write_u64(h, mln_style.filter_expression_hash(&self.filter.filter))
	} else {
		support.hasher_write_u64(h, 0)
	}
}

// impl(Wire)
@(private)
attached_aux_write :: proc(self: ^Attached_Aux, w: ^mln_wire.Writer) {
	source_key_write(&self.source, w)
	mln_wire.string_write(&self.source_layer, w)
	if self.filter == nil {
		mln_wire.writer_push(w, 0)
	} else {
		mln_wire.writer_push(w, 1)
		mln_style.filter_write(&self.filter.filter, w)
	}
}

// What the value owns comes from `context.allocator`; free it with
// `attached_aux_destroy`.
// impl(Wire)
@(private)
attached_aux_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Attached_Aux {
	value.allocator = context.allocator
	read: {
		value.source = source_key_read(Source_Key, r) or_break read
		value.source_layer = mln_wire.string_read(string, r) or_break read
		switch mln_wire.reader_byte(r) or_break read {
		case 0:
		case 1:
			filter := mln_style.filter_read(mln_style.Filter, r) or_break read
			value.filter = mln_style.shared_filter_create(filter)
		case:
			mln_wire.reader_fail(r, "invalid option")
			break read
		}
		return value, true
	}
	attached_aux_destroy(&value)
	return {}, false
}

// One resolved transform attached to a layer in a `Source_Style`.
//
// A layer's transform chain is a strong
// `^support.Shared_Slice(Attached_Transform)`:
// `support.shared_slice_from_dynamic(chain, attached_transform_destroy,
// allocator)`, compared with `attached_transforms_equal`. Free one held by
// value with `attached_transform_destroy`. Crosses threads.
@(private)
Attached_Transform :: struct {
	transformer: ^Feature_Transformer, // Strong.
	config:      ^support.Shared_Slice(u8), // Strong.
	empty_aux:   Empty_Aux_Behavior,
	aux:         Maybe(Attached_Aux), // Owned.
}

@(private)
attached_transform_destroy :: proc(self: ^Attached_Transform) {
	feature_transformer_release(self.transformer)
	support.arc_release(self.config)
	if aux, ok := &self.aux.?; ok {
		attached_aux_destroy(aux)
	}
	self^ = {}
}

// Transformers of one name, equal configs and equal auxiliary inputs.
@(private, require_results)
attached_transform_equal :: proc(a, b: ^Attached_Transform) -> bool {
	if feature_transformer_name(a.transformer) != feature_transformer_name(b.transformer) ||
	   !slice.equal(support.shared_slice_items(a.config), support.shared_slice_items(b.config)) ||
	   a.empty_aux != b.empty_aux {
		return false
	}
	x, has_x := &a.aux.?
	y, has_y := &b.aux.?
	return has_x == has_y && (!has_x || attached_aux_equal(x, y))
}

// Equal transforms in the same order. An empty chain doesn't equal nil, no
// chain.
@(private, require_results)
attached_transforms_equal :: proc(a, b: ^support.Shared_Slice(Attached_Transform)) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	if len(a.items) != len(b.items) {
		return false
	}
	for &item, i in a.items {
		if !attached_transform_equal(&item, &b.items[i]) {
			return false
		}
	}
	return true
}

// Hashes the transformer's name, the config, the behavior and the auxiliary
// input.
@(private)
attached_transform_hash :: proc(self: ^Attached_Transform, h: ^support.Hasher) {
	support.hasher_write_string(h, feature_transformer_name(self.transformer))
	config := support.shared_slice_items(self.config)
	support.hasher_write_u64(h, u64(len(config)))
	support.hasher_write_bytes(h, config)
	support.hasher_write_u64(h, u64(self.empty_aux))
	// 1 and the value, or 0 for none.
	if aux, ok := &self.aux.?; ok {
		support.hasher_write_u64(h, 1)
		attached_aux_hash(aux, h)
	} else {
		support.hasher_write_u64(h, 0)
	}
}

// Writes the transformer as its name.
// impl(Wire)
@(private)
attached_transform_write :: proc(self: ^Attached_Transform, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, feature_transformer_name(self.transformer))
	config := support.shared_slice_items(self.config)
	mln_wire.write_varint(w, u64(len(config)))
	mln_wire.writer_extend_from_slice(w, config)
	empty_aux_behavior_write(&self.empty_aux, w)
	if aux, ok := &self.aux.?; ok {
		mln_wire.writer_push(w, 1)
		attached_aux_write(aux, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
}

// Takes the transformer that the `Registry` in the reader's context has by the
// name written. What the value owns comes from `context.allocator`; free it
// with `attached_transform_destroy`.
// impl(Wire)
@(private)
attached_transform_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Attached_Transform {
	name := mln_wire.read_str(r) or_return
	registry, found := mln_wire.context_part(r.context_, Registry)
	if !found {
		mln_wire.reader_fail(r, "a feature transform without a registry to resolve it against")
		return
	}
	read: {
		value.transformer = registry_feature_transform(registry, name)
		if value.transformer == nil {
			mln_wire.reader_fail(r, "unknown feature transform")
			break read
		}
		len_ := mln_wire.reader_length(r) or_break read
		value.config = support.shared_slice_create(mln_wire.reader_take(r, len_) or_break read)
		value.empty_aux = empty_aux_behavior_read(Empty_Aux_Behavior, r) or_break read
		switch mln_wire.reader_byte(r) or_break read {
		case 0:
		case 1:
			value.aux = attached_aux_read(Attached_Aux, r) or_break read
		case:
			mln_wire.reader_fail(r, "invalid option")
			break read
		}
		return value, true
	}
	attached_transform_destroy(&value)
	return {}, false
}

// Reads a layer's chain: its length and its transforms, from
// `context.allocator`.
@(private = "file")
attached_transforms_read :: proc(r: ^mln_wire.Reader) -> (chain: [dynamic]Attached_Transform, ok: bool) {
	len_ := mln_wire.reader_length(r) or_return
	chain = make([dynamic]Attached_Transform, 0, len_)
	for _ in 0 ..< len_ {
		item, item_ok := attached_transform_read(Attached_Transform, r)
		if !item_ok {
			support.destroy_list(&chain, attached_transform_destroy)
			return nil, false
		}
		append(&chain, item)
	}
	return chain, true
}

@(private = "file")
source_keys_write :: proc(keys: []Source_Key, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(keys)))
	for &key in keys {
		source_key_write(&key, w)
	}
}

// Reads what `source_keys_write` wrote onto the end of `keys`.
@(private = "file")
source_keys_read :: proc(keys: ^[dynamic]Source_Key, r: ^mln_wire.Reader) -> (ok: bool) {
	len_ := mln_wire.reader_length(r) or_return
	reserve(keys, len_)
	for _ in 0 ..< len_ {
		append(keys, source_key_read(Source_Key, r) or_return)
	}
	return true
}

// All transforms attached to a source's layers in one `Source_Style`.
//
// A shared one is a strong `^Source_Transforms`
// (`support.arc_create(transforms, source_transforms_destroy, allocator)`); one
// held by value has a zero header. Make it with `source_transforms_default` and
// free it with `source_transforms_destroy`. Crosses threads.
@(private)
Source_Transforms :: struct {
	using arc:         support.Arc, // zero when held by value
	// By layer ID, its transform chain. Owned keys, from the map's allocator;
	// Strong values.
	by_layer:          mln_style.Sorted_Map(string, ^support.Shared_Slice(Attached_Transform)),
	// Distinct external auxiliary `Source_Key`s referenced by `by_layer`.
	external_aux:      [dynamic]Source_Key, // Owned.
	// Subset of `external_aux` that have at least one `Empty_Aux_Behavior.Run`
	// attachment.
	runs_on_empty_aux: [dynamic]Source_Key, // Owned.
}

// A copy with a zero header, which shares the chains. Returns memory from
// `allocator`; free it with `source_transforms_destroy`.
@(private, require_results)
source_transforms_clone :: proc(self: ^Source_Transforms, allocator := context.allocator) -> Source_Transforms {
	return {
		by_layer = mln_style.sorted_map_clone(
			&self.by_layer,
			mln_style.value_object_clone_key,
			proc(
				chain: ^^support.Shared_Slice(Attached_Transform),
				_: runtime.Allocator,
			) -> ^support.Shared_Slice(Attached_Transform) {
				return support.arc_clone(chain^)
			},
			allocator,
		),
		external_aux = slice.clone_to_dynamic(self.external_aux[:], allocator),
		runs_on_empty_aux = slice.clone_to_dynamic(self.runs_on_empty_aux[:], allocator),
	}
}

// No transforms. Returns memory from `allocator`; free it with
// `source_transforms_destroy`.
@(private, require_results)
source_transforms_default :: proc(allocator := context.allocator) -> Source_Transforms {
	return {
		by_layer = mln_style.sorted_map_make(
			string,
			^support.Shared_Slice(Attached_Transform),
			mln_style.value_object_destroy_key,
			proc(chain: ^^support.Shared_Slice(Attached_Transform)) {
				support.arc_release(chain^)
				chain^ = nil
			},
			allocator = allocator,
		),
		external_aux = make([dynamic]Source_Key, allocator),
		runs_on_empty_aux = make([dynamic]Source_Key, allocator),
	}
}

// Leaves the zero value but for `arc`.
@(private)
source_transforms_destroy :: proc(self: ^Source_Transforms) {
	mln_style.sorted_map_destroy(&self.by_layer)
	delete(self.external_aux)
	delete(self.runs_on_empty_aux)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(private, require_results)
source_transforms_equal :: proc(a, b: ^Source_Transforms) -> bool {
	return(
		mln_style.sorted_map_equal(
			&a.by_layer,
			&b.by_layer,
			proc(x, y: ^^support.Shared_Slice(Attached_Transform)) -> bool {
				return attached_transforms_equal(x^, y^)
			},
		) &&
		slice.equal(a.external_aux[:], b.external_aux[:]) &&
		slice.equal(a.runs_on_empty_aux[:], b.runs_on_empty_aux[:]) \
	)
}

// Gives the layer `layer_id` the chain `chain`, in place of the one it has.
// Takes ownership of `layer_id`, which comes from the map's allocator, and of
// `chain`.
@(private = "file")
source_transforms_insert :: proc(self: ^Source_Transforms, layer_id: string, chain: [dynamic]Attached_Transform) {
	shared := support.shared_slice_from_dynamic(chain, attached_transform_destroy, self.by_layer.allocator)
	if previous, replaced := mln_style.sorted_map_insert(&self.by_layer, layer_id, shared); replaced {
		support.arc_release(previous)
	}
}

@(private, require_results)
source_transforms_has_external_aux :: proc(self: ^Source_Transforms) -> bool {
	return len(self.external_aux) != 0
}

// The transform chain of the layer `layer_id`, nil for none. Borrowed: valid
// while `self` lives; a keeper retains it with `support.arc_clone`.
@(private, require_results)
source_transforms_for_layer :: proc(
	self: ^Source_Transforms,
	layer_id: string,
) -> ^support.Shared_Slice(Attached_Transform) {
	chain, ok := mln_style.sorted_map_get(&self.by_layer, layer_id)
	return chain^ if ok else nil
}

@(private, require_results)
source_transforms_runs_on_empty_aux :: proc(self: ^Source_Transforms, source: Source_Key) -> bool {
	return slice.contains(self.runs_on_empty_aux[:], source)
}

// impl(Wire)
@(private)
source_transforms_write :: proc(self: ^Source_Transforms, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(mln_style.sorted_map_len(&self.by_layer)))
	it := mln_style.sorted_map_iter(&self.by_layer)
	for layer_id, chain in mln_style.sorted_map_iter_next(&it) {
		mln_wire.write_str(w, layer_id)
		items := support.shared_slice_items(chain^)
		mln_wire.write_varint(w, u64(len(items)))
		for &item in items {
			attached_transform_write(&item, w)
		}
	}
	source_keys_write(self.external_aux[:], w)
	source_keys_write(self.runs_on_empty_aux[:], w)
}

// A value with a zero `arc`, from `context.allocator`; free it with
// `source_transforms_destroy`.
// impl(Wire)
@(private)
source_transforms_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Source_Transforms {
	len_ := mln_wire.reader_length(r) or_return
	value = source_transforms_default()
	read: {
		for _ in 0 ..< len_ {
			layer_id := mln_wire.string_read(string, r) or_break read
			chain, chain_ok := attached_transforms_read(r)
			if !chain_ok {
				delete(layer_id)
				break read
			}
			source_transforms_insert(&value, layer_id, chain)
		}
		source_keys_read(&value.external_aux, r) or_break read
		source_keys_read(&value.runs_on_empty_aux, r) or_break read
		return value, true
	}
	source_transforms_destroy(&value)
	return {}, false
}

// Tile-scoped inputs shared by every transform in a chain. Stack-built; never
// stored.
@(private)
Transform_Chain_Input :: struct {
	tile_id:        Overscaled_Tile_ID,
	primary_source: Source_Key,
	primary_data:   ^Tile_Tile_Data, // Borrowed: valid until the chain ran.
	aux_tiles:      []Transform_Chain_Input_Aux_Tile, // Borrowed: valid until the chain ran.
	global_state:   ^mln_style.Global_State_Map, // Borrowed: valid until the chain ran. May be nil.
	world:          ^mln_style.World_Mapping, // Borrowed: valid until the chain ran.
}

// An auxiliary source and its data at the tile, nil for an empty tile. Whoever
// makes one owns the data.
@(private)
Transform_Chain_Input_Aux_Tile :: struct {
	source:    Source_Key,
	tile_data: Maybe(Tile_Tile_Data), // Owned.
}

// Whether `filter` holds for `cx`'s feature. Frees the temp memory that the
// evaluation takes, as a layer can have many features.
@(private = "file", require_results)
aux_filter_evaluate :: proc(filter: ^mln_style.Filter, cx: ^mln_style.Evaluation_Context) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	return mln_style.filter_evaluate(filter, cx)
}

// Runs `chain` over `base_layer` for tile `input.tile_id`, returning the edits
// when at least one feature was modified or dropped: a strong reference from
// `allocator`, which `support.arc_release` releases; nil for no edits. The
// error lives in temp memory.
@(private)
run_transform_chain :: proc(
	chain: []Attached_Transform,
	base_layer: ^Tile_Layer,
	input: ^Transform_Chain_Input,
	allocator := context.allocator,
) -> (
	edits: ^Transformed_Features,
	err: mln_style.Error,
) {
	tile_id := input.tile_id
	zoom := f64(tile_id.overscaled_z)
	accumulated: ^Transformed_Features
	// What a failed chain leaves; the success path moves it out.
	defer support.arc_release(accumulated)

	for &attached in chain {
		aux_layer: Tile_Layer
		has_aux_layer: bool
		defer if has_aux_layer {
			tile_layer_destroy(&aux_layer)
		}
		aux_indices := make([dynamic]int, allocator)
		defer delete(aux_indices)

		if aux, ok := &attached.aux.?; ok {
			aux_data: ^Tile_Tile_Data
			if aux.source == input.primary_source {
				aux_data = input.primary_data
			} else {
				for &tile in input.aux_tiles {
					if tile.source == aux.source {
						aux_data, _ = &tile.tile_data.?
						break
					}
				}
			}
			if aux_data != nil {
				layer_err: Tile_Error
				aux_layer, has_aux_layer, layer_err = tile_tile_data_layer(aux_data, aux.source_layer, allocator)
				if layer_err != nil {
					return nil, error_from_tile_error(layer_err)
				}
			}
			if has_aux_layer {
				filter_ctx := mln_style.Evaluation_Context {
					zoom         = zoom,
					canonical    = &tile_id.canonical,
					world        = input.world,
					global_state = input.global_state,
				}
				for i in 0 ..< tile_layer_len(&aux_layer) {
					if aux.filter != nil {
						feature, feature_err := tile_layer_feature(&aux_layer, i, allocator)
						if feature_err != nil {
							return nil, error_from_tile_error(feature_err)
						}
						defer tile_data_feature_destroy(&feature)
						filter_ctx.feature = &feature.geometry_tile_feature
						if !aux_filter_evaluate(&aux.filter.filter, &filter_ctx) {
							continue
						}
					}
					append(&aux_indices, i)
				}
			}
			if len(aux_indices) == 0 && attached.empty_aux == .Pass_Through {
				continue
			}
		}

		cx := Transform_Context {
			tile_id      = tile_id,
			config       = support.shared_slice_items(attached.config),
			target_layer = base_layer,
			prior_edits  = accumulated,
			aux_layer    = &aux_layer if has_aux_layer else nil,
			aux_indices  = aux_indices[:],
			allocator    = allocator,
		}
		defer transform_context_destroy(&cx)
		out := transform_edits_make(base_layer, allocator)
		defer transform_edits_destroy(&out)
		if transform_err := feature_transformer_transform(attached.transformer, &cx, &out); transform_err != nil {
			return nil, transform_err
		}

		step := transform_edits_finish(out)
		out = {}
		if !transformed_features_is_empty(&step) {
			if accumulated != nil {
				step = transformed_features_merge(accumulated, step, allocator)
			}
			previous := accumulated
			accumulated = support.arc_create(step, transformed_features_destroy, allocator)
			support.arc_release(previous)
		} else {
			transformed_features_destroy(&step)
		}
	}

	edits = accumulated
	accumulated = nil
	return edits, nil
}
