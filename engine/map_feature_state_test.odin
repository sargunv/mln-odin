#+test
#+private file
package mln_engine

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

State_Entry :: struct {
	key:   string,
	state: mln_style.Feature_Value,
}

// A state of a copy of each of `entries`. Free it with
// `mln_style.sorted_map_destroy`, or give it to a store.
state :: proc(entries: []State_Entry) -> mln_style.Feature_State {
	result := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	for &entry in entries {
		mln_style.sorted_map_insert(&result, strings.clone(entry.key), mln_style.feature_value_clone(&entry.state))
	}
	return result
}

state_equal :: proc(a, b: ^mln_style.Feature_State) -> bool {
	return mln_style.sorted_map_equal(a, b, mln_style.feature_value_equal)
}

shared_is_empty :: proc(store: ^Feature_State_Store) -> bool {
	shared := feature_state_store_shared(store)
	defer support.arc_release(shared)
	return mln_style.sorted_map_is_empty(&shared.feature_states_by_source)
}

get_is_empty :: proc(store: ^Feature_State_Store, source_id, source_layer_id, feature_id: string) -> bool {
	current := feature_state_store_get(store, source_id, source_layer_id, feature_id)
	defer mln_style.sorted_map_destroy(&current)
	return mln_style.sorted_map_is_empty(&current)
}

@(test)
map__feature_state__tests__state_merges_on_set_and_prunes_on_remove :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := feature_state_store_default()
	defer feature_state_store_destroy(&store)
	testing.expect(t, feature_state_store_set(&store, "points", "", "a", state({{"hover", true}})))
	testing.expect(t, feature_state_store_set(&store, "points", "", "a", state({{"count", u64(3)}})))
	testing.expect(t, !feature_state_store_set(&store, "points", "", "a", state({{"count", u64(3)}})))
	testing.expect(t, !feature_state_store_set(&store, "points", "", "a", state({})))
	expected := state({{"hover", true}, {"count", u64(3)}})
	defer mln_style.sorted_map_destroy(&expected)
	current := feature_state_store_get(&store, "points", "", "a")
	defer mln_style.sorted_map_destroy(&current)
	testing.expect(t, state_equal(&expected, &current))

	testing.expect(t, feature_state_store_remove(&store, "points", "", "a", "hover"))
	testing.expect(t, !feature_state_store_remove(&store, "points", "", "a", "hover"))
	testing.expect(t, feature_state_store_remove(&store, "points", "", "a", "count"))
	testing.expect(t, shared_is_empty(&store))
	testing.expect(t, !feature_state_store_remove(&store, "points", "", "a", nil))
	testing.expect(t, !feature_state_store_remove(&store, "points", "", nil, nil))
}

@(test)
map__feature_state__tests__a_removal_without_a_feature_takes_its_source_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := feature_state_store_default()
	defer feature_state_store_destroy(&store)
	for layer in ([3]string{"roads", "water", ""}) {
		feature_state_store_set(&store, "tiles", layer, "1", state({{"n", u64(1)}}))
	}
	testing.expect(t, feature_state_store_remove(&store, "tiles", "roads", nil, nil))
	testing.expect(t, get_is_empty(&store, "tiles", "roads", "1"))
	testing.expect(t, !get_is_empty(&store, "tiles", "water", "1"))
	testing.expect(t, feature_state_store_remove_source(&store, "tiles"))
	testing.expect(t, !feature_state_store_remove_source(&store, "tiles"))
	testing.expect(t, !feature_state_store_clear(&store))
}

@(test)
map__feature_state__tests__a_change_shares_the_sources_it_leaves_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The published states of a source; a missing one fails the test.
	source_states :: proc(
		t: ^testing.T,
		shared: ^Shared_Feature_States_By_Source,
		source_id: string,
		loc := #caller_location,
	) -> ^Source_Feature_States {
		states, ok := mln_style.sorted_map_index(&shared.feature_states_by_source, source_id)
		if !ok {
			testing.fail_now(t, "no entry found for key", loc)
		}
		return states
	}
	// Expects `expected` as the value of `n` of the feature 1, which has no
	// source layer.
	expect_n :: proc(
		t: ^testing.T,
		expected: mln_style.Feature_Value,
		states: ^Source_Feature_States,
		loc := #caller_location,
	) {
		expected := expected
		feature := source_feature_states_get(states, "", "1")
		defer mln_style.sorted_map_destroy(&feature)
		value, ok := mln_style.sorted_map_get(&feature, "n")
		testing.expect(t, ok && mln_style.feature_value_equal(&expected, value), loc = loc)
	}

	store := feature_state_store_default()
	defer feature_state_store_destroy(&store)
	feature_state_store_set(&store, "a", "", "1", state({{"n", u64(1)}}))
	feature_state_store_set(&store, "b", "", "1", state({{"n", u64(1)}}))
	before := feature_state_store_shared(&store)
	defer support.arc_release(before)
	// Nothing changes, so the update's state stays the same.
	feature_state_store_set(&store, "a", "", "1", state({{"n", u64(1)}}))
	feature_state_store_remove(&store, "a", "", "2", nil)
	{
		shared := feature_state_store_shared(&store)
		defer support.arc_release(shared)
		testing.expect(t, before == shared)
	}

	feature_state_store_set(&store, "a", "", "1", state({{"n", u64(2)}}))
	after := feature_state_store_shared(&store)
	defer support.arc_release(after)
	testing.expect(t, source_feature_states_ptr_eq(source_states(t, before, "b"), source_states(t, after, "b")))
	testing.expect(t, !source_feature_states_ptr_eq(source_states(t, before, "a"), source_states(t, after, "a")))
	expect_n(t, u64(1), source_states(t, before, "a"))
	expect_n(t, u64(2), source_states(t, after, "a"))
}

// A source's published state reads as the store does through every
// change, including those past the point where it starts again from
// the whole state.
@(test)
map__feature_state__tests__published_state_follows_the_store :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, store: ^Feature_State_Store, loc := #caller_location) {
		shared := feature_state_store_shared(store)
		defer support.arc_release(shared)
		for layer in ([2]string{"", "roads"}) {
			for id_ in 0 ..< 40 {
				id := fmt.tprint(id_)
				published: mln_style.Feature_State
				defer mln_style.sorted_map_destroy(&published)
				if states, ok := mln_style.sorted_map_get(&shared.feature_states_by_source, "s"); ok {
					published = source_feature_states_get(states, layer, id)
				}
				current := feature_state_store_get(store, "s", layer, id)
				defer mln_style.sorted_map_destroy(&current)
				testing.expectf(t, state_equal(&current, &published), "%s/%s", layer, id, loc = loc)
			}
		}
	}

	store := feature_state_store_default()
	defer feature_state_store_destroy(&store)
	for round in u64(0) ..< 200 {
		id := fmt.tprint(round * 7 % 40)
		layer := "roads" if round % 3 == 0 else ""
		switch round % 5 {
		case 0 ..= 2:
			feature_state_store_set(&store, "s", layer, id, state({{"n", round}, {"k", round % 2}}))
		case 3:
			feature_state_store_remove(&store, "s", layer, id, "k")
		case:
			feature_state_store_remove(&store, "s", layer, id, nil)
		}
		check(t, &store)
	}
	feature_state_store_remove(&store, "s", "roads", nil, nil)
	check(t, &store)
	feature_state_store_remove(&store, "s", "", nil, nil)
	check(t, &store)
	testing.expect(t, shared_is_empty(&store))
}

// A source's changes are published one by one, each holding the state before
// it, until 16 of them (or as many as the features with state) are behind the
// whole state; the next one is a whole state again.
@(test)
port__map__feature_state__a_source_starts_again_from_the_whole_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	for features in ([2]int{1, 20}) {
		store := feature_state_store_default()
		defer feature_state_store_destroy(&store)
		for i in 0 ..< features {
			feature_state_store_set(&store, "s", "", fmt.tprint(i), state({{"n", u64(0)}}))
		}
		bound := max(features, 16)
		// The changes since the whole state, which the first feature's was.
		behind := features - 1
		for change in 1 ..= 2 * bound + 5 {
			before := feature_state_store_shared(&store)
			defer support.arc_release(before)
			feature_state_store_set(&store, "s", "", "0", state({{"n", u64(change)}}))
			published, ok := mln_style.sorted_map_get(&before.feature_states_by_source, "s")
			testing.expect(t, ok)
			whole := behind == bound
			behind = 0 if whole else behind + 1
			references := support.arc_strong_count(published.newest)
			testing.expectf(t, references == (1 if whole else 2), "%d, %d: %d", features, change, references)
		}
	}
}

// A source layer goes with its last feature, while another keeps the source.
@(test)
port__map__feature_state__a_source_layer_goes_with_its_last_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	for key in ([2]Maybe(string){nil, "n"}) {
		store := feature_state_store_default()
		defer feature_state_store_destroy(&store)
		feature_state_store_set(&store, "s", "roads", "1", state({{"n", true}}))
		feature_state_store_set(&store, "s", "water", "1", state({{"n", true}}))
		testing.expect(t, feature_state_store_remove(&store, "s", "roads", "1", key))
		testing.expect(t, !feature_state_store_remove(&store, "s", "roads", nil, nil))
		testing.expect(t, !get_is_empty(&store, "s", "water", "1"))
	}
}
