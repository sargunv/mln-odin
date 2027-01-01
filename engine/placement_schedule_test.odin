#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Free it with `placement_inputs_destroy`.
inputs :: proc() -> Placement_Inputs {
	return {
		mode = .Continuous,
		view = view_default(),
		transition = mln_style.Property_Transition{},
		host_transition = mln_style.HOST_TRANSITION_SETTINGS_DEFAULT,
		fade_duration = nil,
		fades = true,
		cross_source_collisions = true,
		ground = nil,
	}
}

// The placement from `inputs` at `time_`, after `controller`'s, which
// changed what shows and is settled as `placed` says.
place :: proc(controller: ^Placement_Controller, time_: time.Tick, placed: Placed) {
	prev := placement_controller_take_placement(controller)
	placement := placement_state_begin(inputs(), time_, prev)
	placement_state_commit_fade(&placement)
	placement_state_end_commit(&placement, placed)
	placement_controller_set_placement(controller, placement)
}

// Whether the placement of `controller` is stale for `inputs`.
is_stale :: proc(controller: ^Placement_Controller) -> bool {
	inputs_ := inputs()
	defer placement_inputs_destroy(&inputs_)
	return placement_controller_is_stale(controller, &inputs_)
}

// For a placement at `start`: the wait until the next, and how far the fade has
// come after 50 ms.
fade_at_50ms :: proc(
	t: ^testing.T,
	start: time.Tick,
	fade_duration: Maybe(time.Duration),
	fades: bool,
) -> (
	period: Maybe(time.Duration),
	fade: f32,
) {
	controller := placement_controller_make()
	defer placement_controller_destroy(&controller)
	prev := placement_controller_take_placement(&controller)
	inputs_ := inputs()
	defer placement_inputs_destroy(&inputs_)
	inputs_.fade_duration = fade_duration
	inputs_.fades = fades
	placement := placement_state_begin(placement_inputs_clone(&inputs_), start, prev)
	placement_state_commit_fade(&placement)
	placement_state_end_commit(&placement, Placed{changed = true, settled = false})
	placement_controller_set_placement(&controller, placement)
	if at, ok := placement_controller_next_placement_at(&controller, &inputs_, nil).?; ok {
		period = time.tick_diff(start, at)
	}
	// A shorter period overrides it; a longer one doesn't.
	sooner: Maybe(time.Duration)
	if at, ok := placement_controller_next_placement_at(&controller, &inputs_, 30 * time.Millisecond).?; ok {
		sooner = time.tick_diff(start, at)
	}
	expected: Maybe(time.Duration)
	if value, ok := period.?; ok {
		expected = min(value, 30 * time.Millisecond)
	}
	testing.expect_value(t, sooner, expected)
	fade = placement_state_fade(&controller.placement, time.tick_add(start, 50 * time.Millisecond))
	return period, fade
}

expect_fade_at_50ms :: proc(
	t: ^testing.T,
	start: time.Tick,
	fade_duration: Maybe(time.Duration),
	fades: bool,
	expected_period: time.Duration,
	expected_fade: f32,
	loc := #caller_location,
) {
	period, fade := fade_at_50ms(t, start, fade_duration, fades)
	testing.expect_value(t, period, Maybe(time.Duration)(expected_period), loc = loc)
	testing.expect_value(t, fade, expected_fade, loc = loc)
}

// The map's fade duration times the fade and the next placement,
// apart from the style's transition, down to none. Before the map
// fades, what shows shows at once, on the same schedule.
@(test)
placement__schedule__tests__the_maps_fade_duration_times_the_fade_and_the_next_placement :: proc(t: ^testing.T) {
	testkit.begin(t)
	start := start_time()
	period, fade := fade_at_50ms(t, start, nil, true)
	testing.expect_value(t, period, Maybe(time.Duration)(mln_style.DEFAULT_TRANSITION_DURATION))
	testing.expectf(t, abs(fade - 1.0 / 6.0) < 1e-6, "%v", fade)
	MS :: time.Millisecond
	expect_fade_at_50ms(t, start, 100 * MS, true, 100 * MS, 0.5)
	expect_fade_at_50ms(t, start, time.Duration(0), true, 0, 1.0)
	expect_fade_at_50ms(t, start, 100 * MS, false, 100 * MS, 1.0)
	expect_fade_at_50ms(t, start, nil, false, mln_style.DEFAULT_TRANSITION_DURATION, 1.0)
}

@(test)
placement__schedule__tests__a_placement_is_stale_until_one_after_its_fade :: proc(t: ^testing.T) {
	testkit.begin(t)
	controller := placement_controller_make()
	defer placement_controller_destroy(&controller)
	testing.expect(t, is_stale(&controller), "the empty placement")
	start := start_time()
	fading := Placed {
		changed = true,
		settled = false,
	}
	place(&controller, start, fading)
	testing.expect(t, is_stale(&controller), "fading in")
	testing.expect(t, placement_controller_has_transitions(&controller, time.tick_add(start, 100 * time.Millisecond)))
	place(&controller, time.tick_add(start, time.Second), PLACED_DEFAULT)
	testing.expect(t, !is_stale(&controller), "faded in")
	testing.expect(
		t,
		!placement_controller_has_transitions(&controller, time.tick_add(start, 2 * time.Second)),
		"the fade started before",
	)
	testing.expect(t, placement_controller_reset(&controller))
	testing.expect(t, is_stale(&controller), "the empty placement again")
}

// Tests of placement.odin, and of the boxes of placement_run.odin.

// The states of `extract_departing_states`: boxes, so that a leak or a double
// free of a state fails the test.
departing_states :: proc(keys: []Changed_Buckets_Wrapped) -> map[Changed_Buckets_Wrapped]^i16 {
	states := make(map[Changed_Buckets_Wrapped]^i16)
	for key in keys {
		states[key] = new_clone(key.wrap)
	}
	return states
}

clear_state :: proc(state: ^^i16) {
	free(state^)
	state^ = nil
}

@(test)
port__placement__extract_departing_states_keeps_the_active_and_drops_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := Simple_Identity(1), Simple_Identity(2)
	states := departing_states({{a, 0}, {a, 1}, {b, 0}})
	defer {
		for _, &state in states {
			clear_state(&state)
		}
		delete(states)
	}
	active := make(map[Changed_Buckets_Wrapped]struct{})
	defer delete(active)
	active[Changed_Buckets_Wrapped{a, 1}] = {}

	departing := extract_departing_states(&states, &active, false, clear_state)
	defer delete(departing)
	testing.expect_value(t, len(departing), 0)
	testing.expect_value(t, len(states), 1)
	testing.expect(t, Changed_Buckets_Wrapped{a, 1} in states)
}

// Of the wraps a bucket leaves, the closest to 0 departs, and of two as close
// the western.
@(test)
port__placement__extract_departing_states_breaks_ties_toward_wrap_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b, c := Simple_Identity(1), Simple_Identity(2), Simple_Identity(3)
	states := departing_states({{a, 1}, {a, -1}, {a, 2}, {b, -2}, {b, 1}, {c, 0}, {c, 3}})
	defer {
		for _, &state in states {
			clear_state(&state)
		}
		delete(states)
	}
	active := make(map[Changed_Buckets_Wrapped]struct{})
	defer delete(active)
	active[Changed_Buckets_Wrapped{c, 3}] = {}

	departing := extract_departing_states(&states, &active, true, clear_state)
	defer {
		for _, &entry in departing {
			clear_state(&entry.state)
		}
		delete(departing)
	}
	testing.expect_value(t, len(states), 1)
	testing.expect(t, Changed_Buckets_Wrapped{c, 3} in states)
	testing.expect_value(t, len(departing), 3)
	expected := [?]struct {
		bucket: Simple_Identity,
		wrap:   i16,
	}{{a, -1}, {b, 1}, {c, 0}}
	for e in expected {
		entry, ok := departing[e.bucket]
		if testing.expect(t, ok) {
			testing.expect_value(t, entry.wrap, e.wrap)
			testing.expect_value(t, entry.state^, e.wrap)
		}
	}
}

@(test)
port__placement__placed_symbol_data_clones_own_their_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := Placed_Symbol_Data {
		key = strings.clone("label"),
		text_collision_box = Grid_Aabb{min = {1, 2}, max = {3, 4}},
		text_placed = true,
		viewport_padding = 1024,
		layer = strings.clone("labels"),
	}
	clone := placed_symbol_data_clone(&data)
	defer placed_symbol_data_destroy(&clone)
	testing.expect(t, placed_symbol_data_equal(&data, &clone))
	placed_symbol_data_destroy(&data)
	placed_symbol_data_destroy(&data)
	testing.expect_value(t, clone.key, "label")
	testing.expect_value(t, clone.layer, "labels")
	testing.expect(t, !placed_symbol_data_equal(&data, &clone))
}

Marks :: struct {
	placed: [dynamic]int, // Owned.
}

// A participant that owns memory, for `participant` to make and destroy; the
// hooks this file's test doesn't call are nil.
marks_type :: proc() -> Placement_Type(Marks, struct {}, mln_style.Background, No_Tiles, struct {}) {
	return {default = proc(allocator: runtime.Allocator) -> Marks {
			return Marks{placed = make([dynamic]int, 0, 4, allocator)}
		}, destroy = proc(self: ^Marks) {
			delete(self.placed)
			self^ = {}
		}, begin_frame = proc(self: ^Marks) {clear(
				&self.placed,
			)}, place = proc(self: ^Marks, layer: ^Placing_Layer, cx: ^Place_Cx) {append(&self.placed, layer.key)}}
}

@(test)
port__placement__run__a_participant_owns_its_placement_and_one_of_lends_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	type := marks_type()
	box := participant(&type)
	defer erased_placement_destroy(box)
	layer := Placing_Layer {
		key = 7,
	}
	erased_placement_place(box, &layer, nil)
	// The hooks that a type may leave out.
	erased_placement_place_crossing(box, {layer}, nil)
	erased_placement_handle_wrap_jump(box, 1)
	erased_placement_clear_offscreen(box)
	marks, ok := &erased_placement_as_any(box).(Marks)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, len(marks.placed), 1)
	testing.expect_value(t, marks.placed[0], 7)
	_, other := &erased_placement_as_any(box).(Changed_Buckets)
	testing.expect(t, !other)

	lent := participant_of(&type, marks)
	erased_placement_begin_frame(&lent.erased_placement)
	testing.expect_value(t, len(marks.placed), 0)
}

// A view of the default camera at `zoom`, tilted by `pitch` degrees. Free it with
// `view_destroy`.
view_at :: proc(zoom: f64, pitch := 0.0) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	err := transform_resize(&transform, {256, 256})
	assert(err == nil, "a view's size")
	transform_jump_to(&transform, &Camera_Options{zoom = zoom, pitch = pitch})
	return view_clone(&transform.state.view)
}

// While the map zooms out, what shows fades quicker, from as far as the last
// placement brought it, and the next placement comes sooner, at once from 1.5
// levels on; zooming in changes neither.
@(test)
port__placement__schedule__zooming_out_shortens_the_fade_and_the_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	MS :: time.Millisecond
	Case :: struct {
		zoom:   f64,
		// The wait after a placement at zoom 10, and how far what shows has faded
		// 75 ms after the one at `zoom` that replaces it.
		period: time.Duration,
		fade:   f32,
	}
	for c_ in ([?]Case{{10, 300 * MS, 0.25}, {9.25, 150 * MS, 0.75}, {8.5, 0, 1.25}, {7, 0, 2.25}, {12, 300 * MS, 0.25}}) {
		controller := placement_controller_make()
		defer placement_controller_destroy(&controller)
		start := start_time()
		at :: proc(zoom: f64) -> Placement_Inputs {
			own := inputs()
			view_destroy(&own.view)
			own.view = view_at(zoom)
			return own
		}
		placement := placement_state_begin(at(10), start, placement_controller_take_placement(&controller))
		// The empty placement is at zoom 0 and long ago.
		testing.expect(t, placement_state_commit_fade(&placement) > 1)
		placement_state_end_commit(&placement, Placed{changed = true, settled = true})
		placement_controller_set_placement(&controller, placement)

		next := at(c_.zoom)
		defer placement_inputs_destroy(&next)
		due := placement_controller_next_placement_at(&controller, &next, nil)
		testing.expect_value(t, due, time.tick_add(start, c_.period))

		later := time.tick_add(start, 150 * MS)
		placement = placement_state_begin(
			placement_inputs_clone(&next),
			later,
			placement_controller_take_placement(&controller),
		)
		testing.expect_value(t, placement_state_commit_fade(&placement), 0.5)
		placement_state_end_commit(&placement, Placed{changed = false, settled = true})
		placement_controller_set_placement(&controller, placement)
		current := &controller.placement
		testing.expect_value(t, placement_state_fade(current, time.tick_add(later, 75 * MS)), c_.fade)
		// Nothing changed: the fade that began at `start` goes on.
		testing.expect(t, placement_controller_has_transitions(&controller, time.tick_add(start, 299 * MS)))
		testing.expect(t, !placement_controller_has_transitions(&controller, time.tick_add(start, 300 * MS)))
	}
}

// The style's transition is how long labels fade, but placement waits for the
// default at least; the map's fade duration is both. What an image showed counts
// as faded in from its time on.
@(test)
port__placement__schedule__placement_waits_for_the_default_transition_at_least :: proc(t: ^testing.T) {
	testkit.begin(t)
	MS :: time.Millisecond
	Case :: struct {
		style, map_:  Maybe(time.Duration),
		period, fade: time.Duration,
	}
	start := start_time()
	for c_ in ([?]Case{{nil, nil, 300 * MS, 300 * MS}, {100 * MS, nil, 300 * MS, 100 * MS}, {500 * MS, nil, 500 * MS, 500 * MS}, {500 * MS, 200 * MS, 200 * MS, 200 * MS}}) {
		controller := placement_controller_make()
		defer placement_controller_destroy(&controller)
		own := inputs()
		defer placement_inputs_destroy(&own)
		own.transition.duration = c_.style
		own.fade_duration = c_.map_
		still := placement_inputs_clone(&own)
		still.mode = .Static
		prev := placement_controller_take_placement(&controller)
		placement := placement_state_begin(still, start, prev)
		testing.expect_value(t, placement_state_commit_fade(&placement), 1.0)
		placement_state_end_commit(&placement, PLACED_DEFAULT)
		placement_controller_set_placement(&controller, placement)
		testing.expect(t, placement_controller_next_placement_at(&controller, &own, nil) == nil)

		prev = placement_controller_take_placement(&controller)
		placement = placement_state_begin(placement_inputs_clone(&own), start, prev)
		testing.expect_value(t, placement_state_commit_fade(&placement), 1.0)
		placement_state_end_commit(&placement, PLACED_DEFAULT)
		placement_controller_set_placement(&controller, placement)
		at := placement_controller_next_placement_at(&controller, &own, nil)
		testing.expect_value(t, at, time.tick_add(start, c_.period))
		testing.expect(t, placement_controller_has_transitions(&controller, time.tick_add(start, c_.fade - 1)))
		testing.expect(t, !placement_controller_has_transitions(&controller, time.tick_add(start, c_.fade)))
		current := &controller.placement
		testing.expect_value(t, placement_state_fade(current, time.tick_add(start, c_.fade / 4)), 0.25)
	}
}

// A style can ask for transitions of millions of years, which a tick doesn't
// count: the next placement never comes, rather than at once.
@(test)
port__placement__schedule__a_transition_past_the_clock_holds_the_next_placement_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	controller := placement_controller_make()
	defer placement_controller_destroy(&controller)
	own := inputs()
	defer placement_inputs_destroy(&own)
	own.transition.duration = max(time.Duration)
	start := time.tick_add(start_time(), time.Second)
	placement := placement_state_begin(
		placement_inputs_clone(&own),
		start,
		placement_controller_take_placement(&controller),
	)
	placement_state_commit_fade(&placement)
	placement_state_end_commit(&placement, Placed{changed = true, settled = false})
	placement_controller_set_placement(&controller, placement)
	at, ok := placement_controller_next_placement_at(&controller, &own, nil).?
	testing.expect(t, ok && at == time.Tick{max(i64)})
	at, ok = placement_controller_next_placement_at(&controller, &own, 30 * time.Millisecond).?
	testing.expect(t, ok && time.tick_diff(start, at) == 30 * time.Millisecond)
	testing.expect(t, placement_controller_has_transitions(&controller, time.tick_add(start, 24 * time.Hour)))

	// Without the style's placement transitions nothing waits or fades.
	own.host_transition.placement_transitions = false
	placement = placement_state_begin(
		placement_inputs_clone(&own),
		start,
		placement_controller_take_placement(&controller),
	)
	placement_state_commit_fade(&placement)
	placement_state_end_commit(&placement, PLACED_DEFAULT)
	placement_controller_set_placement(&controller, placement)
	testing.expect(t, placement_controller_next_placement_at(&controller, &own, nil) == nil)
	testing.expect_value(t, placement_state_fade(&controller.placement, start), 1.0)
	testing.expect(t, !placement_controller_has_transitions(&controller, start))
}

// Placements are stale for each input but how long they fade.
@(test)
port__placement__schedule__inputs_are_equal_but_for_the_fade :: proc(t: ^testing.T) {
	testkit.begin(t)
	Change :: enum {
		Fade_Duration,
		Fades,
		Mode,
		View,
		Transition,
		Host_Transition,
		Cross_Source_Collisions,
		Ground,
	}
	ground := support.arc_create(Terrain_Elevation{})
	defer support.arc_release(ground)
	own := inputs()
	defer placement_inputs_destroy(&own)
	for change in Change {
		other := placement_inputs_clone(&own)
		defer placement_inputs_destroy(&other)
		testing.expect(t, placement_inputs_equal(&own, &other))
		switch change {
		case .Fade_Duration:
			other.fade_duration = time.Second
		case .Fades:
			other.fades = false
		case .Mode:
			other.mode = .Static
		case .View:
			view_destroy(&other.view)
			other.view = view_at(3)
		case .Transition:
			other.transition.delay = time.Second
		case .Host_Transition:
			other.host_transition.placement_transitions = false
		case .Cross_Source_Collisions:
			other.cross_source_collisions = false
		case .Ground:
			other.ground = support.arc_clone(ground)
			clone := placement_inputs_clone(&other)
			testing.expect(t, placement_inputs_equal(&other, &clone))
			testing.expect_value(t, support.arc_strong_count(ground), 3)
			placement_inputs_destroy(&clone)
		}
		same := change == .Fade_Duration || change == .Fades
		testing.expect_value(t, placement_inputs_equal(&own, &other), same)
	}
	testing.expect_value(t, support.arc_strong_count(ground), 1)
}

// A participant that writes down what the engine calls it with, and answers what
// a test sets. The test owns it.
Probe :: struct {
	erased_placement: Erased_Placement,
	name:             string,
	calls:            ^strings.Builder, // Borrowed: valid while the test runs.
	prepared:         Prepared,
	placed:           Placed,
}

probe_of :: proc(self: ^Erased_Placement) -> ^Probe {
	return container_of(self, Probe, "erased_placement")
}

probe_layers :: proc(self: ^Erased_Placement, call: string, layers: []Placing_Layer) {
	probe := probe_of(self)
	fmt.sbprintf(probe.calls, "%s %s", probe.name, call)
	for layer in layers {
		fmt.sbprintf(probe.calls, " %d@%d/%d", layer.key, layer.position, layer.group)
	}
	strings.write_string(probe.calls, "; ")
}

@(rodata)
probe_vtable := Erased_Placement_VTable {
	layer_type = proc(self: ^Erased_Placement) -> string {
		return probe_of(self).name
	},
	begin_frame = proc(self: ^Erased_Placement) {
		probe_layers(self, "begin_frame", nil)
	},
	// The layers of `Base_Layer`s at even keys place.
	collect = proc(
		self: ^Erased_Placement,
		key: int,
		_: ^Render_Layer,
		_: Maybe(Frame_Source_Tiles),
		_: Maybe(Source_Key),
	) -> bool {
		return key % 2 == 0
	},
	prepare = proc(self: ^Erased_Placement, layers: []Placing_Layer, _: ^Placement_Prepare_Cx) -> Prepared {
		probe_layers(self, "prepare", layers)
		return probe_of(self).prepared
	},
	begin = proc(self: ^Erased_Placement, cx: ^Place_Cx) {
		// The index has the frame's collisions by now.
		fmt.sbprintf(
			probe_of(self).calls,
			"%s begin %s stride %d; ",
			probe_of(self).name,
			map_mode_debug_names[cx.mode],
			cx.index.collisions.stride,
		)
	},
	place_crossing = proc(self: ^Erased_Placement, layers: []Placing_Layer, _: ^Place_Cx) {
		probe_layers(self, "crossing", layers)
	},
	place = proc(self: ^Erased_Placement, layer: ^Placing_Layer, cx: ^Place_Cx) {
		probe_layers(self, "place", {layer^})
		if cx.records != nil {
			data := Placed_Symbol_Data {
				key   = strings.clone("key", cx.records.allocator),
				layer = strings.clone(probe_of(self).name, cx.records.allocator),
			}
			append(cx.records, data)
		}
		if cx.tested != nil {
			append(cx.tested, Tested_Shape{placed = true})
		}
	},
	commit = proc(self: ^Erased_Placement, cx: ^Commit_Cx) -> Placed {
		// The empty placement's fade is over by far.
		percent := support.saturating_cast(int, min(cx.fade, 9) * 100)
		fmt.sbprintf(probe_of(self).calls, "%s commit %d; ", probe_of(self).name, percent)
		return probe_of(self).placed
	},
	update = proc(self: ^Erased_Placement, cx: ^Placement_Update_Cx) {
		assert(cx.index != nil && cx.changed != nil && cx.ground == nil)
		probe_layers(self, "update placed" if cx.placed else "update", nil)
	},
	forget_buckets = proc(self: ^Erased_Placement) {
		probe_layers(self, "forget_buckets", nil)
	},
	forget_placement = proc(self: ^Erased_Placement) {
		probe_layers(self, "forget_placement", nil)
	},
	clear_offscreen = proc(self: ^Erased_Placement) {
		probe_layers(self, "clear_offscreen", nil)
	},
	handle_wrap_jump = proc(self: ^Erased_Placement, wrap_delta: i16) {
		fmt.sbprintf(probe_of(self).calls, "%s wrap %d; ", probe_of(self).name, wrap_delta)
	},
	as_any = proc(self: ^Erased_Placement) -> any {
		return any{probe_of(self), typeid_of(Probe)}
	},
	destroy = proc(_: ^Erased_Placement) {},
}

// A render layer of which `placements_collect` reads the style.
Base_Layer :: struct {
	render_layer: Render_Layer,
	base:         Render_Layer_Base,
}

@(rodata)
base_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {
		return &container_of(self, Base_Layer, "render_layer").base
	},
}

// Two participants, `symbol`'s then `circle`'s, and the frames they place in.
Probes :: struct {
	symbol, circle: Probe,
	calls:          strings.Builder, // Owned.
	placements:     Placements, // Owned.
	parameters:     Update_Parameters, // Owned.
	registry:       ^mln_style.Style_Registry, // Strong.
	// The frame's layers, bottom to top, whose keys count from 0.
	layers:         [dynamic]mln_style.Layer, // Owned.
}

// Sets up `self`, which stays where it is until `probes_destroy`.
probes_init :: proc(self: ^Probes, mode: Map_Mode, layers: ..string) {
	self.calls = strings.builder_make()
	self.symbol = {
		erased_placement = {vtable = &probe_vtable},
		name = "symbol",
		calls = &self.calls,
		placed = PLACED_DEFAULT,
	}
	self.circle = self.symbol
	self.circle.name = "circle"
	self.placements.controller = placement_controller_make()
	self.placements.collisions = collisions_default()
	self.placements.allocator = context.allocator
	for probe in ([?]^Probe{&self.symbol, &self.circle}) {
		append(&self.placements.participants, &probe.erased_placement)
		append(&self.placements.placing, make([dynamic]Placing_Layer))
	}
	types := [?]^mln_style.Erased_Style_Layer_Type {
		mln_style.style_entry(&mln_style.symbol_style_layer_type),
		mln_style.style_entry(&mln_style.circle_style_layer_type),
		mln_style.style_entry(&mln_style.fill_style_layer_type),
	}
	self.registry = support.arc_create(
		mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {}),
		mln_style.style_registry_destroy,
	)
	mln_style.style_registry_enable_experimental_style(self.registry)
	style_ := mln_style.shared_style_create(mln_style.style_make(support.arc_clone(self.registry)))
	self.parameters = render_tests_update_parameters(style_, view_at(5), mode)
	probes_set_layers(self, ..layers)
}

// Each layer is its type, its source, and its collision groups' JSON or nothing.
probes_set_layers :: proc(self: ^Probes, layers: ..string) {
	probes_clear_layers(self)
	for text in layers {
		type, _, rest := strings.partition(text, " ")
		source, _, groups := strings.partition(rest, " ")
		layout := fmt.tprintf(`"org.maplibre.mlnrs:symbol-collision-groups": %s`, groups) if groups != "" else ""
		json_ := fmt.tprintf(`{{"id": "l", "type": "%s", "source": "%s", "layout": {{%s}}}}`, type, source, layout)
		value, parse_err := serde_json.from_str(json_, context.temp_allocator)
		fmt.assertf(parse_err == nil, "%s is JSON", json_)
		convertible := mln_style.convertible_from_t(&value)
		error: mln_style.Convertible_Error
		layer_, ok := mln_style.convert_layer(self.registry, &convertible, &error)
		fmt.assertf(ok, "%s: %s", json_, error.message)
		append(&self.layers, layer_)
	}
}

probes_clear_layers :: proc(self: ^Probes) {
	support.destroy_all(self.layers[:], mln_style.layer_destroy)
	clear(&self.layers)
}

probes_destroy :: proc(self: ^Probes) {
	placements_destroy(&self.placements)
	probes_clear_layers(self)
	delete(self.layers)
	update_parameters_destroy(&self.parameters)
	support.arc_release(self.registry)
	strings.builder_destroy(&self.calls)
}

// The frame at `at`: what its placement step did, and what the participants were
// called with from there on. Borrowed: valid until the next frame.
probes_frame :: proc(self: ^Probes, at: Maybe(time.Tick), fading_tiles := false) -> (Placed_Frame, string) {
	self.parameters.time_point = at
	placements_begin_frame(&self.placements)
	for &layer_, key in self.layers {
		render_layer_ := Base_Layer {
			render_layer = {vtable = &base_layer_vtable},
			base = {style = layer_.style},
		}
		name := mln_style.erased_layer_style_type_name(layer_.style)
		participant := placements_participant_of(&self.placements, name) or_continue
		placements_collect_for(&self.placements, participant, key, &render_layer_.render_layer, nil, nil)
	}
	strings.builder_reset(&self.calls)
	buckets: Laid_Buckets
	placed := placements_place(&self.placements, &self.parameters, nil, &buckets, fading_tiles)
	changed: Changed_Buckets
	visible_images: Image_Names
	placements_update(
		&self.placements,
		&self.parameters.view,
		self.parameters.mode,
		placed.changed,
		&buckets,
		&changed,
		&visible_images,
	)
	return placed, strings.to_string(self.calls)
}

expect_frame :: proc(
	t: ^testing.T,
	self: ^Probes,
	at: Maybe(time.Tick),
	expected: Placed_Frame,
	calls: string,
	fading_tiles := false,
	loc := #caller_location,
) {
	placed, called := probes_frame(self, at, fading_tiles)
	testing.expect_value(t, placed, expected, loc = loc)
	testing.expect_value(t, called, calls, loc = loc)
}

// A continuous map's layers place topmost first in groups of their own, each
// participant's by its own list, and place again only when due for a reason.
@(test)
port__placement__run__a_continuous_map_places_when_due_for_a_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	probes: Probes
	// The odd ones don't place, nor does a layer of a type without a participant.
	probes_init(
		&probes,
		.Continuous,
		"symbol a",
		"symbol a",
		`symbol a ["pins"]`,
		"circle b",
		"circle b",
		"circle b",
		"fill a",
	)
	defer probes_destroy(&probes)
	probes.symbol.placed = {
		changed = true,
		settled = false,
	}
	start := start_time()
	after :: proc(start: time.Tick, ms: int) -> time.Tick {
		return time.tick_add(start, time.Duration(ms) * time.Millisecond)
	}
	PREPARE :: "symbol prepare 0@2/0 2@1/1; circle prepare 4@0/0; "
	PLACE :: "symbol begin Continuous stride 1; circle begin Continuous stride 1; circle place 4@0/0; symbol place 2@1/1; symbol place 0@2/0; "
	UPDATE :: "symbol update; circle update; "
	UPDATE_PLACED :: "symbol update placed; circle update placed; "

	// The first frame places. What it shows isn't settled, so it asks for another,
	// no sooner for its new items.
	probes.circle.prepared.added = true
	expect_frame(
		t,
		&probes,
		start,
		{changed = true, fade = 0, repaint_at = after(start, 300)},
		PREPARE + PLACE + "symbol commit 900; circle commit 900; " + UPDATE_PLACED,
	)
	probes.circle.prepared.added = false
	testing.expect_value(t, probes.placements.controller.commits, 1)
	testing.expect(t, placements_has_transitions(&probes.placements, after(start, 299)))
	testing.expect(t, !placements_has_transitions(&probes.placements, after(start, 300)))
	// Not due yet; sooner where a flat view has new items, but not a tilted one.
	expect_frame(
		t,
		&probes,
		after(start, 15),
		{changed = false, fade = 0.05, repaint_at = after(start, 300)},
		PREPARE + UPDATE,
	)
	probes.circle.prepared.added = true
	expect_frame(
		t,
		&probes,
		after(start, 15),
		{changed = false, fade = 0.05, repaint_at = after(start, 30)},
		PREPARE + UPDATE,
	)
	flat := probes.parameters.view
	probes.parameters.view = view_at(5, 30)
	placed, _ := probes_frame(&probes, after(start, 75))
	testing.expect_value(t, placed, Placed_Frame{changed = false, fade = 0.25, repaint_at = after(start, 300)})
	view_destroy(&probes.parameters.view)
	probes.parameters.view = flat
	probes.circle.prepared.added = false
	// Once due it places, against how far the last had faded.
	probes.symbol.placed = PLACED_DEFAULT
	expect_frame(
		t,
		&probes,
		after(start, 300),
		{changed = true, fade = 0, repaint_at = nil},
		PREPARE + PLACE + "symbol commit 100; circle commit 100; " + UPDATE_PLACED,
	)
	// Nothing would change.
	expect_frame(t, &probes, after(start, 900), {changed = false, fade = 2, repaint_at = nil}, PREPARE + UPDATE)

	// Each other reason to place, on a settled placement: its own inputs...
	expect_places :: proc(
		t: ^testing.T,
		probes: ^Probes,
		at: time.Tick,
		fading_tiles := false,
		loc := #caller_location,
	) {
		placed, _ := probes_frame(probes, at, fading_tiles)
		testing.expect_value(t, placed, Placed_Frame{changed = true, fade = 0}, loc = loc)
		// Only once.
		again, _ := probes_frame(probes, at)
		testing.expect_value(t, again, Placed_Frame{changed = false, fade = 0}, loc = loc)
	}
	probes.circle.prepared.changed = true
	placed, _ = probes_frame(&probes, after(start, 1000))
	testing.expect(t, placed.changed)
	// ...which say when, not due.
	placed, _ = probes_frame(&probes, after(start, 1150))
	testing.expect_value(t, placed, Placed_Frame{changed = false, fade = 0.5, repaint_at = after(start, 1300)})
	probes.circle.prepared.changed = false
	// Tiles that wait for it.
	expect_places(t, &probes, after(start, 2000), true)
	// The shapes a layer reads.
	testing.expect(t, placements_tested(&probes.placements) == nil)
	placements_record_tested(&probes.placements, true)
	expect_places(t, &probes, after(start, 3000))
	tested := placements_tested(&probes.placements)
	if testing.expect(t, tested != nil) {
		testing.expect_value(t, len(tested.tested_shapes), 3)
		testing.expect_value(t, support.arc_strong_count(tested), 2)
	}
	support.arc_release(tested)
	placements_record_tested(&probes.placements, false)
	testing.expect(t, placements_tested(&probes.placements) == nil)
	// The groups of its layers, though as many collide as before.
	probes_set_layers(&probes, `symbol a ["pins"]`, "symbol a", "symbol a", "circle b", "circle b")
	expect_places(t, &probes, after(start, 4000))
	// Which of the groups collide, in the same order.
	probes_set_layers(&probes, `symbol a ["b"]`, "symbol a", `symbol a ["a"]`)
	expect_places(t, &probes, after(start, 4300))
	probes_set_layers(&probes, `symbol a ["a", "b"]`, "symbol a", `symbol a ["a"]`)
	expect_places(t, &probes, after(start, 4600))
	// One layer less, in the group of others.
	probes_set_layers(&probes, "symbol a", "symbol a", "symbol a")
	expect_places(t, &probes, after(start, 4900))
	probes_set_layers(&probes, "symbol a")
	expect_places(t, &probes, after(start, 5200))
	probes_set_layers(&probes, `symbol a ["pins"]`, "symbol a", "symbol a", "circle b", "circle b")
	expect_places(t, &probes, after(start, 5500))
	// The sources collide apart: then the circles are in a group of their own.
	probes.parameters.cross_source_collisions = false
	expect_frame(
		t,
		&probes,
		after(start, 6500),
		{changed = true, fade = 0},
		"symbol prepare 0@2/2 2@1/1; circle prepare 4@0/0; symbol begin Continuous stride 1; circle begin Continuous stride 1; circle place 4@0/0; symbol place 2@1/1; symbol place 0@2/2; symbol commit 333; circle commit 333; " +
		UPDATE_PLACED,
	)
	probes.parameters.cross_source_collisions = true

	// A participant without layers forgets what it kept, though the others place.
	probes_set_layers(&probes, "symbol a")
	expect_frame(
		t,
		&probes,
		after(start, 7500),
		{changed = true, fade = 0},
		"symbol prepare 0@0/0; circle prepare; circle forget_buckets; circle forget_placement; symbol begin Continuous stride 0; circle begin Continuous stride 0; symbol place 0@0/0; symbol commit 333; circle commit 333; " +
		UPDATE_PLACED,
	)
	// Without any the placement goes, once.
	probes_set_layers(&probes)
	FORGET :: "symbol prepare; circle prepare; symbol forget_buckets; symbol forget_placement; circle forget_buckets; circle forget_placement; "
	commits := probes.placements.controller.commits
	expect_frame(t, &probes, after(start, 8500), {changed = true, fade = 1}, FORGET + UPDATE_PLACED)
	expect_frame(t, &probes, after(start, 8500), {changed = false, fade = 1}, FORGET + UPDATE)
	testing.expect_value(t, probes.placements.controller.commits, commits + 2)
}

// A still image places every frame, and no participant keeps its buckets; tile
// mode places what crosses the tiles' borders first, and records what it placed.
@(test)
port__placement__run__a_still_image_places_every_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	probes: Probes
	probes_init(&probes, .Tile, "symbol a", "fill a", "symbol a")
	defer probes_destroy(&probes)
	placements_collect_placed_symbol_data(&probes.placements, true)
	FORGET :: "symbol forget_buckets; circle forget_buckets; symbol update placed; circle update placed; "
	expect_frame(
		t,
		&probes,
		nil,
		{changed = true, fade = 1},
		"symbol prepare 0@1/0 2@0/0; circle prepare; symbol begin Tile stride 0; circle begin Tile stride 0; symbol crossing 0@1/0 2@0/0; symbol place 2@0/0; symbol place 0@1/0; symbol commit 100; circle commit 100; " +
		FORGET,
	)
	records := placements_placed_symbols_data(&probes.placements)
	if testing.expect_value(t, len(records), 2) {
		testing.expect_value(t, records[1].layer, "symbol")
	}
	testing.expect(t, !placements_has_transitions(&probes.placements, nil))

	// Another image, whose layer's groups follow the zoom. Only tile mode records.
	probes.parameters.mode = .Static
	probes_set_layers(
		&probes,
		`symbol a ["step", ["zoom"], ["literal", ["pins"]], 10, ["literal", ["default"]]]`,
		"fill a",
		"circle a",
		"fill a",
		`symbol a ["literal", []]`,
		"fill a",
		`symbol a ["global-state", "unset"]`,
	)
	STATIC :: "symbol commit 100; circle commit 100; " + FORGET
	expect_frame(
		t,
		&probes,
		nil,
		{changed = true, fade = 1},
		"symbol prepare 0@3/2 4@1/1 6@0/0; circle prepare 2@2/0; symbol begin Static stride 1; circle begin Static stride 1; symbol place 6@0/0; symbol place 4@1/1; circle place 2@2/0; symbol place 0@3/2; " +
		STATIC,
	)
	testing.expect_value(t, len(placements_placed_symbols_data(&probes.placements)), 0)
	view_destroy(&probes.parameters.view)
	probes.parameters.view = view_at(10)
	expect_frame(
		t,
		&probes,
		nil,
		{changed = true, fade = 1},
		"symbol prepare 0@3/0 4@1/1 6@0/0; circle prepare 2@2/0; symbol begin Static stride 1; circle begin Static stride 1; symbol place 6@0/0; symbol place 4@1/1; circle place 2@2/0; symbol place 0@3/0; " +
		STATIC,
	)

	// Without layers what an earlier image placed goes.
	probes_set_layers(&probes)
	NONE :: "symbol prepare; circle prepare; symbol forget_placement; circle forget_placement; symbol forget_buckets; circle forget_buckets; "
	expect_frame(t, &probes, nil, {changed = true, fade = 1}, NONE + "symbol update placed; circle update placed; ")
	expect_frame(t, &probes, nil, {changed = false, fade = 1}, NONE + "symbol update; circle update; ")
}

@(test)
port__placement__run__placements_reach_their_participants :: proc(t: ^testing.T) {
	testkit.begin(t)
	probes: Probes
	probes_init(&probes, .Continuous)
	defer probes_destroy(&probes)
	placements_handle_wrap_jump(&probes.placements, -1)
	placements_clear_offscreen(&probes.placements)
	placements_forget_buckets(&probes.placements)
	testing.expect_value(
		t,
		strings.to_string(probes.calls),
		"symbol wrap -1; circle wrap -1; symbol clear_offscreen; circle clear_offscreen; symbol forget_buckets; symbol forget_placement; circle forget_buckets; circle forget_placement; ",
	)
	testing.expect(t, placements_get(&probes.placements, Probe) == &probes.symbol)
	testing.expect(t, placements_get(&probes.placements, Marks) == nil)
	found, ok := &placements_get_by_layer_type(&probes.placements, "circle").(Probe)
	testing.expect(t, ok && found == &probes.circle)
	testing.expect(t, placements_get_by_layer_type(&probes.placements, "fill") == nil)
	index := &probes.placements.controller.placement.collision_index
	testing.expect(t, &probes.placements.controller.placement.collision_index == index)
}

// What the `collect` of a participant got last.
Collected :: struct {
	key:    int,
	source: Maybe(Source_Key),
	values: ^Evaluated_Layer(mln_style.Circle), // Borrowed: the test's.
	ids:    [4]Overscaled_Tile_ID,
	count:  int,
}

Circles :: Features(Test_Layout(mln_style.Circle), mln_style.Circle, Test_Bucket(Test_Circle_Binders))

// A participant gets its layer's values, and of the source's tiles those that the
// layer's update found, in the order it found them.
@(test)
port__placement__run__a_participant_collects_the_tiles_its_layer_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	type := Placement_Type(Collected, Test_Features(mln_style.Circle), mln_style.Circle, Circles, Objects_Mesh) {
		layer = &test_circle_features_type,
		default = proc(_: runtime.Allocator) -> Collected {return {}},
		collect = proc(self: ^Collected, layer_: ^Collect_Cx(mln_style.Circle), tiles: []Frame_Tile(Circles)) -> bool {
			self^ = {
				key    = layer_.key,
				source = layer_.source,
				values = layer_.values,
				count  = len(tiles),
			}
			for tile, i in tiles {
				self.ids[i] = frame_tile_id(tile)
			}
			return len(tiles) != 0
		},
	}
	box := participant(&type)
	defer erased_placement_destroy(box)
	testing.expect_value(t, erased_placement_layer_type(box), "circle")

	json_, parse_err := serde_json.from_str(`{"id": "c", "type": "circle"}`)
	testing.expect(t, parse_err == nil)
	evaluated := layer(json_)
	defer erased_evaluated_layer_release(evaluated)
	values, ok := as_evaluated_layer(mln_style.Circle, evaluated)
	testing.expect(t, ok)
	render_layer_ := Base_Layer {
		render_layer = {vtable = &base_layer_vtable},
		base = {
			evaluated_properties = evaluated,
			style = erased_evaluated_layer_style(evaluated),
			found = {start = 1, end = 3},
		},
	}
	tiles: [3]Render_Tile
	for &tile, x in tiles {
		tile.id = Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(2, u32(x), 0)}
		tile.overscaled_z = 2
	}
	contents: [3]Maybe(Tile_Content)
	found := [?]Found_Tile{{tile = 1}, {tile = 2}, {tile = 0}, {tile = 1}}
	source_tiles := Frame_Source_Tiles {
		tiles     = tiles[:],
		contents  = contents[:],
		found     = found[:],
		occluders = nil,
	}

	testing.expect(t, erased_placement_collect(box, 6, &render_layer_.render_layer, source_tiles, Source_Key(9)))
	collected, _ := &erased_placement_as_any(box).(Collected)
	testing.expect_value(t, collected.key, 6)
	testing.expect_value(t, collected.source, Source_Key(9))
	testing.expect(t, collected.values == values)
	testing.expect_value(t, collected.count, 2)
	testing.expect_value(t, collected.ids[0].canonical.x, 2)
	testing.expect_value(t, collected.ids[1].canonical.x, 0)
	// A layer without tiles.
	testing.expect(t, !erased_placement_collect(box, 7, &render_layer_.render_layer, nil, nil))
	testing.expect_value(t, collected.key, 7)
	testing.expect_value(t, collected.source, nil)
}
