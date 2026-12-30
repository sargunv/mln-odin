#+test
#+private file
// Verifies per-target `max-scale` invariants:
// - At `pixel_ratio = 2.0`, `max-scale: 0.5`, `max-scale: 1`, and omitted
//   `max-scale` (native device resolution) render the same physical feature and
//   blur size in logical pixels (`blur.size = 10` looks 10 logical px wide
//   regardless of target scale).
// - Chaining an `image-process` layer into a capped destination target
//   (`max-scale: 0.5` / `max-scale: 1`) uses the destination target's pixel
//   size so the image covers the full viewport without cropping or offset
//   drift.
// - At `pixel_ratio = 1.0`, `max-scale: 2` stays at `1.0` without supersampling
//   (matching omitted `max-scale`).
package mln_plugins_image_process_tests_target_scale

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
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
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) -> bool {
	if err == nil {
		return true
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// The still image of `style`; `ok` is false once a step failed, which fails the
// test, or without a GPU, which skips it (`testkit.require_device`). Free it
// with `mln_style.bitmap_image_destroy`.
render_still :: proc(
	t: ^testing.T,
	style: string,
	logical: mln_style.Size,
	pixel_ratio: f32,
	loc := #caller_location,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	mln_engine.registry_builder_enable_experimental_style(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&b, err)
		testing.expectf(t, false, "register_builtins: %s", strings.to_string(b), loc = loc)
		return
	}
	if err := mln_image_process.register(&builder.plugin_registrar); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, err)
		testing.expectf(t, false, "image_process: %s", strings.to_string(b), loc = loc)
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}

	context_options: mln_engine.Context_Options
	ctx, ctx_err := mln_engine.context_with_registry(&context_options, registry)
	expect_ok(t, ctx_err, "context", loc) or_return
	defer mln_engine.context_destroy(&ctx)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = logical
	options.scale_factor = f64(pixel_ratio)
	map_, map_err := mln_engine.context_create_map(&ctx, options)
	expect_ok(t, map_err, "map", loc) or_return
	defer mln_engine.map_destroy(&map_)
	device, device_err := render_test.harness_device()
	// Only a machine without a GPU skips the test: a backend that this build
	// lacks, or that `MLN_RENDER_BACKEND` misnames, fails it.
	has_device := device_err == nil || !testkit.device_missing(device_err.message)
	testkit.require_device(t, has_device, loc) or_return
	expect_ok(t, device_err, "harness_device", loc) or_return
	target_err := mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = logical, device = device})
	expect_ok(t, target_err, "set_target", loc) or_return
	if err := mln_engine.map_set_style_json(&map_, style); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&b, err)
		testing.expectf(t, false, "set_style_json: %s", strings.to_string(b), loc = loc)
		return
	}
	still, still_err := mln_engine.map_render_still(&map_)
	expect_ok(t, still_err, "render_still", loc) or_return
	return still, true
}

// The text is in temp memory.
target_entry :: proc(id: string, max_scale: Maybe(string)) -> string {
	if cap_, ok := max_scale.?; ok {
		return fmt.tprintf(`{{ "id": "%s", "max-scale": %s }}`, id, cap_)
	}
	return fmt.tprintf(`{{ "id": "%s" }}`, id)
}

// Returns memory from `allocator`, never temp memory, which the map frees while
// it renders; free it with `delete`.
blur_style :: proc(max_scale: Maybe(string), allocator := context.allocator) -> string {
	target := target_entry("shapes", max_scale)
	return fmt.aprintf(
		`{{
  "version": 8,
  "center": [20.0, 20.0],
  "zoom": 3,
  "org.maplibre.mlnrs:targets": [
    %s
  ],
  "sources": {{
    "disc": {{
      "type": "geojson",
      "data": {{
        "type": "Feature",
        "properties": {{}},
        "geometry": {{ "type": "Point", "coordinates": [20.0, 20.0] }}
      }}
    }}
  }},
  "layers": [
    {{ "id": "bg", "type": "background", "paint": {{ "background-color": "#000000" }} }},
    {{
      "id": "disc",
      "type": "circle",
      "source": "disc",
      "org.maplibre.mlnrs:destination-target": "shapes",
      "paint": {{ "circle-color": "#ffffff", "circle-radius": 14 }}
    }},
    {{
      "id": "glow",
      "type": "org.maplibre.mlnrs.plugin.image-process",
      "org.maplibre.mlnrs.plugin:source-target": "shapes",
      "org.maplibre.mlnrs.plugin:operations": [
        {{ "type": "blur", "size": 10 }},
        {{ "type": "color", "color": "#20d0ff" }}
      ]
    }}
  ]
}}`,
		target,
		allocator = allocator,
	)
}

// Returns memory from `allocator`, as `blur_style` does.
chained_style :: proc(max_scale: Maybe(string), allocator := context.allocator) -> string {
	src := target_entry("src", max_scale)
	mid := target_entry("mid", max_scale)
	return fmt.aprintf(
		`{{
  "version": 8,
  "center": [20.0, 20.0],
  "zoom": 3,
  "org.maplibre.mlnrs:targets": [
    %s,
    %s
  ],
  "sources": {{
    "disc": {{
      "type": "geojson",
      "data": {{
        "type": "Feature",
        "properties": {{}},
        "geometry": {{ "type": "Point", "coordinates": [20.0, 20.0] }}
      }}
    }}
  }},
  "layers": [
    {{ "id": "bg", "type": "background", "paint": {{ "background-color": "#000000" }} }},
    {{
      "id": "disc",
      "type": "circle",
      "source": "disc",
      "org.maplibre.mlnrs:destination-target": "src",
      "paint": {{ "circle-color": "#ffffff", "circle-radius": 14 }}
    }},
    {{
      "id": "step1",
      "type": "org.maplibre.mlnrs.plugin.image-process",
      "org.maplibre.mlnrs.plugin:source-target": "src",
      "org.maplibre.mlnrs:destination-target": "mid",
      "org.maplibre.mlnrs.plugin:operations": [
        {{ "type": "blur", "size": 10 }}
      ]
    }},
    {{
      "id": "step2",
      "type": "org.maplibre.mlnrs.plugin.image-process",
      "org.maplibre.mlnrs.plugin:source-target": "mid",
      "org.maplibre.mlnrs.plugin:operations": [
        {{ "type": "color", "color": "#20d0ff" }}
      ]
    }}
  ]
}}`,
		src,
		mid,
		allocator = allocator,
	)
}

// `ok` is false for images of two sizes, which fails the test.
mean_abs_diff :: proc(
	t: ^testing.T,
	a, b: ^mln_style.Premultiplied_Image,
	loc := #caller_location,
) -> (
	diff: f64,
	ok: bool,
) {
	testing.expect_value(t, a.size, b.size, loc) or_return
	total: u64
	for i in 0 ..< min(len(a.data), len(b.data)) {
		x, y := a.data[i], b.data[i]
		total += u64(max(x, y) - min(x, y))
	}
	return f64(total) / f64(len(a.data)), true
}

non_black_pixels :: proc(img: ^mln_style.Premultiplied_Image) -> int {
	count := 0
	for i := 0; i + 4 <= len(img.data); i += 4 {
		px := img.data[i:i + 4]
		if px[0] > 8 || px[1] > 8 || px[2] > 8 {
			count += 1
		}
	}
	return count
}

@(test)
target_max_scales_preserve_physical_blur_size_and_chained_destination_coverage_at_2x :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	logical := mln_style.Size{160, 96}
	device_style := blur_style(nil)
	defer delete(device_style)
	device, device_ok := render_still(t, device_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&device)
	if !device_ok do return
	one_style := blur_style("1")
	defer delete(one_style)
	one, one_ok := render_still(t, one_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&one)
	if !one_ok do return
	half_style := blur_style("0.5")
	defer delete(half_style)
	half, half_ok := render_still(t, half_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&half)
	if !half_ok do return

	lit := non_black_pixels(&device)
	testing.expectf(t, lit > 4000, "expected a visible blurred disc, got only %d lit pixels", lit)

	diff_one, diff_one_ok := mean_abs_diff(t, &device, &one)
	if !diff_one_ok do return
	diff_half, diff_half_ok := mean_abs_diff(t, &device, &half)
	if !diff_half_ok do return
	testing.expectf(
		t,
		diff_one < 1.5,
		"max-scale=1 drifted too far from uncapped device (mean abs diff %.3f)",
		diff_one,
	)
	testing.expectf(
		t,
		diff_half < 2.5,
		"max-scale=0.5 drifted too far from uncapped device (mean abs diff %.3f)",
		diff_half,
	)

	// Chained into a capped intermediate target (`src -> mid -> map`) must match
	// direct rendering (verifying `destination_size` covers the whole target).
	chained_one_style := chained_style("1")
	defer delete(chained_one_style)
	chained_one, chained_one_ok := render_still(t, chained_one_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&chained_one)
	if !chained_one_ok do return
	chained_half_style := chained_style("0.5")
	defer delete(chained_half_style)
	chained_half, chained_half_ok := render_still(t, chained_half_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&chained_half)
	if !chained_half_ok do return
	diff_chained_one, diff_chained_one_ok := mean_abs_diff(t, &one, &chained_one)
	if !diff_chained_one_ok do return
	diff_chained_half, diff_chained_half_ok := mean_abs_diff(t, &half, &chained_half)
	if !diff_chained_half_ok do return
	testing.expectf(
		t,
		diff_chained_one < 1.0,
		"chained max-scale=1 destination drifted from direct render (mean abs diff %.3f)",
		diff_chained_one,
	)
	testing.expectf(
		t,
		diff_chained_half < 1.5,
		"chained max-scale=0.5 destination drifted from direct render (mean abs diff %.3f)",
		diff_chained_half,
	)
}

@(test)
target_max_scale_above_pixel_ratio_does_not_supersample_at_1x :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	logical := mln_style.Size{160, 96}
	uncapped_style := blur_style(nil)
	defer delete(uncapped_style)
	uncapped, uncapped_ok := render_still(t, uncapped_style, logical, 1.0)
	defer mln_style.bitmap_image_destroy(&uncapped)
	if !uncapped_ok do return
	capped_2x_style := blur_style("2")
	defer delete(capped_2x_style)
	capped_2x, capped_2x_ok := render_still(t, capped_2x_style, logical, 1.0)
	defer mln_style.bitmap_image_destroy(&capped_2x)
	if !capped_2x_ok do return
	testing.expect_value(t, uncapped.size, {160, 96})
	testing.expect_value(t, capped_2x.size, uncapped.size)
	diff, diff_ok := mean_abs_diff(t, &uncapped, &capped_2x)
	if !diff_ok do return
	testing.expectf(
		t,
		diff < 1e-6,
		"max-scale=2 at pixel_ratio=1.0 should clamp to 1.0 and match uncapped (mean abs diff %.6f)",
		diff,
	)
}

// The styles have the oracle's text (testdata/README.md): the tests above
// compare renders with each other, so they would not see a cap or a layer that
// both styles of a comparison lack.
@(test)
port__target_scale__styles_have_rusts_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_text :: proc(t: ^testing.T, style, path: string, loc := #caller_location) {
		defer delete(style)
		expected, err := os.read_entire_file(testkit.package_file(path), context.allocator)
		defer delete(expected)
		testing.expectf(t, err == nil, "%s: %v", path, err, loc = loc)
		testing.expect_value(t, style, string(expected), loc)
	}
	expect_text(t, blur_style(nil), "testdata/blur.json")
	expect_text(t, blur_style("0.5"), "testdata/blur_half.json")
	expect_text(t, chained_style(nil), "testdata/chained.json")
	expect_text(t, chained_style("0.5"), "testdata/chained_half.json")
}

// At 2x the map renders at the device's resolution, and a cap changes the blur:
// were it ignored, the tests above would compare equal images.
@(test)
port__target_scale__a_cap_below_the_pixel_ratio_changes_the_render :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	logical := mln_style.Size{160, 96}
	device_style := blur_style(nil)
	defer delete(device_style)
	device, device_ok := render_still(t, device_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&device)
	if !device_ok do return
	half_style := blur_style("0.5")
	defer delete(half_style)
	half, half_ok := render_still(t, half_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&half)
	if !half_ok do return
	testing.expect_value(t, device.size, {320, 192})
	diff, diff_ok := mean_abs_diff(t, &device, &half)
	if !diff_ok do return
	testing.expect(t, diff > 0.0)
}

// Two targets whose fills draw at different opacities, each recolored onto the
// map. Returns memory from `allocator`, as `blur_style` does.
opacities_style :: proc(max_scale: Maybe(string), allocator := context.allocator) -> string {
	a := target_entry("a", max_scale)
	b := target_entry("b", max_scale)
	return fmt.aprintf(
		`{{
  "version": 8,
  "center": [0.0, 0.0],
  "zoom": 3,
  "org.maplibre.mlnrs:targets": [ %s, %s ],
  "sources": {{
    "left": {{
      "type": "geojson",
      "data": {{
        "type": "Feature",
        "properties": {{}},
        "geometry": {{ "type": "Polygon", "coordinates": [[[-18,-10],[-2,-10],[-2,10],[-18,10],[-18,-10]]] }}
      }}
    }},
    "right": {{
      "type": "geojson",
      "data": {{
        "type": "Feature",
        "properties": {{}},
        "geometry": {{ "type": "Polygon", "coordinates": [[[2,-10],[18,-10],[18,10],[2,10],[2,-10]]] }}
      }}
    }}
  }},
  "layers": [
    {{ "id": "bg", "type": "background", "paint": {{ "background-color": "#000000" }} }},
    {{
      "id": "left",
      "type": "fill",
      "source": "left",
      "org.maplibre.mlnrs:destination-target": "a",
      "paint": {{ "fill-color": "#ffffff", "fill-layer-opacity": 0.25 }}
    }},
    {{
      "id": "right",
      "type": "fill",
      "source": "right",
      "org.maplibre.mlnrs:destination-target": "b",
      "paint": {{ "fill-color": "#ffffff", "fill-layer-opacity": 0.75 }}
    }},
    {{
      "id": "show-a",
      "type": "org.maplibre.mlnrs.plugin.image-process",
      "org.maplibre.mlnrs.plugin:source-target": "a",
      "org.maplibre.mlnrs.plugin:operations": [{{ "type": "color", "color": "#ff8000" }}]
    }},
    {{
      "id": "show-b",
      "type": "org.maplibre.mlnrs.plugin.image-process",
      "org.maplibre.mlnrs.plugin:source-target": "b",
      "org.maplibre.mlnrs.plugin:operations": [{{ "type": "color", "color": "#ff8000" }}]
    }}
  ]
}}`,
		a,
		b,
		allocator = allocator,
	)
}

@(test)
scaled_shared_targets_preserve_distinct_layer_opacities_in_same_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	red_at :: proc(image: ^mln_style.Premultiplied_Image, x, y: u32) -> u8 {
		i := int(y * image.size.width + x) * 4
		return image.data[i] if i < len(image.data) else 0
	}
	logical := mln_style.Size{160, 96}
	uncapped_style := opacities_style(nil)
	defer delete(uncapped_style)
	uncapped, uncapped_ok := render_still(t, uncapped_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&uncapped)
	if !uncapped_ok do return
	half_style := opacities_style("0.5")
	defer delete(half_style)
	half, half_ok := render_still(t, half_style, logical, 2.0)
	defer mln_style.bitmap_image_destroy(&half)
	if !half_ok do return
	diff, diff_ok := mean_abs_diff(t, &uncapped, &half)
	if !diff_ok do return
	left_r, right_r := red_at(&half, 80, 96), red_at(&half, 240, 96)
	testing.expectf(
		t,
		diff < 2.0,
		"same-size scaled targets with distinct opacities drifted from uncapped (mean abs diff %.3f, left_r=%d, right_r=%d)",
		diff,
		left_r,
		right_r,
	)
	testing.expectf(
		t,
		int(right_r) > int(left_r) + 80,
		"expected target b (opacity 0.75) to stay brighter than target a (opacity 0.25), got left_r=%d, right_r=%d",
		left_r,
		right_r,
	)
}

// What the tests measure of the images they compare.
@(test)
port__target_scale__measures_the_difference_and_the_lit_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	image :: proc(size: mln_style.Size, bytes_: ..u8) -> mln_style.Premultiplied_Image {
		return mln_style.Bitmap_Image(mln_style.Premultiplied){size = size, data = slice.clone_to_dynamic(bytes_)}
	}
	// Either way around, over every byte; neither 8 nor the alpha is lit.
	a := image({2, 2}, 9, 0, 0, 0, 0, 9, 0, 0, 0, 0, 9, 0, 8, 8, 8, 255)
	defer mln_style.bitmap_image_destroy(&a)
	b := image({2, 2}, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 9, 255, 8, 8, 9, 254)
	defer mln_style.bitmap_image_destroy(&b)
	testing.expect_value(t, non_black_pixels(&a), 3)
	testing.expect_value(t, non_black_pixels(&b), 3)
	for pair in ([][2]^mln_style.Premultiplied_Image{{&a, &b}, {&b, &a}}) {
		diff, ok := mean_abs_diff(t, pair[0], pair[1])
		testing.expect(t, ok)
		testing.expect_value(t, diff, 266.0 / 16.0)
	}

	// Images of two sizes fail the test, here a stand-in for it.
	column := image({1, 4}, ..a.data[:])
	defer mln_style.bitmap_image_destroy(&column)
	failing: testing.T
	compared: bool
	{
		context.logger = {} // The runner counts what is logged as this test's failure.
		_, compared = mean_abs_diff(&failing, &a, &column)
	}
	testing.expect(t, !compared)
	testing.expect_value(t, failing.error_count, 1)
}
