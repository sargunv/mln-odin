package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"

// What changed between two versions of a style, which the renderer reads
// to find what to redo: `Style_Diff`.

// How a layer differs between two layer lists.
// derive(Debug)
Layer_Change :: enum {
	// Only in the new list.
	Added,
	// Only in the old list.
	Removed,
	// In both, as another type: a removal and an addition.
	Replaced,
	// In both, with other values that only need evaluating again, or data-driven
	// paint values that the tiles' buckets write anew.
	Restyled,
	// In both, with other values that tiles are laid out with, so its
	// source lays them out again.
	Relaid,
}

// Whether the change needs the layer's tiles laid out again.
@(require_results)
layer_change_relayouts :: proc(self: Layer_Change) -> bool {
	return self == .Added || self == .Replaced || self == .Relaid
}

// Whether the layer leaves the old list's render layers.
@(require_results)
layer_change_removes :: proc(self: Layer_Change) -> bool {
	return self == .Removed || self == .Replaced
}

// Whether the layer needs a new render layer.
@(require_results)
layer_change_adds :: proc(self: Layer_Change) -> bool {
	return self == .Added || self == .Replaced
}

// Whether the layer keeps its render layer with new values.
@(require_results)
layer_change_restyles :: proc(self: Layer_Change) -> bool {
	return self == .Restyled || self == .Relaid
}

// Compares two layers with the same id, checking pointer equality before
// inspecting type or layout differences. False: no change.
@(private = "file")
diff_matched_layer :: proc(before, after: ^Layer) -> (change: Layer_Change, ok: bool) {
	before_style, after_style := before.style, after.style
	if before_style == after_style {
		return {}, false
	}
	if erased_layer_style_info(before_style).name != erased_layer_style_info(after_style).name {
		return .Replaced, true
	}
	return .Relaid if erased_layer_style_relayout_difference(before_style, after_style) else .Restyled, true
}

// A layer's index in the new list and its change.
@(private)
Layer_Changes_Changed :: struct {
	index:  int,
	change: Layer_Change,
}

// The layers that differ between two layer lists, indexed by position in the
// new list. A layer that has the same style data in both lists, by pointer, has
// no entry.
//
// Free it with `layer_changes_destroy`.
Layer_Changes :: struct {
	// Change for each layer in `new`, by its index in `new`. Empty when no
	// layer in `new` changed. Owned.
	by_new_index:  [dynamic]Maybe(Layer_Change),
	// Each changed layer in `new` (`Added`, `Replaced`, `Restyled`, or
	// `Relaid`), as `(new_index, change)` in `new`'s drawing order. Owned.
	changed:       [dynamic]Layer_Changes_Changed,
	// Indices in `old` of removed layers, in `old`'s drawing order. Owned.
	removed:       [dynamic]int,
	// Populated when `order_changed` is true, with one entry per layer in
	// `new`: its index in `old` if its render layer is kept (unchanged,
	// `Restyled`, or `Relaid`), or nil if it is `Added` or `Replaced`. Empty
	// when `!order_changed`. Owned.
	old_indices:   [dynamic]Maybe(int),
	// Whether the layers in both lists are in another order, or a layer was
	// added, removed or replaced: the drawing order needs building again.
	order_changed: bool,
	// What the arrays are from.
	allocator:     runtime.Allocator,
}

// Returns memory from `allocator`; free with `layer_changes_destroy`.
@(require_results)
layer_changes_clone :: proc(self: ^Layer_Changes, allocator := context.allocator) -> Layer_Changes {
	return Layer_Changes {
		by_new_index = slice.clone_to_dynamic(self.by_new_index[:], allocator),
		changed = slice.clone_to_dynamic(self.changed[:], allocator),
		removed = slice.clone_to_dynamic(self.removed[:], allocator),
		old_indices = slice.clone_to_dynamic(self.old_indices[:], allocator),
		order_changed = self.order_changed,
		allocator = allocator,
	}
}

layer_changes_destroy :: proc(self: ^Layer_Changes) {
	delete(self.by_new_index)
	delete(self.changed)
	delete(self.removed)
	delete(self.old_indices)
	self^ = {}
}

// What changed from `old` to `new_`. A layer found in both is matched by
// id, wherever it is: one that only moved has no entry, and sets
// `order_changed`. Both lists are borrowed; the same pointer is the same
// list. Returns memory from `allocator`; free with `layer_changes_destroy`.
@(require_results)
layer_changes_between :: proc(old, new_: ^Layer_List, allocator := context.allocator) -> Layer_Changes {
	if old == new_ {
		return {}
	}
	old_layers := old.layers[:]
	new_layers := new_.layers[:]
	if len(old_layers) == 0 && len(new_layers) == 0 {
		return {}
	}

	// In-place layer edits share `places`, guaranteeing identical length,
	// ids, and positions.
	if layer_list_places_ptr_eq(old, new_) {
		return layer_changes_between_same_order(old_layers, new_layers, allocator)
	}

	// Walk in lockstep from the front while the layers have the same style data
	// or id.
	min_len := min(len(old_layers), len(new_layers))
	prefix := 0
	for prefix < min_len {
		before, after := &old_layers[prefix], &new_layers[prefix]
		if before.style != after.style && layer_id(before) != layer_id(after) {
			break
		}
		prefix += 1
	}
	if prefix == len(old_layers) && prefix == len(new_layers) {
		return layer_changes_between_same_order(old_layers, new_layers, allocator)
	}

	// Walk in lockstep from the back so a single edit near the front still
	// matches the trailing layers without hash lookups.
	old_end := len(old_layers)
	new_end := len(new_layers)
	for old_end > prefix && new_end > prefix {
		before, after := &old_layers[old_end - 1], &new_layers[new_end - 1]
		if before.style != after.style && layer_id(before) != layer_id(after) {
			break
		}
		old_end -= 1
		new_end -= 1
	}

	// Either lengths differ or `old[prefix]`'s id isn't `new[prefix]`'s, so
	// at least one layer was added, removed, or moved: order changed.
	builder := layer_change_builder_with_order_changed(len(new_layers), allocator)
	defer layer_change_builder_destroy(&builder)
	removed := make([dynamic]int, allocator)

	for i in 0 ..< prefix {
		layer_change_builder_push_matched(&builder, &old_layers[i], &new_layers[i], i, i)
	}

	if old_end == prefix {
		for new_idx in prefix ..< new_end {
			layer_change_builder_push_added(&builder, new_idx)
		}
	} else if new_end == prefix {
		for old_idx in prefix ..< old_end {
			append(&removed, old_idx)
		}
	} else {
		matched_old := make([]bool, old_end - prefix, context.temp_allocator)
		for &after, offset in new_layers[prefix:new_end] {
			new_idx := prefix + offset
			old_idx, found := layer_list_index_of(old, layer_id(&after))
			if found && old_idx >= prefix && old_idx - prefix < len(matched_old) {
				matched_old[old_idx - prefix] = true
				layer_change_builder_push_matched(&builder, &old_layers[old_idx], &after, old_idx, new_idx)
			} else {
				layer_change_builder_push_added(&builder, new_idx)
			}
		}
		for matched, offset in matched_old {
			if !matched {
				append(&removed, prefix + offset)
			}
		}
	}

	// As many layers follow `old_end` as `new_end`.
	for offset in 0 ..< len(old_layers) - old_end {
		layer_change_builder_push_matched(
			&builder,
			&old_layers[old_end + offset],
			&new_layers[new_end + offset],
			old_end + offset,
			new_end + offset,
		)
	}

	changes := Layer_Changes {
		by_new_index  = builder.by_new_index,
		changed       = builder.changed,
		removed       = removed,
		old_indices   = builder.old_indices,
		order_changed = true,
		allocator     = allocator,
	}
	builder = {}
	return changes
}

// Diffs two layer lists already known to have identical ids at every index.
// Returns memory from `allocator`; free with `layer_changes_destroy`.
@(private = "file")
layer_changes_between_same_order :: proc(
	old_layers, new_layers: []Layer,
	allocator := context.allocator,
) -> Layer_Changes {
	new_len := len(new_layers)
	by_new_index := make([dynamic]Maybe(Layer_Change), allocator)
	changed := make([dynamic]Layer_Changes_Changed, allocator)
	order_changed := false

	for index in 0 ..< min(len(old_layers), new_len) {
		change := diff_matched_layer(&old_layers[index], &new_layers[index]) or_continue
		if len(by_new_index) == 0 {
			resize(&by_new_index, new_len)
		}
		by_new_index[index] = change
		append(&changed, Layer_Changes_Changed{index, change})
		order_changed ||= change == .Replaced
	}

	old_indices := make([dynamic]Maybe(int), allocator)
	if order_changed {
		reserve(&old_indices, new_len)
		// A change filled `by_new_index`, so it has a slot for each layer.
		for change, i in by_new_index {
			append(&old_indices, Maybe(int)(i) if change != .Replaced else nil)
		}
	}

	return Layer_Changes {
		by_new_index = by_new_index,
		changed = changed,
		removed = make([dynamic]int, allocator),
		old_indices = old_indices,
		order_changed = order_changed,
		allocator = allocator,
	}
}

// The change of the layer at `new_index` in the new list, if it changed.
@(require_results)
layer_changes_change_at :: proc(self: ^Layer_Changes, new_index: int) -> (change: Layer_Change, ok: bool) {
	if new_index < 0 || new_index >= len(self.by_new_index) {
		return {}, false
	}
	return self.by_new_index[new_index].?
}

// Each changed layer in the new list (`Added`, `Replaced`, `Restyled`, or
// `Relaid`) as `(new_index, change)`, in the new list's drawing order.
// Borrowed: valid while `self` lives.
@(require_results)
layer_changes_changed :: proc(self: ^Layer_Changes) -> []Layer_Changes_Changed {
	return self.changed[:]
}

// Indices in the old list of layers that were removed, in the old list's
// drawing order. Borrowed: valid while `self` lives.
@(require_results)
layer_changes_removed :: proc(self: ^Layer_Changes) -> []int {
	return self.removed[:]
}

// When `order_changed` is true, maps each index in the new list to its index in
// the old list if its render layer is kept, or nil if it is `Added` or
// `Replaced`. Empty when `!order_changed`. Borrowed: valid while `self` lives.
@(require_results)
layer_changes_old_indices :: proc(self: ^Layer_Changes) -> []Maybe(int) {
	return self.old_indices[:]
}

@(require_results)
layer_changes_is_empty :: proc(self: ^Layer_Changes) -> bool {
	return len(self.changed) == 0 && len(self.removed) == 0
}

// Free it with `layer_change_builder_destroy`, unless its arrays moved into
// a `Layer_Changes`.
@(private = "file")
Layer_Change_Builder :: struct {
	new_len:      int,
	by_new_index: [dynamic]Maybe(Layer_Change), // Owned.
	changed:      [dynamic]Layer_Changes_Changed, // Owned.
	old_indices:  [dynamic]Maybe(int), // Owned.
}

@(private = "file")
layer_change_builder_destroy :: proc(self: ^Layer_Change_Builder) {
	delete(self.by_new_index)
	delete(self.changed)
	delete(self.old_indices)
	self^ = {}
}

// Returns memory from `allocator`; free with `layer_change_builder_destroy`.
@(private = "file")
layer_change_builder_with_order_changed :: proc(new_len: int, allocator := context.allocator) -> Layer_Change_Builder {
	return Layer_Change_Builder {
		new_len = new_len,
		by_new_index = make([dynamic]Maybe(Layer_Change), allocator),
		changed = make([dynamic]Layer_Changes_Changed, allocator),
		old_indices = make([dynamic]Maybe(int), 0, new_len, allocator),
	}
}

@(private = "file")
layer_change_builder_record :: proc(self: ^Layer_Change_Builder, new_idx: int, change: Layer_Change) {
	if len(self.by_new_index) == 0 {
		resize(&self.by_new_index, self.new_len)
	}
	if new_idx < len(self.by_new_index) {
		self.by_new_index[new_idx] = change
	}
	append(&self.changed, Layer_Changes_Changed{new_idx, change})
}

@(private = "file")
layer_change_builder_push_added :: proc(self: ^Layer_Change_Builder, new_idx: int) {
	layer_change_builder_record(self, new_idx, .Added)
	append(&self.old_indices, nil)
}

@(private = "file")
layer_change_builder_push_matched :: proc(self: ^Layer_Change_Builder, before, after: ^Layer, old_idx, new_idx: int) {
	change, ok := diff_matched_layer(before, after)
	switch {
	case !ok:
		append(&self.old_indices, old_idx)
	case change == .Replaced:
		layer_change_builder_record(self, new_idx, .Replaced)
		append(&self.old_indices, nil)
	case:
		layer_change_builder_record(self, new_idx, change)
		append(&self.old_indices, old_idx)
	}
}

// The items, by id, that differ between two id-sorted lists of shared
// values: sources or images.
//
// Each map owns its keys, and frees its values with the `destroy_v` it was made
// with. Free it with `item_changes_destroy`.
Item_Changes :: struct($V: typeid) {
	// Only in the new list, or in both as another kind (a source of
	// another type).
	added:   Sorted_Map(string, V), // Owned.
	// Only in the old list, or in both as another kind.
	removed: Sorted_Map(string, V), // Owned.
	// The new values of the items in both whose values differ.
	changed: Sorted_Map(string, V), // Owned.
}

// Three empty maps that free their values with `destroy_v` (nil when `V` owns
// nothing). Returns memory from `allocator`; free with `item_changes_destroy`.
@(require_results)
item_changes_default :: proc(
	$V: typeid,
	destroy_v: proc(value: ^V),
	allocator := context.allocator,
) -> Item_Changes(V) {
	return Item_Changes(V) {
		added = sorted_map_make(string, V, value_object_destroy_key, destroy_v, allocator = allocator),
		removed = sorted_map_make(string, V, value_object_destroy_key, destroy_v, allocator = allocator),
		changed = sorted_map_make(string, V, value_object_destroy_key, destroy_v, allocator = allocator),
	}
}

item_changes_destroy :: proc(self: ^Item_Changes($V)) {
	sorted_map_destroy(&self.added)
	sorted_map_destroy(&self.removed)
	sorted_map_destroy(&self.changed)
}

// Merges `old` and `new_`, both sorted by id with unique ids. An item
// whose id is in both but that `same_kind` tells apart is removed and
// added; one that `same` tells apart is changed.
//
// The maps hold `clone_v` copies of the items and free them with `destroy_v`
// (nil when `V` owns nothing). Returns memory from `allocator`; free with
// `item_changes_destroy`.
@(private = "file")
item_changes_between :: proc(
	old: []$V,
	new_: []V,
	id: proc(item: ^V) -> string,
	same_kind: proc(before, after: ^V) -> bool,
	same: proc(before, after: ^V) -> bool,
	clone_v: proc(value: ^V, allocator: runtime.Allocator) -> V,
	destroy_v: proc(value: ^V),
	allocator := context.allocator,
) -> Item_Changes(V) {
	removed := make([dynamic]^V, context.temp_allocator)
	added := make([dynamic]^V, context.temp_allocator)
	changed := make([dynamic]^V, context.temp_allocator)
	old_index, new_index := 0, 0
	for old_index < len(old) || new_index < len(new_) {
		order: slice.Ordering
		switch {
		case new_index == len(new_):
			order = .Less
		case old_index == len(old):
			order = .Greater
		case:
			order = slice.cmp(id(&old[old_index]), id(&new_[new_index]))
		}
		switch order {
		case .Less:
			append(&removed, &old[old_index])
			old_index += 1
		case .Greater:
			append(&added, &new_[new_index])
			new_index += 1
		case .Equal:
			before, after := &old[old_index], &new_[new_index]
			old_index += 1
			new_index += 1
			if !same_kind(before, after) {
				append(&removed, before)
				append(&added, after)
			} else if !same(before, after) {
				append(&changed, after)
			}
		}
	}
	// Each list is in id order, which the maps keep.
	insert_all :: proc(
		map_: ^Sorted_Map(string, V),
		items: []^V,
		id: proc(item: ^V) -> string,
		clone_v: proc(value: ^V, allocator: runtime.Allocator) -> V,
		allocator: runtime.Allocator,
	) {
		for item in items {
			// Ids are unique, so this replaces nothing.
			sorted_map_insert(map_, strings.clone(id(item), allocator), clone_v(item, allocator))
		}
	}
	changes := item_changes_default(V, destroy_v, allocator)
	insert_all(&changes.added, added[:], id, clone_v, allocator)
	insert_all(&changes.removed, removed[:], id, clone_v, allocator)
	insert_all(&changes.changed, changed[:], id, clone_v, allocator)
	return changes
}

@(require_results)
item_changes_is_empty :: proc(self: ^Item_Changes($V)) -> bool {
	return sorted_map_is_empty(&self.added) && sorted_map_is_empty(&self.removed) && sorted_map_is_empty(&self.changed)
}

// The sources of `list` in id order: clones of them. Returns memory from
// `allocator`; free each source with `source_destroy`, then the array.
@(require_results)
sources_by_id :: proc(list: ^Source_List, allocator := context.allocator) -> []Source {
	sources := make([dynamic]Source, 0, source_list_len(list), allocator)
	it := source_list_iter(list)
	for source in source_list_iter_next(&it) {
		append(&sources, source_clone(source))
	}
	sort_by(sources[:], proc(a, b: ^Source) -> slice.Ordering {
		return slice.cmp(source_id(a), source_id(b))
	})
	return sources[:]
}

// What a renderer has to redo to go from one version of a style to
// another: the change class of each layer, source and image.
//
// It compares the two versions, not the edits between them, so it answers for
// however many versions came in between. Parts that both versions share come
// out empty without a walk. Light, sky and global state aren't in it: a
// renderer compares them by their own pointers.
//
// Free it with `style_diff_destroy`.
Style_Diff :: struct {
	layers:  Layer_Changes, // Owned.
	// A source of another type with the same id is removed and added.
	sources: Item_Changes(Source), // Owned.
	// Each image a strong reference.
	images:  Item_Changes(^Style_Image), // Owned.
}

// The `destroy_v` of `Style_Diff.images`: releases an image.
@(private = "file")
release_image :: proc(image: ^^Style_Image) {
	support.arc_release(image^)
}

// No change, with maps that free what they hold. Returns memory from
// `allocator`; free with `style_diff_destroy`.
@(require_results)
style_diff_default :: proc(allocator := context.allocator) -> Style_Diff {
	return Style_Diff {
		layers = {allocator = allocator},
		sources = item_changes_default(Source, source_destroy, allocator),
		images = item_changes_default(^Style_Image, release_image, allocator),
	}
}

style_diff_destroy :: proc(self: ^Style_Diff) {
	layer_changes_destroy(&self.layers)
	item_changes_destroy(&self.sources)
	item_changes_destroy(&self.images)
}

// What changed from `old` to `new_`. A nil `old` is a renderer with nothing
// yet, for which every layer, source and image of `new_` is added. Returns
// memory from `allocator`; free with `style_diff_destroy`.
@(require_results)
style_diff_between :: proc(old: ^Style, new_: ^Style, allocator := context.allocator) -> Style_Diff {
	diff := style_diff_default(allocator)
	if old != nil {
		diff.layers = layer_changes_between(old.layers, new_.layers, allocator)
	} else {
		empty: Layer_List
		diff.layers = layer_changes_between(&empty, new_.layers, allocator)
	}

	if old == nil || old.sources != new_.sources {
		// The clones hold references: destroy them, not only their arrays.
		destroy_sources :: proc(sources: []Source) {
			support.destroy_all(sources[:], source_destroy)
			delete(sources, context.allocator)
		}
		old_sources: []Source
		if old != nil {
			old_sources = sources_by_id(old.sources)
		}
		defer destroy_sources(old_sources)
		new_sources := sources_by_id(new_.sources)
		defer destroy_sources(new_sources)
		diff.sources = item_changes_between(
			old_sources,
			new_sources,
			source_id,
			proc(before, after: ^Source) -> bool {return source_info(before).name == source_info(after).name},
			source_ptr_eq,
			proc(value: ^Source, _: runtime.Allocator) -> Source {return source_clone(value)},
			source_destroy,
			allocator,
		)
	}

	if old == nil || old.images != new_.images {
		old_images: []^Style_Image
		if old != nil {
			old_images = old.images.image_list[:]
		}
		diff.images = item_changes_between(
			old_images,
			new_.images.image_list[:],
			proc(item: ^^Style_Image) -> string {return item^.id},
			proc(_, _: ^^Style_Image) -> bool {return true},
			proc(before, after: ^^Style_Image) -> bool {return before^ == after^},
			proc(value: ^^Style_Image, _: runtime.Allocator) -> ^Style_Image {return support.arc_clone(value^)},
			release_image,
			allocator,
		)
	}

	return diff
}
