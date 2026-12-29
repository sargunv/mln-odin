#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of `mln_clip` (`org.maplibre.mlnrs.plugin.clip`) over
// the C Plugin ABI (`mln_plugin_c`), verifying `Style_View` layer metadata,
// `Transform_Plan`, `Feature_Transform_Cx`, `Feature_Transform_Builder`, and
// `Layer_Input.Geometry_Data` across the memory-isolated RPC boundary.

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import maplibre_native_c "mln:ffi/c"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import mln_clip "mln:plugins/clip"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// Ends the test with `what` and `err`'s text unless `err` is nil.
expect_engine_ok :: proc(err: mln_style.Error, what: string, loc := #caller_location) {
	if err == nil {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	fmt.panicf("%s: %s", what, strings.to_string(b), loc = loc)
}

// The number of features of the `buildings-3d` layer drawn at (`x`, `y`).
count_hits :: proc(
	map_: ^mln_engine.Map,
	x, y: f64,
	options: ^mln_engine.Rendered_Query_Options,
	what: string,
) -> int {
	geometry := mln_engine.Rendered_Query_Geometry(mln_engine.Screen_Coordinate{x, y})
	hits, err := mln_engine.map_query_rendered_features(map_, &geometry, options)
	expect_engine_ok(err, what)
	count := len(hits)
	support.destroy_list(&hits, mln_engine.tile_feature_destroy)
	return count
}

abs_diff :: proc(a, b: u8) -> u8 {
	return max(a, b) - min(a, b)
}

STYLE :: `{
      "version": 8,
      "center": [0.0, 0.0],
      "zoom": 13,
      "sources": {
        "buildings": {
          "type": "geojson",
          "data": {
            "type": "Feature",
            "id": 7,
            "properties": { "height": 30 },
            "geometry": {
              "type": "MultiPolygon",
              "coordinates": [
                [[[-0.008, -0.004], [-0.002, -0.004], [-0.002, 0.004], [-0.008, 0.004], [-0.008, -0.004]]],
                [[[0.002, -0.004], [0.008, -0.004], [0.008, 0.004], [0.002, 0.004], [0.002, -0.004]]]
              ]
            }
          }
        },
        "clip": {
          "type": "geojson",
          "data": {
            "type": "Feature",
            "properties": {},
            "geometry": {
              "type": "Polygon",
              "coordinates": [[[-0.010, -0.006], [0.0, -0.006], [0.0, 0.006], [-0.010, 0.006], [-0.010, -0.006]]]
            }
          }
        }
      },
      "layers": [
        { "id": "bg", "type": "background", "paint": { "background-color": "#101820" } },
        {
          "id": "buildings-3d",
          "type": "fill-extrusion",
          "source": "buildings",
          "paint": { "fill-extrusion-color": "#e04030", "fill-extrusion-height": ["get", "height"] }
        },
        {
          "id": "clip-layer",
          "type": "org.maplibre.mlnrs.plugin.clip",
          "source": "clip",
          "org.maplibre.mlnrs.plugin:clip-layers": ["buildings-3d"],
          "org.maplibre.mlnrs.plugin:clip-mode": "exclude"
        }
      ]
    }`

@(test)
clip_plugin__clip_plugin_works_across_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The map renders on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	load_err := registry_builder_load_plugin(
		&builder,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error {
			return mln_clip.register(&registrar.plugin_registrar)
		},
	)
	expect_ok(load_err, "register clip plugin over C ABI")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "resolve registry handle")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)
	engine_registry := maplibre_native_c.extracted_registry_registry(&extracted)

	size := mln_style.Size{256, 256}
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, engine_registry)
	expect_engine_ok(context_err, "context")
	defer mln_engine.context_destroy(&context_)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = size
	options.scale_factor = 1.0
	map_, map_err := mln_engine.context_create_map(&context_, options)
	expect_engine_ok(map_err, "map")
	defer mln_engine.map_destroy(&map_)
	device, device_err := render_test.harness_device()
	expect_engine_ok(device_err, "device")
	target_err := mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size, device = device})
	expect_engine_ok(target_err, "target")

	if err := mln_engine.map_set_style_json(&map_, STYLE); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&b, err)
		fmt.panicf("set style: %s", strings.to_string(b))
	}
	img, img_err := mln_engine.map_render_still(&map_)
	expect_engine_ok(img_err, "render still")
	defer mln_style.bitmap_image_destroy(&img)

	px :: proc(img: ^mln_style.Premultiplied_Image, x, y: u32) -> [3]u8 {
		idx := int((y * img.size.width + x) * 4)
		return {img.data[idx], img.data[idx + 1], img.data[idx + 2]}
	}

	west := px(&img, 70, 128)
	testing.expectf(
		t,
		abs_diff(west[0], 16) <= 4 && abs_diff(west[1], 24) <= 4 && abs_diff(west[2], 32) <= 4,
		"west clipped: %v",
		west,
	)
	east := px(&img, 186, 128)
	testing.expectf(t, east[0] > 140 && east[1] < 100, "east building preserved: %v", east)

	layer_ids := make([dynamic]string)
	append(&layer_ids, strings.clone("buildings-3d"))
	opts := mln_engine.Rendered_Query_Options {
		layer_ids = layer_ids,
		filter    = nil,
		allocator = context.allocator,
	}
	defer mln_engine.rendered_query_options_destroy(&opts)
	west_hits := count_hits(&map_, 70.0, 128.0, &opts, "query west")
	testing.expect(t, west_hits == 0, "west building clipped over C ABI should not hit")
	east_hits := count_hits(&map_, 186.0, 128.0, &opts, "query east")
	testing.expectf(t, east_hits == 1, "east building preserved over C ABI should hit: %d hits, not 1", east_hits)
}
