package mln_engine

// 3D terrain: the style's `terrain` drawn as a surface raised by a
// raster-dem source, with the layers that drape over it drawn into
// textures that the surface samples.
//
// Terrain draws once the style's terrain names a raster-dem source whose
// tileset has loaded, outside tile mode, on every projection, on a backend
// that makes its shader (`render_terrain_make_shader`). A frame without
// terrain takes none of the steps below, which `Render_Terrain` runs for
// each frame:
//
// 1. **Update**, before the sources update (`render_terrain_update`):
//    terrain tiles cover the view (`Terrain_Cover`), culled by the DEM's
//    elevation ranges (`Elevation_Ranges`), and the terrain's source keeps
//    the DEM tiles they read loaded. Every source covers the view the same
//    way.
// 2. **Bind**, once the sources have updated (`render_terrain_bind`):
//    each tile binds its DEM, and the ground the tiles draw
//    (`Terrain_Elevation`) goes to the map, whose camera stands on it.
// 3. **Encode**: the layers that drape draw nothing into the frame, but
//    into the drapes of their stack (`Drape_Stacks`, `Drapes`); the
//    surface makes a draw per tile and stack, which reads the DEM textures
//    (`render_terrain_update_dems`, `render_terrain_update_draws`).
//    The layers that stand on terrain stand on the frame's ground
//    (`Frame_Ground`, `render_terrain_update_ground`): their points'
//    heights are the ground's under them (`Tile_Ground`).
// 4. **Ground**: draw terrain depth (`render_terrain_render_ground`) when
//    a layer needs it for occlusion or screen-space fog.
// 5. **Drapes**: before the frame's pass, the drapes whose layers draw
//    from something new draw into their textures; the others keep theirs
//    (`render_terrain_render_drapes`).
// 6. **Surface**: the frame's pass draws each stack's surface where the
//    stack's first layer draws, and between the stacks the layers that
//    don't drape, flat (`render_terrain_render`). A stack with custom
//    surface shading (`Surface_Shading`) draws with its own surface shader,
//    which may composite the drapes of the stacks next to it too, and the
//    surface applies the frame's fog to the shaded color.

import "base:runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// How far the skirts of terrain tiles reach down at `zoom` in `world`, in
// meters, or nil for no skirts. `.Auto` is a fifth of a tile's width in
// meters (`mln_style.world_mapping_world_extent_meters`), which for Mercator
// is the tile's width at the equator.
@(private, require_results)
skirt_length :: proc(length: Terrain_Skirt_Length, zoom: f64, world: ^mln_style.World_Mapping) -> Maybe(f64) {
	if length != .Auto {
		return nil
	}
	tiles_across := support.exp2(f64(support.max_num(zoom, 0.0)))
	return mln_style.world_mapping_world_extent_meters(world) / tiles_across / 5.0
}

// How the terrain's surface draws in a frame: how its DEM decodes, its
// exaggeration and its skirts.
@(private)
Terrain_Surface :: struct {
	// How the surface stands, the first members of its uniform block.
	props:  Terrain_Props,
	// Whether the tiles have skirts.
	skirts: bool,
}

// The surface of a DEM of `encoding`, raised by `exaggeration`, with
// skirts of `skirt_length` meters, or none.
@(private = "file", require_results)
terrain_surface_make :: proc(
	encoding: mln_style.Raster_Encoding,
	exaggeration: f32,
	skirt_length: Maybe(f64),
) -> Terrain_Surface {
	unpack := dem_unpack_of(encoding)
	length, skirts := skirt_length.?
	return {
		props = {
			unpack = dem_unpack_weights_and_base(&unpack),
			unpack_scale = unpack.scale,
			exaggeration = exaggeration,
			skirt_length = f32(length),
		},
		skirts = skirts,
	}
}

// How the DEM decodes.
@(private = "file", require_results)
terrain_surface_unpack :: proc(self: ^Terrain_Surface) -> Dem_Unpack {
	unpack := self.props.unpack
	return {weights = unpack.xyz, base = unpack[3], scale = self.props.unpack_scale}
}

// Custom shading that a draped layer attaches to the terrain surface pass.
//
// The layer draws view-independent data (such as slope vectors) into its
// drape while `layer_frame_drape_lit`
// is true, and the terrain surface pass shades each tile with
// `surface_shading_program` using the extra stack uniform and per-tile
// storage blocks supplied here.
//
// Such a drape keeps 10 bits of each color channel and 2 of alpha, and its
// mips average covered and empty texels, so a program that needs a texel's
// coverage reads it from a color channel that the layer draws it into.
//
// An implementation embeds this interface and points it at its vtable. The
// layer that lends it owns it.
Surface_Shading :: struct {
	vtable: ^Surface_Shading_VTable,
}

Surface_Shading_VTable :: struct {
	// See `surface_shading_program`. Required.
	program:          proc(self: ^Surface_Shading) -> ^mln_gfx.Program,
	// See `surface_shading_define`; nil: no define.
	define:           proc(self: ^Surface_Shading) -> Maybe(mln_gfx.Define),
	// See `surface_shading_uniform_block`; nil: no block.
	uniform_block:    proc(self: ^Surface_Shading) -> (block: ^mln_gfx.Block, bytes_: []u8, ok: bool),
	// See `surface_shading_set_tiles`; nil: nothing.
	set_tiles:        proc(
		self: ^Surface_Shading,
		tiles: []mln_style.Canonical_Tile_ID,
		world: ^mln_style.World_Mapping,
	),
	// See `surface_shading_set_neighbors`; nil: the program draws its own drape
	// alone.
	set_neighbors:    proc(self: ^Surface_Shading, below, above: bool),
	// See `surface_shading_write_tile_block`; nil: nothing.
	write_tile_block: proc(
		self: ^Surface_Shading,
		tile: mln_style.Canonical_Tile_ID,
		below, above: [4]f32,
		out: ^[dynamic]u8,
	),
}

// The terrain surface `mln_gfx.Program` used to draw tiles of this stack.
// Borrowed: static.
//
// Must use the terrain grid's `pos` (`.Short4`) attribute, standard
// terrain textures (`shadow_map`, `drape`, `ground_dem`), or
// `terrain_composite_textures` where it composites its neighbors
// (`surface_shading_set_neighbors`), `terrain_drawable` as its first
// per-draw storage block, and `terrain_surface_both` as uniform
// slot 0. With the `SHADOWS` and `LIGHTING_DEFINE` defines it receives shadows
// and the ground's lighting.
@(require_results)
surface_shading_program :: proc(self: ^Surface_Shading) -> ^mln_gfx.Program {
	return self.vtable.program(self)
}

// The define that the shader of this frame's surface is compiled with, such as
// one for a single shading method, or nil.
@(require_results)
surface_shading_define :: proc(self: ^Surface_Shading) -> Maybe(mln_gfx.Define) {
	return self.vtable.define(self) if self.vtable.define != nil else nil
}

// Optional stack-level uniform block bound beyond
// `terrain_surface_both`: its layout, which is static, and its bytes, borrowed
// while `self` doesn't change; false for none.
@(require_results)
surface_shading_uniform_block :: proc(self: ^Surface_Shading) -> (block: ^mln_gfx.Block, bytes_: []u8, ok: bool) {
	if self.vtable.uniform_block == nil {
		return nil, nil, false
	}
	return self.vtable.uniform_block(self)
}

// Updates any per-tile state for the terrain surface's current `tiles`
// in `world` before `surface_shading_write_tile_block` runs
// for each tile.
surface_shading_set_tiles :: proc(
	self: ^Surface_Shading,
	tiles: []mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) {
	if self.vtable.set_tiles != nil {
		self.vtable.set_tiles(self, tiles, world)
	}
}

// Whether the program can composite the drapes of the plain stacks under and over
// its own in the same draw.
@(require_results)
surface_shading_composites_neighbors :: proc(self: ^Surface_Shading) -> bool {
	return self.vtable.set_neighbors != nil
}

// Says whether the frame's draws composite the stack `below` and the one `above`,
// before `surface_shading_uniform_block` is read.
surface_shading_set_neighbors :: proc(self: ^Surface_Shading, below, above: bool) {
	if self.vtable.set_neighbors != nil {
		self.vtable.set_neighbors(self, below, above)
	}
}

// Writes any extra per-tile storage block bytes for `tile` into `out`
// (after `terrain_drawable`). `below` and `above` are the UV transforms
// (`drapes_texture`) of the tile's drapes in the stacks that the draw composites
// under and over its own, zero where it has none.
surface_shading_write_tile_block :: proc(
	self: ^Surface_Shading,
	tile: mln_style.Canonical_Tile_ID,
	below, above: [4]f32,
	out: ^[dynamic]u8,
) {
	if self.vtable.write_tile_block != nil {
		self.vtable.write_tile_block(self, tile, below, above, out)
	}
}

// The textures of the DEM tiles that the frame's terrain tiles read, which
// their draws bind. Free it with `dem_bindings_destroy`.
@(private)
Dem_Bindings :: struct {
	// The texture of each DEM tile, with its width in pixels.
	textures: map[mln_style.Canonical_Tile_ID]Dem_Bindings_Texture, // Owned.
	// A transparent 1×1 texture, of flat ground and of a drape that holds
	// nothing.
	flat:     Texture, // Owned.
}

// A DEM tile's texture and its width in pixels.
@(private)
Dem_Bindings_Texture :: struct {
	texture: Texture, // Owned.
	size:    u32,
}

@(private)
dem_bindings_destroy :: proc(self: ^Dem_Bindings) {
	for _, &texture in self.textures {
		store_shared_destroy(&texture.texture)
	}
	delete(self.textures)
	store_shared_destroy(&self.flat)
	self^ = {}
}

// The texture of the DEM tile `dem`, with its width in pixels, if a
// tile reads it. Borrowed: valid while `self` doesn't change.
@(private, require_results)
dem_bindings_dem :: proc(self: ^Dem_Bindings, dem: Data_Tile_ID) -> (texture: ^Texture, dim: u32, ok: bool) {
	bound := (&self.textures[dem.canonical]) or_return
	return &bound.texture, bound.size, true
}

// The terrain of the frames the renderer draws: whether it draws, the
// tiles that cover the view, their drapes and their draws.
//
// Made by `render_terrain_default`; free it with `render_terrain_destroy`.
@(private)
Render_Terrain :: struct {
	cover:              Maybe(Terrain_Cover), // Owned.
	// How the surface of the cover draws.
	surface:            Terrain_Surface,
	drapes:             Drapes, // Owned.
	draws:              Terrain_Draws, // Owned.
	// The ground the last update's cover drew, as the renderer last told
	// the map; nil while terrain doesn't draw.
	elevation:          ^Terrain_Elevation, // Strong.
	// The textures of the DEM tiles the frame's draws read.
	dem_textures:       Dem_Textures, // Owned.
	// What the frame's draws bind of them; nil without terrain.
	dems:               Maybe(Dem_Bindings), // Owned.
	// The texture of the ground's depth, while the frame draws it.
	ground_depth:       Ground_Ground_Depth, // Owned.
	// The most bytes the drapes hold, the map's
	// `Terrain_Options.drape_memory_limit`, or nil for no limit.
	drape_memory_limit: Maybe(u64),
	allocator:          runtime.Allocator,
}

// A terrain that draws nothing yet. Returns memory from `allocator`, which is
// what every update makes its own from; free it with `render_terrain_destroy`.
@(private, require_results)
render_terrain_default :: proc(allocator := context.allocator) -> Render_Terrain {
	return {
		drapes = drapes_default(allocator),
		draws = terrain_draws_default(allocator),
		dem_textures = dem_textures_default(allocator),
		allocator = allocator,
	}
}

@(private)
render_terrain_destroy :: proc(self: ^Render_Terrain) {
	if cover, ok := &self.cover.?; ok {
		terrain_cover_destroy(cover)
	}
	drapes_destroy(&self.drapes)
	terrain_draws_destroy(&self.draws)
	support.arc_release(self.elevation)
	dem_textures_destroy(&self.dem_textures)
	if dems, ok := &self.dems.?; ok {
		dem_bindings_destroy(dems)
	}
	ground_ground_depth_destroy(&self.ground_depth)
	self^ = {}
}

// Brings the terrain to `parameters`, before the sources update: checks whether
// it draws, takes in the elevation ranges of the DEM tiles that have loaded,
// which the last cover's ranges remember, covers the view with its tiles and
// lists the DEM tiles they read. `dem` finds the tiles of a source by its id,
// nil where there is none, at most once. Returns the cover while terrain draws,
// else nil; its tiles bind their DEM in `render_terrain_bind`. While terrain
// doesn't draw, it remembers no ranges. Terrain doesn't draw on a backend that
// failed to make its shader (`render_terrain_make_shader`): the map draws flat.
//
// The cover is Borrowed: valid until the next update.
@(private)
render_terrain_update :: proc(
	self: ^Render_Terrain,
	parameters: ^Update_Parameters,
	dem: proc(source_id: string, data: $D) -> ^Source_Tiles,
	data: D,
) -> ^Terrain_Cover {
	ranges: Elevation_Ranges
	if cover, ok := &self.cover.?; ok {
		ranges = cover.ranges
		cover.ranges = {}
		terrain_cover_destroy(cover)
		self.cover = nil
	} else {
		ranges = elevation_ranges_default(self.allocator)
	}
	defer elevation_ranges_destroy(&ranges)
	style := &parameters.style.style
	terrain := style.terrain
	if terrain == nil || parameters.mode == .Tile || self.draws.failed {
		return nil
	}
	// Terrain draws only once its source's tiles have a cover, and not
	// at all from a source whose tiles aren't raster-dem.
	tiles := dem(terrain.source, data)
	if tiles == nil || tiles.info.kind != .Dem {
		return nil
	}
	cover, covered := tiles.info.cover.?
	if !covered {
		return nil
	}

	view := &parameters.view
	length := skirt_length(parameters.terrain.skirt_length, view_zoom(view), view_world(view))
	self.surface = terrain_surface_make(tiles.info.dem_encoding, terrain.exaggeration, length)
	self.drape_memory_limit = parameters.terrain.drape_memory_limit

	dem_zooms := cover.zoom_range
	source := mln_style.style_source(style, terrain.source)
	if source == nil {
		return nil
	}
	max_overscale := source.common.max_overscale_factor
	elevation_ranges_update(
		&ranges,
		tiles,
		dem_zooms,
		dem_zoom_delta(cover.tile_size),
		max_overscale,
		f64(terrain.exaggeration),
	)
	self.cover = terrain_cover_make(view, terrain.source, cover.tile_size, dem_zooms, ranges, self.allocator)
	ranges = {} // The cover owns them.
	return render_terrain_cover(self)
}

// Makes the surface's shader on `gpu` in `context_` for the update of
// `parameters`, before `render_terrain_update`, if its style has terrain. A
// backend that fails to make it draws no terrain.
@(private)
render_terrain_make_shader :: proc(
	self: ^Render_Terrain,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	parameters: ^Update_Parameters,
) {
	if parameters.style.style.terrain != nil && parameters.mode != .Tile {
		shaders, _ := terrain_draws_shaders(&self.draws, gpu, context_, &parameters.view, false, false)
		support.destroy_all(shaders[:], mln_gfx.shader_key_destroy)
	}
}

// Binds each terrain tile's DEM, once the sources have updated, from the tiles
// of the terrain's source that `dem` finds by its id, nil where there is none,
// at most once. A frame's bindings are of the DEM tiles it has, so that a frame
// that has loaded draws each tile with its own.
//
// Returns whether the frame is grounded: whether the update
// (`Update_Parameters.elevation`) carries the ground the tiles now
// draw, the same object, or neither has one, as while terrain doesn't
// draw. Otherwise it tells the map of its current ground in `events`
// (`Renderer_Event_Terrain_Elevation`), before the frame finishes.
// The ground stays the same object while the tiles, the DEM data they read and
// how it decodes stay the same.
@(private)
render_terrain_bind :: proc(
	self: ^Render_Terrain,
	dem: proc(source_id: string, data: $D) -> ^Source_Tiles,
	data: D,
	parameters: ^Update_Parameters,
	events: ^[dynamic]Renderer_Event,
) -> bool {
	seen := parameters.elevation
	cover, ok := &self.cover.?
	if !ok {
		drawn := self.elevation
		self.elevation = nil
		if drawn != nil || seen != nil {
			append(events, Renderer_Event_Terrain_Elevation(nil))
		}
		support.arc_release(drawn)
		return seen == nil
	}
	tiles := dem(cover.source_id, data)
	terrain_cover_bind(cover, tiles)
	// The map keeps the ground on its thread, past the renderer.
	ground := terrain_elevation_create(
		cover,
		tiles,
		terrain_surface_unpack(&self.surface),
		self.surface.props.exaggeration,
		support.process_allocator(),
	)
	if self.elevation != nil && terrain_elevation_draws_as(self.elevation, ground) {
		support.arc_release(ground)
	} else {
		ground = terrain_elevation_with_clearance(ground, tiles)
		support.arc_release(self.elevation)
		self.elevation = ground
	}
	drawn := &self.elevation.elevation
	grounded := seen == drawn
	if !grounded {
		append(events, Renderer_Event_Terrain_Elevation(elevation_retain(drawn)))
	}
	return grounded
}

// The ground of the frame of the last update, where it has terrain and
// a layer `stands` on it, else nil: the ground its cover drew
// (`Render_Terrain.elevation`), and,
// where a layer `reads_depth`, the texture of its depth, which the
// frame draws first (`render_terrain_render_ground`). Drops the ground's depth
// otherwise. A new strong reference, the caller's to release.
@(private, require_results)
render_terrain_update_ground :: proc(
	self: ^Render_Terrain,
	parameters: ^Paint_Parameters,
	stands: bool,
	reads_depth: bool,
) -> ^Frame_Ground {
	elevation: ^Terrain_Elevation
	if stands && self.cover != nil {
		elevation = support.arc_clone(self.elevation)
	}
	depth: Maybe(Texture)
	if elevation != nil && reads_depth {
		depth = ground_ground_depth_texture(&self.ground_depth, parameters.context_, parameters.renderable_size)
	}
	if depth == nil {
		ground_ground_depth_destroy(&self.ground_depth)
	}
	if elevation == nil {
		return nil
	}
	return support.arc_create(Frame_Ground{elevation = elevation, depth = depth}, frame_ground_destroy, self.allocator)
}

// The cover of the last update, while terrain draws, else nil:
// `render_terrain_update`'s. Borrowed: valid until the next update.
@(private, require_results)
render_terrain_cover :: proc(self: ^Render_Terrain) -> ^Terrain_Cover {
	cover, _ := &self.cover.?
	return cover
}

// Makes, in the encode, the textures of the DEM tiles of the terrain's source,
// which `dem` finds by its id (nil where there is none), that the tiles of the
// last update's cover read, for the surface's draws; drops them in a frame
// without terrain.
@(private)
render_terrain_update_dems :: proc(
	self: ^Render_Terrain,
	parameters: ^Paint_Parameters,
	dem: proc(source_id: string, data: $D) -> ^Source_Tiles,
	data: D,
) {
	cover, ok := &self.cover.?
	if !ok {
		dem_textures_destroy(&self.dem_textures)
		self.dem_textures = dem_textures_default(self.allocator)
		if dems, bound := &self.dems.?; bound {
			dem_bindings_destroy(dems)
		}
		self.dems = nil
		return
	}
	context_ := parameters.context_
	tiles := dem(cover.source_id, data)
	textures := make(map[mln_style.Canonical_Tile_ID]Dem_Bindings_Texture, self.allocator)
	for tile in cover.tiles {
		read := tile.dem.? or_continue
		id := read.tile_id
		if id.canonical in textures || tiles == nil {
			continue
		}
		dem_tile := source_tiles_tile(tiles, id)
		if dem_tile == nil {
			continue
		}
		if contents := dem_contents(dem_tile); contents != nil {
			// 0 where it doesn't fit.
			dim, _ := support.try_int_cast(u32, contents.dem.dim)
			textures[id.canonical] = {dem_textures_texture(&self.dem_textures, context_, contents), dim}
		}
	}
	dem_textures_finish_frame(&self.dem_textures)
	flat := dem_textures_flat(&self.dem_textures, context_)
	if dems, bound := &self.dems.?; bound {
		dem_bindings_destroy(dems)
	}
	self.dems = Dem_Bindings {
		textures = textures,
		flat     = flat,
	}
}

// Starts the encode's update of the drapes of the frame of the last
// update, of `stacks` stacks of draped layers, whose layers then make
// their draws in them (`drapes_update_layer`); nil, dropping the
// drapes, for a frame that doesn't draw terrain or no stack. Borrowed: valid
// while `self` lives.
@(private)
render_terrain_begin_drapes :: proc(self: ^Render_Terrain, parameters: ^Paint_Parameters, stacks: int) -> ^Drapes {
	cover, ok := &self.cover.?
	if !ok || stacks == 0 {
		drapes_destroy(&self.drapes)
		self.drapes = drapes_default(self.allocator)
		return nil
	}
	drapes_begin(
		&self.drapes,
		&parameters.transform_params.view,
		parameters.transform_params.proj_matrix,
		parameters.pixel_ratio,
		cover,
		stacks,
		self.drape_memory_limit.? or_else max(u64),
		parameters.context_.caps.max_texture_size,
	)
	return &self.drapes
}

// Prepare each stack's surface and any depth passes the frame needs.
@(private)
render_terrain_update_draws :: proc(
	self: ^Render_Terrain,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	stacks: ^Drape_Stacks,
	layers: []^Render_Layer,
	depth_first, ground: bool,
) {
	cover: Maybe(Terrain_Draws_Update_Cover)
	made, covered := &self.cover.?
	dems, bound := &self.dems.?
	if covered && bound {
		cover = Terrain_Draws_Update_Cover{made, dems}
	}
	terrain_draws_update(
		&self.draws,
		gpu,
		parameters,
		cover,
		self.surface,
		&self.drapes,
		stacks,
		layers,
		depth_first,
		ground,
	)
}

// Makes the drapes that show the buckets in `changed`, which changed,
// draw again.
@(private)
render_terrain_mark_changed :: proc(self: ^Render_Terrain, changed: ^Changed_Buckets) {
	drapes_mark_changed(&self.drapes, changed)
}

// Makes every drape draw again in the next frame, for a change that
// their keys don't tell: the style's images, or a frame that failed.
@(private)
render_terrain_redraw_drapes :: proc(self: ^Render_Terrain) {
	drapes_redraw(&self.drapes)
}

// Drops the drapes once the map's center crossed the antimeridian: the
// tiles are the same ones under new ids, and the next frame draws their
// drapes again.
@(private)
render_terrain_handle_wrap_jump :: proc(self: ^Render_Terrain) {
	drapes_destroy(&self.drapes)
	self.drapes = drapes_default(self.allocator)
	ground_ground_depth_invalidate(&self.ground_depth)
}

// Forces the ground-depth texture to re-render on the next frame (e.g.
// after a failed render or submission).
@(private)
render_terrain_invalidate_ground_depth :: proc(self: ^Render_Terrain) {
	ground_ground_depth_invalidate(&self.ground_depth)
}

// Drops what the surface and the drapes keep for tiles that left the cover.
@(private)
render_terrain_clear_offscreen :: proc(self: ^Render_Terrain) {
	terrain_draws_clear_offscreen(&self.draws)
	drapes_clear_offscreen(&self.drapes)
}

// Uploads the GPU objects of the frame's draws.
@(private)
render_terrain_upload :: proc(self: ^Render_Terrain, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	terrain_draws_upload(&self.draws, gpu, context_)
}

// Uploads the drapes' draws and makes what they draw with, through
// `gpu`, the context of `parameters`, the frame's.
@(private)
render_terrain_upload_drapes :: proc(self: ^Render_Terrain, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	drapes_upload(&self.drapes, gpu, parameters)
}

// Draws the drapes into their textures, outside any pass, before the
// frame's passes, whose surface samples them.
@(private)
render_terrain_render_drapes :: proc(self: ^Render_Terrain, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	drapes_render(&self.drapes, gpu, parameters)
}

// Counts in the rendering stats of `context_` what the drapes hold once
// a frame has drawn (`drapes_count`).
@(private)
render_terrain_count :: proc(self: ^Render_Terrain, context_: ^Draw_Context) {
	drapes_count(&self.drapes, context_)
}

// Draws the surface of `stack`, which samples the stack's drapes, into
// the open pass of `gpu`, the context's.
@(private)
render_terrain_render :: proc(self: ^Render_Terrain, stack: int, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	terrain_draws_render(&self.draws, stack, gpu, parameters)
}

// Draws the ground's depth, where the frame has a ground whose depth a
// layer reads (`render_terrain_update_ground`), in a pass of its own before the
// frame's passes, into its texture. Skips the pass when the cached
// texture already matches the current view, target, elevation, and
// surface.
@(private)
render_terrain_render_ground :: proc(self: ^Render_Terrain, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	if !terrain_draws_draws_ground(&self.draws) {
		return
	}
	size, has_texture := ground_ground_depth_size(&self.ground_depth)
	if !has_texture {
		return
	}
	scissor := paint_parameters_frame_scissor_in(parameters, size)
	view := &parameters.transform_params.view
	if self.elevation != nil &&
	   ground_ground_depth_is_current(
		   &self.ground_depth,
		   view,
		   parameters.renderable_size,
		   scissor,
		   self.elevation,
		   self.surface,
	   ) {
		return
	}
	pass, ok := ground_ground_depth_pass(&self.ground_depth, gpu, parameters.context_)
	if !ok {
		ground_ground_depth_invalidate(&self.ground_depth)
		return
	}
	state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, scissor, self.allocator)
	outer, err := paint_parameters_enter_pass(parameters, gpu, pass, state)
	if err == nil {
		terrain_draws_render_ground(&self.draws, gpu, parameters)
		err = paint_parameters_leave_pass(parameters, gpu, outer)
	}
	if err != nil {
		ground_ground_depth_invalidate(&self.ground_depth)
		draw_context_fail(parameters.context_, draw_error_message("Rendering the ground's pass failed", err))
	} else if self.elevation != nil {
		ground_ground_depth_mark_rendered(
			&self.ground_depth,
			view,
			parameters.renderable_size,
			scissor,
			self.elevation,
			self.surface,
		)
	}
}

// Draws the surface's depth alone into the open pass of `gpu`, the
// context's, where the frame's draws have it, so that the 3D layers
// that draw before the first stack's surface stand behind the ground.
@(private)
render_terrain_render_depth :: proc(self: ^Render_Terrain, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	terrain_draws_render_depth(&self.draws, gpu, parameters)
}

// Drops all it made from the map's data, for the renderer's
// `clear_data`: the cover and the elevation ranges it remembers, the
// drapes and the layers' drawings in them, the draws and the DEM
// textures. If it had told the map of the ground, it tells it in
// `events` that the ground is gone.
@(private)
render_terrain_clear_data :: proc(self: ^Render_Terrain, events: ^[dynamic]Renderer_Event) {
	if self.elevation != nil {
		append(events, Renderer_Event_Terrain_Elevation(nil))
	}
	allocator := self.allocator
	render_terrain_destroy(self)
	self^ = render_terrain_default(allocator)
}
