#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Free it with `stub_tile_destroy`.
Stub_Tile :: struct {
	feature_state_target: Feature_State_Target,
	version:              u64,
	applied:              [dynamic]Layer_Feature_States, // Owned. Cell: single-thread
}

@(rodata)
stub_tile_vtable := Feature_State_Target_VTable {
	feature_state_version = stub_tile_feature_state_version,
	set_feature_state     = stub_tile_set_feature_state,
}

stub_tile_make :: proc() -> Stub_Tile {
	return {feature_state_target = {vtable = &stub_tile_vtable}, applied = make([dynamic]Layer_Feature_States)}
}

stub_tile_destroy :: proc(self: ^Stub_Tile) {
	support.destroy_list(&self.applied, layer_feature_states_destroy)
	self^ = {}
}

// The states that the tile was given, each feature's last. Free it with
// `feature_states_destroy`.
stub_tile_drawn :: proc(self: ^Stub_Tile) -> Feature_States {
	drawn := make(Feature_States)
	for &applied in self.applied {
		extend(&drawn, &applied["layer"])
	}
	emptied := make([dynamic]string, context.temp_allocator)
	for feature, &state in drawn {
		if mln_style.sorted_map_is_empty(&state) {
			append(&emptied, feature)
		}
	}
	for feature in emptied {
		remove(&drawn, feature)
	}
	return drawn
}

stub_tile_feature_state_version :: proc(self: ^Feature_State_Target) -> ^u64 {
	return &container_of(self, Stub_Tile, "feature_state_target").version
}

stub_tile_set_feature_state :: proc(
	self: ^Feature_State_Target,
	states: ^Layer_Feature_States,
	_changed: ^Changed_Buckets,
) {
	append(&container_of(self, Stub_Tile, "feature_state_target").applied, layer_feature_states_clone(states))
}

// Takes ownership of `state`.
insert :: proc(states: ^Feature_States, feature: string, state: mln_style.Feature_State) {
	if current, ok := &states[feature]; ok {
		mln_style.sorted_map_destroy(current)
		current^ = state
		return
	}
	states[strings.clone(feature)] = state
}

remove :: proc(states: ^Feature_States, feature: string) {
	key, state := delete_key(states, feature)
	delete(key)
	mln_style.sorted_map_destroy(&state)
}

// Adds copies of what `other` has; nil adds nothing.
extend :: proc(states: ^Feature_States, other: ^Feature_States) {
	if other == nil {
		return
	}
	for feature, &state in other {
		insert(states, feature, feature_state_clone(&state))
	}
}

// A copy of the feature's state, empty without one. Free it with
// `mln_style.sorted_map_destroy`.
get_or_default :: proc(states: ^Feature_States, feature: string) -> mln_style.Feature_State {
	if state, ok := &states[feature]; ok {
		return feature_state_clone(state)
	}
	return feature_state_make()
}

// Replaces the value of a key the state has. Takes ownership of `value`.
insert_value :: proc(state: ^mln_style.Feature_State, key: string, value: mln_style.Feature_Value) {
	old, _ := mln_style.sorted_map_insert(state, strings.clone(key), value)
	mln_style.feature_value_destroy(&old)
}

// One `(key, text)` of `feature_states`.
Feature_States_Entry :: struct {
	key:  string,
	text: string,
}

// The options for one feature's state that `states_of` combines. Free it with
// `options_destroy`.
feature_states :: proc() -> []mln_style.Feature_State {
	entries := [5][]Feature_States_Entry{{}, {{"a", "x"}}, {{"a", "y"}}, {{"a", "x"}, {"b", "x"}}, {{"b", "y"}}}
	options := make([dynamic]mln_style.Feature_State)
	for option in entries {
		state := feature_state_make()
		for entry in option {
			insert_value(&state, entry.key, mln_style.feature_value_from_string(entry.text))
		}
		append(&options, state)
	}
	return options[:]
}

options_destroy :: proc(options: ^[]mln_style.Feature_State) {
	for &state in options {
		mln_style.sorted_map_destroy(&state)
	}
	delete(options^, context.allocator)
	options^ = nil
}

// The source layer `layer` whose features take `states`, as a map's
// update carries it, and its features. The caller owns both.
states_of :: proc(states: []^mln_style.Feature_State) -> (Source_Feature_States, Feature_States) {
	names := FEATURES
	features := make(Feature_States)
	for i in 0 ..< min(len(names), len(states)) {
		if !mln_style.sorted_map_is_empty(states[i]) {
			insert(&features, names[i], feature_state_clone(states[i]))
		}
	}
	layers := make(Layer_Feature_States)
	if len(features) != 0 {
		layers[strings.clone("layer")] = feature_states_clone(&features)
	}
	return source_feature_states_make(layers), features
}

// `states_of`'s result, as the tests list it.
States_Of_Result :: struct {
	states:   Source_Feature_States, // Owned.
	expected: Feature_States, // Owned.
}

// The states of two features for every pair of `options`. Free it with
// `pairs_destroy`.
pairs_of :: proc(options: []mln_style.Feature_State) -> []States_Of_Result {
	pairs := make([dynamic]States_Of_Result)
	for &one in options {
		for &two in options {
			states, features := states_of({&one, &two})
			append(&pairs, States_Of_Result{states, features})
		}
	}
	return pairs[:]
}

pairs_destroy :: proc(pairs: ^[]States_Of_Result) {
	for &pair in pairs {
		source_feature_states_destroy(&pair.states)
		feature_states_destroy(&pair.expected)
	}
	delete(pairs^, context.allocator)
	pairs^ = nil
}

// Free it with `mln_style.sorted_map_destroy`.
hover :: proc() -> mln_style.Feature_State {
	state := feature_state_make()
	insert_value(&state, "hover", true)
	return state
}

render_frame :: proc(state: ^Source_Feature_State, tiles: []^Stub_Tile) {
	targets := make([dynamic]^Feature_State_Target, context.temp_allocator)
	for tile in tiles {
		append(&targets, &tile.feature_state_target)
	}
	changed_ := changed_buckets_default()
	defer changed_buckets_destroy(&changed_)
	source_feature_state_coalesce_changes(state, targets[:], &changed_)
}

// What the tile was given of the layer "layer" in its call `i`; the test fails
// without any. Borrowed: valid until the tile is given more.
applied_layer :: proc(t: ^testing.T, tile: ^Stub_Tile, i: int, loc := #caller_location) -> ^Feature_States {
	layer, ok := &tile.applied[i]["layer"]
	if !ok {
		testing.fail_now(t, "no entry found for key \"layer\"", loc)
	}
	return layer
}

// The feature's state in `applied_layer`.
applied_feature :: proc(
	t: ^testing.T,
	tile: ^Stub_Tile,
	i: int,
	feature: string,
	loc := #caller_location,
) -> ^mln_style.Feature_State {
	state, ok := &applied_layer(t, tile, i, loc)[feature]
	if !ok {
		testing.fail_now(t, "no entry found for the feature", loc)
	}
	return state
}

expect_hover :: proc(t: ^testing.T, tile: ^Stub_Tile, i: int, feature: string, loc := #caller_location) {
	expected := mln_style.Feature_Value(true)
	value, ok := mln_style.sorted_map_get(applied_feature(t, tile, i, feature, loc), "hover")
	testing.expect(t, ok && mln_style.feature_value_equal(value, &expected), loc = loc)
}

expect_no_state :: proc(t: ^testing.T, state: ^Source_Feature_State, feature: string, loc := #caller_location) {
	held := source_feature_state_state(state, "layer", feature)
	defer mln_style.sorted_map_destroy(&held)
	testing.expect(t, mln_style.sorted_map_is_empty(&held), loc = loc)
}

expect_drawn_count :: proc(t: ^testing.T, tile: ^Stub_Tile, count: int, loc := #caller_location) {
	drawn := stub_tile_drawn(tile)
	defer feature_states_destroy(&drawn)
	testing.expect_value(t, len(drawn), count, loc)
}

expect_applied_feature_2_alone :: proc(t: ^testing.T, tile: ^Stub_Tile, loc := #caller_location) {
	layer := applied_layer(t, tile, 1, loc)
	testing.expect_value(t, len(layer), 1, loc)
	testing.expect(t, "2" in layer, loc = loc)
}

// Each frame, a tile gets the changes since it last drew, or the whole
// state when it draws for the first time.
@(test)
source__source_state__tests__a_tile_gets_each_change_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	a := stub_tile_make()
	defer stub_tile_destroy(&a)
	b := stub_tile_make()
	defer stub_tile_destroy(&b)
	layer := Maybe(string)("layer")
	hovered := hover()
	defer mln_style.sorted_map_destroy(&hovered)

	source_feature_state_update_state(&state, layer, "1", &hovered)
	render_frame(&state, {&a})
	testing.expect_value(t, len(a.applied), 1)
	expect_hover(t, &a, 0, "1")

	// Nothing changed: nothing is applied again.
	render_frame(&state, {&a})
	testing.expect_value(t, len(a.applied), 1)

	// A tile rendered for the first time gets the stored state.
	render_frame(&state, {&a, &b})
	testing.expect_value(t, len(b.applied), 1)
	expect_hover(t, &b, 0, "1")
	testing.expect_value(t, len(a.applied), 1)

	// A tile that is up to date gets only the change.
	source_feature_state_update_state(&state, layer, "2", &hovered)
	render_frame(&state, {&a})
	testing.expect_value(t, len(a.applied), 2)
	testing.expect_value(t, len(applied_layer(t, &a, 1)), 1)
	expect_hover(t, &a, 1, "2")

	// A tile that was not rendered when the state changed gets the whole
	// state.
	render_frame(&state, {&a, &b})
	testing.expect_value(t, len(a.applied), 2)
	testing.expect_value(t, len(b.applied), 2)
	testing.expect_value(t, len(applied_layer(t, &b, 1)), 2)

	// A removal and a change in the same frame both reach the tile.
	source_feature_state_remove_state(&state, layer, "1", nil)
	source_feature_state_update_state(&state, layer, "3", &hovered)
	render_frame(&state, {&a, &b})
	testing.expect_value(t, len(a.applied), 3)
	testing.expect(t, mln_style.sorted_map_is_empty(applied_feature(t, &a, 2, "1")))
	expect_hover(t, &a, 2, "3")
}

// A re-laid-out tile has new buckets and gets the whole state again.
@(test)
source__source_state__tests__coalesce_changes_after_relayout :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	a := stub_tile_make()
	defer stub_tile_destroy(&a)
	layer := Maybe(string)("layer")
	hovered := hover()
	defer mln_style.sorted_map_destroy(&hovered)

	source_feature_state_update_state(&state, layer, "1", &hovered)
	render_frame(&state, {&a})
	source_feature_state_update_state(&state, layer, "2", &hovered)
	a.version = 0
	render_frame(&state, {&a})
	testing.expect_value(t, len(a.applied), 2)
	testing.expect_value(t, len(applied_layer(t, &a, 1)), 2)
}

Op :: union #no_nil {
	Op_Set,
	Op_Remove_Key,
	string, // Removes the feature's state.
	Op_Remove_Layer,
}

Op_Set :: struct {
	feature: string,
	key:     string,
}

Op_Remove_Key :: struct {
	feature: string,
	key:     string,
}

Op_Remove_Layer :: struct {}

FEATURES :: [2]string{"1", "2"}
KEYS :: [2]string{"a", "b"}

// Free it with `delete`.
ops :: proc() -> []Op {
	list := make([dynamic]Op)
	append(&list, Op_Remove_Layer{})
	for feature in FEATURES {
		append(&list, feature)
		for key in KEYS {
			append(&list, Op_Set{feature, key})
			append(&list, Op_Remove_Key{feature, key})
		}
	}
	return list[:]
}

apply :: proc(state: ^Source_Feature_State, expected: ^Feature_States, op: Op) {
	layer := Maybe(string)("layer")
	switch o in op {
	case Op_Set:
		new_state := feature_state_make()
		defer mln_style.sorted_map_destroy(&new_state)
		text := strings.concatenate({o.feature, o.key})
		insert_value(&new_state, o.key, text)
		source_feature_state_update_state(state, layer, o.feature, &new_state)
		feature_state := get_or_default(expected, o.feature)
		it := mln_style.sorted_map_iter(&new_state)
		for key, value in mln_style.sorted_map_iter_next(&it) {
			insert_value(&feature_state, key, mln_style.feature_value_clone(value))
		}
		insert(expected, o.feature, feature_state)
	case Op_Remove_Key:
		source_feature_state_remove_state(state, layer, o.feature, o.key)
		if feature_state, ok := &expected[o.feature]; ok {
			old, _ := mln_style.sorted_map_remove(feature_state, o.key)
			mln_style.feature_value_destroy(&old)
		}
	case string:
		source_feature_state_remove_state(state, layer, o, nil)
		remove(expected, o)
	case Op_Remove_Layer:
		source_feature_state_remove_state(state, layer, nil, nil)
		feature_states_destroy(expected)
		expected^ = make(Feature_States)
	}
}

assert_state :: proc(
	t: ^testing.T,
	state: ^Source_Feature_State,
	expected: ^Feature_States,
	context_: string,
	loc := #caller_location,
) {
	for feature in FEATURES {
		wanted := get_or_default(expected, feature)
		defer mln_style.sorted_map_destroy(&wanted)
		held := source_feature_state_state(state, "layer", feature)
		defer mln_style.sorted_map_destroy(&held)
		testing.expectf(t, feature_state_equal(&held, &wanted), "feature %s, %s", feature, context_, loc = loc)
	}
}

// Every sequence of three calls before one render ends in the state the
// calls would leave if each applied at once, both read back before the
// render and drawn by a tile that holds the previous frame.
@(test)
source__source_state__tests__changes_and_removals_apply_in_call_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	list := ops()
	defer delete(list, context.allocator)
	for first in list {
		for second in list {
			for third in list {
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				sequence := [3]Op{first, second, third}
				state := source_feature_state_make()
				defer source_feature_state_destroy(&state)
				expected := make(Feature_States)
				defer feature_states_destroy(&expected)
				tile := stub_tile_make()
				defer stub_tile_destroy(&tile)
				apply(&state, &expected, Op_Set{"1", "a"})
				apply(&state, &expected, Op_Set{"1", "b"})
				apply(&state, &expected, Op_Set{"2", "a"})
				render_frame(&state, {&tile})

				for op in sequence {
					apply(&state, &expected, op)
				}
				assert_state(t, &state, &expected, fmt.tprintf("before rendering %v", sequence))

				render_frame(&state, {&tile})
				assert_state(t, &state, &expected, fmt.tprintf("after rendering %v", sequence))
				drawn := make(Feature_States)
				defer feature_states_destroy(&drawn)
				extend(&drawn, &tile.applied[0]["layer"])
				if len(tile.applied) > 1 {
					extend(&drawn, &tile.applied[1]["layer"])
				}
				for feature in FEATURES {
					wanted := get_or_default(&expected, feature)
					defer mln_style.sorted_map_destroy(&wanted)
					shown := get_or_default(&drawn, feature)
					defer mln_style.sorted_map_destroy(&shown)
					testing.expectf(
						t,
						feature_state_equal(&shown, &wanted),
						"tile's feature %s after %v",
						feature,
						sequence,
					)
				}
			}
		}
	}
}

@(test)
source__source_state__tests__given_states_replace_what_the_source_held :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	tile := stub_tile_make()
	defer stub_tile_destroy(&tile)
	hovered, none := hover(), feature_state_make()
	defer mln_style.sorted_map_destroy(&hovered)
	defer mln_style.sorted_map_destroy(&none)
	first, first_features := states_of({&hovered, &hovered})
	defer source_feature_states_destroy(&first)
	defer feature_states_destroy(&first_features)
	source_feature_state_set_states(&state, &first)
	render_frame(&state, {&tile})
	testing.expect_value(t, len(tile.applied), 1)
	expect_drawn_count(t, &tile, 2)

	// The same state again changes nothing.
	source_feature_state_set_states(&state, &first)
	render_frame(&state, {&tile})
	testing.expect_value(t, len(tile.applied), 1)

	// Feature 2 loses its state, and the tile gets only that change.
	second, second_features := states_of({&hovered, &none})
	defer source_feature_states_destroy(&second)
	defer feature_states_destroy(&second_features)
	source_feature_state_set_states(&state, &second)
	expect_no_state(t, &state, "2")
	render_frame(&state, {&tile})
	testing.expect_value(t, len(tile.applied), 2)
	expect_applied_feature_2_alone(t, &tile)
	expect_drawn_count(t, &tile, 1)

	// No state takes the rest, and a tile seen for the first time draws
	// none.
	source_feature_state_set_states(&state, nil)
	fresh := stub_tile_make()
	defer stub_tile_destroy(&fresh)
	render_frame(&state, {&tile, &fresh})
	expect_drawn_count(t, &tile, 0)
	expect_drawn_count(t, &fresh, 0)
	expect_no_state(t, &state, "1")
}

// From every state to every other, with a queued call of the renderer's
// own API in between, the given state is the one read back before the
// render and drawn after it.
@(test)
source__source_state__tests__given_states_win_over_what_was_queued :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := feature_states()
	defer options_destroy(&options)
	targets := pairs_of(options)
	defer pairs_destroy(&targets)
	list := ops()
	defer delete(list, context.allocator)
	for &first in targets {
		for op in list {
			for &second in targets {
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				expected := &second.expected
				state := source_feature_state_make()
				defer source_feature_state_destroy(&state)
				tile := stub_tile_make()
				defer stub_tile_destroy(&tile)
				source_feature_state_set_states(&state, &first.states)
				render_frame(&state, {&tile})
				unused := make(Feature_States)
				defer feature_states_destroy(&unused)
				apply(&state, &unused, op)
				// A copy, as the same state again changes nothing.
				one := source_feature_states_get(&second.states, "layer", "1")
				defer mln_style.sorted_map_destroy(&one)
				two := source_feature_states_get(&second.states, "layer", "2")
				defer mln_style.sorted_map_destroy(&two)
				copy_, copy_features := states_of({&one, &two})
				defer source_feature_states_destroy(&copy_)
				defer feature_states_destroy(&copy_features)
				source_feature_state_set_states(&state, &copy_)
				context_ := fmt.tprintf("from %v by %v to %v", first.expected, op, second.expected)
				assert_state(t, &state, expected, fmt.tprintf("before rendering, %s", context_))
				render_frame(&state, {&tile})
				assert_state(t, &state, expected, fmt.tprintf("after rendering, %s", context_))
				drawn := stub_tile_drawn(&tile)
				defer feature_states_destroy(&drawn)
				testing.expectf(t, feature_states_equal(&drawn, expected), "drawn, %s", context_)
			}
		}
	}
}

// One `(feature, state)` of `changed`.
Changed_Change :: struct {
	feature: string,
	state:   ^mln_style.Feature_State, // Borrowed: valid for the call.
}

// `base` with each `(feature, state)` of `changes` applied as a change. Free
// it with `source_feature_states_destroy`.
changed :: proc(base: ^Source_Feature_States, changes: []Changed_Change) -> Source_Feature_States {
	states := source_feature_states_clone(base)
	for change in changes {
		next := source_feature_states_with_change(&states, "layer", change.feature, feature_state_clone(change.state))
		source_feature_states_destroy(&states)
		states = next
	}
	return states
}

// From every state to every other through a chain of two changes, given
// one at a time with or without a render between, or together, the
// source holds and draws the newest state, as a whole state would leave
// it.
@(test)
source__source_state__tests__changes_since_the_given_state_apply_as_the_whole_state_would :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := feature_states()
	defer options_destroy(&options)
	starts := pairs_of(options)
	defer pairs_destroy(&starts)
	for &start in starts {
		for first in FEATURES {
			for &first_state in options {
				for second in FEATURES {
					for &second_state in options {
						for between in ([3]string{"render", "no render", "together"}) {
							runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
							state := source_feature_state_make()
							defer source_feature_state_destroy(&state)
							tile := stub_tile_make()
							defer stub_tile_destroy(&tile)
							source_feature_state_set_states(&state, &start.states)
							render_frame(&state, {&tile})
							one := changed(&start.states, {{first, &first_state}})
							defer source_feature_states_destroy(&one)
							if between != "together" {
								source_feature_state_set_states(&state, &one)
							}
							if between == "render" {
								render_frame(&state, {&tile})
							}
							two := changed(&one, {{second, &second_state}})
							defer source_feature_states_destroy(&two)
							source_feature_state_set_states(&state, &two)
							expected := feature_states_clone(&start.expected)
							defer feature_states_destroy(&expected)
							for change in ([2]Changed_Change{{first, &first_state}, {second, &second_state}}) {
								if mln_style.sorted_map_is_empty(change.state) {
									remove(&expected, change.feature)
								} else {
									insert(&expected, change.feature, feature_state_clone(change.state))
								}
							}
							context_ := fmt.tprintf(
								"from %v: %s to %v, then %s to %v, %s",
								start.expected,
								first,
								first_state,
								second,
								second_state,
								between,
							)
							assert_state(t, &state, &expected, fmt.tprintf("before rendering, %s", context_))
							render_frame(&state, {&tile})
							assert_state(t, &state, &expected, fmt.tprintf("after rendering, %s", context_))
							drawn := stub_tile_drawn(&tile)
							defer feature_states_destroy(&drawn)
							testing.expectf(t, feature_states_equal(&drawn, &expected), "drawn, %s", context_)
						}
					}
				}
			}
		}
	}
}

// A tile that holds the previous frame gets only the changed feature.
@(test)
source__source_state__tests__a_change_reaches_the_tiles_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	tile := stub_tile_make()
	defer stub_tile_destroy(&tile)
	hovered, none := hover(), feature_state_make()
	defer mln_style.sorted_map_destroy(&hovered)
	defer mln_style.sorted_map_destroy(&none)
	start, start_features := states_of({&hovered, &hovered})
	defer source_feature_states_destroy(&start)
	defer feature_states_destroy(&start_features)
	source_feature_state_set_states(&state, &start)
	render_frame(&state, {&tile})
	next := changed(&start, {{"2", &none}})
	defer source_feature_states_destroy(&next)
	source_feature_state_set_states(&state, &next)
	render_frame(&state, {&tile})
	testing.expect_value(t, len(tile.applied), 2)
	expect_applied_feature_2_alone(t, &tile)
}

// The map's state wins over the renderer's own calls, also when the
// map's next state is only a change: the source takes it whole.
@(test)
source__source_state__tests__a_change_after_the_renderers_own_call_takes_the_whole_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	tile := stub_tile_make()
	defer stub_tile_destroy(&tile)
	hovered, none := hover(), feature_state_make()
	defer mln_style.sorted_map_destroy(&hovered)
	defer mln_style.sorted_map_destroy(&none)
	start, start_features := states_of({&hovered, &none})
	defer source_feature_states_destroy(&start)
	defer feature_states_destroy(&start_features)
	source_feature_state_set_states(&state, &start)
	render_frame(&state, {&tile})
	source_feature_state_update_state(&state, "layer", "2", &hovered)
	render_frame(&state, {&tile})
	next := changed(&start, {{"1", &none}})
	defer source_feature_states_destroy(&next)
	source_feature_state_set_states(&state, &next)
	render_frame(&state, {&tile})
	expect_drawn_count(t, &tile, 0)
	expect_no_state(t, &state, "2")
}

// Dropping a long chain of changes doesn't overflow the stack.
@(test)
source__source_state__tests__a_long_chain_of_changes_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runner's tracking allocator takes minutes over these six million
	// allocations; the other tests check for leaks.
	context.allocator = support.process_allocator()
	states := source_feature_states_make(make(Layer_Feature_States))
	for index in 0 ..< 1_000_000 {
		next := source_feature_states_with_change(
			&states,
			"layer",
			"1",
			hover() if index % 2 == 0 else feature_state_make(),
		)
		source_feature_states_destroy(&states)
		states = next
	}
	source_feature_states_destroy(&states)
}

// A chain of changes given to a source at once, whatever the source held,
// leaves each feature its newest state.
@(test)
port__source__source_state__a_chain_given_whole_leaves_each_feature_its_newest_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := feature_states()
	defer options_destroy(&options)
	starts := pairs_of(options)
	defer pairs_destroy(&starts)
	for &start in starts {
		for &first_state in options {
			for &second_state in options {
				for held in ([2]bool{false, true}) {
					runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
					state := source_feature_state_make()
					defer source_feature_state_destroy(&state)
					tile := stub_tile_make()
					defer stub_tile_destroy(&tile)
					unused := make(Feature_States)
					defer feature_states_destroy(&unused)
					if held {
						apply(&state, &unused, Op_Set{"1", "a"})
						apply(&state, &unused, Op_Set{"2", "b"})
						render_frame(&state, {&tile})
					}
					chain := changed(&start.states, {{"1", &first_state}, {"2", &first_state}, {"1", &second_state}})
					defer source_feature_states_destroy(&chain)
					source_feature_state_set_states(&state, &chain)
					expected := make(Feature_States)
					defer feature_states_destroy(&expected)
					if !mln_style.sorted_map_is_empty(&second_state) {
						insert(&expected, "1", feature_state_clone(&second_state))
					}
					if !mln_style.sorted_map_is_empty(&first_state) {
						insert(&expected, "2", feature_state_clone(&first_state))
					}
					context_ := fmt.tprintf("%v, %v, held %v", first_state, second_state, held)
					assert_state(t, &state, &expected, context_)
					render_frame(&state, {&tile})
					assert_state(t, &state, &expected, context_)
					drawn := stub_tile_drawn(&tile)
					defer feature_states_destroy(&drawn)
					testing.expectf(t, feature_states_equal(&drawn, &expected), "drawn, %s", context_)
				}
			}
		}
	}
}

// What leaves the state as it is gives the tiles nothing: a change that the
// next one takes back, and an empty state for a feature whose state is empty.
@(test)
port__source__source_state__given_states_that_change_nothing_reach_no_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	tile := stub_tile_make()
	defer stub_tile_destroy(&tile)
	hovered, none := hover(), feature_state_make()
	defer mln_style.sorted_map_destroy(&hovered)
	defer mln_style.sorted_map_destroy(&none)
	start, start_features := states_of({&hovered, &hovered})
	defer source_feature_states_destroy(&start)
	defer feature_states_destroy(&start_features)
	source_feature_state_set_states(&state, &start)
	without := changed(&start, {{"2", &none}})
	defer source_feature_states_destroy(&without)
	source_feature_state_set_states(&state, &without)
	render_frame(&state, {&tile})
	testing.expect_value(t, state.version, 1)
	expect_no_state(t, &state, "2")

	// Feature 2 gains a state and loses it again before the tile draws.
	with := changed(&without, {{"2", &hovered}})
	defer source_feature_states_destroy(&with)
	source_feature_state_set_states(&state, &with)
	again := changed(&with, {{"2", &none}})
	defer source_feature_states_destroy(&again)
	source_feature_state_set_states(&state, &again)
	render_frame(&state, {&tile})
	testing.expect_value(t, state.version, 1)

	// Feature 2 holds an empty state from here on.
	source_feature_state_set_states(&state, &with)
	render_frame(&state, {&tile})
	source_feature_state_set_states(&state, &again)
	render_frame(&state, {&tile})
	testing.expect_value(t, state.version, 3)
	testing.expect_value(t, len(tile.applied), 3)
	emptier := changed(&again, {{"2", &none}})
	defer source_feature_states_destroy(&emptier)
	source_feature_state_set_states(&state, &emptier)
	render_frame(&state, {&tile})
	testing.expect_value(t, state.version, 3)
	whole, whole_features := states_of({&hovered, &none})
	defer source_feature_states_destroy(&whole)
	defer feature_states_destroy(&whole_features)
	source_feature_state_set_states(&state, &whole)
	render_frame(&state, {&tile})
	testing.expect_value(t, state.version, 3)
	testing.expect_value(t, len(tile.applied), 3)
}

// The renderer's own calls stand while the map gives the same state again, and
// give way to the map's next state, a removal too.
@(test)
port__source__source_state__the_renderers_own_calls_stand_until_the_maps_state_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	hovered, none := hover(), feature_state_make()
	defer mln_style.sorted_map_destroy(&hovered)
	defer mln_style.sorted_map_destroy(&none)
	start, start_features := states_of({&hovered, &none})
	defer source_feature_states_destroy(&start)
	defer feature_states_destroy(&start_features)
	source_feature_state_set_states(&state, &start)
	render_frame(&state, {})
	source_feature_state_remove_state(&state, "layer", "1", nil)
	source_feature_state_set_states(&state, &start)
	expect_no_state(t, &state, "1")
	render_frame(&state, {})
	expect_no_state(t, &state, "1")

	next := changed(&start, {{"2", &hovered}})
	defer source_feature_states_destroy(&next)
	source_feature_state_set_states(&state, &next)
	for feature in FEATURES {
		held := source_feature_state_state(&state, "layer", feature)
		defer mln_style.sorted_map_destroy(&held)
		testing.expectf(t, feature_state_equal(&held, &hovered), "feature %s", feature)
	}
}

// No source layer is the empty one, apart from the others, and equality sees
// each layer's features and their states.
@(test)
port__source__source_state__source_layers_are_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := source_feature_state_make()
	defer source_feature_state_destroy(&state)
	hovered := hover()
	defer mln_style.sorted_map_destroy(&hovered)
	source_feature_state_update_state(&state, nil, "1", &hovered)
	expect_no_state(t, &state, "1")
	for source_layer in ([2]Maybe(string){nil, ""}) {
		held := source_feature_state_state(&state, source_layer, "1")
		defer mln_style.sorted_map_destroy(&held)
		testing.expect(t, feature_state_equal(&held, &hovered))
	}
	render_frame(&state, {})
	testing.expect(t, "" in state.current_states)
	source_feature_state_remove_state(&state, nil, "1", "hover")
	held := source_feature_state_state(&state, "", "1")
	defer mln_style.sorted_map_destroy(&held)
	testing.expect(t, mln_style.sorted_map_is_empty(&held))

	states := source_feature_states_make(make(Layer_Feature_States))
	defer source_feature_states_destroy(&states)
	one := source_feature_states_with_change(&states, "a", "1", hover())
	defer source_feature_states_destroy(&one)
	two := source_feature_states_with_change(&one, "b", "1", feature_state_make())
	defer source_feature_states_destroy(&two)
	in_a := source_feature_states_get(&two, "a", "1")
	defer mln_style.sorted_map_destroy(&in_a)
	testing.expect(t, feature_state_equal(&in_a, &hovered))
	testing.expect(t, !source_feature_states_ptr_eq(&one, &two))

	a, b := make(Feature_States), make(Feature_States)
	defer feature_states_destroy(&a)
	defer feature_states_destroy(&b)
	insert(&b, "1", hover())
	testing.expect(t, !feature_states_equal(&a, &b))
	insert(&a, "1", feature_state_make())
	testing.expect(t, !feature_states_equal(&a, &b))
	insert(&a, "1", hover())
	testing.expect(t, feature_states_equal(&a, &b))
}

// `support.arc_make_unique` of what a map and its updates share copies the list of
// the sources, not their states.
@(test)
port__source__source_state__a_copy_of_the_sources_shares_their_states :: proc(t: ^testing.T) {
	testkit.begin(t)
	by_source := feature_states_by_source_default()
	_, _ = mln_style.sorted_map_insert(
		&by_source,
		strings.clone("a"),
		source_feature_states_make(make(Layer_Feature_States)),
	)
	shared := shared_feature_states_by_source_create(by_source)
	defer support.arc_release(shared)
	own := support.arc_clone(shared)
	defer support.arc_release(own)
	unique := support.arc_make_unique(&own, shared_feature_states_by_source_clone)
	testing.expect(t, unique == own && own != shared)
	old, replaced := mln_style.sorted_map_insert(
		&own.feature_states_by_source,
		strings.clone("b"),
		source_feature_states_make(make(Layer_Feature_States)),
	)
	testing.expect(t, !replaced && old.newest == nil)
	testing.expect_value(t, mln_style.sorted_map_len(&shared.feature_states_by_source), 1)
	before, _ := mln_style.sorted_map_get(&shared.feature_states_by_source, "a")
	after, _ := mln_style.sorted_map_get(&own.feature_states_by_source, "a")
	testing.expect(t, before != nil && after != nil && source_feature_states_ptr_eq(before, after))
	testing.expect(t, support.arc_make_unique(&own, shared_feature_states_by_source_clone) == unique)
}
