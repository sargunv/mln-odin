package mln_plugins_ngon

import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The style layer type name for `Ngon_Plugin`.
LAYER_TYPE :: "org.maplibre.mlnrs.plugin.ngon"

@(private = "file")
SLOT_RADIUS :: u32(0)
@(private = "file")
SLOT_CORNERS :: u32(1)
@(private = "file")
SLOT_ROTATE :: u32(2)
@(private = "file")
SLOT_COLOR :: u32(3)
@(private = "file")
SLOT_BLUR :: u32(4)
@(private = "file")
SLOT_OPACITY :: u32(5)
@(private = "file")
SLOT_STROKE_WIDTH :: u32(6)
@(private = "file")
SLOT_STROKE_COLOR :: u32(7)
@(private = "file")
SLOT_STROKE_OPACITY :: u32(8)
@(private = "file")
SLOT_TRANSLATE :: u32(9)
@(private = "file")
SLOT_TRANSLATE_ANCHOR :: u32(10)
@(private = "file")
SLOT_PITCH_ALIGNMENT :: u32(11)
@(private = "file")
SLOT_PITCH_SCALE :: u32(12)

@(private = "file")
ALIGNMENT_TWO :: []string{"map", "viewport"}
@(private = "file")
ALIGNMENT_THREE :: []string{"map", "viewport", "auto"}

// Each entry is what `mln_plugin.property_desc_paint_data_driven` or
// `property_desc_paint` returns for it, written out (`transitions` is what
// `mln_plugin.property_default_default_transitions` answers: true for floats,
// colors and vectors, false for enums). Not written after start.
@(private = "file")
ngon_properties := [?]mln_plugin.Property_Desc {
	{
		name = "ngon-radius",
		scope = .Paint,
		data_driven = true,
		attribute_name = "radius",
		default = mln_plugin.Property_Default_Float(5.0),
		transitions = true,
	},
	{
		name = "ngon-corners",
		scope = .Paint,
		data_driven = true,
		attribute_name = "corners",
		default = mln_plugin.Property_Default_Float(5.0),
		transitions = true,
	},
	{
		name = "ngon-rotate",
		scope = .Paint,
		data_driven = true,
		attribute_name = "rotate",
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "ngon-color",
		scope = .Paint,
		data_driven = true,
		attribute_name = "color",
		default = mln_plugin.COLOR_BLACK,
		transitions = true,
	},
	{
		name = "ngon-blur",
		scope = .Paint,
		data_driven = true,
		attribute_name = "blur",
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "ngon-opacity",
		scope = .Paint,
		data_driven = true,
		attribute_name = "opacity",
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{
		name = "ngon-stroke-width",
		scope = .Paint,
		data_driven = true,
		attribute_name = "stroke_width",
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "ngon-stroke-color",
		scope = .Paint,
		data_driven = true,
		attribute_name = "stroke_color",
		default = mln_plugin.COLOR_BLACK,
		transitions = true,
	},
	{
		name = "ngon-stroke-opacity",
		scope = .Paint,
		data_driven = true,
		attribute_name = "stroke_opacity",
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{name = "ngon-translate", scope = .Paint, default = [2]f32{0.0, 0.0}, transitions = true},
	{
		name = "ngon-translate-anchor",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = ALIGNMENT_TWO},
	},
	{
		name = "ngon-pitch-alignment",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = ALIGNMENT_THREE, default_index = 1},
	},
	{name = "ngon-pitch-scale", scope = .Paint, default = mln_plugin.Property_Default_Enum{variants = ALIGNMENT_TWO}},
}

@(private = "file")
EXTENT :: i32(8192)
@(private = "file")
RANGE_QUADS :: int(max(u16)) / 4

// Layer plugin for `org.maplibre.mlnrs.plugin.ngon`, which `register` adds. The
// zero value is ready to add.
Ngon_Plugin :: struct {
	program: Maybe(Ngon_Plugin_Program), // Owned; nil until `init`.
}

// The program and its `ground_depth` slot.
@(private = "file")
Ngon_Plugin_Program :: struct {
	program:           ^mln_plugin.Program, // Owned.
	ground_depth_slot: mln_plugin.Texture_Slot,
}

// Destroys the program.
ngon_plugin_destroy :: proc(plugin: ^Ngon_Plugin) {
	if program, ok := &plugin.program.?; ok {
		mln_plugin.program_destroy(program.program)
	}
	plugin^ = {}
}

// Per-layer render-thread instance for `Ngon_Plugin`.
Ngon_Instance :: struct {
	program:           ^mln_plugin.Program, // Owned.
	ground_depth_slot: mln_plugin.Texture_Slot,
}

// Destroys the program.
ngon_instance_destroy :: proc(instance: ^Ngon_Instance) {
	mln_plugin.program_destroy(instance.program)
	instance^ = {}
}

// Per-tile GPU resources for `Ngon_Instance`.
Ngon_Tile_Resources :: struct {
	mesh:           ^mln_plugin.Mesh, // Owned.
	ground_heights: ^mln_plugin.Ground_Heights, // Owned.
}

// Destroys the mesh, then the ground heights.
ngon_tile_resources_destroy :: proc(resources: ^Ngon_Tile_Resources) {
	mln_plugin.mesh_destroy(resources.mesh)
	mln_plugin.ground_heights_destroy(resources.ground_heights)
	resources^ = {}
}

@(private = "file")
alignment_from_slot :: proc(evaluated: ^mln_plugin.Evaluated_Layer, slot: u32) -> mln_plugin.Alignment {
	return .Map if (mln_plugin.evaluated_layer_paint_enum(evaluated, slot) or_else 0) == 0 else .Viewport
}

// The polygons' centers, as `build_tile_geometry` stored them in the
// geometry's metadata: one native-endian `i16` pair per 4 bytes, a trailing
// partial chunk ignored. Returns memory from `allocator`.
@(private = "file")
decode_centers :: proc(metadata: []u8, allocator := context.allocator) -> [][2]i16 {
	centers := make([dynamic][2]i16, len(metadata) / size_of([2]i16), allocator)
	copy(slice.to_bytes(centers[:]), metadata)
	return centers[:]
}

@(private = "file")
ngon_uniforms :: proc(
	evaluated: ^mln_plugin.Evaluated_Layer,
	tile: ^mln_plugin.Tile,
	geometry: ^mln_plugin.Tile_Geometry,
	frame: ^mln_plugin.Frame,
) -> (
	draw: Ngon_Drawable_Ubo,
	projection: mln_plugin.Projection_Ubo,
	err: mln_plugin.Error,
) {
	view := mln_plugin.frame_view(frame)
	zoom := f32(mln_plugin.view_info(view).zoom)
	frame_info := mln_plugin.frame_info(frame)
	layer_id := mln_plugin.evaluated_layer_id(evaluated)
	translate := mln_plugin.evaluated_layer_paint_vec2(evaluated, SLOT_TRANSLATE) or_return
	translate_anchor := alignment_from_slot(evaluated, SLOT_TRANSLATE_ANCHOR)
	pitch_with_map := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_PITCH_ALIGNMENT) or_return) == 0
	transform := mln_plugin.Tile_Transform {
		translate        = translate,
		translate_anchor = translate_anchor,
	}
	projection = mln_plugin.frame_tile_projection(frame, mln_plugin.tile_draw_id(tile), transform) or_return
	pixels_to_tile_units := mln_plugin.tile_id_pixels_to_tile_units(mln_plugin.tile_id(tile), 1.0, zoom)
	draw = {
		matrix_             = projection.fallback_matrix,
		extrude_scale       = [2]f32{pixels_to_tile_units, pixels_to_tile_units} if pitch_with_map else frame_info.pixels_to_gl_units,
		radius_t            = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_RADIUS,
			zoom,
		),
		corners_t           = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_CORNERS,
			zoom,
		),
		rotate_t            = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_ROTATE,
			zoom,
		),
		color_t             = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_COLOR,
			zoom,
		),
		blur_t              = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_BLUR,
			zoom,
		),
		opacity_t           = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_OPACITY,
			zoom,
		),
		stroke_width_t      = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_STROKE_WIDTH,
			zoom,
		),
		stroke_color_t      = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_STROKE_COLOR,
			zoom,
		),
		stroke_opacity_t    = mln_plugin.tile_geometry_binder_interpolation_factor(
			geometry,
			layer_id,
			SLOT_STROKE_OPACITY,
			zoom,
		),
		globe_extrude_scale = mln_plugin.view_globe_extrude_scale(view, mln_plugin.tile_id(tile)),
	}
	return draw, projection, nil
}

@(private = "file")
ngon_props :: proc(
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	props: Ngon_Evaluated_Props_Ubo,
	err: mln_plugin.Error,
) {
	color := mln_plugin.color_to_premultiplied(mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_COLOR) or_return)
	stroke_color := mln_plugin.color_to_premultiplied(
		mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_STROKE_COLOR) or_return,
	)
	scale_with_map := i32((mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_PITCH_SCALE) or_return) == 0)
	pitch_with_map := i32((mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_PITCH_ALIGNMENT) or_return) == 0)
	return {
			color = color,
			stroke_color = stroke_color,
			radius = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_RADIUS) or_return,
			corners = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_CORNERS) or_return,
			rotate = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_ROTATE) or_return,
			blur = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_BLUR) or_return,
			opacity = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_return,
			stroke_width = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_STROKE_WIDTH) or_return,
			stroke_opacity = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_STROKE_OPACITY) or_return,
			scale_with_map = scale_with_map,
			pitch_with_map = pitch_with_map,
		},
		nil
}

// The type of `Ngon_Plugin`, which `register` adds. Not written after start.
ngon_plugin_type := mln_plugin.Layer_Plugin_Type(Ngon_Plugin, Ngon_Instance, Ngon_Tile_Resources) {
	instance_type       = &ngon_instance_type,
	desc                = ngon_plugin_desc,
	init                = ngon_plugin_init,
	create_instance     = ngon_plugin_create_instance,
	build_tile_geometry = ngon_plugin_build_tile_geometry,
	query_radius        = ngon_plugin_query_radius,
	destroy             = ngon_plugin_destroy,
}

@(private = "file", rodata)
ngon_instance_type := mln_plugin.Layer_Instance_Type(Ngon_Instance, Ngon_Tile_Resources) {
	evaluate               = ngon_instance_evaluate,
	create_tile_resources  = ngon_instance_create_tile_resources,
	prepare                = ngon_instance_prepare,
	hit                    = ngon_instance_hit,
	destroy                = ngon_instance_destroy,
	destroy_tile_resources = ngon_tile_resources_destroy,
}

@(private = "file")
ngon_plugin_desc :: proc(plugin: ^Ngon_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = LAYER_TYPE,
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Stands_Hiding_Behind_Ground,
		properties = ngon_properties[:],
	}
}

@(private = "file")
ngon_plugin_init :: proc(plugin: ^Ngon_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	program := create_program(host) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}
	ground_depth_slot := mln_plugin.program_texture_slot(program, "ground_depth") or_return
	ngon_plugin_destroy(plugin)
	plugin.program = Ngon_Plugin_Program {
		program           = program,
		ground_depth_slot = ground_depth_slot,
	}
	return nil
}

@(private = "file")
ngon_plugin_create_instance :: proc(
	plugin: ^Ngon_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Ngon_Instance,
	err: mln_plugin.Error,
) {
	program, ok := &plugin.program.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("NgonPlugin::init must run before create_instance")
	}
	return {program = mln_plugin.program_clone(program.program), ground_depth_slot = program.ground_depth_slot}, nil
}

@(private = "file")
ngon_plugin_build_tile_geometry :: proc(
	plugin: ^Ngon_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	all := mln_plugin.tile_build_cx_mode(cx) == .Tile
	in_tile :: proc(p: [2]i16) -> bool {
		return 0 <= p.x && i32(p.x) < EXTENT && 0 <= p.y && i32(p.y) < EXTENT
	}
	// Doubled, with a flag in the low bit, from the nearest tile coordinate
	// that an `i16` holds doubled.
	double :: proc(v: i16) -> i16 {
		return clamp(v, min(i16) / 2, max(i16) / 2) * 2
	}
	vertices := make([dynamic][2]i16)
	defer delete(vertices)
	centers := make([dynamic][2]i16)
	defer delete(centers)
	indexes := make([dynamic]u16)
	defer delete(indexes)

	feature_count := mln_plugin.tile_build_cx_feature_count(cx)
	for i in 0 ..< feature_count {
		info := mln_plugin.tile_build_cx_load_feature(cx, i) or_return
		defer mln_plugin.loaded_feature_info_destroy(&info)
		for ring_idx in 0 ..< info.ring_count {
			ring := mln_plugin.tile_build_cx_feature_ring(cx, ring_idx)
			if ring == nil {
				continue
			}
			for p in ring {
				if !all && !in_tile(p) {
					continue
				}
				x, y := double(p.x), double(p.y)
				first := u16(4 * (len(vertices) / 4 % RANGE_QUADS))
				quad := [4][2]i16{{x, y}, {x | 1, y}, {x | 1, y | 1}, {x, y | 1}}
				for corner in quad {
					append(&vertices, corner)
					append(&centers, [2]i16{corner[0] >> 1, corner[1] >> 1})
				}
				append(&indexes, first + 0, first + 1, first + 2, first + 0, first + 3, first + 2)
			}
		}
		mln_plugin.tile_build_cx_populate_binders(cx, len(vertices)) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
	}

	if len(indexes) == 0 {
		return nil
	}

	_ = mln_plugin.tile_geometry_builder_add_vertices(
		out,
		slice.to_bytes(vertices[:]),
		len(vertices),
		size_of([2]i16),
	) or_return
	_ = mln_plugin.tile_geometry_builder_add_indexes(out, indexes[:]) or_return
	quads := len(vertices) / 4
	for first := 0; first < quads; first += RANGE_QUADS {
		mln_plugin.tile_geometry_builder_add_draw_range(
			out,
			{
				first_index = u32(6 * first),
				index_count = u32(6 * min(RANGE_QUADS, quads - first)),
				base_vertex = i32(4 * first),
				instance_count = 1,
			},
		) or_return
	}
	mln_plugin.tile_geometry_builder_set_metadata(out, slice.to_bytes(centers[:])) or_return
	return nil
}

@(private = "file")
ngon_plugin_query_radius :: proc(
	plugin: ^Ngon_Plugin,
	geometry: ^mln_plugin.Tile_Geometry,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> f32 {
	layer_id := mln_plugin.evaluated_layer_id(evaluated)
	radius := f32(5.0)
	if value, ok := mln_plugin.tile_geometry_binder_statistics_max_f32(geometry, layer_id, SLOT_RADIUS); ok {
		radius = value
	} else if mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_RADIUS) {
		radius = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_RADIUS) or_else 5.0
	}
	stroke := f32(0.0)
	if value, ok := mln_plugin.tile_geometry_binder_statistics_max_f32(geometry, layer_id, SLOT_STROKE_WIDTH); ok {
		stroke = value
	} else if mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_STROKE_WIDTH) {
		stroke = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_STROKE_WIDTH) or_else 0.0
	}
	translate := mln_plugin.evaluated_layer_paint_vec2(evaluated, SLOT_TRANSLATE) or_else {}
	return support.max_num(radius, 0.0) + 2.0 * support.max_num(stroke, 0.0) + support.hypot(translate.x, translate.y)
}

@(private = "file")
ngon_instance_evaluate :: proc(instance: ^Ngon_Instance, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	evaluated := mln_plugin.evaluate_cx_evaluated(cx)
	sized :=
		(mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_RADIUS, 1.0) or_else 1.0) > 0.0 ||
		(mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_STROKE_WIDTH, 1.0) or_else 1.0) > 0.0
	colored :=
		(mln_plugin.evaluated_layer_paint_color_constant_or(evaluated, SLOT_COLOR, mln_plugin.COLOR_BLACK) or_else mln_plugin.COLOR_BLACK).a >
			0.0 ||
		(mln_plugin.evaluated_layer_paint_color_constant_or(evaluated, SLOT_STROKE_COLOR, mln_plugin.COLOR_BLACK) or_else mln_plugin.COLOR_BLACK).a >
			0.0
	opaque :=
		(mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_OPACITY, 1.0) or_else 1.0) > 0.0 ||
		(mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_STROKE_OPACITY, 1.0) or_else 1.0) > 0.0
	if !sized || !colored || !opaque {
		return {}
	}
	return {passes = {.Translucent}}
}

// `previous` is unused (nil: none).
@(private = "file")
ngon_instance_create_tile_resources :: proc(
	instance: ^Ngon_Instance,
	cx: ^mln_plugin.Tile_Cx,
	previous: ^Ngon_Tile_Resources,
) -> (
	resources: Maybe(Ngon_Tile_Resources),
	err: mln_plugin.Error,
) {
	tile := cx.tile
	if !mln_plugin.tile_has_data_for_pass(tile, .Translucent) {
		return nil, nil
	}
	geometry := mln_plugin.tile_geometry(tile)
	if geometry == nil {
		return nil, nil
	}
	vertex_count := mln_plugin.tile_geometry_vertex_count(geometry, mln_plugin.Vertex_Stream_Id(0))
	index_count := mln_plugin.tile_geometry_index_count(geometry, mln_plugin.Index_Stream_Id(0))
	if vertex_count == 0 || index_count == 0 {
		return nil, nil
	}
	vertices := mln_plugin.tile_geometry_vertices(tile, mln_plugin.Vertex_Stream_Id(0))
	if vertices == nil {
		return nil, nil
	}
	defer mln_plugin.vertex_buffer_destroy(vertices)
	indexes := mln_plugin.tile_geometry_indexes(tile, mln_plugin.Index_Stream_Id(0))
	if indexes == nil {
		return nil, nil
	}
	defer mln_plugin.index_buffer_destroy(indexes)
	res := cx.resources
	paint := mln_plugin.tile_paint_attributes(tile, res, cx.evaluated)
	defer mln_plugin.paint_attributes_destroy(paint)
	attrs := [?]mln_plugin.Vertex_Attribute{{"pos", .Short2, 0}}
	bindings := [?]mln_plugin.Vertex_Binding{{buffer = vertices, stride = size_of([2]i16), attributes = attrs[:]}}
	desc := mln_plugin.Mesh_Desc {
		program            = instance.program,
		projection_variant = cx.projection_variant,
		paint_attributes   = paint,
		color_mode         = .Alpha_Blended,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = bindings[:],
		vertex_count       = vertex_count,
		indexes            = indexes,
		ranges             = mln_plugin.tile_geometry_draw_ranges(geometry),
	}
	mesh := mln_plugin.resources_create_mesh(res, &desc) or_return
	defer if err != nil {
		mln_plugin.mesh_destroy(mesh)
	}
	ground_heights := mln_plugin.resources_create_ground_heights(res) or_return
	return Ngon_Tile_Resources{mesh = mesh, ground_heights = ground_heights}, nil
}

@(private = "file")
ngon_instance_prepare :: proc(
	instance: ^Ngon_Instance,
	cx: ^mln_plugin.Prepare_Cx(Ngon_Tile_Resources),
	draws: ^mln_plugin.Draws,
) {
	evaluated := cx.evaluated
	frame := cx.frame
	ground_depth := mln_plugin.frame_ground_depth_texture(frame)
	defer mln_plugin.texture_destroy(ground_depth)
	tile_count := mln_plugin.prepare_cx_tile_count(cx)

	main_group := mln_plugin.draws_main(draws)
	for idx in 0 ..< tile_count {
		tile := mln_plugin.prepare_cx_tile(cx, idx)
		if tile == nil {
			continue
		}
		if !mln_plugin.tile_has_data_for_pass(tile, .Translucent) {
			continue
		}
		geometry := mln_plugin.tile_geometry(tile)
		if geometry == nil {
			continue
		}
		tile_id := mln_plugin.tile_id(tile)
		draw_id := mln_plugin.tile_draw_id(tile)
		changes := mln_plugin.prepare_cx_take_tile_changes(cx, tile_id)
		tile_res, res, res_err := mln_plugin.prepare_cx_tile_resources_and_allocator(cx, tile_id)
		if res_err != nil || tile_res == nil {
			continue
		}
		if .Paint in changes {
			if paint := mln_plugin.tile_paint_attributes(tile, res, evaluated); paint != nil {
				defer mln_plugin.paint_attributes_destroy(paint)
				_ = mln_plugin.mesh_set_paint(tile_res.mesh, res, paint)
			}
		}
		centers := decode_centers(mln_plugin.tile_geometry_metadata(geometry))
		defer delete(centers, context.allocator)
		_ = mln_plugin.ground_heights_apply(
			tile_res.ground_heights,
			tile_res.mesh,
			res,
			frame,
			draw_id,
			"ground_height",
			centers,
		)
		_ = mln_plugin.mesh_set_texture(tile_res.mesh, res, instance.ground_depth_slot, ground_depth)
		if draw_ubo, projection, err := ngon_uniforms(evaluated, tile, geometry, frame); err == nil {
			_ = mln_plugin.draw_group_push_at(
				main_group,
				tile_res.mesh,
				draw_id,
				&projection,
				{},
				[][]u8{mem.ptr_to_bytes(&draw_ubo)},
			)
		}
	}
	if props_ubo, err := ngon_props(evaluated); err == nil {
		_ = mln_plugin.draw_group_set_block(main_group, instance.program, "props", mem.ptr_to_bytes(&props_ubo))
	}
}

@(private = "file")
ngon_instance_hit :: proc(instance: ^Ngon_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
	info := mln_plugin.hit_cx_info(cx)
	evaluated := mln_plugin.hit_cx_evaluated(cx)
	view := mln_plugin.hit_cx_view(cx)
	translate := mln_plugin.evaluated_layer_paint_vec2(evaluated, SLOT_TRANSLATE) or_else {}
	anchor := alignment_from_slot(evaluated, SLOT_TRANSLATE_ANCHOR)
	translated, translated_err := mln_plugin.hit_cx_translated_query_geometry(cx, translate, anchor)
	if translated_err != nil {
		translated = slice.clone(info.query_geometry)
	}
	defer delete(translated, context.allocator)

	shape := Shape {
		corners      = corners(mln_plugin.hit_cx_eval_paint_f32(cx, SLOT_CORNERS) or_else 5.0),
		radius       = support.max_num(mln_plugin.hit_cx_eval_paint_f32(cx, SLOT_RADIUS) or_else 5.0, 0.0),
		stroke_width = support.max_num(mln_plugin.hit_cx_eval_paint_f32(cx, SLOT_STROKE_WIDTH) or_else 0.0, 0.0),
		rotate       = math.to_radians(mln_plugin.hit_cx_eval_paint_f32(cx, SLOT_ROTATE) or_else 0.0),
	}
	outer_radius := shape_outer_radius(&shape)

	align_with_map := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_PITCH_ALIGNMENT) or_else 1) == 0
	viewport_query := make([dynamic][2]f32, 0, len(translated))
	defer delete(viewport_query)
	if align_with_map {
		for p in translated {
			append(&viewport_query, ([2]f32)(p))
		}
	} else if info.has_ground {
		height := f64(mln_plugin.view_info(view).height)
		for p in info.screen_geometry {
			append(&viewport_query, [2]f32{f32(p.x), f32(height - p.y)})
		}
	} else {
		for p in translated {
			at := mln_plugin.hit_cx_viewport_point(cx, f64(p.x), f64(p.y), 0.0) or_continue
			append(&viewport_query, at)
		}
	}

	base_size := outer_radius * (info.pixels_to_tile_units if align_with_map else 1.0)
	drawn_translation := mln_plugin.view_tile_unit_translation(view, info.tile_id, translate, anchor) or_else {}
	pitch_scale := alignment_from_slot(evaluated, SLOT_PITCH_SCALE)
	pitch_alignment := mln_plugin.Alignment.Map if align_with_map else mln_plugin.Alignment.Viewport

	for ring_idx in 0 ..< info.feature_ring_count {
		ring := mln_plugin.hit_cx_feature_ring(cx, ring_idx)
		if ring == nil {
			continue
		}
		for point in ring {
			elevation := mln_plugin.hit_cx_ground_height(cx, point)
			p := ([2]f32)(point)
			drawn := p + drawn_translation

			plane: [dynamic][2]f32
			defer delete(plane)
			query := viewport_query[:]
			if align_with_map && info.has_ground {
				geometry, geometry_err := mln_plugin.hit_cx_plane_geometry(cx, elevation, translate, anchor)
				defer delete(geometry, context.allocator)
				plane = make([dynamic][2]f32, 0, len(geometry))
				if geometry_err == nil {
					for p in geometry {
						append(&plane, ([2]f32)(p))
					}
				}
				query = plane[:]
			}

			center: [2]f32
			if align_with_map {
				center = p
			} else if info.has_ground {
				center = mln_plugin.hit_cx_viewport_point(cx, f64(drawn.x), f64(drawn.y), elevation) or_continue
			} else {
				center = mln_plugin.hit_cx_viewport_point(cx, f64(p.x), f64(p.y), 0.0) or_continue
			}

			size := base_size
			if align_with_map {
				size = base_size * f32(mln_plugin.hit_cx_map_aligned_scale_at(cx, f64(drawn.x), f64(drawn.y)))
			}
			size = mln_plugin.hit_cx_pitch_scaled_size(cx, size, point, elevation, pitch_scale, pitch_alignment)
			outline := shape_outline(&shape, center, size, !align_with_map)
			defer delete(outline, context.allocator)

			if polygons_intersect(query, outline) &&
			   mln_plugin.hit_cx_shows(cx, f64(drawn.x), f64(drawn.y), elevation) {
				return mln_plugin.Hit_In_Place{}
			}
		}
	}
	return mln_plugin.Hit_Miss{}
}

// The corners of a polygon whose `ngon-corners` is `value`.
@(private = "file")
corners :: proc(value: f32) -> u32 {
	return support.saturating_cast(u32, support.clamp_nan(support.round(value), 3.0, 360.0))
}

// A feature's polygon, in pixels.
@(private)
Shape :: struct {
	corners:      u32,
	radius:       f32,
	stroke_width: f32,
	// Radians clockwise.
	rotate:       f32,
}

// The distance from the center to the corners of the stroke's outer
// edge, which is as far from each edge of the fill as the stroke is
// wide.
@(private)
shape_outer_radius :: proc(shape: ^Shape) -> f32 {
	return shape.radius + shape.stroke_width / math.cos(f32(math.PI) / f32(shape.corners))
}

// The corners of the stroke's outer edge around `center`, `size` from
// it, in a plane whose y goes up for `y_up` and else down. The first
// corner is on top, turned by the rotation clockwise. Returns memory from
// `allocator`.
@(private)
shape_outline :: proc(
	shape: ^Shape,
	center: [2]f32,
	size: f32,
	y_up: bool,
	allocator := context.allocator,
) -> [][2]f32 {
	up := f32(1.0) if y_up else f32(-1.0)
	outline := make([dynamic][2]f32, 0, int(shape.corners), allocator)
	for i in 0 ..< shape.corners {
		angle := shape.rotate + 2.0 * f32(math.PI) * f32(i) / f32(shape.corners)
		sin, cos := support.sin_cos(angle)
		append(&outline, center + size * [2]f32{sin, up * cos})
	}
	return outline[:]
}

@(private)
polygons_intersect :: proc(a, b: [][2]f32) -> bool {
	if len(a) == 0 || len(b) == 0 {
		return false
	}
	for p in a {
		if ring_contains(b, p) {
			return true
		}
	}
	for p in b {
		if ring_contains(a, p) {
			return true
		}
	}
	return rings_cross(a, b)
}

@(private = "file")
ring_contains :: proc(ring: [][2]f32, p: [2]f32) -> bool {
	inside := false
	j := max(len(ring) - 1, 0)
	for pi, i in ring {
		pj := ring[j]
		if ((pi.y > p.y) != (pj.y > p.y)) && (p.x < (pj.x - pi.x) * (p.y - pi.y) / (pj.y - pi.y) + pi.x) {
			inside = !inside
		}
		j = i
	}
	return inside
}

@(private = "file")
rings_cross :: proc(a, b: [][2]f32) -> bool {
	for i in 0 ..< len(a) {
		a0, a1 := a[i], a[(i + 1) % len(a)]
		for j in 0 ..< len(b) {
			b0, b1 := b[j], b[(j + 1) % len(b)]
			if segments_intersect(a0, a1, b0, b1) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
segments_intersect :: proc(a0, a1, b0, b1: [2]f32) -> bool {
	r := a1 - a0
	s := b1 - b0
	denom := linalg.cross(r, s)
	if denom == 0.0 {
		return false
	}
	qp := b0 - a0
	t := linalg.cross(qp, s) / denom
	u := linalg.cross(qp, r) / denom
	return 0.0 <= t && t <= 1.0 && 0.0 <= u && u <= 1.0
}
