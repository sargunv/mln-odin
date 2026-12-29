#+test
#+private file
package mln_builtins

import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The ramp of the expression `json_`. The caller frees it with
// `mln_style.color_ramp_property_value_destroy`.
ramp_of :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> mln_style.Color_Ramp_Property_Value {
	value, json_err := serde_json.from_str(json_)
	defer serde_json.value_destroy(&value)
	if json_err != nil {
		testing.fail_now(t, "the ramp isn't JSON", loc)
	}
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	info := mln_style.Property_Info {
		name  = "heatmap-color",
		scope = .Paint,
	}
	convertible := mln_style.convertible_from_t(&value)
	ramp, err := mln_style.color_ramp_property_value_convert(
		mln_style.Color_Ramp_Property_Value,
		&convertible,
		&info,
		functions,
	)
	if failure, failed := err.?; failed {
		testing.fail_now(t, failure.message, loc)
	}
	return ramp
}

// Checks the size and the texels of `image`, and frees it.
expect_texels :: proc(
	t: ^testing.T,
	image: mln_style.Premultiplied_Image,
	ok: bool,
	width, height: u32,
	texels: [][4]u8,
	loc := #caller_location,
) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, image.size, {width, height}, loc)
	actual := slice.reinterpret([][4]u8, image.data[:])
	testing.expectf(t, slice.equal(actual, texels), "%v, not %v", actual, texels, loc = loc)
}

@(test)
port__layers__color_ramp__an_images_texels_start_at_each_fraction_of_its_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	ramp := ramp_of(t, `["interpolate", ["linear"], ["heatmap-density"], 0, "black", 1, "white"]`)
	defer mln_style.color_ramp_property_value_destroy(&ramp)
	expect_texels(
		t,
		color_ramp_image(&ramp, 4, nil, nil),
		4,
		1,
		{{0, 0, 0, 255}, {63, 63, 63, 255}, {127, 127, 127, 255}, {191, 191, 191, 255}},
	)
	translucent := ramp_of(t, `["step", ["heatmap-density"], "rgba(255, 0, 255, 0.5)", 0.5, "white"]`)
	defer mln_style.color_ramp_property_value_destroy(&translucent)
	expect_texels(t, color_ramp_image(&translucent, 2, nil, nil), 2, 1, {{127, 0, 127, 127}, {255, 255, 255, 255}})
	undefined: mln_style.Color_Ramp_Property_Value
	testing.expect(t, testkit.maybe(color_ramp_image(&undefined, 4, nil, nil)) == nil)
}

@(test)
port__layers__color_ramp__a_rows_texels_reach_both_ends_of_its_part :: proc(t: ^testing.T) {
	testkit.begin(t)
	ramp := ramp_of(t, `["interpolate", ["linear"], ["heatmap-density"], 0, "black", 1, "white"]`)
	defer mln_style.color_ramp_property_value_destroy(&ramp)
	expect_texels(
		t,
		color_ramp_rows(&ramp, 3, {{0.0, 1.0}, {0.5, 1.0}}, nil, nil),
		3,
		2,
		{
			{0, 0, 0, 255},
			{127, 127, 127, 255},
			{255, 255, 255, 255},
			{127, 127, 127, 255},
			{191, 191, 191, 255},
			{255, 255, 255, 255},
		},
	)
	undefined: mln_style.Color_Ramp_Property_Value
	testing.expect(t, testkit.maybe(color_ramp_rows(&undefined, 3, {{0.0, 1.0}}, nil, nil)) == nil)
}

// A global state whose `hot` is `color`. Release it with `support.arc_release`.
state_of :: proc(color: string) -> ^mln_style.Shared_Global_State_Map {
	state := mln_style.value_object_make()
	mln_style.sorted_map_insert(&state, strings.clone("hot"), mln_style.Feature_Value(strings.clone(color)))
	return support.arc_create(
		mln_style.Shared_Global_State_Map{global_state_map = state},
		mln_style.shared_global_state_map_destroy,
	)
}

// Release it with `support.arc_release`.
keys_of :: proc(key: string) -> ^mln_style.Shared_Sorted_Set(string) {
	return support.arc_create(
		mln_style.Shared_Sorted_Set(string){sorted_set = mln_style.sorted_set_from_slice([]string{key}, nil)},
		mln_style.shared_sorted_set_destroy,
	)
}

// Only a change to what a ramp reads asks for a new one, and the state keeps
// the last global state and camera that it was given either way.
@(test)
port__layers__color_ramp__a_state_asks_for_a_new_ramp_when_what_it_reads_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain := ramp_of(t, `["interpolate", ["linear"], ["heatmap-density"], 0, "black", 1, "white"]`)
	defer mln_style.color_ramp_property_value_destroy(&plain)
	stateful := ramp_of(t, `["step", ["heatmap-density"], "black", 0.5, ["to-color", ["global-state", "hot"]]]`)
	defer mln_style.color_ramp_property_value_destroy(&stateful)
	pitched := ramp_of(
		t,
		`["interpolate", ["linear"], ["heatmap-density"], 0, "black", 1, ["case", [">", ["pitch"], 30], "red", "blue"]]`,
	)
	defer mln_style.color_ramp_property_value_destroy(&pitched)

	state: Color_Ramp_State
	defer color_ramp_state_destroy(&state)
	// The parameters borrow what they hold here.
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	testing.expect(t, !color_ramp_state_update(&state, &stateful, &parameters))
	testing.expect(t, color_ramp_state_global_state(&state) == nil)
	parameters.layer_changed = true
	testing.expect(t, color_ramp_state_update(&state, &plain, &parameters))
	parameters.layer_changed = false

	red, blue := state_of("red"), state_of("blue")
	defer support.arc_release(red)
	defer support.arc_release(blue)
	hot, other := keys_of("hot"), keys_of("other")
	defer support.arc_release(hot)
	defer support.arc_release(other)

	parameters.global_state, parameters.changed_global_state_keys = red, hot
	testing.expect(t, color_ramp_state_update(&state, &stateful, &parameters))
	testing.expect(t, color_ramp_state_global_state(&state) == &red.global_state_map)
	expect_texels(
		t,
		color_ramp_image(&stateful, 2, color_ramp_state_global_state(&state), nil),
		2,
		1,
		{{0, 0, 0, 255}, {255, 0, 0, 255}},
	)
	// The same state again.
	testing.expect(t, !color_ramp_state_update(&state, &stateful, &parameters))
	// Another state, of which only a key that the ramp doesn't read changed.
	parameters.global_state, parameters.changed_global_state_keys = blue, other
	testing.expect(t, !color_ramp_state_update(&state, &stateful, &parameters))
	testing.expect(t, color_ramp_state_global_state(&state) == &blue.global_state_map)
	// Unknown changes count for a ramp that reads the state only.
	parameters.global_state, parameters.changed_global_state_keys = red, nil
	testing.expect(t, color_ramp_state_update(&state, &stateful, &parameters))
	parameters.global_state = blue
	testing.expect(t, !color_ramp_state_update(&state, &plain, &parameters))

	camera := mln_style.Camera_Context{}
	camera.pitch = 60.0
	parameters.camera, parameters.camera_changed = camera, true
	testing.expect(t, !color_ramp_state_update(&state, &plain, &parameters))
	testing.expect(t, color_ramp_state_update(&state, &pitched, &parameters))
	testing.expect_value(t, state.camera, camera)
	expect_texels(
		t,
		color_ramp_rows(&pitched, 2, {{0.0, 1.0}}, nil, state.camera),
		2,
		1,
		{{0, 0, 0, 255}, {255, 0, 0, 255}},
	)
	// A host function's change is nothing to a ramp that calls none.
	parameters.camera_changed, parameters.host_changed = false, true
	testing.expect(t, !color_ramp_state_update(&state, &pitched, &parameters))
}
