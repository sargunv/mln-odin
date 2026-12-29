#+test
#+private file
// Tests of a rendered-feature query of a puck, which has no tile: the query's
// filter takes or drops it, a spatial filter places it where it is, and it
// comes in the layers' order with the features of tiles.
package mln_plugins_location_puck_tests_queries

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_location_puck "mln:plugins/location_puck"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import render_test "mln:tools/render_test"

SIDE :: u32(256)

// A puck a degree west of the center of a map at zoom 3.
PUCK :: `{"id": "puck", "type": "org.maplibre.mlnrs.plugin.location-puck", "paint": {"puck-position": [-1, 0]}}`

// A circle where `PUCK` is, of the GeoJSON source `point`.
CIRCLE :: `{"id": "circle", "type": "circle", "source": "point", "paint": {"circle-radius": 20}}`

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the tests draw nothing without one,
// and only that skips them. A device that fails otherwise, or a
// `render_test.harness_device` that fails (as when `MLN_RENDER_BACKEND` doesn't
// name Metal), fails the test in `render_layers`.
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

// A static map at zoom 3 whose layers are `layers`, over a GeoJSON source
// `point` of a point where `PUCK` is, after drawing a still of it.
//
// `ok` is false once a step failed, which fails the test. Free the map with
// `mln_engine.map_destroy` in either case.
render_layers :: proc(t: ^testing.T, layers: []string, loc := #caller_location) -> (map_: mln_engine.Map, ok: bool) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&b, err)
		testing.expectf(t, false, "register_builtins: %s", strings.to_string(b), loc = loc)
		return
	}
	plugin_err := mln_engine.registry_builder_add_layer_plugin(
		&builder,
		mln_location_puck.Location_Puck_Plugin{},
		&mln_location_puck.location_puck_plugin_type,
	)
	if plugin_err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, plugin_err)
		testing.expectf(t, false, "add_layer_plugin: %s", strings.to_string(b), loc = loc)
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	context_options: mln_engine.Context_Options
	ctx, ctx_err := mln_engine.context_with_registry(&context_options, registry)
	// The map keeps a handle of its own.
	defer mln_engine.context_destroy(&ctx)
	expect_ok(t, ctx_err, "with_registry", loc) or_return
	size := mln_style.Size{SIDE, SIDE}
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = size
	options.scale_factor = 1.0
	map_err: mln_style.Error
	map_, map_err = mln_engine.context_create_map(&ctx, options)
	expect_ok(t, map_err, "create_map", loc) or_return
	device, device_err := render_test.harness_device()
	expect_ok(t, device_err, "harness_device", loc) or_return
	target_err := mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size, device = device})
	expect_ok(t, target_err, "set_target", loc) or_return
	style := fmt.tprintf(
		`{{"version": 8, "zoom": 3, "layers": [%s], "sources": {{
            "point": {{"type": "geojson", "data": {{"type": "Point", "coordinates": [-1, 0]}}}}
        }}}}`,
		strings.join(layers, ", ", context.temp_allocator),
	)
	if err := mln_engine.map_set_style_json(&map_, style); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&b, err)
		testing.expectf(t, false, "set_style_json: %s", strings.to_string(b), loc = loc)
		return
	}
	still, still_err := mln_engine.map_render_still(&map_)
	defer mln_style.bitmap_image_destroy(&still)
	expect_ok(t, still_err, "a frame", loc) or_return
	return map_, true
}

// A static map of `PUCK` alone after drawing a still of it, as `render_layers`
// returns it.
render :: proc(t: ^testing.T, loc := #caller_location) -> (map_: mln_engine.Map, ok: bool) {
	return render_layers(t, {PUCK}, loc)
}

// The ids of the layers of what a query at the puck finds with `filter`.
//
// The list and its strings are in temp memory. `ok` is false once a step
// failed, which fails the test.
found :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	filter: string,
	loc := #caller_location,
) -> (
	layers: []string,
	ok: bool,
) {
	json_, json_err := serde_json.from_str(filter)
	defer serde_json.value_destroy(&json_)
	if json_err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, json_err)
		testing.expectf(t, false, "filter JSON: %s", strings.to_string(b), loc = loc)
		return
	}
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	convertible := mln_style.convertible_from_t(&json_)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	converted, converted_ok := mln_style.convert_filter(&convertible, functions, &error)
	if !converted_ok {
		testing.expectf(t, false, "filter: %s", error.message, loc = loc)
		return
	}
	// Zoom 3 draws a degree 4096 / 360 pixels wide.
	puck := mln_engine.Screen_Coordinate{f64(SIDE) / 2.0 - f64(4096.0) / f64(360.0), f64(SIDE) / 2.0}
	options := mln_engine.rendered_query_options_make(nil, converted)
	defer mln_engine.rendered_query_options_destroy(&options)
	geometry := mln_engine.Rendered_Query_Geometry(puck)
	features, features_err := mln_engine.map_query_rendered_features(map_, &geometry, &options)
	defer {
		support.destroy_list(&features, mln_engine.tile_feature_destroy)
	}
	expect_ok(t, features_err, "query_rendered_features", loc) or_return
	found_layers := make([]string, len(features), context.temp_allocator)
	for feature, i in features {
		found_layers[i] = strings.clone(feature.layer, context.temp_allocator)
	}
	return found_layers, true
}

// Whether `found(map, filter)` is `want`; the test has failed otherwise.
expect_found :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	filter: string,
	want: []string,
	loc := #caller_location,
) -> bool {
	layers := found(t, map_, filter, loc) or_return
	return testing.expectf(t, slice.equal(layers, want), "expected %v, got %v", want, layers, loc = loc)
}

@(test)
a_query_finds_the_puck_where_its_filter_takes_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	map_, ok := render(t)
	defer mln_engine.map_destroy(&map_)
	if !ok do return
	if !expect_found(t, &map_, "true", {"puck"}) do return
	if !expect_found(t, &map_, "false", {}) do return
}

@(test)
a_query_finds_the_puck_within_a_polygon_around_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	map_, ok := render(t)
	defer mln_engine.map_destroy(&map_)
	if !ok do return
	// In temp memory.
	text :: proc(bound: f64) -> string {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&b, bound)
		return strings.to_string(b)
	}
	// The text is in temp memory.
	within :: proc(west, east: f64) -> string {
		w, e := text(west), text(east)
		ring := fmt.tprintf("[[%s,-1],[%s,-1],[%s,1],[%s,1],[%s,-1]]", w, e, e, w, w)
		return fmt.tprintf(`["within", {{"type": "Polygon", "coordinates": [%s]}}]`, ring)
	}
	if !expect_found(t, &map_, within(-1.5, -0.5), {"puck"}) do return
	if !expect_found(t, &map_, within(0.5, 1.5), {}) do return
}

@(test)
a_query_finds_the_puck_in_the_layers_order_with_tile_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	circle_first, circle_first_ok := render_layers(t, {CIRCLE, PUCK})
	defer mln_engine.map_destroy(&circle_first)
	if !circle_first_ok do return
	if !expect_found(t, &circle_first, "true", {"puck", "circle"}) do return
	puck_first, puck_first_ok := render_layers(t, {PUCK, CIRCLE})
	defer mln_engine.map_destroy(&puck_first)
	if !puck_first_ok do return
	if !expect_found(t, &puck_first, "true", {"circle", "puck"}) do return
}
