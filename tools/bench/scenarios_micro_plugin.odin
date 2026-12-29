package mln_tools_bench

import "base:runtime"

import "core:fmt"
import "core:slice"
import "core:strings"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import maplibre_native_c "mln:ffi/c"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import mln_location_puck "mln:plugins/location_puck"
import mln_ngon "mln:plugins/ngon"
import mln_projections "mln:plugins/projections"
import mln_regex "mln:plugins/regex"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"
// feature: bench
@(require) import mln_wire "mln:wire"

// Plugin ABI hot paths: expression evaluation, projection coordinate batches,
// geometry-tile layout, and per-frame drawing, each measured both in-process
// (`mln_engine.Registry_Builder`) and across the memory-isolated C Plugin ABI
// (`mln_plugin_c` -> `libmaplibre_native_c`).

@(private, rodata)
plugin_scenarios := [?]Scenario {
	{
		name = "micro/plugin/expression/in-process",
		kind = .Micro,
		question = "What does evaluating a plugin expression function over a dense tile's features cost in-process?",
		run = expression_in_process,
	},
	{
		name = "micro/plugin/expression/c-abi",
		kind = .Micro,
		question = "What does evaluating a plugin expression function over a dense tile's features cost across the C Plugin ABI?",
		run = expression_c_abi,
	},
	{
		name = "micro/plugin/projection/in-process",
		kind = .Micro,
		question = "What does converting a batch of coordinates through a plugin projection cost in-process?",
		run = projection_in_process,
	},
	{
		name = "micro/plugin/projection/c-abi",
		kind = .Micro,
		question = "What does converting a batch of coordinates through a plugin projection cost across the C Plugin ABI?",
		run = projection_c_abi,
	},
	{
		name = "micro/plugin/layout/in-process",
		kind = .Micro,
		question = "What does laying out a dense tile's points in a plugin layer cost in-process?",
		run = layout_in_process,
	},
	{
		name = "micro/plugin/layout/c-abi",
		kind = .Micro,
		question = "What does laying out a dense tile's points in a plugin layer cost across the C Plugin ABI?",
		run = layout_c_abi,
	},
	{
		name = "micro/plugin/draw/in-process",
		kind = .Micro,
		question = "What does drawing tiled and frame plugin layers over a city cost in-process?",
		run = draw_in_process,
	},
	{
		name = "micro/plugin/draw/c-abi",
		kind = .Micro,
		question = "What does drawing tiled and frame plugin layers over a city cost across the C Plugin ABI?",
		run = draw_c_abi,
	},
}

// Keeps the C registry's callback keep-alive guard live for the duration of
// a `c-abi` scenario. Free it with `plugin_registry_destroy`.
@(private = "file")
Plugin_Registry :: union #no_nil {
	^mln_engine.Registry, // Strong.
	maplibre_native_c.Extracted_Registry, // Owned.
}

@(private = "file")
plugin_registry_destroy :: proc(self: ^Plugin_Registry) {
	switch &v in self {
	case ^mln_engine.Registry:
		support.arc_release(v)
	case maplibre_native_c.Extracted_Registry:
		maplibre_native_c.extracted_registry_destroy(&v)
	}
	self^ = {}
}

// A new strong reference; release it with `support.arc_release`.
@(private = "file", require_results)
plugin_registry_registry :: proc(self: ^Plugin_Registry) -> ^mln_engine.Registry {
	switch &v in self {
	case ^mln_engine.Registry:
		return support.arc_clone(v)
	case maplibre_native_c.Extracted_Registry:
		return maplibre_native_c.extracted_registry_registry(&v)
	}
	return nil
}

// A registry with the built-ins and the plugins that the scenarios use,
// registered directly. Returns memory from `allocator`; free it with
// `plugin_registry_destroy`.
@(private = "file", require_results)
build_in_process_registry :: proc(allocator := context.allocator) -> Plugin_Registry {
	registers :: proc(err: mln_plugin.Error, message: string) {
		if err != nil {
			fmt.panicf("%s: %s", message, err.message)
		}
	}
	builder := mln_engine.registry_builder_make(allocator)
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "built-ins register: ")
		mln_style.register_error_format(&message, err)
		panic(strings.to_string(message))
	}
	registers(
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_regex.regex_match_plugin_make(allocator),
			&mln_regex.regex_match_plugin_type,
		),
		"regex expression registers",
	)
	registers(
		mln_engine.registry_builder_add_projection_plugin(
			&builder,
			mln_projections.epsg3413_plugin_make(),
			&mln_projections.epsg3413_plugin_type,
		),
		"EPSG:3413 registers",
	)
	registers(
		mln_engine.registry_builder_add_layer_plugin(&builder, mln_ngon.Ngon_Plugin{}, &mln_ngon.ngon_plugin_type),
		"ngon registers",
	)
	registers(
		mln_engine.registry_builder_add_layer_plugin(
			&builder,
			mln_location_puck.Location_Puck_Plugin{},
			&mln_location_puck.location_puck_plugin_type,
		),
		"location-puck registers",
	)
	registry_ := mln_engine.registry_builder_build(builder)
	builder = {}
	return registry_
}

// Loads first-party plugins through the public C registry API, and crashes when
// a call of it fails. Free the result with `plugin_registry_destroy`.
@(private = "file", require_results)
build_c_abi_registry :: proc() -> Plugin_Registry {
	register_all :: proc(reg: ^mln_plugin_c.Plugin_Registrar) -> (err: mln_plugin.Error) {
		mln_plugin_c.plugin_registrar_register_expression(
			reg,
			mln_regex.regex_match_plugin_make(),
			&mln_regex.regex_match_plugin_type,
		) or_return
		mln_plugin_c.plugin_registrar_register_projection(
			reg,
			mln_projections.epsg3413_plugin_make(),
			&mln_projections.epsg3413_plugin_type,
		) or_return
		mln_plugin_c.plugin_registrar_register_layer(reg, mln_ngon.Ngon_Plugin{}, &mln_ngon.ngon_plugin_type) or_return
		mln_plugin_c.plugin_registrar_register_layer(
			reg,
			mln_location_puck.Location_Puck_Plugin{},
			&mln_location_puck.location_puck_plugin_type,
		) or_return
		return nil
	}

	// `host`, `config` and `out_diagnostic` hold to the `mln_plugin_entry_fn`
	// contract, which the library upholds.
	entry :: proc "c" (
		host: ^mln_plugin_abi.Plugin_Host,
		user_data: rawptr,
		config: mln_plugin_abi.Buffer_View,
		out_diagnostic: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = support.thread_context(support.process_allocator())
		return mln_plugin_c.run_native_entry(host, user_data, config, out_diagnostic, register_all)
	}

	ensure_ok :: proc(status: maplibre_native_c.mln_status, expression := #caller_expression(status)) {
		fmt.ensuref(status == .OK, "%s: %v", expression, status)
	}

	diag := maplibre_native_c.mln_diagnostic {
		size = size_of(maplibre_native_c.mln_diagnostic),
	}
	builder: maplibre_native_c.mln_registry_builder
	ensure_ok(maplibre_native_c._export_mln_registry_builder_create(true, &builder, &diag))

	module := maplibre_native_c.mln_plugin_module {
		size = u32(size_of(maplibre_native_c.mln_plugin_module)),
		kind = .ENTRY_POINT,
		data = {entry_point = {entry = maplibre_native_c.mln_plugin_entry_fn(entry), user_data = nil, config = {}}},
	}
	ensure_ok(maplibre_native_c._export_mln_registry_builder_load_plugin(builder, &module, &diag))

	reg_handle: maplibre_native_c.mln_registry
	ensure_ok(maplibre_native_c._export_mln_registry_builder_build(builder, &reg_handle, &diag))
	extracted, resolved := maplibre_native_c.extract_registry(u64(reg_handle))
	ensure(resolved, "extract C registry")
	// `extracted` retains the registry's entry.
	ensure_ok(maplibre_native_c._export_mln_handle_dispose(u64(builder), &diag))
	ensure_ok(maplibre_native_c._export_mln_handle_dispose(u64(reg_handle), &diag))
	return extracted
}

// Expression evaluation

@(private = "file")
EXPR_ROUNDS :: u64(16)

@(private = "file")
expression_in_process :: proc(bench: ^Bench) {
	plugin_reg := build_in_process_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_expression(bench, &plugin_reg)
}

@(private = "file")
expression_c_abi :: proc(bench: ^Bench) {
	plugin_reg := build_c_abi_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_expression(bench, &plugin_reg)
}

// Evaluates `org.maplibre.mlnrs.plugin.regex-match` over every `poi` and
// `transportation_name` feature in the densest street tile (`DENSE`).
@(private = "file")
run_expression :: proc(bench: ^Bench, plugin_reg: ^Plugin_Registry) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	reg := plugin_registry_registry(plugin_reg)
	defer support.arc_release(reg)
	bytes_ := tile_bytes(&fixtures, .Street, DENSE.id.z, DENSE.id.x, DENSE.id.y)
	data := tile_data(.Street, bytes_)
	support.arc_release(bytes_)
	defer mln_engine.tile_tile_data_destroy(&data)
	Env :: struct {
		features: []Decoded_Feature, // Owned.
		expr:     ^mln_style.Shared_Expr, // Strong.
		zoom:     f64,
	}
	pois := decoded_features(&data, "poi")
	names := decoded_features(&data, "transportation_name")
	env := Env {
		features = slice.concatenate([][]Decoded_Feature{pois, names}),
	}
	defer decoded_features_destroy(env.features)
	delete(pois, context.allocator)
	delete(names, context.allocator)
	ensure(len(env.features) > 0, "dense tile has poi/transportation_name features")

	expr_json := serde_json.json_array(
		"org.maplibre.mlnrs.plugin.regex-match",
		serde_json.json_array("coalesce", serde_json.json_array("get", "name"), ""),
		"^[A-Z][a-z]+\\s+(St|Ave|Blvd)$",
	)
	defer serde_json.value_destroy(&expr_json)
	parser := mln_style.parsing_context_make(reg.style.parser.functions)
	defer mln_style.parsing_context_destroy(&parser)
	value := mln_style.convertible_from_t(&expr_json)
	parsed: bool
	env.expr, parsed = mln_style.parsing_context_parse_expression(&parser, &value, nil)
	ensure(parsed, "regex-match expression parses")
	defer support.arc_release(env.expr)

	env.zoom = f64(DENSE.id.z)
	for _ in 0 ..< EXPR_ROUNDS {
		bench_measure(
			bench,
			proc(env: ^Env) {
				// What the evaluations leave in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				for &feature in env.features {
					cx := mln_style.Evaluation_Context {
						zoom    = env.zoom,
						feature = &feature.geometry_tile_feature,
					}
					result, err := mln_style.expr_evaluate_typed(&env.expr.expr, &cx)
					black_box(&result)
					black_box(&err)
					mln_style.expression_value_destroy(&result)
				}
			},
			&env,
		)
	}
	bench_per(bench, "evaluation", EXPR_ROUNDS * u64(len(env.features)))
}

// Projection coordinate batches

@(private = "file")
PROJ_BATCH_SIZE :: int(1024)
@(private = "file")
PROJ_ROUNDS :: u64(4)

@(private = "file")
projection_in_process :: proc(bench: ^Bench) {
	plugin_reg := build_in_process_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_projection(bench, &plugin_reg)
}

@(private = "file")
projection_c_abi :: proc(bench: ^Bench) {
	plugin_reg := build_c_abi_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_projection(bench, &plugin_reg)
}

// Runs forward + inverse batch conversion through `EPSG:3413` over all
// vertices of the Natural Earth countries GeoJSON fixture, chunked into
// 1,024-coordinate batches.
@(private = "file")
run_projection :: proc(bench: ^Bench, plugin_reg: ^Plugin_Registry) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	reg := plugin_registry_registry(plugin_reg)
	defer support.arc_release(reg)
	projection := mln_style.style_registry_projection(reg.style, mln_projections.EPSG_3413_NAME)
	ensure(projection != nil, "EPSG:3413 registered")

	raw := micro_read(&fixtures, "geojson/ne_10m_admin_0_countries.geojson")
	defer delete(raw)
	value, parse_err := serde_json.from_slice(raw[:])
	if parse_err != nil {
		fmt.panicf("countries GeoJSON parses: %s", serde_json.error_text(parse_err))
	}
	defer serde_json.value_destroy(&value)
	Env :: struct {
		mapping: mln_style.World_Mapping, // Borrowed: valid while the registry lives.
		coords:  [dynamic]mln_style.Crs_Lat_Lng, // Owned.
		world:   [][2]f64, // Owned.
		back:    []mln_style.Crs_Lat_Lng, // Owned.
	}
	env := Env {
		mapping = mln_style.map_projection_world(projection),
		coords  = make([dynamic]mln_style.Crs_Lat_Lng),
	}
	defer delete(env.coords)
	collect_geojson_coords(&value, &env.coords)
	ensure(len(env.coords) > 0, "countries GeoJSON has coordinates")

	env.world = make([][2]f64, PROJ_BATCH_SIZE)
	defer delete(env.world)
	env.back = make([]mln_style.Crs_Lat_Lng, PROJ_BATCH_SIZE)
	defer delete(env.back)
	slice.fill(env.back, mln_style.CRS_LAT_LNG_INVALID)

	for _ in 0 ..< PROJ_ROUNDS {
		bench_measure(
			bench,
			proc(env: ^Env) {
				// What the converter leaves in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				for start := 0; start < len(env.coords); start += PROJ_BATCH_SIZE {
					chunk := env.coords[start:min(start + PROJ_BATCH_SIZE, len(env.coords))]
					n := len(chunk)
					mln_style.world_mapping_world_from_lat_lngs(&env.mapping, chunk, env.world[:n])
					mln_style.world_mapping_lat_lngs_from_world(&env.mapping, env.world[:n], env.back[:n])
					black_box(raw_data(env.back[:n]))
				}
			},
			&env,
		)
	}
	bench_per(bench, "coordinate", PROJ_ROUNDS * u64(len(env.coords)))
}

// Appends the positions in the GeoJSON `value` to `out`. Borrows both.
@(private = "file")
collect_geojson_coords :: proc(value: ^serde_json.Value, out: ^[dynamic]mln_style.Crs_Lat_Lng) {
	#partial switch &v in value {
	case serde_json.Array:
		if len(v) >= 2 {
			lon, lon_ok := serde_json.value_as_f64(v[0])
			lat, lat_ok := serde_json.value_as_f64(v[1])
			if lon_ok && lat_ok {
				// Clamp into EPSG:3413's northern-hemisphere domain so every
				// point exercises both forward and inverse trig paths.
				append(
					out,
					mln_style.Crs_Lat_Lng {
						support.clamp_nan(abs(lat), 45.0, 89.5),
						support.clamp_nan(lon, -180.0, 180.0),
					},
				)
				return
			}
		}
		for &item in v {
			collect_geojson_coords(&item, out)
		}
	case serde_json.Object:
		for &member in v {
			collect_geojson_coords(&member.value, out)
		}
	case:
	}
}

// Geometry-tile plugin layout

@(private = "file")
layout_in_process :: proc(bench: ^Bench) {
	plugin_reg := build_in_process_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_layout(bench, &plugin_reg)
}

@(private = "file")
layout_c_abi :: proc(bench: ^Bench) {
	plugin_reg := build_c_abi_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_layout(bench, &plugin_reg)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
ngon_poi_layer :: proc(allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_object(
		{"id", "poi-ngon"},
		{"type", mln_ngon.LAYER_TYPE},
		{"source", "openmaptiles"},
		{"source-layer", "poi"},
		{
			"paint",
			serde_json.json_object(
				{
					"ngon-corners",
					serde_json.json_array(
						"match",
						serde_json.json_array("get", "class"),
						"restaurant",
						u64(6),
						"cafe",
						u64(5),
						u64(4),
					),
				},
				{
					"ngon-radius",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("coalesce", serde_json.json_array("get", "rank"), u64(10)),
						u64(1),
						u64(10),
						u64(50),
						u64(4),
					),
				},
				{
					"ngon-color",
					serde_json.json_array(
						"match",
						serde_json.json_array("get", "class"),
						"restaurant",
						"#e6550d",
						"cafe",
						"#3182bd",
						"#31a354",
					),
				},
				{"ngon-stroke-width", f64(1.5)},
				{"ngon-stroke-color", "#ffffff"},
			),
		},
	)
}

// Lays out the dense street tile's `poi` features using `org.maplibre.mlnrs.plugin.ngon`.
@(private = "file")
run_layout :: proc(bench: ^Bench, plugin_reg: ^Plugin_Registry) {
	when mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		reg := plugin_registry_registry(plugin_reg)
		defer support.arc_release(reg)
		style_json := micro_style_value(&fixtures, .Street)
		defer serde_json.value_destroy(&style_json)
		micro_set(&style_json, "layers", serde_json.json_array(ngon_poi_layer()))
		json_ := serde_json.to_string(style_json)
		style, style_err := mln_style.style_from_json(reg.style, json_)
		delete(json_)
		micro_expect(style_err, "ngon style parses")
		defer mln_style.style_destroy(&style)

		Env :: struct {
			bytes: ^mln_wire.Shared_Bytes, // Strong.
			job:   mln_engine.Tile_Layout, // Owned.
		}
		z, x, y := DENSE.id.z, DENSE.id.x, DENSE.id.y
		env := Env {
			bytes = tile_bytes(&fixtures, .Street, z, x, y),
		}
		defer support.arc_release(env.bytes)
		data := tile_data(.Street, env.bytes)
		job_err: mln_style.Error
		env.job, job_err = mln_engine.tile_layout_overscaled(
			reg,
			&style,
			"openmaptiles",
			proc(type_name: string) -> bool {return type_name == mln_ngon.LAYER_TYPE},
			z,
			x,
			y,
			z,
			&data,
			micro_load,
			&fixtures,
		)
		mln_engine.tile_tile_data_destroy(&data)
		micro_expect(job_err, "ngon tile layout job builds")
		defer mln_engine.tile_layout_destroy(&env.job)

		Result :: struct {
			value: mln_engine.Laid_Out,
			err:   mln_style.Error,
		}
		for _ in 0 ..< DENSE.repeats {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			laid := bench_measure(bench, proc(env: ^Env) -> (result: Result) {
					result.value, result.err = mln_engine.tile_layout_run(&env.job, tile_data(.Street, env.bytes))
					return
				}, &env)
			micro_expect(laid.err, "ngon tile lays out")
			mln_engine.laid_out_destroy(black_box(&laid.value))
		}
		bench_per(bench, "tile", DENSE.repeats)
	}
}

// Plugin layer frame drawing

@(private = "file")
DRAW_FRAMES :: int(30)

@(private = "file")
draw_in_process :: proc(bench: ^Bench) {
	plugin_reg := build_in_process_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_draw(bench, &plugin_reg)
}

@(private = "file")
draw_c_abi :: proc(bench: ^Bench) {
	plugin_reg := build_c_abi_registry()
	defer plugin_registry_destroy(&plugin_reg)
	run_draw(bench, &plugin_reg)
}

// Draws `org.maplibre.mlnrs.plugin.ngon` (tiled geometry plugin) and
// `org.maplibre.mlnrs.plugin.location-puck` (frame plugin) over San Francisco's densest
// tile at zoom 14 for `DRAW_FRAMES` settled frames.
@(private = "file")
run_draw :: proc(bench: ^Bench, plugin_reg: ^Plugin_Registry) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		center := mln_bench_workload.tile_center(14, 2621, 6332)
		style_json := micro_style_value(&fixtures, .Street)
		defer serde_json.value_destroy(&style_json)
		micro_set(
			&style_json,
			"layers",
			serde_json.json_array(
				ngon_poi_layer(),
				serde_json.json_object(
					{"id", "puck"},
					{"type", mln_location_puck.LAYER_TYPE},
					{
						"paint",
						serde_json.json_object(
							{
								"puck-position",
								serde_json.json_array(
									serde_json.value_from_f64(center.lon),
									serde_json.value_from_f64(center.lat),
								),
							},
							{"puck-bearing", u64(35)},
							{"puck-bearing-visible", true},
							{"puck-accuracy-radius", u64(80)},
						),
					},
				),
			),
		)
		camera := mln_engine.Camera_Options {
			center  = center,
			zoom    = 14.0,
			pitch   = 0.0,
			bearing = 0.0,
		}

		json_ := serde_json.to_string(style_json)
		map_ := headless_map_open_with_registry(
			bench,
			&fixtures,
			mln_bench_workload.VIEW,
			.Continuous,
			json_,
			&camera,
			plugin_registry_registry(plugin_reg),
		)
		defer headless_map_destroy(&map_)
		delete(json_)
		headless_map_settle(&map_)
		work := headless_map_background_work(&map_)
		pipeline := headless_map_pipeline_statistics(&map_)
		for _ in 0 ..< DRAW_FRAMES {
			bench_measure(bench, proc(map_: ^Headless_Map) {
					headless_map_draw_frame(map_)
					headless_map_wait_for_workers(map_)
				}, &map_)
		}
		bench_per_part(bench, "frame")
		bench_count(bench, "background_work", headless_map_background_work(&map_) - work)
		headless_map_count_pipeline(&map_, bench, pipeline)
		bench_bytes(bench, "gpu_buffers", headless_map_gpu_buffer_bytes(&map_))
		if path, ok := bench.image.?; ok {
			headless_map_save_image(&map_, path)
		}
	}
}
