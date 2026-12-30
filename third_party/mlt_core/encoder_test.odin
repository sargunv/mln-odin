#+test
package mln_third_party_mlt_core

// Whole layers round-trip, and encode as mlt-core encodes them
// (testdata/encoder05_README.md).

import "base:runtime"
import "core:crypto/hash"
import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"

import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// Like `explicit_encoder_all` but use `str_enc` for string property columns.
//
// The result owns its captures; the `Encoder` it is given frees them.
@(private = "file")
explicit_encoder_all_with_str :: proc(
	enc: Int_Encoder,
	str_enc: Str_Encoding,
	allocator := context.allocator,
) -> Explicit_Encoder {
	explicit := explicit_encoder_all(enc, allocator)
	explicit.get_str_encoding = support.closure_create(
		str_enc,
		proc(env: rawptr, name: string) -> Str_Encoding {return (^Str_Encoding)(env)^},
		allocator = allocator,
	)
	return explicit
}

// Use `id_enc` for the ID stream; `varint` for all other streams.
//
// Useful for tests that need to pin the exact ID encoding without caring about
// geometry or property streams.
//
// The result owns its captures; the `Encoder` it is given frees them.
@(private)
explicit_encoder_for_id :: proc(id_enc: Int_Encoder, allocator := context.allocator) -> Explicit_Encoder {
	explicit := explicit_encoder_all(INT_ENCODER_VARINT, allocator)
	support.closure_destroy(&explicit.get_int_encoder)
	explicit.get_int_encoder = support.closure_create(id_enc, proc(env: rawptr, ctx: ^Stream_Ctx) -> Int_Encoder {
			return (^Int_Encoder)(env)^ if ctx.kind == .Id else INT_ENCODER_VARINT
		}, allocator = allocator)
	return explicit
}

@(private = "file")
stage_tile :: proc(
	t: ^testing.T,
	tile: ^Tile_Layer,
	sort_: Sort_Strategy,
	allow_shared_dict: bool,
	tessellate: bool,
	loc := #caller_location,
) -> Staged_Layer {
	analysis, err := tile_layer_analyze(tile, allow_shared_dict)
	defer layer_stats_destroy(&analysis)
	if !testing.expectf(t, err == nil, "analyze tile: %v", err, loc = loc) {
		testing.fail_now(t, "analyze tile", loc)
	}
	params := curve_params(tile)
	return staged_layer_from_tile(tile, sort_, &analysis, tessellate, params)
}

// The rows of the tile's only layer, each column's nulls typed as the column is, a
// shared dictionary's children as string columns. Everything is in the context
// allocator, an arena.
@(private)
layer_bytes_into_tile :: proc(t: ^testing.T, bytes_: []u8, loc := #caller_location) -> Tile_Layer {
	add_scalar :: proc(
		names: ^[dynamic]string,
		columns: ^[dynamic][]Prop_Value,
		column: ^Parsed_Scalar($T),
		n: int,
		$V: typeid,
	) {
		values := make([]Prop_Value, n)
		dense := present_values_materialize(&column.presence)
		for value, i in dense {
			values[i] = V(value)
		}
		append(names, strings.clone(column.name))
		append(columns, values)
	}

	layer := decode_one_layer(t, bytes_, loc)
	n := len(layer.geometry.vector_types)
	names := make([dynamic]string)
	columns := make([dynamic][]Prop_Value)
	for &property in layer.properties {
		switch &p in property {
		case Parsed_Scalar(bool):
			add_scalar(&names, &columns, &p, n, Prop_Value_Bool)
		case Parsed_Scalar(i8):
			add_scalar(&names, &columns, &p, n, Prop_Value_I8)
		case Parsed_Scalar(u8):
			add_scalar(&names, &columns, &p, n, Prop_Value_U8)
		case Parsed_Scalar(i32):
			add_scalar(&names, &columns, &p, n, Prop_Value_I32)
		case Parsed_Scalar(u32):
			add_scalar(&names, &columns, &p, n, Prop_Value_U32)
		case Parsed_Scalar(i64):
			add_scalar(&names, &columns, &p, n, Prop_Value_I64)
		case Parsed_Scalar(u64):
			add_scalar(&names, &columns, &p, n, Prop_Value_U64)
		case Parsed_Scalar(f32):
			add_scalar(&names, &columns, &p, n, Prop_Value_F32)
		case Parsed_Scalar(f64):
			add_scalar(&names, &columns, &p, n, Prop_Value_F64)
		case Parsed_Strings:
			values := make([]Prop_Value, n)
			for value, i in parsed_strings_materialize(&p) {
				values[i] = Prop_Value_Str(value)
			}
			append(&names, strings.clone(p.name))
			append(&columns, values)
		case Parsed_Shared_Dict:
			for &item in p.items {
				values := make([]Prop_Value, n)
				for i in 0 ..< len(item.codes) {
					value := Prop_Value_Str(nil)
					if text, ok := parsed_shared_dict_item_get(&item, &p, i); ok {
						value = text
					}
					values[i] = value
				}
				append(&names, strings.concatenate({p.prefix, item.suffix}))
				append(&columns, values)
			}
		}
	}

	ids: []Maybe(u64)
	if id := parsed_layer01_id(&layer); id != nil {
		ids = present_values_materialize(&id^)
	}
	features := make([dynamic]Tile_Feature, 0, n)
	for i in 0 ..< n {
		geometry, geometry_err := geometry_values_to_geojson(&layer.geometry, i)
		if geometry_err != nil {
			testing.fail_now(t, fmt.tprintf("feature %d: %v", i, geometry_err), loc)
		}
		properties := make([dynamic]Prop_Value, 0, len(columns))
		for column in columns {
			append(&properties, column[i])
		}
		append(
			&features,
			Tile_Feature {
				id = ids[i] if ids != nil else nil,
				geometry = geometry,
				properties = properties,
				allocator = context.allocator,
			},
		)
	}
	tile, tile_err := tile_layer_from_parts(layer.name, u32(layer.extent), names, features)
	if tile_err != nil {
		testing.fail_now(t, fmt.tprintf("into_tile: %v", tile_err), loc)
	}
	return tile
}

// The only layer of a tile, decoded, in the context allocator.
@(private = "file")
decode_one_layer :: proc(t: ^testing.T, bytes_: []u8, loc := #caller_location) -> Parsed_Layer01 {
	p := parser_default()
	layers, parse_err := parser_parse_layers(&p, bytes_)
	if parse_err != nil || len(layers) != 1 {
		testing.fail_now(t, fmt.tprintf("parse: %d layers, %v", len(layers), parse_err), loc)
	}
	d := decoder_default()
	parsed, decode_err := layer_decode_all(layers[0], &d)
	if decode_err != nil {
		testing.fail_now(t, fmt.tprintf("decode: %v", decode_err), loc)
	}
	layer, ok := parsed.(Parsed_Layer01)
	if !ok {
		testing.fail_now(t, "expected a v1 layer", loc)
	}
	return layer
}

// ---------------------------------------------------------------------------
// Invariants of layers.

@(test)
port__encoder__tests__invariant_tests__tile_layer_constructor_rejects_empty_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := tile_layer_make("", 4096)
	_, ok := err.(Mlt_Error_Missing_Layer_Name)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__encoder__tests__invariant_tests__staged_layer_constructor_rejects_empty_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := staged_layer_make("", 4096, Staged_Id_None{}, {}, make([dynamic]Staged_Property))
	_, ok := err.(Mlt_Error_Missing_Layer_Name)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__encoder__tests__invariant_tests__staged_layer_constructor_rejects_zero_extent :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := staged_layer_make("layer", 0, Staged_Id_None{}, {}, make([dynamic]Staged_Property))
	extent, ok := err.(Mlt_Error_Invalid_Extent)
	testing.expectf(t, ok && extent == 0, "%v", err)
}

@(test)
port__encoder__tests__invariant_tests__staged_layer_constructor_rejects_duplicate_property_names :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	props := make([dynamic]Staged_Property)
	append(&props, staged_property_opt_u32("dup", {}))
	append(&props, staged_property_opt_u32("dup", {}))
	_, err := staged_layer_make("layer", 4096, Staged_Id_None{}, {}, props)
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	testing.expect_value(
		t,
		strings.to_string(b),
		"duplicate column name dup: the property column repeats the property column",
	)
}

// ---------------------------------------------------------------------------
// The codecs pool, and the prices of streams.

@(test)
port__encoder__optimizer__codecs_return_to_the_threads_pool :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Whatever an earlier test left on this thread.
	support.run_thread_destructors()
	defer support.run_thread_destructors()

	first := pooled_codecs_take()
	append(&pooled_codecs_get(&first).logical.u32_tmp, 7)
	first_scratch := raw_data(pooled_codecs_get(&first).logical.u32_tmp)
	testing.expect(t, codecs_pool()^ == nil, "borrowed")

	// A second borrow makes codecs of its own.
	second := pooled_codecs_take()
	append(&pooled_codecs_get(&second).logical.u32_tmp, 8)
	second_scratch := raw_data(pooled_codecs_get(&second).logical.u32_tmp)
	testing.expect(t, first_scratch != second_scratch)

	pooled_codecs_destroy(&first)
	pooled_codecs_destroy(&first)
	testing.expect(t, codecs_pool()^ != nil, "returned")
	reused := pooled_codecs_take()
	testing.expect_value(t, raw_data(pooled_codecs_get(&reused).logical.u32_tmp), first_scratch)
	pooled_codecs_destroy(&reused)

	// The pool keeps the codecs returned last.
	pooled_codecs_destroy(&second)
	reused = pooled_codecs_take()
	testing.expect_value(t, raw_data(pooled_codecs_get(&reused).logical.u32_tmp), second_scratch)

	// Codecs that grew past the limit are freed instead.
	reserve(&pooled_codecs_get(&reused).logical.u8_tmp, POOLED_CODECS_MAX_BYTES + 1)
	pooled_codecs_destroy(&reused)
	testing.expect(t, codecs_pool()^ == nil, "too large to keep")

	zero: Pooled_Codecs
	pooled_codecs_destroy(&zero)
	testing.expect(t, codecs_pool()^ == nil)

	// Encoding a layer leaves its codecs in the pool, which the thread's end empties.
	writer, writer_err := layer_writer_make("l", 4096)
	defer layer_writer_destroy(&writer)
	testing.expect_value(t, writer_err, nil)
	feature := layer_writer_feature(&writer, .Point)
	defer feature_writer_destroy(&feature)
	testing.expect_value(t, feature_writer_points(&feature, {{1, 2}}), nil)
	testing.expect_value(t, feature_writer_finish(&feature), nil)
	bytes_, encode_err := layer_writer_encode(&writer, native(.Cellular4_G))
	defer delete(bytes_)
	testing.expect_value(t, encode_err, nil)
	testing.expect(t, codecs_pool()^ != nil, "kept for the next layer")
	support.run_thread_destructors()
	testing.expect(t, codecs_pool()^ == nil, "freed with the thread")
}

@(test)
port__encoder__cost__prices_follow_the_fitted_costs :: proc(t: ^testing.T) {
	testkit.begin(t)
	cfg := encoder_config_from_profile(Profile_Native(.Cellular4_G))
	per_byte := [Network]time.Duration {
		.Offline     = 0,
		.Cellular3_G = 2000,
		.Cellular4_G = 200,
		.Cellular5_G = 20,
	}
	for expected, network in per_byte {
		testing.expect_value(t, client_cost_make(.Native, network, cfg).per_byte, expected)
		testing.expect_value(t, client_cost_make(.Gl_Js, network, cfg).per_byte, expected)
	}
	native := client_cost_make(.Native, .Cellular4_G, cfg)
	gl_js := client_cost_make(.Gl_Js, .Cellular4_G, cfg)

	values: Geometry_Values
	defer geometry_values_destroy(&values)
	testing.expect_value(t, client_cost_price(native, &values).work, 143)
	testing.expect_value(t, client_cost_price(gl_js, &values).work, 263)
	values.index_buffer = make([dynamic]u32, 300 * 3)
	// (14_300 + 398 * 300) / 100
	testing.expect_value(t, client_cost_price(native, &values).work, 1337)
	// (26_300 + 5_280 * 200 + 1_220 * 100) / 100
	testing.expect_value(t, client_cost_price(gl_js, &values).work, 12_043)

	// One closed square with one closed triangular hole: n = 9, holes = 1.
	square := Earcut {
		polygons      = 1,
		vertices      = 9,
		quadratic     = 81,
		hole_vertices = 9,
	}
	// (13_500 + 204 * 81 + 690 * 9 - 1_570 * 9) / 100
	price := client_cost_price(native, &square)
	testing.expect_value(t, price.work, 221)
	// (12_600 + 346 * 81 + 2_220 * 9 + 360 * 9) / 100
	testing.expect_value(t, client_cost_price(gl_js, &square).work, 638)

	at := price_at(price, 100)
	testing.expect_value(t, at, Cost{time = 100 * 200 + 221, bytes = 100})
	testing.expect_value(t, cost_cmp(at, at), slice.Ordering.Equal)
	testing.expect_value(t, cost_cmp(at, price_at(price, 101)), slice.Ordering.Less)
	testing.expect_value(t, cost_cmp(price_at(price, 101), at), slice.Ordering.Greater)
	// Bytes break a tie in time.
	testing.expect_value(t, cost_cmp({time = 5, bytes = 1}, {time = 5, bytes = 2}), slice.Ordering.Less)
	testing.expect_value(t, cost_cmp({time = 4, bytes = 2}, {time = 5, bytes = 1}), slice.Ordering.Less)
}

@(test)
port__encoder__cost__earcut_sums_a_layers_polygons :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	long := make([dynamic][2]i32)
	for i in 0 ..< i32(99) {
		append(&long, [2]i32{i, i * i})
	}
	square := [][2]i32{{0, 0}, {9, 0}, {9, 9}, {0, 9}}
	hole := [][2]i32{{1, 1}, {2, 1}, {2, 2}}
	layer := layer_of(
		t,
		"l",
		{
			wkt_point(0, 0),
			wkt_line_string({{0, 0}, {1, 1}}),
			wkt_polygon({square, hole}),
			wkt_multi_polygon({{long[:]}, {square}}),
		},
	)
	// n = 9 with one hole, 100 and 5.
	expected := Earcut {
		polygons      = 3,
		vertices      = 9 + 100 + 5,
		quadratic     = 9 * 9 + 100 * 80 + 5 * 5,
		hole_vertices = 9,
	}
	testing.expect_value(t, earcut_of(&layer), expected)
	writer := write(t, &layer)
	testing.expect_value(t, earcut_of(&writer), expected)
	testing.expect(t, !earcut_is_empty(expected))

	lines := layer_of(t, "l", {wkt_line_string({{0, 0}, {1, 1}})})
	testing.expect(t, earcut_is_empty(earcut_of(&lines)))
}

// ---------------------------------------------------------------------------
// Automatic tessellation.

// A layer of `geoms`, which it takes. In the context allocator, an arena.
@(private = "file")
layer_of :: proc(
	t: ^testing.T,
	name: string,
	geoms: []geo_types.Geometry(i32),
	loc := #caller_location,
) -> Tile_Layer {
	builder, builder_err := tile_layer_builder(name, 4096)
	testing.expectf(t, builder_err == nil, "%v", builder_err, loc = loc)
	for geom in geoms {
		feature := tile_layer_builder_feature(&builder, geom)
		err := tile_feature_builder_finish(&feature)
		testing.expectf(t, err == nil, "%v", err, loc = loc)
	}
	return tile_layer_builder_finish(&builder)
}

@(private = "file")
building :: proc(i: i32) -> geo_types.Polygon(i32) {
	x, y := (i % 32) * 100, (i / 32) * 100
	return wkt_polygon_of({{{x, y}, {x + 40, y}, {x + 40, y + 30}, {x, y + 30}, {x, y}}})
}

@(private = "file")
buildings :: proc(count: i32) -> []geo_types.Geometry(i32) {
	out := make([]geo_types.Geometry(i32), count)
	for i in 0 ..< count {
		out[i] = building(i)
	}
	return out
}

@(private = "file")
circle :: proc(cx: f64, cy: f64, r: f64, vertices: int, clockwise: bool) -> geo_types.Line_String(i32) {
	coords := make([dynamic][2]i32, 0, vertices + 1)
	for i in 0 ..< vertices {
		a := f64(math.TAU) * f64(i) / f64(vertices)
		a = -a if clockwise else a
		coord := [2]i32 {
			support.saturating_cast(i32, math.round(cx + r * math.cos(a))),
			support.saturating_cast(i32, math.round(cy + r * math.sin(a))),
		}
		// Without repeats in a row.
		if len(coords) == 0 || coords[len(coords) - 1] != coord {
			append(&coords, coord)
		}
	}
	ring := geo_types.Line_String(i32){coords}
	geo_types.line_string_close(&ring)
	return ring
}

@(private = "file")
lake_with_islands :: proc() -> geo_types.Geometry(i32) {
	islands := make([dynamic]geo_types.Line_String(i32))
	for i in 0 ..< 4 {
		append(&islands, circle(1200.0 + 600.0 * f64(i), 2048.0, 200.0, 120, true))
	}
	shore := circle(2048.0, 2048.0, 1900.0, 600, false)
	return geo_types.polygon_make(shore, islands)
}

@(private = "file")
roads :: proc() -> []geo_types.Geometry(i32) {
	out := make([]geo_types.Geometry(i32), 50)
	for i in 0 ..< i32(50) {
		out[i] = wkt_line_string({{i, 0}, {i * 3, 400}, {i * 7, 900}})
	}
	return out
}

@(private = "file")
one_of_each_geometry_type :: proc() -> []geo_types.Geometry(i32) {
	out := make([]geo_types.Geometry(i32), 6)
	out[0] = wkt_point(1, 2)
	out[1] = wkt_multi_point({{1, 1}, {2, 2}})
	out[2] = wkt_line_string({{0, 0}, {5, 5}, {9, 0}})
	out[3] = wkt_multi_line_string({{{0, 0}, {1, 1}}, {{2, 2}, {3, 9}}})
	out[4] = building(0)
	polygons := make([dynamic]geo_types.Polygon(i32))
	append(&polygons, building(1), building(2))
	out[5] = geo_types.Multi_Polygon(i32){polygons}
	return out
}

@(private = "file")
native :: proc(network: Network) -> Encoder_Config {
	return encoder_config_from_profile(Profile_Native(network))
}

// In the context allocator.
@(private = "file")
encoded :: proc(t: ^testing.T, layer: ^Tile_Layer, cfg: Encoder_Config, loc := #caller_location) -> []u8 {
	bytes_, err := tile_layer_encode(layer, cfg)
	testing.expectf(t, err == nil, "encode: %v", err, loc = loc)
	return bytes_[:]
}

// Whether `layer` encodes the same under both configurations.
@(private = "file")
encodes_equal :: proc(t: ^testing.T, layer: ^Tile_Layer, a, b: Encoder_Config, loc := #caller_location) -> bool {
	return slice.equal(encoded(t, layer, a, loc), encoded(t, layer, b, loc))
}

@(test)
port__tessellation_auto__tessellating_buildings_changes_their_encoding__wire_1_WireVersion__V01 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(t, "buildings", buildings(200))
	base := native(.Cellular4_G)

	without_triangles := encoder_config_with_tessellation(base, Tessellation_Off{})
	with_triangles := encoder_config_with_tessellation(base, Tessellation_Always{})

	testing.expect(t, !encodes_equal(t, &layer, without_triangles, with_triangles))
}

@(test)
port__tessellation_auto__buildings_store_no_triangles_on_4g__wire_1_WireVersion__V01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(t, "buildings", buildings(200))
	without_triangles := encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Off{})
	testing.expect(t, encodes_equal(t, &layer, native(.Cellular4_G), without_triangles))
}

@(test)
port__tessellation_auto__buildings_store_triangles_offline__wire_1_WireVersion__V01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(t, "buildings", buildings(200))
	with_triangles := encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Always{})
	testing.expect(t, encodes_equal(t, &layer, native(.Offline), with_triangles))
}

@(test)
port__tessellation_auto__buildings_store_triangles_on_5g__wire_1_WireVersion__V01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(t, "buildings", buildings(200))
	with_triangles := encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Always{})
	testing.expect(t, encodes_equal(t, &layer, native(.Cellular5_G), with_triangles))
}

@(test)
port__tessellation_auto__a_lake_with_islands_stores_no_triangles_on_3g__wire_1_WireVersion__V01 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(t, "water", {lake_with_islands()})
	without_triangles := encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Off{})
	testing.expect(t, encodes_equal(t, &layer, native(.Cellular3_G), without_triangles))
}

@(test)
port__tessellation_auto__a_lake_among_every_geometry_type_stores_no_triangles_on_3g :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(
		t,
		"mixed",
		slice.concatenate(
			[][]geo_types.Geometry(i32) {
				one_of_each_geometry_type(),
				{lake_with_islands()},
				one_of_each_geometry_type(),
			},
		),
	)
	without_triangles := encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Off{})
	testing.expect(t, encodes_equal(t, &layer, native(.Cellular3_G), without_triangles))
}

@(test)
port__tessellation_auto__roads_store_no_triangles_even_offline__wire_1_WireVersion__V01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_of(t, "roads", roads())
	without_triangles := encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Off{})
	testing.expect(t, encodes_equal(t, &layer, native(.Offline), without_triangles))
}

@(private = "file")
lake_and_buildings :: proc(t: ^testing.T) -> Tile_Layer {
	return layer_of(
		t,
		"landcover",
		slice.concatenate([][]geo_types.Geometry(i32){{lake_with_islands()}, buildings(50)}),
	)
}

@(private = "file")
hilbert_and_id_sorted :: proc(cfg: Encoder_Config) -> Encoder_Config {
	return encoder_config_with_id_sort(encoder_config_with_spatial_hilbert_sort(cfg, true), true)
}

@(test)
port__tessellation_auto__sorted_trials_store_no_triangles_when_the_source_order_on_3g_does_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := lake_and_buildings(t)
	auto := hilbert_and_id_sorted(native(.Cellular3_G))
	without_triangles := encoder_config_with_tessellation(auto, Tessellation_Off{})
	testing.expect(t, encodes_equal(t, &layer, auto, without_triangles))
}

@(test)
port__tessellation_auto__sorted_trials_store_triangles_when_the_source_order_offline_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := lake_and_buildings(t)
	auto := hilbert_and_id_sorted(native(.Offline))
	with_triangles := encoder_config_with_tessellation(auto, Tessellation_Always{})
	testing.expect(t, encodes_equal(t, &layer, auto, with_triangles))
}

@(private = "file")
the_network_changes_nothing_without_tessellation :: proc(t: ^testing.T, network: Network) {
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := lake_and_buildings(t)
	on_network := hilbert_and_id_sorted(encoder_config_with_tessellation(native(network), Tessellation_Off{}))
	on_4g := hilbert_and_id_sorted(encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Off{}))
	testing.expect(t, encodes_equal(t, &layer, on_network, on_4g))
}

@(test)
port__tessellation_auto__the_network_changes_nothing_without_tessellation__network_1_Network__Offline :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_network_changes_nothing_without_tessellation(t, .Offline)
}

@(test)
port__tessellation_auto__the_network_changes_nothing_without_tessellation__network_2_Network__Cellular3G :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_network_changes_nothing_without_tessellation(t, .Cellular3_G)
}

@(test)
port__tessellation_auto__the_network_changes_nothing_without_tessellation__network_3_Network__Cellular5G :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_network_changes_nothing_without_tessellation(t, .Cellular5_G)
}

// ---------------------------------------------------------------------------
// Vertex sort reorders the vertices inside each feature so it starts near where the previous one ended.

@(private = "file")
round_trip :: proc(
	t: ^testing.T,
	geometries: []geo_types.Geometry(i32),
	cfg: Encoder_Config,
	loc := #caller_location,
) -> []geo_types.Geometry(i32) {
	layer := layer_of(t, "l", geometries, loc)
	decoded := layer_bytes_into_tile(t, encoded(t, &layer, cfg, loc), loc)
	out := make([]geo_types.Geometry(i32), len(decoded.features))
	for &f, i in decoded.features {
		out[i] = f.geometry
	}
	return out
}

@(private = "file")
greedy_chain :: proc(start: [2]i32, points: [][2]i32) -> [][2]i32 {
	distance_ :: proc(a, b: [2]i32) -> i64 {
		return abs(i64(a[0]) - i64(b[0])) + abs(i64(a[1]) - i64(b[1]))
	}
	left := slice.clone_to_dynamic(points)
	at := start
	chain := make([dynamic][2]i32, 0, len(points))
	for len(left) != 0 {
		next := 0
		for p, i in left {
			if distance_(at, p) < distance_(at, left[next]) {
				next = i
			}
		}
		at = left[next]
		ordered_remove(&left, next)
		append(&chain, at)
	}
	return chain[:]
}

@(private = "file")
vertex_sorted :: proc() -> Encoder_Config {
	return encoder_config_with_vertex_sort(
		encoder_config_with_tessellation(native(.Cellular4_G), Tessellation_Off{}),
		true,
	)
}

@(private = "file")
expect_geometry :: proc(t: ^testing.T, got, want: geo_types.Geometry(i32), loc := #caller_location) {
	got, want := got, want
	testing.expectf(t, geo_types.geometry_equal(&got, &want), "got %v, want %v", got, want, loc = loc)
}

// `round_trip(geometries, vertex_sorted)`'s feature `index` is `want`.
@(private = "file")
expect_vertex_sorted :: proc(
	t: ^testing.T,
	geometries: []geo_types.Geometry(i32),
	index: int,
	want: geo_types.Geometry(i32),
	loc := #caller_location,
) {
	decoded := round_trip(t, geometries, vertex_sorted(), loc)
	expect_geometry(t, decoded[index], want, loc)
}

@(test)
port__vertex_sort__a_ring_starts_at_its_vertex_nearest_the_previous_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_point(90, 10), wkt_polygon({{{0, 0}, {100, 0}, {100, 100}, {0, 100}}})},
		1,
		wkt_polygon({{{100, 0}, {100, 100}, {0, 100}, {0, 0}, {100, 0}}}),
	)
}

@(test)
port__vertex_sort__a_clockwise_ring_is_wound_before_it_is_rotated :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_point(90, 10), wkt_polygon({{{0, 0}, {0, 100}, {100, 100}, {100, 0}}})},
		1,
		wkt_polygon({{{100, 0}, {100, 100}, {0, 100}, {0, 0}, {100, 0}}}),
	)
}

@(test)
port__vertex_sort__a_hole_starts_near_the_end_of_its_exterior :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{
			wkt_point(5, 95),
			wkt_polygon({{{0, 0}, {100, 0}, {100, 100}, {0, 100}}, {{10, 10}, {10, 20}, {20, 20}, {20, 10}}}),
		},
		1,
		wkt_polygon(
			{{{0, 100}, {0, 0}, {100, 0}, {100, 100}, {0, 100}}, {{20, 20}, {20, 10}, {10, 10}, {10, 20}, {20, 20}}},
		),
	)
}

@(test)
port__vertex_sort__the_first_feature_starts_near_the_origin :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_polygon({{{100, 100}, {0, 100}, {0, 0}, {100, 0}}})},
		0,
		wkt_polygon({{{0, 0}, {100, 0}, {100, 100}, {0, 100}, {0, 0}}}),
	)
}

@(test)
port__vertex_sort__each_polygon_of_a_multi_polygon_starts_near_the_one_before :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{
			wkt_point(0, 0),
			wkt_multi_polygon({{{{10, 0}, {20, 0}, {20, 10}, {10, 10}}}, {{{30, 30}, {40, 30}, {40, 40}, {30, 40}}}}),
		},
		1,
		wkt_multi_polygon(
			{{{{10, 0}, {20, 0}, {20, 10}, {10, 10}, {10, 0}}}, {{{30, 30}, {40, 30}, {40, 40}, {30, 40}, {30, 30}}}},
		),
	)
}

@(test)
port__vertex_sort__a_tessellated_ring_is_rotated_like_an_untessellated_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geometries :: proc() -> []geo_types.Geometry(i32) {
		out := make([]geo_types.Geometry(i32), 2)
		out[0] = wkt_point(90, 10)
		out[1] = wkt_polygon({{{0, 0}, {100, 0}, {100, 100}, {0, 100}}})
		return out
	}
	tessellated := encoder_config_with_tessellation(vertex_sorted(), Tessellation_Always{})
	with_triangles := round_trip(t, geometries(), tessellated)
	without := round_trip(t, geometries(), vertex_sorted())
	testing.expect_value(t, len(with_triangles), len(without))
	for g, i in with_triangles {
		expect_geometry(t, g, without[i])
	}
}

@(test)
port__vertex_sort__a_line_is_reversed_when_its_end_is_nearer_the_previous_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_point(0, 0), wkt_line_string({{100, 100}, {50, 60}, {10, 10}})},
		1,
		wkt_line_string({{10, 10}, {50, 60}, {100, 100}}),
	)
}

@(test)
port__vertex_sort__a_line_with_both_ends_equally_near_keeps_its_direction :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_point(50, 0), wkt_line_string({{0, 0}, {100, 0}})},
		1,
		wkt_line_string({{0, 0}, {100, 0}}),
	)
}

@(test)
port__vertex_sort__each_part_of_a_multi_line_string_is_reversed_on_its_own_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{
			wkt_point(0, 0),
			wkt_multi_line_string({{{50, 50}, {10, 10}}, {{60, 60}, {100, 100}}, {{500, 500}, {110, 110}}}),
		},
		1,
		wkt_multi_line_string({{{10, 10}, {50, 50}}, {{60, 60}, {100, 100}}, {{110, 110}, {500, 500}}}),
	)
}

@(test)
port__vertex_sort__a_multi_point_walks_to_the_nearest_unvisited_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_point(0, 0), wkt_multi_point({{30, 0}, {10, 0}, {5, 40}, {20, 0}})},
		1,
		wkt_multi_point({{10, 0}, {20, 0}, {30, 0}, {5, 40}}),
	)
}

@(test)
port__vertex_sort__equally_near_points_keep_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	decoded := round_trip(
		t,
		{wkt_point(0, 0), wkt_multi_point({{10, 0}, {0, 10}}), wkt_multi_point({{0, 10}, {10, 0}})},
		vertex_sorted(),
	)
	testing.expect_value(t, len(decoded), 3)
	expect_geometry(t, decoded[1], wkt_multi_point({{10, 0}, {0, 10}}))
	expect_geometry(t, decoded[2], wkt_multi_point({{0, 10}, {10, 0}}))
}

@(test)
port__vertex_sort__without_vertex_sort_every_vertex_keeps_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	source_order := encoder_config_with_vertex_sort(vertex_sorted(), false)
	geometries := [?]geo_types.Geometry(i32) {
		wkt_point(90, 10),
		wkt_polygon({{{0, 0}, {100, 0}, {100, 100}, {0, 100}, {0, 0}}}),
		wkt_line_string({{100, 100}, {10, 10}}),
		wkt_multi_point({{30, 0}, {10, 0}}),
	}
	decoded := round_trip(t, geometries[:], source_order)
	testing.expect_value(t, len(decoded), len(geometries))
	for g, i in decoded {
		expect_geometry(t, g, geometries[i])
	}
}

@(test)
port__vertex_sort__a_multi_point_follows_the_greedy_nearest_neighbour_chain :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		draw :: proc() -> i32 {
			return i32(rand.int_range(-10_000, 10_000))
		}
		start := [2]i32{draw(), draw()}
		points := make([][2]i32, rand.int_range(1, 400))
		spread := u32(rand.int_max(14))
		for &p in points {
			p = {draw() >> spread, draw() >> spread}
		}
		expect_vertex_sorted(
			t,
			{wkt_point(start[0], start[1]), wkt_multi_point(points)},
			1,
			wkt_multi_point(greedy_chain(start, points)),
		)
	})
}

@(private = "file")
PROPTEST_CASES :: 256

@(test)
port__vertex_sort__a_large_multi_point_follows_the_greedy_nearest_neighbour_chain :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	next :: proc(seed: ^u32) -> i32 {
		seed^ ~= seed^ << 13
		seed^ ~= seed^ >> 17
		seed^ ~= seed^ << 5
		return i32(seed^ % 4096)
	}
	seed := u32(0x2545_f491)
	points := make([][2]i32, 5000)
	for &p in points {
		x := next(&seed)
		y := next(&seed)
		p = {x, y}
	}
	expect_vertex_sorted(
		t,
		{wkt_point(4000, 0), wkt_multi_point(points)},
		1,
		wkt_multi_point(greedy_chain({4000, 0}, points)),
	)
}

@(test)
port__vertex_sort__a_multi_point_of_100_000_copies_of_two_points_visits_each_point_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	points := make([][2]i32, 100_000)
	expected := make([][2]i32, 100_000)
	for i in 0 ..< len(points) {
		points[i] = {9, 9} if i % 2 == 0 else {0, 0}
		expected[i] = {0, 0} if i < 50_000 else {9, 9}
	}
	decoded := round_trip(t, {wkt_point(0, 0), wkt_multi_point(points)}, vertex_sorted())
	want := wkt_multi_point(expected)
	testing.expect(t, geo_types.geometry_equal(&decoded[1], &want))
}

@(test)
port__vertex_sort__a_two_vertex_ring_is_not_rotated :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	expect_vertex_sorted(
		t,
		{wkt_point(100, 100), wkt_polygon({{{0, 0}, {100, 100}, {0, 0}}})},
		1,
		wkt_polygon({{{0, 0}, {100, 100}, {0, 0}}}),
	)
}

// ---------------------------------------------------------------------------

@(private = "file")
HEGEL_CASES :: 100

@(private = "file")
unsorted_4g :: proc() -> Encoder_Config {
	cfg := encoder_config_with_spatial_morton_sort(native(.Cellular4_G), false)
	cfg = encoder_config_with_spatial_hilbert_sort(cfg, false)
	return encoder_config_with_id_sort(cfg, false)
}

@(private = "file")
presence_mask :: proc() -> []bool {
	mask := make([]bool, 1 + rand.int_max(600))
	switch rand.int_max(4) {
	case 0:
		per_mille := rand.int_max(1001)
		for &present in mask {
			present = rand.int_max(1000) < per_mille
		}
	case 1:
		present := rand.int_max(2) == 1
		at := 0
		for at < len(mask) {
			run := 1 + rand.int_max(200)
			for _ in 0 ..< min(run, len(mask) - at) {
				mask[at] = present
				at += 1
			}
			present = !present
		}
	case 2:
		present := rand.int_max(2) == 1
		slice.fill(mask, present)
	case 3:
		for _ in 0 ..< rand.int_max(5) {
			mask[rand.int_max(len(mask))] = true
		}
	}
	return mask
}

// Up to `max_size` characters from anywhere in Unicode, most of them short.
@(private = "file")
draw_text :: proc(max_size: int) -> string {
	b := strings.builder_make()
	for _ in 0 ..< rand.int_max(max_size + 1) {
		r: rune
		switch rand.int_max(4) {
		case 0, 1:
			r = rune(rand.int_range(0x20, 0x7f))
		case 2:
			r = rune(rand.int_max(0x800))
		case 3:
			r = rune(rand.int_max(0x11_0000))
			if !utf8.valid_rune(r) {
				r = utf8.RUNE_ERROR
			}
		}
		strings.write_rune(&b, r)
	}
	return strings.to_string(b)
}

@(private = "file")
string_pool :: proc() -> []string {
	stems := make([]string, 1 + rand.int_max(4))
	for &stem in stems {
		stem = draw_text(12)
	}
	out := make([]string, 1 + rand.int_max(80))
	for &s in out {
		s = strings.concatenate({stems[rand.int_max(len(stems))], draw_text(8)})
	}
	return out
}

@(private = "file")
bit_width_u64s :: proc() -> []u64 {
	width := uint(rand.int_max(65))
	mask := max(u64) if width == 64 else (u64(1) << width) - 1
	out := make([]u64, 1 + rand.int_max(300))
	for &v in out {
		v = rand.uint64() & mask
	}
	return out
}

// A layer "columns" of points at the origin, their index their id, with the
// `columns` of `kinds`.
@(private = "file")
columns_layer :: proc(t: ^testing.T, names: []string, kinds: []Prop_Kind, columns: [][]Prop_Value) -> Tile_Layer {
	builder, builder_err := tile_layer_builder("columns", 4096)
	testing.expectf(t, builder_err == nil, "%v", builder_err)
	keys := make([]Property_Key, len(names))
	for name, i in names {
		key, err := tile_layer_builder_add_property(&builder, name, kinds[i])
		testing.expectf(t, err == nil, "%v", err)
		keys[i] = key
	}
	for row in 0 ..< len(columns[0]) {
		feature := tile_layer_builder_feature(&builder, wkt_point(0, 0))
		tile_feature_builder_id(&feature, u64(row))
		for column, i in columns {
			_, err := tile_feature_builder_property(&feature, keys[i], column[row])
			testing.expectf(t, err == nil, "%v", err)
		}
		err := tile_feature_builder_finish(&feature)
		testing.expectf(t, err == nil, "%v", err)
	}
	return tile_layer_builder_finish(&builder)
}

// `layer`, encoded under `cfg` and decoded, has every id and the value of
// every column, where a column the encoder dropped is all null and a `U64`
// one may come back as `U32`.
@(private = "file")
expect_columns_round_trip :: proc(t: ^testing.T, layer: ^Tile_Layer, cfg: Encoder_Config, loc := #caller_location) {
	decoded := layer_bytes_into_tile(t, encoded(t, layer, cfg, loc), loc)
	n := len(layer.features)
	testing.expect_value(t, len(decoded.features), n, loc = loc)
	rows := make([]^Tile_Feature, n)
	for &f in decoded.features {
		id, ok := f.id.?
		if !testing.expect(t, ok && id < u64(n), "a feature lost its id", loc = loc) {
			return
		}
		rows[id] = &f
	}
	for name, column in layer.property_names {
		at := -1
		for other, i in decoded.property_names {
			if other == name {
				at = i
			}
		}
		for &expected, i in layer.features {
			if !testing.expectf(t, rows[i] != nil, "id %d is missing", i, loc = loc) {
				return
			}
			want := expected.properties[column]
			got := prop_value_null(layer.property_kinds[column])
			if at >= 0 {
				got = rows[i].properties[at]
				if v, is_u32 := got.(Prop_Value_U32); is_u32 && prop_kind_from_prop_value(&want) == .U64 {
					wide: Maybe(u64)
					if x, ok := v.?; ok {
						wide = u64(x)
					}
					got = Prop_Value_U64(wide)
				}
			}
			testing.expectf(t, got == want, "%s of %d: got %v, want %v", name, i, got, want, loc = loc)
		}
	}
}

@(test)
port__hegel_property_columns__optional_i32_column_round_trips_under_any_presence_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		mask := presence_mask()
		values := make([]Prop_Value, len(mask))
		for present, i in mask {
			values[i] = Prop_Value_I32(i32(i)) if present else Prop_Value_I32(nil)
		}
		layer := columns_layer(t, {"value"}, {.I32}, {values})
		expect_columns_round_trip(t, &layer, unsorted_4g())
	})
}

@(test)
port__hegel_property_columns__optional_string_columns_round_trip_with_and_without_fsst_and_shared_dict :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		pool := string_pool()
		names := [3]string{"label_a", "label_b", "label_c"}
		kinds := [3]Prop_Kind{.Str, .Str, .Str}
		columns: [3][]Prop_Value
		count := rand.int_range(2, 4)
		for &column in columns[:count] {
			shift := rand.int_max(len(pool))
			column = make([]Prop_Value, len(pool))
			for &value, at in column {
				value = Prop_Value_Str(nil)
				if rand.int_max(2) == 1 {
					value = Prop_Value_Str(strings.clone(pool[(at + shift) % len(pool)]))
				}
			}
		}
		layer := columns_layer(t, names[:count], kinds[:count], columns[:count])
		for fsst_ in ([2]bool{false, true}) {
			for shared_dict in ([2]bool{false, true}) {
				cfg := encoder_config_with_shared_dict(encoder_config_with_fsst(unsorted_4g(), fsst_), shared_dict)
				expect_columns_round_trip(t, &layer, cfg)
			}
		}
	})
}

@(test)
port__hegel_property_columns__two_heavily_overlapping_string_columns_become_one_shared_dictionary_only_when_allowed :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	columns := [2][]Prop_Value{make([]Prop_Value, 40), make([]Prop_Value, 40)}
	for id in 0 ..< 40 {
		columns[0][id] = Prop_Value_Str(fmt.aprintf("street %d", id % 8))
		columns[1][id] = Prop_Value_Str(fmt.aprintf("street %d", (id + 3) % 8))
	}
	layer := columns_layer(t, {"label_a", "label_b"}, {.Str, .Str}, columns[:])
	shared_dict_counts: [2]int
	for shared_dict, i in ([2]bool{false, true}) {
		cfg := encoder_config_with_shared_dict(unsorted_4g(), shared_dict)
		parsed := decode_one_layer(t, encoded(t, &layer, cfg))
		for p in parsed.properties {
			if _, ok := p.(Parsed_Shared_Dict); ok {
				shared_dict_counts[i] += 1
			}
		}
	}
	testing.expect_value(t, shared_dict_counts, [2]int{0, 1})
}

@(test)
port__hegel_property_columns__u64_column_round_trips_at_any_bit_width_with_and_without_fastpfor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		drawn := bit_width_u64s()
		values := make([]Prop_Value, len(drawn))
		for v, i in drawn {
			values[i] = Prop_Value_U64(v)
		}
		layer := columns_layer(t, {"value"}, {.U64}, {values})
		for fastpfor_ in ([2]bool{false, true}) {
			expect_columns_round_trip(t, &layer, encoder_config_with_fastpfor(unsorted_4g(), fastpfor_))
		}
	})
}

@(test)
port__hegel_property_columns__u32_column_round_trips_for_any_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	testkit.proptest(t, HEGEL_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		values := make([]Prop_Value, 1 + rand.int_max(300))
		for &v in values {
			v = Prop_Value_U32(rand.uint32())
		}
		layer := columns_layer(t, {"value"}, {.U32}, {values})
		expect_columns_round_trip(t, &layer, unsorted_4g())
	})
}

// ---------------------------------------------------------------------------
// The golden comparison: testdata/encode.tsv and testdata/encoder05.txt
// (testdata/encoder05_README.md).

// `<profile>[+<setting>..]`, applied left to right.
@(private = "file")
golden_config :: proc(t: ^testing.T, name: string, loc := #caller_location) -> Encoder_Config {
	profile, _, settings := strings.partition(name, "+")
	cfg: Encoder_Config
	switch profile {
	case "native-offline":
		cfg = native(.Offline)
	case "native-3g":
		cfg = native(.Cellular3_G)
	case "native-4g":
		cfg = native(.Cellular4_G)
	case "native-5g":
		cfg = native(.Cellular5_G)
	case "web-offline":
		cfg = encoder_config_from_profile(Profile_Web(.Offline))
	case "web-4g":
		cfg = encoder_config_from_profile(Profile_Web(.Cellular4_G))
	case "min-size":
		cfg = encoder_config_from_profile(Profile_Min_Size{})
	case "diffable":
		cfg = encoder_config_from_profile(Profile_Diffable{})
	case "fast":
		cfg = encoder_config_from_profile(Profile_Fast_Encoding{})
	case:
		testing.fail_now(t, fmt.tprintf("profile %s", profile), loc)
	}
	for settings != "" {
		setting: string
		setting, _, settings = strings.partition(settings, "+")
		switch setting {
		case "off":
			cfg = encoder_config_with_tessellation(cfg, Tessellation_Off{})
		case "always":
			cfg = encoder_config_with_tessellation(cfg, Tessellation_Always{})
		case "gljs":
			cfg = encoder_config_with_tessellation(cfg, Tessellation_Auto{.Gl_Js, .Offline})
		case "morton":
			cfg = encoder_config_with_spatial_morton_sort(cfg, true)
		case "hilbert":
			cfg = encoder_config_with_spatial_hilbert_sort(cfg, true)
		case "id":
			cfg = encoder_config_with_id_sort(cfg, true)
		case "chain":
			cfg = encoder_config_with_chain_sort(cfg, true)
		case "vsort":
			cfg = encoder_config_with_vertex_sort(cfg, true)
		case "nofsst":
			cfg = encoder_config_with_fsst(cfg, false)
		case "nofastpfor":
			cfg = encoder_config_with_fastpfor(cfg, false)
		case "noshared":
			cfg = encoder_config_with_shared_dict(cfg, false)
		case:
			testing.fail_now(t, fmt.tprintf("setting %s", setting), loc)
		}
	}
	return cfg
}

// The features of `layer`, written one at a time. Borrows `layer`'s strings.
@(private = "file")
write :: proc(t: ^testing.T, layer: ^Tile_Layer, loc := #caller_location) -> Layer_Writer {
	writer, err := write_features(layer)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("write layer: %v", err), loc)
	}
	return writer
}

@(private = "file")
write_features :: proc(layer: ^Tile_Layer) -> (writer: Layer_Writer, err: Mlt_Error) {
	writer = layer_writer_make(layer.name, u32(layer.extent)) or_return
	keys := make([dynamic]Property_Key)
	for name, i in layer.property_names {
		append(&keys, layer_writer_add_property(&writer, name, layer.property_kinds[i]) or_return)
	}
	for &feature in layer.features {
		write_feature(&writer, &feature, keys[:]) or_return
	}
	return writer, nil
}

@(private = "file")
write_feature :: proc(writer: ^Layer_Writer, feature: ^Tile_Feature, keys: []Property_Key) -> Mlt_Error {
	rings :: proc(out: ^Feature_Writer, polygon: ^geo_types.Polygon(i32)) -> Mlt_Error {
		feature_writer_exterior_ring(out, polygon.exterior.coords[:]) or_return
		for hole in polygon.interiors {
			feature_writer_hole(out, hole.coords[:]) or_return
		}
		return nil
	}

	geometry_type: Geometry_Type
	#partial switch _ in feature.geometry {
	case geo_types.Point(i32):
		geometry_type = .Point
	case geo_types.Multi_Point(i32):
		geometry_type = .Multi_Point
	case geo_types.Line_String(i32):
		geometry_type = .Line_String
	case geo_types.Multi_Line_String(i32):
		geometry_type = .Multi_Line_String
	case geo_types.Polygon(i32):
		geometry_type = .Polygon
	case geo_types.Multi_Polygon(i32):
		geometry_type = .Multi_Polygon
	case:
		panic("a single geometry kind")
	}
	out := layer_writer_feature(writer, geometry_type)
	defer feature_writer_destroy(&out)
	feature_writer_id(&out, feature.id)
	#partial switch &g in feature.geometry {
	case geo_types.Point(i32):
		feature_writer_points(&out, {g.coord}) or_return
	case geo_types.Multi_Point(i32):
		points := make([][2]i32, len(g.points))
		for p, i in g.points {
			points[i] = p.coord
		}
		feature_writer_points(&out, points) or_return
	case geo_types.Line_String(i32):
		feature_writer_line(&out, g.coords[:]) or_return
	case geo_types.Multi_Line_String(i32):
		for line in g.lines {
			feature_writer_line(&out, line.coords[:]) or_return
		}
	case geo_types.Polygon(i32):
		rings(&out, &g) or_return
	case geo_types.Multi_Polygon(i32):
		for &p in g.polygons {
			rings(&out, &p) or_return
		}
	}
	for key, i in keys {
		if value, ok := prop_value_ref(&feature.properties[i]); ok {
			feature_writer_property(&out, key, value) or_return
		}
	}
	return feature_writer_finish(&out)
}

// The layer that the engine's tests of MLT tiles write.
@(private = "file")
engine_layer :: proc() -> (layer: Layer_Writer, err: Mlt_Error) {
	layer = layer_writer_make("l", 2 * 8192) or_return
	small := layer_writer_add_property(&layer, "small", .I8) or_return
	name := layer_writer_add_property(&layer, "name", .Str) or_return
	points := [2][2]i32{{2, 4}, {6, 8}}
	ring := [3][2]i32{{0, 0}, {100, 0}, {100, 100}}
	for geometry_type, i in ([3]Geometry_Type{.Multi_Point, .Polygon, .Line_String}) {
		feature := layer_writer_feature(&layer, geometry_type)
		defer feature_writer_destroy(&feature)
		#partial switch geometry_type {
		case .Multi_Point:
			feature_writer_points(&feature, points[:]) or_return
		case .Polygon:
			feature_writer_exterior_ring(&feature, ring[:]) or_return
		case:
			feature_writer_line(&feature, points[:]) or_return
		}
		feature_writer_id(&feature, u64(i) + 10)
		feature_writer_property(&feature, small, -i8(i)) or_return
		if geometry_type != .Line_String {
			feature_writer_property(&feature, name, "n") or_return
		}
		feature_writer_finish(&feature) or_return
	}
	return layer, nil
}

// The engine's `shared_dict_children_share_one_corpus_and_group`.
@(private = "file")
places_layer :: proc() -> (layer: Layer_Writer, err: Mlt_Error) {
	layer = layer_writer_make("places", 4096) or_return
	name_en := layer_writer_add_property(&layer, "name:en", .Str) or_return
	name_fr := layer_writer_add_property(&layer, "name:fr", .Str) or_return
	names := [4][2]string{{"London", "Londres"}, {"Paris", "Paris"}, {"London", "Londres"}, {"Rome", "Rome"}}
	for name, i in names {
		f := layer_writer_feature(&layer, .Point)
		defer feature_writer_destroy(&f)
		feature_writer_points(&f, {{i32(i) * 10, 0}}) or_return
		feature_writer_property(&f, name_en, name[0]) or_return
		if i != 1 {
			feature_writer_property(&f, name_fr, name[1]) or_return
		}
		feature_writer_finish(&f) or_return
	}
	return layer, nil
}

// The layer that the engine's tests of filter groups write.
@(private = "file")
roads_layer :: proc() -> (layer: Layer_Writer, err: Mlt_Error) {
	classes := [4]string{"motorway", "primary", "minor", "path"}
	layer = layer_writer_make("roads", 4096) or_return
	class := layer_writer_add_property(&layer, "class", .Str) or_return
	level := layer_writer_add_property(&layer, "layer", .I32) or_return
	ramp := layer_writer_add_property(&layer, "ramp", .Bool) or_return
	width := layer_writer_add_property(&layer, "width", .F64) or_return
	height := layer_writer_add_property(&layer, "height", .F32) or_return
	osm_id := layer_writer_add_property(&layer, "osm_id", .I64) or_return
	rank := layer_writer_add_property(&layer, "rank", .U64) or_return
	admin := layer_writer_add_property(&layer, "admin", .U32) or_return
	name := layer_writer_add_property(&layer, "name", .Str) or_return
	prefix := layer_writer_add_property(&layer, "prefix", .Str) or_return
	brunnel := layer_writer_add_property(&layer, "brunnel", .Str) or_return
	types := [7]Geometry_Type {
		.Line_String,
		.Line_String,
		.Multi_Line_String,
		.Polygon,
		.Point,
		.Multi_Point,
		.Multi_Polygon,
	}
	for i in 0 ..< i32(400) {
		geometry_type := types[i % 7]
		feature := layer_writer_feature(&layer, geometry_type)
		defer feature_writer_destroy(&feature)
		x := (i % 64) * 64
		line := [2][2]i32{{x, 0}, {x + 32, 32}}
		ring := [3][2]i32{{x, 0}, {x + 32, 0}, {x + 32, 32}}
		switch geometry_type {
		case .Point:
			feature_writer_points(&feature, line[:1]) or_return
		case .Multi_Point:
			feature_writer_points(&feature, line[:]) or_return
		case .Line_String, .Multi_Line_String:
			feature_writer_line(&feature, line[:]) or_return
		case .Polygon, .Multi_Polygon:
			feature_writer_exterior_ring(&feature, ring[:]) or_return
		case .Mesh:
		}
		feature_writer_id(&feature, u64(i))
		if i % 17 != 0 {
			feature_writer_property(&feature, class, classes[i % 4]) or_return
		}
		feature_writer_property(&feature, level, i % 5 - 2) or_return
		feature_writer_property(&feature, ramp, i % 11 == 0) or_return
		feature_writer_property(&feature, width, f64(i % 3) + 1.5) or_return
		feature_writer_property(&feature, height, f32(i % 4) * 0.75 + 1.0) or_return
		feature_writer_property(&feature, osm_id, i64(4_000_000_000) + i64(i % 3)) or_return
		feature_writer_property(&feature, rank, u64(i % 7)) or_return
		feature_writer_property(&feature, admin, u32(i % 4)) or_return
		feature_writer_property(&feature, name, fmt.aprintf("road %d", i)) or_return
		feature_writer_property(&feature, prefix, "cl") or_return
		if i % 3 == 0 {
			feature_writer_property(&feature, brunnel, "bridge") or_return
		}
		feature_writer_finish(&feature) or_return
	}
	return layer, nil
}

// The layer that the tests of fill meshes write: polygons with holes and a
// multi-polygon.
@(private = "file")
mesh_layer :: proc(t: ^testing.T) -> Tile_Layer {
	square := [][2]i32{{0, 0}, {2000, 0}, {2000, 2000}, {0, 2000}}
	hole_a := [][2]i32{{200, 200}, {200, 400}, {400, 400}, {400, 200}}
	hole_b := [][2]i32{{600, 600}, {600, 800}, {800, 800}, {800, 600}}
	small := [][2]i32{{3000, 3000}, {3800, 3000}, {3800, 3800}}
	builder, builder_err := tile_layer_builder("polygons", 8192)
	testing.expectf(t, builder_err == nil, "%v", builder_err)
	geometries := [3]geo_types.Geometry(i32) {
		wkt_polygon({square, hole_a, hole_b}),
		wkt_multi_polygon({{square, hole_a}, {small}, {small}}),
		wkt_polygon({square}),
	}
	for geometry in geometries {
		feature := tile_layer_builder_feature(&builder, geometry)
		err := tile_feature_builder_finish(&feature)
		testing.expectf(t, err == nil, "%v", err)
	}
	return tile_layer_builder_finish(&builder)
}

// Two string columns of `distinct_` values of 20 bytes each, alike enough to
// share a dictionary, of which `shared` are in both, then `repeats` more
// features that repeat the first values: the edges of the check that a shared
// dictionary past 100,000 bytes saves a twentieth of them.
@(private = "file")
dict_layer :: proc(distinct_: int, shared: int, repeats: int) -> (layer: Layer_Writer, err: Mlt_Error) {
	layer = layer_writer_make("dict", 4096) or_return
	columns: [2][]string
	keys: [2]Property_Key
	keys[0] = layer_writer_add_property(&layer, "name:a", .Str) or_return
	keys[1] = layer_writer_add_property(&layer, "name:b", .Str) or_return
	for &column, i in columns {
		column = make([]string, distinct_)
		for &value, row in column {
			value = fmt.aprintf("%s street no. %07d", "s" if row < shared else "a" if i == 0 else "b", row)
		}
	}
	for row in 0 ..< distinct_ + repeats {
		feature := layer_writer_feature(&layer, .Point)
		defer feature_writer_destroy(&feature)
		feature_writer_points(&feature, {{0, 0}}) or_return
		for key, i in keys {
			feature_writer_property(&feature, key, columns[i][row % distinct_]) or_return
		}
		feature_writer_finish(&feature) or_return
	}
	return layer, nil
}

// A layer's bytes as encode.tsv writes them.
@(private = "file")
tsv_text :: proc(bytes_: []u8, err: Mlt_Error) -> string {
	if err != nil {
		return encoder02_golden_error(err)
	}
	sha := encoder02_golden_hex(hash.hash_bytes(.SHA256, bytes_))
	return fmt.aprintf("%d\t%s\t%s", len(bytes_), sha, encoder02_golden_bytes(bytes_) if len(bytes_) < 512 else "-")
}

@(private = "file")
expect_tsv :: proc(t: ^testing.T, what: string, bytes_: [dynamic]u8, err: Mlt_Error, row, expected: string) {
	got := tsv_text(bytes_[:], err)
	testing.expectf(t, got == expected, "%s\n  %s\n  got      %.700s\n  expected %.700s", row, what, got, expected)
}

// `layer_writer_encode` with all its memory from `allocator`.
@(private = "file")
encode_layer_in :: proc(
	layer: ^Layer_Writer,
	cfg: Encoder_Config,
	allocator: runtime.Allocator,
) -> (
	bytes_: [dynamic]u8,
	err: Mlt_Error,
) {
	context.allocator = allocator
	return layer_writer_encode(layer, cfg)
}

// How many of encode.tsv's tiles share a test.
@(private = "file")
TILE_PARTS :: 4

// Runs the rows of the `scripts`, or the tiles of `part`, in the order of the
// file; returns how many ran.
@(private = "file")
encode_tsv_run :: proc(t: ^testing.T, scripts: bool, part: int) -> int {
	path := testkit.package_file("testdata/encode.tsv")
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return 0
	}
	defer delete(data)
	defer support.run_thread_destructors()

	arena: virtual.Arena
	arena_allocator := geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)

	text := string(data)
	rows := 0
	tile := "" // The current tile's path, and whether it is this part's.
	tiles := 0
	selected := false
	layers: [dynamic]Tile_Layer
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		case_, _, rest := strings.partition(line, "\t")
		cfg_name, _, expected := strings.partition(rest, "\t")
		kind, _, name := strings.partition(case_, " ")
		row := line[:len(line) - len(expected)]
		if (kind == "script") != scripts {
			continue
		}
		context.allocator = arena_allocator
		if scripts {
			rows += 1
			virtual.arena_free_all(&arena)
			cfg := golden_config(t, cfg_name)
			layer: Layer_Writer
			err: Mlt_Error
			switch name {
			case "engine":
				layer, err = engine_layer()
			case "places":
				layer, err = places_layer()
			case "roads":
				layer, err = roads_layer()
			case "mesh":
				mesh := mesh_layer(t)
				bytes_, encode_err := tile_layer_encode(&mesh, cfg)
				expect_tsv(t, "tile_layer_encode", bytes_, encode_err, row, expected)
				layer = write(t, &mesh)
			case "dict-at-threshold":
				layer, err = dict_layer(2500, 0, 0)
			case "dict-past-threshold":
				layer, err = dict_layer(2501, 0, 0)
			case "dict-dedup":
				layer, err = dict_layer(2600, 260, 0)
			case "dict-dedup-less":
				layer, err = dict_layer(2600, 259, 0)
			case "dict-repeats":
				layer, err = dict_layer(2475, 0, 50)
			case:
				testing.fail_now(t, row)
			}
			testing.expectf(t, err == nil, "%s: %v", row, err)
			track: mem.Tracking_Allocator
			bytes_, encode_err := encode_layer_in(&layer, cfg, tracked_begin(&track))
			expect_tsv(t, "layer_writer_encode", bytes_, encode_err, row, expected)
			delete(bytes_)
			tracked_end(t, &track, row)
			continue
		}
		hash_at := strings.last_index_byte(name, '#')
		index, index_ok := strconv.parse_int(name[hash_at + 1:], 10)
		if !testing.expectf(t, hash_at >= 0 && index_ok, "%s: no layer index", row) {
			return rows
		}
		if tile != name[:hash_at] {
			tile = name[:hash_at]
			selected = tiles % TILE_PARTS == part
			tiles += 1
			layers = nil
			virtual.arena_free_all(&arena)
			free_all(context.temp_allocator)
			if selected {
				mvt, ok := testkit.read_crate_file(t, "", tile)
				if !ok {
					return rows
				}
				err: Mlt_Error
				layers, err = mvt_to_tile_layers(mvt)
				if !testing.expectf(t, err == nil, "%s: %v", tile, err) {
					return rows
				}
			}
		}
		if !selected {
			continue
		}
		rows += 1
		if !testing.expectf(t, index < len(layers), "%s: %d layers", row, len(layers)) {
			return rows
		}
		cfg := golden_config(t, cfg_name)
		temp := virtual.arena_temp_begin(&arena)
		defer virtual.arena_temp_end(temp)
		bytes_, err := tile_layer_encode(&layers[index], cfg)
		expect_tsv(t, "tile_layer_encode", bytes_, err, row, expected)
		// A `Layer_Writer` encodes the same features to the same bytes.
		writer := write(t, &layers[index])
		bytes_, err = layer_writer_encode(&writer, cfg)
		expect_tsv(t, "layer_writer_encode", bytes_, err, row, expected)
	}
	return rows
}

// The layers that this repository's tests write encode as mlt-core encodes them.
@(test)
port__encoder__scripts_encode_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, encode_tsv_run(t, true, 0), 45)
}

// Every MVT tile of the render tests encodes as mlt-core encodes it, both as
// `Tile_Layer`s and through a `Layer_Writer`.
@(test)
port__encoder__tiles_encode_as_rust__part_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, encode_tsv_run(t, false, 0), 683)
}

@(test)
port__encoder__tiles_encode_as_rust__part_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, encode_tsv_run(t, false, 1), 641)
}

@(test)
port__encoder__tiles_encode_as_rust__part_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, encode_tsv_run(t, false, 2), 670)
}

@(test)
port__encoder__tiles_encode_as_rust__part_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, encode_tsv_run(t, false, 3), 457)
}

// A feature line's tokens.
@(private = "file")
Tokens :: struct {
	fields: []string,
	pos:    int,
}

@(private = "file")
tokens_next :: proc(it: ^Tokens) -> string {
	field := it.fields[it.pos]
	it.pos += 1
	return field
}

@(private = "file")
tokens_int :: proc(it: ^Tokens) -> int {
	v, ok := strconv.parse_int(tokens_next(it), 10)
	assert(ok, "not a number in testdata/encoder05.txt")
	return v
}

@(private = "file")
tokens_coord :: proc(it: ^Tokens) -> [2]i32 {
	x := tokens_int(it)
	y := tokens_int(it)
	return {i32(x), i32(y)}
}

@(private = "file")
tokens_line :: proc(it: ^Tokens) -> geo_types.Line_String(i32) {
	coords := make([dynamic][2]i32, tokens_int(it))
	for &c in coords {
		c = tokens_coord(it)
	}
	return {coords}
}

// The rings as they are, without closing them.
@(private = "file")
tokens_polygon :: proc(it: ^Tokens) -> geo_types.Polygon(i32) {
	n := tokens_int(it)
	exterior := tokens_line(it)
	interiors := make([dynamic]geo_types.Line_String(i32), n - 1)
	for &ring in interiors {
		ring = tokens_line(it)
	}
	return {exterior = exterior, interiors = interiors}
}

@(private = "file")
tokens_geometry :: proc(it: ^Tokens) -> geo_types.Geometry(i32) {
	switch tokens_next(it) {
	case "pt":
		return geo_types.Point(i32){tokens_coord(it)}
	case "ls":
		return tokens_line(it)
	case "pg":
		return tokens_polygon(it)
	case "mpt":
		points := make([dynamic]geo_types.Point(i32), tokens_int(it))
		for &p in points {
			p = {tokens_coord(it)}
		}
		return geo_types.Multi_Point(i32){points}
	case "mls":
		lines := make([dynamic]geo_types.Line_String(i32), tokens_int(it))
		for &line in lines {
			line = tokens_line(it)
		}
		return geo_types.Multi_Line_String(i32){lines}
	case "mpg":
		polygons := make([dynamic]geo_types.Polygon(i32), tokens_int(it))
		for &p in polygons {
			p = tokens_polygon(it)
		}
		return geo_types.Multi_Polygon(i32){polygons}
	}
	panic("unknown geometry tag in testdata/encoder05.txt")
}

@(private = "file")
golden_string :: proc(text: string) -> string {
	return "" if text == "~" else string(encoder02_golden_unhex(text))
}

@(private = "file")
golden_value :: proc(kind: Prop_Kind, text: string) -> Prop_Value {
	if text == "-" {
		return prop_value_null(kind)
	}
	signed :: proc(text: string) -> i64 {
		v, _ := strconv.parse_i64_of_base(text, 10)
		return v
	}
	unsigned :: proc(text: string, base: int) -> u64 {
		v, _ := strconv.parse_u64_of_base(text, base)
		return v
	}
	switch kind {
	case .Bool:
		return Prop_Value_Bool(text == "1")
	case .I8:
		return Prop_Value_I8(i8(signed(text)))
	case .U8:
		return Prop_Value_U8(u8(unsigned(text, 10)))
	case .I32:
		return Prop_Value_I32(i32(signed(text)))
	case .U32:
		return Prop_Value_U32(u32(unsigned(text, 10)))
	case .I64:
		return Prop_Value_I64(signed(text))
	case .U64:
		return Prop_Value_U64(unsigned(text, 10))
	case .F32:
		return Prop_Value_F32(transmute(f32)u32(unsigned(text, 16)))
	case .F64:
		return Prop_Value_F64(transmute(f64)unsigned(text, 16))
	case .Str:
		return Prop_Value_Str(golden_string(text))
	}
	return prop_value_null(kind)
}

// The layer whose `layer` line is `header` and whose lines follow in `text`,
// which this moves past them.
@(private = "file")
golden_layer :: proc(t: ^testing.T, header: string, text: ^string) -> Tile_Layer {
	it := Tokens {
		fields = strings.fields(header),
		pos    = 1,
	}
	name := golden_string(tokens_next(&it))
	extent := u32(tokens_int(&it))
	column_count := tokens_int(&it)
	feature_count := tokens_int(&it)
	builder, builder_err := tile_layer_builder(name, extent)
	if builder_err != nil {
		testing.fail_now(t, fmt.tprintf("%s: %v", header, builder_err))
	}
	kinds := make([]Prop_Kind, column_count)
	keys := make([]Property_Key, column_count)
	for i in 0 ..< column_count {
		line, _ := strings.split_lines_iterator(text)
		fields := strings.fields(line)
		found := false
		for rust_name, kind in prop_kind_debug_names {
			if strings.equal_fold(rust_name, fields[1]) {
				kinds[i] = kind
				found = true
			}
		}
		err: Mlt_Error
		keys[i], err = tile_layer_builder_add_property(&builder, golden_string(fields[2]), kinds[i])
		testing.expectf(t, found && err == nil, "%s: %v", line, err)
	}
	for _ in 0 ..< feature_count {
		line, _ := strings.split_lines_iterator(text)
		fields := Tokens {
			fields = strings.fields(line),
			pos    = 1,
		}
		id := tokens_next(&fields)
		values := strings.split(tokens_next(&fields), ",")
		feature := tile_layer_builder_feature(&builder, tokens_geometry(&fields))
		if id != "-" {
			v, _ := strconv.parse_u64_of_base(id, 10)
			tile_feature_builder_id(&feature, v)
		}
		for key, i in keys {
			_, err := tile_feature_builder_property(&feature, key, golden_value(kinds[i], values[i]))
			testing.expectf(t, err == nil, "%s: %v", line, err)
		}
		err := tile_feature_builder_finish(&feature)
		testing.expectf(t, err == nil, "%s: %v", line, err)
	}
	return tile_layer_builder_finish(&builder)
}

@(private = "file")
golden_encoder :: proc(t: ^testing.T, name: string) -> Encoder {
	kind, separator, arg := strings.partition(name, ":")
	if separator == "" {
		return encoder_make(golden_config(t, name))
	}
	switch kind {
	case "id":
		switch arg {
		case "varint":
			return encoder_with_explicit(native(.Cellular4_G), explicit_encoder_for_id(INT_ENCODER_VARINT))
		case "delta_varint":
			return encoder_with_explicit(native(.Cellular4_G), explicit_encoder_for_id(INT_ENCODER_DELTA_VARINT))
		}
	case "str":
		str_enc: Str_Encoding
		switch arg {
		case "dict":
			str_enc = .Dict
		case "fsst":
			str_enc = .Fsst
		case "fsstdict":
			str_enc = .Fsst_Dict
		case:
			testing.fail_now(t, name)
		}
		return encoder_with_explicit(native(.Cellular4_G), explicit_encoder_all_with_str(INT_ENCODER_VARINT, str_enc))
	}
	testing.fail_now(t, name)
}

@(private = "file")
golden_result :: proc(bytes_: [dynamic]u8, err: Mlt_Error) -> string {
	if err != nil {
		return encoder02_golden_error(err)
	}
	return encoder02_golden_bytes(bytes_[:])
}

// Stages, encodes and frames the layer.
@(private = "file")
staged_bytes :: proc(t: ^testing.T, layer: ^Tile_Layer, args: []string) -> (bytes_: [dynamic]u8, err: Mlt_Error) {
	sort_: Sort_Strategy
	switch args[0] {
	case "unsorted":
		sort_ = .Unsorted
	case "morton":
		sort_ = .Spatial_Morton
	case "hilbert":
		sort_ = .Spatial_Hilbert
	case "id":
		sort_ = .Id
	case "chain":
		sort_ = .Chain
	case:
		testing.fail_now(t, args[0])
	}
	staged := stage_tile(t, layer, sort_, args[1] == "1", args[2] == "1")
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	enc := staged_layer_encode_into(staged, golden_encoder(t, args[3]), &codecs) or_return
	return encoder_into_layer_bytes(enc)
}

// Runs the lines of testdata/encoder05.txt that start with `op`, each on the
// layer above it; returns how many ran.
@(private = "file")
encoder05_run :: proc(
	t: ^testing.T,
	op: string,
	run: proc(t: ^testing.T, layer: ^Tile_Layer, call, args, expected: string),
) -> int {
	path := testkit.package_file("testdata/encoder05.txt")
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return 0
	}
	defer delete(data)
	defer support.run_thread_destructors()

	arena: virtual.Arena
	arena_allocator := geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)

	text := string(data)
	layer: Tile_Layer
	lines := 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		context.allocator = arena_allocator
		if strings.has_prefix(line, "layer ") {
			virtual.arena_free_all(&arena)
			free_all(context.temp_allocator)
			layer = golden_layer(t, line, &text)
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		line_op, _, args := strings.partition(call, " ")
		if line_op != op {
			continue
		}
		lines += 1
		run(t, &layer, call, args, expected)
	}
	return lines
}

@(private = "file")
expect_golden :: proc(t: ^testing.T, layer: ^Tile_Layer, call, what, got, expected: string) {
	testing.expectf(
		t,
		got == expected,
		"layer %s: %s, %s\n  got      %.300s\n  expected %.300s",
		layer.name,
		call,
		what,
		got,
		expected,
	)
}

@(test)
port__encoder__layers_encode_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder05_run(t, "encode", proc(t: ^testing.T, layer: ^Tile_Layer, call, args, expected: string) {
		cfg := golden_config(t, args)
		expect_golden(t, layer, call, "tile_layer_encode", golden_result(tile_layer_encode(layer, cfg)), expected)
		writer := write(t, layer)
		expect_golden(
			t,
			layer,
			call,
			"layer_writer_encode",
			golden_result(layer_writer_encode(&writer, cfg)),
			expected,
		)
	})
	testing.expect_value(t, lines, 780)
}

@(test)
port__encoder__staged_layers_encode_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder05_run(t, "staged", proc(t: ^testing.T, layer: ^Tile_Layer, call, args, expected: string) {
		fields := strings.fields(args)
		track: mem.Tracking_Allocator
		arena := context.allocator
		context.allocator = tracked_begin(&track)
		bytes_, err := staged_bytes(t, layer, fields)
		context.allocator = arena
		got := golden_result(bytes_, err)
		delete(bytes_)
		tracked_end(t, &track, call)
		expect_golden(t, layer, call, "staged_layer_encode_into", got, expected)
	})
	testing.expect_value(t, lines, 500)
}

// Encodes `source` in memory that is tracked, frees the bytes, and checks that
// nothing else is left. `failed`: whether the encoder rejected the layer.
@(private = "file")
expect_encode_frees :: proc(t: ^testing.T, source: ^$S, cfg: Encoder_Config, call: string) -> (failed: bool) {
	// The bytes come from the allocator given, not the context's.
	track, scratch: mem.Tracking_Allocator
	allocator := tracked_begin(&track)
	context.allocator = tracked_begin(&scratch)
	bytes_, err := encode_layer(source, cfg, allocator)
	testing.expectf(t, err == nil || bytes_ == nil, "layer %s: %s: bytes and an error", source.name, call)
	delete(bytes_)
	what := fmt.tprintf("layer %s: %s", source.name, call)
	tracked_end(t, &track, what)
	tracked_end(t, &scratch, what)
	return err != nil
}

// The goldens above encode into an arena, which hides leaks: every path of the
// encoder, the failing ones too, frees what it allocated but the bytes.
@(test)
port__encoder__optimizer__encoding_frees_all_but_the_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder05_run(
	t,
	"encode",
	proc(t: ^testing.T, layer: ^Tile_Layer, call, args, expected: string) {
		cfg := golden_config(t, args)
		failed := expect_encode_frees(t, layer, cfg, call)
		testing.expect_value(t, failed, strings.has_prefix(expected, "!"))
		writer := write(t, layer)
		failed = expect_encode_frees(t, &writer, cfg, call)
		testing.expect_value(t, failed, strings.has_prefix(expected, "!"))
		if len(layer.property_kinds) == 0 {
			return
		}
		// A last column whose values are not of its kind, which the analysis rejects.
		last := len(layer.property_kinds) - 1
		kind := layer.property_kinds[last]
		layer.property_kinds[last] = .Bool if kind != .Bool else .Str
		defer layer.property_kinds[last] = kind
		has_value := false
		for feature in 0 ..< len(layer.features) {
			has_value ||= testkit.maybe(layer_source_property(layer, feature, last)) != nil
		}
		failed = expect_encode_frees(t, layer, cfg, call)
		testing.expectf(t, failed || !has_value, "layer %s: %s: mixed kinds", layer.name, call)
	},
	)
	testing.expect_value(t, lines, 780)
}

// A layer without a name, which no constructor makes, fails and is freed.
@(test)
port__encoder__optimizer__a_staged_layer_without_a_name_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := make([dynamic]Staged_Property)
	append(&properties, staged_property_opt_u32("rank", {1, nil}))
	staged, err := staged_layer_make("layer", 4096, Staged_Id_None{}, two_origins(), properties)
	testing.expect_value(t, err, nil)
	delete(staged.name)
	staged.name = ""
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	_, encode_err := staged_layer_encode_into(staged, encoder_make(native(.Cellular4_G)), &codecs)
	_, ok := encode_err.(Mlt_Error_Missing_Layer_Name)
	testing.expectf(t, ok, "%v", encode_err)
}

@(private = "file")
two_origins :: proc() -> Geometry_Values {
	values: Geometry_Values
	geometry_values_push_point(&values, {0, 0})
	geometry_values_push_point(&values, {0, 0})
	return values
}
