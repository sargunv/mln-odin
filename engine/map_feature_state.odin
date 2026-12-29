package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The feature state that a map keeps for its sources' features, and sends to
// its renderer with each update.

// A map's feature state, by source, source layer and feature ID, where the
// empty source layer stands for none. It keeps no empty entry, so a removal
// leaves no trace.
//
// An update carries each source's state as a `Source_Feature_States`: a
// whole state and the changes since it, so a change costs the renderer only
// that change. Once a source's changes outnumber the features with state,
// its next change starts again from the whole state, which bounds both the
// changes kept and the work a renderer that missed them redoes.
//
// Make one with `feature_state_store_default`; free it with
// `feature_state_store_destroy`.
@(private)
Feature_State_Store :: struct {
	sources:   mln_style.Sorted_Map(string, Source), // Owned, with the keys and values.
	// The state as updates carry it, shared until the store changes.
	shared:    ^Shared_Feature_States_By_Source, // Strong.
	// What the entries and the shared states are from.
	allocator: runtime.Allocator,
}

@(private = "file")
Source :: struct {
	states:   Layer_Feature_States, // Owned.
	// The features with state.
	features: int,
	// The changes since the whole state in `shared`.
	changes:  int,
}

// `allocator` is the one that the states came from.
@(private = "file")
source_destroy :: proc(self: ^Source, allocator := context.allocator) {
	layer_feature_states_destroy(&self.states, allocator)
	self^ = {}
}

// A store without state. Returns memory from `allocator`; free it with
// `feature_state_store_destroy`.
@(private)
@(require_results)
feature_state_store_default :: proc(allocator := context.allocator) -> Feature_State_Store {
	return {
		sources = mln_style.sorted_map_make(
			string,
			Source,
			mln_style.value_object_destroy_key,
			proc(source: ^Source) {source_destroy(source)},
			allocator = allocator,
		),
		shared = shared_feature_states_by_source_create(feature_states_by_source_default(allocator), allocator),
		allocator = allocator,
	}
}

@(private)
feature_state_store_destroy :: proc(self: ^Feature_State_Store) {
	mln_style.sorted_map_destroy(&self.sources)
	support.arc_release(self.shared)
	self^ = {}
}

// The state as an update carries it: a new strong reference, released with
// `support.arc_release`.
@(private)
@(require_results)
feature_state_store_shared :: proc(self: ^Feature_State_Store) -> ^Shared_Feature_States_By_Source {
	return support.arc_clone(self.shared)
}

// The feature's state, nil when it has none. Borrowed: valid until the store
// changes.
@(private = "file")
@(require_results)
feature_state_store_feature :: proc(
	self: ^Feature_State_Store,
	source_id: string,
	source_layer_id: string,
	feature_id: string,
) -> ^mln_style.Feature_State {
	source, _ := mln_style.sorted_map_get(&self.sources, source_id)
	return feature_of(source, source_layer_id, feature_id) if source != nil else nil
}

// Publishes the feature's state in `source`, as it now is, in `shared`. What
// it publishes is from `allocator`, the store's.
@(private = "file")
feature_state_store_publish :: proc(
	shared: ^^Shared_Feature_States_By_Source,
	source_id: string,
	source: ^Source,
	source_layer_id: string,
	feature_id: string,
	allocator: runtime.Allocator,
) {
	state := feature_of(source, source_layer_id, feature_id)
	states := &support.arc_make_unique(shared, shared_feature_states_by_source_clone).feature_states_by_source
	published, ok := mln_style.sorted_map_get(states, source_id)
	next: Source_Feature_States
	if ok && source.changes < max(source.features, 16) {
		source.changes += 1
		change := feature_state_clone(state, allocator) if state != nil else feature_state_make(allocator)
		next = source_feature_states_with_change(published, source_layer_id, feature_id, change, allocator)
	} else {
		source.changes = 0
		next = source_feature_states_make(layer_feature_states_clone(&source.states, allocator), allocator)
	}
	previous, _ := mln_style.sorted_map_insert(states, strings.clone(source_id, states.allocator), next)
	source_feature_states_destroy(&previous)
}

// Merges `state` into the feature's state. Returns whether anything
// changed. Takes ownership of `state`.
@(private)
feature_state_store_set :: proc(
	self: ^Feature_State_Store,
	source_id: string,
	source_layer_id: string,
	feature_id: string,
	state: mln_style.Feature_State,
) -> bool {
	changed := state
	defer mln_style.sorted_map_destroy(&changed)
	mln_style.sorted_map_retain(
		&changed,
		proc(key: string, value: ^mln_style.Feature_Value, current: ^mln_style.Feature_State) -> bool {
			if current == nil {
				return true
			}
			held, ok := mln_style.sorted_map_get(current, key)
			return !ok || !mln_style.feature_value_equal(held, value)
		},
		feature_state_store_feature(self, source_id, source_layer_id, feature_id),
	)
	if mln_style.sorted_map_is_empty(&changed) {
		return false
	}
	source := mln_style.sorted_map_get_or_insert_with(
		&self.sources,
		source_id,
		proc(data: ^runtime.Allocator) -> Source {
			return {states = make(Layer_Feature_States, data^)}
		},
		&self.allocator,
	)
	if source_layer_id not_in source.states {
		source.states[strings.clone(source_layer_id, self.allocator)] = make(Feature_States, self.allocator)
	}
	layer := &source.states[source_layer_id]
	if feature_id not_in layer {
		source.features += 1
		layer[strings.clone(feature_id, self.allocator)] = feature_state_make(self.allocator)
	}
	feature := &layer[feature_id]
	it := mln_style.sorted_map_iter(&changed)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		previous, _ := mln_style.sorted_map_insert(
			feature,
			strings.clone(key, self.allocator),
			mln_style.feature_value_clone(value, self.allocator),
		)
		mln_style.feature_value_destroy(&previous, self.allocator)
	}
	feature_state_store_publish(&self.shared, source_id, source, source_layer_id, feature_id, self.allocator)
	return true
}

// The feature's state, empty when it has none: a copy from `allocator`, freed
// with `mln_style.sorted_map_destroy`.
@(private)
@(require_results)
feature_state_store_get :: proc(
	self: ^Feature_State_Store,
	source_id: string,
	source_layer_id: string,
	feature_id: string,
	allocator := context.allocator,
) -> mln_style.Feature_State {
	state := feature_state_store_feature(self, source_id, source_layer_id, feature_id)
	return feature_state_clone(state, allocator) if state != nil else feature_state_make(allocator)
}

// Removes the state of the feature `feature_id`, only its `state_key`
// when there is one, or of every feature in the source layer without
// `feature_id`. Returns whether anything changed.
@(private)
feature_state_store_remove :: proc(
	self: ^Feature_State_Store,
	source_id: string,
	source_layer_id: string,
	feature_id: Maybe(string),
	state_key: Maybe(string),
) -> bool {
	source := mln_style.sorted_map_get(&self.sources, source_id) or_return
	features := (&source.states[source_layer_id]) or_return
	// The features whose state is gone. The IDs are borrowed: from
	// `removed_layer`, or from the caller.
	removed := make([dynamic]string, context.temp_allocator)
	removed_layer: Feature_States
	defer feature_states_destroy(&removed_layer, self.allocator)
	feature, has_feature := feature_id.?
	key, has_key := state_key.?
	switch {
	case !has_feature:
		removed_layer = take_layer(source, source_layer_id, self.allocator)
		for id in removed_layer {
			append(&removed, id)
		}
	case !has_key:
		if feature not_in features {
			return false
		}
		remove_feature(features, feature, self.allocator)
		append(&removed, feature)
	case:
		state := (&features[feature]) or_return
		value := mln_style.sorted_map_remove(state, key) or_return
		mln_style.feature_value_destroy(&value, self.allocator)
		if mln_style.sorted_map_is_empty(state) {
			remove_feature(features, feature, self.allocator)
			append(&removed, feature)
		} else {
			// The feature keeps state: publish its change alone.
			feature_state_store_publish(&self.shared, source_id, source, source_layer_id, feature, self.allocator)
			return true
		}
	}
	if layer, ok := &source.states[source_layer_id]; ok && len(layer) == 0 {
		empty := take_layer(source, source_layer_id, self.allocator)
		feature_states_destroy(&empty, self.allocator)
	}
	source.features -= len(removed)
	if source.features == 0 {
		remove_source(self, source_id)
	} else {
		for id in removed {
			feature_state_store_publish(&self.shared, source_id, source, source_layer_id, id, self.allocator)
		}
	}
	return true
}

// Removes the state of every feature of the source `source_id`.
@(private)
feature_state_store_remove_source :: proc(self: ^Feature_State_Store, source_id: string) -> bool {
	if !mln_style.sorted_map_contains_key(&self.sources, source_id) {
		return false
	}
	remove_source(self, source_id)
	return true
}

// Removes every feature's state.
@(private)
feature_state_store_clear :: proc(self: ^Feature_State_Store) -> bool {
	if mln_style.sorted_map_is_empty(&self.sources) {
		return false
	}
	allocator := self.allocator
	feature_state_store_destroy(self)
	self^ = feature_state_store_default(allocator)
	return true
}

// The feature's state in `source`, nil when it has none. Borrowed: valid until
// `source` changes.
@(private = "file")
@(require_results)
feature_of :: proc(source: ^Source, source_layer_id: string, feature_id: string) -> ^mln_style.Feature_State {
	layer := &source.states[source_layer_id]
	return &layer[feature_id] if layer != nil else nil
}

// Removes the source layer from `source`. The caller owns what it held, from
// `allocator` (`feature_states_destroy`).
@(private = "file")
@(require_results)
take_layer :: proc(source: ^Source, source_layer_id: string, allocator: runtime.Allocator) -> Feature_States {
	key, features := delete_key(&source.states, source_layer_id)
	delete(key, allocator)
	return features
}

// Removes the feature and frees its state. `allocator` is the one that its ID
// came from.
@(private = "file")
remove_feature :: proc(features: ^Feature_States, feature_id: string, allocator: runtime.Allocator) {
	key, state := delete_key(features, feature_id)
	delete(key, allocator)
	mln_style.sorted_map_destroy(&state)
}

// Removes the source, which the store must have, and what `shared` holds of it.
@(private = "file")
remove_source :: proc(self: ^Feature_State_Store, source_id: string) {
	source, _ := mln_style.sorted_map_remove(&self.sources, source_id)
	source_destroy(&source, self.allocator)
	states := &support.arc_make_unique(&self.shared, shared_feature_states_by_source_clone).feature_states_by_source
	published, _ := mln_style.sorted_map_remove(states, source_id)
	source_feature_states_destroy(&published)
}
