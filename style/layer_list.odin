package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// A style's layers in drawing order, bottom first, found by id. Ids are
// unique. A style version holds its list behind a refcount, which an edit
// copies and replaces, so a list that a version shares never changes.
//
// Free it with `layer_list_destroy`. `arc` is zero when it is held by value.
Layer_List :: struct {
	using arc: support.Arc,
	layers:    [dynamic]Layer, // Owned.
	// Each layer's place in `layers`, by id. Held behind a refcount so
	// in-place layer replacements share the index across versions. nil: no
	// layers yet. Strong.
	places:    ^Layer_List_Places,
}

// Each layer's place, by its id.
@(private = "file")
Layer_List_Places :: struct {
	using arc: support.Arc,
	places:    map[string]Layer_List_Place, // Owned. A key is its place's `id`.
}

// A layer's place, with the reference that keeps the text its key borrows. The
// copies of the map share the id.
@(private = "file")
Layer_List_Place :: struct {
	id:    ^support.Shared_String, // Strong.
	index: int,
}

// The slots of a map that takes `count` entries without growing: a map fills
// three quarters of its slots.
@(private = "file", require_results)
place_slots :: proc(count: int) -> int {
	return count + count / 3 + 1
}

// An empty map in a block from `allocator`, with one strong reference.
@(private = "file", require_results)
layer_list_places_create :: proc(capacity: int, allocator: runtime.Allocator) -> ^Layer_List_Places {
	return support.arc_create(
		Layer_List_Places{places = make(map[string]Layer_List_Place, place_slots(capacity), allocator)},
		proc(self: ^Layer_List_Places) {
			for _, place in self.places {
				support.arc_release(place.id)
			}
			delete(self.places)
			self.places = nil
		},
		allocator,
	)
}

// The places, to change, copied first when another list shares them. A list
// that has none gets empty ones from the allocator of its layers.
@(private = "file", require_results)
layer_list_make_places_unique :: proc(self: ^Layer_List) -> ^Layer_List_Places {
	if self.places == nil {
		if self.layers.allocator.procedure == nil {
			self.layers.allocator = context.allocator
		}
		self.places = layer_list_places_create(0, self.layers.allocator)
	}
	return support.arc_make_unique(&self.places, proc(src: ^Layer_List_Places) -> ^Layer_List_Places {
		copy_ := layer_list_places_create(len(src.places), src.arc.allocator)
		for id, place in src.places {
			copy_.places[id] = {support.arc_clone(place.id), place.index}
		}
		return copy_
	})
}

// Adds an id that the places lack. Copies `id` into memory from their
// allocator.
@(private = "file")
layer_list_places_insert :: proc(self: ^Layer_List_Places, id: string, index: int) {
	shared := support.shared_string_create(id, self.arc.allocator)
	self.places[support.shared_string_text(shared)] = {shared, index}
}

// A copy that shares the layers' style data and the places, its array from
// `allocator`. Free it with `layer_list_destroy`.
@(require_results)
layer_list_clone :: proc(self: ^Layer_List, allocator := context.allocator) -> Layer_List {
	layers := make([dynamic]Layer, 0, len(self.layers), allocator)
	for &layer in self.layers {
		append(&layers, layer_clone(&layer))
	}
	return {layers = layers, places = support.arc_clone(self.places)}
}

// Leaves the zero value but for `arc`.
layer_list_destroy :: proc(self: ^Layer_List) {
	support.destroy_list(&self.layers, layer_destroy)
	support.arc_release(self.places)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
layer_list_len :: proc(self: ^Layer_List) -> int {
	return len(self.layers)
}

@(require_results)
layer_list_is_empty :: proc(self: ^Layer_List) -> bool {
	return len(self.layers) == 0
}

// The layer `id`, or nil. Borrowed: valid until the list changes.
@(require_results)
layer_list_get :: proc(self: ^Layer_List, id: string) -> ^Layer {
	_, layer, _ := layer_list_get_full(self, id)
	return layer
}

// The layer `id` and its place in drawing order; `ok` is false when the list
// has no layer `id`. Borrowed: valid until the list changes.
@(require_results)
layer_list_get_full :: proc(self: ^Layer_List, id: string) -> (index: int, layer: ^Layer, ok: bool) {
	index = layer_list_index_of(self, id) or_return
	if index < 0 || index >= len(self.layers) {
		return 0, nil, false
	}
	return index, &self.layers[index], true
}

// The place of the layer `id` in drawing order; `ok` is false when the list has
// no layer `id`.
@(require_results)
layer_list_index_of :: proc(self: ^Layer_List, id: string) -> (index: int, ok: bool) {
	if self.places == nil {
		return 0, false
	}
	place := self.places.places[id] or_return
	return place.index, true
}

// Whether `self` and `other` share the same id-to-index map, guaranteeing
// identical layer ids in the same drawing order.
@(private, require_results)
layer_list_places_ptr_eq :: proc(self, other: ^Layer_List) -> bool {
	return self.places == other.places
}

// `layer_list_iter`'s cursor over the layers, bottom first. Borrows the list,
// which must not change while it is used.
Layer_List_Iter :: struct {
	list:  ^Layer_List, // Borrowed: valid until the iteration ends.
	index: int,
}

// The layers, bottom first. (For the other direction or the count, index
// `layers`.)
@(require_results)
layer_list_iter :: proc(self: ^Layer_List) -> Layer_List_Iter {
	return {list = self}
}

// The next layer. Borrowed: valid until the list changes.
layer_list_iter_next :: proc(it: ^Layer_List_Iter) -> (layer: ^Layer, ok: bool) {
	if it.index >= len(it.list.layers) {
		return nil, false
	}
	layer = &it.list.layers[it.index]
	it.index += 1
	return layer, true
}

// The bottom layer, or nil. Borrowed: valid until the list changes.
@(require_results)
layer_list_first :: proc(self: ^Layer_List) -> ^Layer {
	return &self.layers[0] if len(self.layers) > 0 else nil
}

// Records the places of the layers from `from` on.
@(private = "file")
layer_list_renumber :: proc(self: ^Layer_List, from: int) {
	places := layer_list_make_places_unique(self)
	for index in from ..< len(self.layers) {
		if place, ok := &places.places[layer_id(&self.layers[index])]; ok {
			place.index = index
		}
	}
}

// Adds `layer` below the layer `before`, or on top when `before` is nil or not
// in the list. Takes ownership of `layer`; gives it back, with `ok` false, if
// one has its id.
@(private)
layer_list_insert_before :: proc(
	self: ^Layer_List,
	layer: Layer,
	before: Maybe(string),
) -> (
	rejected: Layer,
	ok: bool,
) {
	layer := layer
	if _, taken := layer_list_index_of(self, layer_id(&layer)); taken {
		return layer, false
	}
	index := len(self.layers)
	if before_id, has_before := before.?; has_before {
		if place, found := layer_list_index_of(self, before_id); found {
			index = place
		}
	}
	places := layer_list_make_places_unique(self)
	layer_list_places_insert(places, layer_id(&layer), index)
	inject_at(&self.layers, index, layer)
	layer_list_renumber(self, index + 1)
	return {}, true
}

// Adds `layers` on top, in order. Their ids must differ from each other and
// from the list's. Takes ownership of each layer of `layers`.
@(private)
layer_list_extend :: proc(self: ^Layer_List, layers: []Layer) {
	reserve(&self.layers, len(self.layers) + len(layers))
	places := layer_list_make_places_unique(self)
	reserve(&places.places, place_slots(len(places.places) + len(layers)))
	for &layer in layers {
		assert(layer_id(&layer) not_in places.places, "duplicate layer id")
		layer_list_places_insert(places, layer_id(&layer), len(self.layers))
		append(&self.layers, layer)
	}
}

// Takes the layer `id` out of the list; `ok` is false when the list has none.
// The caller owns the result.
@(private)
layer_list_remove :: proc(self: ^Layer_List, id: string) -> (layer: Layer, ok: bool) {
	index := layer_list_index_of(self, id) or_return
	places := layer_list_make_places_unique(self)
	_, place := delete_key(&places.places, id)
	support.arc_release(place.id)
	layer = self.layers[index]
	ordered_remove(&self.layers, index)
	layer_list_renumber(self, index)
	return layer, true
}

// Moves the layer `id` below the layer `before`, or on top when `before` is
// nil, `id` itself or not in the list. Returns false when the list has no
// layer `id`.
@(private)
layer_list_move_before :: proc(self: ^Layer_List, id: string, before: Maybe(string)) -> bool {
	from := layer_list_index_of(self, id) or_return
	to := len(self.layers) - 1
	if before_id, ok := before.?; ok && before_id != id {
		if place, found := layer_list_index_of(self, before_id); found {
			to = place - 1 if place > from else place
		}
	}
	if from == to {
		return true
	}
	layer := self.layers[from]
	ordered_remove(&self.layers, from)
	inject_at(&self.layers, to, layer)
	layer_list_renumber(self, min(from, to))
	return true
}

// Replaces the layer at `index`, which must have the same id. Takes ownership
// of `layer`; destroys the one it replaces.
@(private)
layer_list_replace :: proc(self: ^Layer_List, index: int, layer: Layer) {
	layer := layer
	if index < 0 || index >= len(self.layers) {
		assert(false, "no layer at the index")
		layer_destroy(&layer)
		return
	}
	slot := &self.layers[index]
	assert(layer_id(slot) == layer_id(&layer))
	layer_destroy(slot)
	slot^ = layer
}

// Writes the layers as `[Layer { .. }, ..]`.
layer_list_debug_format :: proc(b: ^strings.Builder, self: ^Layer_List) {
	strings.write_byte(b, '[')
	for &layer, i in self.layers {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		layer_debug_format(b, &layer)
	}
	strings.write_byte(b, ']')
}
