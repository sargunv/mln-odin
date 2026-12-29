#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of `mln_location_puck.Location_Puck_Plugin` over the C
// Plugin ABI (`mln_plugin_c`):
// - Runs `crates/plugins/location-puck/render-tests/manifest.json` with
//   `tile_worker_codec = 0` and `tile_worker_codec = 2`.
// - Runs rendered-feature query tests (filter, spatial `within`, layer order
//   with tile features) driven 100% through `libmaplibre_native_c`'s C API.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import maplibre_native_c "mln:ffi/c"
import mln_location_puck "mln:plugins/location_puck"
import mln_projections "mln:plugins/projections"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// Free it with `registry_destroy`.
build_puck_registry :: proc() -> Registry {
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	puck_err := registry_builder_register_layer(
		&builder,
		mln_location_puck.Location_Puck_Plugin{},
		&mln_location_puck.location_puck_plugin_type,
	)
	expect_ok(puck_err, "register location-puck plugin")
	epsg3413_err := registry_builder_register_projection(
		&builder,
		mln_projections.epsg3413_plugin_make(),
		&mln_projections.epsg3413_plugin_type,
	)
	expect_ok(epsg3413_err, "register EPSG:3413")
	epsg4326_err := registry_builder_register_projection(
		&builder,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
	expect_ok(epsg4326_err, "register EPSG:4326")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	return registry
}

run_puck_render_suite :: proc(t: ^testing.T, tile_worker_codec: int) {
	registry := build_puck_registry()
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "resolve registry handle")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)

	manifest := testkit.crate_file("crates/plugins/location-puck", "render-tests/manifest.json")
	output, output_err := testkit.temp_dir_make()
	fmt.assertf(output_err == nil, "tempdir: %v", output_err)
	defer testkit.temp_dir_destroy(&output)
	arguments := render_test.arguments_make(manifest, output.path)
	defer render_test.arguments_destroy(&arguments)
	arguments.tile_worker_codec = tile_worker_codec
	summary, run_err := render_test.run(
		&arguments,
		render_test.factory(maplibre_native_c.extracted_registry_registry(&extracted)),
	)
	defer render_test.run_result_destroy(&summary)
	if message, failed := run_err.?; failed {
		fmt.panicf("render-test run: %s", message)
	}
	testing.expectf(
		t,
		render_test.run_result_passed(&summary),
		"C-ABI location-puck render tests failed (tile_worker_codec=%d): %v",
		tile_worker_codec,
		summary.statistics,
	)
	testing.expect(t, len(summary.results) != 0, "expected location-puck render tests to run")
}

@(test)
location_puck_plugin__location_puck_render_tests_via_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t, 15 * time.Minute)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	for tile_worker_codec in ([2]int{0, 2}) {
		run_puck_render_suite(t, tile_worker_codec)
	}
}

SIDE :: u32(256)
PUCK_LAYER :: `{"id": "puck", "type": "org.maplibre.mlnrs.plugin.location-puck", "paint": {"puck-position": [-1, 0]}}`
CIRCLE_LAYER :: `{"id": "circle", "type": "circle", "source": "point", "paint": {"circle-radius": 20}}`

// A map that has drawn `layers` once, and the registry it uses. Free the host
// with `c_map_host_destroy`, then the registry with `registry_destroy`.
render_c_map :: proc(layers: []string) -> (registry: Registry, host: C_Map_Host) {
	registry = build_puck_registry()
	host = c_map_host_make(&registry, SIDE, SIDE)
	style := strings.concatenate(
		{
			`{"version": 8, "zoom": 3, "layers": [`,
			strings.join(layers, ", ", context.temp_allocator),
			`], "sources": {
            "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [-1, 0]}}
        }}`,
		},
		context.temp_allocator,
	)
	c_map_host_set_style_json(&host, style)
	c_map_host_render_still(&host)
	return registry, host
}

// The layers of the features drawn where the puck is that match `filter`.
// Returns temp memory.
query_layers_at_puck :: proc(host: ^C_Map_Host, filter: string) -> []string {
	x := f64(SIDE) / 2.0 - f64(4096.0) / f64(360.0)
	y := f64(SIDE) / 2.0
	features := c_map_host_query_point(host, x, y, filter)
	defer delete(features)
	layers := make([]string, len(features), context.temp_allocator)
	for &feature, i in features {
		layers[i] = strings.clone(feature.layer_id, context.temp_allocator)
		queried_feature_destroy(&feature)
	}
	return layers
}

expect_layers_at_puck :: proc(
	t: ^testing.T,
	host: ^C_Map_Host,
	filter: string,
	want: []string,
	loc := #caller_location,
) {
	layers := query_layers_at_puck(host, filter)
	testing.expectf(t, slice.equal(layers, want), "%s: expected %v, got %v", filter, want, layers, loc = loc)
}

@(test)
location_puck_plugin__location_puck_query_respects_filter_via_c_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	registry, host := render_c_map({PUCK_LAYER})
	defer registry_destroy(&registry)
	defer c_map_host_destroy(&host)
	expect_layers_at_puck(t, &host, "true", {"puck"})
	expect_layers_at_puck(t, &host, "false", {})
}

@(test)
location_puck_plugin__location_puck_query_respects_within_polygon_via_c_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	registry, host := render_c_map({PUCK_LAYER})
	defer registry_destroy(&registry)
	defer c_map_host_destroy(&host)
	// `bound` in decimal, in temp memory.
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
	expect_layers_at_puck(t, &host, within(-1.5, -0.5), {"puck"})
	expect_layers_at_puck(t, &host, within(0.5, 1.5), {})
}

@(test)
location_puck_plugin__location_puck_query_orders_with_tile_features_via_c_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	below_registry, below := render_c_map({CIRCLE_LAYER, PUCK_LAYER})
	defer registry_destroy(&below_registry)
	defer c_map_host_destroy(&below)
	expect_layers_at_puck(t, &below, "true", {"puck", "circle"})
	above_registry, above := render_c_map({PUCK_LAYER, CIRCLE_LAYER})
	defer registry_destroy(&above_registry)
	defer c_map_host_destroy(&above)
	expect_layers_at_puck(t, &above, "true", {"circle", "puck"})
}
