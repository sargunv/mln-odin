#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of dynamic plugin loading via
// `mln_registry_builder_load_plugin`:
// - `mln_plugin_module_kind.LIBRARY_PATH`: loads the standalone
//   `dynamic_test_plugin` shared library (linked with zero
//   `libmaplibre_native_c` symbols), exercises its layer, expressions,
//   projection, and JSON `config` propagation, and checks missing-path /
//   missing-symbol error statuses.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import maplibre_native_c "mln:ffi/c"
import mln_plugin "mln:plugin_sdk"
import mln_location_puck "mln:plugins/location_puck"
import mln_style "mln:style"
import "mln:support"
import "mln:support/test_host"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Returns temp memory.
dynamic_lib_filename :: proc(name: string) -> string {
	when ODIN_OS == .Darwin {
		return strings.concatenate({"lib", name, ".dylib"}, context.temp_allocator)
	} else when ODIN_OS == .Windows {
		return strings.concatenate({name, ".dll"}, context.temp_allocator)
	} else {
		return strings.concatenate({"lib", name, ".so"}, context.temp_allocator)
	}
}

// The path of the example library: `examples` beside the directory of the test
// binary. `build.sh test` builds it before it runs the tests, and no test runs a
// compiler. Returns temp memory.
locate_or_build_dynamic_test_plugin :: proc() -> string {
	filename := dynamic_lib_filename("dynamic_test_plugin")
	exe, exe_err := test_host.program_path(context.temp_allocator)
	fmt.assertf(exe_err == nil, "current_exe: %v", exe_err)
	deps_dir := os.dir(exe)
	profile_dir := os.dir(deps_dir)

	candidate, _ := os.join_path({profile_dir, "examples", filename}, context.temp_allocator)
	fmt.assertf(os.is_file(candidate), "expected compiled plugin at %s", candidate)
	return candidate
}

dynamic_layer_style :: proc() -> string {
	return(
		`{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "sources": {
            "pts": {
                "type": "geojson",
                "data": {
                    "type": "FeatureCollection",
                    "features": [{
                        "type": "Feature",
                        "properties": {},
                        "geometry": { "type": "Point", "coordinates": [0, 0] }
                    }]
                }
            }
        },
        "layers": [
            { "id": "bg", "type": "background", "paint": { "background-color": "#ff0000" } },
            { "id": "dyn", "type": "test.dynamic-layer", "source": "pts" }
        ]
    }` \
	)
}

center_pixel :: proc(host: ^C_Map_Host) -> [4]u8 {
	image := c_map_host_read_image(host)
	defer readback_image_destroy(&image)
	return readback_image_pixel(&image, 32, 32)
}

// Expects that the expression `json_`, parsed against `functions`, has the
// value `want` without a camera or a feature; `parse` and `eval` are the
// messages of its two failures. Takes ownership of `json_`; borrows `want`.
expect_evaluates :: proc(
	t: ^testing.T,
	functions: ^mln_style.Functions,
	json_: serde_json.Value,
	want: mln_style.Expression_Value,
	parse, eval: string,
	loc := #caller_location,
) {
	json_, want := json_, want
	defer serde_json.value_destroy(&json_)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json_)
	expr, parsed := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	defer support.arc_release(expr)
	if !parsed {
		errors := mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator)
		fmt.panicf("%s: %s", parse, errors, loc = loc)
	}
	cx: mln_style.Evaluation_Context
	value, err := mln_style.expr_evaluate(&expr.expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	fmt.assertf(err == nil, "%s: %s", eval, mln_style.evaluation_error_message(err), loc = loc)
	testing.expectf(t, mln_style.expression_value_equal(&value, &want), "got %v, want %v", value, want, loc = loc)
}

// Expects the expressions and the projection of `dynamic_test_plugin` in the
// registry `extracted`, where `tag` is the tag of the plugin's configuration.
expect_dynamic_functions :: proc(t: ^testing.T, extracted: ^maplibre_native_c.Extracted_Registry, tag: string) {
	engine_reg := maplibre_native_c.extracted_registry_registry(extracted)
	defer support.arc_release(engine_reg)
	functions := mln_engine.registry_functions(engine_reg)

	double_json := serde_json.json_array("test.double", u64(21))
	expect_evaluates(t, functions, double_json, f64(42.0), "parse test.double", "eval test.double")

	tag_json := serde_json.json_array("test.config-tag")
	expect_evaluates(t, functions, tag_json, tag, "parse test.config-tag", "eval test.config-tag")

	registered := mln_style.style_registry_projection(engine_reg.style, "test:dynamic-planar")
	assert(registered != nil, "test:dynamic-planar")
	// Lent by the projection, valid while `engine_reg` lives.
	proj := mln_style.map_projection_world(registered)
	lat_lng, lat_lng_err := mln_style.lat_lng_make(45.0, 45.0)
	assert(lat_lng_err == nil, "latlng")
	world := mln_style.world_mapping_world_from_lat_lng(&proj, &lat_lng)
	testkit.expect_relative_eq(t, world.x, 0.75, epsilon = 1e-12)
	testkit.expect_relative_eq(t, world.y, 0.25, epsilon = 1e-12)
	back, back_err := mln_style.world_mapping_lat_lng_from_world(&proj, &world)
	assert(back_err == nil, "inverse")
	testkit.expect_relative_eq(t, back.lat, 45.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, back.lon, 45.0, epsilon = 1e-12)
}

@(test)
dynamic_loading__library_path_loads_dynamic_test_plugin_with_config_and_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	lib_path := locate_or_build_dynamic_test_plugin()

	// 1. Load with custom JSON config (blue layer + custom tag).
	{
		builder, builder_err := registry_builder_with_builtins()
		expect_ok(builder_err, "builder")
		defer registry_builder_destroy(&builder)
		config := `{"color":[0.0,0.0,1.0,1.0],"tag":"dyn-ok"}`
		load_err := registry_builder_load_library_path(&builder, lib_path, nil, transmute([]u8)config)
		expect_ok(load_err, "load dynamic_test_plugin with custom config")
		registry, build_err := registry_builder_build(builder)
		builder = {}
		expect_ok(build_err, "build")
		// The host goes first, then the extracted registry, then the registry.
		defer registry_destroy(&registry)

		// Verify rendered layer uses configured blue color over red background.
		host := c_map_host_make(&registry, 64, 64)
		c_map_host_set_style_json(&host, dynamic_layer_style())
		c_map_host_render_still(&host)
		pixel := center_pixel(&host)
		testing.expectf(
			t,
			pixel.b > 200 && pixel.r < 40 && pixel.g < 40 && pixel.a > 200,
			"expected blue center pixel, got %v",
			pixel,
		)

		// Verify expressions and projection through the extracted engine registry.
		extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
		assert(resolved, "extract")
		defer maplibre_native_c.extracted_registry_destroy(&extracted)
		defer c_map_host_destroy(&host)
		expect_dynamic_functions(t, &extracted, "dyn-ok")
	}

	// 2. Load with empty config: defaults to green layer and "default" tag.
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	load_err := registry_builder_load_library_path(&builder, lib_path, "mln_plugin_entry", {})
	expect_ok(load_err, "load dynamic_test_plugin with default config")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 64, 64)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(&host, dynamic_layer_style())
	c_map_host_render_still(&host)
	pixel := center_pixel(&host)
	testing.expectf(
		t,
		pixel.g > 200 && pixel.r < 40 && pixel.b < 40 && pixel.a > 200,
		"expected green center pixel, got %v",
		pixel,
	)

	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "extract")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)
	engine_reg := maplibre_native_c.extracted_registry_registry(&extracted)
	defer support.arc_release(engine_reg)
	tag_json := serde_json.json_array("test.config-tag")
	expect_evaluates(
		t,
		mln_engine.registry_functions(engine_reg),
		tag_json,
		"default",
		"parse default tag",
		"eval default tag",
	)
}

// Draws nothing, so it runs where no backend can draw.
@(test)
port__dynamic_loading__a_loaded_library_registers_what_its_entry_defines :: proc(t: ^testing.T) {
	testkit.begin(t)
	lib_path := locate_or_build_dynamic_test_plugin()
	Configuration :: struct {
		entry:     Maybe(string),
		json, tag: string,
	}
	configurations := [?]Configuration {
		{nil, `{"color":[0.0,0.0,1.0,1.0],"tag":"dyn-ok"}`, "dyn-ok"},
		{"mln_plugin_entry", "", "default"},
	}
	for configuration in configurations {
		builder, builder_err := registry_builder_with_builtins()
		expect_ok(builder_err, "builder")
		defer registry_builder_destroy(&builder)
		load_err := registry_builder_load_library_path(
			&builder,
			lib_path,
			configuration.entry,
			transmute([]u8)configuration.json,
		)
		expect_ok(load_err, "load dynamic_test_plugin")
		registry, build_err := registry_builder_build(builder)
		builder = {}
		expect_ok(build_err, "build")
		defer registry_destroy(&registry)

		extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
		assert(resolved, "extract")
		defer maplibre_native_c.extracted_registry_destroy(&extracted)
		expect_dynamic_functions(t, &extracted, configuration.tag)
	}
}

// The registry of the library, and of the built-ins. Free it with `registry_destroy`.
dynamic_registry :: proc(with_puck := false) -> Registry {
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	if with_puck {
		puck_err := registry_builder_register_layer(
			&builder,
			mln_location_puck.Location_Puck_Plugin{},
			&mln_location_puck.location_puck_plugin_type,
		)
		expect_ok(puck_err, "register location-puck plugin")
	}
	load_err := registry_builder_load_library_path(&builder, locate_or_build_dynamic_test_plugin(), nil, {})
	expect_ok(load_err, "load dynamic_test_plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	return registry
}

@(test)
dynamic_loading__a_still_captures_both_gpu_and_cpu_sprites_from_a_dynamic_module :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	registry := dynamic_registry(with_puck = true)
	defer registry_destroy(&registry)
	host := c_map_host_make(&registry, 128, 64)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
        "version":8,"zoom":0,"center":[0,0],
        "sprite":[{"id":"marker","org.maplibre.mlnrs:type":"test.pulse","org.maplibre.mlnrs:assets":{"gpu":{},"cpu":{},"puck":{}}}],
        "sources":{"pts":{"type":"geojson","data":{"type":"FeatureCollection","features":[
            {"type":"Feature","properties":{"name":"gpu"},"geometry":{"type":"Point","coordinates":[-22.5,0]}},
            {"type":"Feature","properties":{"name":"cpu"},"geometry":{"type":"Point","coordinates":[22.5,0]}}
        ]}}},
        "layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff0000"}},
            {"id":"puck","type":"org.maplibre.mlnrs.plugin.location-puck","paint":{"puck-position":[0,0],"puck-image":"marker:puck"}},
            {"id":"icons","type":"symbol","source":"pts","layout":{"icon-image":["concat","marker:",["get","name"]],"icon-allow-overlap":true}}]
    }`,
	)
	c_map_host_render_still(&host)
	image := c_map_host_read_image(&host)
	defer readback_image_destroy(&image)
	testing.expect_value(t, readback_image_pixel(&image, 32, 23), [4]u8{0, 255, 255, 255})
	testing.expect_value(t, readback_image_pixel(&image, 32, 41), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, readback_image_pixel(&image, 64, 32), [4]u8{0, 255, 255, 255})
	testing.expect_value(t, readback_image_pixel(&image, 96, 32), [4]u8{0, 0, 255, 255})
}

@(test)
dynamic_loading__a_still_waits_for_a_pattern_requested_without_any_source_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	registry := dynamic_registry()
	defer registry_destroy(&registry)
	host := c_map_host_make(&registry, 64, 64)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
        "version":8, "sources":{},
        "sprite":[{"id":"marker","org.maplibre.mlnrs:type":"test.pulse","org.maplibre.mlnrs:assets":{"gpu":{}}}],
        "layers":[{"id":"wall","type":"background","paint":{"background-pattern":"marker:gpu"}}]
    }`,
	)
	c_map_host_render_still(&host)
	image := c_map_host_read_image(&host)
	defer readback_image_destroy(&image)
	for x in 0 ..< u32(64) {
		testing.expect_value(t, readback_image_pixel(&image, x, 32), [4]u8{0, 255, 255, 255})
	}
}

expect_not_found :: proc(t: ^testing.T, err: mln_plugin.Error, message: string, loc := #caller_location) {
	if !testing.expect(t, err != nil, message, loc = loc) {
		return
	}
	testing.expect_value(t, err.status, mln_plugin.Status.Not_Found, loc = loc)
}

@(test)
dynamic_loading__library_path_reports_not_found_for_missing_file_or_symbol :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder, builder_err := registry_builder_make()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	missing_path := "/nonexistent/path/to/libmissing_plugin_xyz.so"
	err := registry_builder_load_library_path(&builder, missing_path, nil, {})
	expect_not_found(t, err, "missing library path must fail")

	lib_path := locate_or_build_dynamic_test_plugin()
	err = registry_builder_load_library_path(&builder, lib_path, "mln_nonexistent_symbol_xyz", {})
	expect_not_found(t, err, "missing symbol must fail")
}
