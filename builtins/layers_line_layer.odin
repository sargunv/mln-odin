package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The binding of the `featureRows` of the programs that read the rows of paint
// from a buffer, and the slots of the programs' textures that the draws bind.
// `port__layers__line__layer__const_asserts` checks them against the programs.
@(private)
LINE_ROW_BUFFER :: mln_gfx.FIRST_VERTICES_ID
@(private)
LINE_ROW_TEXTURE :: mln_gfx.Texture_Slot(3)
@(private = "file")
IMAGE_SLOT :: mln_gfx.Texture_Slot(0)
@(private = "file")
LINE_RAMP_SLOT :: mln_gfx.Texture_Slot(0)
@(private = "file")
SDF_RAMP_SLOT :: mln_gfx.Texture_Slot(1)
@(private = "file")
LINE_SHADOW_SLOT :: mln_gfx.Texture_Slot(1)
@(private = "file")
SDF_SHADOW_SLOT :: mln_gfx.Texture_Slot(2)

when ODIN_TEST {
	// The slots above for the test that checks them: other layer types' files
	// have an `IMAGE_SLOT` too.
	@(private)
	LINE_LAYER_IMAGE_SLOT :: IMAGE_SLOT
	@(private)
	LINE_LAYER_LINE_RAMP_SLOT :: LINE_RAMP_SLOT
	@(private)
	LINE_LAYER_SDF_RAMP_SLOT :: SDF_RAMP_SLOT
	@(private)
	LINE_LAYER_LINE_SHADOW_SLOT :: LINE_SHADOW_SLOT
	@(private)
	LINE_LAYER_SDF_SHADOW_SLOT :: SDF_SHADOW_SLOT
}

// The heights in meters of a viewport vertex: of the points before, at and after
// its corner.
@(private)
Viewport_Heights :: struct {
	meters: [3]f32,
}

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private = "file", rodata)
viewport_heights_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "heights", format = .Float3, offset = u32(offset_of(Viewport_Heights, meters))},
}

// The heights of the vertices of `corners`, over the ground of `sampler`, or over
// none if it is nil. Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
viewport_heights :: proc(
	corners: []Viewport_Corner,
	sampler: ^mln_engine.Tile_Ground_Sampler,
	allocator := context.allocator,
) -> [dynamic]Viewport_Heights {
	Sample :: struct {
		xy: [2]i16,
		z:  f32,
	}
	count := int(corners[len(corners) - 1].end) if len(corners) != 0 else 0
	samples := make([dynamic]Viewport_Heights, count, allocator)
	// The last two samples become the incoming segment of the next
	// corner. Key by XY so vertical runs also share ground heights.
	recent: [2]Maybe(Sample)
	at := 0
	for corner in corners {
		heights: Viewport_Heights
		for point, i in corner.points {
			ground: f32
			if sampler != nil {
				if sample, ok := recent[0].?; ok && sample.xy == point.xy {
					ground = sample.z
				} else if sample, ok = recent[1].?; ok && sample.xy == point.xy {
					ground = sample.z
				} else {
					ground = mln_engine.tile_ground_sampler_height(sampler, point.xy)
				}
				recent = {recent[1], Sample{point.xy, ground}}
			}
			heights.meters[i] = point.z + ground
		}
		slice.fill(samples[at:corner.end], heights)
		at = int(corner.end)
	}
	return samples
}

// The heights of the mesh's vertices over `ground` in the tile `tile`, where
// `cache`, the tile's, doesn't have them. The caller owns the binding.
@(private = "file", require_results)
line_mesh_on_ground :: proc(
	self: ^Line_Mesh,
	cache: ^mln_engine.Ground_Heights,
	res: ^mln_engine.Resources,
	ground: ^mln_engine.Frame_Ground,
	tile: mln_engine.Unwrapped_Tile_ID,
) -> (
	binding: mln_engine.Vertex_Binding,
	ok: bool,
) {
	if mln_engine.ground_heights_is_valid_for(cache, ground, tile) {
		return
	}
	switch &mesh in self {
	case Line_Mesh_Map:
		positions := mln_engine.geometry_list_data(&mesh.positions)
		points := make([][2]i16, len(positions), context.temp_allocator)
		offsets := make([]f32, len(positions), context.temp_allocator)
		for position, i in positions {
			points[i], offsets[i] = position.xy, position.z
		}
		buffer := mln_engine.ground_heights_write_with_offsets(cache, res, ground, tile, points, offsets) or_return
		defer mln_engine.vertex_buffer_destroy(&buffer)
		return mln_engine.height_binding(&buffer, "height"), true
	case Line_Mesh_Viewport:
		corners := mln_engine.geometry_list_data(&mesh.corners)
		points := make([][2]i16, len(corners), context.temp_allocator)
		for corner, i in corners {
			points[i] = corner.points[1].xy
		}
		bounds := mln_engine.point_bounds(points)
		tile_ground := mln_engine.frame_ground_tile(ground, tile)
		sampler := mln_engine.tile_ground_sampler(&tile_ground, bounds, context.temp_allocator)
		defer mln_engine.tile_ground_sampler_destroy(&sampler)
		samples := viewport_heights(corners, &sampler, context.temp_allocator)
		heights := slice.reinterpret([]f32, samples[:])
		buffer := mln_engine.ground_heights_write_for(cache, res, ground, tile, bounds, heights) or_return
		defer mln_engine.vertex_buffer_destroy(&buffer)
		return mln_engine.vertex_binding_of(Viewport_Heights, &buffer, viewport_heights_attributes[:]), true
	}
	return
}

// What a line draws: its shader and the uniforms it reads.
@(private = "file")
Line_Type :: enum {
	Simple,
	Gradient,
	Pattern,
	// Dashes.
	Sdf,
	// Dashes over a gradient.
	Gradient_Sdf,
}

// The slot of the frame's shadow map in the program of `line_type`.
@(private = "file", require_results)
line_type_shadow_slot :: proc(line_type: Line_Type) -> mln_gfx.Texture_Slot {
	switch line_type {
	case .Simple, .Gradient, .Pattern:
		return LINE_SHADOW_SLOT
	case .Sdf, .Gradient_Sdf:
	}
	return SDF_SHADOW_SLOT
}

// What the layer keeps of a tile: the draw of its bucket's lines, as it was
// built for the bucket. Free it with `line_tile_destroy`.
@(private)
Line_Tile :: struct {
	// The lines' mesh.
	mesh:               mln_engine.Objects_Mesh, // Owned.
	// Shares the stroke buffers, with color writes disabled.
	depth:              Maybe(mln_engine.Objects_Mesh), // Owned.
	// Whether the lines are raised and lie in the map plane, which casts and
	// receives shadows.
	map_aligned:        bool,
	// The texture ID of the shadow map that the lines' mesh binds.
	shadow_map:         Maybe(u64),
	// Only ground-relative lines over terrain need a dynamic height buffer.
	ground:             Maybe(mln_engine.Ground_Heights), // Owned.
	// The features' paint, where the draws read any.
	rows:               Maybe(mln_engine.Feature_Rows), // Owned.
	row_layout:         u32,
	// Gives the mesh of a pattern the texture of the tile's icon atlas
	// before each frame draws it.
	atlases:            Maybe(Atlas_Binding), // Owned.
	line_type:          Line_Type,
	// The passes the draw draws in.
	passes:             mln_engine.Passes,
	// The ends of the dashes of the bucket, which pick its pattern in the
	// layer's dash textures.
	dash_cap:           Line_Pattern_Cap,
	// The version of the layer's color ramp that the tile's ramp, which
	// the mesh of a gradient binds, was made of.
	color_ramp_version: Maybe(u64),
}

@(private = "file")
line_tile_destroy :: proc(self: ^Line_Tile) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	if depth, ok := &self.depth.?; ok {
		mln_engine.objects_mesh_destroy(depth)
	}
	if ground, ok := &self.ground.?; ok {
		mln_engine.ground_heights_destroy(ground)
	}
	if rows, ok := &self.rows.?; ok {
		mln_engine.feature_rows_destroy(rows)
	}
	if atlases, ok := &self.atlases.?; ok {
		atlas_binding_destroy(atlases)
	}
	self^ = {}
}

// The tile's meshes: the lines', then the one that writes their depth, nil
// where it has none. Borrowed: valid while the tile lives.
@(private = "file", require_results)
line_tile_meshes :: proc(self: ^Line_Tile) -> [2]^mln_engine.Objects_Mesh {
	depth, _ := &self.depth.?
	return {&self.mesh, depth}
}

// Has the lines' mesh sample `map_`, or no shadow map if it is nil.
@(private = "file")
line_tile_receive :: proc(self: ^Line_Tile, res: ^mln_engine.Resources, map_: ^mln_engine.Texture) {
	id: Maybe(u64)
	if map_ != nil {
		id = map_.holder.id
	}
	if self.map_aligned && self.shadow_map != id {
		self.shadow_map = id
		mln_engine.objects_mesh_set_shader_define(&self.mesh, res, LINE_SHADOWS, map_ != nil)
		mln_engine.objects_mesh_set_texture(&self.mesh, res, line_type_shadow_slot(self.line_type), map_)
	}
}

// Values of the shared shader's `line_pass` uniform. Both depth passes
// use paint coverage. Only the light's view clamps casters to the near plane.
@(private = "file")
Line_Pass :: enum u32 {
	Color        = 0,
	Scene_Depth  = 1,
	Shadow_Depth = 2,
}

// The passes that a tile's color-masked mesh draws in: either or both.
@(private = "file")
Depth_Passes :: struct {
	scene:  bool,
	shadow: ^mln_engine.Frame_Shadow, // Borrowed: valid until the frame ends; nil without one.
}

@(private = "file", require_results)
depth_passes_make :: proc(
	paint: ^mln_style.Line_Paint_Properties(.Possibly_Evaluated),
	under_volume: bool,
	frame: ^mln_engine.Layer_Frame,
) -> Depth_Passes {
	opaque := mln_style.evaluated_uniform(&paint.line_layer_opacity) >= 1.0
	return {
		scene = opaque && under_volume && mln_style.evaluated_uniform(&paint.line_layer_blend) == .Normal,
		shadow = frame.shadow if opaque else nil,
	}
}

// Whether a tile of the layer of `cx` needs the mesh that writes its depth.
@(private = "file", require_results)
needs_depth_mesh :: proc(cx: ^mln_engine.Tile_Cx(mln_style.Line), map_aligned: bool) -> bool {
	passes := depth_passes_make(&cx.values.evaluated.paint, cx.base.writes_late_depth, cx.frame)
	return passes.scene || (map_aligned && passes.shadow != nil)
}

// The blocks of a draw, of the program of its line type.
@(private = "file")
Line_Blocks :: union #no_nil {
	Line_Drawable_UBO, // Of a simple line or a gradient.
	Line_Blocks_Pattern,
	Line_Blocks_Sdf,
}

// The blocks of a draw with a pattern: what `mln_engine.group_push_at` takes
// with the layouts `{line_pattern_drawable_ubo_block,
// line_pattern_tile_props_ubo_block}`.
@(private = "file")
Line_Blocks_Pattern :: struct {
	drawable:   Line_Pattern_Drawable_UBO,
	tile_props: Line_Pattern_Tile_Props_UBO,
}

// The blocks of a draw with dashes, with the layouts
// `{line_sdf_drawable_ubo_block, line_sdf_tile_props_ubo_block}`.
@(private = "file")
Line_Blocks_Sdf :: struct {
	drawable:   Line_SDF_Drawable_UBO,
	tile_props: Line_SDF_Tile_Props_UBO,
}

// Pushes `draw` of `mesh` of the tile `tile`, with the blocks and
// `projection`, into `group`, for each of `clips`.
@(private = "file")
line_blocks_push :: proc(
	self: Line_Blocks,
	group: ^mln_engine.Group,
	mesh: ^mln_engine.Objects_Mesh,
	tile: mln_engine.Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: mln_engine.Draw,
	clips: []Tile_Clip,
) {
	blocks := self
	for clip in clips {
		switch &b in blocks {
		case Line_Drawable_UBO:
			b.tile_part, b.tile_mask_0, b.tile_mask_1 = clip.part, clip.mask[0], clip.mask[1]
			mln_engine.group_push_at(group, mesh, tile, projection, draw, {&line_drawable_ubo_block}, b)
		case Line_Blocks_Pattern:
			d := &b.drawable
			d.tile_part, d.tile_mask_0, d.tile_mask_1 = clip.part, clip.mask[0], clip.mask[1]
			layouts := []^mln_gfx.Block{&line_pattern_drawable_ubo_block, &line_pattern_tile_props_ubo_block}
			mln_engine.group_push_at(group, mesh, tile, projection, draw, layouts, b)
		case Line_Blocks_Sdf:
			d := &b.drawable
			d.tile_part, d.tile_mask_0, d.tile_mask_1 = clip.part, clip.mask[0], clip.mask[1]
			layouts := []^mln_gfx.Block{&line_sdf_drawable_ubo_block, &line_sdf_tile_props_ubo_block}
			mln_engine.group_push_at(group, mesh, tile, projection, draw, layouts, b)
		}
	}
}

// The mask of a tile that draws whole. Not written after start.
@(private = "file")
whole_mask := mln_engine.Tile_Mask(mln_engine.Tile_Mask_Whole{})

// Where a dash draw samples its patterns. Where the dash array differs by
// feature, the shaders divide the scales' x and the gamma by each pattern's
// length.
@(private = "file")
Sdf_Patterns :: struct {
	patternscale_a:          [2]f32,
	patternscale_b:          [2]f32,
	tex_y_a_or_atlas_height: f32,
	tex_y_b:                 f32,
	sdfgamma:                f32,
}

// The ends of a bucket's dashes. A dash pattern is shared by the whole
// bucket, so a `line-cap` that varies by feature gets square dashes; each
// line still gets its own cap at its ends.
@(private = "file", require_results)
dash_pattern_cap :: proc(bucket: ^Line_Bucket) -> Line_Pattern_Cap {
	return .Round if mln_style.evaluated_constant_or(&bucket.layout.line_cap, .Butt) == .Round else .Square
}

// The passes the layer of `values` draws its lines in: those of its values
// of the frame but the opaque one.
@(private = "file", require_results)
render_passes :: proc(values: ^mln_engine.Layer_Values(mln_style.Line)) -> mln_engine.Passes {
	return values.evaluated.render_passes - {.Opaque}
}

// Whether lines of `paint` have dashes, for all features or for some.
@(private = "file", require_results)
dashes :: proc(paint: ^mln_style.Line_Paint_Properties(.Possibly_Evaluated)) -> bool {
	return(
		!mln_style.evaluated_is_constant(&paint.line_dasharray) ||
		len(mln_style.evaluated_faded(&paint.line_dasharray).from) != 0 \
	)
}

// How a layer of `paint` composites; nil if it draws straight onto the frame.
@(private = "file", require_results)
composite_of_paint :: proc(
	paint: ^mln_style.Line_Paint_Properties(.Possibly_Evaluated),
) -> Maybe(mln_engine.Composite) {
	return mln_engine.composite_of(
		mln_style.evaluated_uniform(&paint.line_layer_opacity),
		mln_style.evaluated_uniform(&paint.line_layer_blend),
	)
}

// The texels of each row of a `step` ramp for the clipped lines of a
// bucket, the longest of which is `max_clip_length` tile units long, in a
// tile magnified `overscaling` times past its data's zoom: two texels per
// pixel of the longest at the tile's own zoom, one just before the next
// zoom's tiles replace it, so that each step lands within a pixel of where
// it should. Rounded up to a power of two, which puts the pixels at each
// step where the render tests expect them, and from a blended ramp's width
// up to the device's `max_texture_size`.
@(private, require_results)
step_ramp_width :: proc(max_clip_length: f64, overscaling: u32, max_texture_size: u32) -> u32 {
	pixels := max_clip_length / f64(mln_style.EXTENT) * mln_style.TILE_SIZE_D * f64(overscaling)
	texels := support.saturating_cast(u32, support.clamp_nan(support.ceil(2.0 * pixels), 1.0, f64(max_texture_size)))
	// Two to a power past `u32` is still over `max_texture_size`.
	width := max(math.next_power_of_two(int(texels)), int(BLENDED_RAMP_WIDTH))
	return u32(min(width, int(max_texture_size)))
}

@(private = "file")
warned_too_many_clips: sync.Once

// Warns, once, of a tile with more clipped lines than a texture has rows,
// whose gradient lines don't draw.
@(private = "file")
warn_too_many_clips :: proc(rows: int, max_texture_size: u32) {
	Event :: struct {
		rows:             int,
		max_texture_size: u32,
	}
	event := Event{rows, max_texture_size}
	sync.once_do(&warned_too_many_clips, proc(data: rawptr) {
			event := (^Event)(data)
			support.log_event(
				.Warn,
				LOG_TARGET_GENERAL,
				"Too many clipped lines in a tile for a line-gradient, which doesn't draw them",
				{"rows", u64(event.rows)},
				{"max_texture_size", u64(event.max_texture_size)},
			)
		}, &event)
}

// Whether `color_value` is a `step` expression, whose colors change at its
// stops without blending.
@(private = "file", require_results)
color_ramp_steps :: proc(color_value: ^mln_style.Color_Ramp_Property_Value) -> bool {
	expression := mln_style.color_ramp_property_value_expression(color_value)
	return expression != nil && mln_style.expr_operator(expression) == "step"
}

// A texture of the bucket's dash patterns, for a `line-dasharray` that
// differs by feature. The caller owns the handle.
@(private = "file", require_results)
dash_atlas_texture :: proc(
	res: ^mln_engine.Resources,
	binders: ^Line_Binders,
) -> (
	texture: mln_engine.Texture,
	ok: bool,
) {
	atlas := dash_array_binder_atlas(&binders.line_dasharray)
	if atlas == nil {
		return
	}
	image := &atlas.image
	if !mln_style.bitmap_image_valid(image) {
		return
	}
	sampler := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler.filter = .Linear
	sampler.wrap_u = .Repeat
	sampler.wrap_v = .Clamp
	texture = mln_engine.resources_texture(res, .R8_Unorm, sampler)
	size := mln_gfx.Size{image.size.width, image.size.height}
	if err := mln_engine.resources_write_texture(res, &texture, image.data[:], size); err != nil {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "Uploading the dash patterns failed: ")
		mln_gfx.gpu_error_format(&message, err)
		mln_engine.resources_fail(res, strings.to_string(message))
		mln_engine.store_shared_destroy(&texture)
		return {}, false
	}
	return texture, true
}

// Make it with `render_line_layer_make`; free it with
// `render_line_layer_destroy`.
@(private)
Render_Line_Layer :: struct {
	color_ramp_state:   Color_Ramp_State, // Owned.
	// The version of the color ramp, which goes up when the ramp changes. A
	// tile's ramp is made of a version, and the tile's draw is built again
	// for another.
	color_ramp_version: u64,
	// The textures of the dash patterns of the layer's tiles' dash arrays
	// that don't differ by feature, and of its own.
	dashes:             Line_Atlas, // Owned.
}

@(private = "file")
render_line_layer_destroy :: proc(self: ^Render_Line_Layer) {
	color_ramp_state_destroy(&self.color_ramp_state)
	line_atlas_destroy(&self.dashes)
	self^ = {}
}

@(private = "file", require_results)
render_line_layer_line_width :: proc(
	evaluated: ^mln_style.Line_Paint_Properties(.Possibly_Evaluated),
	feature: ^mln_style.Geometry_Tile_Feature,
	zoom: f64,
	feature_state: ^mln_style.Feature_State,
) -> f32 {
	context_ := mln_style.Evaluation_Context {
		zoom          = zoom,
		feature       = feature,
		feature_state = feature_state,
	}
	line_width := mln_style.evaluated_evaluate_shown(&evaluated.line_width, &context_)
	gap_width := mln_style.evaluated_evaluate_shown(&evaluated.line_gap_width, &context_)
	return line_width if gap_width == 0.0 else gap_width + 2.0 * line_width
}

// The lines `rings`, not none, moved `offset` tile units, not 0, to their
// right. Returns memory from `allocator`: free each line, then the list, with
// `delete`.
@(private, require_results)
offset_line :: proc(
	rings: ^mln_style.Tile_Feature_Geometry_Collection,
	offset: f64,
	allocator := context.allocator,
) -> []mln_style.Geometry_Coordinates {
	// The one caller checks both.
	assert(offset != 0.0, "a line offset by nothing")
	assert(len(rings.rings) != 0, "no lines to offset")

	sub :: proc(a, b: [2]i16) -> [2]f64 {
		return ([2]f64)(a) - ([2]f64)(b)
	}

	zero := [2]f64{0.0, 0.0}
	new_rings := make([dynamic]mln_style.Geometry_Coordinates, 0, len(rings.rings), allocator)
	for ring in rings.rings {
		new_ring := make(mln_style.Geometry_Coordinates, 0, len(ring), allocator)

		for p, i in ring {
			a_to_b := zero if i == 0 else mln_engine.perp(mln_engine.unit(sub(p, ring[i - 1])))
			// At the last vertex, use the incoming normal so the endpoint receives the full offset.
			b_to_c := a_to_b if i + 1 == len(ring) else mln_engine.perp(mln_engine.unit(sub(ring[i + 1], p)))
			extrude := mln_engine.unit(a_to_b + b_to_c)

			cos_half_angle := linalg.dot(extrude, b_to_c)
			scale := 0.0 if cos_half_angle == 0.0 else 1.0 / cos_half_angle
			extrude *= scale

			// The offset rounds toward zero to tile units, which saturate.
			shifted_x := support.saturating_cast(i16, extrude.x * offset)
			shifted_y := support.saturating_cast(i16, extrude.y * offset)
			append(
				&new_ring,
				[2]i16{intrinsics.saturating_add(shifted_x, p.x), intrinsics.saturating_add(shifted_y, p.y)},
			)
		}
		append(&new_rings, new_ring)
	}

	return new_rings[:]
}

// What the layer lays out: features with their patterns.
@(private)
Line_Input :: mln_engine.Features(Pattern_Layout(Line_Layout_Spec), mln_style.Line, Line_Bucket)

// The table of `Render_Line_Layer`. Not written after start.
@(private)
render_line_layer_type := mln_engine.Layer_Type(Render_Line_Layer, mln_style.Line, Line_Input, Line_Tile) {
	style = &mln_style.line_style_layer_type,
	layout = &line_pattern_layout_type,
	TERRAIN = mln_engine.On_Terrain_Drapes{},
	DRAWS_HEIGHTS = true,
	RETAIN_DRAWS = true,
	crossfades = render_line_layer_crossfades,
	new = render_line_layer_make,
	evaluate = render_line_layer_evaluate,
	shaders = render_line_layer_shaders,
	update = render_line_layer_update,
	wants_update = render_line_layer_wants_update,
	keeps = render_line_layer_keeps,
	tile = render_line_layer_tile,
	prepare = render_line_layer_prepare,
	query_radius = proc(
		data: mln_engine.Layer_Bucket(mln_style.Line, Line_Bucket),
		layer: ^mln_engine.Evaluated_Layer(mln_style.Line),
	) -> f32 {
		return line_bucket_query_radius(data.bucket, layer)
	},
	hit = render_line_layer_hit,
	destroy = render_line_layer_destroy,
	destroy_tile = line_tile_destroy,
}

@(private = "file")
render_line_layer_crossfades :: proc(values: ^mln_engine.Layer_Values(mln_style.Line)) -> bool {
	pattern := &values.transitioning.line_pattern
	dasharray := &values.transitioning.line_dasharray
	return(
		!mln_style.transitioning_value_is_undefined(pattern) ||
		mln_style.transitioning_value_has_transition(pattern) ||
		!mln_style.transitioning_value_is_undefined(dasharray) ||
		mln_style.transitioning_value_has_transition(dasharray) \
	)
}

@(private = "file")
render_line_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Line),
	allocator: runtime.Allocator,
) -> Render_Line_Layer {
	return {dashes = line_atlas_default(allocator)}
}

@(private = "file")
render_line_layer_evaluate :: proc(
	self: ^Render_Line_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Line),
) -> mln_engine.Evaluation {
	// Check the ramp here rather than in a transition, which has no global
	// state. Each tile's draw builds its own ramp, where the device's
	// texture size is known.
	gradient := &cx.values.transitioning.line_gradient.value
	ramp_changed := color_ramp_state_update(&self.color_ramp_state, gradient, cx.parameters)
	if ramp_changed {
		self.color_ramp_version += 1
	}
	evaluated := &cx.evaluated.paint
	drapes_by_bearing :=
		mln_style.evaluated_uniform(&evaluated.line_translate_anchor) == .Viewport &&
		mln_style.evaluated_uniform(&evaluated.line_translate) != {0.0, 0.0}
	draws :=
		mln_style.evaluated_uniform(&evaluated.line_layer_opacity) > 0.0 &&
		mln_style.evaluated_constant_or(&evaluated.line_opacity, 1.0) > 0.0 &&
		mln_style.evaluated_constant_or(&evaluated.line_color, mln_style.COLOR_BLACK).a > 0.0 &&
		mln_style.evaluated_constant_or(&evaluated.line_width, 1.0) > 0.0
	alignment := mln_style.property_value_as_constant(&cx.values.style.layout.line_pitch_alignment)
	evaluation := mln_engine.EVALUATION_TRANSLUCENT if draws else mln_engine.EVALUATION_NONE
	evaluation.casts_shadow =
		draws &&
		mln_style.evaluated_uniform(&evaluated.line_layer_opacity) >= 1.0 &&
		(alignment == nil || alignment^ != .Viewport)
	evaluation.drapes_by_bearing = drapes_by_bearing
	evaluation.lighting_mix = draped_lighting_mix(mln_style.evaluated_uniform(&evaluated.line_lighting_mix))
	evaluation.changed = ramp_changed
	return evaluation
}

// A tile's draw stays while it draws in the layer's passes and, of a
// gradient, its ramp is of the layer's color ramp.
@(private = "file")
render_line_layer_keeps :: proc(
	self: ^Render_Line_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Line),
	tile: ^Line_Tile,
) -> bool {
	if tile.passes != render_passes(cx.values) || (tile.depth != nil) != needs_depth_mesh(cx, tile.map_aligned) {
		return false
	}
	version, ok := tile.color_ramp_version.?
	return !ok || version == self.color_ramp_version
}

// The lines' shader, of the variant that reads the constant paint
// values from uniforms, and that of raised lines aligned with the map
// that shadows fall on.
@(private = "file")
render_line_layer_shaders :: proc(self: ^Render_Line_Layer, cx: ^mln_engine.Shaders_Cx(mln_style.Line)) {
	paint := &cx.values.evaluated.paint
	transitioning := &cx.values.transitioning
	has_pattern := !mln_style.transitioning_value_is_undefined(&transitioning.line_pattern)
	has_dasharray := !has_pattern && dashes(paint)
	gradient := &transitioning.line_gradient.value
	has_gradient := !mln_style.color_ramp_property_value_is_undefined(gradient)
	line_type := line_type_make(has_dasharray, has_pattern, has_gradient)
	raised := cx.base.raised
	shapes: bit_set[Line_Shape]
	alignment := mln_style.property_value_as_constant(&cx.values.style.layout.line_pitch_alignment)
	switch {
	case !raised:
		shapes = {.Flat}
	case alignment == nil:
		shapes = {.Map, .Viewport}
	case alignment^ == .Viewport:
		shapes = {.Viewport}
	case:
		shapes = {.Map}
	}
	for shape in shapes {
		key := line_key(
			&cx.res,
			line_type,
			line_binders_uniforms(paint),
			line_binders_source_rows_for(paint),
			cx.projection,
			shape,
		)
		if cx.env.shadows && shape == .Map {
			mln_engine.shaders_cx_add(cx, mln_gfx.shader_key_with_define(mln_gfx.shader_key_clone(&key), LINE_SHADOWS))
		}
		mln_engine.shaders_cx_add(cx, key)
	}
	if !raised && !shader_tile_clip(&cx.res.context_.caps, cx.projection) {
		mln_engine.shaders_cx_add_clip_masks(cx)
	}
	if composite_of_paint(paint) != nil {
		mln_engine.shaders_cx_add_composite(cx)
	}
}

// The draw of a tile's lines, if its bucket has any and the layer has what it
// draws them with. Takes ownership of `previous`, which it destroys.
@(private = "file")
render_line_layer_tile :: proc(
	self: ^Render_Line_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Line),
	tile: mln_engine.Frame_Tile(Line_Input),
	data: mln_engine.Layer_Bucket(mln_style.Line, Line_Bucket),
	previous: Maybe(Line_Tile),
) -> Maybe(Line_Tile) {
	previous := previous
	defer if kept, ok := &previous.?; ok {
		line_tile_destroy(kept)
	}
	passes := render_passes(cx.values)
	render_data, shown := mln_engine.frame_tile_data_for_any_pass(tile, passes)
	if !shown {
		return nil
	}
	bucket := render_data.bucket
	if mln_engine.geometry_list_is_empty(&bucket.triangles) {
		return nil
	}
	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer_id)
	if binders == nil {
		return nil
	}
	if built, ok := render_line_layer_build_tile(self, cx, render_data, binders, &render_data.layer.paint, passes);
	   ok {
		return built
	}
	return nil
}

// Pushes the frame's draws of the layer, those of each of its tiles.
@(private = "file")
render_line_layer_prepare :: proc(
	self: ^Render_Line_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Line, Line_Tile),
	render_tiles: []mln_engine.Frame_Tile(Line_Input),
	out: ^mln_engine.Draws,
) {
	line_atlas_upload(&self.dashes, &cx.res)
	paint := &cx.values.evaluated.paint
	raised := cx.base.raised
	opacity := mln_style.evaluated_uniform(&paint.line_layer_opacity)
	blend := mln_style.evaluated_uniform(&paint.line_layer_blend)
	shadow := cx.frame.shadow if raised else nil
	casts := false
	depth_passes := depth_passes_make(paint, cx.base.writes_late_depth, cx.frame)
	// On targets that can't share depth with a composite, a normal
	// blend can still test depth by applying opacity per fragment.
	direct := raised && !cx.frame.composites_with_frame_depth && blend == .Normal
	composite := composite_of_paint(paint) if !direct else nil
	if c, ok := &composite.?; ok {
		c.frame_depth = raised && cx.frame.composites_with_frame_depth
	}
	mln_engine.group_composite(&out.main, composite)

	passes := render_passes(cx.values)
	can_tile_clip :=
		!raised &&
		cx.res.context_.caps.shader_tile_clip &&
		!mln_engine.layer_frame_is_drape(cx.frame) &&
		!mln_engine.view_is_globe(cx.frame.view) &&
		!cx.frame.terrain
	for tile in render_tiles {
		if mln_engine.tile_mask_is_empty(&tile.tile.mask) {
			continue
		}
		tile_id := mln_engine.frame_tile_draw_id(tile)
		tile_clip := can_tile_clip && mln_engine.tile_mask_is_whole(&tile.tile.mask)

		render_data := mln_engine.frame_tile_data_for_any_pass(tile, passes) or_continue
		bucket := render_data.bucket
		layer_id := mln_style.erased_layer_style_base(cx.base.style).id
		binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer_id)
		if binders == nil {
			continue
		}

		changes, cached := mln_engine.tile_map_take_changes(cx.tiles, mln_engine.frame_tile_id(tile)) or_continue
		res := &cx.res
		if cache, stands := &cached.ground.?; stands && cx.frame.ground != nil {
			unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
			if binding, moved := line_mesh_on_ground(&bucket.mesh, cache, res, cx.frame.ground, unwrapped); moved {
				defer mln_engine.vertex_binding_destroy(&binding)
				for mesh in line_tile_meshes(cached) {
					if mesh != nil {
						mln_engine.objects_mesh_bind_vertices(mesh, res, &binding)
					}
				}
			}
		}
		if !raised {
			mln_engine.objects_mesh_set_shader_define(&cached.mesh, res, LINE_PROGRAMS_TILE_CLIP, tile_clip)
		}
		line_tile_receive(cached, res, &shadow.map_ if shadow != nil else nil)
		if changes.paint {
			if rows, ok := &cached.rows.?; ok {
				mln_engine.feature_rows_update(rows, res, &binders.interleaved_vertex_buffer)
			}
		}
		uniform_tile := Line_Uniform_Tile {
			tile_id = mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
			bucket  = render_data,
			binders = binders,
		}
		transform := mln_engine.TILE_TRANSFORM_NONE
		transform.translate = mln_style.evaluated_uniform(&paint.line_translate)
		transform.anchor = mln_style.evaluated_uniform(&paint.line_translate_anchor)
		if raised && !cx.frame.terrain {
			transform.matrix_ = .Near_Clipped
		}
		receiver: mln_engine.Shadow_Tile_Receiver
		if shadow != nil && cached.map_aligned {
			receiver = mln_engine.frame_shadow_tile_receiver(shadow, uniform_tile.tile_id, transform)
		}
		blocks, drawable := render_line_layer_uniforms(
			self,
			cx.values.evaluated,
			&uniform_tile,
			cached,
			cx.frame,
			res,
			receiver,
		)
		if drawable {
			// Keep zero-height lines above the globe and a stroke
			// above the depth of a casing drawn before a volume.
			projection: mln_gfx.Projection_UBO
			if !raised && transform.translate == {} {
				projection = mln_engine.frame_tile_projection_ubo(tile, cx.frame)
			} else {
				projection = mln_engine.tile_projection_ubo_with_depth(
					uniform_tile.tile_id,
					cx.frame,
					transform,
					raised,
					-mln_engine.SCENE_DEPTH_SETBACK if raised else 0.0,
				)
			}
			// The draws draw in the order their meshes were made.
			draw := mln_engine.DRAW_DEFAULT
			draw.order = mln_engine.objects_mesh_seq(&cached.mesh)
			draw.opaque = .Opaque in cached.passes
			draw.clip = !raised && !tile_clip
			if raised {
				draw.depth = mln_engine.Depth_Volume {
					mask = .Read_Only,
				}
			}
			if atlases, ok := &cached.atlases.?; ok {
				for mesh in line_tile_meshes(cached) {
					if mesh != nil {
						atlas_binding_bind(atlases, mesh, res, cx.frame)
					}
				}
			}
			clips := tile_clips_of(&tile.tile.mask if raised else &whole_mask)
			shadow_only := mln_engine.frame_tile_shadow_only(tile)
			if !shadow_only {
				line_blocks_push(blocks, &out.main, &cached.mesh, tile_id, &projection, draw, clips)
			}
			mesh, has_depth := &cached.depth.?
			draw.depth = mln_engine.Depth_Volume {
				mask = .Read_Write,
			}
			if has_depth && cached.map_aligned && depth_passes.shadow != nil {
				caster_projection := mln_engine.frame_shadow_caster_projection(
					depth_passes.shadow,
					uniform_tile.tile_id,
					transform,
				)
				cast_ := draw
				cast_.order = mln_engine.objects_mesh_seq(mesh)
				cast_.opaque = true
				line_blocks_push(blocks, mln_engine.draws_shadow(out), mesh, tile_id, &caster_projection, cast_, clips)
				casts = true
			}
			if has_depth && depth_passes.scene && !shadow_only {
				depth_projection := mln_engine.tile_projection_ubo_with_depth(
					uniform_tile.tile_id,
					cx.frame,
					transform,
					true,
					0.0,
				)
				late_depth := mln_engine.draws_late_depth(out)
				line_blocks_push(blocks, late_depth, mesh, tile_id, &depth_projection, draw, clips)
			}
		}
	}

	props := render_line_layer_props(cx.values.evaluated, raised, opacity if direct else 1.0, cx.frame)
	if shadow != nil {
		receiver, params := &shadow.fit.frame_receiver, &shadow.fit.params
		block := Line_Shadow_UBO {
			intensity        = params.intensity,
			ground_darkening = params.ground_darkening,
			depth_bias       = params.depth_bias,
			penumbra         = params.penumbra,
			flat_z           = receiver.flat_z,
			row0             = receiver.globe_rows[0],
			row1             = receiver.globe_rows[1],
			row2             = receiver.globe_rows[2],
		}
		mln_engine.group_block(&out.main, &line_shadow_ubo_block, &block)
	}
	mln_engine.group_block(&out.main, &line_evaluated_props_ubo_block, &props)
	if casts {
		props.line_pass = u32(Line_Pass.Shadow_Depth)
		mln_engine.group_block(mln_engine.draws_shadow(out), &line_evaluated_props_ubo_block, &props)
	}
	if depth_passes.scene {
		props.line_pass = u32(Line_Pass.Scene_Depth)
		mln_engine.group_block(mln_engine.draws_late_depth(out), &line_evaluated_props_ubo_block, &props)
	}
}

// Whether the layer draws dashes, or has textures of some that it drew.
@(private = "file", require_results)
render_line_layer_wants_update :: proc(
	self: ^Render_Line_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Line),
) -> bool {
	if len(self.dashes.textures) != 0 {
		return true
	}
	if !mln_style.transitioning_value_is_undefined(&values.transitioning.line_pattern) {
		return false
	}
	dasharray := &values.transitioning.line_dasharray
	return(
		!mln_style.transitioning_value_is_undefined(dasharray) ||
		mln_style.transitioning_value_has_transition(dasharray) \
	)
}

// Adds the dash patterns of the tiles' buckets to the layer's dash
// textures, then the layer's own, which the encode draws a dashed tile
// with when its bucket has no per-feature patterns, and drops the
// textures of the patterns that it added before and not now. A layer
// with a `line-pattern` draws no dashes.
@(private = "file")
render_line_layer_update :: proc(
	self: ^Render_Line_Layer,
	cx: ^mln_engine.Render_Layer_Update_Cx(mln_style.Line),
	tiles: []mln_engine.Frame_Tile(Line_Input),
) {
	defer line_atlas_drop_unused(&self.dashes)
	if !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.line_pattern) {
		return
	}
	layer_dasharray := mln_style.evaluated_faded(&cx.values.evaluated.paint.line_dasharray)
	for tile in tiles {
		bucket := tile.data.? or_continue
		if !dashes(&bucket.layer.paint) {
			continue
		}
		cap_ := dash_pattern_cap(bucket.bucket)
		dasharray := mln_style.evaluated_faded(&bucket.layer.paint.line_dasharray)
		if len(dasharray.from) != 0 {
			line_atlas_add(&self.dashes, dasharray.from[:], dasharray.to[:], cap_)
		}
		// A dashed draw asks for the layer's pattern even where it is empty.
		binders := mln_engine.layer_binders_get(&bucket.bucket.paint_property_binders, cx.values.style.id)
		if binders == nil || dash_array_binder_atlas(&binders.line_dasharray) == nil {
			line_atlas_add(&self.dashes, layer_dasharray.from[:], layer_dasharray.to[:], cap_)
		}
	}
}

@(private = "file")
render_line_layer_hit :: proc(
	self: ^Render_Line_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Line),
	region: ^mln_engine.Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> mln_engine.Hit {
	query_geometry, view, pixels_to_tile_units := region.geometry, region.view, region.pixels_to_tile_units
	zoom := mln_engine.view_zoom(view)
	evaluated := &values.evaluated.paint
	offset_context := mln_style.Evaluation_Context {
		zoom          = zoom,
		feature       = feature,
		feature_state = feature_state,
	}
	offset := mln_style.evaluated_evaluate_shown(&evaluated.line_offset, &offset_context)
	width := render_line_layer_line_width(evaluated, feature, zoom, feature_state)
	if geometry.heights != nil {
		return raised_line_hit(values, region, feature, geometry, width, offset)
	}
	offset *= pixels_to_tile_units
	half_width := width / 2.0 * pixels_to_tile_units

	translated_query_geometry, translated := mln_engine.translate_query_geometry(
		query_geometry,
		mln_style.evaluated_uniform(&evaluated.line_translate),
		mln_style.evaluated_uniform(&evaluated.line_translate_anchor),
		f32(-mln_engine.view_bearing_rad(view)),
		pixels_to_tile_units,
	)
	defer delete(translated_query_geometry)
	query := translated_query_geometry[:] if translated else query_geometry

	if offset != 0.0 && len(geometry.rings) != 0 {
		lines := offset_line(geometry, f64(offset))
		defer {
			for line in lines {
				delete(line)
			}
			delete(lines, context.allocator)
		}
		return mln_engine.hit_from_bool(mln_engine.polygon_intersects_buffered_multi_line(query, lines, half_width))
	}

	return mln_engine.hit_from_bool(
		mln_engine.polygon_intersects_buffered_multi_line(query, geometry.rings[:], half_width),
	)
}

// The line type of a layer's lines, dashed with `has_dasharray`, with
// `has_pattern` and with `has_gradient`.
@(private = "file", require_results)
line_type_make :: proc(has_dasharray, has_pattern, has_gradient: bool) -> Line_Type {
	switch {
	case has_dasharray && has_gradient:
		return .Gradient_Sdf
	case has_dasharray:
		return .Sdf
	case has_pattern:
		return .Pattern
	case has_gradient:
		return .Gradient
	}
	return .Simple
}

// The vertex layout and projection used by a line draw.
@(private = "file")
Line_Shape :: enum {
	Flat,
	Map,
	Viewport,
}

// The key of the shader of lines of `line_type` and `shape`, which reads
// `uniforms` and rows of paint that are `source_only` or not, in `projection`. Free it with `mln_gfx.shader_key_destroy`, or
// hand it on.
@(private = "file", require_results)
line_key :: proc(
	res: ^mln_engine.Resources,
	line_type: Line_Type,
	uniforms: mln_engine.Uniforms,
	source_only: bool,
	projection: mln_gfx.Projection_Variant,
	shape: Line_Shape,
) -> mln_gfx.Shader_Key {
	// A program and its viewport one, which read the rows from a texture, then
	// those that read them from a buffer.
	programs: [2][2]^mln_gfx.Program
	switch line_type {
	case .Sdf, .Gradient_Sdf:
		programs = {
			{&programs_line_sdf, &programs_line_sdf_viewport},
			{&programs_line_sdf_buffer, &programs_line_sdf_viewport_buffer},
		}
	case .Pattern:
		programs = {
			{&programs_line_pattern, &programs_line_pattern_viewport},
			{&programs_line_pattern_buffer, &programs_line_pattern_viewport_buffer},
		}
	case .Simple, .Gradient:
		programs = {{&programs_line, &programs_line_viewport}, {&programs_line_buffer, &programs_line_viewport_buffer}}
	}
	program := programs[int(res.context_.caps.binds_vertex_buffers)][int(shape == .Viewport)]
	// Vertex heights already include any ground displacement.
	variant := mln_gfx.projection_variant_make(mln_gfx.projection_variant_is_globe(projection), false)
	key := rows_shader(mln_engine.resources_shader_key(res, program, uniforms, variant), source_only)
	if line_type == .Gradient || line_type == .Gradient_Sdf {
		key = mln_gfx.shader_key_with_define(key, LINE_GRADIENT)
	}
	if shape != .Flat {
		key = mln_gfx.shader_key_with_define(key, LINE_HEIGHT)
	} else if shader_tile_clip(&res.context_.caps, variant) {
		key = mln_gfx.shader_key_with_define(key, LINE_PROGRAMS_TILE_CLIP)
	}
	return key
}

// The tile ID, bucket data and binders used to build a line tile's uniforms.
// Stack-built: it owns nothing.
@(private = "file")
Line_Uniform_Tile :: struct {
	tile_id: mln_engine.Unwrapped_Tile_ID,
	bucket:  mln_engine.Layer_Bucket(mln_style.Line, Line_Bucket),
	binders: ^Line_Binders, // Borrowed: valid until the frame ends.
}

// The draw of the tile's `bucket`, laid out with `evaluated`, in
// `passes`, if the layer has what it draws with. Free it with
// `line_tile_destroy`.
@(private = "file", require_results)
render_line_layer_build_tile :: proc(
	self: ^Render_Line_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Line),
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Line, Line_Bucket),
	binders: ^Line_Binders,
	evaluated: ^mln_style.Line_Paint_Properties(.Possibly_Evaluated),
	passes: mln_engine.Passes,
) -> (
	line_tile: Line_Tile,
	ok: bool,
) {
	res := &cx.res
	bucket, geometry := tile_bucket.bucket, &tile_bucket.contents.bucket_geometry
	// A camera-facing ribbon has no fixed footprint under the light.
	_, map_mesh := bucket.mesh.(Line_Mesh_Map)
	map_aligned := cx.base.raised && bucket.heights != nil && map_mesh
	uniforms := line_binders_row_uniforms(binders, evaluated)
	// What is made of the mesh so far, which a return without one drops.
	desc: mln_engine.Mesh_Desc
	defer mln_engine.mesh_desc_destroy(&desc)

	// A pattern disables the dash array.
	has_pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.line_pattern)
	has_dasharray := !has_pattern && dashes(evaluated)
	// A constant dash array's texture is the layer's, bound with the
	// draw's uniforms. Only a dashed line type has a `dash_texture`, which binds
	// it below.
	dash_texture: Maybe(mln_engine.Texture)
	if has_dasharray && !mln_style.evaluated_is_constant(&evaluated.line_dasharray) {
		dash_texture = dash_atlas_texture(res, binders) or_return
	}
	gradient_value := &cx.values.transitioning.line_gradient.value
	has_gradient := !mln_style.color_ramp_property_value_is_undefined(gradient_value)
	line_type := line_type_make(has_dasharray, has_pattern, has_gradient)

	atlases: Maybe(Atlas_Binding)
	defer if binding, held := &atlases.?; held {
		atlas_binding_destroy(binding)
	}
	switch line_type {
	case .Gradient_Sdf:
		desc.textures[IMAGE_SLOT] = dash_texture
		desc.textures[SDF_RAMP_SLOT] = render_line_layer_color_ramp_texture(self, res, cx.values, bucket) or_return
	case .Sdf:
		desc.textures[IMAGE_SLOT] = dash_texture
	case .Pattern:
		// Without a line layer, a build has no `atlas_binding_pattern`.
		when FEATURE_LAYER_LINE {
			icons := &tile_bucket.contents.textures
			if mln_engine.tile_atlas_textures_icon(icons) == nil {
				return
			}
			atlases = atlas_binding_pattern(icons, IMAGE_SLOT, true)
		}
	case .Gradient:
		desc.textures[LINE_RAMP_SLOT] = render_line_layer_color_ramp_texture(self, res, cx.values, bucket) or_return
	case .Simple:
	}
	shape: Line_Shape
	switch _ in bucket.mesh {
	case Line_Mesh_Viewport:
		shape = .Viewport
	case Line_Mesh_Map:
		shape = .Map if cx.base.raised else .Flat
	}
	desc.shader = line_key(
		res,
		line_type,
		uniforms,
		line_binders_source_rows(binders),
		cx.base.projection_variant,
		shape,
	)
	if binding, held := &atlases.?; held {
		desc.textures = atlas_binding_textures(binding, &desc.shader)
	}

	path: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&path)
	if has_dasharray || has_pattern {
		list := (&bucket.path.?) or_return
		path = mln_engine.bucket_vertices(geometry, list) or_return
	}
	gradient := line_type == .Gradient || line_type == .Gradient_Sdf
	// A gradient has a ramp only where the bucket has clipped lines,
	// whose progress it moved.
	progress: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&progress)
	if gradient {
		progress = mln_engine.bucket_vertices(geometry, &bucket.progress) or_return
	}
	// A change of terrain projection retires the tile. Without terrain
	// both modes can bind the source heights for the life of the mesh.
	bucket_heights, has_heights := bucket.heights.?
	terrain := cx.frame.ground != nil && has_heights && bucket_heights.mode == .Ground
	// Whether the terrain moves the heights, which `line_mesh_on_ground` binds.
	dynamic_: bool
	height: Maybe(mln_engine.Vertex_Binding)
	defer if binding, held := &height.?; held {
		mln_engine.vertex_binding_destroy(binding)
	}
	desc.vertices = make([dynamic]mln_engine.Vertex_Binding, 0, 5)
	switch &mesh in bucket.mesh {
	case Line_Mesh_Map:
		vertices := mln_engine.bucket_vertices(geometry, &mesh.vertices) or_return
		defer mln_engine.vertex_buffer_destroy(&vertices)
		append(
			&desc.vertices,
			mln_engine.vertex_binding_of(Line_Layout_Vertex, &vertices, line_layout_vertex_attributes[:]),
		)
		moved := mln_engine.geometry_list_is_moved(&mesh.positions)
		dynamic_ = terrain && !moved
		if cx.base.raised && !dynamic_ {
			heights: mln_engine.Vertex_Buffer
			if has_heights && moved {
				heights = mln_engine.derived_vertices(geometry, &mesh.positions) or_return
			} else {
				// Older flat tiles can remain visible while a source becomes
				// raised, at zero.
				meters := make([]f32, mln_engine.geometry_list_len(&mesh.vertices), context.temp_allocator)
				if has_heights {
					for position, i in mln_engine.geometry_list_data(&mesh.positions) {
						meters[i] = position.z
					}
				}
				heights = mln_engine.resources_vertices(res, meters)
			}
			defer mln_engine.vertex_buffer_destroy(&heights)
			height = mln_engine.height_binding(&heights, "height")
		}
	case Line_Mesh_Viewport:
		vertices := mln_engine.bucket_vertices(geometry, &mesh.vertices) or_return
		defer mln_engine.vertex_buffer_destroy(&vertices)
		append(&desc.vertices, mln_engine.vertex_binding_of(Viewport_Vertex, &vertices, viewport_vertex_attributes[:]))
		moved := mln_engine.geometry_list_is_moved(&mesh.corners)
		dynamic_ = terrain && !moved
		if !dynamic_ {
			heights: mln_engine.Vertex_Buffer
			if moved {
				heights = mln_engine.derived_vertices(geometry, &mesh.corners) or_return
			} else {
				corners := mln_engine.geometry_list_data(&mesh.corners)
				heights = mln_engine.resources_vertices(res, viewport_heights(corners, nil, context.temp_allocator)[:])
			}
			defer mln_engine.vertex_buffer_destroy(&heights)
			height = mln_engine.vertex_binding_of(Viewport_Heights, &heights, viewport_heights_attributes[:])
		}
	}
	if has_dasharray || has_pattern {
		append(&desc.vertices, mln_engine.vertex_binding_of(Line_Path_Vertex, &path, line_path_vertex_attributes[:]))
	}
	if gradient {
		append(
			&desc.vertices,
			mln_engine.vertex_binding_of(Line_Progress_Vertex, &progress, line_progress_vertex_attributes[:]),
		)
	}
	if binding, held := height.?; held {
		append(&desc.vertices, binding)
		height = nil
	}
	// Destroyed on every path that doesn't give them to the tile.
	rows: Maybe(mln_engine.Feature_Rows)
	defer if uploaded, held := &rows.?; held {
		mln_engine.feature_rows_destroy(uploaded)
	}
	if mln_gfx.shader_key_includes(&desc.shader, mln_gfx.Variants_Per_Vertex{}) {
		features := mln_engine.bucket_vertices(geometry, &bucket.features) or_return
		defer mln_engine.vertex_buffer_destroy(&features)
		append(
			&desc.vertices,
			mln_engine.vertex_binding_of(
				mln_engine.Feature_Row_Vertex,
				&features,
				mln_engine.feature_row_vertex_attributes[:],
			),
		)
		rows = mln_engine.feature_rows_upload(res, geometry, &binders.interleaved_vertex_buffer) or_return
	}
	desc.indexes = mln_engine.bucket_indexes(geometry, &bucket.triangles) or_return
	blended := passes == {.Translucent}
	desc.color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED if blended else mln_gfx.COLOR_MODE_UNBLENDED
	desc.cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED
	desc.mode = mln_gfx.DRAW_MODE_TRIANGLES
	desc.vertex_count = 0 if len(bucket.segments) == 0 else line_mesh_len(&bucket.mesh)
	desc.ranges = make([dynamic]mln_engine.Draw_Range, 0, len(bucket.segments))
	for &segment in bucket.segments {
		append(&desc.ranges, segment_base_range(&segment))
	}
	depth: Maybe(mln_engine.Objects_Mesh)
	if needs_depth_mesh(cx, map_aligned) {
		depth_desc := mln_engine.mesh_desc_clone(&desc)
		depth_desc.color_mode = {} // Writes no color.
		depth = mln_engine.resources_mesh(res, depth_desc)
	}
	mesh := mln_engine.resources_mesh(res, desc)
	desc = {}
	if uploaded, held := &rows.?; held {
		mln_engine.feature_rows_bind(uploaded, res, &mesh, LINE_ROW_BUFFER, LINE_ROW_TEXTURE)
		if depth_mesh, writes := &depth.?; writes {
			mln_engine.feature_rows_bind(uploaded, res, depth_mesh, LINE_ROW_BUFFER, LINE_ROW_TEXTURE)
		}
	}
	line_tile = {
		mesh               = mesh,
		depth              = depth,
		map_aligned        = map_aligned,
		ground             = mln_engine.Ground_Heights{} if dynamic_ else nil,
		rows               = rows,
		row_layout         = line_binders_row_layout(binders, has_pattern),
		atlases            = atlases,
		line_type          = line_type,
		passes             = passes,
		dash_cap           = dash_pattern_cap(bucket),
		color_ramp_version = self.color_ramp_version if gradient else nil,
	}
	atlases, rows = nil, nil
	return line_tile, true
}

// The texture of the color ramp of `values` for the clipped lines of `bucket`:
// a row for each part of a whole line that its clipped lines are, which covers
// only that part, so that a long line keeps the ramp's detail. `ok` is false
// where the ramp is undefined, the bucket has no clipped lines, or has more
// than a texture has rows. A `step` ramp's texels don't blend, and it has
// `step_ramp_width` of them a row. The caller owns the handle.
@(private = "file", require_results)
render_line_layer_color_ramp_texture :: proc(
	self: ^Render_Line_Layer,
	res: ^mln_engine.Resources,
	values: ^mln_engine.Layer_Values(mln_style.Line),
	bucket: ^Line_Bucket,
) -> (
	texture: mln_engine.Texture,
	ok: bool,
) {
	if len(bucket.clips) == 0 {
		return
	}
	max_texture_size := res.context_.caps.max_texture_size
	if len(bucket.clips) > int(max_texture_size) {
		warn_too_many_clips(len(bucket.clips), max_texture_size)
		return
	}
	color_value := &values.transitioning.line_gradient.value
	steps := color_ramp_steps(color_value)
	width :=
		step_ramp_width(bucket.max_clip_length, bucket.overscaling, max_texture_size) if steps else BLENDED_RAMP_WIDTH
	image := color_ramp_rows(
		color_value,
		width,
		bucket.clips[:],
		color_ramp_state_global_state(&self.color_ramp_state),
		self.color_ramp_state.camera,
	) or_return
	sampler := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler.filter = .Nearest if steps else .Linear
	sampler.wrap_u = .Clamp
	sampler.wrap_v = .Clamp
	return mln_engine.resources_image_texture(res, mln_style.shared_premultiplied_image_create(image), sampler), true
}

// The blocks of `cached`, the draw of `tile`, with the layer's values `layer`: the interpolation of the layer's values, and where
// its patterns are, in textures of `res`. A dashed draw of a constant dash
// array takes the layer's texture of it here; `ok` is false where it has none
// yet, and doesn't draw. `receiver` is where the tile is in the shadow map, zero
// where the lines receive no shadow.
@(private = "file", require_results)
render_line_layer_uniforms :: proc(
	self: ^Render_Line_Layer,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Line),
	tile: ^Line_Uniform_Tile,
	cached: ^Line_Tile,
	frame: ^mln_engine.Layer_Frame,
	res: ^mln_engine.Resources,
	receiver: mln_engine.Shadow_Tile_Receiver,
) -> (
	blocks: Line_Blocks,
	ok: bool,
) {
	pixels_to_tile_units :: mln_engine.unwrapped_tile_id_pixels_to_tile_units

	tile_id, tile_bucket, binders := tile.tile_id, tile.bucket, tile.binders
	evaluated := &layer.paint
	crossfade := layer.crossfade
	state := frame.view
	zoom := f32(mln_engine.view_zoom(state))
	int_zoom := mln_engine.view_integer_zoom(state)
	pixel_scale := f32(frame.transform_params.pixel_scale)

	ratio := pixel_scale / pixels_to_tile_units(tile_id, 1.0, zoom)
	ramp_height := f32(len(tile_bucket.bucket.clips))

	switch cached.line_type {
	case .Simple, .Gradient:
		blocks = Line_Drawable_UBO {
			shadow_flat  = receiver.flat,
			shadow_globe = receiver.globe,
			ratio        = ratio,
			color_t      = mln_engine.paint_property_binder_interpolation_factor(&binders.line_color, zoom),
			blur_t       = mln_engine.paint_property_binder_interpolation_factor(&binders.line_blur, zoom),
			opacity_t    = mln_engine.paint_property_binder_interpolation_factor(&binders.line_opacity, zoom),
			gapwidth_t   = mln_engine.paint_property_binder_interpolation_factor(&binders.line_gap_width, zoom),
			offset_t     = mln_engine.paint_property_binder_interpolation_factor(&binders.line_offset, zoom),
			width_t      = mln_engine.paint_property_binder_interpolation_factor(&binders.line_width, zoom),
			ramp_height  = ramp_height,
			row_layout   = cached.row_layout,
		}
	case .Pattern:
		texture_size: mln_gfx.Size
		if texture := mln_engine.objects_mesh_texture(&cached.mesh, res, IMAGE_SLOT); texture != nil {
			texture_size = mln_engine.resources_texture_size(res, texture)
		}
		pattern_from_t, pattern_to_t := mln_engine.cross_faded_paint_property_binder_interpolation_factor(
			&binders.line_pattern,
			zoom,
		)
		drawable := Line_Pattern_Drawable_UBO {
			shadow_flat    = receiver.flat,
			shadow_globe   = receiver.globe,
			ratio          = ratio,
			blur_t         = mln_engine.paint_property_binder_interpolation_factor(&binders.line_blur, zoom),
			opacity_t      = mln_engine.paint_property_binder_interpolation_factor(&binders.line_opacity, zoom),
			gapwidth_t     = mln_engine.paint_property_binder_interpolation_factor(&binders.line_gap_width, zoom),
			offset_t       = mln_engine.paint_property_binder_interpolation_factor(&binders.line_offset, zoom),
			width_t        = mln_engine.paint_property_binder_interpolation_factor(&binders.line_width, zoom),
			pattern_from_t = pattern_from_t,
			pattern_to_t   = pattern_to_t,
			floorwidth_t   = mln_engine.paint_property_binder_interpolation_factor(&binders.line_floor_width, zoom),
			row_layout     = cached.row_layout,
		}
		pattern := mln_style.evaluated_faded(&evaluated.line_pattern)
		tlbr :: proc(tile_bucket: mln_engine.Layer_Bucket(mln_style.Line, Line_Bucket), id: string) -> [4]f32 {
			position, found := mln_engine.layer_bucket_pattern(tile_bucket, id)
			if !found {
				return {}
			}
			defer mln_engine.image_position_destroy(&position)
			return ([4]f32)(mln_engine.image_position_tlbr(&position))
		}
		tile_props := Line_Pattern_Tile_Props_UBO {
			pattern_from = tlbr(tile_bucket, pattern.from.image_id),
			pattern_to   = tlbr(tile_bucket, pattern.to.image_id),
			scale        = {
				1.0 / pixels_to_tile_units(tile_id, 1.0, f32(int_zoom)),
				crossfade.from_scale,
				crossfade.to_scale,
				crossfade.t,
			},
			texsize      = {f32(texture_size.width), f32(texture_size.height)},
		}
		blocks = Line_Blocks_Pattern{drawable, tile_props}
	case .Sdf, .Gradient_Sdf:
		tile_ratio :: proc(tile_id: mln_engine.Unwrapped_Tile_ID, scale: f32, int_zoom: u8) -> f32 {
			return 1.0 / pixels_to_tile_units(tile_id, scale, f32(int_zoom))
		}
		sdf: Sdf_Patterns
		if atlas := dash_array_binder_atlas(&binders.line_dasharray); atlas != nil {
			// Per-feature patterns don't fade from the zoom before:
			// both samples are of this zoom's pattern, at the
			// cross-fade's two scales.
			atlas_size := atlas.image.size
			min_scale := support.min_num(crossfade.from_scale, crossfade.to_scale)
			sdf = {
				patternscale_a          = {tile_ratio(tile_id, crossfade.from_scale, int_zoom), 0.0},
				patternscale_b          = {tile_ratio(tile_id, crossfade.to_scale, int_zoom), 0.0},
				tex_y_a_or_atlas_height = f32(atlas_size.height),
				sdfgamma                = f32(atlas_size.width) / (min_scale * 256.0 * frame.pixel_ratio) / 2.0,
			}
		} else {
			dasharray := mln_style.evaluated_faded(&evaluated.line_dasharray)
			dash_pattern := line_atlas_get(&self.dashes, dasharray.from[:], dasharray.to[:], cached.dash_cap)
			if dash_pattern == nil {
				return
			}
			texture := dash_pattern_texture_texture(dash_pattern)
			if texture == nil {
				return
			}
			for mesh in line_tile_meshes(cached) {
				if mesh != nil {
					mln_engine.objects_mesh_set_texture(mesh, res, IMAGE_SLOT, texture)
				}
			}

			pos_a := &dash_pattern.from
			pos_b := &dash_pattern.to
			width_a := pos_a.width * crossfade.from_scale
			width_b := pos_b.width * crossfade.to_scale
			min_width := width_b if width_b < width_a else width_a
			texture_width := f32(dash_pattern.size.width)
			sdf = {
				patternscale_a          = {tile_ratio(tile_id, width_a, int_zoom), -pos_a.height / 2.0},
				patternscale_b          = {tile_ratio(tile_id, width_b, int_zoom), -pos_b.height / 2.0},
				tex_y_a_or_atlas_height = pos_a.y,
				tex_y_b                 = pos_b.y,
				sdfgamma                = texture_width / (min_width * 256.0 * frame.pixel_ratio) / 2.0,
			}
		}

		drawable := Line_SDF_Drawable_UBO {
			shadow_flat             = receiver.flat,
			shadow_globe            = receiver.globe,
			patternscale_a          = sdf.patternscale_a,
			patternscale_b          = sdf.patternscale_b,
			tex_y_a_or_atlas_height = sdf.tex_y_a_or_atlas_height,
			tex_y_b                 = sdf.tex_y_b,
			ratio                   = ratio,
			color_t                 = mln_engine.paint_property_binder_interpolation_factor(&binders.line_color, zoom),
			blur_t                  = mln_engine.paint_property_binder_interpolation_factor(&binders.line_blur, zoom),
			opacity_t               = mln_engine.paint_property_binder_interpolation_factor(
				&binders.line_opacity,
				zoom,
			),
			gapwidth_t              = mln_engine.paint_property_binder_interpolation_factor(
				&binders.line_gap_width,
				zoom,
			),
			offset_t                = mln_engine.paint_property_binder_interpolation_factor(
				&binders.line_offset,
				zoom,
			),
			width_t                 = mln_engine.paint_property_binder_interpolation_factor(&binders.line_width, zoom),
			floorwidth_t            = mln_engine.paint_property_binder_interpolation_factor(
				&binders.line_floor_width,
				zoom,
			),
			row_layout              = cached.row_layout,
			ramp_height             = ramp_height,
		}
		tile_props := Line_SDF_Tile_Props_UBO {
			sdfgamma = sdf.sdfgamma,
			mix      = crossfade.t,
		}
		blocks = Line_Blocks_Sdf{drawable, tile_props}
	}
	return blocks, true
}

// The block of the layer's values that its draws share.
@(private = "file", require_results)
render_line_layer_props :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Line),
	raised: bool,
	raised_opacity: f32,
	frame: ^mln_engine.Layer_Frame,
) -> Line_Evaluated_Props_UBO {
	evaluated := &layer.paint
	lighting_mix := mln_style.evaluated_uniform(&evaluated.line_lighting_mix)
	if raised {
		lighting_mix = mln_style.light_properties_resolved_ground_lighting_mix(frame.light, lighting_mix)
	} else {
		lighting_mix = layer_lighting_mix(frame, lighting_mix)
	}
	return {
		color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.line_color)),
		blur = mln_style.evaluated_uniform(&evaluated.line_blur),
		opacity = mln_style.evaluated_uniform(&evaluated.line_opacity),
		gapwidth = mln_style.evaluated_uniform(&evaluated.line_gap_width),
		offset = mln_style.evaluated_uniform(&evaluated.line_offset),
		width = mln_style.evaluated_uniform(&evaluated.line_width),
		floorwidth = mln_style.evaluated_uniform(&evaluated.line_floor_width),
		lighting_mix = lighting_mix,
		raised_opacity = raised_opacity,
	}
}
