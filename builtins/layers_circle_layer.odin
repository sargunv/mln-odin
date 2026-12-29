package mln_builtins

import "base:runtime"
import "core:slice"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The slot of the programs' `ground_depth`.
// `port__layers__circle__const_asserts` checks it against the programs.
@(private = "file")
GROUND_DEPTH_SLOT :: mln_gfx.Texture_Slot(1)

when ODIN_TEST {
	// The circle's `GROUND_DEPTH_SLOT`, which other layer types' files have
	// too, for the test that checks it.
	@(private)
	CIRCLE_GROUND_DEPTH_SLOT :: GROUND_DEPTH_SLOT
}

// The pass the layer's draws draw in.
@(private = "file")
RENDER_PASS :: mln_engine.Pass.Translucent

// Where `p`, in tile units, `elevation` meters up, shows in the view of
// `region`, in whole pixels from its bottom left.
@(private = "file", require_results)
project_point :: proc(region: ^mln_engine.Query_Region, p: [2]f64, elevation: f64) -> mln_style.Geometry_Coordinate {
	pos := mln_engine.query_region_viewport_point(region, p, elevation)
	return {support.saturating_cast(i16, pos.x), support.saturating_cast(i16, pos.y)}
}

// `screen`, points from the top left of a view of `size`, in pixels from
// its bottom left. Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
viewport_geometry :: proc(
	screen: []mln_engine.Screen_Coordinate,
	size: mln_style.Size,
	allocator := context.allocator,
) -> mln_style.Geometry_Coordinates {
	height := f64(size.height)
	geometry := make(mln_style.Geometry_Coordinates, 0, len(screen), allocator)
	for p in screen {
		append(
			&geometry,
			mln_style.Geometry_Coordinate {
				support.saturating_cast(i16, p.x),
				support.saturating_cast(i16, height - p.y),
			},
		)
	}
	return geometry
}

// Builds the per-instance paint binding for `programs_circle_grid`: reuses the
// quad paint buffer at `4 * stride` when within WebGL's 255-byte stride limit,
// or uploads a compact per-point buffer at `stride` when `4 * stride > 255`.
//
// Takes ownership of `paint`, which the result replaces; free the result with
// `mln_engine.vertex_binding_destroy`.
@(private = "file", require_results)
grid_paint_binding :: proc(
	res: ^mln_engine.Resources,
	bucket: ^Circle_Bucket,
	layer_id: string,
	binders: ^Circle_Binders,
	paint: mln_engine.Vertex_Binding,
) -> mln_engine.Vertex_Binding {
	stride := int(paint.stride)
	if !needs_compact_quad_paint(stride) {
		return per_quad(paint)
	}
	buffer: mln_engine.Vertex_Buffer
	if circle_binders_depends_on_feature_state(binders) {
		compact := compact_quad_bytes(
			mln_engine.geometry_list_data(&binders.interleaved_vertex_buffer.shared_vertex_vector),
			stride,
		)
		defer delete(compact)
		buffer = mln_engine.resources_vertices(res, compact[:])
	} else if bytes, kept := bucket.compact_paint[layer_id]; kept {
		buffer = mln_engine.resources_vertices(res, bytes[:])
	} else {
		return per_quad(paint)
	}
	defer mln_engine.vertex_buffer_destroy(&buffer)
	return mln_engine.vertex_binding_with_buffer(paint, &buffer)
}

// A tile's draw that `render_circle_layer_prepare` pushes as draws of runs
// of its segments. Free it with `tile_draw_destroy`.
@(private = "file")
Tile_Draw :: struct {
	mesh:       mln_engine.Objects_Mesh, // Owned.
	tile_id:    mln_engine.Overscaled_Tile_ID,
	projection: mln_gfx.Projection_UBO,
	block:      Circle_Drawable_UBO,
}

@(private = "file")
tile_draw_destroy :: proc(self: ^Tile_Draw) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	self^ = {}
}

// A segment of the draw of the tile at `tile` among a frame's
// `Tile_Draw`s, and its sort key.
@(private = "file")
Sorted_Segment :: struct {
	sort_key: f32,
	tile:     int,
	segment:  int,
}

// Made by the `new` of its table, `render_circle_layer_type`; free it with
// `render_circle_layer_destroy`.
@(private)
Render_Circle_Layer :: struct {
	// Shared 3 by 3 grid template instanced for large map-aligned circles on
	// the globe, created on first use.
	grid:     Maybe(Point_Grid_Template), // Owned.
	// The frame's tiles' draws and their segments, kept from frame to
	// frame for their memory.
	tiles:    [dynamic]Tile_Draw, // Owned.
	segments: [dynamic]Sorted_Segment, // Owned.
}

@(private = "file")
render_circle_layer_destroy :: proc(self: ^Render_Circle_Layer) {
	if grid, ok := &self.grid.?; ok {
		point_grid_template_destroy(grid)
	}
	support.destroy_list(&self.tiles, tile_draw_destroy)
	delete(self.segments)
	self^ = {}
}

// The block of the draw of `tile_id`, whose bucket's binders are
// `binders`, with the layer's values `layer`: the scales of
// its circles' extrusion, and the interpolation of the layer's values;
// and its projection.
@(private = "file", require_results)
render_circle_layer_uniforms :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Circle),
	tile_id: mln_engine.Overscaled_Tile_ID,
	binders: ^Circle_Binders,
	frame: ^mln_engine.Layer_Frame,
) -> (
	draw_ubo: Circle_Drawable_UBO,
	projection: mln_gfx.Projection_UBO,
) {
	evaluated := &layer.paint
	zoom := f32(mln_engine.view_zoom(frame.view))
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
	transform := mln_engine.TILE_TRANSFORM_NONE
	transform.translate = mln_style.evaluated_uniform(&evaluated.circle_translate)
	transform.anchor = mln_style.evaluated_uniform(&evaluated.circle_translate_anchor)
	projection = mln_engine.tile_projection_ubo(unwrapped, frame, transform)

	pitch_with_map := mln_style.evaluated_uniform(&evaluated.circle_pitch_alignment) == .Map
	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(unwrapped, 1.0, zoom)
	draw_ubo = {
		extrude_scale       = {pixels_to_tile_units, pixels_to_tile_units} if pitch_with_map else frame.pixels_to_gl_units,
		color_t             = mln_engine.paint_property_binder_interpolation_factor(&binders.circle_color, zoom),
		radius_t            = mln_engine.paint_property_binder_interpolation_factor(&binders.circle_radius, zoom),
		blur_t              = mln_engine.paint_property_binder_interpolation_factor(&binders.circle_blur, zoom),
		opacity_t           = mln_engine.paint_property_binder_interpolation_factor(&binders.circle_opacity, zoom),
		stroke_color_t      = mln_engine.paint_property_binder_interpolation_factor(
			&binders.circle_stroke_color,
			zoom,
		),
		stroke_width_t      = mln_engine.paint_property_binder_interpolation_factor(
			&binders.circle_stroke_width,
			zoom,
		),
		stroke_opacity_t    = mln_engine.paint_property_binder_interpolation_factor(
			&binders.circle_stroke_opacity,
			zoom,
		),
		globe_extrude_scale = mln_engine.globe_extrude_scale(frame.view, unwrapped),
	}
	return draw_ubo, projection
}

// The block of the layer's values that its draws share.
@(private = "file", require_results)
render_circle_layer_props :: proc(layer: ^mln_engine.Evaluated_Layer(mln_style.Circle)) -> Circle_Evaluated_Props_UBO {
	evaluated := &layer.paint
	return {
		color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.circle_color)),
		stroke_color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.circle_stroke_color)),
		radius = mln_style.evaluated_uniform(&evaluated.circle_radius),
		blur = mln_style.evaluated_uniform(&evaluated.circle_blur),
		opacity = mln_style.evaluated_uniform(&evaluated.circle_opacity),
		stroke_width = mln_style.evaluated_uniform(&evaluated.circle_stroke_width),
		stroke_opacity = mln_style.evaluated_uniform(&evaluated.circle_stroke_opacity),
		scale_with_map = i32(mln_style.evaluated_uniform(&evaluated.circle_pitch_scale) == .Map),
		pitch_with_map = i32(mln_style.evaluated_uniform(&evaluated.circle_pitch_alignment) == .Map),
		lighting_mix = support.clamp_nan(mln_style.evaluated_uniform(&evaluated.circle_lighting_mix), 0.0, 1.0),
	}
}

@(private = "file")
Input :: mln_engine.Features(Circle_Layout, mln_style.Circle, Circle_Bucket)

// The table of `Render_Circle_Layer`. Not written after start.
@(private)
render_circle_layer_type := mln_engine.Layer_Type(Render_Circle_Layer, mln_style.Circle, Input, Point_Draw) {
	style = &mln_style.circle_style_layer_type,
	layout = &circle_layout_type,
	TERRAIN = mln_engine.Render_Layer_Ground_Depth.Occlusion,
	RETAIN_DRAWS = true,
	new = render_circle_layer_make,
	evaluate = render_circle_layer_evaluate,
	shaders = render_circle_layer_shaders,
	tile = render_circle_layer_tile,
	prepare = render_circle_layer_prepare,
	query_radius = proc(
		data: mln_engine.Layer_Bucket(mln_style.Circle, Circle_Bucket),
		layer: ^mln_engine.Evaluated_Layer(mln_style.Circle),
	) -> f32 {
		return circle_bucket_query_radius(data.bucket, layer)
	},
	hit = render_circle_layer_hit,
	destroy = render_circle_layer_destroy,
	destroy_tile = point_draw_destroy,
}

@(private = "file")
render_circle_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Circle),
	allocator: runtime.Allocator,
) -> Render_Circle_Layer {
	return {tiles = make([dynamic]Tile_Draw, allocator), segments = make([dynamic]Sorted_Segment, allocator)}
}

@(private = "file")
render_circle_layer_evaluate :: proc(
	self: ^Render_Circle_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Circle),
) -> mln_engine.Evaluation {
	evaluated := &cx.evaluated.paint
	black := mln_style.COLOR_BLACK
	if (mln_style.evaluated_constant_or(&evaluated.circle_radius, 1.0) > 0.0 ||
		   mln_style.evaluated_constant_or(&evaluated.circle_stroke_width, 1.0) > 0.0) &&
	   (mln_style.evaluated_constant_or(&evaluated.circle_color, black).a > 0.0 ||
			   mln_style.evaluated_constant_or(&evaluated.circle_stroke_color, black).a > 0.0) &&
	   (mln_style.evaluated_constant_or(&evaluated.circle_opacity, 1.0) > 0.0 ||
			   mln_style.evaluated_constant_or(&evaluated.circle_stroke_opacity, 1.0) > 0.0) {
		evaluation := mln_engine.EVALUATION_TRANSLUCENT
		evaluation.lighting_mix = mln_style.evaluated_uniform(&evaluated.circle_lighting_mix)
		return evaluation
	}
	return mln_engine.EVALUATION_NONE
}

// The circles' shader, of the variant that reads the constant paint
// values from uniforms.
@(private = "file")
render_circle_layer_shaders :: proc(self: ^Render_Circle_Layer, cx: ^mln_engine.Shaders_Cx(mln_style.Circle)) {
	uniforms := circle_binders_uniforms(&cx.values.evaluated.paint)
	key := mln_engine.resources_shader_key(&cx.res, &programs_circle, uniforms, cx.projection)
	mln_engine.shaders_cx_add(cx, key)
}

// The draw of a tile's circles. Takes ownership of `previous`, which it drops.
@(private = "file")
render_circle_layer_tile :: proc(
	self: ^Render_Circle_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Circle),
	tile: mln_engine.Frame_Tile(Input),
	data: mln_engine.Layer_Bucket(mln_style.Circle, Circle_Bucket),
	previous: Maybe(Point_Draw),
) -> Maybe(Point_Draw) {
	previous := previous
	defer if draw, ok := &previous.?; ok {
		point_draw_destroy(draw)
	}
	render_data, drawn := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS)
	if !drawn {
		return nil
	}
	bucket := render_data.bucket
	binders := mln_engine.layer_binders_get(
		&bucket.paint_property_binders,
		mln_style.erased_layer_style_base(cx.base.style).id,
	)
	if binders == nil {
		return nil
	}
	geometry := &render_data.contents.bucket_geometry
	if mln_engine.geometry_list_is_empty(&bucket.vertices) {
		return nil
	}
	vertices, has_vertices := mln_engine.bucket_vertices(geometry, &bucket.vertices)
	if !has_vertices {
		return nil
	}
	defer mln_engine.vertex_buffer_destroy(&vertices)
	res := &cx.res
	indexes := mln_engine.resources_quad_indexes(res)
	paint := circle_binders_bind_paint(binders, res, geometry, &cx.values.evaluated.paint)
	defer mln_engine.paint_attributes_destroy(&paint)
	vertex_count := 0 if len(bucket.segments) == 0 else mln_engine.geometry_list_len(&bucket.vertices)
	shader := mln_engine.resources_shader_key(res, &programs_circle, paint.uniforms, cx.base.projection_variant)
	bindings := make([dynamic]mln_engine.Vertex_Binding, 0, 2)
	append(
		&bindings,
		mln_engine.vertex_binding_of(Circle_Layout_Vertex, &vertices, circle_layout_vertex_attributes[:]),
	)
	if binding, ok := paint.vertices.?; ok {
		append(&bindings, binding)
		paint.vertices = nil
	}
	ranges := make([dynamic]mln_engine.Draw_Range, 0, len(bucket.segments))
	for &segment in bucket.segments {
		append(&ranges, segment_base_range(&segment))
	}
	mesh := mln_engine.resources_mesh(
		res,
		{
			shader = shader,
			color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = bindings,
			vertex_count = vertex_count,
			indexes = indexes,
			ranges = ranges,
		},
	)
	return Point_Draw{quad = mesh}
}

// Pushes the frame's draws of the layer: the segments of all its tiles'
// draws in `circle-sort-key` order, so a circle draws over those of
// lower keys in every tile. Segments of one key draw in the tiles'
// order, and a run of one tile's segments in one draw: without a sort
// key, one draw of each tile.
@(private = "file")
render_circle_layer_prepare :: proc(
	self: ^Render_Circle_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Circle, Point_Draw),
	render_tiles: []mln_engine.Frame_Tile(Input),
	out: ^mln_engine.Draws,
) {
	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	layer := cx.values.evaluated
	evaluated := &layer.paint
	pitch_with_map := mln_style.evaluated_uniform(&evaluated.circle_pitch_alignment) == .Map
	// Over terrain, the circles stand on the frame's ground and hide
	// behind it.
	ground := cx.frame.ground
	tiles, segments := &self.tiles, &self.segments
	for tile in render_tiles {
		tile_id := mln_engine.frame_tile_id(tile)
		render_data := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS) or_continue
		bucket := render_data.bucket
		binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer_id)
		if binders == nil {
			continue
		}
		changes, draw := mln_engine.tile_map_take_changes(cx.tiles, tile_id) or_continue
		res := &cx.res
		geometry := &render_data.contents.bucket_geometry
		if changes.paint {
			attributes := circle_binders_bind_paint(binders, res, geometry, evaluated)
			defer mln_engine.paint_attributes_destroy(&attributes)
			if paint, ok := &attributes.vertices.?; ok {
				env := Grid_Paint_Env{bucket, layer_id, binders, paint}
				point_draw_set_paint(draw, res, paint, grid_paint_binding_call, &env)
			}
		}
		point_draw_stand(
			draw,
			res,
			ground,
			mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
			"ground_height",
			bucket.centers[:],
		)
		draw_ubo, projection := render_circle_layer_uniforms(layer, tile_id, binders, cx.frame)
		max_radius :=
			binders.circle_radius.statistics.max.? or_else mln_style.evaluated_constant_or(
				&evaluated.circle_radius,
				mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_RADIUS,
			)
		max_stroke :=
			binders.circle_stroke_width.statistics.max.? or_else mln_style.evaluated_constant_or(
				&evaluated.circle_stroke_width,
				mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_STROKE_WIDTH,
			)
		use_grid :=
			pitch_with_map &&
			len(bucket.segments) != 0 &&
			needs_globe_grid(
				projection.projection_transition,
				draw_ubo.globe_extrude_scale,
				max_radius + max_stroke,
				MAX_QUAD_SAG_PX,
			)
		build_env := Build_Grid_Env {
			res                = res,
			bucket             = bucket,
			geometry           = geometry,
			layer_id           = layer_id,
			binders            = binders,
			evaluated          = evaluated,
			grid_template      = &self.grid,
			projection_variant = cx.base.projection_variant,
		}
		mesh := point_draw_mesh(draw, use_grid, build_grid, &build_env)
		mln_engine.objects_mesh_set_texture(
			mesh,
			res,
			GROUND_DEPTH_SLOT,
			mln_engine.frame_ground_depth(ground) if ground != nil else nil,
		)
		index := len(tiles)
		for base, segment in bucket.segments {
			append(segments, Sorted_Segment{sort_key = base.sort_key, tile = index, segment = segment})
		}
		append(
			tiles,
			Tile_Draw {
				mesh = mln_engine.objects_mesh_clone(mesh),
				tile_id = tile_id,
				projection = projection,
				block = draw_ubo,
			},
		)
	}
	// A stable sort keeps segments of one key in the tiles' order, and
	// each tile's in its own, by the order its layout sorted them by.
	slice.sort_by_cmp(segments[:], proc(a, b: Sorted_Segment) -> slice.Ordering {
		return compare_sort_keys(a.sort_key, b.sort_key)
	})
	rest := segments[:]
	for len(rest) != 0 {
		first := rest[0]
		run := 0
		for run < len(rest) && rest[run].tile == first.tile && rest[run].segment == first.segment + run {
			run += 1
		}
		rest = rest[run:]
		tile := &tiles[first.tile]
		ranges := support.Range(int) {
			start = first.segment,
			end   = first.segment + run,
		}
		mln_engine.group_push_ranges_at(
			&out.main,
			&tile.mesh,
			ranges,
			tile.tile_id,
			&tile.projection,
			mln_engine.DRAW_DEFAULT,
			{&circle_drawable_ubo_block},
			tile.block,
		)
	}
	props := render_circle_layer_props(layer)
	mln_engine.group_block(&out.main, &circle_evaluated_props_ubo_block, &props)
	support.destroy_all(tiles[:], tile_draw_destroy)
	clear(tiles)
	clear(segments)
}

// What `grid_paint_binding_call` captures, borrowed for the call.
@(private = "file")
Grid_Paint_Env :: struct {
	bucket:   ^Circle_Bucket,
	layer_id: string,
	binders:  ^Circle_Binders,
	paint:    ^mln_engine.Vertex_Binding,
}

// `grid_paint_binding` for a copy of the paint in `env`.
@(private = "file")
grid_paint_binding_call :: proc(res: ^mln_engine.Resources, env: ^Grid_Paint_Env) -> mln_engine.Vertex_Binding {
	return grid_paint_binding(res, env.bucket, env.layer_id, env.binders, mln_engine.vertex_binding_clone(env.paint))
}

// What `build_grid` captures, borrowed for the call.
@(private = "file")
Build_Grid_Env :: struct {
	res:                ^mln_engine.Resources,
	bucket:             ^Circle_Bucket,
	geometry:           ^mln_engine.Bucket_Geometry,
	layer_id:           string,
	binders:            ^Circle_Binders,
	evaluated:          ^mln_style.Circle_Paint_Properties(.Possibly_Evaluated),
	grid_template:      ^Maybe(Point_Grid_Template),
	projection_variant: mln_gfx.Projection_Variant,
}

// The mesh of a tile's circles as instances of the grid, whose heights
// `heights_buffer` holds, nil without terrain.
@(private = "file")
build_grid :: proc(heights_buffer: ^mln_engine.Vertex_Buffer, env: ^Build_Grid_Env) -> Maybe(mln_engine.Objects_Mesh) {
	res, bucket := env.res, env.bucket
	vertices, has_vertices := mln_engine.bucket_vertices(env.geometry, &bucket.vertices)
	if !has_vertices {
		return nil
	}
	defer mln_engine.vertex_buffer_destroy(&vertices)
	paint := circle_binders_bind_paint(env.binders, res, env.geometry, env.evaluated)
	defer mln_engine.paint_attributes_destroy(&paint)
	if env.grid_template^ == nil {
		env.grid_template^ = point_grid_template_make(res)
	}
	template, _ := &env.grid_template.?
	instances := make([dynamic]mln_engine.Vertex_Binding, 0, 3)
	append(
		&instances,
		per_quad(mln_engine.vertex_binding_of(Circle_Layout_Vertex, &vertices, circle_layout_vertex_attributes[:])),
	)
	if binding, ok := paint.vertices.?; ok {
		paint.vertices = nil
		append(&instances, grid_paint_binding(res, bucket, env.layer_id, env.binders, binding))
	}
	if heights_buffer != nil {
		append(&instances, per_quad(mln_engine.height_binding(heights_buffer, "ground_height")))
	}
	shader := mln_engine.resources_shader_key(res, &programs_circle_grid, paint.uniforms, env.projection_variant)
	vertex_bindings := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
	append(&vertex_bindings, point_grid_template_vertex_binding(template))
	// A range of each segment, of its quads' instances, as
	// the quads' mesh has, so that the frame draws them apart.
	ranges := make([dynamic]mln_engine.Draw_Range, 0, len(bucket.segments))
	for segment in bucket.segments {
		range := point_grid_template_range(segment.vertex_length / 4)
		range.first_instance = u32(segment.vertex_offset / 4)
		append(&ranges, range)
	}
	return mln_engine.resources_mesh(
		res,
		{
			shader = shader,
			color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = vertex_bindings,
			vertex_count = GRID_VERTICES,
			instances = instances,
			indexes = point_grid_template_indexes(template),
			ranges = ranges,
		},
	)
}

@(private = "file")
render_circle_layer_hit :: proc(
	self: ^Render_Circle_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Circle),
	region: ^mln_engine.Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> mln_engine.Hit {
	query_geometry := region.geometry
	projector := region.projector
	pixels_to_tile_units := region.pixels_to_tile_units
	has_ground := region.ground != nil
	zoom := mln_engine.view_zoom(region.view)
	evaluated := &values.evaluated.paint
	translate := mln_style.evaluated_uniform(&evaluated.circle_translate)
	anchor := mln_style.evaluated_uniform(&evaluated.circle_translate_anchor)
	translated, has_translated := mln_engine.translate_query_geometry(
		query_geometry,
		translate,
		anchor,
		f32(-mln_engine.view_bearing_rad(region.view)),
		pixels_to_tile_units,
	)
	defer delete(translated)
	translated_query_geometry := translated[:] if has_translated else query_geometry

	feature_context := mln_style.Evaluation_Context {
		zoom          = zoom,
		feature       = feature,
		feature_state = feature_state,
	}
	radius := mln_style.evaluated_evaluate(&evaluated.circle_radius, &feature_context)
	stroke := mln_style.evaluated_evaluate(&evaluated.circle_stroke_width, &feature_context)
	size := radius + stroke

	// With a pitch alignment of the map, the feature's geometry is compared
	// with the query's in the plane of the tile, else in the plane of the
	// viewport. A circle with fixed scaling relative to the viewport gets
	// larger in tile space as it moves into the distance, and one with fixed
	// scaling relative to the map gets smaller in viewport space.
	//
	// Over terrain, a circle stands at the height of the ground under its
	// center: aligned with the map, it lies in the plane at that height,
	// where the query's lines of sight meet it; aligned with the
	// viewport, it shows where it draws, which the query's screen points
	// test, wherever their lines of sight meet the ground.
	align_with_map := mln_style.evaluated_uniform(&evaluated.circle_pitch_alignment) == .Map
	projected: mln_style.Geometry_Coordinates
	defer delete(projected)
	viewport_query_geometry := translated_query_geometry
	if !align_with_map {
		if has_ground {
			projected = viewport_geometry(region.screen, mln_engine.view_size(region.view))
		} else {
			projected = make(mln_style.Geometry_Coordinates, 0, len(translated_query_geometry))
			for p in translated_query_geometry {
				append(&projected, project_point(region, ([2]f64)(p), 0.0))
			}
		}
		viewport_query_geometry = projected[:]
	}
	transformed_size := size * pixels_to_tile_units if align_with_map else size

	// The shader hides a circle whose center the horizon covers where it
	// draws it: translated, and through the projection as blended. The
	// query finds none there either.
	// That test traces the ground, so it runs only for a point whose
	// outline meets the query.
	drawn_translation := mln_engine.render_tile_tile_unit_translation(
		projector.tile_id,
		translate,
		anchor,
		region.view,
	)
	pitch_scale := mln_style.evaluated_uniform(&evaluated.circle_pitch_scale)
	pitch_alignment := mln_style.evaluated_uniform(&evaluated.circle_pitch_alignment)
	for ring in geometry.rings {
		for point in ring {
			elevation := mln_engine.query_region_ground_height(region, point)
			drawn := ([2]f64)(([2]f32)(point) + drawn_translation)
			plane: mln_style.Geometry_Coordinates
			defer delete(plane)
			transformed_query_geometry := viewport_query_geometry
			if align_with_map && has_ground {
				plane = mln_engine.query_region_plane_geometry(region, elevation, translate, anchor)
				transformed_query_geometry = plane[:]
			}
			transformed_point := point
			if !align_with_map {
				if has_ground {
					transformed_point = project_point(region, drawn, elevation)
				} else {
					transformed_point = project_point(region, ([2]f64)(point), 0.0)
				}
			}
			// On the globe, a circle aligned with the map draws the same
			// size everywhere, which spans more tile units away from the
			// equator.
			drawn_size := transformed_size
			if align_with_map {
				drawn_size *= f32(mln_engine.tile_projector_map_aligned_scale_at(projector, &drawn))
			}
			adjusted_size := mln_engine.query_region_pitch_scaled_size(
				region,
				drawn_size,
				point,
				elevation,
				pitch_scale,
				pitch_alignment,
			)

			if mln_engine.polygon_intersects_buffered_point(
				   transformed_query_geometry,
				   transformed_point,
				   adjusted_size,
			   ) &&
			   mln_engine.query_region_shows(region, drawn, elevation) {
				return mln_engine.Hit_In_Place{}
			}
		}
	}

	return mln_engine.Hit_Miss{}
}
