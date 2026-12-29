// Standalone dynamically-loaded test plugin, built as a native shared library
// (`-build-mode:dll`).
//
// Zero dependency on `mln_engine`, `mln_style`, `mln_gfx`, or
// `libmaplibre_native_c`.
//
// Registers:
// - Layer plugin `"test.dynamic-layer"` (`GEOMETRY_TILES`, draws a fullscreen
//   quad in the configured RGBA color, defaulting to green `[0, 1, 0, 1]`, for
//   any tile with at least one feature).
// - Expression plugin `"test.double"` (`(number) -> number`, `x * 2.0`).
// - Expression plugin `"test.config-tag"` (`() -> string`, returns the `"tag"`
//   string from the plugin's JSON config, or `"default"`).
// - Projection plugin `"test:dynamic-planar"` (planar CRS on `[-90, 90]`,
//   origin `(-90, 90)`, extent `180`).
package mln_ffi_plugin_c_examples_dynamic_test_plugin

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// ---------------------------------------------------------------------------
// The shader
// ---------------------------------------------------------------------------

@(private = "file")
MSL_SOURCE :: `
struct FragmentStage {
    float4 position [[position, invariant]];
    float4 color;
};

FragmentStage vertex vertexMain(thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS) {
    return {
        .position = float4(vertx.pos, 0.0, 1.0),
        .color = vertx.color,
    };
}

half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    return half4(in.color);
}
`

// ---------------------------------------------------------------------------
// 1. Layer plugin: `"test.dynamic-layer"`
// ---------------------------------------------------------------------------

@(private)
Dynamic_Layer_Plugin :: struct {
	color:   mln_plugin.Color,
	program: ^mln_plugin.Program, // Strong.
}

@(private = "file")
dynamic_layer_plugin_destroy :: proc(plugin: ^Dynamic_Layer_Plugin) {
	mln_plugin.program_destroy(plugin.program)
	plugin^ = {}
}

@(private)
Dynamic_Layer_Instance :: struct {
	program: ^mln_plugin.Program, // Strong.
}

@(private = "file")
dynamic_layer_instance_destroy :: proc(instance: ^Dynamic_Layer_Instance) {
	mln_plugin.program_destroy(instance.program)
	instance^ = {}
}

@(private)
Dynamic_Tile_Resources :: struct {
	mesh: ^mln_plugin.Mesh, // Owned.
}

@(private)
dynamic_tile_resources_destroy :: proc(resources: ^Dynamic_Tile_Resources) {
	mln_plugin.mesh_destroy(resources.mesh)
	resources^ = {}
}

@(private = "file")
VERTEX_STRIDE :: u32(24) // [2]f32 pos + [4]f32 premultiplied rgba

@(private = "file")
push_vertex :: proc(out: ^[dynamic]u8, pos: [2]f32, color: [4]f32) {
	for v in pos {
		bytes_ := transmute([4]u8)f32le(v)
		append(out, ..bytes_[:])
	}
	for c_ in color {
		bytes_ := transmute([4]u8)f32le(c_)
		append(out, ..bytes_[:])
	}
}

// Not `rodata`: it points at the instance's table.
@(private)
dynamic_layer_plugin_type := mln_plugin.Layer_Plugin_Type(
	Dynamic_Layer_Plugin,
	Dynamic_Layer_Instance,
	Dynamic_Tile_Resources,
) {
	instance_type       = &dynamic_layer_instance_type,
	desc                = dynamic_layer_plugin_desc,
	init                = dynamic_layer_plugin_init,
	create_instance     = dynamic_layer_plugin_create_instance,
	build_tile_geometry = dynamic_layer_plugin_build_tile_geometry,
	destroy             = dynamic_layer_plugin_destroy,
}

@(private = "file")
dynamic_layer_plugin_desc :: proc(plugin: ^Dynamic_Layer_Plugin) -> mln_plugin.Layer_Desc {
	return {name = "test.dynamic-layer", input = .Geometry_Tiles}
}

@(private = "file")
dynamic_layer_plugin_init :: proc(plugin: ^Dynamic_Layer_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	attributes := [?]mln_plugin.Attribute_Desc{{name = "pos", format = .Float2}, {name = "color", format = .Float4}}
	desc := mln_plugin.Program_Desc {
		name = "test.dynamic-layer.program",
		buffers = nil,
		paint_params = mln_plugin.Shader_Stages.Vertex,
		projection = .None,
		attributes = attributes[:],
		instance_attributes = nil,
		textures = nil,
		properties = nil,
		msl = mln_plugin.Msl_Source {
			vertex_main_function = "vertexMain",
			fragment_main_function = "fragmentMain",
			source = MSL_SOURCE,
			fast_math = true,
		},
	}
	when mln_plugin.FEATURE_SPIRV {
		desc.spirv = #load("../quad.br")
	}
	when mln_plugin.FEATURE_GLSL_ES {
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex   = #load("../../../../upstream/ffi/plugin-c/examples/quad.vert", string),
			fragment = #load("../../../../upstream/ffi/plugin-c/examples/quad.frag", string),
		}
	}
	program := mln_plugin.host_create_program(host, &desc) or_return
	mln_plugin.program_destroy(plugin.program)
	plugin.program = program
	return nil
}

@(private = "file")
dynamic_layer_plugin_create_instance :: proc(
	plugin: ^Dynamic_Layer_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Dynamic_Layer_Instance,
	err: mln_plugin.Error,
) {
	if plugin.program == nil {
		return {}, mln_plugin.error_invalid_state("test.dynamic-layer program not initialized")
	}
	return {program = mln_plugin.program_clone(plugin.program)}, nil
}

@(private = "file")
dynamic_layer_plugin_build_tile_geometry :: proc(
	plugin: ^Dynamic_Layer_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	if mln_plugin.tile_build_cx_feature_count(cx) == 0 {
		return nil
	}
	info := mln_plugin.tile_build_cx_load_feature(cx, 0) or_return
	mln_plugin.loaded_feature_info_destroy(&info)
	mln_plugin.tile_build_cx_index_current_feature(cx) or_return

	rgba := mln_plugin.color_to_premultiplied(plugin.color)
	vertices := make([dynamic]u8, 0, 4 * int(VERTEX_STRIDE))
	defer delete(vertices)
	push_vertex(&vertices, {-1.0, -1.0}, rgba)
	push_vertex(&vertices, {1.0, -1.0}, rgba)
	push_vertex(&vertices, {1.0, 1.0}, rgba)
	push_vertex(&vertices, {-1.0, 1.0}, rgba)

	_ = mln_plugin.tile_geometry_builder_add_vertices(out, vertices[:], 4, VERTEX_STRIDE) or_return
	_ = mln_plugin.tile_geometry_builder_add_indexes(out, []u16{0, 1, 2, 0, 2, 3}) or_return
	mln_plugin.tile_geometry_builder_add_draw_range(out, mln_plugin.draw_range_indexes(6)) or_return
	return nil
}

@(private, rodata)
dynamic_layer_instance_type := mln_plugin.Layer_Instance_Type(Dynamic_Layer_Instance, Dynamic_Tile_Resources) {
	evaluate               = dynamic_layer_instance_evaluate,
	create_tile_resources  = dynamic_layer_instance_create_tile_resources,
	prepare                = dynamic_layer_instance_prepare,
	destroy                = dynamic_layer_instance_destroy,
	destroy_tile_resources = dynamic_tile_resources_destroy,
}

@(private = "file")
dynamic_layer_instance_evaluate :: proc(
	instance: ^Dynamic_Layer_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

@(private = "file")
dynamic_layer_instance_create_tile_resources :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^mln_plugin.Tile_Cx,
	_previous: ^Dynamic_Tile_Resources,
) -> (
	resources: Maybe(Dynamic_Tile_Resources),
	err: mln_plugin.Error,
) {
	tile := cx.tile
	geom := mln_plugin.tile_geometry(tile)
	if geom == nil {
		return nil, nil
	}
	vertex_count := mln_plugin.tile_geometry_vertex_count(geom, mln_plugin.Vertex_Stream_Id(0))
	if vertex_count == 0 {
		return nil, nil
	}
	vb := mln_plugin.tile_geometry_vertices(tile, mln_plugin.Vertex_Stream_Id(0))
	if vb == nil {
		return nil, nil
	}
	defer mln_plugin.vertex_buffer_destroy(vb)
	ib := mln_plugin.tile_geometry_indexes(tile, mln_plugin.Index_Stream_Id(0))
	if ib == nil {
		return nil, nil
	}
	defer mln_plugin.index_buffer_destroy(ib)
	ranges := mln_plugin.tile_geometry_draw_ranges(geom)
	attrs := [?]mln_plugin.Vertex_Attribute{{"pos", .Float2, 0}, {"color", .Float4, 8}}
	bindings := [?]mln_plugin.Vertex_Binding {
		{buffer = vb, stride = VERTEX_STRIDE, first_vertex = 0, attributes = attrs[:]},
	}
	desc := mln_plugin.Mesh_Desc {
		program            = instance.program,
		projection_variant = cx.projection_variant,
		extra_defines      = nil,
		paint_attributes   = nil,
		color_mode         = .Alpha_Blended,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = bindings[:],
		vertex_count       = vertex_count,
		instance_bindings  = nil,
		indexes            = ib,
		ranges             = ranges,
		textures           = nil,
	}
	mesh := mln_plugin.resources_create_mesh(cx.resources, &desc) or_return
	return Dynamic_Tile_Resources{mesh = mesh}, nil
}

@(private = "file")
dynamic_layer_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^mln_plugin.Prepare_Cx(Dynamic_Tile_Resources),
	draws: ^mln_plugin.Draws,
) {
	tile_ids := make([dynamic]mln_plugin.Tile_Id)
	defer delete(tile_ids)
	it := mln_plugin.prepare_cx_tiles(cx)
	for tile in mln_plugin.prepare_cx_tiles_next(&it) {
		append(&tile_ids, mln_plugin.tile_id(tile))
	}
	main_group := mln_plugin.draws_main(draws)
	for tile_id in tile_ids {
		tile_res, err := mln_plugin.prepare_cx_tile_resources(cx, tile_id)
		if err == nil && tile_res != nil {
			options := mln_plugin.Draw_Options {
				order  = mln_plugin.mesh_seq(tile_res.mesh),
				opaque = false,
				depth  = mln_plugin.Depth_Mode_Off{},
				clip   = false,
			}
			_ = mln_plugin.draw_group_push(main_group, tile_res.mesh, options, nil)
		}
	}
}

// ---------------------------------------------------------------------------
// 2. Expression plugins: `"test.double"` and `"test.config-tag"`
// ---------------------------------------------------------------------------

@(private)
Double_Expr :: struct {}

@(private, rodata)
double_expr_type := mln_plugin.Expression_Plugin_Type(Double_Expr) {
	name      = "test.double",
	overloads = double_expr_overloads,
	evaluate  = double_expr_evaluate,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
double_expr_overloads :: proc(plugin: ^Double_Expr, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
	params := slice.clone_to_dynamic([]mln_plugin.Expr_Type{mln_plugin.Expr_Type_Number{}}, allocator)
	return slice.clone(
		[]mln_plugin.Expr_Overload_Desc{{params = params, result = mln_plugin.Expr_Type_Number{}}},
		allocator,
	)
}

@(private = "file")
double_expr_evaluate :: proc(
	plugin: ^Double_Expr,
	_overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	MISMATCH :: "test.double expects one number argument"
	if len(args) != 1 {
		return {}, MISMATCH
	}
	if x, ok := args[0].(f64); ok {
		return x * 2.0, nil
	}
	return {}, MISMATCH
}

@(private)
Config_Tag_Expr :: struct {
	tag:       string, // Owned.
	allocator: runtime.Allocator, // Frees `tag`.
}

@(private = "file")
config_tag_expr_destroy :: proc(plugin: ^Config_Tag_Expr) {
	delete(plugin.tag, plugin.allocator)
	plugin^ = {}
}

@(private, rodata)
config_tag_expr_type := mln_plugin.Expression_Plugin_Type(Config_Tag_Expr) {
	name      = "test.config-tag",
	overloads = config_tag_expr_overloads,
	evaluate  = config_tag_expr_evaluate,
	destroy   = config_tag_expr_destroy,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
config_tag_expr_overloads :: proc(
	plugin: ^Config_Tag_Expr,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	params := make([dynamic]mln_plugin.Expr_Type, allocator)
	return slice.clone(
		[]mln_plugin.Expr_Overload_Desc{{params = params, result = mln_plugin.Expr_Type_String{}}},
		allocator,
	)
}

// The value is a copy of the tag from `allocator`.
@(private = "file")
config_tag_expr_evaluate :: proc(
	plugin: ^Config_Tag_Expr,
	_overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if len(args) != 0 {
		return {}, "test.config-tag takes no arguments"
	}
	return mln_plugin.Expr_Value_String(strings.clone(plugin.tag, allocator)), nil
}

// ---------------------------------------------------------------------------
// 3. Projection plugin: `"test:dynamic-planar"`
// ---------------------------------------------------------------------------

@(private)
Dynamic_Planar_Projection :: struct {}

@(private, rodata)
dynamic_planar_projection_type := mln_plugin.Projection_Plugin_Type(Dynamic_Planar_Projection) {
	desc    = dynamic_planar_projection_desc,
	forward = dynamic_planar_projection_forward,
	inverse = dynamic_planar_projection_inverse,
}

@(private = "file")
dynamic_planar_projection_desc :: proc(plugin: ^Dynamic_Planar_Projection) -> mln_plugin.Projection_Desc {
	return mln_plugin.projection_desc_make(
		"test:dynamic-planar",
		mln_plugin.Tile_Matrix_Set{{-90.0, 90.0}, 180.0},
		{-90.0, 90.0},
	)
}

@(private = "file")
dynamic_planar_projection_forward :: proc(
	plugin: ^Dynamic_Planar_Projection,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	return {coord.longitude, coord.latitude}, true
}

@(private = "file")
dynamic_planar_projection_inverse :: proc(
	plugin: ^Dynamic_Planar_Projection,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	return {point.y, point.x}, true
}

// ---------------------------------------------------------------------------
// Plugin entry point
// ---------------------------------------------------------------------------

// The layer's color and the tag from the plugin's JSON config, or their
// defaults. `tag` is from `allocator`; the caller frees it.
@(private)
parse_config :: proc(
	registrar: ^mln_plugin_c.Plugin_Registrar,
	allocator := context.allocator,
) -> (
	color: mln_plugin.Color,
	tag: string,
	err: mln_plugin.Error,
) {
	value, _ := mln_plugin_c.plugin_registrar_config_json(registrar) or_return
	defer serde_json.value_destroy(&value)
	color = {0.0, 1.0, 0.0, 1.0}
	if channels, ok := serde_json.value_index(value, "color").(serde_json.Array); ok {
		if len(channels) != 4 {
			return {}, "", mln_plugin.error_invalid_argument("config.color must be an array of 4 numbers")
		}
		rgba: [4]f32
		for channel, i in channels {
			number, is_number := serde_json.value_as_f64(channel)
			if !is_number {
				return {}, "", mln_plugin.error_invalid_argumentf("config.color[%d] must be a number", i)
			}
			rgba[i] = f32(number)
		}
		color = {rgba.r, rgba.g, rgba.b, rgba.a}
	}
	tag = serde_json.value_as_str(serde_json.value_index(value, "tag")) or_else "default"
	return color, strings.clone(tag, allocator), nil
}

@(private)
register_dynamic_test_plugin :: proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> (err: mln_plugin.Error) {
	color, tag := parse_config(registrar) or_return
	config_tag := Config_Tag_Expr {
		tag       = tag,
		allocator = context.allocator,
	}
	defer config_tag_expr_destroy(&config_tag)
	mln_plugin_c.plugin_registrar_register_layer(
		registrar,
		Dynamic_Layer_Plugin{color = color, program = nil},
		&dynamic_layer_plugin_type,
	) or_return
	mln_plugin_c.plugin_registrar_register_expression(registrar, Double_Expr{}, &double_expr_type) or_return
	config_tag_expr := config_tag
	config_tag = {} // Moved into the registration.
	mln_plugin_c.plugin_registrar_register_expression(registrar, config_tag_expr, &config_tag_expr_type) or_return
	mln_plugin_c.plugin_registrar_register_projection(
		registrar,
		Dynamic_Planar_Projection{},
		&dynamic_planar_projection_type,
	) or_return
	return nil
}

// The library's entry point.
@(export, link_name = "mln_plugin_entry")
mln_plugin_entry :: proc "c" (
	host: ^mln_plugin_abi.Plugin_Host,
	user_data: rawptr,
	config: mln_plugin_abi.Buffer_View,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	context = support.thread_context(support.process_allocator())
	return mln_plugin_c.run_native_entry(host, user_data, config, out_diagnostic, register_dynamic_test_plugin)
}
