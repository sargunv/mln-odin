package mln_builtins

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Per-world-copy mutable placement state for a canonical `Symbol_Bucket`,
// owned by `Symbol_Placement` and keyed by `(bucket_id, wrap)`.

// The hooks of a map keyed by the ids of layers, which it owns.
@(private = "file")
destroy_layer_id :: proc(key: ^string) {
	delete(key^)
}

@(private = "file")
clone_layer_id :: proc(key: ^string, allocator: runtime.Allocator) -> string {
	return strings.clone(key^, allocator)
}

@(private = "file", require_results)
maybe_indexes_clone :: proc(indexes: Maybe([dynamic]u16), allocator: runtime.Allocator) -> Maybe([dynamic]u16) {
	list, ok := indexes.?
	if !ok {
		return nil
	}
	return slice.clone_to_dynamic(list[:], allocator)
}

// The list in `slot`, which gets an empty one if it has none. Borrowed: valid
// while `slot` is.
@(private = "file", require_results)
sorted_indexes_or_insert :: proc(slot: ^Maybe([dynamic]u16), allocator: runtime.Allocator) -> ^[dynamic]u16 {
	if slot^ == nil {
		slot^ = make([dynamic]u16, allocator)
	}
	indexes, _ := &slot.?
	return indexes
}

// Mutable render-thread placement state for one of a bucket's buffers
// (`text`, `icon`, or `sdf_icon`) in a single world copy.
//
// Make it with `buffer_placement_state_make`, not as the zero value. Free it
// with `buffer_placement_state_destroy`.
@(private)
Buffer_Placement_State :: struct {
	// Dynamic layout vertices for the leader layer; empty until placement lays
	// them out.
	dynamic_attribute_data:       [dynamic]Symbol_Dynamic_Layout_Vertex, // Owned.
	// Positions for each follower layer that shares the bucket at another
	// translation than its leader's. Owned, with its ids.
	layer_dynamic_attribute_data: mln_style.Sorted_Map(string, [dynamic]Symbol_Dynamic_Layout_Vertex),
	// Per-vertex opacity values written by placement; empty until the first
	// opacity update.
	opacity_attribute_data:       [dynamic]Symbol_Opacity_Vertex, // Owned.
	// Per-vertex heights above sea level, in meters, where symbols stand on
	// terrain ground; empty otherwise.
	elevation_attribute_data:     [dynamic]f32, // Owned.
	// Per-placed-symbol hidden flag (parallel to `Buffer.placed_symbols`).
	hidden:                       [dynamic]bool, // Owned.
	// Cross-tile ids by glyph run for line labels that can turn over; 0 for
	// one that doesn't show.
	line_ids:                     [dynamic]u32, // Owned.
	// Whether every placed symbol in this buffer was hidden on the last
	// opacity update.
	all_hidden:                   bool,
	// The indices of the placed symbols that aren't hidden, in order, which the
	// opacity updates list for labels along lines, so that laying them out
	// skips the others.
	visible_runs:                 [dynamic]u32, // Owned.
	// Whether the leader's last layout of labels along lines left none of them
	// on screen, and each follower's that has positions of its own.
	all_clipped:                  bool,
	layer_all_clipped:            mln_style.Sorted_Map(string, bool), // Owned, with its ids.
	// Sorted indices for non-map-aligned triangles when `sort_features_by_y`
	// has sorted this world copy.
	sorted_indexes:               Maybe([dynamic]u16), // Owned.
	// Sorted indices for map-aligned triangles when `sort_features_by_y` has
	// sorted this world copy.
	sorted_map_indexes:           Maybe([dynamic]u16), // Owned.
	// What all of these are from.
	allocator:                    runtime.Allocator,
}

// Returns memory from `allocator`; free it with
// `buffer_placement_state_destroy`.
@(private, require_results)
buffer_placement_state_clone :: proc(
	self: ^Buffer_Placement_State,
	allocator := context.allocator,
) -> Buffer_Placement_State {
	return {
		dynamic_attribute_data = slice.clone_to_dynamic(self.dynamic_attribute_data[:], allocator),
		layer_dynamic_attribute_data = mln_style.sorted_map_clone(
			&self.layer_dynamic_attribute_data,
			clone_layer_id,
			proc(
				value: ^[dynamic]Symbol_Dynamic_Layout_Vertex,
				allocator: runtime.Allocator,
			) -> [dynamic]Symbol_Dynamic_Layout_Vertex {
				return slice.clone_to_dynamic(value[:], allocator)
			},
			allocator,
		),
		opacity_attribute_data = slice.clone_to_dynamic(self.opacity_attribute_data[:], allocator),
		elevation_attribute_data = slice.clone_to_dynamic(self.elevation_attribute_data[:], allocator),
		hidden = slice.clone_to_dynamic(self.hidden[:], allocator),
		line_ids = slice.clone_to_dynamic(self.line_ids[:], allocator),
		all_hidden = self.all_hidden,
		visible_runs = slice.clone_to_dynamic(self.visible_runs[:], allocator),
		all_clipped = self.all_clipped,
		layer_all_clipped = mln_style.sorted_map_clone(&self.layer_all_clipped, clone_layer_id, nil, allocator),
		sorted_indexes = maybe_indexes_clone(self.sorted_indexes, allocator),
		sorted_map_indexes = maybe_indexes_clone(self.sorted_map_indexes, allocator),
		allocator = allocator,
	}
}

@(private)
buffer_placement_state_destroy :: proc(self: ^Buffer_Placement_State) {
	delete(self.dynamic_attribute_data)
	mln_style.sorted_map_destroy(&self.layer_dynamic_attribute_data)
	delete(self.opacity_attribute_data)
	delete(self.elevation_attribute_data)
	delete(self.hidden)
	delete(self.line_ids)
	delete(self.visible_runs)
	mln_style.sorted_map_destroy(&self.layer_all_clipped)
	if indexes, ok := self.sorted_indexes.?; ok {
		delete(indexes)
	}
	if indexes, ok := self.sorted_map_indexes.?; ok {
		delete(indexes)
	}
	self^ = {}
}

// The state of a buffer of `placed_symbols_len` placed symbols, none hidden.
// Returns memory from `allocator`; free it with
// `buffer_placement_state_destroy`.
@(private, require_results)
buffer_placement_state_make :: proc(
	placed_symbols_len: int,
	allocator := context.allocator,
) -> Buffer_Placement_State {
	return {
		dynamic_attribute_data = make([dynamic]Symbol_Dynamic_Layout_Vertex, allocator),
		layer_dynamic_attribute_data = mln_style.sorted_map_make(
			string,
			[dynamic]Symbol_Dynamic_Layout_Vertex,
			destroy_layer_id,
			proc(value: ^[dynamic]Symbol_Dynamic_Layout_Vertex) {delete(value^)},
			nil,
			allocator,
		),
		opacity_attribute_data = make([dynamic]Symbol_Opacity_Vertex, allocator),
		elevation_attribute_data = make([dynamic]f32, allocator),
		hidden = make([dynamic]bool, placed_symbols_len, allocator),
		line_ids = make([dynamic]u32, allocator),
		visible_runs = make([dynamic]u32, allocator),
		layer_all_clipped = mln_style.sorted_map_make(string, bool, destroy_layer_id, nil, nil, allocator),
		allocator = allocator,
	}
}

// The positions of the leader (`layer_id` nil), or of the follower, which gets
// an empty list if it has none. Borrowed: valid until `self` next changes.
@(private, require_results)
buffer_placement_state_positions :: proc(
	self: ^Buffer_Placement_State,
	layer_id: Maybe(string),
) -> ^[dynamic]Symbol_Dynamic_Layout_Vertex {
	id, ok := layer_id.?
	if !ok {
		return &self.dynamic_attribute_data
	}
	return mln_style.sorted_map_get_or_insert_with(
		&self.layer_dynamic_attribute_data,
		id,
		proc(data: ^runtime.Allocator) -> [dynamic]Symbol_Dynamic_Layout_Vertex {
			return make([dynamic]Symbol_Dynamic_Layout_Vertex, data^)
		},
		&self.allocator,
	)
}

// Notes whether the last layout of the leader's labels along lines (`layer_id`
// nil), or of the follower's, left none on screen. Copies `layer_id`.
@(private)
buffer_placement_state_set_all_clipped :: proc(self: ^Buffer_Placement_State, layer_id: Maybe(string), clipped: bool) {
	id, ok := layer_id.?
	if !ok {
		self.all_clipped = clipped
		return
	}
	slot := mln_style.sorted_map_get_or_insert_with(&self.layer_all_clipped, id, proc() -> bool {return false})
	slot^ = clipped
}

// Whether the last layout of the labels along lines that the layer `layer_id`
// draws, its own or the leader's, left none on screen.
@(private, require_results)
buffer_placement_state_is_all_clipped :: proc(self: ^Buffer_Placement_State, layer_id: string) -> bool {
	if clipped, ok := mln_style.sorted_map_get(&self.layer_all_clipped, layer_id); ok {
		return clipped^
	}
	return self.all_clipped
}

// Mutable leader or follower positions (cleared and pre-sized to
// `vertex_count`) alongside the per-run hidden flags.
// `layer_id` nil is the leader. All are borrowed: valid until `self` next
// changes.
@(private, require_results)
buffer_placement_state_positions_and_hidden :: proc(
	self: ^Buffer_Placement_State,
	layer_id: Maybe(string),
	vertex_count: int,
) -> (
	positions: ^[dynamic]Symbol_Dynamic_Layout_Vertex,
	hidden: []bool,
) {
	positions = buffer_placement_state_positions(self, layer_id)
	clear(positions)
	reserve(positions, vertex_count)
	return positions, self.hidden[:]
}

// The positions of the layer `layer_id`: its own, or the leader's. Borrowed:
// valid until they are laid out again.
@(private, require_results)
buffer_placement_state_dynamic_attribute_data :: proc(
	self: ^Buffer_Placement_State,
	layer_id: string,
) -> []Symbol_Dynamic_Layout_Vertex {
	if layer_data, ok := mln_style.sorted_map_get(&self.layer_dynamic_attribute_data, layer_id); ok {
		return layer_data[:]
	}
	return self.dynamic_attribute_data[:]
}

// The indices of `buffer`'s triangles that are `map_aligned` or not, sorted
// where this world copy sorted them. Borrowed: valid while `buffer` lives and
// until `self` sorts again.
@(private, require_results)
buffer_placement_state_indexes :: proc(self: ^Buffer_Placement_State, buffer: ^Buffer, map_aligned: bool) -> []u16 {
	sorted := self.sorted_map_indexes if map_aligned else self.sorted_indexes
	if indexes, ok := sorted.?; ok {
		return indexes[:]
	}
	return buffer_triangles(buffer, map_aligned).indexes[:]
}

// Per-world-copy mutable placement state for one `(bucket_id, wrap)`.
//
// Free it with `symbol_placement_state_destroy`.
@(private)
Symbol_Placement_State :: struct {
	// The id by which the cross-tile index and placement tell symbol bucket
	// world copies apart, assigned the first time the index indexes it; 0
	// until then.
	bucket_instance_id:        u32,
	// Cross-tile id for each symbol instance (parallel to
	// `Symbol_Bucket.symbol_instances`); 0 until assigned or for skipped
	// symbols.
	cross_tile_ids:            [dynamic]u32, // Owned.
	// Counts the times the cross-tile index changed `cross_tile_ids`, which
	// placement keys its symbols by.
	cross_tile_ids_revision:   u32,
	// Counts the times a run of the bucket was hidden or shown, or the buffers
	// of its opacities were filled first, so that the labels along lines stay
	// where they are laid out while the same ones are hidden.
	hidden_revision:           u32,
	// Where the bucket is among the laid ones, which says whether it is still
	// there once its tile is out of view; nil until a frame places it.
	bucket_key:                Maybe(mln_engine.Bucket_Key),
	// The `Positions_Inputs.placement` that the opacities were last updated
	// for; nil before the first update.
	opacities_placement:       Maybe(u64),
	has_uninitialized_symbols: bool,
	has_variable_placement:    bool,
	sorted_angle:              f32,
	// The tile-unit translations the leader's dynamic positions carry, which
	// layers sharing the bucket compare.
	dynamic_text_translation:  [2]f32,
	dynamic_icon_translation:  [2]f32,
	// What placement laid the leader's dynamic positions out from, and each
	// follower layer's own; nil until it lays them out.
	positions_stamp:           Maybe(Positions_Stamp),
	layer_positions_stamps:    mln_style.Sorted_Map(string, Positions_Stamp), // Owned, with its ids.
	// nil until the symbols are sorted.
	feature_sort_order:        ^support.Shared_Slice(int), // Strong.
	text:                      Buffer_Placement_State, // Owned.
	icon:                      Buffer_Placement_State, // Owned.
	sdf_icon:                  Buffer_Placement_State, // Owned.
	// What all of these are from.
	allocator:                 runtime.Allocator,
}

// Shares the features' order. Returns memory from `allocator`; free it with
// `symbol_placement_state_destroy`.
@(private, require_results)
symbol_placement_state_clone :: proc(
	self: ^Symbol_Placement_State,
	allocator := context.allocator,
) -> Symbol_Placement_State {
	return {
		bucket_instance_id = self.bucket_instance_id,
		cross_tile_ids = slice.clone_to_dynamic(self.cross_tile_ids[:], allocator),
		cross_tile_ids_revision = self.cross_tile_ids_revision,
		hidden_revision = self.hidden_revision,
		bucket_key = self.bucket_key,
		opacities_placement = self.opacities_placement,
		has_uninitialized_symbols = self.has_uninitialized_symbols,
		has_variable_placement = self.has_variable_placement,
		sorted_angle = self.sorted_angle,
		dynamic_text_translation = self.dynamic_text_translation,
		dynamic_icon_translation = self.dynamic_icon_translation,
		positions_stamp = self.positions_stamp,
		layer_positions_stamps = mln_style.sorted_map_clone(
			&self.layer_positions_stamps,
			clone_layer_id,
			nil,
			allocator,
		),
		feature_sort_order = support.arc_clone(self.feature_sort_order),
		text = buffer_placement_state_clone(&self.text, allocator),
		icon = buffer_placement_state_clone(&self.icon, allocator),
		sdf_icon = buffer_placement_state_clone(&self.sdf_icon, allocator),
		allocator = allocator,
	}
}

@(private)
symbol_placement_state_destroy :: proc(self: ^Symbol_Placement_State) {
	delete(self.cross_tile_ids)
	mln_style.sorted_map_destroy(&self.layer_positions_stamps)
	support.arc_release(self.feature_sort_order)
	buffer_placement_state_destroy(&self.text)
	buffer_placement_state_destroy(&self.icon)
	buffer_placement_state_destroy(&self.sdf_icon)
	self^ = {}
}

// The state of a world copy of `bucket` before the cross-tile index gives its
// symbols their ids. Returns memory from `allocator`; free it with
// `symbol_placement_state_destroy`.
@(private, require_results)
symbol_placement_state_make :: proc(bucket: ^Symbol_Bucket, allocator := context.allocator) -> Symbol_Placement_State {
	return {
		cross_tile_ids = make([dynamic]u32, len(bucket.symbol_instances), allocator),
		sorted_angle = max(f32),
		layer_positions_stamps = mln_style.sorted_map_make(
			string,
			Positions_Stamp,
			destroy_layer_id,
			nil,
			nil,
			allocator,
		),
		text = buffer_placement_state_make(len(bucket.text.placed_symbols), allocator),
		icon = buffer_placement_state_make(len(bucket.icon.placed_symbols), allocator),
		sdf_icon = buffer_placement_state_make(len(bucket.sdf_icon.placed_symbols), allocator),
		allocator = allocator,
	}
}

// The cross-tile id of symbol `index`; 0 when it has none, or past the bucket's
// symbols.
@(private, require_results)
symbol_placement_state_cross_tile_id :: proc(self: ^Symbol_Placement_State, index: int) -> u32 {
	if index < 0 || index >= len(self.cross_tile_ids) {
		return 0
	}
	return self.cross_tile_ids[index]
}

// Sets the cross-tile id of symbol `index` (0: none) and returns whether it
// changed.
@(private)
symbol_placement_state_set_cross_tile_id :: proc(self: ^Symbol_Placement_State, index: int, id: u32) -> bool {
	if index < 0 || index >= len(self.cross_tile_ids) {
		return false
	}
	slot := &self.cross_tile_ids[index]
	changed := slot^ != id
	slot^ = id
	return changed
}

@(private, require_results)
symbol_placement_state_has_layer_dynamic_attribute_data :: proc(
	self: ^Symbol_Placement_State,
	layer_id: string,
) -> bool {
	return(
		mln_style.sorted_map_contains_key(&self.text.layer_dynamic_attribute_data, layer_id) ||
		mln_style.sorted_map_contains_key(&self.icon.layer_dynamic_attribute_data, layer_id) ||
		mln_style.sorted_map_contains_key(&self.sdf_icon.layer_dynamic_attribute_data, layer_id) \
	)
}

// Sorts `bucket`'s symbols by their position along the screen's y axis at
// the map's bearing `angle`, writing sorted index buffers into this
// world copy's placement state, and returns whether that changed the
// order of the triangles.
@(private)
symbol_placement_state_sort_features :: proc(
	self: ^Symbol_Placement_State,
	bucket: ^Symbol_Bucket,
	angle: f32,
) -> bool {
	if !bucket.sort_features_by_y {
		return false
	}
	assert(angle != max(f32)) // Stands for no angle; bearings are far from it.

	if self.sorted_angle == angle {
		return false
	}
	self.sorted_angle = angle

	for buffer in ([3]^Buffer{&bucket.text, &bucket.icon, &bucket.sdf_icon}) {
		if !buffer_mixes_alignments(buffer) &&
		   (len(buffer.triangles.segments) > 1 || len(buffer.map_triangles.segments) > 1) {
			return false
		}
	}
	sorts_icons := !buffer_mixes_alignments(&bucket.icon)
	sorts_sdf_icons := !buffer_mixes_alignments(&bucket.sdf_icon)

	// Empties the list in `slot`, with room for `count` indices.
	restart :: proc(slot: ^Maybe([dynamic]u16), count: int, allocator: runtime.Allocator) -> ^[dynamic]u16 {
		indexes := sorted_indexes_or_insert(slot, allocator)
		clear(indexes)
		reserve(indexes, count)
		return indexes
	}
	text_indexes := restart(&self.text.sorted_indexes, len(bucket.text.triangles.indexes), self.allocator)
	if sorts_icons {
		restart(&self.icon.sorted_indexes, len(bucket.icon.triangles.indexes), self.allocator)
		restart(&self.icon.sorted_map_indexes, len(bucket.icon.map_triangles.indexes), self.allocator)
	}
	if sorts_sdf_icons {
		restart(&self.sdf_icon.sorted_indexes, len(bucket.sdf_icon.triangles.indexes), self.allocator)
		restart(&self.sdf_icon.sorted_map_indexes, len(bucket.sdf_icon.map_triangles.indexes), self.allocator)
	}

	symbols_sort_order := make([dynamic]int, 0, len(bucket.symbol_instances), self.allocator)

	for index in symbols_by_viewport_y(bucket.symbol_instances[:], angle, context.temp_allocator) {
		if index < 0 || index >= len(bucket.symbol_instances) {
			continue
		}
		symbol := &bucket.symbol_instances[index]
		append(&symbols_sort_order, symbol.data_feature_index)
		if text, ok := &symbol.text.?; ok {
			it := text_runs_all(&text.runs)
			for run in text_runs_all_next(&it) {
				if run < len(bucket.text.placed_symbols) {
					add_placed_symbol(text_indexes, &bucket.text.placed_symbols[run])
				}
			}
		}
		if icon, ok := &symbol.icon.?; ok && (sorts_sdf_icons if icon.sdf else sorts_icons) {
			bucket_buffer := &bucket.sdf_icon if icon.sdf else &bucket.icon
			state_buffer := &self.sdf_icon if icon.sdf else &self.icon
			target := sorted_indexes_or_insert(
				&state_buffer.sorted_map_indexes if icon.rotation == .Map else &state_buffer.sorted_indexes,
				self.allocator,
			)
			it := icon_part_runs(icon)
			for run in icon_part_runs_next(&it) {
				if run < len(bucket_buffer.placed_symbols) {
					add_placed_symbol(target, &bucket_buffer.placed_symbols[run])
				}
			}
		}
	}

	support.arc_release(self.feature_sort_order)
	self.feature_sort_order = support.shared_slice_from_dynamic(symbols_sort_order, nil, self.allocator)
	return true
}
