package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The symbol layer type's part of placement (`Symbol_Placement`): which of
// the frame's symbols show, each where its text and its icon collide with
// none placed before it, and how they fade between placements.
//
// Each frame, the participant collects the buckets each symbol layer places,
// or draws as another layer of its layout places them, and gives their
// symbols their cross-tile ids (layers_symbol_placement_cross_tile_index.odin).
// A placement places the buckets of each layer
// (layers_symbol_placement_symbol.odin; tile mode first places the symbols that
// cross tile borders, layers_symbol_placement_tile.odin), each as its bucket,
// tile and layer say (layers_symbol_placement_context.odin), its shapes
// projected into the collision index (layers_symbol_placement_collision.odin),
// and commits its results against the placement it replaces. A symbol whose
// layer's filter reads the camera places only where it passes in the view
// (layers_symbol_placement_camera_filter.odin). The buckets' opacity and
// position vertices then follow it (layers_symbol_placement_vertices.odin).
//
// A cross-tile id is a `u32` that is never 0: 0 stands for none.

@(private)
Joint_Opacity_State :: struct {
	icon: mln_engine.Opacity_State,
	text: mln_engine.Opacity_State,
}

@(private, require_results)
joint_opacity_state_make :: proc(placed: Joint_Placement) -> Joint_Opacity_State {
	return {
		icon = mln_engine.opacity_state_make(placed.icon, placed.skip_fade),
		text = mln_engine.opacity_state_make(placed.text, placed.skip_fade),
	}
}

@(private, require_results)
joint_opacity_state_from_prev :: proc(
	prev: ^Joint_Opacity_State,
	increment: f32,
	placed: Joint_Placement,
) -> Joint_Opacity_State {
	return {
		icon = mln_engine.opacity_state_from_prev(prev.icon, increment, placed.icon),
		text = mln_engine.opacity_state_from_prev(prev.text, increment, placed.text),
	}
}

@(private, require_results)
joint_opacity_state_is_hidden :: proc(self: ^Joint_Opacity_State) -> bool {
	return mln_engine.opacity_state_is_hidden(self.icon) && mln_engine.opacity_state_is_hidden(self.text)
}

@(private = "file", require_results)
joint_opacity_state_is_settled :: proc(self: ^Joint_Opacity_State) -> bool {
	return mln_engine.opacity_state_is_settled(self.icon) && mln_engine.opacity_state_is_settled(self.text)
}

// Where a label placed at a variable anchor is: the anchor and what its
// shift is made from. Its shifts are layers_symbol_placement_symbol.odin's.
@(private)
Variable_Offset :: struct {
	offset:         [2]f32,
	width:          f32,
	height:         f32,
	anchor:         mln_style.Symbol_Anchor_Type,
	text_box_scale: f32,
}

@(private)
Joint_Placement :: struct {
	text:           bool,
	icon:           bool,
	// Outside the viewport, but within the collision index's viewport
	// padding of its edge. Because these symbols aren't onscreen yet, we can
	// skip the "fade in" animation, and if a subsequent viewport change
	// brings them into view, they'll be fully visible right away.
	skip_fade:      bool,
	// Whether each part is outside the viewport, as `skip_fade` says.
	text_offscreen: bool,
	icon_offscreen: bool,
}

@(private)
JOINT_PLACEMENT_UNPLACED :: Joint_Placement{}

@(private, require_results)
joint_placement_placed :: proc(self: Joint_Placement) -> bool {
	return self.text || self.icon
}

// A symbol layer's `*-translate` in pixels, which placement moves the
// layer's symbols' collision geometry by.
@(private)
Symbol_Translate :: struct {
	offset: [2]f32,
	anchor: mln_style.Translate_Anchor_Type,
}

// The translations of the text and of the icons of the layer of `values`,
// as its evaluated paint properties set them.
@(private, require_results)
symbol_translates :: proc(
	values: ^mln_engine.Evaluated_Layer(mln_style.Symbol),
) -> (
	text_translate: Symbol_Translate,
	icon_translate: Symbol_Translate,
) {
	paint := &values.paint
	text_translate = {
		offset = mln_style.evaluated_uniform(&paint.text_translate),
		anchor = mln_style.evaluated_uniform(&paint.text_translate_anchor),
	}
	icon_translate = {
		offset = mln_style.evaluated_uniform(&paint.icon_translate),
		anchor = mln_style.evaluated_uniform(&paint.icon_translate_anchor),
	}
	return text_translate, icon_translate
}

// A symbol bucket a layer places or draws, with its tile.
//
// Free it with `bucket_placement_data_destroy`.
@(private)
Bucket_Placement_Data :: struct {
	bucket:         mln_engine.Bucket_Key,
	tile:           mln_engine.Placed_Tile,
	feature_index:  ^mln_engine.Query_Feature_Index, // Strong. May be nil.
	source_id:      ^support.Shared_String, // Strong.
	sort_key_range: Maybe(Sort_Key_Range),
	text_translate: Symbol_Translate,
	icon_translate: Symbol_Translate,
}

// Shares the feature index and the source's id. Free it with
// `bucket_placement_data_destroy`.
@(private, require_results)
bucket_placement_data_clone :: proc(self: ^Bucket_Placement_Data) -> Bucket_Placement_Data {
	clone := self^
	support.arc_retain(clone.feature_index)
	support.arc_retain(clone.source_id)
	return clone
}

@(private)
bucket_placement_data_destroy :: proc(self: ^Bucket_Placement_Data) {
	support.arc_release(self.feature_index)
	support.arc_release(self.source_id)
	self^ = {}
}

// Whether both are the same bucket in the same tile, with the same feature
// index (the same reference, or none), a source id of the same text, and the
// same sort key range and translations.
@(private, require_results)
bucket_placement_data_equal :: proc(a, b: ^Bucket_Placement_Data) -> bool {
	return(
		a.bucket == b.bucket &&
		mln_engine.placed_tile_equal(&a.tile, &b.tile) &&
		a.feature_index == b.feature_index &&
		support.shared_string_text(a.source_id) == support.shared_string_text(b.source_id) &&
		a.sort_key_range == b.sort_key_range &&
		a.text_translate == b.text_translate &&
		a.icon_translate == b.icon_translate \
	)
}

// Destroys the entries and keeps the allocation.
@(private = "file")
placement_data_clear :: proc(data: ^[dynamic]Bucket_Placement_Data) {
	support.destroy_all(data[:], bucket_placement_data_destroy)
	clear(data)
}

@(private = "file", require_results)
placement_data_clone :: proc(
	data: []Bucket_Placement_Data,
	allocator: runtime.Allocator,
) -> [dynamic]Bucket_Placement_Data {
	clones := make([dynamic]Bucket_Placement_Data, 0, len(data), allocator)
	for &entry in data {
		append(&clones, bucket_placement_data_clone(&entry))
	}
	return clones
}

// What the participant collected of one of the frame's symbol layers: the
// buckets it places, and those another layer places and it draws.
//
// Free it with `symbol_layer_destroy`.
@(private)
Symbol_Layer :: struct {
	// What the engine names the layer by.
	key:            int,
	style:          ^mln_style.Layer_Style(mln_style.Symbol), // Strong.
	// The layer's source, which its buckets' placement data shares.
	source_id:      ^support.Shared_String, // Strong.
	// The buckets the layer places, in placement order.
	placement_data: [dynamic]Bucket_Placement_Data, // Owned.
	// The buckets another layer places and this layer draws.
	follower_data:  [dynamic]Bucket_Placement_Data, // Owned.
	// Whether this layer's cross-tile index changed in the current frame.
	reindexed:      bool,
	// What the lists and `source_id` come from.
	allocator:      runtime.Allocator,
}

// Shares the style, the source's id and what the buckets' data share. Returns
// memory from `allocator`; free it with `symbol_layer_destroy`.
@(private, require_results)
symbol_layer_clone :: proc(self: ^Symbol_Layer, allocator := context.allocator) -> Symbol_Layer {
	return {
		key = self.key,
		style = support.arc_clone(self.style),
		source_id = support.arc_clone(self.source_id),
		placement_data = placement_data_clone(self.placement_data[:], allocator),
		follower_data = placement_data_clone(self.follower_data[:], allocator),
		reindexed = self.reindexed,
		allocator = allocator,
	}
}

@(private)
symbol_layer_destroy :: proc(self: ^Symbol_Layer) {
	support.arc_release(self.style)
	support.arc_release(self.source_id)
	placement_data_clear(&self.placement_data)
	delete(self.placement_data)
	placement_data_clear(&self.follower_data)
	delete(self.follower_data)
	self^ = {}
}

// The layer that the engine names by `key`, or nil. Borrowed: valid while
// `layers` is.
@(private = "file", require_results)
layer_of_key :: proc(layers: []Symbol_Layer, key: int) -> ^Symbol_Layer {
	for &layer in layers {
		if layer.key == key {
			return &layer
		}
	}
	return nil
}

// Adds `bucket`, `key`'s, of `tile`, to what the layer of `values`
// places: when the layer leads the bucket, to its placement data, with
// the tile's feature index, in order of sort key; otherwise to its
// follower data.
//
// Borrows `feature_index` (nil for none): what the layer keeps retains it.
@(private)
symbol_layer_add_bucket :: proc(
	self: ^Symbol_Layer,
	values: ^mln_engine.Evaluated_Layer(mln_style.Symbol),
	tile: ^mln_engine.Placed_Tile,
	key: mln_engine.Bucket_Key,
	bucket: ^Symbol_Bucket,
	feature_index: ^mln_engine.Query_Feature_Index,
	text_translate: Symbol_Translate,
	icon_translate: Symbol_Translate,
) {
	source := values.style.source
	if support.shared_string_text(self.source_id) != source {
		support.arc_release(self.source_id)
		self.source_id = support.shared_string_create(source, self.allocator)
	}
	// What the bucket's data has in each entry. It owns nothing yet.
	data := Bucket_Placement_Data {
		bucket         = key,
		tile           = tile^,
		source_id      = self.source_id,
		text_translate = text_translate,
		icon_translate = icon_translate,
	}
	if support.shared_string_text(bucket.bucket_leader_id) != values.style.id {
		append(&self.follower_data, bucket_placement_data_clone(&data))
		return
	}
	// Only place this layer if it's the "group leader" for the bucket
	data.feature_index = feature_index

	if len(bucket.sort_key_ranges) == 0 {
		append(&self.placement_data, bucket_placement_data_clone(&data))
		return
	}
	for sort_key_range in bucket.sort_key_ranges {
		data.sort_key_range = sort_key_range
		layer_data := bucket_placement_data_clone(&data)
		in_order := true
		if count := len(self.placement_data); count != 0 {
			last, ok := self.placement_data[count - 1].sort_key_range.?
			in_order = ok && last.sort_key <= sort_key_range.sort_key
		}
		if in_order {
			// Already in order, as ranges with a constant sort key always are.
			append(&self.placement_data, layer_data)
			continue
		}
		// After every range of a sort key no greater, as ranges of
		// equal keys keep their order.
		sort_position, _ := support.binary_search_by(
		self.placement_data[:],
		sort_key_range.sort_key,
		proc(item: Bucket_Placement_Data, sort_key: f32) -> slice.Ordering {
			// A NaN key, on either side, counts as no greater.
			lhs, ok := item.sort_key_range.?
			return .Less if !ok || !(sort_key < lhs.sort_key) else .Greater
		},
		)
		inject_at(&self.placement_data, sort_position, layer_data)
	}
}

// A bucket a placement places.
//
// Free it with `placed_bucket_destroy`.
@(private)
Placed_Bucket :: struct {
	// The position of the bucket's layer among the layers placed, topmost
	// first: a symbol shows once per layer, from the first of its layer's
	// buckets that has it.
	layer:                   int,
	bucket_id:               mln_engine.Simple_Identity,
	instance_id:             u32,
	cross_tile_ids_revision: u32,
	data:                    Bucket_Placement_Data, // Owned.
}

@(private)
placed_bucket_destroy :: proc(self: ^Placed_Bucket) {
	bucket_placement_data_destroy(&self.data)
	self^ = {}
}

// Destroys the entries and keeps the allocation.
@(private = "file")
placed_buckets_clear :: proc(buckets: ^[dynamic]Placed_Bucket) {
	support.destroy_all(buckets[:], placed_bucket_destroy)
	clear(buckets)
}

// What a placement placed of the symbols, by cross-tile id: which show, at
// what opacity, and where labels at variable anchors or in either writing
// mode went.
//
// Make it with `symbols_default`: the maps of the zero value have no allocator.
// Free it with `symbols_destroy`.
@(private)
Symbols :: struct {
	placements:             map[u32]Joint_Placement, // Owned.
	opacities:              map[u32]Joint_Opacity_State, // Owned.
	variable_offsets:       map[u32]Variable_Offset, // Owned.
	placed_orientations:    map[u32]mln_style.Text_Writing_Mode_Type, // Owned.
	// How the labels along lines last read.
	text_line_orientations: Line_Orientations, // Owned.
	icon_line_orientations: Line_Orientations, // Owned.
}

// No symbols. Its maps are from `allocator`; free it with `symbols_destroy`.
@(private, require_results)
symbols_default :: proc(allocator := context.allocator) -> Symbols {
	return {
		placements = make(map[u32]Joint_Placement, allocator),
		opacities = make(map[u32]Joint_Opacity_State, allocator),
		variable_offsets = make(map[u32]Variable_Offset, allocator),
		placed_orientations = make(map[u32]mln_style.Text_Writing_Mode_Type, allocator),
		text_line_orientations = make(Line_Orientations, allocator),
		icon_line_orientations = make(Line_Orientations, allocator),
	}
}

@(private)
symbols_destroy :: proc(self: ^Symbols) {
	delete(self.placements)
	delete(self.opacities)
	delete(self.variable_offsets)
	delete(self.placed_orientations)
	delete(self.text_line_orientations)
	delete(self.icon_line_orientations)
	self^ = {}
}

@(private = "file")
maybe_symbols_destroy :: proc(symbols: ^Maybe(Symbols)) {
	if held, ok := &symbols.?; ok {
		symbols_destroy(held)
	}
	symbols^ = nil
}

// Forgets every symbol, and keeps the allocations.
@(private = "file")
symbols_clear :: proc(self: ^Symbols) {
	clear(&self.placements)
	clear(&self.opacities)
	clear(&self.variable_offsets)
	clear(&self.placed_orientations)
	clear(&self.text_line_orientations)
	clear(&self.icon_line_orientations)
}

// How the symbol `id` (0: none) placed; nil when it didn't place. Borrowed:
// valid until `self.placements` changes.
@(private, require_results)
symbols_symbol_placement :: proc(self: ^Symbols, id: u32) -> ^Joint_Placement {
	if id == 0 {
		return nil
	}
	return &self.placements[id]
}

// Makes the placement's opacities the symbols', fading them on by
// `increment` from `prev`'s, and says what changed.
@(private)
symbols_continuous_commit :: proc(self: ^Symbols, prev: ^Symbols, increment: f32) -> mln_engine.Placed {
	placement_changed := false

	// The symbols placed now fade on from where they were.
	for id, placement in self.placements {
		if prev_opacity, ok := &prev.opacities[id]; ok {
			placement_changed |=
				placement.icon != prev_opacity.icon.placed || placement.text != prev_opacity.text.placed
			self.opacities[id] = joint_opacity_state_from_prev(prev_opacity, increment, placement)
		} else {
			placement_changed |= placement.icon || placement.text
			self.opacities[id] = joint_opacity_state_make(placement)
		}
	}

	// Those not placed now fade out, until they are hidden.
	for id, &prev_opacity in prev.opacities {
		if id not_in self.opacities {
			opacity := joint_opacity_state_from_prev(&prev_opacity, increment, JOINT_PLACEMENT_UNPLACED)
			if !joint_opacity_state_is_hidden(&opacity) {
				self.opacities[id] = opacity
				placement_changed |= prev_opacity.icon.placed || prev_opacity.text.placed
			}
		}
	}

	// A symbol still showing keeps where it was.
	showing :: proc(opacities: ^map[u32]Joint_Opacity_State, id: u32) -> bool {
		opacity, ok := &opacities[id]
		return ok && !joint_opacity_state_is_hidden(opacity)
	}
	for id, offset in prev.variable_offsets {
		if id not_in self.variable_offsets && showing(&self.opacities, id) {
			self.variable_offsets[id] = offset
		}
	}
	for id, orientation in prev.placed_orientations {
		if id not_in self.placed_orientations && showing(&self.opacities, id) {
			self.placed_orientations[id] = orientation
		}
	}

	for _, &opacity in self.opacities {
		if !joint_opacity_state_is_settled(&opacity) {
			return {changed = placement_changed}
		}
	}
	return {changed = placement_changed, settled = true}
}

@(private = "file")
symbols_static_commit :: proc(self: ^Symbols) {
	for id, placement in self.placements {
		self.opacities[id] = joint_opacity_state_make(placement)
	}
}

// What a placement keeps while it places.
//
// Make it with `run_default`: the containers of the zero value have no
// allocator. Free it with `run_destroy`.
@(private)
Run :: struct {
	// What the placement places, which holds, between placements, the
	// allocations of what the last one replaced.
	next:                Symbols, // Owned.
	// What the placement it replaces placed, which it reads while it
	// places; nil in a still image.
	prev:                Maybe(Symbols), // Owned.
	// The placement's zoom.
	placement_zoom:      f32,
	// The view's pitch factor (`Part_Collision.pitch_factor`).
	pitch_factor:        f32,
	// Tile mode's state; nil in other modes.
	tile:                Maybe(Tile_Placement_State),
	// The cross-tile ids of the symbols placed, of the layer being placed
	// or, in tile mode, across layers.
	seen_cross_tile_ids: map[u32]struct{}, // Owned.
	// The order to place the symbols of the bucket being placed in.
	order:               [dynamic]int, // Owned.
	// The projected boxes of the symbol being placed, kept between
	// symbols for their allocations.
	text_boxes:          [dynamic]Maybe(mln_engine.Shape), // Owned.
	icon_boxes:          [dynamic]Maybe(mln_engine.Shape), // Owned.
	// Scratch buffers for `Line_Placer`, reused across every line symbol in a
	// placement run.
	line_placer:         Line_Placer_Scratch, // Owned.
}

// A run that keeps nothing yet. Its memory is from `allocator`; free it with
// `run_destroy`.
@(private, require_results)
run_default :: proc(allocator := context.allocator) -> Run {
	return {
		next = symbols_default(allocator),
		seen_cross_tile_ids = make(map[u32]struct{}, allocator),
		order = make([dynamic]int, allocator),
		text_boxes = make([dynamic]Maybe(mln_engine.Shape), allocator),
		icon_boxes = make([dynamic]Maybe(mln_engine.Shape), allocator),
		line_placer = line_placer_scratch_default(allocator),
	}
}

@(private)
run_destroy :: proc(self: ^Run) {
	symbols_destroy(&self.next)
	maybe_symbols_destroy(&self.prev)
	delete(self.seen_cross_tile_ids)
	delete(self.order)
	delete(self.text_boxes)
	delete(self.icon_boxes)
	line_placer_scratch_destroy(&self.line_placer)
	self^ = {}
}

// A placement placing: what it keeps, and the engine's index, records and
// tested shapes. Stack-built; its pointers are borrowed: valid until the
// participant's hook that made it returns.
@(private)
Placer :: struct {
	index:   ^mln_engine.Collision_Index,
	records: ^[dynamic]mln_engine.Placed_Symbol_Data, // nil: no record is kept.
	tested:  ^[dynamic]mln_engine.Tested_Shape, // nil: no record is kept.
	run:     ^Run,
	view:    ^mln_engine.View,
	ground:  ^mln_engine.Terrain_Elevation, // nil without terrain.
}

// The key of `Symbol_Placement.bucket_states`: a bucket's id and the wrap of
// its tile, as engine keys its states. Always make one as a whole literal: Odin
// compares and hashes its padding.
@(private)
Symbol_Placement_Bucket_State :: mln_engine.Changed_Buckets_Wrapped

// The symbol layer type's participant in placement.
//
// A movable value. Make it with `symbol_placement_default`, and free it with
// `symbol_placement_destroy`.
@(private)
Symbol_Placement :: struct {
	// The frame's symbol layers, in the order they draw: the first
	// `active` of them; the rest keep their allocations.
	layers:                     [dynamic]Symbol_Layer, // Owned.
	active:                     int,
	// The frame's placing layers, bottom to top, as `prepare` got them.
	placing:                    [dynamic]mln_engine.Placing_Layer, // Owned.
	index:                      Cross_Tile_Symbol_Index, // Owned.
	// Per-world-copy mutable placement state, keyed by `(bucket_id, wrap)`.
	bucket_states:              map[Symbol_Placement_Bucket_State]Symbol_Placement_State, // Owned.
	// Reusable set of `(bucket_id, wrap)` keys active in the current frame,
	// used to retain only live entries in `bucket_states`.
	active_bucket_states:       map[Symbol_Placement_Bucket_State]struct{}, // Owned.
	// The instance ids of the buckets in `bucket_states`, those of tiles out of
	// view among them, which the index keeps, so that a tile that comes back
	// isn't indexed again. Where an earlier tile leaves the view, a later one's
	// duplicate of its symbol shows with the next placement, not at once.
	live_bucket_ids:            map[u32]struct{}, // Owned.
	// The buckets the frame's placement places from, topmost layer first.
	buckets:                    [dynamic]Placed_Bucket, // Owned.
	// The buckets the current placement placed from; nil for the empty
	// placement.
	placed:                     Maybe([dynamic]Placed_Bucket), // Owned.
	// What the current placement placed.
	current:                    Symbols, // Owned.
	run:                        Run, // Owned.
	// The cross-tile ids of the symbols a layer's buckets have, as an
	// update goes through them.
	update_seen_cross_tile_ids: map[u32]struct{}, // Owned.
	// What the updates lay the buckets' positions out from: what
	// placement shows, and the view.
	positions_inputs:           Positions_Inputs, // Owned.
	// Scratch buffers for `reproject_line_labels`, reused across buckets and
	// frames.
	line_placer:                Line_Placer_Scratch, // Owned.
	// What the fields, and the layers and states in them, come from.
	allocator:                  runtime.Allocator,
}

// A participant that keeps nothing yet. Its memory is from `allocator`; free it
// with `symbol_placement_destroy`.
@(private, require_results)
symbol_placement_default :: proc(allocator: runtime.Allocator) -> Symbol_Placement {
	return {
		layers = make([dynamic]Symbol_Layer, allocator),
		placing = make([dynamic]mln_engine.Placing_Layer, allocator),
		index = cross_tile_symbol_index_default(allocator),
		bucket_states = make(map[Symbol_Placement_Bucket_State]Symbol_Placement_State, allocator),
		active_bucket_states = make(map[Symbol_Placement_Bucket_State]struct{}, allocator),
		live_bucket_ids = make(map[u32]struct{}, allocator),
		buckets = make([dynamic]Placed_Bucket, allocator),
		current = symbols_default(allocator),
		run = run_default(allocator),
		update_seen_cross_tile_ids = make(map[u32]struct{}, allocator),
		line_placer = line_placer_scratch_default(allocator),
		allocator = allocator,
	}
}

@(private)
symbol_placement_destroy :: proc(self: ^Symbol_Placement) {
	support.destroy_list(&self.layers, symbol_layer_destroy)
	delete(self.placing)
	cross_tile_symbol_index_destroy(&self.index)
	for _, &state in self.bucket_states {
		symbol_placement_state_destroy(&state)
	}
	delete(self.bucket_states)
	delete(self.active_bucket_states)
	delete(self.live_bucket_ids)
	placed_buckets_clear(&self.buckets)
	delete(self.buckets)
	symbol_placement_forget_placed(self)
	symbols_destroy(&self.current)
	run_destroy(&self.run)
	delete(self.update_seen_cross_tile_ids)
	positions_inputs_destroy(&self.positions_inputs)
	line_placer_scratch_destroy(&self.line_placer)
	self^ = {}
}

@(private = "file")
symbol_placement_forget_placed :: proc(self: ^Symbol_Placement) {
	if placed, ok := &self.placed.?; ok {
		placed_buckets_clear(placed)
		delete(placed^)
	}
	self.placed = nil
}

// Forgets what the current placement placed, where it placed anything.
@(private = "file")
symbol_placement_forget_current :: proc(self: ^Symbol_Placement) {
	if len(self.current.placements) != 0 || len(self.current.opacities) != 0 {
		symbols_destroy(&self.current)
		self.current = symbols_default(self.allocator)
	}
}

// Returns the per-world-copy placement state for `(bucket, wrap)`; nil when
// there is none. Borrowed: valid until the participant's states change.
@(private, require_results)
symbol_placement_bucket_state :: proc(
	self: ^Symbol_Placement,
	bucket: mln_engine.Simple_Identity,
	wrap: i16,
) -> ^Symbol_Placement_State {
	return &self.bucket_states[{bucket = bucket, wrap = wrap}]
}

// A layer to collect into, by `key`, of the layer `style`. Borrows `style` and
// takes a reference of its own. The result is borrowed: valid until the next
// call.
@(private, require_results)
symbol_placement_next_layer :: proc(
	self: ^Symbol_Placement,
	key: int,
	style: ^mln_style.Layer_Style(mln_style.Symbol),
) -> ^Symbol_Layer {
	if self.active == len(self.layers) {
		append(
			&self.layers,
			Symbol_Layer {
				key = key,
				style = support.arc_clone(style),
				source_id = support.shared_string_create("", self.allocator),
				placement_data = make([dynamic]Bucket_Placement_Data, self.allocator),
				follower_data = make([dynamic]Bucket_Placement_Data, self.allocator),
				allocator = self.allocator,
			},
		)
	}
	layer := &self.layers[self.active]
	self.active += 1
	layer.key = key
	if layer.style != style {
		support.arc_release(layer.style)
		layer.style = support.arc_clone(style)
	}
	placement_data_clear(&layer.placement_data)
	placement_data_clear(&layer.follower_data)
	layer.reindexed = false
	return layer
}

// Whether the frame's buckets to place match those of the last committed
// placement, without cloning `Bucket_Placement_Data` on non-placement
// frames.
@(private = "file", require_results)
symbol_placement_buckets_unchanged :: proc(
	self: ^Symbol_Placement,
	layers: []mln_engine.Placing_Layer,
	buckets: ^mln_engine.Laid_Buckets,
) -> bool {
	placed := self.placed.? or_return
	next := 0
	#reverse for placing in layers {
		layer := layer_of_key(self.layers[:self.active], placing.key)
		if layer == nil {
			continue
		}
		for &data in layer.placement_data {
			bucket_id := mln_engine.laid_buckets_id(buckets, &data.bucket) or_continue
			if mln_engine.laid_buckets_get(buckets, Symbol_Bucket, &data.bucket) == nil {
				continue
			}
			state := symbol_placement_bucket_state(self, bucket_id, data.tile.id.wrap)
			if state == nil || next >= len(placed) {
				return false
			}
			prev := &placed[next]
			next += 1
			if prev.layer != placing.position ||
			   prev.bucket_id != bucket_id ||
			   prev.instance_id != state.bucket_instance_id ||
			   prev.cross_tile_ids_revision != state.cross_tile_ids_revision ||
			   !bucket_placement_data_equal(&prev.data, &data) {
				return false
			}
		}
	}
	return next == len(placed)
}

// Syncs `self.bucket_states` with the `(bucket_id, wrap)` keys active in
// the current frame. A state out of view stays while its bucket is still in
// `buckets`, unless it is of a world copy more than one away from the active
// ones, so that panning around the world doesn't pile states up. When
// `migrate_wraps` is true (on the globe, where a canonical tile occupies one
// wrap at a time), a departing state is migrated to the tile's new wrap in O(1)
// so its `bucket_instance_id` and cross-tile symbol identities survive
// globe-to-Mercator blending; on flat maps, world copies never inherit state
// across wraps. Without `retain_offscreen`, no state out of view stays.
@(private)
symbol_placement_sync_bucket_states :: proc(
	self: ^Symbol_Placement,
	buckets: ^mln_engine.Laid_Buckets,
	migrate_wraps, retain_offscreen: bool,
) {
	clear(&self.active_bucket_states)
	has_missing := false
	first_wrap, last_wrap := max(i16), min(i16)
	for &layer in self.layers[:self.active] {
		for list in ([2][]Bucket_Placement_Data{layer.placement_data[:], layer.follower_data[:]}) {
			for &data in list {
				bucket_id := mln_engine.laid_buckets_id(buckets, &data.bucket) or_continue
				wrap := data.tile.id.wrap
				key := Symbol_Placement_Bucket_State {
					bucket = bucket_id,
					wrap   = wrap,
				}
				self.active_bucket_states[key] = {}
				first_wrap, last_wrap = min(first_wrap, wrap), max(last_wrap, wrap)
				if state, ok := &self.bucket_states[key]; ok {
					state.bucket_key = data.bucket
				} else {
					has_missing = true
				}
			}
		}
	}
	if first_wrap > last_wrap {
		first_wrap, last_wrap = 0, 0
	}
	first_wrap, last_wrap = intrinsics.saturating_sub(first_wrap, 1), intrinsics.saturating_add(last_wrap, 1)
	// The keys come first: a map must not change while it is iterated.
	dropped := make([dynamic]Symbol_Placement_Bucket_State, context.temp_allocator)
	for key, &state in self.bucket_states {
		if key in self.active_bucket_states {
			continue
		}
		if retain_offscreen && first_wrap <= key.wrap && key.wrap <= last_wrap {
			if bucket, known := &state.bucket_key.?; known {
				if id, laid := mln_engine.laid_buckets_id(buckets, bucket); laid && id == key.bucket {
					continue
				}
			}
		}
		append(&dropped, key)
	}
	for key in dropped {
		_, state := delete_key(&self.bucket_states, key)
		symbol_placement_state_destroy(&state)
	}
	if !has_missing {
		return
	}
	for &layer in self.layers[:self.active] {
		for list in ([2][]Bucket_Placement_Data{layer.placement_data[:], layer.follower_data[:]}) {
			for &data in list {
				bucket_id := mln_engine.laid_buckets_id(buckets, &data.bucket) or_continue
				key := Symbol_Placement_Bucket_State {
					bucket = bucket_id,
					wrap   = data.tile.id.wrap,
				}
				if key in self.bucket_states {
					continue
				}
				if migrate_wraps {
					// The bucket's state in a wrap out of view, the one
					// closest to 0.
					departing, found := key, false
					for wrap in first_wrap ..= last_wrap {
						other := Symbol_Placement_Bucket_State {
							bucket = bucket_id,
							wrap   = wrap,
						}
						if (!found || abs(wrap) < abs(departing.wrap)) &&
						   other in self.bucket_states &&
						   other not_in self.active_bucket_states {
							departing, found = other, true
						}
					}
					if found {
						_, state := delete_key(&self.bucket_states, departing)
						state.bucket_key = data.bucket
						self.bucket_states[key] = state
						continue
					}
				}
				if bucket := mln_engine.laid_buckets_get(buckets, Symbol_Bucket, &data.bucket); bucket != nil {
					state := symbol_placement_state_make(bucket, self.allocator)
					state.bucket_key = data.bucket
					self.bucket_states[key] = state
				}
			}
		}
	}
}

// Lists in `live_bucket_ids` the numbers of the buckets that have a state.
@(private = "file")
symbol_placement_collect_live_ids :: proc(self: ^Symbol_Placement) {
	clear(&self.live_bucket_ids)
	for _, state in self.bucket_states {
		if state.bucket_instance_id != 0 {
			self.live_bucket_ids[state.bucket_instance_id] = {}
		}
	}
}

// The buckets placement places from: of `self.placing`, bottom to top,
// those of `buckets`, topmost layer first.
@(private = "file")
symbol_placement_collect_buckets :: proc(self: ^Symbol_Placement, buckets: ^mln_engine.Laid_Buckets) {
	placed_buckets_clear(&self.buckets)
	#reverse for placing in self.placing {
		layer := layer_of_key(self.layers[:self.active], placing.key)
		if layer == nil {
			continue
		}
		for &data in layer.placement_data {
			bucket_id := mln_engine.laid_buckets_id(buckets, &data.bucket) or_continue
			state := symbol_placement_bucket_state(self, bucket_id, data.tile.id.wrap)
			if state == nil {
				continue
			}
			append(
				&self.buckets,
				Placed_Bucket {
					layer = placing.position,
					bucket_id = bucket_id,
					instance_id = state.bucket_instance_id,
					cross_tile_ids_revision = state.cross_tile_ids_revision,
					data = bucket_placement_data_clone(&data),
				},
			)
		}
	}
}

// The buckets placement places of the layer at `position`: a view of
// `buckets`.
@(private, require_results)
symbol_placement_layer_buckets :: proc(buckets: []Placed_Bucket, position: int) -> []Placed_Bucket {
	// The layers go up.
	start, _ := support.binary_search_by(
		buckets,
		position,
		proc(bucket: Placed_Bucket, position: int) -> slice.Ordering {
			return .Less if bucket.layer < position else .Greater
		},
	)
	end, _ := support.binary_search_by(
		buckets,
		position,
		proc(bucket: Placed_Bucket, position: int) -> slice.Ordering {
			return .Less if bucket.layer <= position else .Greater
		},
	)
	return buckets[start:end]
}

// Splits the participant into what a placement reads and what it
// changes, with the engine's `cx`. All it returns is borrowed: valid until the
// hook that has `cx` returns.
@(private = "file", require_results)
symbol_placement_placer :: proc(
	self: ^Symbol_Placement,
	cx: ^mln_engine.Place_Cx,
) -> (
	placer: Placer,
	buckets: []Placed_Bucket,
	bucket_states: ^map[Symbol_Placement_Bucket_State]Symbol_Placement_State,
) {
	placer = {
		index   = cx.index,
		records = cx.records,
		tested  = cx.tested,
		run     = &self.run,
		view    = cx.view,
		ground  = cx.ground,
	}
	return placer, self.buckets[:], &self.bucket_states
}

// What the symbol layer draws of a tile.
@(private = "file")
Input :: mln_engine.Features(Symbol_Layout, mln_style.Symbol, Symbol_Bucket)

// The type of `symbol_placement_type`, whose parameters after the participant
// are its layer type's.
@(private = "file")
Symbol_Placement_Table :: mln_engine.Placement_Type(
	Symbol_Placement,
	Render_Symbol_Layer,
	mln_style.Symbol,
	Input,
	Symbol_Tile,
)

// The symbol layers' placement type. Not written after start.
@(private)
symbol_placement_type := Symbol_Placement_Table {
	layer            = &render_symbol_layer_type,
	default          = symbol_placement_default,
	destroy          = symbol_placement_destroy,
	collect          = symbol_placement_collect,
	begin_frame      = symbol_placement_begin_frame,
	prepare          = symbol_placement_prepare,
	begin            = symbol_placement_begin,
	place_crossing   = symbol_placement_place_crossing,
	place            = symbol_placement_place,
	commit           = symbol_placement_commit,
	update           = symbol_placement_update,
	forget_buckets   = symbol_placement_forget_buckets,
	forget_placement = symbol_placement_forget_placement,
	clear_offscreen  = symbol_placement_clear_offscreen,
	handle_wrap_jump = symbol_placement_handle_wrap_jump,
}

@(private = "file")
symbol_placement_collect :: proc(
	self: ^Symbol_Placement,
	layer: ^mln_engine.Collect_Cx(mln_style.Symbol),
	tiles: []mln_engine.Frame_Tile(Input),
) -> bool {
	source := layer.source.? or_return
	text_translate, icon_translate := symbol_translates(layer.values)
	symbol_layer := symbol_placement_next_layer(self, layer.key, layer.values.style)
	for tile in tiles {
		bucket := tile.data.? or_continue
		render_tile := tile.tile
		key := mln_engine.Bucket_Key {
			source = source,
			tile   = mln_engine.render_tile_data_id(render_tile),
			slot   = render_tile.slot,
			bucket = bucket.bucket_index,
		}
		placed_tile := mln_engine.placed_tile_make(render_tile)
		symbol_layer_add_bucket(
			symbol_layer,
			layer.values,
			&placed_tile,
			key,
			bucket.bucket,
			bucket.contents.result.feature_index,
			text_translate,
			icon_translate,
		)
	}
	return len(symbol_layer.placement_data) != 0
}

@(private)
symbol_placement_begin_frame :: proc(self: ^Symbol_Placement) {
	self.active = 0
}

// Whether `layer` places a bucket whose opacities are of another placement than
// `placement`.
@(private = "file", require_results)
symbol_placement_has_stale_opacities :: proc(
	self: ^Symbol_Placement,
	layer: ^Symbol_Layer,
	buckets: ^mln_engine.Laid_Buckets,
	placement: u64,
) -> bool {
	for &data in layer.placement_data {
		if range, ok := data.sort_key_range.?; ok && range.start != 0 {
			continue
		}
		id := mln_engine.laid_buckets_id(buckets, &data.bucket) or_continue
		state := symbol_placement_bucket_state(self, id, data.tile.id.wrap)
		if state != nil && state.opacities_placement != placement {
			return true
		}
	}
	return false
}

@(private)
symbol_placement_prepare :: proc(
	self: ^Symbol_Placement,
	layers: []mln_engine.Placing_Layer,
	cx: ^mln_engine.Placement_Prepare_Cx,
) -> mln_engine.Prepared {
	// The layers the frame didn't collect let go of what they held, the
	// tiles' feature indexes among it, and keep their allocations.
	for &layer in self.layers[self.active:] {
		placement_data_clear(&layer.placement_data)
		placement_data_clear(&layer.follower_data)
	}
	clear(&self.placing)
	append(&self.placing, ..layers)

	symbol_placement_sync_bucket_states(
		self,
		cx.buckets,
		mln_engine.view_is_globe(cx.view),
		retain_offscreen = cx.mode == .Continuous,
	)
	symbol_placement_collect_live_ids(self)

	added := false
	#reverse for placing in layers {
		layer := layer_of_key(self.layers[:self.active], placing.key)
		if layer == nil {
			continue
		}
		result := cross_tile_symbol_index_index_layer(
			&self.index,
			layer.style.id,
			layer.placement_data[:],
			cx.view,
			cx.ground,
			cx.buckets,
			&self.bucket_states,
			&self.live_bucket_ids,
		)
		layer.reindexed = result.buckets_added || result.buckets_removed
		added |= result.buckets_added
		// On a flat view, a tile that comes back from an older placement is
		// worth placing sooner too, so that its labels show promptly.
		added =
			added ||
			mln_engine.view_pitch(cx.view) == 0.0 &&
				symbol_placement_has_stale_opacities(self, layer, cx.buckets, self.positions_inputs.placement)
	}
	return {added = added, changed = !symbol_placement_buckets_unchanged(self, layers, cx.buckets)}
}

@(private = "file")
symbol_placement_begin :: proc(self: ^Symbol_Placement, cx: ^mln_engine.Place_Cx) {
	#reverse for placing in self.placing {
		layer := layer_of_key(self.layers[:self.active], placing.key)
		if layer == nil {
			continue
		}
		cross_tile_symbol_index_update_layer_viewports(
			&self.index,
			layer.style.id,
			layer.placement_data[:],
			cx.view,
			cx.ground,
			cx.buckets,
			&self.bucket_states,
		)
	}
	symbol_placement_collect_buckets(self, cx.buckets)
	current := self.current
	self.current = symbols_default(self.allocator)
	run := &self.run
	symbols_clear(&run.next)
	maybe_symbols_destroy(&run.prev)
	if cx.mode == .Continuous {
		run.prev = current
	} else {
		symbols_destroy(&current)
	}
	run.placement_zoom = f32(mln_engine.view_zoom(cx.view))
	run.pitch_factor = f32(
		math.cos(mln_engine.view_pitch(cx.view)) * mln_engine.view_camera_to_center_distance(cx.view),
	)
	run.tile = nil
	if cx.mode == .Tile {
		run.tile = Tile_Placement_State{}
	}
	clear(&run.seen_cross_tile_ids)
}

@(private = "file")
symbol_placement_place_crossing :: proc(
	self: ^Symbol_Placement,
	layers: []mln_engine.Placing_Layer,
	cx: ^mln_engine.Place_Cx,
) {
	store := cx.buckets
	placer, buckets, bucket_states := symbol_placement_placer(self, cx)
	placer_place_crossing(&placer, layers, buckets, bucket_states, store)
}

@(private = "file")
symbol_placement_place :: proc(self: ^Symbol_Placement, layer: ^mln_engine.Placing_Layer, cx: ^mln_engine.Place_Cx) {
	store := cx.buckets
	placer, buckets, bucket_states := symbol_placement_placer(self, cx)
	// A symbol shows once per layer, and in tile mode once.
	tile_mode := placer.run.tile != nil
	seen_cross_tile_ids := placer.run.seen_cross_tile_ids
	placer.run.seen_cross_tile_ids = {}
	if !tile_mode {
		clear(&seen_cross_tile_ids)
	}
	for &placed in symbol_placement_layer_buckets(buckets, layer.position) {
		bucket := mln_engine.laid_buckets_get(store, Symbol_Bucket, &placed.data.bucket)
		if bucket == nil {
			continue
		}
		state := (&bucket_states[{bucket = placed.bucket_id, wrap = placed.data.tile.id.wrap}]) or_continue
		ctx := placer_context(&placer, &placed.data, bucket, state, layer.group, self.allocator)
		defer placement_context_destroy(&ctx)
		placer_place_bucket(&placer, &ctx, &seen_cross_tile_ids)
	}
	placer.run.seen_cross_tile_ids = seen_cross_tile_ids
}

// Keeps how the labels along lines of `prev` last read, for those whose text or
// icon still shows.
@(private = "file")
symbols_keep_line_orientations :: proc(self: ^Symbols, prev: ^Symbols) {
	for id, orientation in prev.text_line_orientations {
		if opacity, ok := &self.opacities[id]; ok && !mln_engine.opacity_state_is_hidden(opacity.text) {
			self.text_line_orientations[id] = orientation
		}
	}
	for id, orientation in prev.icon_line_orientations {
		if opacity, ok := &self.opacities[id]; ok && !mln_engine.opacity_state_is_hidden(opacity.icon) {
			self.icon_line_orientations[id] = orientation
		}
	}
}

@(private = "file")
symbol_placement_commit :: proc(self: ^Symbol_Placement, cx: ^mln_engine.Commit_Cx) -> mln_engine.Placed {
	run := &self.run
	next := run.next
	run.next = symbols_default(self.allocator)
	prev, has_prev := run.prev.?
	run.prev = nil
	placed: mln_engine.Placed
	if has_prev && cx.mode == .Continuous {
		placed = symbols_continuous_commit(&next, &prev, cx.fade)
		symbols_keep_line_orientations(&next, &prev)
		// The next placement fills what this one replaced.
		symbols_clear(&prev)
		symbols_destroy(&run.next)
		run.next = prev
	} else {
		symbols_destroy(&prev)
		symbols_static_commit(&next)
		placed = mln_engine.PLACED_DEFAULT
	}
	symbols_destroy(&self.current)
	self.current = next
	for &placed_bucket in self.buckets {
		bucket := mln_engine.laid_buckets_get(cx.buckets, Symbol_Bucket, &placed_bucket.data.bucket)
		if bucket != nil {
			just_reloaded_clear(&bucket.just_reloaded)
		}
	}
	replaced := self.placed.? or_else make([dynamic]Placed_Bucket, self.allocator)
	self.placed = self.buckets
	self.buckets = replaced
	placed_buckets_clear(&self.buckets)
	if cx.mode == .Continuous {
		cross_tile_symbol_index_retain_layers(&self.index, proc(id: string, self: ^Symbol_Placement) -> bool {
				for placing in self.placing {
					for &layer in self.layers[:self.active] {
						if layer.key == placing.key && layer.style.id == id {
							return true
						}
					}
				}
				return false
			}, self)
	}
	return placed
}

// Adds the images of `bucket` that can change in place, and that `symbols` shows in
// the viewport, to `visible`.
@(private = "file")
note_visible_images :: proc(
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	symbols: ^Symbols,
	visible: ^mln_engine.Image_Names,
) {
	for image in bucket.symbol_instance_pools.images {
		if image.name in visible || image.symbol < 0 || image.symbol >= len(state.cross_tile_ids) {
			continue
		}
		id := state.cross_tile_ids[image.symbol]
		opacity := (&symbols.opacities[id]) or_continue
		placement := symbols.placements[id]
		shows: bool
		if image.inline {
			shows = !mln_engine.opacity_state_is_hidden(opacity.text) && !placement.text_offscreen
		} else {
			shows = !mln_engine.opacity_state_is_hidden(opacity.icon) && !placement.icon_offscreen
		}
		if shows {
			mln_engine.image_names_add(visible, image.name)
		}
	}
}

@(private = "file")
symbol_placement_update :: proc(self: ^Symbol_Placement, cx: ^mln_engine.Placement_Update_Cx) {
	ground_id: Maybe(u64)
	if cx.ground != nil {
		ground_id = cx.ground.id
	}
	stamps := positions_inputs_update(&self.positions_inputs, cx.placed, cx.view, ground_id)
	shown := Shown {
		continuous  = cx.mode == .Continuous,
		symbols     = &self.current,
		ground      = cx.ground,
		stamps      = stamps,
		line_placer = &self.line_placer,
	}
	layers := self.layers[:self.active]
	seen_cross_tile_ids := &self.update_seen_cross_tile_ids
	// The buckets of the layers that place, topmost first, then the
	// positions of the layers that draw buckets other layers place.
	#reverse for placing in self.placing {
		layer := layer_of_key(layers, placing.key)
		if layer == nil {
			continue
		}
		update_opacities :=
			cx.placed ||
			(cx.mode == .Continuous && layer.reindexed) ||
			symbol_placement_has_stale_opacities(self, layer, cx.buckets, stamps.placement)
		any_just_reloaded := false
		if update_opacities {
			for &data in layer.placement_data {
				if bucket := mln_engine.laid_buckets_get(cx.buckets, Symbol_Bucket, &data.bucket); bucket != nil {
					any_just_reloaded ||= just_reloaded_get(&bucket.just_reloaded)
				}
			}
		}
		clear(seen_cross_tile_ids)
		// The tiles in use claim their cross tile ids before those held for their
		// fade, which `.By_Y` sorts first when the map zooms out.
		for held in ([2]bool{false, true}) {
			for &data in layer.placement_data {
				if data.tile.hold_for_fade != held {
					continue
				}
				// A bucket split by sort key updates once, from its first range.
				if range, ok := data.sort_key_range.?; ok && range.start != 0 {
					continue
				}
				id := mln_engine.laid_buckets_id(cx.buckets, &data.bucket) or_continue
				bucket := mln_engine.laid_buckets_get(cx.buckets, Symbol_Bucket, &data.bucket)
				if bucket == nil {
					continue
				}
				wrap := data.tile.id.wrap
				state := symbol_placement_bucket_state(self, id, wrap)
				if state == nil {
					continue
				}
				changes: mln_engine.Bucket_Changes
				if update_opacities {
					changes = shown_update_bucket_opacities(
						&shown,
						bucket,
						state,
						just_reloaded_get(&bucket.just_reloaded),
						any_just_reloaded,
						cx.placed,
						cx.view,
						&data,
						seen_cross_tile_ids,
					)
				}
				note_visible_images(bucket, state, &self.current, cx.visible_images)
				changes.dynamic_ = shown_update_bucket_positions(
					&shown,
					bucket,
					state,
					cx.view,
					&data.tile,
					&data.text_translate,
					&data.icon_translate,
					nil,
				)
				mln_engine.changed_buckets_mark_wrap(cx.changed, id, wrap, changes)
				if update_opacities {
					mln_engine.collision_index_set_query_order(
						cx.index,
						state.bucket_instance_id,
						state.feature_sort_order,
					)
				}
			}
		}
	}
	for &layer in layers {
		for &data in layer.follower_data {
			id := mln_engine.laid_buckets_id(cx.buckets, &data.bucket) or_continue
			bucket := mln_engine.laid_buckets_get(cx.buckets, Symbol_Bucket, &data.bucket)
			if bucket == nil {
				continue
			}
			wrap := data.tile.id.wrap
			state := symbol_placement_bucket_state(self, id, wrap)
			if state == nil {
				continue
			}
			if shown_update_bucket_positions(
				&shown,
				bucket,
				state,
				cx.view,
				&data.tile,
				&data.text_translate,
				&data.icon_translate,
				layer.style.id,
			) {
				mln_engine.changed_buckets_mark_wrap(cx.changed, id, wrap, {dynamic_ = true})
			}
		}
	}
}

@(private = "file")
symbol_placement_forget_buckets :: proc(self: ^Symbol_Placement) {
	cross_tile_symbol_index_reset(&self.index)
	positions_inputs_forget_placement(&self.positions_inputs)
}

@(private = "file")
symbol_placement_forget_placement :: proc(self: ^Symbol_Placement) {
	symbol_placement_forget_placed(self)
	for _, &state in self.bucket_states {
		symbol_placement_state_destroy(&state)
	}
	clear(&self.bucket_states)
	clear(&self.active_bucket_states)
	clear(&self.live_bucket_ids)
	positions_inputs_forget_placement(&self.positions_inputs)
	symbol_placement_forget_current(self)
}

// Drops the states of the buckets that the last frame didn't draw, and what the
// cross-tile index has of them.
@(private)
symbol_placement_clear_offscreen :: proc(self: ^Symbol_Placement) {
	// The keys come first: a map must not change while it is iterated.
	dropped := make([dynamic]Symbol_Placement_Bucket_State, context.temp_allocator)
	for key in self.bucket_states {
		if key not_in self.active_bucket_states {
			append(&dropped, key)
		}
	}
	for key in dropped {
		_, state := delete_key(&self.bucket_states, key)
		symbol_placement_state_destroy(&state)
	}
	symbol_placement_collect_live_ids(self)
	cross_tile_symbol_index_remove_stale_buckets(&self.index, &self.live_bucket_ids)
}

@(private)
symbol_placement_handle_wrap_jump :: proc(self: ^Symbol_Placement, wrap_delta: i16) {
	cross_tile_symbol_index_handle_wrap_jump(&self.index, wrap_delta)
	old := self.bucket_states
	defer delete(old)
	self.bucket_states = make(map[Symbol_Placement_Bucket_State]Symbol_Placement_State, self.allocator)
	// A map grows at three quarters full.
	reserve(&self.bucket_states, len(old) + len(old) / 3 + 1)
	for key, state in old {
		self.bucket_states[{bucket = key.bucket, wrap = key.wrap + wrap_delta}] = state
	}
	old_active := self.active_bucket_states
	defer delete(old_active)
	self.active_bucket_states = make(map[Symbol_Placement_Bucket_State]struct{}, self.allocator)
	for key in old_active {
		self.active_bucket_states[{bucket = key.bucket, wrap = key.wrap + wrap_delta}] = {}
	}
}

// The context for placing `bucket`, `data`'s bucket, whose layer's
// shapes are in `group`. Borrows its arguments. Returns memory from
// `allocator`; free it with `placement_context_destroy`.
@(private, require_results)
placer_context :: proc(
	self: ^Placer,
	data: ^Bucket_Placement_Data,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	group: mln_engine.Collision_Group,
	allocator := context.allocator,
) -> Placement_Context {
	tile_borders, avoid_edges := placer_tile_borders(self, bucket, &data.tile.matrix_)
	options := Bucket_Options {
		just_reloaded   = just_reloaded_get(&bucket.just_reloaded),
		collision_group = group,
		tile_borders    = tile_borders,
		avoid_edges     = avoid_edges,
		pitch_factor    = self.run.pitch_factor,
		records_shapes  = self.tested != nil,
	}
	return placement_context_make(
		data,
		bucket,
		state,
		self.view,
		self.ground,
		self.run.placement_zoom,
		options,
		allocator,
	)
}

// Places the symbols of `ctx`'s bucket that no bucket of their layer
// placed before, by `seen_cross_tile_ids`.
@(private = "file")
placer_place_bucket :: proc(self: ^Placer, ctx: ^Placement_Context, seen_cross_tile_ids: ^map[u32]struct{}) {
	symbols := ctx.bucket.symbol_instances[:]
	order := self.run.order
	self.run.order = {}
	placer_placement_order(self, ctx, &order)
	for index in order {
		if index < 0 || index >= len(symbols) {
			continue
		}
		symbol := &symbols[index]
		cross_tile_id := symbol_placement_state_cross_tile_id(ctx.state, index)
		if cross_tile_id != 0 && cross_tile_id in seen_cross_tile_ids {
			continue
		}
		placer_place_symbol(self, index, symbol, ctx)
		// A symbol of a tile held to fade out doesn't keep the tile that
		// replaces it from placing the symbol.
		if cross_tile_id != 0 && !ctx.data.tile.hold_for_fade {
			seen_cross_tile_ids[cross_tile_id] = {}
		}
	}
	self.run.order = order

	// Queries read the bucket's features for as long as the placement
	// shows its symbols.
	record := ctx.state.bucket_instance_id
	if !mln_engine.collision_index_retains(self.index, record) {
		mln_engine.collision_index_retain(
			self.index,
			record,
			{
				bucket_instance_id = record,
				feature_index = support.arc_clone(ctx.data.feature_index),
				tile_id = ctx.data.tile.overscaled_id,
				source = ctx.data.bucket.source,
			},
		)
	}
}

// Puts the indices of the symbols of `ctx`'s bucket in `order`, in the
// order to place them. In a tilted view, those shown before go first,
// then the new ones, then those hidden before.
@(private = "file")
placer_placement_order :: proc(self: ^Placer, ctx: ^Placement_Context, order: ^[dynamic]int) {
	placement_context_bucket_symbols_into(ctx, order)
	prev, ok := &self.run.prev.?
	if !ok || mln_engine.view_pitch(ctx.view) == 0.0 {
		return
	}
	Rank_Env :: struct {
		prev:  ^Symbols,
		state: ^Symbol_Placement_State,
	}
	env := Rank_Env{prev, ctx.state}
	mln_style.sort_indices_by(order[:], proc(a, b: int, captures: ^Rank_Env) -> slice.Ordering {
			rank :: proc(captures: ^Rank_Env, i: int) -> int {
				placement := symbols_symbol_placement(
					captures.prev,
					symbol_placement_state_cross_tile_id(captures.state, i),
				)
				switch {
				case placement == nil:
					return 1
				case joint_placement_placed(placement^):
					return 0
				}
				return 2
			}
			return slice.cmp(rank(captures, a), rank(captures, b))
		}, &env)
}

// What the benchmarks run of the participant (bench.odin).
when FEATURE_BENCH {
	// The layer `style`, by `key`, with no buckets yet. Takes ownership of the
	// reference `style`. Returns memory from `allocator`; free it with
	// `symbol_layer_destroy`.
	@(private, require_results)
	symbol_layer_make :: proc(
		key: int,
		style: ^mln_style.Layer_Style(mln_style.Symbol),
		allocator := context.allocator,
	) -> Symbol_Layer {
		return {
			key = key,
			style = style,
			source_id = support.shared_string_create("", allocator),
			placement_data = make([dynamic]Bucket_Placement_Data, allocator),
			follower_data = make([dynamic]Bucket_Placement_Data, allocator),
			allocator = allocator,
		}
	}

	// Whether the layer places or draws no bucket.
	@(private, require_results)
	symbol_layer_is_empty :: proc(self: ^Symbol_Layer) -> bool {
		return len(self.placement_data) == 0 && len(self.follower_data) == 0
	}

	// Whether the layer places a bucket.
	@(private, require_results)
	symbol_layer_places :: proc(self: ^Symbol_Layer) -> bool {
		return len(self.placement_data) != 0
	}

	// The layer by its key and its style, as placement orders it. `style` is a
	// new strong reference; release it with
	// `mln_style.erased_layer_style_release`.
	@(private, require_results)
	symbol_layer_placing :: proc(self: ^Symbol_Layer) -> (key: int, style: ^mln_style.Erased_Layer_Style) {
		return self.key, mln_style.erased_layer_style_retain(&self.style.erased_layer_style)
	}

	// The participant of the frame's `layers`, collected. Takes ownership of
	// `layers`. The rest of its memory is from `allocator`; free it with
	// `symbol_placement_destroy`.
	@(private, require_results)
	symbol_placement_with_layers :: proc(
		layers: [dynamic]Symbol_Layer,
		allocator := context.allocator,
	) -> Symbol_Placement {
		self := symbol_placement_default(allocator)
		delete(self.layers)
		self.active = len(layers)
		self.layers = layers
		return self
	}

	// Indexes all collected layers into `index`, syncing per-wrap placement
	// states first. Returns how many layers added a bucket.
	@(private)
	symbol_placement_index_with :: proc(
		self: ^Symbol_Placement,
		index: ^Cross_Tile_Symbol_Index,
		view: ^mln_engine.View,
		buckets: ^mln_engine.Laid_Buckets,
	) -> int {
		symbol_placement_sync_bucket_states(self, buckets, mln_engine.view_is_globe(view), true)
		added := 0
		#reverse for &layer in self.layers[:self.active] {
			result := cross_tile_symbol_index_index_layer(
				index,
				layer.style.id,
				layer.placement_data[:],
				view,
				nil,
				buckets,
				&self.bucket_states,
				nil,
			)
			if result.buckets_added {
				added += 1
			}
		}
		return added
	}

	// How many symbols the current placement shows.
	@(private, require_results)
	symbol_placement_shown :: proc(self: ^Symbol_Placement) -> int {
		count := 0
		for _, placement in self.current.placements {
			if joint_placement_placed(placement) {
				count += 1
			}
		}
		return count
	}

	// Readies a placement of `layers` of `buckets` after one that placed
	// nothing, as `prepare` does once the cross-tile index gave the
	// symbols their ids. Preserves indexed `bucket_states`.
	@(private)
	symbol_placement_prepare_alone :: proc(
		self: ^Symbol_Placement,
		layers: []mln_engine.Placing_Layer,
		buckets: ^mln_engine.Laid_Buckets,
	) {
		symbol_placement_forget_placed(self)
		positions_inputs_forget_placement(&self.positions_inputs)
		symbol_placement_forget_current(self)
		clear(&self.placing)
		append(&self.placing, ..layers)
		symbol_placement_sync_bucket_states(self, buckets, false, true)
		symbol_placement_collect_buckets(self, buckets)
	}
}
