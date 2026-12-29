#+test
#+private file
package mln_engine

import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// The feature state that a map keeps: without a style, across its style's
// changes, and through each call's selector. The facade package's
// integration tests draw it.

EMPTY_STYLE :: `{"version":8,"sources":{},"layers":[]}`
EMPTY_GEOJSON_SOURCE :: `{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}`

// Free it with `map_destroy`.
map_ :: proc(run_loop: ^Queue(struct {})) -> Map {
	file_source := stub_file_source_on_queue(run_loop, .Manual)
	return test_map(&file_source.file_source, MAP_OPTIONS_DEFAULT)
}

State_Entry :: struct {
	key:   string,
	state: mln_style.Feature_Value,
}

// A state of a copy of each of `entries`. Free it with
// `mln_style.sorted_map_destroy`, or give it to a map.
state :: proc(entries: []State_Entry) -> Feature_State {
	result := feature_state_make(context.allocator)
	for &entry in entries {
		mln_style.sorted_map_insert(&result, strings.clone(entry.key), mln_style.feature_value_clone(&entry.state))
	}
	return result
}

// The feature `id` of the source "points". Free it with
// `feature_state_selector_destroy`, or give it to one of this file's calls.
feature :: proc(id: string) -> Feature_State_Selector {
	return feature_state_selector_feature("points", mln_style.Identifier(strings.clone(id)))
}

// Every feature of the source "points". Free it as `feature`'s.
source :: proc() -> Feature_State_Selector {
	selector := feature("")
	if feature_id, ok := &selector.feature_id.?; ok {
		mln_style.identifier_destroy(feature_id)
	}
	selector.feature_id = nil
	return selector
}

// `map_set_feature_state`, which takes ownership of `selector` too.
set_feature_state :: proc(map_: ^Map, selector: Feature_State_Selector, state: Feature_State) -> mln_style.Error {
	selector := selector
	defer feature_state_selector_destroy(&selector)
	_, err := map_set_feature_state(map_, &selector, state)
	return err
}

// `map_remove_feature_state`, which takes ownership of `selector`.
remove_feature_state :: proc(map_: ^Map, selector: Feature_State_Selector) -> mln_style.Error {
	selector := selector
	defer feature_state_selector_destroy(&selector)
	_, err := map_remove_feature_state(map_, &selector)
	return err
}

// The error of `map_feature_state`, which takes ownership of
// `selector`; it frees the state that the call reads, if it doesn't fail.
feature_state_error :: proc(map_: ^Map, selector: Feature_State_Selector) -> mln_style.Error {
	selector := selector
	defer feature_state_selector_destroy(&selector)
	read, err := map_feature_state(map_, &selector)
	defer mln_style.sorted_map_destroy(&read)
	return err
}

// Takes ownership of `selector`; free the result with
// `mln_style.sorted_map_destroy`.
feature_state :: proc(
	t: ^testing.T,
	map_: ^Map,
	selector: Feature_State_Selector,
	loc := #caller_location,
) -> Feature_State {
	selector := selector
	defer feature_state_selector_destroy(&selector)
	read, err := map_feature_state(map_, &selector)
	unwrap(t, err, loc)
	return read
}

// Takes ownership of `selector`.
feature_state_is_empty :: proc(
	t: ^testing.T,
	map_: ^Map,
	selector: Feature_State_Selector,
	loc := #caller_location,
) -> bool {
	read := feature_state(t, map_, selector, loc)
	defer mln_style.sorted_map_destroy(&read)
	return mln_style.sorted_map_is_empty(&read)
}

// An error ends the test with its text.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// The map keeps state before it has a style, and each of its feature state
// calls checks its selector as the store's key (`Feature_State_Selector`'s
// own tests say which it refuses).
@(test)
map__tests__feature_state__the_map_keeps_state_without_a_style_and_checks_each_selector :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The kind of the error that a call has to give.
	kind :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) -> mln_style.Error_Kind {
		if err == nil {
			testing.fail_now(t, "the call succeeded", loc)
		}
		return err.kind
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	unwrap(t, set_feature_state(&map_, feature("a"), state({{"hover", true}})))
	{
		expected := state({{"hover", true}})
		defer mln_style.sorted_map_destroy(&expected)
		read := feature_state(t, &map_, feature("a"))
		defer mln_style.sorted_map_destroy(&read)
		testing.expect(t, feature_state_equal(&expected, &read))
	}
	unwrap(t, remove_feature_state(&map_, source()))
	testing.expect(t, feature_state_is_empty(t, &map_, feature("a")))

	null := state({{"n", mln_style.Feature_Value_Null{}}})
	testing.expect_value(t, kind(t, set_feature_state(&map_, source(), null)), mln_style.Error_Kind.Invalid_Argument)
	testing.expect_value(t, kind(t, feature_state_error(&map_, source())), mln_style.Error_Kind.Invalid_Argument)
	one_key := feature_state_selector_with_state_key(source(), "n")
	testing.expect_value(t, kind(t, remove_feature_state(&map_, one_key)), mln_style.Error_Kind.Invalid_Argument)
}

// A removed source takes its own state with it, and a style load every
// source's.
@(test)
map__tests__feature_state__a_style_load_and_a_removed_source_clear_the_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	other :: proc() -> Feature_State_Selector {
		return feature_state_selector_feature("other", u64(1))
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, EMPTY_STYLE)
	unwrap(t, map_add_source_json(&map_, "points", EMPTY_GEOJSON_SOURCE))
	unwrap(t, set_feature_state(&map_, feature("a"), state({{"n", u64(1)}})))
	unwrap(t, set_feature_state(&map_, other(), state({{"n", u64(2)}})))

	removed, was_removed := map_remove_source(&map_, "points")
	testing.expect(t, was_removed)
	mln_style.source_destroy(&removed)
	testing.expect(t, feature_state_is_empty(t, &map_, feature("a")))
	testing.expect(t, !feature_state_is_empty(t, &map_, other()))

	map_load_style_json(&map_, EMPTY_STYLE)
	testing.expect(t, feature_state_is_empty(t, &map_, other()))
}
