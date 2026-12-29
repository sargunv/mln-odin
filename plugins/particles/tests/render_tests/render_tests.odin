#+test
#+private file
// The render-test suite of `org.maplibre.mlnrs.plugin.particle-overlay`
// (render-tests/), and tests of the layer on a map that draws frame by frame.
package mln_plugins_particles_tests_render_tests

import "base:intrinsics"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_particles "mln:plugins/particles"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// How long one run of the suite may take.
RENDER_TIMEOUT :: 15 * time.Minute

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the tests render nothing without
// one, and only that skips them. A device that fails otherwise, or a
// `render_test.harness_device` that fails (as when `MLN_RENDER_BACKEND` doesn't
// name Metal), fails the tests that need it.
has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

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

// Adds the types that the suite's maps draw with.
register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_plugin.Error) {
	mln_particles.register(&builder.plugin_registrar) or_return
	return mln_engine.registry_builder_add_projection_plugin(
		builder,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
}

run_render_tests :: proc(t: ^testing.T, name: string, tile_worker_codec: int, loc := #caller_location) {
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	// Where render-tests/ is, and where the report goes.
	built, tmp := testkit.crate_file("crates/plugins/particles", ""), testkit.temp_dir(t)
	testing.expectf(t, render_test.crate_tests_pass(built, tmp, name, tile_worker_codec, {
			call = proc(env: rawptr, builder: ^mln_engine.Registry_Builder) -> Maybe(string) {
				err := register(builder)
				if err == nil {
					return nil
				}
				b := strings.builder_make(context.temp_allocator)
				mln_plugin.error_format(&b, err)
				return strings.to_string(b)
			},
		}), "particles render tests failed (tile_worker_codec=%d)", tile_worker_codec, loc = loc)
}

@(test)
render_tests :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	if !testkit.require_metal(t, has_metal_device()) do return
	run_render_tests(t, "particles_render_tests", 0)
}

@(test)
render_tests_through_the_codec :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	if !testkit.require_metal(t, has_metal_device()) do return
	run_render_tests(t, "particles_render_tests_through_the_codec", 2)
}

Offscreen_Harness :: struct {
	map_:  mln_engine.Map,
	start: time.Tick,
}

// `ok` is false once a step failed, which fails the test. Free the harness with
// `offscreen_harness_destroy`, whatever `ok` is.
offscreen_harness_make :: proc(
	t: ^testing.T,
	size: mln_style.Size,
	style: string,
	start: time.Tick,
	loc := #caller_location,
) -> (
	harness: Offscreen_Harness,
	ok: bool,
) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_builtins.register_builtins(&builder)
	expect_ok(t, builtins_err, mln_style.register_error_format, "register_builtins", loc) or_return
	plugin_err := mln_particles.register(&builder.plugin_registrar)
	expect_ok(t, plugin_err, mln_plugin.error_format, "register", loc) or_return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}

	context_options := mln_engine.Context_Options{}
	context_, context_err := mln_engine.context_with_registry(&context_options, registry)
	defer mln_engine.context_destroy(&context_)
	expect_ok(t, context_err, mln_style.error_format, "context_with_registry", loc) or_return
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	options.size = size
	options.scale_factor = 1.0
	map_, map_err := mln_engine.context_create_map(&context_, options)
	harness = {
		map_  = map_,
		start = start,
	}
	expect_ok(t, map_err, mln_style.error_format, "context_create_map", loc) or_return
	mln_engine.map_hold_frame_clock(&harness.map_, start)
	device, device_err := render_test.harness_device()
	expect_ok(t, device_err, mln_style.error_format, "harness_device", loc) or_return
	target := mln_engine.Map_Target_Offscreen {
		size   = size,
		device = device,
	}
	target_err := mln_engine.map_set_target(&harness.map_, target)
	expect_ok(t, target_err, mln_style.error_format, "map_set_target", loc) or_return
	style_err := mln_engine.map_set_style_json(&harness.map_, style)
	expect_ok(t, style_err, mln_style.style_load_error_format, "map_set_style_json", loc) or_return
	return harness, true
}

offscreen_harness_destroy :: proc(self: ^Offscreen_Harness) {
	mln_engine.map_destroy(&self.map_)
	self^ = {}
}

// Takes ownership of `image`. Whether it succeeded.
offscreen_harness_add_image :: proc(
	t: ^testing.T,
	self: ^Offscreen_Harness,
	image: mln_style.Style_Image,
	loc := #caller_location,
) -> bool {
	err := mln_engine.map_set_style_image(&self.map_, image)
	return expect_ok(t, err, mln_style.error_format, "map_set_style_image", loc)
}

// Whether it succeeded.
offscreen_harness_add_layer :: proc(
	t: ^testing.T,
	self: ^Offscreen_Harness,
	json_: string,
	loc := #caller_location,
) -> bool {
	err := mln_engine.map_add_style_layer_json(&self.map_, json_, nil)
	return expect_ok(t, err, mln_style.error_format, "map_add_style_layer_json", loc)
}

// Whether it succeeded.
offscreen_harness_remove_layer :: proc(
	t: ^testing.T,
	self: ^Offscreen_Harness,
	layer_id: string,
	loc := #caller_location,
) -> bool {
	err := mln_engine.map_remove_style_layer(&self.map_, layer_id)
	return expect_ok(t, err, mln_style.error_format, "map_remove_style_layer", loc)
}

// Whether it succeeded.
offscreen_harness_set_layer_property :: proc(
	t: ^testing.T,
	self: ^Offscreen_Harness,
	layer_id, name, json_: string,
	loc := #caller_location,
) -> bool {
	err := mln_engine.map_set_style_layer_property(&self.map_, layer_id, name, json_)
	return expect_ok(t, err, mln_style.error_format, "map_set_style_layer_property", loc)
}

// `ok` is false once a step failed, which fails the test. Free the image with
// `mln_style.bitmap_image_destroy`.
offscreen_harness_render_at :: proc(
	t: ^testing.T,
	self: ^Offscreen_Harness,
	offset: time.Duration,
	loc := #caller_location,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	mln_engine.map_hold_frame_clock(&self.map_, time.tick_add(self.start, offset))
	repaint_err := mln_engine.map_request_repaint(&self.map_)
	expect_ok(t, repaint_err, mln_style.error_format, "map_request_repaint", loc) or_return
	frame, frame_err := mln_engine.map_render(&self.map_, .Force)
	defer mln_engine.frame_result_destroy(&frame)
	expect_ok(t, frame_err, mln_style.error_format, "map_render", loc) or_return
	testing.expect_value(t, frame.disposition, mln_engine.Frame_Disposition.Rendered, loc) or_return
	pixels, pixels_err := mln_engine.map_read_pixels(&self.map_)
	expect_ok(t, pixels_err, mln_style.error_format, "map_read_pixels", loc) or_return
	return pixels, true
}

// `offscreen_harness_render_at` without its image: whether it succeeded.
render_at_and_drop :: proc(
	t: ^testing.T,
	self: ^Offscreen_Harness,
	offset: time.Duration,
	loc := #caller_location,
) -> bool {
	image := offscreen_harness_render_at(t, self, offset, loc) or_return
	mln_style.bitmap_image_destroy(&image)
	return true
}

// Borrowed from `img`.
pixels_of :: proc(img: ^mln_style.Premultiplied_Image) -> [][4]u8 {
	return slice.reinterpret([][4]u8, img.data[:])
}

// An image with the pixel ratio 1 and no stretches, content or text fit; `ok`
// is false when it can't be made, which fails the test. Takes ownership of
// `bitmap`; the caller owns the image.
style_image :: proc(
	t: ^testing.T,
	id: string,
	bitmap: mln_style.Premultiplied_Image,
	sdf: bool,
	loc := #caller_location,
) -> (
	image: mln_style.Style_Image,
	ok: bool,
) {
	made, err := mln_style.style_image_make(
		strings.clone(id),
		bitmap,
		1.0,
		sdf,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	expect_ok(t, err, mln_style.error_format, "style_image_make", loc) or_return
	return made, true
}

// The caller owns the image; `ok` as `style_image`'s.
solid_rgba_image :: proc(
	t: ^testing.T,
	id: string,
	rgba: [4]u8,
	loc := #caller_location,
) -> (
	image: mln_style.Style_Image,
	ok: bool,
) {
	rgba := rgba
	size := mln_style.Size{16, 16}
	data := make([dynamic]u8, 0, int(size.width * size.height * 4))
	for _ in 0 ..< size.width * size.height {
		append(&data, ..rgba[:])
	}
	bitmap := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = size,
		data = data,
	}
	return style_image(t, id, bitmap, false, loc)
}

// The caller owns the image; `ok` as `style_image`'s.
sdf_disc_image :: proc(
	t: ^testing.T,
	id: string,
	loc := #caller_location,
) -> (
	image: mln_style.Style_Image,
	ok: bool,
) {
	size := mln_style.Size{16, 16}
	data := make([dynamic]u8, 0, int(size.width * size.height * 4))
	for y in 0 ..< size.height {
		for x in 0 ..< size.width {
			dx := f32(x) + 0.5 - 8.0
			dy := f32(y) + 0.5 - 8.0
			dist := libc.hypotf(dx, dy) - 5.0
			alpha := support.clamp_nan(0.75 - dist / 4.0, 0.0, 1.0)
			a := support.saturating_cast(u8, math.round(alpha * 255.0))
			append(&data, a, a, a, a)
		}
	}
	bitmap := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = size,
		data = data,
	}
	return style_image(t, id, bitmap, true, loc)
}

// The text is in temp memory.
sprite_style :: proc(image_name, color: string) -> string {
	return fmt.tprintf(
		`{{
  "version": 8,
  "center": [0, 0],
  "zoom": 12,
  "pitch": 45,
  "sources": {{}},
  "layers": [
    {{"id": "bg", "type": "background", "paint": {{"background-color": "#000000"}}}},
    {{
      "id": "particles",
      "type": "org.maplibre.mlnrs.plugin.particle-overlay",
      "paint": {{
        "particle-density": 20,
        "particle-color": "%s",
        "particle-size": 16,
        "particle-image": "%s",
        "particle-time": 1.0
      }}
    }}
  ]
}}`,
		color,
		image_name,
	)
}

@(test)
custom_rgba_and_sdf_style_images_render_and_missing_image_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)

	// 1. Custom RGBA style image renders red pixels.
	rgba_harness, rgba_made := offscreen_harness_make(t, size, sprite_style("red-square", "#ffffff"), t0)
	defer offscreen_harness_destroy(&rgba_harness)
	if !rgba_made do return
	red_square, red_square_ok := solid_rgba_image(t, "red-square", {255, 0, 0, 255})
	if !red_square_ok do return
	if !offscreen_harness_add_image(t, &rgba_harness, red_square) do return
	rgba_img, rgba_ok := offscreen_harness_render_at(t, &rgba_harness, 0)
	defer mln_style.bitmap_image_destroy(&rgba_img)
	if !rgba_ok do return
	red_pixels := 0
	for px in pixels_of(&rgba_img) {
		if px[0] > 150 &&
		   px[0] > intrinsics.saturating_add(px[1], 100) &&
		   px[0] > intrinsics.saturating_add(px[2], 100) {
			red_pixels += 1
		}
	}
	if !testing.expect(t, red_pixels > 0, "expected RGBA style image to render red pixels") do return

	// 2. Custom SDF style image tinted blue renders blue pixels.
	sdf_harness, sdf_made := offscreen_harness_make(t, size, sprite_style("blue-sdf", "#0000ff"), t0)
	defer offscreen_harness_destroy(&sdf_harness)
	if !sdf_made do return
	blue_sdf, blue_sdf_ok := sdf_disc_image(t, "blue-sdf")
	if !blue_sdf_ok do return
	if !offscreen_harness_add_image(t, &sdf_harness, blue_sdf) do return
	sdf_img, sdf_ok := offscreen_harness_render_at(t, &sdf_harness, 0)
	defer mln_style.bitmap_image_destroy(&sdf_img)
	if !sdf_ok do return
	blue_pixels := 0
	for px in pixels_of(&sdf_img) {
		if px[2] > 150 &&
		   px[2] > intrinsics.saturating_add(px[0], 100) &&
		   px[2] > intrinsics.saturating_add(px[1], 100) {
			blue_pixels += 1
		}
	}
	if !testing.expect(t, blue_pixels > 0, "expected SDF style image to render blue pixels") do return

	// 3. Missing style image draws zero non-background pixels (no fallback to circles).
	missing_harness, missing_made := offscreen_harness_make(t, size, sprite_style("nonexistent", "#ffffff"), t0)
	defer offscreen_harness_destroy(&missing_harness)
	if !missing_made do return
	missing_img, missing_ok := offscreen_harness_render_at(t, &missing_harness, 0)
	defer mln_style.bitmap_image_destroy(&missing_img)
	if !missing_ok do return
	non_bg_pixels := 0
	for px in pixels_of(&missing_img) {
		if px[0] != 0 || px[1] != 0 || px[2] != 0 {
			non_bg_pixels += 1
		}
	}
	testing.expectf(
		t,
		non_bg_pixels == 0,
		"missing particle-image must draw nothing instead of falling back to circles (non_bg_pixels=%d)",
		non_bg_pixels,
	)
}

// The text is in temp memory.
animation_style :: proc(particle_time: Maybe(f32)) -> string {
	time_line := strings.builder_make(context.temp_allocator)
	if seconds, ok := particle_time.?; ok {
		strings.write_string(&time_line, `, "particle-time": `)
		support.write_rust_display_f32(&time_line, seconds)
	}
	return fmt.tprintf(
		`{{
  "version": 8,
  "center": [0, 0],
  "zoom": 12,
  "pitch": 50,
  "sources": {{}},
  "layers": [
    {{"id": "bg", "type": "background", "paint": {{"background-color": "#000000"}}}},
    {{
      "id": "particles",
      "type": "org.maplibre.mlnrs.plugin.particle-overlay",
      "paint": {{
        "particle-density": 14,
        "particle-color": "#ffffff",
        "particle-size": 10,
        "particle-speed": 150%s
      }}
    }}
  ]
}}`,
		strings.to_string(time_line),
	)
}

any_lit :: proc(img: ^mln_style.Premultiplied_Image) -> bool {
	for px in pixels_of(img) {
		if px[0] > 0 || px[1] > 0 || px[2] > 0 {
			return true
		}
	}
	return false
}

@(test)
host_frame_clock_drives_animation_and_particle_time_freezes_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)

	// Live overlay (particle-time omitted / < 0) animates when the held clock advances.
	live, live_made := offscreen_harness_make(t, size, animation_style(nil), t0)
	defer offscreen_harness_destroy(&live)
	if !live_made do return
	live_t0, live_t0_ok := offscreen_harness_render_at(t, &live, 0)
	defer mln_style.bitmap_image_destroy(&live_t0)
	if !live_t0_ok do return
	live_t1, live_t1_ok := offscreen_harness_render_at(t, &live, 500 * time.Millisecond)
	defer mln_style.bitmap_image_destroy(&live_t1)
	if !live_t1_ok do return
	if !testing.expect(t, any_lit(&live_t0), "live particle overlay should render visible particles") do return
	if !testing.expect(
		t,
		!slice.equal(live_t0.data[:], live_t1.data[:]),
		"live particle overlay must advance with the host frame clock",
	) {
		return
	}

	// Frozen overlay (particle-time >= 0) stays identical across clock advances.
	frozen, frozen_made := offscreen_harness_make(t, size, animation_style(f32(2.5)), t0)
	defer offscreen_harness_destroy(&frozen)
	if !frozen_made do return
	frozen_t0, frozen_t0_ok := offscreen_harness_render_at(t, &frozen, 0)
	defer mln_style.bitmap_image_destroy(&frozen_t0)
	if !frozen_t0_ok do return
	frozen_t1, frozen_t1_ok := offscreen_harness_render_at(t, &frozen, 500 * time.Millisecond)
	defer mln_style.bitmap_image_destroy(&frozen_t1)
	if !frozen_t1_ok do return
	if !testing.expect(t, any_lit(&frozen_t0), "frozen particle overlay should render visible particles") do return
	testing.expect(
		t,
		slice.equal(frozen_t0.data[:], frozen_t1.data[:]),
		"explicit particle-time >= 0 must freeze animation",
	)
}

@(test)
a_layer_added_later_animates_on_the_clock_earlier_layers_started :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)
	// The text is in temp memory.
	layer :: proc(id: string) -> string {
		return fmt.tprintf(
			`{{"id": "%s", "type": "org.maplibre.mlnrs.plugin.particle-overlay", "paint": {{
              "particle-density": 14, "particle-color": "#ffffff", "particle-size": 10, "particle-speed": 150
            }}}}`,
			id,
		)
	}

	// The first live layer starts the clock at `t0`.
	harness, made := offscreen_harness_make(t, size, animation_style(nil), t0)
	defer offscreen_harness_destroy(&harness)
	if !made do return
	if !render_at_and_drop(t, &harness, 0) do return

	// A layer added two seconds later is two seconds into the same simulation,
	// not at its start.
	if !offscreen_harness_remove_layer(t, &harness, "particles") do return
	if !offscreen_harness_add_layer(t, &harness, layer("later")) do return
	live, live_ok := offscreen_harness_render_at(t, &harness, 2 * time.Second)
	defer mln_style.bitmap_image_destroy(&live)
	if !live_ok do return
	if !offscreen_harness_set_layer_property(t, &harness, "later", "particle-time", "2") do return
	frozen_at_two, two_ok := offscreen_harness_render_at(t, &harness, 2 * time.Second)
	defer mln_style.bitmap_image_destroy(&frozen_at_two)
	if !two_ok do return
	if !offscreen_harness_set_layer_property(t, &harness, "later", "particle-time", "0") do return
	frozen_at_zero, zero_ok := offscreen_harness_render_at(t, &harness, 2 * time.Second)
	defer mln_style.bitmap_image_destroy(&frozen_at_zero)
	if !zero_ok do return

	if !testing.expect(
		t,
		!slice.equal(frozen_at_two.data[:], frozen_at_zero.data[:]),
		"the overlay must move between 0 s and 2 s",
	) {
		return
	}
	testing.expect(
		t,
		slice.equal(live.data[:], frozen_at_two.data[:]),
		"a layer added at 2 s must draw as the simulation does at 2 s",
	)
}

// A change to the motion starts from where the particles are. Its transition
// starts at the old motion, so the next frame draws the particles one frame on
// at that motion, exactly as a layer that kept it does, rather than swept
// through all the time elapsed at a new one.
a_motion_transition_starts_from_where_particles_are :: proc(t: ^testing.T, property, value: string) {
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)
	frame := 16 * time.Millisecond
	// `change` is a property and its value. `ok` is false once a step failed;
	// the caller frees the image.
	render :: proc(
		t: ^testing.T,
		size: mln_style.Size,
		t0: time.Tick,
		frame: time.Duration,
		change: Maybe([2]string),
	) -> (
		image: mln_style.Premultiplied_Image,
		ok: bool,
	) {
		harness, made := offscreen_harness_make(t, size, animation_style(nil), t0)
		defer offscreen_harness_destroy(&harness)
		if !made do return
		// Tilted, so that the direction changes the motion.
		offscreen_harness_set_layer_property(t, &harness, "particles", "particle-elevation", "-45") or_return
		render_at_and_drop(t, &harness, 0) or_return
		render_at_and_drop(t, &harness, 600 * time.Second) or_return
		if changed, has_change := change.?; has_change {
			offscreen_harness_set_layer_property(t, &harness, "particles", changed[0], changed[1]) or_return
		}
		render_at_and_drop(t, &harness, 600 * time.Second + frame) or_return
		return offscreen_harness_render_at(t, &harness, 600 * time.Second + 2 * frame)
	}

	kept, kept_ok := render(t, size, t0, frame, nil)
	defer mln_style.bitmap_image_destroy(&kept)
	if !kept_ok do return
	changed, changed_ok := render(t, size, t0, frame, [2]string{property, value})
	defer mln_style.bitmap_image_destroy(&changed)
	if !changed_ok do return
	testing.expectf(
		t,
		slice.equal(changed.data[:], kept.data[:]),
		"the first frame of a %s transition must not sweep the particles",
		property,
	)
}

@(test)
a_motion_transition_starts_from_where_particles_are__case_1_speed :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	a_motion_transition_starts_from_where_particles_are(t, "particle-speed", "15")
}

@(test)
a_motion_transition_starts_from_where_particles_are__case_2_direction :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	a_motion_transition_starts_from_where_particles_are(t, "particle-direction", "180")
}

@(test)
a_motion_transition_starts_from_where_particles_are__case_3_elevation :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	a_motion_transition_starts_from_where_particles_are(t, "particle-elevation", "60")
}

@(test)
a_motion_transition_starts_from_where_particles_are__case_4_spread :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	a_motion_transition_starts_from_where_particles_are(t, "particle-spread", "120")
}

// The text is in temp memory.
blend_style :: proc(blend_mode: string) -> string {
	return fmt.tprintf(
		`{{
  "version": 8,
  "center": [0, 0],
  "zoom": 12,
  "pitch": 45,
  "sources": {{}},
  "layers": [
    {{"id": "bg", "type": "background", "paint": {{"background-color": "#404040"}}}},
    {{
      "id": "particles",
      "type": "org.maplibre.mlnrs.plugin.particle-overlay",
      "paint": {{
        "particle-layer-blend": "%s",
        "particle-density": 24,
        "particle-color": "#808080",
        "particle-opacity": 0.8,
        "particle-size": 24,
        "particle-blur": 0.4,
        "particle-time": 1.5
      }}
    }}
  ]
}}`,
		blend_mode,
	)
}

rgb_sum :: proc(img: ^mln_style.Premultiplied_Image) -> u64 {
	sum: u64
	for px in pixels_of(img) {
		sum += u64(px[0]) + u64(px[1]) + u64(px[2])
	}
	return sum
}

max_rgb_channel :: proc(img: ^mln_style.Premultiplied_Image) -> u8 {
	greatest: u8
	for px in pixels_of(img) {
		greatest = max(greatest, px[0], px[1], px[2])
	}
	return greatest
}

@(test)
layer_blend_plus_lighter_brightens_over_background :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)
	bg_sum := u64(size.width) * u64(size.height) * 3 * 0x40

	plus_lighter_harness, plus_lighter_made := offscreen_harness_make(t, size, blend_style("plus-lighter"), t0)
	defer offscreen_harness_destroy(&plus_lighter_harness)
	if !plus_lighter_made do return
	plus_lighter, plus_lighter_ok := offscreen_harness_render_at(t, &plus_lighter_harness, 0)
	defer mln_style.bitmap_image_destroy(&plus_lighter)
	if !plus_lighter_ok do return

	normal_harness, normal_made := offscreen_harness_make(t, size, blend_style("normal"), t0)
	defer offscreen_harness_destroy(&normal_harness)
	if !normal_made do return
	normal, normal_ok := offscreen_harness_render_at(t, &normal_harness, 0)
	defer mln_style.bitmap_image_destroy(&normal)
	if !normal_ok do return

	multiply_harness, multiply_made := offscreen_harness_make(t, size, blend_style("multiply"), t0)
	defer offscreen_harness_destroy(&multiply_harness)
	if !multiply_made do return
	multiply, multiply_ok := offscreen_harness_render_at(t, &multiply_harness, 0)
	defer mln_style.bitmap_image_destroy(&multiply)
	if !multiply_ok do return

	plus_sum := rgb_sum(&plus_lighter)
	normal_sum := rgb_sum(&normal)
	multiply_sum := rgb_sum(&multiply)

	if !testing.expect(t, !slice.equal(plus_lighter.data[:], normal.data[:]), "plus-lighter must differ from normal") {
		return
	}
	if !testing.expect(
		t,
		!slice.equal(plus_lighter.data[:], multiply.data[:]),
		"plus-lighter must differ from multiply",
	) {
		return
	}
	if !testing.expectf(
		t,
		plus_sum > normal_sum && normal_sum > bg_sum && bg_sum > multiply_sum,
		"expected plus-lighter (%d) > normal (%d) > background (%d) > multiply (%d)",
		plus_sum,
		normal_sum,
		bg_sum,
		multiply_sum,
	) {
		return
	}
	testing.expectf(
		t,
		max_rgb_channel(&plus_lighter) > 140,
		"plus-lighter over #404040 with #808080 particles must brighten past normal's #80 ceiling (got %d)",
		max_rgb_channel(&plus_lighter),
	)
}

@(test)
layer_blend_set_back_to_normal_draws_like_a_normal_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)

	normal_harness, normal_made := offscreen_harness_make(t, size, blend_style("normal"), t0)
	defer offscreen_harness_destroy(&normal_harness)
	if !normal_made do return
	normal, normal_ok := offscreen_harness_render_at(t, &normal_harness, 0)
	defer mln_style.bitmap_image_destroy(&normal)
	if !normal_ok do return

	switched_harness, switched_made := offscreen_harness_make(t, size, blend_style("plus-lighter"), t0)
	defer offscreen_harness_destroy(&switched_harness)
	if !switched_made do return
	plus_lighter, plus_lighter_ok := offscreen_harness_render_at(t, &switched_harness, 0)
	defer mln_style.bitmap_image_destroy(&plus_lighter)
	if !plus_lighter_ok do return
	if !offscreen_harness_set_layer_property(t, &switched_harness, "particles", "particle-layer-blend", `"normal"`) {
		return
	}
	switched, switched_ok := offscreen_harness_render_at(t, &switched_harness, 0)
	defer mln_style.bitmap_image_destroy(&switched)
	if !switched_ok do return

	if !testing.expect(t, !slice.equal(plus_lighter.data[:], normal.data[:]), "plus-lighter must differ from normal") {
		return
	}
	testing.expect(
		t,
		slice.equal(switched.data[:], normal.data[:]),
		"a layer set back to normal must stop compositing with plus-lighter",
	)
}

@(test)
rectangular_sprite_preserves_aspect_ratio :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)
	style := `{
  "version": 8,
  "center": [0, 0],
  "zoom": 12,
  "pitch": 0,
  "sources": {},
  "layers": [
    {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
    {
      "id": "bars",
      "type": "org.maplibre.mlnrs.plugin.particle-overlay",
      "paint": {
        "particle-image": "bar",
        "particle-density": 1.5,
        "particle-color": "#ffffff",
        "particle-size": 32,
        "particle-spin": 0,
        "particle-stretch": 0,
        "particle-speed": 0,
        "particle-time": 0
      }
    }
  ]
}`

	// 32x8 (4:1 wide) solid white premultiplied RGBA sprite.
	img_size := mln_style.Size{32, 8}
	data := make([dynamic]u8, int(img_size.width * img_size.height * 4))
	slice.fill(data[:], 255)
	bar, bar_ok := style_image(
		t,
		"bar",
		mln_style.Bitmap_Image(mln_style.Premultiplied){size = img_size, data = data},
		false,
	)
	// Zeroed once the harness has the image.
	defer mln_style.style_image_destroy(&bar)
	if !bar_ok do return

	harness, made := offscreen_harness_make(t, size, style, t0)
	defer offscreen_harness_destroy(&harness)
	if !made do return
	added := offscreen_harness_add_image(t, &harness, bar)
	bar = {}
	if !added do return
	frame, frame_ok := offscreen_harness_render_at(t, &harness, 0)
	defer mln_style.bitmap_image_destroy(&frame)
	if !frame_ok do return
	w, h := int(size.width), int(size.height)
	lit :: proc(frame: ^mln_style.Premultiplied_Image, w, x, y: int) -> bool {
		return frame.data[(y * w + x) * 4] > 128
	}

	max_horiz_run := 0
	for y in 0 ..< h {
		run := 0
		for x in 0 ..< w {
			if lit(&frame, w, x, y) {
				run += 1
				max_horiz_run = max(max_horiz_run, run)
			} else {
				run = 0
			}
		}
	}
	max_vert_run := 0
	for x in 0 ..< w {
		run := 0
		for y in 0 ..< h {
			if lit(&frame, w, x, y) {
				run += 1
				max_vert_run = max(max_vert_run, run)
			} else {
				run = 0
			}
		}
	}
	if !testing.expectf(
		t,
		max_horiz_run >= 12,
		"expected visible horizontal bar sprite (max_horiz_run=%d)",
		max_horiz_run,
	) {
		return
	}
	testing.expectf(
		t,
		max_horiz_run >= max_vert_run * 2,
		"4:1 rectangular sprite should stay wider than tall (max_horiz_run=%d, max_vert_run=%d)",
		max_horiz_run,
		max_vert_run,
	)
}

@(test)
frozen_moving_particles_stay_world_locked_across_fractional_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{128, 128}
	t0 := mln_style.clock_now(nil)
	// The text is in temp memory.
	style_at :: proc(zoom: f64) -> string {
		zoom_text := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&zoom_text, zoom)
		return fmt.tprintf(
			`{{
  "version": 8,
  "center": [0, 0],
  "zoom": %s,
  "pitch": 0,
  "sources": {{}},
  "layers": [
    {{"id": "bg", "type": "background", "paint": {{"background-color": "#000000"}}}},
    {{
      "id": "moving",
      "type": "org.maplibre.mlnrs.plugin.particle-overlay",
      "paint": {{
        "particle-density": 4,
        "particle-color": "#ffffff",
        "particle-size": 10,
        "particle-blur": 0,
        "particle-direction": 90,
        "particle-elevation": 0,
        "particle-spread": 0,
        "particle-speed": 600,
        "particle-turbulence": 20,
        "particle-time": 4.0
      }}
    }}
  ]
}}`,
			strings.to_string(zoom_text),
		)
	}

	a_harness, a_made := offscreen_harness_make(t, size, style_at(12.05), t0)
	defer offscreen_harness_destroy(&a_harness)
	if !a_made do return
	frame_a, frame_a_ok := offscreen_harness_render_at(t, &a_harness, 0)
	defer mln_style.bitmap_image_destroy(&frame_a)
	if !frame_a_ok do return
	b_harness, b_made := offscreen_harness_make(t, size, style_at(12.10), t0)
	defer offscreen_harness_destroy(&b_harness)
	if !b_made do return
	frame_b, frame_b_ok := offscreen_harness_render_at(t, &b_harness, 0)
	defer mln_style.bitmap_image_destroy(&frame_b)
	if !frame_b_ok do return

	lit_a := 0
	overlap := 0
	pixels_a, pixels_b := pixels_of(&frame_a), pixels_of(&frame_b)
	for i in 0 ..< min(len(pixels_a), len(pixels_b)) {
		if pixels_a[i][0] > 100 {
			lit_a += 1
			if pixels_b[i][0] > 100 {
				overlap += 1
			}
		}
	}
	if !testing.expectf(t, lit_a > 40, "expected moving frozen particles to draw pixels (lit_a=%d)", lit_a) {
		return
	}
	// A 0.05 zoom step scales world positions by only ~3.5%, so particles
	// anchored in their octave stay largely overlapping instead of drifting
	// ~80 px across the screen when motion is unscaled.
	testing.expectf(
		t,
		overlap * 3 >= lit_a,
		"frozen moving particles drifted across fractional zoom (overlap=%d / lit_a=%d)",
		overlap,
		lit_a,
	)
}

@(test)
near_plane_clips_tail_behind_eye_without_culling_visible_head :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	defer support.run_thread_destructors()
	size := mln_style.Size{256, 256}
	t0 := mln_style.clock_now(nil)
	style := `{
  "version": 8,
  "center": [0, 0],
  "zoom": 12,
  "pitch": 0,
  "sources": {},
  "layers": [
    {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
    {
      "id": "streaks",
      "type": "org.maplibre.mlnrs.plugin.particle-overlay",
      "paint": {
        "particle-density": 6,
        "particle-color": "#ffffff",
        "particle-size": 5,
        "particle-elevation": -90,
        "particle-spread": 0,
        "particle-speed": 520,
        "particle-stretch": 1.0,
        "particle-time": 1.0
      }
    }
  ]
}`

	harness, made := offscreen_harness_make(t, size, style, t0)
	defer offscreen_harness_destroy(&harness)
	if !made do return
	frame, frame_ok := offscreen_harness_render_at(t, &harness, 0)
	defer mln_style.bitmap_image_destroy(&frame)
	if !frame_ok do return
	lit := 0
	for px in pixels_of(&frame) {
		if px[0] > 64 {
			lit += 1
		}
	}
	testing.expectf(
		t,
		lit > 100,
		"streaks with tails behind the eye must clip to near plane instead of vanishing (lit=%d)",
		lit,
	)
}
