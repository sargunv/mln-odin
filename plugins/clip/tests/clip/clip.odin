#+test
#+private file
// End-to-end tests of `org.maplibre.mlnrs.plugin.clip`: clipping of a merged
// multipolygon of `fill-extrusion`, `map_query_rendered_features`, the
// `exclude` and `include` modes, relayouts by `map_set_geojson_source_data`,
// visibility and filters, clamping to an overscaled zoom, lines and points, and
// a clip layer of the source it clips.
package mln_plugins_clip_tests_clip

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_clip "mln:plugins/clip"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the tests render nothing without
// one, and only that skips them. A device that fails otherwise, or a
// `render_test.harness_device` that fails (as when `MLN_RENDER_BACKEND` doesn't
// name Metal), fails the test in `create_map`.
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
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) -> bool {
	if err == nil {
		return true
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// `ok` is false once a step failed, which fails the test. Free the map with
// `mln_engine.map_destroy`.
create_map :: proc(t: ^testing.T, size: mln_style.Size, loc := #caller_location) -> (map_: mln_engine.Map, ok: bool) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&b, err)
		testing.expectf(t, false, "register_builtins: %s", strings.to_string(b), loc = loc)
		return
	}
	if err := mln_clip.register(&builder.plugin_registrar); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, err)
		testing.expectf(t, false, "mln_clip.register: %s", strings.to_string(b), loc = loc)
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}

	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry)
	expect_ok(t, context_err, "context_with_registry", loc) or_return
	defer mln_engine.context_destroy(&context_)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = size
	options.scale_factor = 1.0
	made, made_err := mln_engine.context_create_map(&context_, options)
	expect_ok(t, made_err, "context_create_map", loc) or_return
	// Zeroed once the caller has the map.
	defer mln_engine.map_destroy(&made)
	device, device_err := render_test.harness_device()
	expect_ok(t, device_err, "harness_device", loc) or_return
	target_err := mln_engine.map_set_target(&made, mln_engine.Map_Target_Offscreen{size = size, device = device})
	expect_ok(t, target_err, "map_set_target", loc) or_return
	map_, ok = made, true
	made = {}
	return
}

// Whether it succeeded; the test has failed otherwise.
set_style_json :: proc(t: ^testing.T, map_: ^mln_engine.Map, style: string, loc := #caller_location) -> bool {
	err := mln_engine.map_set_style_json(map_, style)
	if err == nil {
		return true
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.style_load_error_format(&b, err)
	return testing.expectf(t, false, "map_set_style_json: %s", strings.to_string(b), loc = loc)
}

// `ok` is false when it failed, which fails the test. Free the image with
// `mln_style.bitmap_image_destroy`.
render_still :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	loc := #caller_location,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	rendered, err := mln_engine.map_render_still(map_)
	expect_ok(t, err, "map_render_still", loc) or_return
	return rendered, true
}

// Whether it succeeded; the test has failed otherwise.
set_geojson_source_data :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	id: string,
	json_: string,
	loc := #caller_location,
) -> bool {
	data, parse_err := mln_builtins.parse_geojson(json_)
	expect_ok(t, parse_err, "parse_geojson", loc) or_return
	set_err := mln_builtins.map_set_geojson_source_data(map_, id, data)
	return expect_ok(t, set_err, "map_set_geojson_source_data", loc)
}

// Options that query the layer `layer_id` alone, without a filter. Free with
// `mln_engine.rendered_query_options_destroy`.
query_options :: proc(layer_id: string) -> mln_engine.Rendered_Query_Options {
	layer_ids := make([dynamic]string)
	append(&layer_ids, strings.clone(layer_id))
	return {layer_ids = layer_ids, filter = nil, allocator = context.allocator}
}

// How many features of the queried layers show at the point `x`, `y`: `ok` is
// false when the query failed, which fails the test.
count_hits :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	x, y: f64,
	options: ^mln_engine.Rendered_Query_Options,
	loc := #caller_location,
) -> (
	count: int,
	ok: bool,
) {
	geometry := mln_engine.Rendered_Query_Geometry(mln_engine.Screen_Coordinate{x, y})
	features, err := mln_engine.map_query_rendered_features(map_, &geometry, options)
	expect_ok(t, err, "map_query_rendered_features", loc) or_return
	count = len(features)
	support.destroy_list(&features, mln_engine.tile_feature_destroy)
	return count, true
}

pixel_rgb :: proc(img: ^mln_style.Premultiplied_Image, x, y: u32) -> [3]u8 {
	idx := int((y * img.size.width + x) * 4)
	return {img.data[idx], img.data[idx + 1], img.data[idx + 2]}
}

is_close :: proc(a, b: [3]u8, tol: u8) -> bool {
	for x, i in a {
		if max(x, b[i]) - min(x, b[i]) > tol {
			return false
		}
	}
	return true
}

BG_RGB :: [3]u8{16, 24, 32}

// The text is in temp memory.
merged_buildings_style :: proc(clip_geojson, mode, visibility, extra_clip_fields: string) -> string {
	return fmt.tprintf(
		`{{
  "version": 8,
  "center": [0.0, 0.0],
  "zoom": 13,
  "sources": {{
    "buildings": {{
      "type": "geojson",
      "data": {{
        "type": "FeatureCollection",
        "features": [
          {{
            "type": "Feature",
            "id": 1,
            "properties": {{ "height": 40 }},
            "geometry": {{
              "type": "MultiPolygon",
              "coordinates": [
                [[[-0.008, -0.004], [-0.002, -0.004], [-0.002, 0.004], [-0.008, 0.004], [-0.008, -0.004]]],
                [[[0.002, -0.004], [0.008, -0.004], [0.008, 0.004], [0.002, 0.004], [0.002, -0.004]]]
              ]
            }}
          }}
        ]
      }}
    }},
    "clip": {{
      "type": "geojson",
      "data": %s
    }}
  }},
  "layers": [
    {{ "id": "bg", "type": "background", "paint": {{ "background-color": "#101820" }} }},
    {{
      "id": "buildings-3d",
      "type": "fill-extrusion",
      "source": "buildings",
      "paint": {{
        "fill-extrusion-color": "#e04030",
        "fill-extrusion-height": ["get", "height"],
        "fill-extrusion-base": 0
      }}
    }},
    {{
      "id": "clip-buildings",
      "type": "org.maplibre.mlnrs.plugin.clip",
      "source": "clip",
      "layout": {{ "visibility": "%s" }},
      "org.maplibre.mlnrs.plugin:clip-layers": ["buildings-3d"],
      "org.maplibre.mlnrs.plugin:clip-mode": "%s"
      %s
    }}
  ]
}}`,
		clip_geojson,
		visibility,
		mode,
		extra_clip_fields,
	)
}

@(test)
exclude_clips_merged_multipolygon_buildings_and_updates_queries :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	// Clip polygon covers the entire west building [-0.008, -0.002] AND the west half
	// of the east building [0.002, 0.005], leaving only [0.005, 0.008] intact.
	clip_geojson := `{
      "type": "FeatureCollection",
      "features": [{
        "type": "Feature",
        "properties": {},
        "geometry": {
          "type": "Polygon",
          "coordinates": [[[-0.010, -0.006], [0.005, -0.006], [0.005, 0.006], [-0.010, 0.006], [-0.010, -0.006]]]
        }
      }]
    }`

	size := mln_style.Size{256, 256}
	map_, made := create_map(t, size)
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, merged_buildings_style(clip_geojson, "exclude", "visible", "")) do return
	img, img_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return

	// At zoom 14 on a 256x256 canvas centered at (0,0), 0.005 deg is ~58px from center (128).
	west_bldg_px := [2]u32{70, 128}
	east_clipped_px := [2]u32{165, 128}
	east_kept_px := [2]u32{205, 128}

	west_rgb := pixel_rgb(&img, west_bldg_px[0], west_bldg_px[1])
	if !testing.expectf(t, is_close(west_rgb, BG_RGB, 4), "west building should be clipped away, got %v", west_rgb) {
		return
	}
	east_clipped_rgb := pixel_rgb(&img, east_clipped_px[0], east_clipped_px[1])
	if !testing.expectf(
		t,
		is_close(east_clipped_rgb, BG_RGB, 4),
		"clipped half of east building should be background, got %v",
		east_clipped_rgb,
	) {
		return
	}
	kept_rgb := pixel_rgb(&img, east_kept_px[0], east_kept_px[1])
	if !testing.expectf(
		t,
		kept_rgb[0] > 140 && kept_rgb[1] < 100,
		"surviving east half should render red, got %v",
		kept_rgb,
	) {
		return
	}

	opts := query_options("buildings-3d")
	defer mln_engine.rendered_query_options_destroy(&opts)
	hit_west, west_ok := count_hits(t, &map_, f64(west_bldg_px[0]), f64(west_bldg_px[1]), &opts)
	if !west_ok do return
	if !testing.expect(
		t,
		hit_west == 0,
		"clipped-away west building must not be returned by query_rendered_features",
	) {
		return
	}

	hit_east_clipped, clipped_ok := count_hits(t, &map_, f64(east_clipped_px[0]), f64(east_clipped_px[1]), &opts)
	if !clipped_ok do return
	if !testing.expect(t, hit_east_clipped == 0, "clipped half of east building must not be hit") do return

	hit_east_kept, kept_ok := count_hits(t, &map_, f64(east_kept_px[0]), f64(east_kept_px[1]), &opts)
	if !kept_ok do return
	testing.expectf(
		t,
		hit_east_kept == 1,
		"surviving half of east building must still be queryable: %d hits, not 1",
		hit_east_kept,
	)
}

@(test)
include_mode_keeps_only_geometry_inside_clip_shape_and_drops_on_empty_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	clip_west_only := `{
      "type": "FeatureCollection",
      "features": [{
        "type": "Feature",
        "properties": {},
        "geometry": {
          "type": "Polygon",
          "coordinates": [[[-0.010, -0.006], [0.0, -0.006], [0.0, 0.006], [-0.010, 0.006], [-0.010, -0.006]]]
        }
      }]
    }`

	size := mln_style.Size{256, 256}
	map_, made := create_map(t, size)
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, merged_buildings_style(clip_west_only, "include", "visible", "")) do return
	img, img_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return

	west_rgb := pixel_rgb(&img, 70, 128)
	east_rgb := pixel_rgb(&img, 186, 128)
	if !testing.expectf(t, west_rgb[0] > 140, "west building inside include mask should render, got %v", west_rgb) {
		return
	}
	if !testing.expectf(
		t,
		is_close(east_rgb, BG_RGB, 4),
		"east building outside include mask should be dropped, got %v",
		east_rgb,
	) {
		return
	}

	// Clearing the clip source to empty in `include` mode must drop all buildings.
	if !set_geojson_source_data(t, &map_, "clip", `{"type":"FeatureCollection","features":[]}`) do return
	img_empty, img_empty_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img_empty)
	if !img_empty_ok do return
	testing.expect(
		t,
		is_close(pixel_rgb(&img_empty, 70, 128), BG_RGB, 4),
		"empty include mask must drop all target features",
	)
}

@(test)
dynamic_geojson_clip_source_updates_trigger_relayout :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	empty_fc := `{"type": "FeatureCollection", "features": []}`
	size := mln_style.Size{256, 256}
	map_, made := create_map(t, size)
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, merged_buildings_style(empty_fc, "exclude", "visible", "")) do return

	// Initially empty clip source -> both buildings visible.
	before, before_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&before)
	if !before_ok do return
	if !testing.expect(t, pixel_rgb(&before, 70, 128)[0] > 140, "west building should render before clip") do return
	if !testing.expect(t, pixel_rgb(&before, 186, 128)[0] > 140, "east building should render before clip") do return

	// Dynamically add a clip polygon over the west building.
	clip_west := `{
          "type": "FeatureCollection",
          "features": [{
            "type": "Feature",
            "properties": {},
            "geometry": {
              "type": "Polygon",
              "coordinates": [[[-0.010, -0.006], [0.0, -0.006], [0.0, 0.006], [-0.010, 0.006], [-0.010, -0.006]]]
            }
          }]
        }`
	if !set_geojson_source_data(t, &map_, "clip", clip_west) do return
	clipped, clipped_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&clipped)
	if !clipped_ok do return
	if !testing.expect(
		t,
		is_close(pixel_rgb(&clipped, 70, 128), BG_RGB, 4),
		"west building should disappear after set_data",
	) {
		return
	}
	if !testing.expect(t, pixel_rgb(&clipped, 186, 128)[0] > 140, "east building should remain visible") do return

	// Clear the clip source again -> west building reappears.
	if !set_geojson_source_data(t, &map_, "clip", empty_fc) do return
	restored, restored_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&restored)
	if !restored_ok do return
	testing.expect(t, pixel_rgb(&restored, 70, 128)[0] > 140, "west building should reappear after clearing clip")
}

@(test)
clip_layer_visibility_and_filter_control_clipping :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	clip_two := `{
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "properties": { "active": true },
          "geometry": {
            "type": "Polygon",
            "coordinates": [[[-0.010, -0.006], [0.0, -0.006], [0.0, 0.006], [-0.010, 0.006], [-0.010, -0.006]]]
          }
        },
        {
          "type": "Feature",
          "properties": { "active": false },
          "geometry": {
            "type": "Polygon",
            "coordinates": [[[0.0, -0.006], [0.010, -0.006], [0.010, 0.006], [0.0, 0.006], [0.0, -0.006]]]
          }
        }
      ]
    }`

	size := mln_style.Size{256, 256}
	map_, made := create_map(t, size)
	defer mln_engine.map_destroy(&map_)
	if !made do return

	// Filter only matches the west clip polygon (`active == true`).
	filtered_style := merged_buildings_style(
		clip_two,
		"exclude",
		"visible",
		`, "filter": ["==", ["get", "active"], true]`,
	)
	if !set_style_json(t, &map_, filtered_style) do return
	filtered, filtered_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&filtered)
	if !filtered_ok do return
	if !testing.expect(
		t,
		is_close(pixel_rgb(&filtered, 70, 128), BG_RGB, 4),
		"active clip polygon should clip west building",
	) {
		return
	}
	if !testing.expect(
		t,
		pixel_rgb(&filtered, 186, 128)[0] > 140,
		"filtered-out clip polygon must not clip east building",
	) {
		return
	}

	// Turning clip layer visibility to "none" disables clipping completely.
	if !set_style_json(t, &map_, merged_buildings_style(clip_two, "exclude", "none", "")) do return
	hidden, hidden_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&hidden)
	if !hidden_ok do return
	if !testing.expect(t, pixel_rgb(&hidden, 70, 128)[0] > 140, "hidden clip layer must not clip west building") {
		return
	}
	testing.expect(t, pixel_rgb(&hidden, 186, 128)[0] > 140, "hidden clip layer must not clip east building")
}

@(test)
overscaled_clip_source_clamps_and_cuts_at_high_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	// Clip GeoJSON has maxzoom 10 while view renders at zoom 14: engine must
	// clamp the aux request to z=10 and cut it into the z=14 target tile.
	style := `{
      "version": 8,
      "center": [0.0, 0.0],
      "zoom": 14,
      "sources": {
        "buildings": {
          "type": "geojson",
          "data": {
            "type": "Feature",
            "properties": {},
            "geometry": {
              "type": "Polygon",
              "coordinates": [[[-0.008, -0.004], [0.008, -0.004], [0.008, 0.004], [-0.008, 0.004], [-0.008, -0.004]]]
            }
          }
        },
        "lowzoom-clip": {
          "type": "geojson",
          "maxzoom": 10,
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
        { "id": "bldg", "type": "fill", "source": "buildings", "paint": { "fill-color": "#30d070" } },
        {
          "id": "clip-lowzoom",
          "type": "org.maplibre.mlnrs.plugin.clip",
          "source": "lowzoom-clip",
          "org.maplibre.mlnrs.plugin:clip-layers": ["bldg"]
        }
      ]
    }`

	map_, made := create_map(t, {256, 256})
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, style) do return
	img, img_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return
	if !testing.expect(
		t,
		is_close(pixel_rgb(&img, 70, 128), BG_RGB, 4),
		"west side should be clipped by maxzoom-10 source",
	) {
		return
	}
	testing.expect(t, pixel_rgb(&img, 186, 128)[1] > 150, "east side should remain green")
}

@(test)
clips_lines_points_and_same_source_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	style := `{
      "version": 8,
      "center": [0.0, 0.0],
      "zoom": 13,
      "sources": {
        "combined": {
          "type": "geojson",
          "data": {
            "type": "FeatureCollection",
            "features": [
              {
                "type": "Feature",
                "properties": { "kind": "road" },
                "geometry": { "type": "LineString", "coordinates": [[-0.008, 0.0], [0.008, 0.0]] }
              },
              {
                "type": "Feature",
                "properties": { "kind": "poi" },
                "geometry": { "type": "Point", "coordinates": [0.0, 0.003] }
              },
              {
                "type": "Feature",
                "properties": { "kind": "poi" },
                "geometry": { "type": "Point", "coordinates": [0.006, 0.003] }
              },
              {
                "type": "Feature",
                "properties": { "kind": "mask" },
                "geometry": {
                  "type": "Polygon",
                  "coordinates": [[[-0.003, -0.005], [0.003, -0.005], [0.003, 0.005], [-0.003, 0.005], [-0.003, -0.005]]]
                }
              }
            ]
          }
        }
      },
      "layers": [
        { "id": "bg", "type": "background", "paint": { "background-color": "#101820" } },
        {
          "id": "roads",
          "type": "line",
          "source": "combined",
          "filter": ["==", ["get", "kind"], "road"],
          "paint": { "line-color": "#f0d020", "line-width": 8 }
        },
        {
          "id": "pois",
          "type": "circle",
          "source": "combined",
          "filter": ["==", ["get", "kind"], "poi"],
          "paint": { "circle-color": "#20b0ff", "circle-radius": 8 }
        },
        {
          "id": "clip-same-source",
          "type": "org.maplibre.mlnrs.plugin.clip",
          "source": "combined",
          "filter": ["==", ["get", "kind"], "mask"],
          "org.maplibre.mlnrs.plugin:clip-layers": ["roads", "pois"]
        }
      ]
    }`

	map_, made := create_map(t, {256, 256})
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, style) do return
	img, img_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return

	// Road center (128, 128) is inside mask -> clipped; east end (200, 128) is outside -> yellow.
	if !testing.expect(t, is_close(pixel_rgb(&img, 128, 128), BG_RGB, 4), "center of road should be clipped") {
		return
	}
	road_east := pixel_rgb(&img, 200, 128)
	if !testing.expectf(
		t,
		road_east[0] > 180 && road_east[1] > 150,
		"unclipped road segment should be yellow, got %v",
		road_east,
	) {
		return
	}

	// Center POI (0.0, 0.003) -> clipped; east POI (0.006, 0.003) -> blue.
	// y=0.003 deg north of equator is ~35px above center (y=93).
	if !testing.expect(t, is_close(pixel_rgb(&img, 128, 93), BG_RGB, 4), "center POI inside mask should be dropped") {
		return
	}
	poi_east := pixel_rgb(&img, 198, 93)
	testing.expectf(t, poi_east[2] > 180, "east POI outside mask should remain blue, got %v", poi_east)
}

@(test)
invalid_clip_members_fail_gracefully_without_panicking :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	bad_styles := [2]string {
		// Empty clip-layers array
		`{
          "version": 8,
          "sources": { "s": { "type": "geojson", "data": { "type": "FeatureCollection", "features": [] } } },
          "layers": [
            { "id": "c", "type": "org.maplibre.mlnrs.plugin.clip", "source": "s", "org.maplibre.mlnrs.plugin:clip-layers": [] }
          ]
        }`,
		// Invalid clip-mode value
		`{
          "version": 8,
          "sources": { "s": { "type": "geojson", "data": { "type": "FeatureCollection", "features": [] } } },
          "layers": [
            { "id": "b", "type": "fill", "source": "s" },
            { "id": "c", "type": "org.maplibre.mlnrs.plugin.clip", "source": "s", "org.maplibre.mlnrs.plugin:clip-layers": ["b"], "org.maplibre.mlnrs.plugin:clip-mode": "bogus" }
          ]
        }`,
	}

	map_, made := create_map(t, {64, 64})
	defer mln_engine.map_destroy(&map_)
	if !made do return
	for style in bad_styles {
		if !set_style_json(t, &map_, style) do return
		img, img_ok := render_still(t, &map_)
		mln_style.bitmap_image_destroy(&img)
		if !img_ok do return
	}
}

@(test)
sibling_layer_on_same_source_stays_unclipped_and_multiple_clips_chain :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	style := `{
      "version": 8,
      "center": [0.0, 0.0],
      "zoom": 13,
      "sources": {
        "buildings": {
          "type": "geojson",
          "data": {
            "type": "FeatureCollection",
            "features": [
              {
                "type": "Feature",
                "properties": {},
                "geometry": {
                  "type": "MultiPolygon",
                  "coordinates": [
                    [[[-0.008, -0.004], [-0.002, -0.004], [-0.002, 0.004], [-0.008, 0.004], [-0.008, -0.004]]],
                    [[[0.002, -0.004], [0.008, -0.004], [0.008, 0.004], [0.002, 0.004], [0.002, -0.004]]]
                  ]
                }
              }
            ]
          }
        },
        "clip-west": {
          "type": "geojson",
          "data": {
            "type": "Feature",
            "properties": {},
            "geometry": {
              "type": "Polygon",
              "coordinates": [[[-0.010, -0.006], [0.0, -0.006], [0.0, 0.006], [-0.010, 0.006], [-0.010, -0.006]]]
            }
          }
        },
        "clip-east-half": {
          "type": "geojson",
          "data": {
            "type": "Feature",
            "properties": {},
            "geometry": {
              "type": "Polygon",
              "coordinates": [[[0.0, -0.006], [0.005, -0.006], [0.005, 0.006], [0.0, 0.006], [0.0, -0.006]]]
            }
          }
        }
      },
      "layers": [
        { "id": "bg", "type": "background", "paint": { "background-color": "#101820" } },
        { "id": "unclipped-footprint", "type": "fill", "source": "buildings", "paint": { "fill-color": "#2040a0" } },
        { "id": "clipped-buildings", "type": "fill", "source": "buildings", "paint": { "fill-color": "#e04030" } },
        {
          "id": "clip-1",
          "type": "org.maplibre.mlnrs.plugin.clip",
          "source": "clip-west",
          "org.maplibre.mlnrs.plugin:clip-layers": ["clipped-buildings"]
        },
        {
          "id": "clip-2",
          "type": "org.maplibre.mlnrs.plugin.clip",
          "source": "clip-east-half",
          "org.maplibre.mlnrs.plugin:clip-layers": ["clipped-buildings"]
        }
      ]
    }`

	map_, made := create_map(t, {256, 256})
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, style) do return
	img, img_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return

	// West building & east-clipped half: clipped-buildings (red) is removed,
	// revealing unclipped-footprint (blue) underneath!
	west := pixel_rgb(&img, 70, 128)
	if !testing.expectf(
		t,
		west[2] > 120 && west[0] < 60,
		"unclipped sibling layer must show blue under clipped west building, got %v",
		west,
	) {
		return
	}
	east_clipped := pixel_rgb(&img, 165, 128)
	if !testing.expectf(
		t,
		east_clipped[2] > 120 && east_clipped[0] < 60,
		"second chained clip must remove west half of east building, got %v",
		east_clipped,
	) {
		return
	}
	east_kept := pixel_rgb(&img, 205, 128)
	testing.expectf(
		t,
		east_kept[0] > 180 && east_kept[2] < 80,
		"unclipped east half must remain red, got %v",
		east_kept,
	)
}

@(test)
clip_layer_zoom_range_gates_clipping :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	// Clip layer has fractional minzoom: 13.5.
	// Below 13.5 (at 13.4), neither exclude nor include may clip the building.
	// Above 13.5 (at 13.6), exclude removes the covered building and include
	// removes a building outside the mask.
	//
	// The text is in temp memory.
	style_for :: proc(mode, mask_coords: string) -> string {
		return fmt.tprintf(
			`{{
  "version": 8,
  "center": [0.0, 0.0],
  "zoom": 13.4,
  "sources": {{
    "bldg": {{
      "type": "geojson",
      "data": {{
        "type": "Feature",
        "properties": {{}},
        "geometry": {{
          "type": "Polygon",
          "coordinates": [[[-0.004, -0.004], [0.004, -0.004], [0.004, 0.004], [-0.004, 0.004], [-0.004, -0.004]]]
        }}
      }}
    }},
    "clip": {{
      "type": "geojson",
      "data": {{
        "type": "Feature",
        "properties": {{}},
        "geometry": {{
          "type": "Polygon",
          "coordinates": [%s]
        }}
      }}
    }}
  }},
  "layers": [
    {{ "id": "bg", "type": "background", "paint": {{ "background-color": "#101820" }} }},
    {{ "id": "bldg", "type": "fill", "source": "bldg", "paint": {{ "fill-color": "#e04030" }} }},
    {{
      "id": "clip-z135",
      "type": "org.maplibre.mlnrs.plugin.clip",
      "source": "clip",
      "minzoom": 13.5,
      "org.maplibre.mlnrs.plugin:clip-layers": ["bldg"],
      "org.maplibre.mlnrs.plugin:clip-mode": "%s"
    }}
  ]
}}`,
			mask_coords,
			mode,
		)
	}

	// Exclude mode across fractional minzoom 13.5.
	map_, made := create_map(t, {128, 128})
	defer mln_engine.map_destroy(&map_)
	if !made do return
	exclude_style := style_for(
		"exclude",
		"[[-0.006, -0.006], [0.006, -0.006], [0.006, 0.006], [-0.006, 0.006], [-0.006, -0.006]]",
	)
	if !set_style_json(t, &map_, exclude_style) do return
	img_below, img_below_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img_below)
	if !img_below_ok do return
	if !testing.expect(
		t,
		pixel_rgb(&img_below, 64, 64)[0] > 180,
		"below fractional minzoom, exclude clip must not run",
	) {
		return
	}

	mln_engine.map_jump_to(&map_, &mln_engine.Camera_Options{zoom = 13.6})
	img_above, img_above_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img_above)
	if !img_above_ok do return
	if !testing.expect(
		t,
		is_close(pixel_rgb(&img_above, 64, 64), BG_RGB, 4),
		"above fractional minzoom, exclude clip must run",
	) {
		return
	}

	// Include mode with a mask disjoint from the building: below minzoom the
	// inactive include clip must NOT erase the building; above minzoom it must.
	mln_engine.map_jump_to(&map_, &mln_engine.Camera_Options{zoom = 13.4})
	include_style := style_for("include", "[[0.02, 0.02], [0.03, 0.02], [0.03, 0.03], [0.02, 0.03], [0.02, 0.02]]")
	if !set_style_json(t, &map_, include_style) do return
	inc_below, inc_below_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&inc_below)
	if !inc_below_ok do return
	if !testing.expect(
		t,
		pixel_rgb(&inc_below, 64, 64)[0] > 180,
		"below fractional minzoom, inactive include clip must not erase targets",
	) {
		return
	}

	mln_engine.map_jump_to(&map_, &mln_engine.Camera_Options{zoom = 13.6})
	inc_above, inc_above_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&inc_above)
	if !inc_above_ok do return
	testing.expect(
		t,
		is_close(pixel_rgb(&inc_above, 64, 64), BG_RGB, 4),
		"above fractional minzoom, active include clip must erase targets outside mask",
	)
}

@(test)
gabled_building_crossing_tile_seam_does_not_draw_back_into_cut :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	// At zoom 14, lng = 0.0 is the exact tile seam between x=8191 (west) and
	// x=8192 (east). A gabled fill-extrusion building straddles the seam
	// (-0.003..0.003), while the clip mask lies strictly on the west tile well
	// outside the east tile's buffer (-0.004..-0.0012). The untouched east tile
	// must not extrude its whole original footprint back into the west cut.
	style := `{
      "version": 8,
      "center": [0.0, 0.0],
      "zoom": 14,
      "sources": {
        "buildings": {
          "type": "geojson",
          "data": {
            "type": "Feature",
            "id": 99,
            "properties": {},
            "geometry": {
              "type": "Polygon",
              "coordinates": [[[-0.003, -0.0015], [0.003, -0.0015], [0.003, 0.0015], [-0.003, 0.0015], [-0.003, -0.0015]]]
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
              "coordinates": [[[-0.004, -0.0025], [-0.0012, -0.0025], [-0.0012, 0.0025], [-0.004, 0.0025], [-0.004, -0.0025]]]
            }
          }
        }
      },
      "layers": [
        { "id": "bg", "type": "background", "paint": { "background-color": "#101820" } },
        {
          "id": "gabled-bldg",
          "type": "fill-extrusion",
          "source": "buildings",
          "layout": { "fill-extrusion-roof-shape": "gabled" },
          "paint": {
            "fill-extrusion-color": "#e04030",
            "fill-extrusion-height": 40,
            "fill-extrusion-roof-height": 15
          }
        },
        {
          "id": "clip-west",
          "type": "org.maplibre.mlnrs.plugin.clip",
          "source": "clip",
          "org.maplibre.mlnrs.plugin:clip-layers": ["gabled-bldg"],
          "org.maplibre.mlnrs.plugin:clip-mode": "exclude"
        }
      ]
    }`

	map_, made := create_map(t, {256, 256})
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_style_json(t, &map_, style) do return
	img, img_ok := render_still(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return

	// At z14 on 512px tile scale, 0.002 deg ≈ 47px.
	// West cut center (-0.0022 deg ≈ x=77, y=128) must be pure background.
	cut_px := pixel_rgb(&img, 77, 128)
	if !testing.expectf(
		t,
		is_close(cut_px, BG_RGB, 4),
		"west cut of seam-crossing gabled building must stay clear, got %v",
		cut_px,
	) {
		return
	}

	// East half (+0.0018 deg ≈ x=170, y=128) must still show the gabled building.
	kept_px := pixel_rgb(&img, 170, 128)
	if !testing.expectf(
		t,
		kept_px[0] > 120 && kept_px[1] < 100,
		"east half of gabled building must remain visible, got %v",
		kept_px,
	) {
		return
	}

	// map_query_rendered_features must match: empty in the west cut, hit in the east half.
	opts := query_options("gabled-bldg")
	defer mln_engine.rendered_query_options_destroy(&opts)
	cut_hits, cut_ok := count_hits(t, &map_, 77.0, 128.0, &opts)
	if !cut_ok do return
	if !testing.expect(t, cut_hits == 0, "west cut of gabled building must not hit in query_rendered_features") {
		return
	}
	kept_hits, kept_ok := count_hits(t, &map_, 170.0, 128.0, &opts)
	if !kept_ok do return
	testing.expectf(
		t,
		kept_hits == 1,
		"east half of gabled building must hit in query_rendered_features: %d hits, not 1",
		kept_hits,
	)
}

// The helpers above decide every other test here, and a comparison that always
// holds would pass all their "clipped" asserts.
@(test)
port__clip__compares_each_channel_of_the_sampled_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_close({14, 28, 32}, {18, 24, 32}, 4))
	testing.expect(t, !is_close({13, 24, 32}, {18, 24, 32}, 4))
	testing.expect(t, !is_close({18, 29, 32}, {18, 24, 32}, 4))
	testing.expect(t, !is_close({18, 24, 32}, {18, 24, 37}, 4))
	testing.expect(t, !is_close({0, 0, 0}, {255, 255, 255}, 4))

	img := mln_style.Premultiplied_Image {
		size = {3, 2},
		data = make([dynamic]u8, 3 * 2 * 4),
	}
	defer mln_style.bitmap_image_destroy(&img)
	for &byte_, i in img.data {
		byte_ = u8(i)
	}
	testing.expect_value(t, pixel_rgb(&img, 2, 0), [3]u8{8, 9, 10})
	testing.expect_value(t, pixel_rgb(&img, 1, 1), [3]u8{16, 17, 18})
}
