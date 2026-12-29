#+test
#+private file
// Verifies animated noise clock behavior (relative origin, deterministic clock
// stepping, and static vs moving noise).
package mln_plugins_image_process_tests_animated_noise

import "base:intrinsics"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_image_process "mln:plugins/image_process"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// Whether `err` is nil. Fails the test with `what` and the error's text
// otherwise.
expect_ok :: proc(
	t: ^testing.T,
	err: $E,
	format: proc(b: ^strings.Builder, err: E),
	what: string,
	loc := #caller_location,
) -> bool where intrinsics.type_has_nil(E) {
	if err == nil {
		return true
	}
	b := strings.builder_make(context.temp_allocator)
	format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// The frames of `style` rendered offscreen at each of `steps` past `start`.
// `ok` is false once the test failed, or is skipped for want of a Metal device.
// Free the frames with `frames_destroy`, whatever `ok` is.
render_frames :: proc(
	t: ^testing.T,
	style: string,
	start: time.Tick,
	steps: []time.Duration,
	allocator := context.allocator,
) -> (
	out: [dynamic]mln_style.Premultiplied_Image,
	ok: bool,
) {
	out = make([dynamic]mln_style.Premultiplied_Image, 0, len(steps), allocator)
	size := mln_style.Size{64, 48}
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_builtins.register_builtins(&builder)
	if !expect_ok(t, builtins_err, mln_style.register_error_format, "register_builtins") do return
	plugin_err := mln_image_process.register(&builder.plugin_registrar)
	if !expect_ok(t, plugin_err, mln_plugin.error_format, "register") do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}

	context_options := mln_engine.Context_Options{}
	context_, context_err := mln_engine.context_with_registry(&context_options, registry)
	defer mln_engine.context_destroy(&context_)
	if !expect_ok(t, context_err, mln_style.error_format, "context_with_registry") do return
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	options.size = size
	options.scale_factor = 1.0
	map_, map_err := mln_engine.context_create_map(&context_, options)
	defer mln_engine.map_destroy(&map_)
	if !expect_ok(t, map_err, mln_style.error_format, "context_create_map") do return
	mln_engine.map_hold_frame_clock(&map_, start)
	device, device_err := render_test.harness_device()
	// Only a machine without a GPU skips the test: a backend that this build
	// lacks, or that `MLN_RENDER_BACKEND` misnames, fails it.
	has_device := device_err == nil || device_err.message != NO_METAL_DEVICE
	if !testkit.require_metal(t, has_device) do return
	if !expect_ok(t, device_err, mln_style.error_format, "harness_device") do return
	target_err := mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size, device = device})
	if !expect_ok(t, target_err, mln_style.error_format, "map_set_target") do return
	style_err := mln_engine.map_set_style_json(&map_, style)
	if !expect_ok(t, style_err, mln_style.style_load_error_format, "map_set_style_json") do return

	for offset in steps {
		mln_engine.map_hold_frame_clock(&map_, time.tick_add(start, offset))
		repaint_err := mln_engine.map_request_repaint(&map_)
		if !expect_ok(t, repaint_err, mln_style.error_format, "map_request_repaint") do return
		frame, frame_err := mln_engine.map_render(&map_, .Force)
		defer mln_engine.frame_result_destroy(&frame)
		if !expect_ok(t, frame_err, mln_style.error_format, "map_render") do return
		if !testing.expect_value(t, frame.disposition, mln_engine.Frame_Disposition.Rendered) do return
		image, image_err := mln_engine.map_read_pixels(&map_, allocator)
		if !expect_ok(t, image_err, mln_style.error_format, "map_read_pixels") do return
		append(&out, image)
	}
	return out, true
}

frames_destroy :: proc(frames: ^[dynamic]mln_style.Premultiplied_Image) {
	for &frame in frames {
		mln_style.bitmap_image_destroy(&frame)
	}
	delete(frames^)
	frames^ = nil
}

// Returns memory from `allocator`; free it with `delete`.
noise_style :: proc(speed: f32, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(
		&b,
		`{
  "version": 8,
  "center": [20.0, 20.0],
  "zoom": 3,
  "sources": {},
  "layers": [
    {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
    {
      "id": "noise",
      "type": "org.maplibre.mlnrs.plugin.image-process",
      "org.maplibre.mlnrs.plugin:operations": [
        {"type": "gradient", "kind": "radial", "center": [0, 0], "radius": 40},
        {"type": "invert"},
        {"type": "noise", "size": 12, "amount": 0.45, "speed": `,
	)
	support.write_rust_display_f32(&b, speed)
	strings.write_string(
		&b,
		`, "anchor": "adaptive"},
        {"type": "color", "color": "#60c0ff"}
      ]
    }
  ]
}`,
	)
	return strings.to_string(b)
}

@(test)
animated_noise_advances_deterministically_with_a_held_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	t0 := mln_style.clock_now(nil)
	style := noise_style(20.0)
	defer delete(style)
	steps := [2]time.Duration{0, 500 * time.Millisecond}

	first_run, first_ok := render_frames(t, style, t0, steps[:])
	defer frames_destroy(&first_run)
	if !first_ok do return
	testing.expect(
		t,
		!slice.equal(first_run[0].data[:], first_run[1].data[:]),
		"animated noise should change when the clock advances",
	)

	// A second map starting at a different wall-clock instant should produce
	// the exact same frames at the same relative elapsed durations.
	second_run, second_ok := render_frames(t, style, time.tick_add(t0, 10 * time.Second), steps[:])
	defer frames_destroy(&second_run)
	if !second_ok do return
	testing.expect(
		t,
		slice.equal(first_run[0].data[:], second_run[0].data[:]),
		"elapsed=0 should be independent of absolute start time",
	)
	testing.expect(
		t,
		slice.equal(first_run[1].data[:], second_run[1].data[:]),
		"elapsed=500ms should be independent of absolute start time",
	)

	// Static noise (speed = 0) stays unchanged across clock advances.
	static_style := noise_style(0.0)
	defer delete(static_style)
	static_run, static_ok := render_frames(t, static_style, t0, steps[:])
	defer frames_destroy(&static_run)
	if !static_ok do return
	testing.expect(
		t,
		slice.equal(static_run[0].data[:], static_run[1].data[:]),
		"static noise should not change over time",
	)
}
