package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"

// A render tile has no reference to its tile, so
// `source_feature_state_coalesce_changes` takes the source's rendered tiles
// from the tile store to set their feature state.

// What holds a source's feature state: a tile's buckets.
//
// An interface, which an implementation embeds.
@(private)
Feature_State_Target :: struct {
	vtable: ^Feature_State_Target_VTable,
}

@(private)
Feature_State_Target_VTable :: struct {
	// The `Source_Feature_State` version the buckets hold; 0 for buckets that have
	// none. Borrowed: valid until the target changes.
	feature_state_version: proc(self: ^Feature_State_Target) -> ^u64,
	// Brings the buckets to `states`, which it borrows, and adds those whose
	// vertex data changed to `changed`.
	set_feature_state:     proc(self: ^Feature_State_Target, states: ^Layer_Feature_States, changed: ^Changed_Buckets),
}

// No state, whose keys and values are freed with it. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
feature_state_make :: proc(allocator := context.allocator) -> mln_style.Feature_State {
	return mln_style.value_object_make(allocator)
}

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
feature_state_clone :: proc(
	self: ^mln_style.Feature_State,
	allocator := context.allocator,
) -> mln_style.Feature_State {
	return mln_style.value_object_clone(self, allocator)
}

@(require_results)
feature_state_equal :: proc(a, b: ^mln_style.Feature_State) -> bool {
	return mln_style.sorted_map_equal(a, b, mln_style.feature_value_equal)
}

// Returns memory from `allocator`; free it with `feature_states_destroy`.
@(require_results)
feature_states_clone :: proc(self: ^Feature_States, allocator := context.allocator) -> Feature_States {
	copy_ := make(Feature_States, allocator)
	for feature_id, &state in self {
		copy_[strings.clone(feature_id, allocator)] = feature_state_clone(&state, allocator)
	}
	return copy_
}

// The keys came from `allocator`.
feature_states_destroy :: proc(self: ^Feature_States, allocator := context.allocator) {
	for feature_id, &state in self {
		delete(feature_id, allocator)
		mln_style.sorted_map_destroy(&state)
	}
	delete(self^)
	self^ = nil
}

@(require_results)
feature_states_equal :: proc(a, b: ^Feature_States) -> bool {
	if len(a) != len(b) {
		return false
	}
	for feature_id, &state in a {
		other, ok := &b[feature_id]
		if !ok || !feature_state_equal(&state, other) {
			return false
		}
	}
	return true
}

// Returns memory from `allocator`; free it with `layer_feature_states_destroy`.
@(require_results)
layer_feature_states_clone :: proc(
	self: ^Layer_Feature_States,
	allocator := context.allocator,
) -> Layer_Feature_States {
	copy_ := make(Layer_Feature_States, allocator)
	for source_layer, &features in self {
		copy_[strings.clone(source_layer, allocator)] = feature_states_clone(&features, allocator)
	}
	return copy_
}

// The keys, here and in the values, came from `allocator`.
layer_feature_states_destroy :: proc(self: ^Layer_Feature_States, allocator := context.allocator) {
	for source_layer, &features in self {
		delete(source_layer, allocator)
		feature_states_destroy(&features, allocator)
	}
	delete(self^)
	self^ = nil
}

// The feature state of a map's sources, as the map's updates carry it: by
// source ID, the state of each source layer's features, where the empty
// source layer stands for none. A source without state has no entry. An
// update shares the state of the sources it leaves alone with the update
// before.
//
// Make one with `feature_states_by_source_default`; free it with
// `mln_style.sorted_map_destroy`.
@(private)
Feature_States_By_Source :: mln_style.Sorted_Map(string, Source_Feature_States)

// No source has state. Returns memory from `allocator`, from which the keys
// inserted later must be too; free it with `mln_style.sorted_map_destroy`.
@(require_results)
feature_states_by_source_default :: proc(allocator := context.allocator) -> Feature_States_By_Source {
	return mln_style.sorted_map_make(
		string,
		Source_Feature_States,
		mln_style.value_object_destroy_key,
		source_feature_states_destroy,
		allocator = allocator,
	)
}

// What a map and its updates share, copied on write (`support.arc_make_unique`
// with `shared_feature_states_by_source_clone`). Make one with
// `shared_feature_states_by_source_create`. Crosses threads.
@(private)
Shared_Feature_States_By_Source :: struct {
	using arc:                support.Arc,
	feature_states_by_source: Feature_States_By_Source, // Owned.
}

// One strong reference to `states`, which it takes ownership of. Returns memory
// from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_feature_states_by_source_create :: proc(
	states: Feature_States_By_Source,
	allocator := context.allocator,
) -> ^Shared_Feature_States_By_Source {
	return support.arc_create(
		Shared_Feature_States_By_Source{feature_states_by_source = states},
		proc(self: ^Shared_Feature_States_By_Source) {
			mln_style.sorted_map_destroy(&self.feature_states_by_source)
		},
		allocator,
	)
}

// The copy `support.arc_make_unique` makes of a shared value: one strong
// reference to a map with the same IDs that shares each source's state, from
// the allocator of `src`'s block.
@(private, require_results)
shared_feature_states_by_source_clone :: proc(
	src: ^Shared_Feature_States_By_Source,
) -> ^Shared_Feature_States_By_Source {
	states := mln_style.sorted_map_clone(
		&src.feature_states_by_source,
		mln_style.value_object_clone_key,
		proc(value: ^Source_Feature_States, allocator: runtime.Allocator) -> Source_Feature_States {
			return source_feature_states_clone(value)
		},
		src.arc.allocator,
	)
	return shared_feature_states_by_source_create(states, src.arc.allocator)
}

// A source's feature state, as of its newest change: a whole state, and the
// changes made since it, newest first. A renderer that holds an older
// value of the same source applies only the changes in between.
//
// Cloning is cheap: the state and its changes are shared. The zero value holds
// nothing and is no state: make one with `source_feature_states_make` or
// `source_feature_states_with_change`; free it with
// `source_feature_states_destroy`. Crosses threads.
@(private)
Source_Feature_States :: struct {
	newest: ^Shared_States_Node, // Strong.
}

// What the node owns is from the block's allocator, `arc.allocator`.
@(private = "file")
Shared_States_Node :: struct {
	using arc:   support.Arc,
	states_node: States_Node, // Owned.
}

@(private = "file")
States_Node :: union #no_nil {
	Layer_Feature_States, // The whole state.
	States_Node_Change,
}

// One feature's new state, empty for none.
@(private = "file")
States_Node_Change :: struct {
	source_layer: string, // Owned.
	feature_id:   string, // Owned.
	state:        mln_style.Feature_State, // Owned.
	previous:     Source_Feature_States, // Owned.
}

@(private = "file")
empty_states_made: struct {
	once:  sync.Once, // makes `value`, from `support.process_allocator()`
	value: Source_Feature_States, // Owned; never freed.
}

// The empty whole state, which `states_node_destroy` leaves in each node it
// takes apart.
//
// Made on the first call. Borrowed: valid for the process.
@(private = "file", require_results)
empty_states :: proc() -> ^Source_Feature_States {
	sync.once_do(&empty_states_made.once, proc() {
		allocator := support.process_allocator()
		empty_states_made.value = source_feature_states_make(make(Layer_Feature_States, allocator), allocator)
	})
	return &empty_states_made.value
}

// One feature's new state in a chain of changes.
@(private = "file")
Change :: struct {
	source_layer: string, // Borrowed: valid while the chain lives.
	feature_id:   string, // Borrowed: valid while the chain lives.
	state:        ^mln_style.Feature_State, // Borrowed: valid while the chain lives.
}

// The state `states`, whole. Takes ownership of `states`, which came from
// `allocator`. Returns memory from `allocator`; free it with
// `source_feature_states_destroy`.
@(private, require_results)
source_feature_states_make :: proc(
	states: Layer_Feature_States,
	allocator := context.allocator,
) -> Source_Feature_States {
	return {newest = shared_states_node_create(states, allocator)}
}

// Another reference to the same value. Free it with
// `source_feature_states_destroy`.
@(private, require_results)
source_feature_states_clone :: proc(self: ^Source_Feature_States) -> Source_Feature_States {
	return {newest = support.arc_clone(self.newest)}
}

@(private)
source_feature_states_destroy :: proc(self: ^Source_Feature_States) {
	if self.newest == nil {
		return
	}
	support.arc_release(self.newest)
	self^ = {}
}

// This state with the feature `feature_id` of `source_layer` taking
// `state`, the whole of its new state, empty for none. Takes ownership of
// `state`, which came from `allocator`, and copies the IDs. Returns memory from
// `allocator`; free it with `source_feature_states_destroy`.
@(private, require_results)
source_feature_states_with_change :: proc(
	self: ^Source_Feature_States,
	source_layer: string,
	feature_id: string,
	state: mln_style.Feature_State,
	allocator := context.allocator,
) -> Source_Feature_States {
	return {
		newest = shared_states_node_create(
			States_Node_Change {
				source_layer = strings.clone(source_layer, allocator),
				feature_id = strings.clone(feature_id, allocator),
				state = state,
				previous = source_feature_states_clone(self),
			},
			allocator,
		),
	}
}

when ODIN_TEST {
	// Whether `self` and `other` are the same value, not just equal ones.
	@(private, require_results)
	source_feature_states_ptr_eq :: proc(self: ^Source_Feature_States, other: ^Source_Feature_States) -> bool {
		return self.newest == other.newest
	}

	// The feature's state, empty when it has none. Walks the changes since
	// the whole state, so it costs as many steps as there are changes. Returns
	// memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
	@(private, require_results)
	source_feature_states_get :: proc(
		self: ^Source_Feature_States,
		source_layer: string,
		feature_id: string,
		allocator := context.allocator,
	) -> mln_style.Feature_State {
		node := self
		for {
			switch &n in node.newest.states_node {
			case Layer_Feature_States:
				state := feature_of(&n, source_layer, feature_id)
				return feature_state_clone(state, allocator) if state != nil else feature_state_make(allocator)
			case States_Node_Change:
				if n.source_layer == source_layer && n.feature_id == feature_id {
					return feature_state_clone(&n.state, allocator)
				}
				node = &n.previous
			}
		}
	}
}

// The whole state this one builds on, and the changes since it, oldest
// first. Both borrow from `self`; the list is from `allocator`, freed with
// `delete`.
@(private = "file", require_results)
source_feature_states_base :: proc(
	self: ^Source_Feature_States,
	allocator := context.allocator,
) -> (
	states: ^Layer_Feature_States,
	changes: []Change,
) {
	newer := make([dynamic]Change, allocator)
	node := self
	for {
		switch &n in node.newest.states_node {
		case Layer_Feature_States:
			slice.reverse(newer[:])
			return &n, newer[:]
		case States_Node_Change:
			append(&newer, Change{n.source_layer, n.feature_id, &n.state})
			node = &n.previous
		}
	}
}

// The changes from `older` to this state, oldest first; `ok` is false when
// this state doesn't build on `older` through changes alone. They borrow from
// `self`; the list is from `allocator`, freed with `delete`.
@(private = "file", require_results)
source_feature_states_changes_since :: proc(
	self: ^Source_Feature_States,
	older: ^Source_Feature_States,
	allocator := context.allocator,
) -> (
	changes: []Change,
	ok: bool,
) {
	newer := make([dynamic]Change, allocator)
	defer if !ok {
		delete(newer)
	}
	node := self
	for node.newest != older.newest {
		change := (&node.newest.states_node.(States_Node_Change)) or_return
		append(&newer, Change{change.source_layer, change.feature_id, &change.state})
		node = &change.previous
	}
	slice.reverse(newer[:])
	return newer[:], true
}

// Destroys a chain of changes one node at a time, not by recursion, which a
// long chain would overflow the stack with. What the node owns came from
// `allocator`, the one of its block.
@(private = "file")
states_node_destroy :: proc(self: ^States_Node, allocator: runtime.Allocator) {
	if change, ok := &self.(States_Node_Change); ok {
		next := change.previous
		change.previous = source_feature_states_clone(empty_states())
		// Each node that only this chain holds gives up its previous one before
		// it is destroyed, which so doesn't recurse.
		for {
			next_allocator := next.newest.arc.allocator
			node, unwrapped := support.arc_try_take(next.newest)
			if !unwrapped {
				source_feature_states_destroy(&next)
				break
			}
			next_change, is_change := &node.states_node.(States_Node_Change)
			if !is_change {
				states_node_destroy_fields(&node.states_node, next_allocator)
				break
			}
			next = next_change.previous
			next_change.previous = source_feature_states_clone(empty_states())
			states_node_destroy_fields(&node.states_node, next_allocator)
		}
	}
	states_node_destroy_fields(self, allocator)
}

// Make one with `source_feature_state_make`; free it with
// `source_feature_state_destroy`.
@(private)
Source_Feature_State :: struct {
	current_states:      Layer_Feature_States, // Owned.
	state_changes:       Layer_Feature_States, // Owned.
	deleted_states:      Layer_Feature_States, // Owned.
	// Goes up in each `source_feature_state_coalesce_changes` call that has
	// changes.
	version:             u64,
	// The state that `source_feature_state_set_states` last gave the source.
	given:               Maybe(Source_Feature_States), // Owned.
	// Whether the renderer's own calls changed the state since the source
	// was last given a state whole, so it no longer holds `given` alone.
	changed_since_given: bool,
	// What the states and their keys are from.
	allocator:           runtime.Allocator,
}

// No state. Returns memory from `allocator`; free it with
// `source_feature_state_destroy`.
@(private, require_results)
source_feature_state_make :: proc(allocator := context.allocator) -> Source_Feature_State {
	return {
		current_states = make(Layer_Feature_States, allocator),
		state_changes = make(Layer_Feature_States, allocator),
		deleted_states = make(Layer_Feature_States, allocator),
		allocator = allocator,
	}
}

@(private)
source_feature_state_destroy :: proc(self: ^Source_Feature_State) {
	layer_feature_states_destroy(&self.current_states, self.allocator)
	layer_feature_states_destroy(&self.state_changes, self.allocator)
	layer_feature_states_destroy(&self.deleted_states, self.allocator)
	if given, ok := &self.given.?; ok {
		source_feature_states_destroy(given)
	}
	self^ = {}
}

// Queues the keys of `new_state`, which it copies, as changes of the feature's
// state.
@(private)
source_feature_state_update_state :: proc(
	self: ^Source_Feature_State,
	source_layer_id: Maybe(string),
	feature_id: string,
	new_state: ^mln_style.Feature_State,
) {
	self.changed_since_given = true
	source_layer := source_layer_id.? or_else ""
	it := mln_style.sorted_map_iter(new_state)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		layer_states := layer_entry(&self.state_changes, source_layer, self.allocator)
		feature_state := feature_entry(layer_states, feature_id, self.allocator)
		insert_member(feature_state, key, mln_style.feature_value_clone(value, self.allocator), self.allocator)
	}
	// `source_feature_state_coalesce_changes` applies removals after changes,
	// so a removal queued before this change would undo it.
	source_feature_state_cancel_queued_removals(self, source_layer, feature_id, new_state)
}

// Narrows the queued removals of `feature_id` so they don't cover the
// keys of `new_state`. A removal of the whole layer or feature becomes a
// removal of the other current state.
@(private = "file")
source_feature_state_cancel_queued_removals :: proc(
	self: ^Source_Feature_State,
	source_layer: string,
	feature_id: string,
	new_state: ^mln_style.Feature_State,
) {
	feature_deletions := &self.deleted_states[source_layer]
	if feature_deletions == nil {
		return
	}
	current_layer := &self.current_states[source_layer]
	removal_of_keys_not_in_new_state :: proc(
		current_layer: ^Feature_States,
		feature_id: string,
		new_state: ^mln_style.Feature_State,
		allocator: runtime.Allocator,
	) -> mln_style.Feature_State {
		removal := feature_state_make(allocator)
		current := &current_layer[feature_id] if current_layer != nil else nil
		if current != nil {
			for key in mln_style.sorted_map_keys(current) {
				if !mln_style.sorted_map_contains_key(new_state, key) {
					insert_member(&removal, key, {}, allocator)
				}
			}
		}
		return removal
	}
	if len(feature_deletions) == 0 {
		if current_layer != nil {
			for other in current_layer {
				if other != feature_id {
					insert_feature(feature_deletions, other, feature_state_make(self.allocator), self.allocator)
				}
			}
		}
		removal := removal_of_keys_not_in_new_state(current_layer, feature_id, new_state, self.allocator)
		if !mln_style.sorted_map_is_empty(&removal) {
			insert_feature(feature_deletions, feature_id, removal, self.allocator)
		} else {
			mln_style.sorted_map_destroy(&removal)
		}
	} else if deleted_keys, ok := &feature_deletions[feature_id]; ok {
		if mln_style.sorted_map_is_empty(deleted_keys) {
			mln_style.sorted_map_destroy(deleted_keys)
			deleted_keys^ = removal_of_keys_not_in_new_state(current_layer, feature_id, new_state, self.allocator)
		} else {
			for key in mln_style.sorted_map_keys(new_state) {
				remove_member(deleted_keys, key, self.allocator)
			}
		}
		if mln_style.sorted_map_is_empty(deleted_keys) {
			remove_feature(feature_deletions, feature_id, self.allocator)
		}
	}
	if len(feature_deletions) == 0 {
		remove_layer(&self.deleted_states, source_layer, self.allocator)
	}
}

// Makes the source's state `states`, nil for no state, as of the next
// `source_feature_state_coalesce_changes`, in place of whatever it held or had
// queued. A source given the same `states` again changes nothing, so a map's
// update can give every source its state each time. A state that builds
// on the one given before, by changes alone, costs only those changes. Borrows
// `states` and keeps a reference of its own.
@(private)
source_feature_state_set_states :: proc(self: ^Source_Feature_State, states: ^Source_Feature_States) {
	given, was_given := &self.given.?
	changes: []Change
	by_changes: bool
	switch {
	case !was_given && states == nil:
		return
	case was_given && states != nil && given.newest == states.newest:
		return
	case was_given && states != nil && !self.changed_since_given:
		changes, by_changes = source_feature_states_changes_since(states, given, context.temp_allocator)
	}
	if by_changes {
		for change in changes {
			source_feature_state_retarget_feature(self, change.source_layer, change.feature_id, change.state)
		}
	} else {
		source_feature_state_set_whole_states(self, states)
	}
	replaced := self.given
	self.given = source_feature_states_clone(states) if states != nil else nil
	if old, ok := &replaced.?; ok {
		source_feature_states_destroy(old)
	}
}

// Queues the changes and removals that take the current state to
// `states`, nil for no state, in place of whatever was queued.
@(private = "file")
source_feature_state_set_whole_states :: proc(self: ^Source_Feature_State, states: ^Source_Feature_States) {
	// A changed feature: its source layer and ID.
	Changed_Key :: struct {
		source_layer: string,
		feature_id:   string,
	}

	self.changed_since_given = false
	clear_layers(&self.state_changes, self.allocator)
	clear_layers(&self.deleted_states, self.allocator)
	empty: Layer_Feature_States
	base := &empty
	changes: []Change
	if states != nil {
		base, changes = source_feature_states_base(states, context.temp_allocator)
	}
	// The features the changes leave alone take their base state, and
	// each changed feature its newest.
	changed := make(map[Changed_Key]^mln_style.Feature_State, context.temp_allocator)
	for change in changes {
		changed[{change.source_layer, change.feature_id}] = change.state
	}

	for source_layer, &features in base {
		for feature_id, &state in features {
			if (Changed_Key{source_layer, feature_id}) not_in changed {
				source_feature_state_queue_feature_diff(self, source_layer, feature_id, &state)
			}
		}
	}
	for key, state in changed {
		source_feature_state_queue_feature_diff(self, key.source_layer, key.feature_id, state)
	}
	// The features whose state goes whole. An empty removal map would
	// remove the whole source layer, so each entry names its feature.
	for source_layer, &features in self.current_states {
		for feature_id, &current in features {
			if mln_style.sorted_map_is_empty(&current) {
				continue
			}
			target, is_changed := changed[{source_layer, feature_id}]
			if !is_changed {
				target = feature_of(base, source_layer, feature_id)
			}
			if target == nil || mln_style.sorted_map_is_empty(target) {
				insert_feature(
					layer_entry(&self.deleted_states, source_layer, self.allocator),
					feature_id,
					feature_state_make(self.allocator),
					self.allocator,
				)
			}
		}
	}
}

// Queues what takes the feature's current state to `state`, which an
// empty state leaves to the removals of features whose state goes
// whole.
@(private = "file")
source_feature_state_queue_feature_diff :: proc(
	self: ^Source_Feature_State,
	source_layer: string,
	feature_id: string,
	state: ^mln_style.Feature_State,
) {
	current := feature_of(&self.current_states, source_layer, feature_id)
	changed := feature_state_make(self.allocator)
	it := mln_style.sorted_map_iter(state)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		if current != nil {
			held, ok := mln_style.sorted_map_get(current, key)
			if ok && mln_style.feature_value_equal(held, value) {
				continue
			}
		}
		insert_member(&changed, key, mln_style.feature_value_clone(value, self.allocator), self.allocator)
	}
	removed := feature_state_make(self.allocator)
	if current != nil {
		for key in mln_style.sorted_map_keys(current) {
			if !mln_style.sorted_map_contains_key(state, key) {
				insert_member(&removed, key, {}, self.allocator)
			}
		}
	}
	if !mln_style.sorted_map_is_empty(&changed) {
		insert_feature(
			layer_entry(&self.state_changes, source_layer, self.allocator),
			feature_id,
			changed,
			self.allocator,
		)
	} else {
		mln_style.sorted_map_destroy(&changed)
	}
	// An empty state removes every key below.
	if !mln_style.sorted_map_is_empty(&removed) && !mln_style.sorted_map_is_empty(state) {
		insert_feature(
			layer_entry(&self.deleted_states, source_layer, self.allocator),
			feature_id,
			removed,
			self.allocator,
		)
	} else {
		mln_style.sorted_map_destroy(&removed)
	}
}

// Makes the feature's state `state`, empty for none, in place of what
// was queued for it. Only the map's states are queued here, so no
// removal covers a whole source layer.
@(private = "file")
source_feature_state_retarget_feature :: proc(
	self: ^Source_Feature_State,
	source_layer: string,
	feature_id: string,
	state: ^mln_style.Feature_State,
) {
	if layer, ok := &self.state_changes[source_layer]; ok {
		remove_feature(layer, feature_id, self.allocator)
		if len(layer) == 0 {
			remove_layer(&self.state_changes, source_layer, self.allocator)
		}
	}
	if layer, ok := &self.deleted_states[source_layer]; ok {
		remove_feature(layer, feature_id, self.allocator)
		if len(layer) == 0 {
			remove_layer(&self.deleted_states, source_layer, self.allocator)
		}
	}
	source_feature_state_queue_feature_diff(self, source_layer, feature_id, state)
	current := feature_of(&self.current_states, source_layer, feature_id)
	if mln_style.sorted_map_is_empty(state) && current != nil && !mln_style.sorted_map_is_empty(current) {
		insert_feature(
			layer_entry(&self.deleted_states, source_layer, self.allocator),
			feature_id,
			feature_state_make(self.allocator),
			self.allocator,
		)
	}
}

// The feature's state with what is queued for it, empty when it has none.
// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
source_feature_state_state :: proc(
	self: ^Source_Feature_State,
	source_layer_id: Maybe(string),
	feature_id: string,
	allocator := context.allocator,
) -> mln_style.Feature_State {
	source_layer := source_layer_id.? or_else ""
	current := feature_of(&self.current_states, source_layer, feature_id)
	changes := feature_of(&self.state_changes, source_layer, feature_id)
	// A queued removal never covers a key with a queued change, so the
	// result is the current state less the removals, plus the changes.
	result := feature_state_clone(changes, allocator) if changes != nil else feature_state_make(allocator)
	layer_deletions := &self.deleted_states[source_layer]
	deleted_keys := &layer_deletions[feature_id] if layer_deletions != nil else nil
	all_removed :=
		(layer_deletions != nil && len(layer_deletions) == 0) ||
		(deleted_keys != nil && mln_style.sorted_map_is_empty(deleted_keys))
	if !all_removed && current != nil {
		it := mln_style.sorted_map_iter(current)
		for key, value in mln_style.sorted_map_iter_next(&it) {
			if deleted_keys != nil && mln_style.sorted_map_contains_key(deleted_keys, key) {
				continue
			}
			if !mln_style.sorted_map_contains_key(&result, key) {
				insert_member(&result, key, mln_style.feature_value_clone(value, allocator), allocator)
			}
		}
	}
	return result
}

// Folds the queued changes and deletions into the current states and brings
// each tile's buckets up to date. A tile that holds the previous version gets
// this frame's changes; a tile with new buckets, or one that was not rendered
// in a frame with changes, gets the whole state; a tile that is up to date gets
// nothing. The buckets whose vertex data changed go in `changed`. A tile that
// is in `tiles` more than once gets nothing after the first.
@(private)
source_feature_state_coalesce_changes :: proc(
	self: ^Source_Feature_State,
	tiles: []^Feature_State_Target,
	changed: ^Changed_Buckets,
) {
	changes := make(Layer_Feature_States, self.allocator)
	defer layer_feature_states_destroy(&changes, self.allocator)
	state_changes := self.state_changes
	self.state_changes = make(Layer_Feature_States, self.allocator)
	defer layer_feature_states_destroy(&state_changes, self.allocator)
	for source_layer, &layer_state_changes in state_changes {
		layer_states := layer_entry(&changes, source_layer, self.allocator)
		for feature_id, &feature_state_changes in layer_state_changes {
			current := feature_entry(
				layer_entry(&self.current_states, source_layer, self.allocator),
				feature_id,
				self.allocator,
			)
			it := mln_style.sorted_map_iter(&feature_state_changes)
			for state_key, state_val in mln_style.sorted_map_iter_next(&it) {
				insert_member(
					current,
					state_key,
					mln_style.feature_value_clone(state_val, self.allocator),
					self.allocator,
				)
			}
			insert_feature(layer_states, feature_id, feature_state_clone(current, self.allocator), self.allocator)
		}
	}

	deleted_states := self.deleted_states
	self.deleted_states = make(Layer_Feature_States, self.allocator)
	defer layer_feature_states_destroy(&deleted_states, self.allocator)
	for source_layer, &layer_deleted_states in deleted_states {
		layer_states := layer_entry(&changes, source_layer, self.allocator)
		current_layer := layer_entry(&self.current_states, source_layer, self.allocator)
		if len(layer_deleted_states) == 0 {
			for feature_id, &current in current_layer {
				insert_feature(layer_states, feature_id, feature_state_make(self.allocator), self.allocator)
				mln_style.sorted_map_destroy(&current)
				current = feature_state_make(self.allocator)
			}
		} else {
			for feature_id, &deleted_keys in layer_deleted_states {
				delete_whole_feature_state := mln_style.sorted_map_is_empty(&deleted_keys)
				current := feature_entry(current_layer, feature_id, self.allocator)
				if delete_whole_feature_state {
					mln_style.sorted_map_destroy(current)
					current^ = feature_state_make(self.allocator)
				} else {
					for state_key in mln_style.sorted_map_keys(&deleted_keys) {
						remove_member(current, state_key, self.allocator)
					}
				}
				insert_feature(layer_states, feature_id, feature_state_clone(current, self.allocator), self.allocator)
			}
		}
	}

	if len(changes) != 0 {
		self.version += 1
	}

	for tile in tiles {
		tile_version := tile.vtable.feature_state_version(tile)
		if tile_version^ == self.version {
			continue
		}
		previous := len(changes) != 0 && tile_version^ != 0 && tile_version^ + 1 == self.version
		tile.vtable.set_feature_state(tile, &changes if previous else &self.current_states, changed)
		tile_version^ = self.version
	}
}

// Queues the removal of the feature's `state_key`, of its whole state without
// `state_key`, or of the state of every feature of the source layer without
// `feature_id`.
@(private)
source_feature_state_remove_state :: proc(
	self: ^Source_Feature_State,
	source_layer_id: Maybe(string),
	feature_id: Maybe(string),
	state_key: Maybe(string),
) {
	self.changed_since_given = true
	source_layer := source_layer_id.? or_else ""

	layer_deletions := &self.deleted_states[source_layer]
	if layer_deletions != nil && len(layer_deletions) == 0 {
		return
	}

	feature, has_feature := feature_id.?
	key, has_key := state_key.?
	switch {
	case has_feature && has_key:
		feature_deletions := &layer_deletions[feature] if layer_deletions != nil else nil
		if feature_deletions != nil && mln_style.sorted_map_is_empty(feature_deletions) {
			return
		}
		insert_member(
			feature_entry(layer_entry(&self.deleted_states, source_layer, self.allocator), feature, self.allocator),
			key,
			{},
			self.allocator,
		)
	case has_feature:
		insert_feature(
			layer_entry(&self.deleted_states, source_layer, self.allocator),
			feature,
			feature_state_make(self.allocator),
			self.allocator,
		)
	case:
		layer := layer_entry(&self.deleted_states, source_layer, self.allocator)
		feature_states_destroy(layer, self.allocator)
		layer^ = make(Feature_States, self.allocator)
	}
	// A later change turns this removal into removals of the current
	// state, which don't cover queued changes.
	source_feature_state_cancel_queued_changes(self, source_layer, feature_id, state_key)
}

// Drops the queued changes that a removal covers.
@(private = "file")
source_feature_state_cancel_queued_changes :: proc(
	self: ^Source_Feature_State,
	source_layer: string,
	feature_id: Maybe(string),
	state_key: Maybe(string),
) {
	feature, has_feature := feature_id.?
	if !has_feature {
		remove_layer(&self.state_changes, source_layer, self.allocator)
		return
	}
	layer_changes := &self.state_changes[source_layer]
	if layer_changes == nil {
		return
	}
	if key, has_key := state_key.?; has_key {
		if feature_changes, ok := &layer_changes[feature]; ok {
			remove_member(feature_changes, key, self.allocator)
			if mln_style.sorted_map_is_empty(feature_changes) {
				remove_feature(layer_changes, feature, self.allocator)
			}
		}
	} else {
		remove_feature(layer_changes, feature, self.allocator)
	}
}

@(private = "file", require_results)
shared_states_node_create :: proc(node: States_Node, allocator: runtime.Allocator) -> ^Shared_States_Node {
	return support.arc_create(Shared_States_Node{states_node = node}, proc(self: ^Shared_States_Node) {
			states_node_destroy(&self.states_node, self.allocator)
		}, allocator)
}

// Destroys what the node itself owns, and releases the node before it.
@(private = "file")
states_node_destroy_fields :: proc(self: ^States_Node, allocator: runtime.Allocator) {
	switch &n in self {
	case Layer_Feature_States:
		layer_feature_states_destroy(&n, allocator)
	case States_Node_Change:
		delete(n.source_layer, allocator)
		delete(n.feature_id, allocator)
		mln_style.sorted_map_destroy(&n.state)
		source_feature_states_destroy(&n.previous)
	}
	self^ = {}
}

// The feature's state, or nil without one. Borrowed: valid until the map
// changes.
@(private = "file", require_results)
feature_of :: proc(
	states: ^Layer_Feature_States,
	source_layer: string,
	feature_id: string,
) -> ^mln_style.Feature_State {
	layer := &states[source_layer]
	return &layer[feature_id] if layer != nil else nil
}

// The layer's features, which it adds without any if the layer isn't there.
@(private = "file")
layer_entry :: proc(
	states: ^Layer_Feature_States,
	source_layer: string,
	allocator: runtime.Allocator,
) -> ^Feature_States {
	if layer, ok := &states[source_layer]; ok {
		return layer
	}
	states[strings.clone(source_layer, allocator)] = make(Feature_States, allocator)
	return &states[source_layer]
}

// The feature's state, which it adds empty if the feature isn't there.
@(private = "file")
feature_entry :: proc(
	features: ^Feature_States,
	feature_id: string,
	allocator: runtime.Allocator,
) -> ^mln_style.Feature_State {
	if state, ok := &features[feature_id]; ok {
		return state
	}
	features[strings.clone(feature_id, allocator)] = feature_state_make(allocator)
	return &features[feature_id]
}

// Replaces the feature's state. Takes ownership of `state`.
@(private = "file")
insert_feature :: proc(
	features: ^Feature_States,
	feature_id: string,
	state: mln_style.Feature_State,
	allocator: runtime.Allocator,
) {
	if current, ok := &features[feature_id]; ok {
		mln_style.sorted_map_destroy(current)
		current^ = state
		return
	}
	features[strings.clone(feature_id, allocator)] = state
}

// Takes ownership of `value`.
@(private = "file")
insert_member :: proc(
	state: ^mln_style.Feature_State,
	key: string,
	value: mln_style.Feature_Value,
	allocator: runtime.Allocator,
) {
	old, _ := mln_style.sorted_map_insert(state, strings.clone(key, allocator), value)
	mln_style.feature_value_destroy(&old, allocator)
}

@(private = "file")
remove_member :: proc(state: ^mln_style.Feature_State, key: string, allocator: runtime.Allocator) {
	old, _ := mln_style.sorted_map_remove(state, key)
	mln_style.feature_value_destroy(&old, allocator)
}

@(private = "file")
remove_feature :: proc(features: ^Feature_States, feature_id: string, allocator: runtime.Allocator) {
	key, state := delete_key(features, feature_id)
	delete(key, allocator)
	mln_style.sorted_map_destroy(&state)
}

@(private = "file")
remove_layer :: proc(states: ^Layer_Feature_States, source_layer: string, allocator: runtime.Allocator) {
	key, features := delete_key(states, source_layer)
	delete(key, allocator)
	feature_states_destroy(&features, allocator)
}

@(private = "file")
clear_layers :: proc(states: ^Layer_Feature_States, allocator: runtime.Allocator) {
	for source_layer, &features in states {
		delete(source_layer, allocator)
		feature_states_destroy(&features, allocator)
	}
	clear(states)
}
