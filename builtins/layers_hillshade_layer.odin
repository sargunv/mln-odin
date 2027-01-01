package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:slice"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Each DEM tile is first drawn into a target of its own by the prepare
// shader (slopes from the DEM), then the tile's draw, with the quads of the
// tile's mask, shades that texture. The tile's value keeps the target, with
// the id of the tile's contents and the generation of the DEM's border it
// was made at, which the tile's next value takes while they are the same.
// The slopes depend on nothing but the DEM, its tile's zoom and the width of
// the world the map draws in, so the layer draws into each target until it
// holds them (`mln_engine.target_holds`): once, unless the frame that drew them
// failed, and again in a new target when the world's width changes.

// The slot of the programs' `image` texture, which the draws bind.
// `port__layers__hillshade__layer__const_asserts` checks it against the
// program.
@(private = "file")
IMAGE_SLOT :: mln_gfx.Texture_Slot(0)

when ODIN_TEST {
	// The slot above for the test that checks it: other files have an
	// `IMAGE_SLOT` too.
	@(private)
	HILLSHADE_LAYER_IMAGE_SLOT :: IMAGE_SLOT
}

// What the layer keeps of a tile: the draw that shades its DEM's slopes,
// and the target they are prepared in. Free it with `hillshade_tile_destroy`.
@(private)
Hillshade_Tile :: struct {
	mesh:          mln_engine.Objects_Mesh, // Owned.
	dem:           Dem_Target, // Owned.
	// The world the tile's value is made for.
	world:         mln_style.World_Mapping, // Owned.
	// The ground's frame at the tile's corners (`hillshade_ground_frames`).
	ground_frames: Hillshade_Ground_Frames,
}

@(private = "file")
hillshade_tile_destroy :: proc(self: ^Hillshade_Tile) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	dem_target_destroy(&self.dem)
	mln_style.world_mapping_destroy(&self.world)
	self^ = {}
}

// What the layer keeps of a tile's DEM: the target its slopes are
// prepared in, and the draw that prepares them while the target doesn't hold
// them yet. Free it with `dem_target_destroy`.
@(private)
Dem_Target :: struct {
	// The id of the tile's contents.
	id:               mln_engine.Image_Id,
	slopes:           Prepared_Slopes, // Owned.
	blocks:           Dem_Target_Blocks,
	// The generation of the DEM's border the target was made at.
	generation:       u64,
	// The `log2_world_width` its slopes are prepared for.
	log2_world_width: f32,
}

// The blocks that the draw into a target reads, one after the other, whose
// layouts are `{hillshade_prepare_drawable_ubo_block,
// hillshade_prepare_tile_props_ubo_block}`.
@(private)
Dem_Target_Blocks :: struct {
	drawable:   Hillshade_Prepare_Drawable_UBO,
	tile_props: Hillshade_Prepare_Tile_Props_UBO,
}

@(private = "file")
dem_target_destroy :: proc(self: ^Dem_Target) {
	prepared_slopes_destroy(&self.slopes)
	self^ = {}
}

// The target that the slopes are drawn into, and what that draw needs, held
// only while the target doesn't hold them.
//
// Free it with `prepared_slopes_destroy`.
@(private)
Prepared_Slopes :: struct {
	target:  mln_engine.Target, // Owned.
	prepare: Maybe(Dem_Prepare), // Owned.
}

// The DEM's texture and the mesh of the draw that prepares its slopes.
@(private)
Dem_Prepare :: struct {
	// The DEM, which `mesh` samples.
	_dem: mln_engine.Texture, // Owned.
	mesh: mln_engine.Objects_Mesh, // Owned.
}

@(private = "file")
dem_prepare_destroy :: proc(self: ^Dem_Prepare) {
	mln_engine.store_shared_destroy(&self._dem)
	mln_engine.objects_mesh_destroy(&self.mesh)
	self^ = {}
}

// The draw of `shader` that prepares the slopes of `dem_image` over `quad`.
// Takes ownership of `shader` and `quad`; free it with `dem_prepare_destroy`.
@(private = "file", require_results)
dem_prepare_make :: proc(
	res: ^mln_engine.Resources,
	dem_image: ^mln_style.Shared_Premultiplied_Image,
	shader: mln_gfx.Shader_Key,
	quad: Tile_Geometry,
) -> Dem_Prepare {
	// Nearest, as the Sobel kernel samples exact texel values.
	sampler := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler.filter = .Nearest
	sampler.wrap_u = .Clamp
	sampler.wrap_v = .Clamp
	dem := mln_engine.resources_image_texture(res, support.arc_clone(dem_image), sampler)
	mesh := hillshade_mesh(res, shader, mln_gfx.COLOR_MODE_UNBLENDED, quad, &dem)
	return {_dem = dem, mesh = mesh}
}

// A target of `size` for the slopes of `dem_image`, with the draw of `shader`
// over `quad` that prepares them. Takes ownership of `shader` and `quad`; free
// it with `prepared_slopes_destroy`.
@(private, require_results)
prepared_slopes_make :: proc(
	res: ^mln_engine.Resources,
	size: mln_gfx.Size,
	dem_image: ^mln_style.Shared_Premultiplied_Image,
	shader: mln_gfx.Shader_Key,
	quad: Tile_Geometry,
) -> Prepared_Slopes {
	// The draw into the target covers every texel, unblended. Slopes take only
	// the red and green channels. Sampling `Rg8_Unorm` gives an alpha of 1, which
	// terrain's drapes read.
	target := mln_engine.resources_target_with_format(res, size, .Rg8_Unorm, mln_gfx.RGBA_TRANSPARENT)
	return {target = target, prepare = dem_prepare_make(res, dem_image, shader, quad)}
}

@(private)
prepared_slopes_destroy :: proc(self: ^Prepared_Slopes) {
	mln_engine.target_destroy(&self.target)
	if prepare, ok := &self.prepare.?; ok {
		dem_prepare_destroy(prepare)
	}
	self^ = {}
}

// Frees the DEM's texture and the mesh once the target holds the slopes, and
// returns nil. Otherwise returns the mesh of the draw that prepares them,
// making it again where it is gone, borrowed from `self`.
@(private, require_results)
prepared_slopes_sync :: proc(
	self: ^Prepared_Slopes,
	res: ^mln_engine.Resources,
	dem_image: ^mln_style.Shared_Premultiplied_Image,
	geometry: ^Masked_Tile_Geometry,
) -> ^mln_engine.Objects_Mesh {
	if mln_engine.target_holds(&self.target, res) {
		if prepare, ok := &self.prepare.?; ok {
			dem_prepare_destroy(prepare)
			self.prepare = nil
		}
		return nil
	}
	if self.prepare == nil {
		shader := mln_engine.resources_shader_key(res, &programs_hillshade_prepare, {}, .Mercator)
		quad := masked_tile_geometry_quad(geometry, res)
		self.prepare = dem_prepare_make(res, dem_image, shader, quad)
	}
	prepare, _ := &self.prepare.?
	return &prepare.mesh
}

// Make it with `hillshade_surface_shading_default`; free it with
// `hillshade_surface_shading_destroy`.
@(private)
Hillshade_Surface_Shading :: struct {
	surface_shading: mln_engine.Surface_Shading,
	props:           Hillshade_Evaluated_Props_UBO,
	// Per-tile viewport ground frames cached for `frames_world` across frames
	// until tiles leave the terrain cover or the world mapping changes.
	ground_frames:   map[mln_style.Canonical_Tile_ID]Hillshade_Ground_Frame, // Owned.
	frames_world:    mln_style.World_Mapping, // Owned.
}

// A shading without frames, of the Mercator world. Returns memory from
// `allocator`; free it with `hillshade_surface_shading_destroy`.
@(private, require_results)
hillshade_surface_shading_default :: proc(allocator := context.allocator) -> Hillshade_Surface_Shading {
	return {
		surface_shading = {vtable = &hillshade_surface_shading_vtable},
		ground_frames = make(map[mln_style.Canonical_Tile_ID]Hillshade_Ground_Frame, allocator),
	}
}

@(private = "file")
hillshade_surface_shading_destroy :: proc(self: ^Hillshade_Surface_Shading) {
	delete(self.ground_frames)
	mln_style.world_mapping_destroy(&self.frames_world)
	self^ = {}
}

@(private = "file", rodata)
hillshade_surface_shading_vtable := mln_engine.Surface_Shading_VTable {
	program          = hillshade_surface_shading_program,
	define           = hillshade_surface_shading_define,
	uniform_block    = hillshade_surface_shading_uniform_block,
	set_tiles        = hillshade_surface_shading_set_tiles,
	set_neighbors    = hillshade_surface_shading_set_neighbors,
	write_tile_block = hillshade_surface_shading_write_tile_block,
}

@(private = "file")
hillshade_surface_shading_program :: proc(shading: ^mln_engine.Surface_Shading) -> ^mln_gfx.Program {
	return &programs_terrain_hillshade
}

@(private = "file")
hillshade_surface_shading_define :: proc(shading: ^mln_engine.Surface_Shading) -> Maybe(mln_gfx.Define) {
	self := container_of(shading, Hillshade_Surface_Shading, "surface_shading")
	if self.props.method != i32(mln_style.Hillshade_Method_Type.Standard) {
		return nil
	}
	return mln_gfx.Define(HILLSHADE_STANDARD_DEFINE)
}

@(private = "file")
hillshade_surface_shading_set_neighbors :: proc(shading: ^mln_engine.Surface_Shading, below, above: bool) {
	self := container_of(shading, Hillshade_Surface_Shading, "surface_shading")
	self.props.has_below = i32(below)
	self.props.has_above = i32(above)
}

@(private = "file")
hillshade_surface_shading_uniform_block :: proc(
	shading: ^mln_engine.Surface_Shading,
) -> (
	block: ^mln_gfx.Block,
	bytes_: []u8,
	ok: bool,
) {
	self := container_of(shading, Hillshade_Surface_Shading, "surface_shading")
	return &hillshade_evaluated_props_ubo_block, mem.ptr_to_bytes(&self.props), true
}

@(private = "file")
hillshade_surface_shading_set_tiles :: proc(
	shading: ^mln_engine.Surface_Shading,
	tiles: []mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) {
	self := container_of(shading, Hillshade_Surface_Shading, "surface_shading")
	if !mln_style.world_mapping_equal(world^, self.frames_world) {
		clear(&self.ground_frames)
		frames_world := mln_style.world_mapping_clone(world)
		mln_style.world_mapping_destroy(&self.frames_world)
		self.frames_world = frames_world
	}
	left := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for id in self.ground_frames {
		if !slice.contains(tiles, id) {
			append(&left, id)
		}
	}
	for id in left {
		delete_key(&self.ground_frames, id)
	}
	for tile in tiles {
		if tile not_in self.ground_frames {
			self.ground_frames[tile] = hillshade_ground_frames(tile, world).viewport
		}
	}
}

@(private = "file")
hillshade_surface_shading_write_tile_block :: proc(
	shading: ^mln_engine.Surface_Shading,
	tile: mln_style.Canonical_Tile_ID,
	below, above: [4]f32,
	out: ^[dynamic]u8,
) {
	self := container_of(shading, Hillshade_Surface_Shading, "surface_shading")
	ground_frame := self.ground_frames[tile] or_else HILLSHADE_SQUARE_AXES
	ubo := Hillshade_Tile_Props_UBO {
		ground_frames = ground_frame.corners,
		below_coords  = below,
		above_coords  = above,
		scale_curve   = ground_frame.scale_curve,
	}
	append(out, ..mem.ptr_to_bytes(&ubo))
}

// Free it with `render_hillshade_layer_destroy`.
@(private)
Render_Hillshade_Layer :: struct {
	// The world the map draws in, which the DEMs' slopes are prepared for.
	world:        mln_style.World_Mapping, // Owned.
	geometry:     Masked_Tile_Geometry, // Owned.

	// The illumination of the evaluation the draws last drew with, before
	// a viewport anchor turns it by the map's bearing.
	illumination: Maybe(Render_Hillshade_Layer_Illumination), // Owned.
	surface:      Hillshade_Surface_Shading, // Owned.
}

// An evaluation and its block.
@(private)
Render_Hillshade_Layer_Illumination :: struct {
	evaluated: ^mln_engine.Evaluated_Layer(mln_style.Hillshade), // Strong.
	props:     Hillshade_Evaluated_Props_UBO,
}

@(private = "file")
render_hillshade_layer_destroy :: proc(self: ^Render_Hillshade_Layer) {
	mln_style.world_mapping_destroy(&self.world)
	masked_tile_geometry_destroy(&self.geometry)
	if illumination, ok := &self.illumination.?; ok {
		support.arc_release(illumination.evaluated)
	}
	hillshade_surface_shading_destroy(&self.surface)
	self^ = {}
}

// The light sources of an evaluation: each list has a value for each of them.
// Free it with `illumination_properties_destroy`.
@(private = "file")
Illumination_Properties :: struct {
	direction_radians: [dynamic]f32, // Owned.
	altitude_radians:  [dynamic]f32, // Owned.
	shadow_colors:     [dynamic]mln_style.Color, // Owned.
	highlight_colors:  [dynamic]mln_style.Color, // Owned.
}

@(private = "file")
illumination_properties_destroy :: proc(self: ^Illumination_Properties) {
	delete(self.direction_radians)
	delete(self.altitude_radians)
	delete(self.shadow_colors)
	delete(self.highlight_colors)
	self^ = {}
}

// Pads `arr` to `max_length`, and to one element at least, by repeating its
// last element, or the zero value if it has none.
@(private = "file")
pad_array :: proc(arr: ^[dynamic]$T, max_length: int) {
	last: T
	if len(arr) != 0 {
		last = arr[len(arr) - 1]
	}
	length := max(max_length, len(arr), 1)
	for len(arr) < length {
		append(arr, last)
	}
}

// The light sources of the layer's values `evaluated`, with angles in radians.
// A list shorter than the longest repeats its last value. Returns memory from
// `allocator`; free it with `illumination_properties_destroy`.
@(private = "file", require_results)
illumination_properties :: proc(
	evaluated: ^mln_style.Hillshade_Paint_Properties(.Possibly_Evaluated),
	allocator := context.allocator,
) -> Illumination_Properties {
	directions := slice.clone_to_dynamic(
		mln_style.evaluated_uniform(&evaluated.hillshade_illumination_direction)[:],
		allocator,
	)
	altitudes := slice.clone_to_dynamic(
		mln_style.evaluated_uniform(&evaluated.hillshade_illumination_altitude)[:],
		allocator,
	)
	highlights := slice.clone_to_dynamic(
		mln_style.evaluated_uniform(&evaluated.hillshade_highlight_color)[:],
		allocator,
	)
	shadows := slice.clone_to_dynamic(mln_style.evaluated_uniform(&evaluated.hillshade_shadow_color)[:], allocator)

	max_length := max(len(directions), len(altitudes), len(highlights), len(shadows))

	max_length = min(max_length, MAX_ILLUMINATION_SOURCES)

	pad_array(&directions, max_length)
	pad_array(&altitudes, max_length)
	pad_array(&highlights, max_length)
	pad_array(&shadows, max_length)

	for &direction in directions {
		direction = mln_style.deg2radf(direction)
	}
	for &altitude in altitudes {
		altitude = mln_style.deg2radf(altitude)
	}
	return {
		direction_radians = directions,
		altitude_radians = altitudes,
		shadow_colors = shadows,
		highlight_colors = highlights,
	}
}

// The light direction that the shader reads of a light's altitude and azimuth,
// in radians: `[sin(az) * cos(alt), -cos(az) * cos(alt), sin(alt), az]`.
@(private, require_results)
light_dir :: proc(altitude, azimuth: f32) -> [4]f32 {
	sin_alt, cos_alt := support.sin_cos(altitude)
	sin_az, cos_az := support.sin_cos(azimuth)
	return {sin_az * cos_alt, -cos_az * cos_alt, sin_alt, azimuth}
}

// Turns light directions, and the first one's `azimuth_dir`, by `-bearing`
// radians, for lights anchored to the viewport.
@(private)
rotate_light_dirs :: proc(dirs: [][4]f32, azimuth_dir: ^[2]f32, bearing: f32) {
	if bearing == 0.0 {
		return
	}
	sin_b, cos_b := support.sin_cos(bearing)
	for &dir in dirs {
		x, y := dir[0], dir[1]
		dir[0] = x * cos_b + y * sin_b
		dir[1] = y * cos_b - x * sin_b
		dir[3] -= bearing
	}
	x, y := azimuth_dir.x, azimuth_dir.y
	azimuth_dir^ = {x * cos_b + y * sin_b, y * cos_b - x * sin_b}
}

// The block of the layer's values `evaluated` and of the first four light sources
// of `illumination`, without a lighting mix.
@(private = "file", require_results)
pack_evaluated_props :: proc(
	illumination: ^Illumination_Properties,
	evaluated: ^mln_style.Hillshade_Paint_Properties(.Possibly_Evaluated),
) -> Hillshade_Evaluated_Props_UBO {
	exaggeration := mln_style.evaluated_uniform(&evaluated.hillshade_exaggeration)
	curve_rate, curve_scale := standard_slope_curve(exaggeration)
	sin_az, cos_az := support.sin_cos(illumination.direction_radians[0])
	ubo := Hillshade_Evaluated_Props_UBO {
		accent             = mln_style.color_to_premultiplied(
			mln_style.evaluated_uniform(&evaluated.hillshade_accent_color),
		),
		exaggeration       = exaggeration,
		method             = i32(mln_style.evaluated_uniform(&evaluated.hillshade_method)),
		num_lights         = i32(len(illumination.direction_radians)),
		curve_rate         = curve_rate,
		curve_scale        = curve_scale,
		azimuth_dir        = {-sin_az, cos_az},
		standard_intensity = support.clamp_nan(exaggeration * 2.0, 0.0, 1.0),
	}

	lights := min(len(illumination.altitude_radians), len(illumination.direction_radians), len(ubo.light_dirs))
	for i in 0 ..< lights {
		ubo.light_dirs[i] = light_dir(illumination.altitude_radians[i], illumination.direction_radians[i])
	}

	for i in 0 ..< min(len(illumination.shadow_colors), len(ubo.shadows)) {
		ubo.shadows[i] = mln_style.color_to_premultiplied(illumination.shadow_colors[i])
	}
	for i in 0 ..< min(len(illumination.highlight_colors), len(ubo.highlights)) {
		ubo.highlights[i] = mln_style.color_to_premultiplied(illumination.highlight_colors[i])
	}

	return ubo
}

// The log2 of the width in meters of `world` at zoom 0, from which the
// prepare shader gets the meters a DEM pixel spans:
// `mln_style.world_mapping_world_extent_meters`.
@(private, require_results)
log2_world_width :: proc(world: ^mln_style.World_Mapping) -> f32 {
	return f32(support.log2(mln_style.world_mapping_world_extent_meters(world)))
}

// The mesh of a hillshade (or prepare) draw with `shader` in `color_mode`
// over `geometry`, binding `texture` as its image. Takes ownership of `shader`
// and `geometry`; free the mesh with `mln_engine.objects_mesh_destroy`.
@(private = "file", require_results)
hillshade_mesh :: proc(
	res: ^mln_engine.Resources,
	shader: mln_gfx.Shader_Key,
	color_mode: mln_gfx.Color_Mode,
	geometry: Tile_Geometry,
	texture: ^mln_engine.Texture,
) -> mln_engine.Objects_Mesh {
	geometry := geometry
	defer mln_engine.vertex_buffer_destroy(&geometry.vertices)
	textures: mln_engine.Textures
	textures[IMAGE_SLOT] = mln_engine.store_shared_clone(texture)
	vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
	append(
		&vertices,
		mln_engine.vertex_binding_of(
			mln_engine.Raster_Layout_Vertex,
			&geometry.vertices,
			mln_engine.raster_layout_vertex_attributes[:],
		),
	)
	return mln_engine.resources_mesh(
		res,
		{
			shader = shader,
			color_mode = color_mode,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = vertices,
			vertex_count = geometry.vertex_count,
			indexes = geometry.indexes,
			ranges = geometry.ranges,
			textures = textures,
		},
	)
}

// The target of the slopes of `dem`, the DEM of the tile `tile_id`, in a
// world `2^log2_world_width` meters wide: `previous`, if that was made of
// the same DEM at its border's generation for that width, or a new one,
// drawn over the whole tile's quad of `geometry`. Takes ownership of
// `previous`; free the target with `dem_target_destroy`.
@(private = "file", require_results)
dem_target :: proc(
	previous: Maybe(Dem_Target),
	res: ^mln_engine.Resources,
	dem: ^mln_engine.Dem_Contents,
	tile_id: mln_engine.Unwrapped_Tile_ID,
	log2_world_width: f32,
	geometry: ^Masked_Tile_Geometry,
) -> Dem_Target {
	previous := previous
	kept, ok := &previous.?
	if ok &&
	   kept.id == mln_engine.Image_Id(dem.id) &&
	   kept.generation == dem.generation &&
	   kept.log2_world_width == log2_world_width {
		return kept^
	}
	defer if ok {
		dem_target_destroy(kept)
	}
	shader := mln_engine.resources_shader_key(res, &programs_hillshade_prepare, {}, .Mercator)
	quad := masked_tile_geometry_quad(geometry, res)
	return dem_target_make(res, dem, tile_id, log2_world_width, shader, quad)
}

// Whether the light of the layer's values `evaluated` is anchored to the
// viewport, so that it turns with the map's bearing.
@(private = "file", require_results)
lit_by_bearing :: proc(evaluated: ^mln_engine.Evaluated_Layer(mln_style.Hillshade)) -> bool {
	return mln_style.evaluated_uniform(&evaluated.paint.hillshade_illumination_anchor) == .Viewport
}

// Returns memory from `allocator`; free it with
// `render_hillshade_layer_destroy`.
@(private = "file")
render_hillshade_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Hillshade),
	allocator: runtime.Allocator,
) -> Render_Hillshade_Layer {
	return {
		geometry = {globe_meshes = globe_tile_mesh_cache_make(allocator)},
		surface = hillshade_surface_shading_default(allocator),
	}
}

// Lit from the viewport, the surface shades its slopes with its lights
// at the frame's bearing, so that its drapes don't turn with the map.
//
// Nil for a light anchored to the map. Borrows `self`.
@(private = "file")
render_hillshade_layer_surface_shading :: proc(
	self: ^Render_Hillshade_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Hillshade),
	frame: ^mln_engine.Layer_Frame,
) -> ^mln_engine.Surface_Shading {
	evaluated := values.evaluated
	if !lit_by_bearing(evaluated) {
		clear(&self.surface.ground_frames)
		return nil
	}
	self.surface.props = render_hillshade_layer_illumination(&self.illumination, evaluated, frame)
	return &self.surface.surface_shading
}

// The layer draws a drape by the map's bearing where its light is
// anchored to the viewport.
@(private = "file")
render_hillshade_layer_evaluate :: proc(
	self: ^Render_Hillshade_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Hillshade),
) -> mln_engine.Evaluation {
	evaluated := cx.evaluated
	evaluation := mln_engine.EVALUATION_NONE
	if mln_style.evaluated_uniform(&evaluated.paint.hillshade_exaggeration) > 0.0 {
		evaluation = mln_engine.EVALUATION_TRANSLUCENT
	}
	evaluation.drapes_by_bearing = lit_by_bearing(evaluated)
	evaluation.drapes_by_zoom = false
	evaluation.lighting_mix = draped_lighting_mix(mln_style.evaluated_uniform(&evaluated.paint.hillshade_lighting_mix))
	return evaluation
}

// The shader that prepares a tile's DEM and the one that shades it, and over
// terrain, lit from the viewport, the one of the surface that shades its
// drapes.
@(private = "file")
render_hillshade_layer_shaders :: proc(
	self: ^Render_Hillshade_Layer,
	cx: ^mln_engine.Shaders_Cx(mln_style.Hillshade),
) {
	prepare := mln_engine.resources_shader_key(&cx.res, &programs_hillshade_prepare, {}, .Mercator)
	mln_engine.shaders_cx_add(cx, prepare)
	shade := mln_engine.resources_shader_key(&cx.res, &programs_hillshade, {}, cx.projection)
	mln_engine.shaders_cx_add(cx, shade)
	if !cx.env.terrain || !lit_by_bearing(cx.values.evaluated) {
		return
	}
	variant: mln_gfx.Projection_Variant = .Globe if cx.env.globe else .Mercator
	surface := mln_engine.resources_shader_key(&cx.res, &programs_terrain_hillshade, {}, variant)
	if mln_style.evaluated_uniform(&cx.values.evaluated.paint.hillshade_method) == .Standard {
		surface = mln_gfx.shader_key_with_define(surface, mln_gfx.Define(HILLSHADE_STANDARD_DEFINE))
	}
	if cx.env.shadows {
		surface = mln_gfx.shader_key_with_define(surface, mln_gfx.Define(mln_engine.SHADOWS_DEFINE))
	}
	lit := cx.env.ground_lighting
	lighting_mix := mln_style.evaluated_uniform(&cx.values.evaluated.paint.hillshade_lighting_mix)
	if mix, overrides := draped_lighting_mix(lighting_mix).?; overrides {
		lit = mix > 0.0
	}
	if lit {
		surface = mln_gfx.shader_key_with_define(surface, mln_gfx.Define(mln_engine.LIGHTING_DEFINE))
	}
	mln_engine.shaders_cx_add(cx, surface)
}

// The draw that shades the slopes of a tile's DEM, with the DEM's
// target of the tile's previous value where that is of the same DEM,
// or a new one; none for a tile without a DEM to draw. Takes ownership of
// `previous`.
@(private = "file")
render_hillshade_layer_tile :: proc(
	self: ^Render_Hillshade_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Hillshade),
	tile: mln_engine.Frame_Tile(mln_engine.Dem_Tiles),
	dem: ^mln_engine.Dem_Contents,
	previous: Maybe(Hillshade_Tile),
) -> Maybe(Hillshade_Tile) {
	previous := previous
	previous_tile, has_previous := &previous.?
	if !mln_engine.dem_contents_has_data(dem) {
		if has_previous {
			hillshade_tile_destroy(previous_tile)
		}
		return nil
	}
	res := &cx.res
	projection := cx.base.projection_variant
	hillshade_shader := mln_engine.resources_shader_key(res, &programs_hillshade, {}, projection)
	tile_id := mln_engine.frame_tile_draw_id(tile)
	previous_dem: Maybe(Dem_Target)
	if has_previous {
		previous_dem = previous_tile.dem
		previous_tile.dem = {}
		hillshade_tile_destroy(previous_tile)
	}
	target := dem_target(
		previous_dem,
		res,
		dem,
		mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
		log2_world_width(&self.world),
		&self.geometry,
	)

	geometry := masked_tile_geometry_of_mask(&self.geometry, res, projection, tile_id.canonical, &tile.tile.mask)
	mesh := hillshade_mesh(
		res,
		hillshade_shader,
		mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		geometry,
		&target.slopes.target.texture,
	)
	return Hillshade_Tile {
		mesh = mesh,
		dem = target,
		world = mln_style.world_mapping_clone(&self.world),
		ground_frames = hillshade_ground_frames(tile_id.canonical, &self.world),
	}
}

// Pushes the draw that prepares the slopes into each target of the
// tiles' values that doesn't hold them, and
// pushes the frame's draws of the layer, one of each of its tiles,
// which shade the slopes. In a drape that the surface shades
// (`mln_engine.layer_frame_drape_lit`), they draw the slopes as they were
// prepared, without lights.
@(private = "file")
render_hillshade_layer_prepare :: proc(
	self: ^Render_Hillshade_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Hillshade, Hillshade_Tile),
	render_tiles: []mln_engine.Frame_Tile(mln_engine.Dem_Tiles),
	out: ^mln_engine.Draws,
) {
	masked_tile_geometry_prepare(&self.geometry, cx.base.projection_variant)
	paint := &cx.values.evaluated.paint
	// `resampling` filters the prepared texture the tile's draw samples;
	// the prepare pass reads the DEM with Nearest regardless.
	linear := mln_style.evaluated_uniform(&paint.resampling) == .Linear
	resampling_filter: mln_gfx.Texture_Filter_Type = .Linear if linear else .Nearest

	// The layer's block, which the first draw computes.
	props: Maybe(Hillshade_Evaluated_Props_UBO)
	for tile in render_tiles {
		tile_id := mln_engine.frame_tile_draw_id(tile)
		data, ok := tile.data.?
		if !ok || !mln_engine.dem_contents_has_data(data) {
			mln_engine.tile_map_destroy_value(cx.tiles, mln_engine.frame_tile_id(tile))
			continue
		}
		value := mln_engine.tile_map_find(cx.tiles, mln_engine.frame_tile_id(tile))
		if value == nil {
			continue
		}
		kept, target := &value.mesh, &value.dem
		if prepare := prepared_slopes_sync(&target.slopes, &cx.res, data.dem.image, &self.geometry); prepare != nil {
			mln_engine.group_push(
				mln_engine.draws_target(out, &target.slopes.target),
				prepare,
				mln_engine.DRAW_DEFAULT,
				{&hillshade_prepare_drawable_ubo_block, &hillshade_prepare_tile_props_ubo_block},
				target.blocks,
			)
		}
		sampler := mln_gfx.SAMPLER_STATE_DEFAULT
		sampler.filter = resampling_filter
		sampler.wrap_u = .Clamp
		sampler.wrap_v = .Clamp
		mln_engine.resources_set_sampler(&cx.res, &target.slopes.target.texture, sampler)

		draw := mln_engine.DRAW_DEFAULT
		draw.order = mln_engine.objects_mesh_seq(kept)
		if props == nil {
			shared := render_hillshade_layer_illumination(&self.illumination, cx.values.evaluated, cx.frame)
			if mln_engine.layer_frame_drape_lit(cx.frame) {
				shared.num_lights = 0
			}
			shared.lighting_mix = layer_lighting_mix(
				cx.frame,
				mln_style.evaluated_uniform(&paint.hillshade_lighting_mix),
			)
			props = shared
		}
		tile_props, projection := render_hillshade_layer_uniforms(
			paint,
			mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
			&value.ground_frames,
			cx.frame,
		)
		mln_engine.group_push_at(
			&out.main,
			kept,
			tile_id,
			&projection,
			draw,
			{&hillshade_tile_props_ubo_block},
			tile_props,
		)
	}

	if shared, ok := &props.?; ok {
		mln_engine.group_block(&out.main, &hillshade_evaluated_props_ubo_block, shared)
	}
}

// Keeps a tile's value made for the world the map draws in.
@(private = "file")
render_hillshade_layer_keeps :: proc(
	self: ^Render_Hillshade_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Hillshade),
	tile: ^Hillshade_Tile,
) -> bool {
	return mln_style.world_mapping_equal(tile.world, self.world)
}

// Keeps the world the map draws in, which the DEMs' slopes are prepared
// for.
@(private = "file")
render_hillshade_layer_update :: proc(
	self: ^Render_Hillshade_Layer,
	cx: ^mln_engine.Render_Layer_Update_Cx(mln_style.Hillshade),
	tiles: []mln_engine.Frame_Tile(mln_engine.Dem_Tiles),
) {
	world := mln_engine.view_world(cx.parameters.view)
	if !mln_style.world_mapping_equal(world^, self.world) {
		cloned := mln_style.world_mapping_clone(world)
		mln_style.world_mapping_destroy(&self.world)
		self.world = cloned
	}
}

// The table of `Render_Hillshade_Layer`. Not written after start.
@(private)
render_hillshade_layer_type := mln_engine.Layer_Type(
	Render_Hillshade_Layer,
	mln_style.Hillshade,
	mln_engine.Dem_Tiles,
	Hillshade_Tile,
) {
	style               = &mln_style.hillshade_style_layer_type,
	TERRAIN             = mln_engine.On_Terrain_Drapes{},
	RETAIN_DRAWS        = true,
	// A tile's draw holds its mask's geometry and samples its DEM's render
	// target, whose sampler each frame sets: nothing of the style's values.
	RESTYLE_KEEPS_TILES = true,
	new                 = render_hillshade_layer_make,
	surface_shading     = render_hillshade_layer_surface_shading,
	evaluate            = render_hillshade_layer_evaluate,
	shaders             = render_hillshade_layer_shaders,
	tile                = render_hillshade_layer_tile,
	prepare             = render_hillshade_layer_prepare,
	keeps               = render_hillshade_layer_keeps,
	update              = render_hillshade_layer_update,
	destroy             = render_hillshade_layer_destroy,
	destroy_tile        = hillshade_tile_destroy,
}

// The target of the slopes of `dem`, which the draw of `shader`
// prepares from it, drawn over `quad`, the whole tile's, with the
// uniforms of `tile_id`, the tile it is made for, in a world
// `2^log2_world_width` meters wide. Takes ownership of `shader` and `quad`;
// free the target with `dem_target_destroy`.
@(private = "file", require_results)
dem_target_make :: proc(
	res: ^mln_engine.Resources,
	dem: ^mln_engine.Dem_Contents,
	tile_id: mln_engine.Unwrapped_Tile_ID,
	log2_world_width: f32,
	shader: mln_gfx.Shader_Key,
	quad: Tile_Geometry,
) -> Dem_Target {
	data := &dem.dem
	// Prepare slopes over a one-pixel border around the tile's interior
	// (`dim + 2`) using the DEM's two-pixel border (`dim + 4`), so
	// linear sampling interpolates seamlessly across tile edges.
	prepared_size := intrinsics.saturating_add(u32(data.dim), 2)
	stride := data.stride
	slopes := prepared_slopes_make(res, {prepared_size, prepared_size}, data.image, shader, quad)
	extent := f64(mln_style.EXTENT)
	m := glam.d_mat4_mul_mat4(
		glam.opengl_orthographic(0.0, extent, -extent, 0.0, -1.0, 1.0),
		glam.d_mat4_from_translation({0.0, -extent, 0.0}),
	)
	draw_ubo := Hillshade_Prepare_Drawable_UBO {
		matrix_ = glam.mat4_to_cols_array(glam.d_mat4_as_mat4(m)),
	}
	unpack := mln_engine.dem_unpack_of(data.encoding)
	tile_props := Hillshade_Prepare_Tile_Props_UBO {
		unpack           = mln_engine.dem_unpack_weights_and_base(&unpack),
		dimension        = {f32(stride), f32(stride)},
		zoom             = f32(tile_id.canonical.z),
		unpack_scale     = unpack.scale,
		log2_world_width = log2_world_width,
	}
	return {
		id = mln_engine.Image_Id(dem.id),
		slopes = slopes,
		blocks = {draw_ubo, tile_props},
		generation = dem.generation,
		log2_world_width = log2_world_width,
	}
}

// The tile block and the projection of the draw of `tile_id`, whose
// ground has `ground_frames` at its corners, with the layer's values
// `evaluated`.
@(private, require_results)
render_hillshade_layer_uniforms :: proc(
	evaluated: ^mln_style.Hillshade_Paint_Properties(.Possibly_Evaluated),
	tile_id: mln_engine.Unwrapped_Tile_ID,
	ground_frames: ^Hillshade_Ground_Frames,
	frame: ^mln_engine.Layer_Frame,
) -> (
	tile_props: Hillshade_Tile_Props_UBO,
	projection: mln_gfx.Projection_UBO,
) {
	transform := mln_engine.TILE_TRANSFORM_NONE
	transform.matrix_ = .Main if frame.camera_moving else .Pixel_Aligned
	projection = mln_engine.tile_projection_ubo(tile_id, frame, transform)
	lit_by_viewport := mln_style.evaluated_uniform(&evaluated.hillshade_illumination_anchor) == .Viewport
	ground_frame := ground_frames.viewport if lit_by_viewport else ground_frames.map_
	tile_props = {
		ground_frames = ground_frame.corners,
		scale_curve   = ground_frame.scale_curve,
	}
	return tile_props, projection
}

// The block of the layer's evaluation `layer` at `frame`'s bearing, which a
// viewport anchor turns its lights by, without a lighting mix. The
// evaluation's own is kept in `cache`, so that a turning map doesn't
// compute it again; the cache holds a reference of its own to `layer`.
@(private = "file", require_results)
render_hillshade_layer_illumination :: proc(
	cache: ^Maybe(Render_Hillshade_Layer_Illumination),
	layer: ^mln_engine.Evaluated_Layer(mln_style.Hillshade),
	frame: ^mln_engine.Layer_Frame,
) -> Hillshade_Evaluated_Props_UBO {
	evaluated := &layer.paint
	props: Hillshade_Evaluated_Props_UBO
	cached, ok := &cache.?
	if ok && cached.evaluated == layer {
		props = cached.props
	} else {
		properties := illumination_properties(evaluated)
		defer illumination_properties_destroy(&properties)
		props = pack_evaluated_props(&properties, evaluated)
		kept := support.arc_clone(layer)
		if ok {
			support.arc_release(cached.evaluated)
		}
		cache^ = Render_Hillshade_Layer_Illumination{kept, props}
	}
	if mln_style.evaluated_uniform(&evaluated.hillshade_illumination_anchor) == .Viewport {
		bearing := f32(-mln_engine.view_bearing_rad(frame.view))
		lights := min(int(props.num_lights), len(props.light_dirs))
		rotate_light_dirs(props.light_dirs[:lights], &props.azimuth_dir, bearing)
	}
	return props
}
