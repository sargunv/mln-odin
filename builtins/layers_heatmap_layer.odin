package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The tiles are drawn (additively, kernel density) into a half-float
// target of the layer's own; the layer's draw on the frame colors that
// texture through the color ramp.

// The slots of the programs' textures that the draws bind.
// `port__layers__heatmap__layer__const_asserts` checks them against the
// programs.
@(private = "file")
COLOR_RAMP_SLOT :: mln_gfx.Texture_Slot(1)
@(private = "file")
IMAGE_SLOT :: mln_gfx.Texture_Slot(0)
@(private = "file")
GROUND_DEPTH_SLOT :: mln_gfx.Texture_Slot(2)
@(private = "file")
INTEGRAL_SLOT :: mln_gfx.Texture_Slot(1)
@(private)
HEATMAP_ROW_TEXTURE :: mln_gfx.Texture_Slot(0)

// The binding of the `featureRows` of the programs that read rows from a buffer.
@(private)
HEATMAP_ROW_BUFFER :: mln_gfx.FIRST_VERTICES_ID

when ODIN_TEST {
	// The slots, whose names other layers' files have too, for
	// `port__layers__heatmap__layer__const_asserts`.
	@(private)
	HEATMAP_COLOR_RAMP_SLOT :: COLOR_RAMP_SLOT
	@(private)
	HEATMAP_IMAGE_SLOT :: IMAGE_SLOT
	@(private)
	HEATMAP_GROUND_DEPTH_SLOT :: GROUND_DEPTH_SLOT
	@(private)
	HEATMAP_INTEGRAL_SLOT :: INTEGRAL_SLOT
}

// The pass the layer's draws draw in, onto the frame and into its render
// target.
@(private = "file")
RENDER_PASS :: mln_engine.Pass.Translucent

// Desired density target texels per Gaussian standard deviation (`sigma = radius / 3`)
// for point and line kernels.
//
// Keeping texels at or below `sigma / 1.5` bounds bilinear peak attenuation on
// 2D point kernels (<= 10.5%) and ridge attenuation on 1D line kernels (<= 5.4%)
// while allowing large radii to rasterize at coarse resolution.
@(private)
POINT_LINE_TEXELS_PER_SIGMA :: f32(1.5)

// Desired density target texels per Gaussian standard deviation for polygon
// shapes.
//
// A polygon edge integrates the Gaussian (`Phi(x / sigma)`), whose second
// derivative peaks at `0.242 / sigma^2`, so bilinear error stays within
// `0.03 * (h / sigma)^2` (~3% at `h = sigma`). Sampling at `sigma / 1.0`
// preserves smooth edges without oversampling medium-radius polygon layers.
@(private)
POLYGON_TEXELS_PER_SIGMA :: f32(1.0)

// Coarsest allowed density target scale, in target texels per logical pixel
// (one texel per 8 logical pixels).
@(private)
MIN_TARGET_SCALE :: f32(0.125)

// Multiplicative step between quantized target scales (powers of two).
@(private = "file")
TARGET_SCALE_STEP :: f32(2.0)

// Hysteresis factor around step boundaries so continuous zooming or pitching
// does not reallocate the density target on every frame.
@(private = "file")
TARGET_SCALE_HYSTERESIS :: f32(1.15)

// Tracks the quantized density-target scale (texels per logical pixel) across
// frames with hysteresis.
@(private)
Target_Scale :: struct {
	current: Maybe(f32),
}

@(private)
target_scale_update :: proc(
	self: ^Target_Scale,
	base_desired: Maybe(f32),
	foreshortening: f32,
	max_scale: f32,
) -> f32 {
	max_scale := max_scale if support.is_finite(max_scale) && max_scale > 0.0 else 1.0
	min_scale := support.min_num(MIN_TARGET_SCALE, max_scale)

	base_desired, ok := base_desired.?
	if !ok {
		scale: f32
		if current, has_current := self.current.?; has_current {
			scale = support.clamp_nan(current, min_scale, max_scale)
		} else {
			default_sigma := mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_RADIUS / 3.0
			scale = target_scale_quantize(POINT_LINE_TEXELS_PER_SIGMA / default_sigma, min_scale, max_scale)
		}
		self.current = scale
		return scale
	}

	shortened := support.clamp_nan(foreshortening, 0.0, 1.0)
	desired := base_desired / shortened if shortened > 0.0 else math.inf_f32(1)

	scale: f32
	if current, has_current := self.current.?; has_current && current >= min_scale && current <= max_scale {
		needs_finer := current < max_scale && desired > current * TARGET_SCALE_HYSTERESIS
		can_coarsen := current > min_scale && desired < current / (TARGET_SCALE_STEP * TARGET_SCALE_HYSTERESIS)
		scale = target_scale_quantize(desired, min_scale, max_scale) if needs_finer || can_coarsen else current
	} else {
		scale = target_scale_quantize(desired, min_scale, max_scale)
	}
	self.current = scale
	return scale
}

@(private = "file", require_results)
target_scale_quantize :: proc(desired: f32, min_scale: f32, max_scale: f32) -> f32 {
	if !support.is_finite(desired) || desired >= max_scale {
		return max_scale
	}
	if desired <= min_scale {
		return min_scale
	}
	// The power of `TARGET_SCALE_STEP`: `exp2` takes it for 2 alone.
	#assert(TARGET_SCALE_STEP == 2.0)
	step := support.exp2(support.ceil(support.ln(desired) / support.ln(TARGET_SCALE_STEP)))
	return support.clamp_nan(step, min_scale, max_scale)
}

// Vertical screen-space foreshortening (`dy_screen / dy_ground`) of a flat
// kernel halfway between the viewport center and its top edge.
//
// At `pitch == 0` every point on the ground plane shares the same depth, so
// this is `1.0`. As the camera pitches toward the horizon, distant kernels
// compress along the view axis by `cos^2(pitch + alpha) / (cos(pitch) * cos^2(alpha))`,
// where `alpha = fov / 4`.
@(private, require_results)
pitch_foreshortening :: proc(pitch: f64, fov: f64) -> f32 {
	if pitch <= 0.0 {
		return 1.0
	}
	alpha := 0.25 * support.max_num(fov, 0.0)
	top_angle := pitch + alpha
	if top_angle >= math.PI / 2.0 {
		return 0.0
	}
	cos_pitch := math.cos(pitch)
	cos_alpha := math.cos(alpha)
	denom := cos_pitch * cos_alpha * cos_alpha
	if denom <= 0.0 {
		return 0.0
	}
	cos_top := math.cos(top_angle)
	return f32(support.clamp_nan((cos_top * cos_top) / denom, 0.0, 1.0))
}

@(private = "file", require_results)
uses_shapes :: proc(values: ^mln_engine.Layer_Values(mln_style.Heatmap)) -> bool {
	mode := mln_style.property_value_as_constant(&values.style.layout.heatmap_geometry_mode)
	return mode != nil && (mode^ == .Line || mode^ == .Polygon)
}

// Free it with `mln_gfx.shader_key_destroy`.
@(private = "file", require_results)
texture_shader :: proc(
	res: ^mln_engine.Resources,
	values: ^mln_engine.Layer_Values(mln_style.Heatmap),
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	shader := mln_engine.resources_shader_key(res, &programs_heatmap_texture, {}, projection)
	mln_gfx.shader_key_set_define(&shader, SHAPES, uses_shapes(values))
	return shader
}

@(private = "file", require_results)
intersects_buffered_rings :: proc(
	region: ^mln_engine.Query_Region,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	radius: f32,
	close: bool,
) -> bool {
	shape_radius := support.max_num(radius, 1.0)
	is_globe := mln_engine.view_is_globe(region.view)
	for ring in geometry.rings {
		if len(ring) < 2 {
			continue
		}
		closes := close && ring[0] != ring[len(ring) - 1]
		segments := len(ring) if closes else len(ring) - 1
		for i in 0 ..< segments {
			a, b := ring[i], ring[i + 1 if i + 1 < len(ring) else 0]
			if a == b {
				continue
			}
			scale := f32(1.0)
			if is_globe {
				mid := [2]f64{support.midpoint(f64(a.x), f64(b.x)), support.midpoint(f64(a.y), f64(b.y))}
				scale = f32(mln_engine.tile_projector_map_aligned_scale_at(region.projector, &mid))
			}
			radius_in_tile := shape_radius * region.pixels_to_tile_units * scale
			line := [2]mln_style.Geometry_Coordinate{a, b}
			if mln_engine.polygon_intersects_buffered_line(region.geometry, line[:], radius_in_tile) {
				return true
			}
		}
	}
	return false
}

// It starts as the zero value with an `allocator`. Free it with
// `heatmap_tile_destroy`.
@(private)
Heatmap_Tile :: struct {
	meshes:    Maybe(Meshes), // Owned.
	masked:    ^Masked, // Owned. nil for none.
	allocator: runtime.Allocator, // That of the box of `masked`.
}

@(private = "file")
heatmap_tile_destroy :: proc(self: ^Heatmap_Tile) {
	heatmap_tile_clear_meshes(self)
	heatmap_tile_clear_masked(self)
	self^ = {}
}

// Frees the meshes, if any.
@(private = "file")
heatmap_tile_clear_meshes :: proc(self: ^Heatmap_Tile) {
	if meshes, ok := &self.meshes.?; ok {
		meshes_destroy(meshes)
	}
	self.meshes = nil
}

// Frees the masked bucket, if any, and its box.
@(private = "file")
heatmap_tile_clear_masked :: proc(self: ^Heatmap_Tile) {
	if self.masked != nil {
		masked_destroy(self.masked)
		free(self.masked, self.allocator)
	}
	self.masked = nil
}

// Free it with `masked_destroy`.
@(private = "file")
Masked :: struct {
	bounds:    [][4]i16, // Owned.
	bucket:    Heatmap_Bucket, // Owned.
	geometry:  mln_engine.Bucket_Geometry, // Owned.
	allocator: runtime.Allocator, // That of `bounds`.
}

// Frees what it owns, but not the box it is in.
@(private = "file")
masked_destroy :: proc(self: ^Masked) {
	delete(self.bounds, self.allocator)
	heatmap_bucket_destroy(&self.bucket)
	mln_engine.bucket_geometry_destroy(&self.geometry)
	self^ = {}
}

// Free it with `meshes_destroy`.
@(private = "file")
Meshes :: struct {
	// The rows that the draws of the points, lines and polygons read; nil where
	// they read none.
	point_rows:   Maybe(mln_engine.Feature_Rows), // Owned.
	line_rows:    Maybe(mln_engine.Feature_Rows), // Owned.
	polygon_rows: Maybe(mln_engine.Feature_Rows), // Owned.
	points:       Maybe(Point_Draw), // Owned.
	shapes:       [dynamic]Shape_Draw, // Owned.
}

@(private = "file")
meshes_destroy :: proc(self: ^Meshes) {
	for group in ([?]^Maybe(mln_engine.Feature_Rows){&self.point_rows, &self.line_rows, &self.polygon_rows}) {
		if rows, ok := &group.?; ok {
			mln_engine.feature_rows_destroy(rows)
		}
	}
	if points, ok := &self.points.?; ok {
		point_draw_destroy(points)
	}
	support.destroy_list(&self.shapes, shape_draw_destroy)
	self^ = {}
}

// Free it with `shape_draw_destroy`.
@(private = "file")
Shape_Draw :: struct {
	// The index of the drawn `Shape_Bucket` in the bucket's `shapes`.
	index:   int,
	mesh:    mln_engine.Objects_Mesh, // Owned.
	heights: mln_engine.Ground_Heights, // Owned.
}

@(private = "file")
shape_draw_destroy :: proc(self: ^Shape_Draw) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	mln_engine.ground_heights_destroy(&self.heights)
	self^ = {}
}

// Over `ground`, stands `draw`, which draws `shapes` in `tile_id`, on the
// heights under its instances, where those it reads are not valid any more.
@(private = "file")
shape_draw_stand :: proc(
	draw: ^Shape_Draw,
	res: ^mln_engine.Resources,
	ground: ^mln_engine.Frame_Ground,
	tile_id: mln_engine.Overscaled_Tile_ID,
	shapes: ^Shape_Bucket,
) {
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
	if mln_engine.ground_heights_is_valid_for(&draw.heights, ground, unwrapped) {
		return
	}
	centers := shapes.positions[:]
	repeated: [dynamic][2]i16
	defer delete(repeated)
	if !shape_bucket_has_neighbors(shapes) {
		repeated = make([dynamic][2]i16, 0, len(centers) / 3 * 4)
		for i in 0 ..< len(centers) / 3 {
			a, b, c := centers[i * 3], centers[i * 3 + 1], centers[i * 3 + 2]
			append(&repeated, a, b, c, c)
		}
		centers = repeated[:]
	}
	buffer, ok := mln_engine.ground_heights_stand(&draw.heights, res, ground, unwrapped, centers)
	if !ok {
		return
	}
	defer mln_engine.vertex_buffer_destroy(&buffer)
	attributes := make([dynamic]mln_engine.Vertex_Attribute, 0, 1)
	append(&attributes, mln_engine.Vertex_Attribute{name = "ground_height", format = .Float4})
	binding := mln_engine.vertex_binding_make(&buffer, u32(size_of([4]f32)), attributes)
	defer mln_engine.vertex_binding_destroy(&binding)
	mln_engine.objects_mesh_set_paint(&draw.mesh, res, &binding)
}

// Make it with `render_heatmap_layer_make`; free it with
// `render_heatmap_layer_destroy`.
@(private)
Render_Heatmap_Layer :: struct {
	integral:                Maybe(mln_engine.Texture), // Owned.
	template:                Maybe(Shape_Template), // Owned.
	// Compared by identity with the image of `color_ramp_texture`.
	color_ramp:              ^mln_style.Shared_Premultiplied_Image, // Strong.
	color_ramp_state:        Color_Ramp_State, // Owned.

	// The target the tiles draw their heat into, which the layer's draw
	// colors onto the frame.
	target:                  Maybe(mln_engine.Target), // Owned.
	// Quantized density-target scale (texels per logical pixel), kept with
	// hysteresis across frames.
	target_scale:            Target_Scale,
	shared_texture_vertices: Maybe(mln_engine.Vertex_Buffer), // Owned.
	// The color pass depends on the density encoding and the depth binding.
	texture:                 Maybe(Render_Heatmap_Layer_Texture), // Owned.
	// The texture of the color ramp image that `texture` samples, made
	// again for a new image.
	color_ramp_texture:      Maybe(Render_Heatmap_Layer_Color_Ramp_Texture), // Owned.
	// Shared 3 by 3 grid template instanced for large kernels on the globe,
	// created on first use.
	grid:                    Maybe(Point_Grid_Template), // Owned.
}

// The mesh of the color pass, and the key of its shader.
@(private)
Render_Heatmap_Layer_Texture :: struct {
	shader: mln_gfx.Shader_Key, // Owned.
	mesh:   mln_engine.Objects_Mesh, // Owned.
}

// The texture of a color ramp, and the image it was made of.
@(private)
Render_Heatmap_Layer_Color_Ramp_Texture :: struct {
	image:   ^mln_style.Shared_Premultiplied_Image, // Strong.
	texture: mln_engine.Texture, // Owned.
}

@(private = "file")
render_heatmap_layer_destroy :: proc(self: ^Render_Heatmap_Layer) {
	if integral, ok := &self.integral.?; ok {
		mln_engine.store_shared_destroy(integral)
	}
	if template, ok := &self.template.?; ok {
		shape_template_destroy(template)
	}
	support.arc_release(self.color_ramp)
	color_ramp_state_destroy(&self.color_ramp_state)
	if target, ok := &self.target.?; ok {
		mln_engine.target_destroy(target)
	}
	if vertices, ok := &self.shared_texture_vertices.?; ok {
		mln_engine.vertex_buffer_destroy(vertices)
	}
	if texture, ok := &self.texture.?; ok {
		mln_gfx.shader_key_destroy(&texture.shader)
		mln_engine.objects_mesh_destroy(&texture.mesh)
	}
	if texture, ok := &self.color_ramp_texture.?; ok {
		support.arc_release(texture.image)
		mln_engine.store_shared_destroy(&texture.texture)
	}
	if grid, ok := &self.grid.?; ok {
		point_grid_template_destroy(grid)
	}
	self^ = {}
}

@(private = "file")
render_heatmap_layer_update_color_ramp :: proc(
	self: ^Render_Heatmap_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Heatmap),
) {
	color_value := mln_style.color_ramp_property_value_clone(&values.transitioning.heatmap_color.value)
	defer mln_style.color_ramp_property_value_destroy(&color_value)
	if mln_style.color_ramp_property_value_is_undefined(&color_value) {
		mln_style.color_ramp_property_value_destroy(&color_value)
		color_value = mln_style.default_heatmap_color()
	}

	// The texture shares the ramp image, so a new one replaces it.
	image, ok := color_ramp_image(
		&color_value,
		BLENDED_RAMP_WIDTH,
		color_ramp_state_global_state(&self.color_ramp_state),
		self.color_ramp_state.camera,
	)
	if ok {
		support.arc_release(self.color_ramp)
		self.color_ramp = mln_style.shared_premultiplied_image_create(image)
	}
}

// The type of `render_heatmap_layer_type`.
@(private = "file")
Render_Heatmap_Layer_Table :: mln_engine.Layer_Type(
	Render_Heatmap_Layer,
	mln_style.Heatmap,
	mln_engine.Features(Heatmap_Layout, mln_style.Heatmap, Heatmap_Bucket),
	Heatmap_Tile,
)

// Not written after start.
@(private)
render_heatmap_layer_type := Render_Heatmap_Layer_Table {
	style = &mln_style.heatmap_style_layer_type,
	layout = &heatmap_layout_type,
	TERRAIN = mln_engine.Render_Layer_Ground_Depth.Fog,
	new = render_heatmap_layer_make,
	evaluate = render_heatmap_layer_evaluate,
	shaders = render_heatmap_layer_shaders,
	tile = render_heatmap_layer_tile,
	prepare = render_heatmap_layer_prepare,
	query_radius = proc(
		data: mln_engine.Layer_Bucket(mln_style.Heatmap, Heatmap_Bucket),
		layer: ^mln_engine.Evaluated_Layer(mln_style.Heatmap),
	) -> f32 {
		return heatmap_bucket_query_radius(data.bucket, layer)
	},
	hit = render_heatmap_layer_hit,
	destroy = render_heatmap_layer_destroy,
	destroy_tile = heatmap_tile_destroy,
}

// Returns memory from `allocator`; free it with `render_heatmap_layer_destroy`.
@(private = "file")
render_heatmap_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Heatmap),
	allocator: runtime.Allocator,
) -> Render_Heatmap_Layer {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 1}, allocator)
	return {color_ramp = mln_style.shared_premultiplied_image_create(image, allocator)}
}

@(private = "file")
render_heatmap_layer_evaluate :: proc(
	self: ^Render_Heatmap_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Heatmap),
) -> mln_engine.Evaluation {
	// Build the ramp here rather than in transition(), which has no global state.
	color := &cx.values.transitioning.heatmap_color.value
	if color_ramp_state_update(&self.color_ramp_state, color, cx.parameters) {
		render_heatmap_layer_update_color_ramp(self, cx.values)
	}
	if mln_style.evaluated_uniform(&cx.evaluated.paint.heatmap_opacity) > 0.0 {
		evaluation := mln_engine.EVALUATION_TRANSLUCENT
		evaluation.lighting_mix = mln_style.evaluated_uniform(&cx.evaluated.paint.heatmap_lighting_mix)
		return evaluation
	}
	return mln_engine.EVALUATION_NONE
}

// The shader of points' kernels in `projection`, of the variant that reads
// `uniforms`, the layer's constant paint properties, from uniforms. Free it with
// `mln_gfx.shader_key_destroy`, or hand it on.
@(private = "file", require_results)
kernels_shader :: proc(
	res: ^mln_engine.Resources,
	uniforms: mln_engine.Uniforms,
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	program := &programs_heatmap_buffer if res.context_.caps.binds_vertex_buffers else &programs_heatmap
	return mln_engine.resources_shader_key(res, program, uniforms, projection)
}

// `kernels_shader` of the lines and polygons.
@(private = "file", require_results)
shapes_shader :: proc(
	res: ^mln_engine.Resources,
	uniforms: mln_engine.Uniforms,
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	program := &programs_heatmap_shape_buffer if res.context_.caps.binds_vertex_buffers else &programs_heatmap_shape
	return mln_engine.resources_shader_key(res, program, uniforms, projection)
}

// `kernels_shader` of the grids that points near a view of the globe's edge
// draw with.
@(private = "file", require_results)
grids_shader :: proc(
	res: ^mln_engine.Resources,
	uniforms: mln_engine.Uniforms,
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	program := &programs_heatmap_grid_buffer if res.context_.caps.binds_vertex_buffers else &programs_heatmap_grid
	return mln_engine.resources_shader_key(res, program, uniforms, projection)
}

// The kernels' shader and on the globe their grids', of the variant that
// reads the constant paint values from uniforms, and the color pass with and without a depth texture.
@(private = "file")
render_heatmap_layer_shaders :: proc(self: ^Render_Heatmap_Layer, cx: ^mln_engine.Shaders_Cx(mln_style.Heatmap)) {
	uniforms := heatmap_binders_uniforms(&cx.values.evaluated.paint)
	kernels := kernels_shader(&cx.res, uniforms, cx.projection)
	mln_engine.shaders_cx_add(cx, kernels)
	if mln_gfx.projection_variant_is_globe(cx.projection) {
		mln_engine.shaders_cx_add(cx, grids_shader(&cx.res, uniforms, cx.projection))
	}
	// Polygon mode draws line features as lines too.
	if uses_shapes(cx.values) {
		shapes := shapes_shader(&cx.res, uniforms, cx.projection)
		mode := mln_style.property_value_as_constant(&cx.values.style.layout.heatmap_geometry_mode)
		if mode != nil && mode^ == .Polygon {
			mln_engine.shaders_cx_add(cx, mln_gfx.shader_key_clone(&shapes))
			mln_engine.shaders_cx_add(cx, mln_gfx.shader_key_with_define(shapes, POLYGON))
		} else {
			mln_engine.shaders_cx_add(cx, shapes)
		}
	}
	mln_engine.shaders_cx_add(cx, texture_shader(&cx.res, cx.values, .Mercator))
	if mln_gfx.projection_variant_stands(cx.projection) {
		mln_engine.shaders_cx_add(cx, texture_shader(&cx.res, cx.values, .Terrain))
	}
}

// The draw of a tile's kernels into the layer's target. Takes ownership of
// `previous`, which it destroys.
@(private = "file")
render_heatmap_layer_tile :: proc(
	self: ^Render_Heatmap_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Heatmap),
	tile: mln_engine.Frame_Tile(mln_engine.Features(Heatmap_Layout, mln_style.Heatmap, Heatmap_Bucket)),
	data: mln_engine.Layer_Bucket(mln_style.Heatmap, Heatmap_Bucket),
	previous: Maybe(Heatmap_Tile),
) -> Maybe(Heatmap_Tile) {
	previous := previous
	defer if value, ok := &previous.?; ok {
		heatmap_tile_destroy(value)
	}
	if _, drawn := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS); !drawn {
		return nil
	}
	return Heatmap_Tile{allocator = context.allocator}
}

// Pushes the tiles' draws into the layer's target, sized from the
// smallest visible kernel radius, and the layer's draw of the frame,
// which colors the target's heat onto it.
@(private = "file")
render_heatmap_layer_prepare :: proc(
	self: ^Render_Heatmap_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Heatmap, Heatmap_Tile),
	render_tiles: []mln_engine.Frame_Tile(mln_engine.Features(Heatmap_Layout, mln_style.Heatmap, Heatmap_Bucket)),
	out: ^mln_engine.Draws,
) {
	viewport_size := mln_engine.view_size(cx.frame.view)
	dest := mln_engine.render_layer_prepare_cx_destination_size(cx)
	max_side := max(cx.res.context_.caps.max_texture_size, 1)
	max_dim := f32(max(viewport_size.width, viewport_size.height, 1))
	gpu_max_scale := f32(max_side) / max_dim
	dest_scale := support.max_num(
		f32(dest.width) / f32(max(viewport_size.width, 1)),
		f32(dest.height) / f32(max(viewport_size.height, 1)),
	)
	max_scale := support.min_num(support.min_num(cx.frame.pixel_ratio, dest_scale), gpu_max_scale)
	desired_scale := render_heatmap_layer_visible_desired_scale(cx, render_tiles)
	foreshortening := pitch_foreshortening(mln_engine.view_pitch(cx.frame.view), mln_engine.view_fov(cx.frame.view))
	target_scale := target_scale_update(&self.target_scale, desired_scale, foreshortening, max_scale)
	size := mln_gfx.Size {
		width  = clamp(
			support.saturating_cast(u32, support.round(f64(viewport_size.width) * f64(target_scale))),
			1,
			max_side,
		),
		height = clamp(
			support.saturating_cast(u32, support.round(f64(viewport_size.height) * f64(target_scale))),
			1,
			max_side,
		),
	}
	// The tiles' draws add their heat to none.
	if self.target == nil {
		self.target = mln_engine.resources_target(&cx.res, size, .Half_Float, mln_gfx.RGBA_TRANSPARENT)
	}
	target, _ := &self.target.?
	mln_engine.target_set_size(target, &cx.res, size)
	split_density := !cx.res.context_.caps.half_float_render_targets && uses_shapes(cx.values)
	group := mln_engine.draws_target(out, target)
	density_range := render_heatmap_layer_draw_tiles(self, cx, render_tiles, group, split_density, target_scale)
	// Bilinear slopes change abruptly at texel boundaries. On an enlarged
	// density texture this makes saturated contours wobble as the map pans.
	cubic_size: [2]f32
	if size.width < dest.width || size.height < dest.height {
		cubic_size = {f32(size.width), f32(size.height)}
	}
	render_heatmap_layer_draw_texture(self, cx, out, density_range, cubic_size)
}

@(private = "file")
render_heatmap_layer_hit :: proc(
	self: ^Render_Heatmap_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Heatmap),
	region: ^mln_engine.Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> mln_engine.Hit {
	context_ := mln_style.Evaluation_Context {
		zoom          = mln_engine.view_zoom(region.view),
		feature       = feature,
		feature_state = feature_state,
		canonical     = &region.tile_id.canonical,
		world         = mln_engine.view_world(region.view),
		global_state  = region.global_state,
	}
	evaluated_radius := mln_style.evaluated_evaluate(&values.evaluated.paint.heatmap_radius, &context_)
	radius := support.clamp_nan(evaluated_radius, 0.0, MAX_HEATMAP_RADIUS)
	mode: mln_style.Heatmap_Geometry_Mode_Type
	if constant := mln_style.property_value_as_constant(&values.style.layout.heatmap_geometry_mode); constant != nil {
		mode = constant^
	}
	kind := mln_style.geometry_tile_feature_feature_type(feature)

	if mode == .Point || kind == .Point {
		for ring in geometry.rings {
			for point in ring {
				x, y := i32(point.x), i32(point.y)
				if x < 0 || x >= mln_style.EXTENT || y < 0 || y >= mln_style.EXTENT {
					continue
				}
				elevation := mln_engine.query_region_ground_height(region, point)
				drawn := ([2]f64)(point)
				plane: mln_style.Geometry_Coordinates
				defer delete(plane)
				query := region.geometry
				if region.ground != nil {
					plane = mln_engine.query_region_plane_geometry(region, elevation, {0.0, 0.0}, .Viewport)
					query = plane[:]
				}
				size :=
					radius *
					region.pixels_to_tile_units *
					f32(mln_engine.tile_projector_map_aligned_scale_at(region.projector, &drawn))
				if mln_engine.polygon_intersects_buffered_point(query, point, size) &&
				   (!mln_engine.view_is_globe(region.view) ||
						   !mln_engine.tile_projector_project_as_drawn(region.projector, &drawn, elevation).occluded) {
					return mln_engine.Hit_In_Place{}
				}
			}
		}
		return mln_engine.Hit_Miss{}
	}

	if mode == .Polygon && kind == .Polygon {
		covers :: proc(
			polygon: ^mln_style.Tile_Feature_Geometry_Collection,
			points: []mln_style.Geometry_Coordinate,
		) -> bool {
			outer, holes := polygon.rings[0][:], polygon.rings[1:]
			next: for p in points {
				if !mln_engine.polygon_contains_point(outer, p) {
					continue
				}
				for hole in holes {
					if mln_engine.polygon_contains_point(hole[:], p) {
						continue next
					}
				}
				return true
			}
			return false
		}
		polygons := mln_style.classify_rings(geometry)
		defer {
			support.destroy_all(polygons[:], mln_style.tile_feature_geometry_collection_destroy)
			delete(polygons, context.allocator)
		}
		for &polygon in polygons {
			if len(polygon.rings) == 0 {
				continue
			}
			if mln_style.signed_area(polygon.rings[0][:]) == 0.0 {
				continue
			}
			if covers(&polygon, region.geometry) || intersects_buffered_rings(region, &polygon, radius, true) {
				return mln_engine.Hit_In_Place{}
			}
		}
		return mln_engine.Hit_Miss{}
	}

	return mln_engine.hit_from_bool(intersects_buffered_rings(region, geometry, radius, kind == .Polygon))
}

// The meshes of `bucket`, the tile's of `source` or the part of it that a mask
// keeps, whose uploaded data `geometry` holds, with the paint of `source`. Not ok
// where that holds no paint of the layer's or data that isn't uploaded. Returns
// memory from `allocator`; free it with `meshes_destroy`.
@(private = "file", require_results)
render_heatmap_layer_meshes :: proc(
	self: ^Render_Heatmap_Layer,
	res: ^mln_engine.Resources,
	values: ^mln_engine.Layer_Values(mln_style.Heatmap),
	projection: mln_gfx.Projection_Variant,
	source: mln_engine.Layer_Bucket(mln_style.Heatmap, Heatmap_Bucket),
	bucket: ^Heatmap_Bucket,
	geometry: ^mln_engine.Bucket_Geometry,
	allocator := context.allocator,
) -> (
	meshes: Meshes,
	ok: bool,
) {
	upload :: proc(
		res: ^mln_engine.Resources,
		source: mln_engine.Layer_Bucket(mln_style.Heatmap, Heatmap_Bucket),
		binders: ^Heatmap_Binders,
	) -> (
		rows: mln_engine.Feature_Rows,
		ok: bool,
	) {
		return mln_engine.feature_rows_upload(
			res,
			&source.contents.bucket_geometry,
			&binders.interleaved_vertex_buffer,
			heatmap_binders_depends_on_feature_state(binders),
		)
	}
	// The rows of `features` as a vertex buffer's attribute.
	bind_features :: proc(
		geometry: ^mln_engine.Bucket_Geometry,
		features: ^mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex),
	) -> (
		binding: mln_engine.Vertex_Binding,
		ok: bool,
	) {
		buffer := mln_engine.bucket_vertices(geometry, features) or_return
		defer mln_engine.vertex_buffer_destroy(&buffer)
		attributes := mln_engine.feature_row_vertex_attributes[:]
		return mln_engine.vertex_binding_of(mln_engine.Feature_Row_Vertex, &buffer, attributes), true
	}
	draws := Meshes {
		shapes = make([dynamic]Shape_Draw, 0, len(bucket.shapes), allocator),
	}
	defer meshes_destroy(&draws)
	stands := mln_gfx.projection_variant_stands(projection)
	for &shapes, index in bucket.shapes {
		// Shared interior strips of a terrain mesh cancel on flat
		// projections; skip them while replacement layouts load after
		// terrain is turned off.
		if shapes.shape == .Fold && !stands {
			continue
		}
		binders := mln_engine.layer_binders_get(
			heatmap_bucket_shape_paint(source.bucket, shapes.shape),
			values.style.id,
		)
		if binders == nil {
			return {}, false
		}
		instances := mln_engine.bucket_vertices(geometry, &shapes.instances) or_return
		defer mln_engine.vertex_buffer_destroy(&instances)
		if self.template == nil {
			self.template = shape_template_make(res)
		}
		template, _ := &self.template.?
		shader := shapes_shader(res, heatmap_binders_row_uniforms(binders, &values.evaluated.paint), projection)
		defer mln_gfx.shader_key_destroy(&shader)
		instance_bindings := make([dynamic]mln_engine.Vertex_Binding, 0, 3)
		defer support.destroy_list(&instance_bindings, mln_engine.vertex_binding_destroy)
		append(
			&instance_bindings,
			mln_engine.vertex_binding_of(Shape_Instance, &instances, shape_instance_attributes[:]),
		)
		if stands {
			neighbors: mln_engine.Vertex_Binding
			if shape_bucket_has_neighbors(&shapes) {
				buffer := mln_engine.bucket_vertices(geometry, &shapes.neighbors) or_return
				neighbors = mln_engine.vertex_binding_of(Neighbor, &buffer, neighbor_attributes[:])
				mln_engine.vertex_buffer_destroy(&buffer)
			} else {
				own_third := make([dynamic]mln_engine.Vertex_Attribute, 0, 1)
				append(&own_third, OWN_THIRD)
				neighbors = mln_engine.vertex_binding_make(&instances, u32(size_of(Shape_Instance)), own_third)
			}
			append(&instance_bindings, neighbors)
		}
		rows := &draws.line_rows if shapes.shape == .Line else &draws.polygon_rows
		if mln_gfx.shader_key_includes(&shader, mln_gfx.Variants_Per_Vertex{}) {
			append(&instance_bindings, bind_features(geometry, &shapes.features) or_return)
			if rows^ == nil {
				rows^ = upload(res, source, binders) or_return
			}
		}
		textures: mln_engine.Textures
		if shapes.shape != .Line {
			shader = mln_gfx.shader_key_with_define(shader, POLYGON)
			if self.integral == nil {
				texture := mln_engine.resources_texture(res, .R16_Float, linear_clamped())
				data := integral_table()
				size := mln_gfx.Size{INTEGRAL_TABLE_SIDE, INTEGRAL_TABLE_SIDE}
				if err := mln_engine.resources_write_texture(res, &texture, slice.to_bytes(data[:]), size);
				   err != nil {
					text := strings.builder_make(context.temp_allocator)
					strings.write_string(&text, "Uploading heatmap integral table failed: ")
					mln_gfx.gpu_error_format(&text, err)
					mln_engine.resources_fail(res, strings.to_string(text))
				}
				self.integral = texture
			}
			table, _ := &self.integral.?
			textures[INTEGRAL_SLOT] = mln_engine.store_shared_clone(table)
		}
		vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
		append(&vertices, mln_engine.vertex_binding_of(Shape_Corner, &template.vertices, shape_corner_attributes[:]))
		mesh := mln_engine.resources_mesh(
			res,
			mln_engine.Mesh_Desc {
				shader = shader,
				color_mode = mln_gfx.COLOR_MODE_ADDITIVE,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode = mln_gfx.DRAW_MODE_TRIANGLES,
				vertices = vertices,
				vertex_count = SHAPE_TEMPLATE_VERTEX_COUNT,
				instances = instance_bindings,
				indexes = mln_engine.store_shared_clone(&template.indexes),
				ranges = shape_template_ranges(&shapes),
				textures = textures,
			},
		)
		shader, instance_bindings = {}, {}
		if uploaded, reads := &rows.?; reads {
			mln_engine.feature_rows_bind(uploaded, res, &mesh, HEATMAP_ROW_BUFFER, HEATMAP_ROW_TEXTURE)
		}
		append(&draws.shapes, Shape_Draw{index = index, mesh = mesh})
	}
	if mln_engine.geometry_list_is_empty(&bucket.vertices) {
		meshes, draws = draws, {}
		return meshes, true
	}
	binders := mln_engine.layer_binders_get(&source.bucket.paint_property_binders, values.style.id)
	if binders == nil {
		return {}, false
	}
	vertices := mln_engine.bucket_vertices(geometry, &bucket.vertices) or_return
	defer mln_engine.vertex_buffer_destroy(&vertices)
	shader := kernels_shader(res, heatmap_binders_row_uniforms(binders, &values.evaluated.paint), projection)
	defer mln_gfx.shader_key_destroy(&shader)
	bindings := make([dynamic]mln_engine.Vertex_Binding, 0, 2)
	defer support.destroy_list(&bindings, mln_engine.vertex_binding_destroy)
	append(
		&bindings,
		mln_engine.vertex_binding_of(Heatmap_Layout_Vertex, &vertices, heatmap_layout_vertex_attributes[:]),
	)
	if mln_gfx.shader_key_includes(&shader, mln_gfx.Variants_Per_Vertex{}) {
		append(&bindings, bind_features(geometry, &bucket.features) or_return)
		draws.point_rows = upload(res, source, binders) or_return
	}
	indexes := mln_engine.resources_quad_indexes(res)
	ranges := make([dynamic]mln_engine.Draw_Range, 0, len(bucket.segments))
	for &segment in bucket.segments {
		append(&ranges, segment_base_range(&segment))
	}
	mesh := mln_engine.resources_mesh(
		res,
		mln_engine.Mesh_Desc {
			shader = shader,
			color_mode = mln_gfx.COLOR_MODE_ADDITIVE,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = bindings,
			vertex_count = mln_engine.geometry_list_len(&bucket.vertices),
			indexes = indexes,
			ranges = ranges,
		},
	)
	shader, bindings = {}, {}
	if rows, has_rows := &draws.point_rows.?; has_rows {
		mln_engine.feature_rows_bind(rows, res, &mesh, HEATMAP_ROW_BUFFER, HEATMAP_ROW_TEXTURE)
	}
	draws.points = Point_Draw {
		quad = mesh,
	}
	meshes, draws = draws, {}
	return meshes, true
}

// Desired unforeshortened density-target scale (texels per logical pixel)
// across the tiles `render_heatmap_layer_draw_tiles` will draw, or nil when no
// visible tile holds geometry and the radius is data-driven.
@(private = "file", require_results)
render_heatmap_layer_visible_desired_scale :: proc(
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Heatmap, Heatmap_Tile),
	render_tiles: []mln_engine.Frame_Tile(mln_engine.Features(Heatmap_Layout, mln_style.Heatmap, Heatmap_Bucket)),
) -> Maybe(f32) {
	evaluated := &cx.values.evaluated.paint
	uniform_radius, uniform := mln_style.evaluated_constant(&evaluated.heatmap_radius)
	mode := mln_style.property_value_as_constant(&cx.values.style.layout.heatmap_geometry_mode)
	// Fast path: point and line modes have no polygon shapes, so a uniform
	// radius determines the desired scale without scanning tiles.
	if uniform && (mode == nil || mode^ != .Polygon) {
		return desired_scale_of(POINT_LINE_TEXELS_PER_SIGMA, uniform_radius)
	}

	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	min_point_line: Maybe(f32)
	min_polygon: Maybe(f32)
	for tile in render_tiles {
		render_data := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS) or_continue
		if mln_engine.tile_mask_is_empty(&tile.tile.mask) {
			continue
		}
		pl, poly := heatmap_bucket_min_radius_by_kind(render_data.bucket, layer_id, uniform_radius if uniform else nil)
		if radius, ok := pl.?; ok {
			current, has_current := min_point_line.?
			min_point_line = support.min_num(current, radius) if has_current else radius
		}
		if radius, ok := poly.?; ok {
			current, has_current := min_polygon.?
			min_polygon = support.min_num(current, radius) if has_current else radius
		}
	}
	point_line, has_point_line := min_point_line.?
	polygon, has_polygon := min_polygon.?
	pl_desired := desired_scale_of(POINT_LINE_TEXELS_PER_SIGMA, point_line)
	poly_desired := desired_scale_of(POLYGON_TEXELS_PER_SIGMA, polygon)
	if has_point_line && has_polygon {
		return support.max_num(pl_desired, poly_desired)
	}
	if has_point_line {
		return pl_desired
	}
	if has_polygon {
		return poly_desired
	}
	if uniform {
		return desired_scale_of(POLYGON_TEXELS_PER_SIGMA, uniform_radius)
	}
	return nil
}

// The target scale, in texels per logical pixel, at which a kernel of `radius`
// pixels, clamped to `[1.0, MAX_HEATMAP_RADIUS]`, has `texels_per_sigma`.
@(private = "file", require_results)
desired_scale_of :: proc(texels_per_sigma: f32, radius: f32) -> f32 {
	return texels_per_sigma / (support.clamp_nan(radius, 1.0, MAX_HEATMAP_RADIUS) / 3.0)
}

// The largest `heatmap-radius` of `binders`' features, or else the constant
// value or the default, at most `MAX_HEATMAP_RADIUS`.
@(private = "file", require_results)
max_radius :: proc(
	binders: ^Heatmap_Binders,
	evaluated: ^mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated),
) -> f32 {
	if radius, ok := binders.heatmap_radius.statistics.max.?; ok {
		return support.min_num(radius, MAX_HEATMAP_RADIUS)
	}
	default := mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_RADIUS
	return support.min_num(mln_style.evaluated_constant_or(&evaluated.heatmap_radius, default), MAX_HEATMAP_RADIUS)
}

// The largest `heatmap-weight` of `binders`' features, or else the constant
// value or the default.
@(private = "file", require_results)
max_weight :: proc(
	binders: ^Heatmap_Binders,
	evaluated: ^mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated),
) -> f32 {
	if weight, ok := binders.heatmap_weight.statistics.max.?; ok {
		return weight
	}
	default := mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_WEIGHT
	return mln_style.evaluated_constant_or(&evaluated.heatmap_weight, default)
}

// How many pixels the kernels of the points of `binders`' features reach at most.
@(private = "file", require_results)
point_reach :: proc(
	binders: ^Heatmap_Binders,
	evaluated: ^mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated),
) -> f32 {
	// Effective zero and Gaussian coefficient matching the heatmap vertex
	// shader, used to bound the extruded kernel quad radius.
	ZERO :: f32(1.0) / f32(255.0) / f32(128.0)
	GAUSS_COEF :: f32(0.398_942_3)
	intensity := mln_style.evaluated_uniform(&evaluated.heatmap_intensity)
	heat := support.max_num(max_weight(binders, evaluated), ZERO) * support.max_num(intensity, ZERO) * GAUSS_COEF
	scale := math.sqrt(support.max_num(-2.0 * support.ln(ZERO / heat), 0.0)) / 3.0
	return max_radius(binders, evaluated) * scale
}

// How many pixels the heat of `bucket` for the layer `layer_id` reaches at most
// from its points, lines and polygons.
@(private = "file", require_results)
kernel_reach :: proc(
	bucket: ^Heatmap_Bucket,
	layer_id: string,
	evaluated: ^mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated),
) -> f32 {
	reach: f32
	if binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer_id); binders != nil {
		reach = point_reach(binders, evaluated)
	}
	// Strips reach four sigma across and beyond the endpoints.
	// Twice the radius includes their rotated corners.
	for group in ([?]^mln_engine.Layer_Binders(Heatmap_Binders){&bucket.lines, &bucket.polygons}) {
		if binders := mln_engine.layer_binders_get(group, layer_id); binders != nil {
			reach = support.max_num(reach, 2.0 * support.max_num(max_radius(binders, evaluated), 1.0))
		}
	}
	return reach
}

// A sampler that filters linearly and clamps: the integral table's and the
// color ramp's.
@(private = "file", require_results)
linear_clamped :: proc() -> mln_gfx.Sampler_State {
	sampler := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler.filter = .Linear
	sampler.wrap_u = .Clamp
	sampler.wrap_v = .Clamp
	return sampler
}

// What `build_grid` captures, borrowed for the call.
@(private = "file")
Build_Grid_Env :: struct {
	res:                ^mln_engine.Resources,
	bucket:             ^Heatmap_Bucket,
	geometry:           ^mln_engine.Bucket_Geometry,
	binders:            ^Heatmap_Binders,
	evaluated:          ^mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated),
	grid_template:      ^Maybe(Point_Grid_Template),
	projection_variant: mln_gfx.Projection_Variant,
	// The rows of paint that the kernels read, or nil.
	rows:               ^mln_engine.Feature_Rows,
}

// The mesh of a tile's kernels as instances of the grid, whose heights
// `heights_buffer` holds, nil without terrain.
@(private = "file")
build_grid :: proc(heights_buffer: ^mln_engine.Vertex_Buffer, env: ^Build_Grid_Env) -> Maybe(mln_engine.Objects_Mesh) {
	res, bucket := env.res, env.bucket
	vertices, has_vertices := mln_engine.bucket_vertices(env.geometry, &bucket.vertices)
	if !has_vertices {
		return nil
	}
	defer mln_engine.vertex_buffer_destroy(&vertices)
	features: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&features)
	if env.rows != nil {
		has_features: bool
		features, has_features = mln_engine.bucket_vertices(env.geometry, &bucket.features)
		if !has_features {
			return nil
		}
	}
	if env.grid_template^ == nil {
		env.grid_template^ = point_grid_template_make(res)
	}
	template, _ := &env.grid_template.?
	instances := make([dynamic]mln_engine.Vertex_Binding, 0, 3)
	append(
		&instances,
		per_quad(mln_engine.vertex_binding_of(Heatmap_Layout_Vertex, &vertices, heatmap_layout_vertex_attributes[:])),
	)
	if env.rows != nil {
		attributes := mln_engine.feature_row_vertex_attributes[:]
		binding := mln_engine.vertex_binding_of(mln_engine.Feature_Row_Vertex, &features, attributes)
		append(&instances, per_quad(binding))
	}
	if heights_buffer != nil {
		append(&instances, per_quad(mln_engine.height_binding(heights_buffer, "ground_height")))
	}
	shader := grids_shader(res, heatmap_binders_row_uniforms(env.binders, env.evaluated), env.projection_variant)
	vertex_bindings := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
	append(&vertex_bindings, point_grid_template_vertex_binding(template))
	ranges := make([dynamic]mln_engine.Draw_Range, 0, 1)
	append(&ranges, point_grid_template_range(mln_engine.geometry_list_len(&bucket.vertices) / 4))
	mesh := mln_engine.resources_mesh(
		res,
		mln_engine.Mesh_Desc {
			shader = shader,
			color_mode = mln_gfx.COLOR_MODE_ADDITIVE,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = vertex_bindings,
			vertex_count = GRID_VERTICES,
			instances = instances,
			indexes = point_grid_template_indexes(template),
			ranges = ranges,
		},
	)
	if env.rows != nil {
		mln_engine.feature_rows_bind(env.rows, res, &mesh, HEATMAP_ROW_BUFFER, HEATMAP_ROW_TEXTURE)
	}
	return mesh
}

// Pushes the tiles' draws into `target`, the group of the layer's
// target, with their meshes in the tiles' values. Returns the density range that
// the target's texels are in units of, 0 where they hold plain density.
@(private = "file", require_results)
render_heatmap_layer_draw_tiles :: proc(
	self: ^Render_Heatmap_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Heatmap, Heatmap_Tile),
	render_tiles: []mln_engine.Frame_Tile(mln_engine.Features(Heatmap_Layout, mln_style.Heatmap, Heatmap_Bucket)),
	target: ^mln_engine.Group,
	split_density: bool,
	target_scale: f32,
) -> f32 {
	max_sag_px := MAX_QUAD_SAG_PX / target_scale

	base, values, tiles, res, frame := cx.base, cx.values, cx.tiles, &cx.res, cx.frame
	layer_id := mln_style.erased_layer_style_base(base.style).id

	evaluated := &values.evaluated.paint
	intensity := mln_style.evaluated_uniform(&evaluated.heatmap_intensity)
	// All tiles share the density target. On unsigned targets reserve
	// room for overlapping fills and their edges before cancellation.
	density_range := f32(4.0) if split_density else 0.0
	for tile in render_tiles {
		tile_id := mln_engine.frame_tile_id(tile)

		render_data := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS) or_continue
		render_geometry := &render_data.contents.bucket_geometry
		mask := &tile.tile.mask
		if mln_engine.tile_mask_is_empty(mask) {
			continue
		}
		changes, cached := mln_engine.tile_map_take_changes(tiles, tile_id) or_continue
		if mln_engine.tile_mask_is_whole(mask) {
			if cached.masked != nil {
				heatmap_tile_clear_masked(cached)
				heatmap_tile_clear_meshes(cached)
			}
		} else {
			unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
			reach := kernel_reach(render_data.bucket, layer_id, evaluated)
			bounds := visible_bounds(mask, unwrapped, frame, reach)
			if len(bounds) == 0 {
				heatmap_tile_clear_meshes(cached)
				heatmap_tile_clear_masked(cached)
				continue
			}
			if cached.masked == nil || !slice.equal(cached.masked.bounds, bounds) {
				masked := heatmap_bucket_masked(render_data.bucket, bounds)
				masked_geometry := mln_engine.bucket_geometry_default()
				upload := mln_engine.upload_geometry(&masked_geometry, res)
				heatmap_bucket_upload(&masked, &upload)
				heatmap_tile_clear_masked(cached)
				cached.masked = new_clone(
					Masked {
						bounds = slice.clone(bounds, cached.allocator),
						bucket = masked,
						geometry = masked_geometry,
						allocator = cached.allocator,
					},
					cached.allocator,
				)
				heatmap_tile_clear_meshes(cached)
			}
		}
		bucket, geometry := render_data.bucket, render_geometry
		if cached.masked != nil {
			bucket, geometry = &cached.masked.bucket, &cached.masked.geometry
		}
		repaint := changes.paint && cached.meshes != nil
		if cached.meshes == nil {
			if meshes, made := render_heatmap_layer_meshes(
				self,
				res,
				values,
				base.projection_variant,
				render_data,
				bucket,
				geometry,
			); made {
				cached.meshes = meshes
			}
		}
		draws := (&cached.meshes.?) or_continue
		source := render_data.bucket
		if repaint {
			update :: proc(
				res: ^mln_engine.Resources,
				group: ^Maybe(mln_engine.Feature_Rows),
				paint: ^mln_engine.Layer_Binders(Heatmap_Binders),
				layer_id: string,
			) {
				rows, reads := &group.?
				binders := mln_engine.layer_binders_get(paint, layer_id)
				if reads && binders != nil && heatmap_binders_depends_on_feature_state(binders) {
					mln_engine.feature_rows_update(rows, res, &binders.interleaved_vertex_buffer)
				}
			}
			update(res, &draws.point_rows, &source.paint_property_binders, layer_id)
			update(res, &draws.line_rows, &source.lines, layer_id)
			update(res, &draws.polygon_rows, &source.polygons, layer_id)
		}
		target_draw := mln_engine.DRAW_DEFAULT
		target_draw.depth = mln_engine.Depth_Off{}
		for &draw in draws.shapes {
			shapes := &bucket.shapes[draw.index]
			binders := mln_engine.layer_binders_get(heatmap_bucket_shape_paint(source, shapes.shape), layer_id)
			if binders == nil {
				continue
			}
			if split_density && shapes.shape == .Fill {
				density_range = support.max_num(density_range, 4.0 * max_weight(binders, evaluated) * intensity)
			}
			if frame.ground != nil {
				shape_draw_stand(&draw, res, frame.ground, tile_id, shapes)
			}
			drawable, projection := render_heatmap_layer_tile_uniforms(tile_id, binders, frame)
			grid :=
				shapes.shape == .Line &&
				needs_globe_grid(
					projection.projection_transition,
					drawable.globe_extrude_scale,
					max_radius(binders, evaluated) * (f32(4.0) / f32(3.0)),
					max_sag_px,
				)
			range := int(grid)
			mln_engine.group_push_ranges_at(
				target,
				&draw.mesh,
				support.Range(int){start = range, end = range + 1},
				tile_id,
				&projection,
				target_draw,
				{&heatmap_drawable_ubo_block},
				drawable,
			)
		}
		draw := (&draws.points.?) or_continue
		binders := mln_engine.layer_binders_get(&source.paint_property_binders, layer_id)
		if binders == nil {
			continue
		}
		// Over terrain, the kernels stand on the frame's ground. They
		// don't hide behind it: their density adds up on the screen.
		point_draw_stand(
			draw,
			res,
			frame.ground,
			mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
			"ground_height",
			bucket.centers[:],
		)
		drawable, projection := render_heatmap_layer_tile_uniforms(tile_id, binders, frame)
		// Convert the chord sag limit from target texels to logical pixels
		// using the target's actual scale.
		use_grid := needs_globe_grid(
			projection.projection_transition,
			drawable.globe_extrude_scale,
			point_reach(binders, evaluated),
			max_sag_px,
		)
		rows, _ := &draws.point_rows.?
		env := Build_Grid_Env {
			res                = res,
			bucket             = bucket,
			geometry           = geometry,
			binders            = binders,
			evaluated          = evaluated,
			grid_template      = &self.grid,
			projection_variant = base.projection_variant,
			rows               = rows,
		}
		mesh := point_draw_mesh(draw, use_grid, build_grid, &env)
		mln_engine.group_push_at(
			target,
			mesh,
			tile_id,
			&projection,
			target_draw,
			{&heatmap_drawable_ubo_block},
			drawable,
		)
	}

	props := render_heatmap_layer_tile_props(evaluated, density_range)
	mln_engine.group_block(target, &heatmap_evaluated_props_ubo_block, &props)
	return density_range
}

// The block and the projection of the draw of `tile_id`, whose bucket's
// binders are `binders`.
@(private = "file", require_results)
render_heatmap_layer_tile_uniforms :: proc(
	tile_id: mln_engine.Overscaled_Tile_ID,
	binders: ^Heatmap_Binders,
	frame: ^mln_engine.Layer_Frame,
) -> (
	drawable: Heatmap_Drawable_UBO,
	projection: mln_gfx.Projection_UBO,
) {
	zoom := f32(mln_engine.view_zoom(frame.view))
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
	projection = mln_engine.tile_projection_ubo(unwrapped, frame, mln_engine.TILE_TRANSFORM_NONE)
	drawable = {
		extrude_scale       = mln_engine.unwrapped_tile_id_pixels_to_tile_units(unwrapped, 1.0, zoom),
		weight_t            = mln_engine.paint_property_binder_interpolation_factor(&binders.heatmap_weight, zoom),
		radius_t            = mln_engine.paint_property_binder_interpolation_factor(&binders.heatmap_radius, zoom),
		globe_extrude_scale = mln_engine.globe_extrude_scale(frame.view, unwrapped),
	}
	return drawable, projection
}

// The block that the tiles' draws into the target share, of a
// layer of the paint values `evaluated`.
@(private = "file", require_results)
render_heatmap_layer_tile_props :: proc(
	evaluated: ^mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated),
	density_range: f32,
) -> Heatmap_Evaluated_Props_UBO {
	default_weight := mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_WEIGHT
	default_radius := mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_RADIUS
	radius := mln_style.evaluated_constant_or(&evaluated.heatmap_radius, default_radius)
	return {
		weight = mln_style.evaluated_constant_or(&evaluated.heatmap_weight, default_weight),
		radius = support.min_num(radius, MAX_HEATMAP_RADIUS),
		intensity = mln_style.evaluated_uniform(&evaluated.heatmap_intensity),
		density_range = density_range,
	}
}

// Apply the color ramp and fog to the accumulated heat.
@(private = "file")
render_heatmap_layer_draw_texture :: proc(
	self: ^Render_Heatmap_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Heatmap, Heatmap_Tile),
	out: ^mln_engine.Draws,
	density_range: f32,
	cubic_size: [2]f32,
) {
	target, has_target := &self.target.?
	if !has_target {
		return
	}
	ground_depth: ^mln_engine.Texture
	if cx.frame.ground != nil && cx.frame.fog {
		ground_depth = mln_engine.frame_ground_depth(cx.frame.ground)
	}
	variant := mln_gfx.projection_variant_make(false, ground_depth != nil)
	res := &cx.res
	color_ramp_texture, has_color_ramp := &self.color_ramp_texture.?
	if !has_color_ramp || color_ramp_texture.image != self.color_ramp {
		texture := mln_engine.resources_image_texture(res, support.arc_clone(self.color_ramp), linear_clamped())
		if has_color_ramp {
			support.arc_release(color_ramp_texture.image)
			mln_engine.store_shared_destroy(&color_ramp_texture.texture)
		}
		self.color_ramp_texture = Render_Heatmap_Layer_Color_Ramp_Texture {
			image   = support.arc_clone(self.color_ramp),
			texture = texture,
		}
		color_ramp_texture, _ = &self.color_ramp_texture.?
	}
	color_ramp := &color_ramp_texture.texture
	shader := texture_shader(res, cx.values, variant)
	drawn, has_drawn := &self.texture.?
	if has_drawn && mln_gfx.shader_key_equal(&drawn.shader, &shader) {
		mln_gfx.shader_key_destroy(&shader)
		mln_engine.objects_mesh_set_texture(&drawn.mesh, res, COLOR_RAMP_SLOT, color_ramp)
		mln_engine.objects_mesh_set_texture(&drawn.mesh, res, GROUND_DEPTH_SLOT, ground_depth)
	} else {
		if self.shared_texture_vertices == nil {
			corners := heatmap_texture_vertices()
			defer delete(corners, context.allocator)
			self.shared_texture_vertices = mln_engine.resources_vertices(res, corners)
		}
		vertices, _ := &self.shared_texture_vertices.?
		textures: mln_engine.Textures
		textures[IMAGE_SLOT] = mln_engine.store_shared_clone(&target.texture)
		textures[COLOR_RAMP_SLOT] = mln_engine.store_shared_clone(color_ramp)
		if ground_depth != nil {
			textures[GROUND_DEPTH_SLOT] = mln_engine.store_shared_clone(ground_depth)
		}
		quad_indices := quad_triangle_indices()
		defer delete(quad_indices, context.allocator)
		bindings := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
		append(
			&bindings,
			mln_engine.vertex_binding_of(Heatmap_Layout_Vertex, vertices, heatmap_layout_vertex_attributes[:]),
		)
		ranges := make([dynamic]mln_engine.Draw_Range, 0, 1)
		append(&ranges, QUAD_RANGE)
		mesh := mln_engine.resources_mesh(
			res,
			mln_engine.Mesh_Desc {
				shader = mln_gfx.shader_key_clone(&shader),
				color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode = mln_gfx.DRAW_MODE_TRIANGLES,
				vertices = bindings,
				vertex_count = 4,
				indexes = mln_engine.resources_indexes(res, quad_indices),
				ranges = ranges,
				textures = textures,
			},
		)
		if has_drawn {
			mln_gfx.shader_key_destroy(&drawn.shader)
			mln_engine.objects_mesh_destroy(&drawn.mesh)
		}
		self.texture = Render_Heatmap_Layer_Texture {
			shader = shader,
			mesh   = mesh,
		}
		drawn, _ = &self.texture.?
	}
	lighting_mix := support.clamp_nan(
		mln_style.evaluated_uniform(&cx.values.evaluated.paint.heatmap_lighting_mix),
		0.0,
		1.0,
	)
	view := cx.frame.view
	globe_rays: [16]f32
	globe_camera: [4]f32
	if lighting_mix > 0.0 && mln_engine.view_is_globe(view) {
		globe_rays = glam.mat4_to_cols_array(glam.d_mat4_as_mat4(mln_engine.globe_ray_matrix(view)))
		globe_camera.xyz = linalg.array_cast(mln_engine.view_globe_camera_position(view), f32)
	}
	inv_w_slope: [2]f32
	inv_w_intercept: f32
	if cx.frame.fog && ground_depth == nil {
		inv_w_slope, inv_w_intercept = mln_engine.ground_inv_w(cx.frame)
	}
	props := Heatmap_Texture_Props_UBO {
		globe_rays      = globe_rays,
		globe_camera    = globe_camera,
		opacity         = mln_style.evaluated_uniform(&cx.values.evaluated.paint.heatmap_opacity),
		inv_w_slope     = inv_w_slope,
		inv_w_intercept = inv_w_intercept,
		density_range   = density_range,
		lighting_mix    = lighting_mix,
		cubic_size      = cubic_size,
	}
	main_ := &out.main
	mln_engine.group_push(main_, &drawn.mesh, mln_engine.DRAW_DEFAULT)
	mln_engine.group_block(main_, &heatmap_texture_props_ubo_block, &props)
}
