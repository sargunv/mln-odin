package mln_builtins

import "base:runtime"
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
import "core:slice"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// Flat roofs without a pattern and their walls are one indexed mesh, which a
// tile draws at once in each pass. A device that binds vertex buffers for
// shaders to read as storage buffers pulls it: the mesh has no attributes, and
// the shader reads the outline vertex, a wall's next one and their feature's
// paint row from the bucket's buffers, by the vertex's index
// (`build_unified_pulled_indices`). Any other reads a compact buffer of the
// roofs' vertices and the walls' corners, made as the bucket uploads
// (`build_unified_quad_mesh`). Their draws into depth alone, before a
// translucent layer's color and into the shadow map, are of variants without the
// color, its light and the fog.
//
// A layer with a pattern, and a bucket with roofs that aren't flat, draw the
// roofs from the bucket's triangles and the walls apart, as instances of one
// static quad, an instance per bucket vertex. The walls also read the next
// vertex as attributes of their own (`next_outline_pos` and
// `next_decimals_ed`), from the same buffer one vertex further on, so a tile
// draws an instance for every vertex but the last, which ends a ring and has no
// wall.
//
// A device that rasterizes on the CPU runs its vertex pipeline once per
// instance, so there, and where shaders can't read storage buffers, each such
// wall is a quad of its own in a vertex buffer: every outline vertex that a wall
// starts or ends at is in it four times, once with each corner of the quad
// (`Fill_Extrusion_Wall_Vertex`), and a wall reads the next outline vertex from
// the same buffer four vertices further on. The wall shaders run the instanced
// ones' code with every attribute per vertex: the same vertices in the same
// order, drawn without instances.
//
// Over terrain, each extrusion stands on the ground under its polygon's
// centroid: the tile keeps that height for each vertex of its draws, which they
// read as an attribute, the walls' quads in a copy four times over, and pulled
// draws by index. With wall occlusion, the meshes of roofs and walls pair each
// vertex's anchor with the local ground height, while instanced and quad walls
// pack the ground at both ends of the wall: the face stays upright and the
// darkening follows the slope.
//
// A bucket with roofs that aren't flat has a second vector of vertices, each
// bucket vertex's place on its roof, which its roofs read per vertex and its
// walls per instance, or in a copy four times over as the quads' vertices.
// Its draws are of the programs' variants that read it, and its walls are
// never pulled: a program has no slot left to read that vector from.
//
// A translucent or patterned layer blends only its nearest surface over each
// pixel, at that extrusion's opacity: it draws into the frame's depth first and
// then in color where that depth is its own, with a stencil value that keeps a
// pixel from blending twice. It stays in the frame's own pass: a texture of the
// frame's size to composite would make a mobile GPU store and reload the
// frame's depth and stencil in the middle of the pass. An extrusion at opacity
// 0 draws nothing, so it hides nothing behind it.
//
// Wall occlusion attenuates ambient light near the ground. Its shaders
// (`WALL_OCCLUSION_DEFINE`) combine the lights per fragment so the height
// above the ground affects only ambient light and the shadow map affects
// only sunlight, before the sum is clamped.
//
// Ground occlusion darkens the ground near the walls in two steps.
// Each wall draws a quad on the ground around it into a target of the
// layer's own, half the frame's size, where a pixel keeps the darkest of the
// quads over it, so that the walls of a corner or of an alley darken the
// ground between them once. The same quads then draw onto the frame, after
// the layer's extrusions, which hide them, and darken it by what the target
// holds at each pixel, once a pixel.
//
// Over terrain, whose surface isn't the plane the quads lie on, the frame is
// each drape of the layers under the layer, which the surface then shows: the
// quads draw into the target and darken the drape as they do a flat map's
// frame, with the drape's flat projection of its tile. The darkening is then
// the ground's, which no extrusion's depth hides: a translucent extrusion
// shows it as it shows the ground. A drape draws the quads of the tiles that
// overlap it, so a wall darkens the ground past its tile's edge only where
// that tile's buffer has it too.

// The ids of the buffers that the draws bind.
// `port__layers__fill_extrusion__layer__const_asserts` looks them, and the
// slots below, up in the programs.
@(private)
WALL_VERTICES_ID :: mln_gfx.FIRST_VERTICES_ID + mln_gfx.Vertices_Binding(0)
@(private)
EXTRUSION_PULLED_ROWS :: mln_gfx.FIRST_VERTICES_ID + mln_gfx.Vertices_Binding(1)
@(private)
WALL_HEIGHTS_ID :: mln_gfx.FIRST_VERTICES_ID + mln_gfx.Vertices_Binding(2)
// `featureRows` of the programs that read rows from a buffer.
@(private)
EXTRUSION_ROW_BUFFER :: mln_gfx.FIRST_VERTICES_ID

// The slots of the programs' textures that the draws bind. The `shadow_map`
// slot is the same across the fill-extrusion programs.
@(private = "file")
IMAGE_SLOT :: mln_gfx.Texture_Slot(0)
@(private)
ELEVATION_COLORS_SLOT :: mln_gfx.Texture_Slot(0)
@(private)
SHADOW_MAP_SLOT :: mln_gfx.Texture_Slot(1)
@(private)
GROUND_OCCLUSION_SLOT :: mln_gfx.Texture_Slot(0)
// `feature_rows` of the programs that read rows from a texture.
@(private)
EXTRUSION_ROW_TEXTURE :: mln_gfx.Texture_Slot(2)

when ODIN_TEST {
	// The fill extrusion's `IMAGE_SLOT`, which other layer types' files have too,
	// for the test that looks it up.
	@(private)
	FILL_EXTRUSION_LAYER_IMAGE_SLOT :: IMAGE_SLOT
}

// The pass the layer's draws draw in.
@(private = "file")
RENDER_PASS :: mln_engine.Pass.Translucent

// The order of the draws that darken the frame by the ground's occlusion,
// among the layer's: after its extrusions, whose depth hides them.
@(private = "file")
GROUND_OCCLUSION_PRIORITY :: i64(2)

// A draw the layer keeps of a tile: of its roofs or its walls, into depth
// only or in color. Free it with `extrusion_draw_destroy`.
@(private = "file")
Extrusion_Draw :: struct {
	mesh:     mln_engine.Objects_Mesh, // Owned.
	// 0 for a draw into depth only, which draws before those in color.
	priority: i64,
	// Whether it draws the walls rather than the roofs.
	walls:    bool,
	// Whether it tests the stencil value the layer's 3D draws share, which
	// keeps the draws in color from blending a pixel twice.
	clip:     bool,
	// Gives the mesh its pattern's atlas before each frame draws it.
	atlases:  Maybe(Atlas_Binding), // Owned.
}

@(private = "file")
extrusion_draw_destroy :: proc(self: ^Extrusion_Draw) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	if atlases, ok := &self.atlases.?; ok {
		atlas_binding_destroy(atlases)
	}
	self^ = {}
}

// What the layer keeps of a tile: the draws of its roofs and walls, as they
// were built for the tile's bucket. Free it with `extrusion_tile_destroy`.
@(private)
Extrusion_Tile :: struct {
	draws:          [dynamic]Extrusion_Draw, // Owned.
	// Depth-only two-sided draws for the shadow-map pass, present while the
	// tile was built with `has_shadows`.
	shadow_casters: [dynamic]Extrusion_Draw, // Owned.
	// Whether the tile's draws were built with the `SHADOWS` receiver variant
	// and shadow caster meshes.
	has_shadows:    bool,
	// Texture ID currently bound at `SHADOW_MAP_SLOT` on receiver meshes.
	shadow_map_id:  Maybe(u64),
	// Whether the draws were built to draw opaque (the proc `opaque`): in color
	// only, with no depth before it.
	opaque:         bool,
	// How the tile's walls draw.
	walls:          Walls,
	// The features' paint, shared by the roof, walls, shadows and both ground
	// occlusion passes; nil where they read none.
	rows:           Maybe(mln_engine.Feature_Rows), // Owned.
	// `Fill_Extrusion_Drawable_UBO.row_layout`.
	row_layout:     u32,
	// The number of vertices of a mesh of roofs and walls
	// (`Fill_Extrusion_Drawable_UBO.vertex_count`); 0 for others.
	vertex_count:   u32,
	// Over terrain, the height of the ground under the polygon of each vertex
	// of the bucket or of its mesh of roofs and walls, and for walls that draw
	// as quads of their own, those of the quads' vertices.
	heights:        mln_engine.Ground_Heights, // Owned.
	quad_heights:   mln_engine.Ground_Heights, // Owned.
	// What of the layer's ambient occlusion the draws were built for, and
	// whether they stand on terrain.
	occludes:       Occludes,
	stands:         bool,
	// The draws of the ground's occlusion around the tile's walls, made in
	// the first frame that draws them.
	ground:         Maybe(Ground_Occlusion), // Owned.
}

@(private = "file")
extrusion_tile_destroy :: proc(self: ^Extrusion_Tile) {
	support.destroy_list(&self.draws, extrusion_draw_destroy)
	support.destroy_list(&self.shadow_casters, extrusion_draw_destroy)
	if rows, ok := &self.rows.?; ok {
		mln_engine.feature_rows_destroy(rows)
	}
	mln_engine.ground_heights_destroy(&self.heights)
	mln_engine.ground_heights_destroy(&self.quad_heights)
	if ground, ok := &self.ground.?; ok {
		ground_occlusion_destroy(ground)
	}
	self^ = {}
}

// What a layer's ambient occlusion darkens, which its tiles' draws are
// built for.
@(private = "file")
Occludes :: struct {
	// The walls near the ground: their draws are of the variants that
	// darken (`WALL_OCCLUSION`).
	walls:  bool,
	// The ground near the walls in the map's frame.
	ground: bool,
}

// What a layer of the values `evaluated` darkens, whose draws stand on
// terrain if `stands`: what it has both an intensity and a radius for,
// but not the ground of terrain, which darkens in its drapes.
@(private = "file", require_results)
occludes_of :: proc(evaluated: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion), stands: bool) -> Occludes {
	occlusion := occlusion_of(evaluated)
	return {
		walls = occlusion.wall_intensity > 0.0 && occlusion.wall_radius > 0.0,
		ground = !stands && occlusion_darkens_ground(occlusion),
	}
}

// A layer's ambient occlusion values: how much its walls and the ground
// around them darken, from 0 to 1, and over how many meters, up the walls
// and out from them, the darkening fades.
@(private = "file")
Occlusion :: struct {
	wall_intensity:   f32,
	wall_radius:      f32,
	ground_intensity: f32,
	ground_radius:    f32,
}

// Those of the layer of the values `evaluated`.
@(private = "file", require_results)
occlusion_of :: proc(evaluated: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion)) -> Occlusion {
	paint := &evaluated.paint
	wall_intensity := mln_style.evaluated_uniform(&paint.fill_extrusion_ambient_occlusion_wall_intensity)
	ground_intensity := mln_style.evaluated_uniform(&paint.fill_extrusion_ambient_occlusion_ground_intensity)
	return {
		wall_intensity = support.clamp_nan(wall_intensity, 0.0, 1.0),
		wall_radius = mln_style.evaluated_uniform(&paint.fill_extrusion_ambient_occlusion_wall_radius),
		ground_intensity = support.clamp_nan(ground_intensity, 0.0, 1.0),
		ground_radius = mln_style.evaluated_uniform(&paint.fill_extrusion_ambient_occlusion_ground_radius),
	}
}

// Whether the ground near the walls darkens: on a flat map in its
// frame, over terrain in its drapes.
@(private = "file", require_results)
occlusion_darkens_ground :: proc(self: Occlusion) -> bool {
	return self.ground_intensity > 0.0 && self.ground_radius > 0.0
}

// A tile's draws of the ground's occlusion around its walls. Free it with
// `ground_occlusion_destroy`.
@(private = "file")
Ground_Occlusion :: struct {
	// The layer's target that the draws were made for.
	target:   mln_engine.Target, // Owned.
	// The draw into the target.
	occluded: mln_engine.Objects_Mesh, // Owned.
	// The draw onto the frame or a drape, which samples the target.
	resolve:  mln_engine.Objects_Mesh, // Owned.
}

@(private = "file")
ground_occlusion_destroy :: proc(self: ^Ground_Occlusion) {
	mln_engine.target_destroy(&self.target)
	mln_engine.objects_mesh_destroy(&self.occluded)
	mln_engine.objects_mesh_destroy(&self.resolve)
	self^ = {}
}

// The target the ground's occlusion draws into. Free it with
// `occlusion_target_destroy`.
@(private = "file")
Occlusion_Target :: struct {
	target: mln_engine.Target, // Owned.
	size:   mln_gfx.Size,
	// Whether drapes draw into it, rather than the map's frame.
	draped: bool,
}

@(private = "file")
occlusion_target_destroy :: proc(self: ^Occlusion_Target) {
	mln_engine.target_destroy(&self.target)
	self^ = {}
}

// The attributes of the heights that `extrusion_tile_stand` binds: the
// polygon's height alone, or with the ground's at the vertex or at both ends of
// a wall. Not written after start.
@(private = "file")
stand_anchor_attributes := [?]mln_engine.Vertex_Attribute{attribute("ground_height", .Float, 0)}
// Not written after start.
@(private = "file")
stand_unified_attributes := [?]mln_engine.Vertex_Attribute{attribute("ground_height", .Float2, 0)}
// Not written after start.
@(private = "file")
stand_wall_attributes := [?]mln_engine.Vertex_Attribute{attribute("ground_height", .Float3, 0)}

// Places the tile on the terrain, resampling only when the ground under
// its centroids or the walls it shades changes.
@(private = "file")
extrusion_tile_stand :: proc(
	self: ^Extrusion_Tile,
	res: ^mln_engine.Resources,
	ground: ^mln_engine.Frame_Ground,
	tile: mln_engine.Unwrapped_Tile_ID,
	bucket: ^Fill_Extrusion_Bucket,
) {
	centroids, positions := bucket.centroids[:], bucket.positions[:]
	if self.walls == .Unified_Quads {
		centroids, positions = bucket.unified_centroids[:], bucket.unified_positions[:]
	}
	if len(centroids) == 0 || mln_engine.ground_heights_is_valid_for(&self.heights, ground, tile) {
		return
	}
	wall_heights := self.occludes.walls && len(positions) != 0
	stride: int
	if !self.occludes.walls {
		stride = 1
	} else if walls_are_unified(self.walls) {
		stride = 2
	} else {
		stride = 3
	}
	min_, max_: [2]i16 = max(i16), min(i16)
	vertex_count := 0
	for polygon in centroids {
		centroid, count := polygon.point, polygon.vertex_count
		min_ = linalg.min(min_, centroid)
		max_ = linalg.max(max_, centroid)
		vertex_count += int(count)
	}
	if wall_heights {
		pmin, pmax := bucket.position_bounds[0], bucket.position_bounds[1]
		min_ = linalg.min(min_, pmin)
		max_ = linalg.max(max_, pmax)
	}
	bounds := [2][2]i16{min_, max_}
	tile_ground := mln_engine.frame_ground_tile(ground, tile)
	sampler := mln_engine.tile_ground_sampler(&tile_ground, bounds)
	defer mln_engine.tile_ground_sampler_destroy(&sampler)
	heights := make([dynamic]f32, 0, vertex_count * stride)
	defer delete(heights)
	if wall_heights && stride == 2 {
		// Single pass writes each `{anchor, local}` pair once and warms
		// the sampler's cell cache with each polygon's centroid before
		// sampling its vertices.
		for polygon in centroids {
			anchor := mln_engine.tile_ground_sampler_height(&sampler, polygon.point)
			taken := min(int(polygon.vertex_count), len(positions))
			for pos in positions[:taken] {
				append(&heights, anchor)
				append(&heights, mln_engine.tile_ground_sampler_height(&sampler, pos))
			}
			positions = positions[taken:]
		}
	} else {
		for polygon in centroids {
			anchor := mln_engine.tile_ground_sampler_height(&sampler, polygon.point)
			for _ in 0 ..< int(polygon.vertex_count) * stride {
				append(&heights, anchor)
			}
		}
		if wall_heights {
			// Adjacent walls share the sample at their common vertex. The
			// last vertex of each ring starts no wall.
			start := mln_engine.tile_ground_sampler_height(&sampler, positions[0])
			walls := min(len(heights) / 3, len(positions) - 1)
			for wall in 0 ..< walls {
				end := mln_engine.tile_ground_sampler_height(&sampler, positions[wall + 1])
				heights[3 * wall + 1] = start
				heights[3 * wall + 2] = end
				start = end
			}
		}
	}
	quad_buffer: mln_engine.Vertex_Buffer
	has_quads: bool
	if self.walls == .Quads {
		quad_heights := make([dynamic]f32, 0, len(heights) * 4)
		defer delete(quad_heights)
		for i in 0 ..< len(heights) / stride {
			if fill_extrusion_bucket_keeps_wall_quad(bucket, i) {
				for _ in 0 ..< 4 {
					append(&quad_heights, ..heights[i * stride:][:stride])
				}
			}
		}
		if len(quad_heights) != 0 {
			quad_buffer, has_quads = mln_engine.ground_heights_write_for(
				&self.quad_heights,
				res,
				ground,
				tile,
				bounds,
				quad_heights[:],
			)
		}
	}
	defer if has_quads {
		mln_engine.vertex_buffer_destroy(&quad_buffer)
	}
	heights_buffer, has_heights := mln_engine.ground_heights_write_for(
		&self.heights,
		res,
		ground,
		tile,
		bounds,
		heights[:],
	)
	defer if has_heights {
		mln_engine.vertex_buffer_destroy(&heights_buffer)
	}
	for draws in ([2][]Extrusion_Draw{self.draws[:], self.shadow_casters[:]}) {
		for &draw in draws {
			if self.walls == .Unified_Pulled {
				if has_heights {
					mln_engine.objects_mesh_read_as_storage(
						&draw.mesh,
						res,
						WALL_HEIGHTS_ID,
						mln_engine.vertex_buffer_clone(&heights_buffer),
					)
				}
				continue
			}
			buffer, has_buffer := &heights_buffer, has_heights
			if draw.walls && self.walls == .Quads {
				buffer, has_buffer = &quad_buffer, has_quads
			}
			if has_buffer {
				attrs := stand_anchor_attributes[:]
				if self.occludes.walls && self.walls == .Unified_Quads {
					attrs = stand_unified_attributes[:]
				} else if self.occludes.walls && draw.walls {
					attrs = stand_wall_attributes[:]
				}
				binding := mln_engine.vertex_binding_make(buffer, u32(stride * size_of(f32)), attrs)
				defer mln_engine.vertex_binding_destroy(&binding)
				mln_engine.objects_mesh_set_paint(&draw.mesh, res, &binding)
			}
		}
	}
}

// The geometry of draws: the vertices and instances they read, and the
// ranges of indexes they draw. Stack-built; its pointers and slices are
// borrowed: valid until the tile's draws are built.
@(private = "file")
Shared_Geometry :: struct {
	vertices:     []mln_engine.Vertex_Binding,
	// nil: a draw without instances. Those of instanced walls are never empty.
	instances:    []mln_engine.Vertex_Binding,
	vertex_count: int,
	mode:         mln_gfx.Draw_Mode,
	indexes:      ^mln_engine.Index_Buffer,
	ranges:       []mln_engine.Draw_Range,
}

// Whether the walls draw as instances of the static quad, rather than as
// quads of their own. A device that rasterizes on the CPU runs its vertex
// pipeline once per instance, and one that can't read vertices from storage
// buffers would draw every wall as an instance of four vertices, too few to
// fill the batches in which a GPU shades vertices.
@(private, require_results)
layer_instanced_walls :: proc(caps: ^mln_gfx.Caps) -> bool {
	return caps.binds_vertex_buffers && !caps.cpu_rasterizer
}

// How a layer's walls draw, apart from its roofs or in one mesh with them.
@(private = "file")
Walls :: enum {
	// Instances of the static quad, one per bucket vertex.
	Instanced,
	// Quads of their own in a vertex buffer.
	Quads,
	// In one mesh with the roofs, whose vertices the shader looks up in the
	// bucket's by index (`programs_fill_extrusion_pulled`).
	Unified_Pulled,
	// In one mesh with the roofs, of vertices of its own
	// (`programs_fill_extrusion_unified`).
	Unified_Quads,
}

// Whether the walls draw in one mesh with the roofs.
@(private = "file", require_results)
walls_are_unified :: proc(self: Walls) -> bool {
	return self == .Unified_Pulled || self == .Unified_Quads
}

// How a layer's walls draw on `res`'s device, of a bucket whose roofs
// are all flat unless `pitched`, and which has more feature rows than a mesh of
// roofs and walls can name if `row_overflow`.
@(private = "file", require_results)
walls_of :: proc(res: ^mln_engine.Resources, has_pattern: bool, pitched: bool, row_overflow: bool) -> Walls {
	caps := &res.context_.caps
	if !has_pattern && !pitched {
		if caps.binds_vertex_buffers {
			return .Unified_Pulled
		}
		return .Quads if row_overflow else .Unified_Quads
	}
	return .Instanced if layer_instanced_walls(caps) else .Quads
}

// The cursor that `roof_variants` returns. It yields false if there may be flat
// roofs, then true if there may be others.
@(private = "file")
Roof_Variants_Iter :: struct {
	flat:    bool,
	pitched: bool,
	// The place of the next variant to look at, in that order.
	index:   int,
}

// Whether a bucket of a layer of `values` may have roofs that aren't
// flat, and whether it may have only flat ones: as the style's
// `fill-extrusion-roof-shape` says before a tile is laid out. `it :=
// roof_variants(values); for pitched in roof_variants_next(&it)`.
@(private = "file", require_results)
roof_variants :: proc(values: ^mln_engine.Layer_Values(mln_style.Fill_Extrusion)) -> Roof_Variants_Iter {
	when FEATURE_FILL_EXTRUSION_ROOF {
		switch shape in values.style.layout.fill_extrusion_roof_shape {
		case mln_style.Property_Value_Undefined:
			return {flat = true}
		case mln_style.Fill_Extrusion_Roof_Shape_Type:
			return {flat = shape == .Flat, pitched = shape != .Flat}
		case mln_style.Property_Expression(mln_style.Fill_Extrusion_Roof_Shape_Type):
			return {flat = true, pitched = true}
		}
		return {}
	} else {
		return {flat = true}
	}
}

// The next variant: whether its buckets have roofs that aren't flat.
@(private = "file")
roof_variants_next :: proc(it: ^Roof_Variants_Iter) -> (pitched: bool, ok: bool) {
	for it.index < 2 {
		pitched = it.index == 1
		drawn := it.pitched if pitched else it.flat
		it.index += 1
		if drawn {
			return pitched, true
		}
	}
	return false, false
}

// The programs of a layer's roofs and walls, with a pattern if
// `has_pattern`, whose walls draw as `walls` say, and which read the rows of
// paint from a buffer if `buffers`. The roofs and walls share a row resource.
// `wall_program` is nil for walls in one mesh with the roofs. Both Borrowed:
// static.
@(private = "file", require_results)
extrusion_programs :: proc(
	has_pattern: bool,
	walls: Walls,
	buffers: bool,
) -> (
	roof_program, wall_program: ^mln_gfx.Program,
) {
	choose :: proc(texture, buffer: ^mln_gfx.Program, buffers: bool) -> ^mln_gfx.Program {
		return buffer if buffers else texture
	}
	#partial switch walls {
	case .Unified_Pulled:
		return &programs_fill_extrusion_pulled, nil
	case .Unified_Quads:
		return &programs_fill_extrusion_unified, nil
	}
	if has_pattern {
		roof_program = choose(&programs_fill_extrusion_pattern, &programs_fill_extrusion_pattern_buffer, buffers)
		if walls == .Quads {
			wall_program = choose(
				&programs_fill_extrusion_pattern_wall,
				&programs_fill_extrusion_pattern_wall_buffer,
				buffers,
			)
		} else {
			wall_program = choose(
				&programs_fill_extrusion_pattern_instanced,
				&programs_fill_extrusion_pattern_instanced_buffer,
				buffers,
			)
		}
		return roof_program, wall_program
	}
	roof_program = choose(&programs_fill_extrusion, &programs_fill_extrusion_buffer, buffers)
	if walls == .Quads {
		wall_program = choose(&programs_fill_extrusion_wall, &programs_fill_extrusion_wall_buffer, buffers)
	} else {
		wall_program = choose(&programs_fill_extrusion_instanced, &programs_fill_extrusion_instanced_buffer, buffers)
	}
	return roof_program, wall_program
}

// What picks the shaders of a tile's roofs and walls. The keys the layer
// compiles ahead (`mln_engine.Layer_Type.shaders`), from its values, and the
// keys of a tile's draws, from the tile's bucket, both come from one of these: a
// draw's key is one compiled ahead wherever the layer's values say what
// the bucket holds.
@(private = "file")
Extrusion_Shaders :: struct {
	// Whether the rows of paint hold one stop per field.
	source_only:    bool,
	// Whether the layer has a pattern, which draws over the colors.
	has_pattern:    bool,
	// How the walls draw.
	walls:          Walls,
	// Whether a roof of the tile isn't flat.
	pitched:        bool,
	// Whether the draws read the color by elevation.
	by_elevation:   bool,
	// Whether the walls darken near the ground.
	wall_occlusion: bool,
	// Whether the draws sample the frame's shadow map.
	shadows:        bool,
	// Whether the draws write only depth, of walls in one mesh with the roofs.
	depth_only:     bool,
	projection:     mln_gfx.Projection_Variant,
}

// The keys of the roofs' shader and of the walls', of the variants
// that read `uniforms`, the layer's constant paint properties, from
// uniforms. `walls` is nil where one shader draws both. Free each with
// `mln_gfx.shader_key_destroy`, or hand it on.
@(private = "file", require_results)
extrusion_shaders_keys :: proc(
	self: Extrusion_Shaders,
	res: ^mln_engine.Resources,
	uniforms: mln_engine.Uniforms,
) -> (
	roofs: mln_gfx.Shader_Key,
	walls: Maybe(mln_gfx.Shader_Key),
) {
	key_of :: proc(
		self: Extrusion_Shaders,
		res: ^mln_engine.Resources,
		uniforms: mln_engine.Uniforms,
		program: ^mln_gfx.Program,
		wall_occlusion: bool,
	) -> mln_gfx.Shader_Key {
		key := rows_shader(mln_engine.resources_shader_key(res, program, uniforms, self.projection), self.source_only)
		if self.pitched {
			key = mln_gfx.shader_key_with_define(key, PITCHED_ROOFS)
		}
		if self.by_elevation {
			key = mln_gfx.shader_key_with_define(key, ELEVATION_COLOR)
		}
		if wall_occlusion {
			key = mln_gfx.shader_key_with_define(key, WALL_OCCLUSION)
		}
		if self.shadows {
			key = mln_gfx.shader_key_with_define(key, SHADOWS)
		}
		if self.depth_only {
			key = mln_gfx.shader_key_with_define(key, DEPTH_ONLY)
		}
		return key
	}

	uniforms := uniforms
	if !self.pitched {
		// Only roofs that aren't flat have a height of their own.
		mln_engine.uniforms_insert(&uniforms, "roof_height")
	}
	if self.depth_only {
		// The variant reads no color, so it needs no rows for one.
		mln_engine.uniforms_insert(&uniforms, "color")
		mln_engine.uniforms_insert(&uniforms, "roof_color")
	}
	buffers := res.context_.caps.binds_vertex_buffers
	roof_program, wall_program := extrusion_programs(self.has_pattern, self.walls, buffers)
	if wall_program == nil {
		return key_of(self, res, uniforms, roof_program, self.wall_occlusion), nil
	}
	roofs = key_of(self, res, uniforms, roof_program, false)
	walls = key_of(self, res, uniforms, wall_program, self.wall_occlusion)
	return roofs, walls
}

// What picks the shaders of the draws of `self` that write only depth.
@(private = "file", require_results)
extrusion_shaders_of_depth :: proc(self: Extrusion_Shaders) -> Extrusion_Shaders {
	depth := self
	depth.shadows = false
	depth.by_elevation = false
	// Pulled draws index the same height records in every pass, which wall
	// occlusion makes pairs.
	stands := mln_gfx.projection_variant_stands(self.projection)
	depth.wall_occlusion = self.wall_occlusion && self.walls == .Unified_Pulled && stands
	depth.depth_only = walls_are_unified(self.walls)
	return depth
}

// The keys of the shaders of the ground's occlusion in `projection`, which
// read `uniforms`, the layer's constant paint properties, from uniforms, and
// rows of paint that hold one stop per field if `source_only`:
// of the draw into the layer's target, and of the draw that resolves the
// target onto the frame or a drape. Free each with
// `mln_gfx.shader_key_destroy`, or hand it on.
@(private = "file", require_results)
ground_occlusion_keys :: proc(
	res: ^mln_engine.Resources,
	uniforms: mln_engine.Uniforms,
	source_only: bool,
	projection: mln_gfx.Projection_Variant,
) -> (
	occluded, resolve: mln_gfx.Shader_Key,
) {
	program := &programs_fill_extrusion_ground_occlusion
	if res.context_.caps.binds_vertex_buffers {
		program = &programs_fill_extrusion_ground_occlusion_buffer
	}
	occluded = rows_shader(mln_engine.resources_shader_key(res, program, uniforms, projection), source_only)
	resolve = mln_gfx.shader_key_with_define(mln_gfx.shader_key_clone(&occluded), OCCLUSION_RESOLVE)
	return occluded, resolve
}

// The attribute `name`, read as `format` at `offset`.
//
// Contextless, since the initializers of this file's attribute tables call it.
@(private = "file", require_results)
attribute :: proc "contextless" (
	name: string,
	format: mln_gfx.Attribute_Data_Type,
	offset: int,
) -> mln_engine.Vertex_Attribute {
	return {name = name, format = format, offset = u32(offset)}
}

// Where a wall vertex (`Fill_Extrusion_Wall_Vertex`) has its corner, its
// outline vertex's position and that vertex's `a2`.
@(private = "file")
WALL_VERTEX_CORNER :: int(offset_of(Fill_Extrusion_Wall_Vertex, corner))
@(private = "file")
WALL_VERTEX_POS :: int(offset_of(Fill_Extrusion_Wall_Vertex, vertex))
@(private = "file")
WALL_VERTEX_DECIMALS_ED :: WALL_VERTEX_POS + int(offset_of(Fill_Extrusion_Layout_Vertex, a2))

// The attributes that `read_wall_quads` reads. Not written after start.
@(private = "file")
wall_quad_attributes := [?]mln_engine.Vertex_Attribute {
	attribute("pos", .Short2, WALL_VERTEX_CORNER),
	attribute("outline_pos", .Short2, WALL_VERTEX_POS),
	attribute("decimals_ed", .U_Short2, WALL_VERTEX_DECIMALS_ED),
}
// Those of the quads with their features' rows. Not written after start.
@(private = "file")
wall_row_quad_attributes := [?]mln_engine.Vertex_Attribute {
	attribute("pos", .Short2, WALL_VERTEX_CORNER),
	attribute("outline_pos", .Short2, WALL_VERTEX_POS),
	attribute("decimals_ed", .U_Short2, WALL_VERTEX_DECIMALS_ED),
	attribute("feature", .U_Int, int(offset_of(Wall_Row_Vertex, vertex) + offset_of(Extrusion_Row_Vertex, feature))),
}
// Not written after start.
@(private = "file")
wall_quad_next_attributes := [?]mln_engine.Vertex_Attribute {
	attribute("next_outline_pos", .Short2, WALL_VERTEX_POS),
	attribute("next_decimals_ed", .U_Short2, WALL_VERTEX_DECIMALS_ED),
}

// Reads each wall vertex's corner and its wall's outline vertex from
// `quads` (`wall_quad_vertices`), and the next outline vertex from the same
// buffer four vertices further on. Quads that are `indexed` have their
// features' rows too (`wall_quad_row_vertices`). Free each with
// `mln_engine.vertex_binding_destroy`, or hand it on.
@(private = "file", require_results)
read_wall_quads :: proc(quads: ^mln_engine.Vertex_Buffer, indexed: bool) -> [2]mln_engine.Vertex_Binding {
	stride := u32(size_of(Wall_Row_Vertex) if indexed else size_of(Fill_Extrusion_Wall_Vertex))
	attributes := wall_row_quad_attributes[:] if indexed else wall_quad_attributes[:]
	next := mln_engine.vertex_binding_make(quads, stride, wall_quad_next_attributes[:])
	return {mln_engine.vertex_binding_make(quads, stride, attributes), mln_engine.vertex_binding_starting_at(next, 4)}
}

// The attributes that `read_wall_instances` reads. Not written after start.
@(private = "file")
wall_instance_corner_attributes := [?]mln_engine.Vertex_Attribute{attribute("pos", .Short2, 0)}
// Not written after start.
@(private = "file")
wall_instance_outline_attributes := [?]mln_engine.Vertex_Attribute {
	attribute("outline_pos", .Short2, 0),
	attribute("decimals_ed", .U_Short2, 4),
}
// Those of the vertices with their features' rows. Not written after start.
@(private = "file")
wall_row_instance_outline_attributes := [?]mln_engine.Vertex_Attribute {
	attribute("outline_pos", .Short2, 0),
	attribute("decimals_ed", .U_Short2, 4),
	attribute("feature", .U_Int, int(offset_of(Extrusion_Row_Vertex, feature))),
}
// Not written after start.
@(private = "file")
wall_instance_next_attributes := [?]mln_engine.Vertex_Attribute {
	attribute("next_outline_pos", .Short2, 0),
	attribute("next_decimals_ed", .U_Short2, 4),
}

// Reads each vertex's corner of the static quad from `corners`, and each
// instance's vertex and the next one from `vertices`, the bucket's, with their
// features' rows where they are `indexed`: the
// bindings of the vertices, then of the instances. Free each with
// `mln_engine.vertex_binding_destroy`, or hand it on.
@(private = "file", require_results)
read_wall_instances :: proc(
	corners: ^mln_engine.Vertex_Buffer,
	vertices: ^mln_engine.Vertex_Buffer,
	indexed: bool,
) -> (
	corner: mln_engine.Vertex_Binding,
	outline: [2]mln_engine.Vertex_Binding,
) {
	static_stride := u32(size_of(Fill_Extrusion_Static_Vertex))
	stride := u32(size_of(Extrusion_Row_Vertex) if indexed else size_of(Fill_Extrusion_Layout_Vertex))
	attributes := wall_row_instance_outline_attributes[:] if indexed else wall_instance_outline_attributes[:]
	// An instance's outline vertex, then the next one.
	next := mln_engine.vertex_binding_make(vertices, stride, wall_instance_next_attributes[:])
	corner = mln_engine.vertex_binding_make(corners, static_stride, wall_instance_corner_attributes[:])
	outline = {
		mln_engine.vertex_binding_make(vertices, stride, attributes),
		mln_engine.vertex_binding_starting_at(next, 1),
	}
	return corner, outline
}

// Free it with `destroy_bindings`, or hand it on.
@(private = "file", require_results)
clone_bindings :: proc(bindings: []mln_engine.Vertex_Binding) -> [dynamic]mln_engine.Vertex_Binding {
	cloned := make([dynamic]mln_engine.Vertex_Binding, 0, len(bindings))
	for &binding in bindings {
		append(&cloned, mln_engine.vertex_binding_clone(&binding))
	}
	return cloned
}

// Leaves the zero value.
@(private = "file")
destroy_bindings :: proc(bindings: ^[dynamic]mln_engine.Vertex_Binding) {
	support.destroy_all(bindings[:], mln_engine.vertex_binding_destroy)
	delete(bindings^)
	bindings^ = {}
}

// Free it with `mln_engine.vertex_binding_destroy`, or hand it on.
@(private = "file", require_results)
bind_roofs :: proc(roofs: ^mln_engine.Vertex_Buffer) -> mln_engine.Vertex_Binding {
	return mln_engine.vertex_binding_of(Fill_Extrusion_Roof_Vertex, roofs, fill_extrusion_roof_vertex_attributes[:])
}

// The textures a draw binds: those of its pattern's atlases, its bucket's
// colors by elevation, and the frame's shadow map. Each may be nil.
// Stack-built; its pointers are borrowed: valid until the tile's draws are
// built.
@(private = "file")
Draw_Textures :: struct {
	atlases:          ^Atlas_Binding,
	elevation_colors: ^mln_engine.Texture,
	shadow_map:       ^mln_engine.Texture,
}

// A draw of `geometry` with `shader`, in color with `color_mode` or, without
// one, into depth only, which binds `textures`: of the atlases, those it was
// made with and again before each frame draws it. Borrows every argument, and
// keeps clones. Free it with `extrusion_draw_destroy`.
@(private = "file", require_results)
extrusion_draw :: proc(
	res: ^mln_engine.Resources,
	shader: ^mln_gfx.Shader_Key,
	walls: bool,
	color_mode: Maybe(mln_gfx.Color_Mode),
	cull_face_mode: mln_gfx.Cull_Face_Mode,
	clip: bool,
	geometry: ^Shared_Geometry,
	textures: Draw_Textures,
) -> Extrusion_Draw {
	bind :: proc(textures: ^mln_engine.Textures, slot: mln_gfx.Texture_Slot, texture: ^mln_engine.Texture) {
		bound := &textures[slot]
		if replaced, ok := &bound.?; ok {
			mln_engine.store_shared_destroy(replaced)
		}
		bound^ = mln_engine.store_shared_clone(texture)
	}

	atlases := textures.atlases
	bound: mln_engine.Textures
	if atlases != nil {
		bound = atlas_binding_textures(atlases, shader)
	}
	if textures.elevation_colors != nil {
		bind(&bound, ELEVATION_COLORS_SLOT, textures.elevation_colors)
	}
	if textures.shadow_map != nil {
		bind(&bound, SHADOW_MAP_SLOT, textures.shadow_map)
	}
	instances: Maybe([dynamic]mln_engine.Vertex_Binding)
	if geometry.instances != nil {
		instances = clone_bindings(geometry.instances)
	}
	mesh := mln_engine.resources_mesh(
		res,
		{
			shader = mln_gfx.shader_key_clone(shader),
			color_mode = color_mode.? or_else {},
			cull_face_mode = cull_face_mode,
			mode = geometry.mode,
			vertices = clone_bindings(geometry.vertices),
			vertex_count = 0 if len(geometry.ranges) == 0 else geometry.vertex_count,
			instances = instances,
			indexes = mln_engine.store_shared_clone(geometry.indexes),
			ranges = slice.clone_to_dynamic(geometry.ranges),
			textures = bound,
		},
	)
	draw_ := Extrusion_Draw {
		mesh     = mesh,
		priority = i64(color_mode != nil),
		walls    = walls,
		clip     = clip,
	}
	if atlases != nil {
		draw_.atlases = atlas_binding_clone(atlases)
	}
	return draw_
}

// Make it with `render_fill_extrusion_layer_make`; free it with
// `render_fill_extrusion_layer_destroy`.
@(private)
Render_Fill_Extrusion_Layer :: struct {
	// The wall quad (`fill_extrusion_vertices`) of the instanced walls.
	static_data_vertices: Maybe(mln_engine.Vertex_Buffer), // Owned.
	// The triangle strip of the wall quad, which the instanced walls draw.
	strip_indices:        Maybe(mln_engine.Index_Buffer), // Owned.
	// The target the ground's occlusion draws into, while the layer
	// darkens the ground.
	occlusion_target:     Maybe(Occlusion_Target), // Owned.
}

@(private = "file")
render_fill_extrusion_layer_destroy :: proc(self: ^Render_Fill_Extrusion_Layer) {
	if vertices, ok := &self.static_data_vertices.?; ok {
		mln_engine.vertex_buffer_destroy(vertices)
	}
	if indexes, ok := &self.strip_indices.?; ok {
		mln_engine.store_shared_destroy(indexes)
	}
	if target, ok := &self.occlusion_target.?; ok {
		occlusion_target_destroy(target)
	}
	self^ = {}
}

// The opacity every extrusion of the layer draws at: a constant
// `fill-extrusion-opacity`, or 1 where each extrusion has its own, which
// its draws then apply.
@(private = "file", require_results)
opacity :: proc(evaluated: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion)) -> f32 {
	return mln_style.evaluated_constant_or(&evaluated.paint.fill_extrusion_opacity, 1.0)
}

// Whether the layer may draw translucent surfaces: its opacity is below 1
// or each extrusion has its own.
@(private = "file", require_results)
translucent :: proc(evaluated: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion)) -> bool {
	return opacity(evaluated) < 1.0 || !mln_style.evaluated_is_constant(&evaluated.paint.fill_extrusion_opacity)
}

// Whether the layer of the values `evaluated`, with or without a pattern,
// covers what is behind its surfaces: at full opacity, whatever the alpha
// of its colors, which its shaders leave out, and without a pattern, whose
// images may be transparent.
@(private = "file", require_results)
opaque :: proc(evaluated: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion), has_pattern: bool) -> bool {
	return !translucent(evaluated) && !has_pattern
}

// How an extrusion's draw in color blends: an opaque one replaces what is
// behind it, which its alpha of 1 makes the same as blending it.
@(private = "file", require_results)
extrusion_color_mode :: proc(opaque: bool) -> mln_gfx.Color_Mode {
	return mln_gfx.COLOR_MODE_UNBLENDED if opaque else mln_gfx.COLOR_MODE_ALPHA_BLENDED
}

@(private = "file")
Input :: mln_engine.Features(
	Pattern_Layout(Fill_Extrusion_Layout_Spec),
	mln_style.Fill_Extrusion,
	Fill_Extrusion_Bucket,
)

// The type of `render_fill_extrusion_layer_type`.
@(private = "file")
Render_Fill_Extrusion_Layer_Table :: mln_engine.Layer_Type(
	Render_Fill_Extrusion_Layer,
	mln_style.Fill_Extrusion,
	Input,
	Extrusion_Tile,
)

// The fill extrusion layer type. Not written after start.
@(private)
render_fill_extrusion_layer_type := Render_Fill_Extrusion_Layer_Table {
	style        = &mln_style.fill_extrusion_style_layer_type,
	layout       = &fill_extrusion_pattern_layout_type,
	TERRAIN      = mln_engine.Render_Layer_Ground_Depth.None,
	VOLUME       = true,
	RETAIN_DRAWS = true,
	crossfades   = render_fill_extrusion_layer_crossfades,
	new          = render_fill_extrusion_layer_make,
	evaluate     = render_fill_extrusion_layer_evaluate,
	shaders      = render_fill_extrusion_layer_shaders,
	keeps        = render_fill_extrusion_layer_keeps,
	tile         = render_fill_extrusion_layer_tile,
	prepare      = render_fill_extrusion_layer_prepare,
	query_radius = render_fill_extrusion_layer_query_radius,
	hit          = render_fill_extrusion_layer_hit,
	destroy      = render_fill_extrusion_layer_destroy,
	destroy_tile = extrusion_tile_destroy,
}

@(private = "file")
render_fill_extrusion_layer_crossfades :: proc(values: ^mln_engine.Layer_Values(mln_style.Fill_Extrusion)) -> bool {
	pattern := &values.transitioning.fill_extrusion_pattern
	return(
		!mln_style.transitioning_value_is_undefined(pattern) ||
		mln_style.transitioning_value_has_transition(pattern) \
	)
}

@(private = "file")
render_fill_extrusion_layer_query_radius :: proc(
	data: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
) -> f32 {
	translate := mln_style.evaluated_uniform(&layer.paint.fill_extrusion_translate)
	return linalg.length(translate)
}

@(private = "file")
render_fill_extrusion_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Fill_Extrusion),
	allocator: runtime.Allocator,
) -> Render_Fill_Extrusion_Layer {
	return {}
}

// A tile's draws are built for what the layer's ambient occlusion
// darkens and for whether the layer draws opaque or into depth first.
@(private = "file")
render_fill_extrusion_layer_keeps :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Fill_Extrusion),
	tile: ^Extrusion_Tile,
) -> bool {
	occludes := occludes_of(cx.values.evaluated, tile.stands)
	if tile.occludes != occludes {
		return false
	}
	if mln_engine.layer_frame_is_drape(cx.frame) {
		return true
	}
	has_pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.fill_extrusion_pattern)
	return tile.opaque == opaque(cx.values.evaluated, has_pattern)
}

// The layer may draw in the opaque pass where it is opaque
// (`opaque`). Its 3D draws there come before the 2D layers under it,
// which their depth hides behind its surfaces as drawing over them did.
// One that darkens the ground draws onto it: over terrain, in the
// drapes.
@(private = "file")
render_fill_extrusion_layer_evaluate :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Fill_Extrusion),
) -> mln_engine.Evaluation {
	evaluated := cx.evaluated
	has_pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.fill_extrusion_pattern)
	if opacity(evaluated) <= 0.0 {
		return mln_engine.EVALUATION_NONE
	}
	evaluation := mln_engine.EVALUATION_OPAQUE if opaque(evaluated, has_pattern) else mln_engine.EVALUATION_TRANSLUCENT
	paint := &evaluated.paint
	base_const, has_base := mln_style.evaluated_constant(&paint.fill_extrusion_base)
	height_const, has_height := mln_style.evaluated_constant(&paint.fill_extrusion_height)
	min_elevation := base_const if has_base && base_const < 0.0 else 0.0
	max_elevation := f32(0.0)
	if has_height {
		max_elevation = support.max_num(max_elevation, height_const)
	}
	if has_base {
		max_elevation = support.max_num(max_elevation, base_const)
	}
	evaluation.min_elevation = min_elevation
	evaluation.max_elevation = max_elevation
	evaluation.min_elevation_from_buckets = !has_base
	evaluation.casts_shadow = true
	if !occlusion_darkens_ground(occlusion_of(evaluated)) {
		return evaluation
	}
	// Over terrain, the ground's occlusion draws in the drapes: the
	// quads of the walls, each as far from its tile's place as the
	// layer's translation, with the base, height and opacity of its
	// extrusion.
	translated := mln_style.evaluated_uniform(&paint.fill_extrusion_translate) != {0.0, 0.0}
	by_zoom :=
		mln_style.evaluated_dependencies(&paint.fill_extrusion_base) |
		mln_style.evaluated_dependencies(&paint.fill_extrusion_height) |
		mln_style.evaluated_dependencies(&paint.fill_extrusion_opacity)
	evaluation.draws_on_ground = true
	evaluation.drapes_by_bearing =
		translated && mln_style.evaluated_uniform(&paint.fill_extrusion_translate_anchor) == .Viewport
	evaluation.drapes_by_zoom = translated || .Zoom in by_zoom
	return evaluation
}

// The roofs' shader and the walls', or the one of both, of the variant that
// reads the constant paint values from uniforms, by elevation where the color
// reads it, and that darkens the walls where the layer does, and the ground
// occlusion's where the layer darkens the ground. Also those of the passes that
// draw only depth, where the layer has them and they differ.
@(private = "file")
render_fill_extrusion_layer_shaders :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	cx: ^mln_engine.Shaders_Cx(mln_style.Fill_Extrusion),
) {
	has_pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.fill_extrusion_pattern)
	uniforms := fill_extrusion_binders_uniforms(&cx.values.evaluated.paint)
	source_only := fill_extrusion_binders_source_rows_for(&cx.values.evaluated.paint)
	stands := mln_gfx.projection_variant_stands(cx.projection)
	occludes := occludes_of(cx.values.evaluated, stands)
	// A pattern draws over the color.
	by_elevation := !has_pattern && reads_elevation(&cx.values.evaluated.paint.fill_extrusion_color)
	depth_pass := translucent(cx.values.evaluated) || has_pattern
	variants := roof_variants(cx.values)
	for pitched in roof_variants_next(&variants) {
		walls := walls_of(&cx.res, has_pattern, pitched, false)
		shaders := Extrusion_Shaders {
			source_only    = source_only,
			has_pattern    = has_pattern,
			walls          = walls,
			pitched        = pitched,
			by_elevation   = by_elevation,
			wall_occlusion = occludes.walls,
			shadows        = cx.env.shadows,
			projection     = cx.projection,
		}
		add_extrusion_shaders(cx, shaders, uniforms)
		if cx.env.shadows || (depth_pass if walls_are_unified(walls) else by_elevation) {
			add_extrusion_shaders(cx, extrusion_shaders_of_depth(shaders), uniforms)
		}
	}
	// The ground's occlusion draws in the frame's projection, or over
	// terrain in a drape's.
	drapes := stands && occlusion_darkens_ground(occlusion_of(cx.values.evaluated))
	if occludes.ground || drapes {
		projection := mln_gfx.Projection_Variant.Mercator if drapes else cx.projection
		occluded, resolve := ground_occlusion_keys(&cx.res, uniforms, source_only, projection)
		shaders_cx_add_with_partial(cx, occluded)
		shaders_cx_add_with_partial(cx, resolve)
	}
}

// Adds the keys that `shaders` picks, and their variants for a tile that draws
// in part.
@(private = "file")
add_extrusion_shaders :: proc(
	cx: ^mln_engine.Shaders_Cx(mln_style.Fill_Extrusion),
	shaders: Extrusion_Shaders,
	uniforms: mln_engine.Uniforms,
) {
	roofs, walls := extrusion_shaders_keys(shaders, &cx.res, uniforms)
	shaders_cx_add_with_partial(cx, roofs)
	if key, ok := walls.?; ok {
		shaders_cx_add_with_partial(cx, key)
	}
}

// Adds `key`, whose ownership it takes, and its variant for a tile that draws in part, which
// a view needs once it pans onto tiles that haven't loaded.
@(private = "file")
shaders_cx_add_with_partial :: proc(cx: ^mln_engine.Shaders_Cx(mln_style.Fill_Extrusion), key: mln_gfx.Shader_Key) {
	key := key
	partial := mln_gfx.shader_key_with_define(mln_gfx.shader_key_clone(&key), PARTIAL_TILE)
	mln_engine.shaders_cx_add(cx, key)
	mln_engine.shaders_cx_add(cx, partial)
}

// The draws of a tile's roofs and walls. Takes ownership of `previous`, which
// it destroys.
@(private = "file")
render_fill_extrusion_layer_tile :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Fill_Extrusion),
	tile: mln_engine.Frame_Tile(Input),
	data: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	previous: Maybe(Extrusion_Tile),
) -> Maybe(Extrusion_Tile) {
	previous := previous
	defer if dropped, ok := &previous.?; ok {
		extrusion_tile_destroy(dropped)
	}
	render_data, shown := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS)
	if !shown {
		return nil
	}
	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	binders := mln_engine.layer_binders_get(&render_data.bucket.paint_property_binders, layer_id)
	if binders == nil {
		return nil
	}
	has_pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.fill_extrusion_pattern)
	layer := cx.values.evaluated
	occludes := occludes_of(layer, mln_gfx.projection_variant_stands(cx.base.projection_variant))
	shadow := cx.frame.shadow
	return render_fill_extrusion_layer_build_tile(
		self,
		&cx.res,
		render_data,
		binders,
		layer,
		cx.base.projection_variant,
		has_pattern,
		occludes,
		&shadow.map_ if shadow != nil else nil,
	)
}

// Pushes the frame's draws of the layer, those of each of its tiles:
// in the map's frame its extrusions and, on a flat map, the ground's
// occlusion; in a drape the ground's occlusion alone.
@(private = "file")
render_fill_extrusion_layer_prepare :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Fill_Extrusion, Extrusion_Tile),
	render_tiles: []mln_engine.Frame_Tile(Input),
	out: ^mln_engine.Draws,
) {
	has_pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.fill_extrusion_pattern)
	layer := cx.values.evaluated
	layer_opacity := opacity(layer)
	projection_variant := cx.base.projection_variant
	stands := mln_gfx.projection_variant_stands(projection_variant)
	occludes := occludes_of(layer, stands)
	layer_opaque := opaque(layer, has_pattern)

	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	cull_face_mode := mln_gfx.CULL_FACE_MODE_BACK_CCW
	// Over terrain, the extrusions stand on the frame's ground.
	ground := cx.frame.ground
	shadow := cx.frame.shadow
	occlusion := occlusion_of(layer)
	// The ground is the map's frame's where the layer doesn't stand on
	// terrain, and a drape's where it does.
	in_drape := mln_engine.layer_frame_is_drape(cx.frame)
	darkens := occlusion_darkens_ground(occlusion) && in_drape == stands
	target, has_target := render_fill_extrusion_layer_occlusion_target(self, &cx.res, cx.frame, occlusion, darkens)
	defer mln_engine.target_destroy(&target)
	// Whether a tile draws into the target, which a frame without such
	// a draw leaves alone.
	occluded := false
	cast_shadow := false
	for tile in render_tiles {
		tile_id := mln_engine.frame_tile_draw_id(tile)
		render_data := mln_engine.frame_tile_data_for_pass(tile, RENDER_PASS) or_continue
		bucket := render_data.bucket
		binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer_id)
		if binders == nil {
			continue
		}
		changes, cached := mln_engine.tile_map_take_changes(cx.tiles, mln_engine.frame_tile_id(tile)) or_continue
		res := &cx.res
		if !in_drape && cached.has_shadows != (shadow != nil) {
			built := render_fill_extrusion_layer_build_tile(
				self,
				res,
				render_data,
				binders,
				layer,
				projection_variant,
				has_pattern,
				occludes,
				&shadow.map_ if shadow != nil else nil,
			)
			extrusion_tile_destroy(cached)
			cached^ = built
		} else if changes.paint {
			if rows, ok := &cached.rows.?; ok {
				mln_engine.feature_rows_update(rows, res, &binders.interleaved_vertex_buffer)
			}
		}
		if ground != nil {
			extrusion_tile_stand(cached, res, ground, mln_engine.overscaled_tile_id_to_unwrapped(tile_id), bucket)
		}
		ground_occlusion: Maybe(Extrusion_Tile_Uniforms_Make_Ground_Occlusion)
		if has_target {
			radius := occlusion.ground_radius
			reach := f64(radius) * bucket.units_per_meter
			ground_occlusion = Extrusion_Tile_Uniforms_Make_Ground_Occlusion {
				occlusion.ground_intensity,
				{radius, f32(reach)},
			}
		}
		uniforms := extrusion_tile_uniforms_make(
			layer,
			tile_id,
			render_data,
			binders,
			cached.row_layout,
			cached.vertex_count,
			ground_occlusion,
			has_pattern,
			!in_drape,
			cx.frame,
		)
		if !in_drape && shadow != nil {
			shadow_map := &shadow.map_
			shadow_map_id := shadow_map.holder.id
			if cached.shadow_map_id != shadow_map_id {
				for &draw_ in cached.draws {
					if draw_.priority == 1 {
						mln_engine.objects_mesh_set_texture(&draw_.mesh, res, SHADOW_MAP_SLOT, shadow_map)
					}
				}
				cached.shadow_map_id = shadow_map_id
			}
		}
		mask := &tile.tile.mask
		clip := !mln_engine.tile_mask_is_whole(mask)
		clips := tile_clips_of(mask)
		shadow_only := mln_engine.frame_tile_shadow_only(tile)
		// A drape holds the ground, not what stands on it.
		if !in_drape && !shadow_only {
			for &draw_ in cached.draws {
				mln_engine.objects_mesh_set_shader_define(&draw_.mesh, res, PARTIAL_TILE, clip)
				mln_engine.objects_mesh_set_cull_face_mode(&draw_.mesh, res, cull_face_mode)
				frame_draw := mln_engine.Draw {
					// By priority, then every tile's roofs before their walls,
					// so that the shader changes once, and then in the order
					// the meshes were made: a mesh's seq stays far below 2^54.
					order = (draw_.priority << 56) +
					(i64(draw_.walls) << 54) +
					mln_engine.objects_mesh_seq(&draw_.mesh),
					opaque = layer_opaque,
					depth = mln_engine.Depth_Volume{mask = .Read_Write},
					clip = draw_.clip,
				}
				// Tiles sharing a wall round its depth differently. Set back
				// the depth pass so the first copy draws the entire pattern
				// and stencil keeps later copies from mixing into it in bands.
				setback := mln_engine.SCENE_DEPTH_SETBACK if draw_.priority == 0 else 0.0
				projection := extrusion_tile_uniforms_projection(&uniforms, setback, cx.frame)
				if atlases, ok := &draw_.atlases.?; ok {
					atlas_binding_bind(atlases, &draw_.mesh, res, cx.frame)
				}
				push_extrusion_draw(
					&out.main,
					&draw_.mesh,
					tile_id,
					&projection,
					frame_draw,
					&uniforms,
					clips,
					has_pattern,
					res,
				)
			}
		}
		if !in_drape && shadow != nil && !mln_engine.tile_mask_is_empty(mask) {
			bounds := bucket.position_bounds
			caster_proj, cascades := mln_engine.frame_shadow_bounded_caster(
				shadow,
				mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
				uniforms.transform,
				bounds[0],
				bounds[1],
			)
			casters := cached.shadow_casters[:] if cascades != {} else nil
			for &caster in casters {
				mln_engine.objects_mesh_set_shader_define(&caster.mesh, res, PARTIAL_TILE, clip)
				if atlases, ok := &caster.atlases.?; ok {
					atlas_binding_bind(atlases, &caster.mesh, res, cx.frame)
				}
				caster_draw := mln_engine.Draw {
					order = (i64(caster.walls) << 54) + mln_engine.objects_mesh_seq(&caster.mesh),
					opaque = true,
					depth = mln_engine.Depth_Volume{mask = .Read_Write},
					clip = false,
				}
				push_extrusion_draw(
					mln_engine.draws_shadow(out),
					&caster.mesh,
					tile_id,
					&caster_proj,
					caster_draw,
					&uniforms,
					clips,
					has_pattern,
					res,
					cascades,
				)
				cast_shadow = true
			}
		}

		if shadow_only {
			continue
		}
		if !has_target {
			// The drapes' draws stay through the map's frame.
			if !occlusion_darkens_ground(occlusion) {
				if dropped, ok := &cached.ground.?; ok {
					ground_occlusion_destroy(dropped)
				}
				cached.ground = nil
			}
			continue
		}
		if kept, ok := &cached.ground.?; !ok || !mln_engine.target_equal(&kept.target, &target) {
			corners, strip := render_fill_extrusion_layer_static_quad(self, res)
			rows, _ := &cached.rows.?
			geometry := Ground_Geometry {
				corners            = corners,
				strip              = strip,
				// A drape is flat.
				projection_variant = .Mercator if in_drape else projection_variant,
				rows               = rows,
			}
			draws := ground_geometry_draws(&geometry, res, &target, render_data, binders, &layer.paint)
			if ok {
				ground_occlusion_destroy(kept)
			}
			cached.ground = draws
		}
		tile_ground := (&cached.ground.?) or_continue
		mln_engine.objects_mesh_set_shader_define(&tile_ground.occluded, res, PARTIAL_TILE, clip)
		mln_engine.objects_mesh_set_shader_define(&tile_ground.resolve, res, PARTIAL_TILE, clip)
		into_target := mln_engine.DRAW_DEFAULT
		into_target.depth = mln_engine.Depth_Off{}
		// The quads lie in the ground's plane, as the roof of an
		// extrusion without a height does: nearer by the setback, they
		// draw over it as over the ground. A drape has that plane alone.
		setback := 0.0 if in_drape else -mln_engine.SCENE_DEPTH_SETBACK
		projection := extrusion_tile_uniforms_projection(&uniforms, setback, cx.frame)
		onto_frame := mln_engine.Draw {
			order = (GROUND_OCCLUSION_PRIORITY << 56) + mln_engine.objects_mesh_seq(&tile_ground.resolve),
			depth = mln_engine.Depth_Volume{mask = .Read_Only},
			clip = true,
		}
		layouts := []^mln_gfx.Block{&fill_extrusion_drawable_ubo_block}
		for part in clips {
			drawable := uniforms.drawable
			drawable.tile_part, drawable.tile_mask_0, drawable.tile_mask_1 = part.part, part.mask[0], part.mask[1]
			mln_engine.group_push_at(
				mln_engine.draws_target(out, &target),
				&tile_ground.occluded,
				tile_id,
				&uniforms.projection_zero,
				into_target,
				layouts,
				drawable,
			)
			mln_engine.group_push_at(
				&out.main,
				&tile_ground.resolve,
				tile_id,
				&projection,
				onto_frame,
				layouts,
				drawable,
			)
			occluded = true
		}
	}

	light, state := cx.frame.light, cx.frame.view
	props_ := render_fill_extrusion_layer_props(layer, light, state, layer_opacity, shadow)
	mln_engine.group_block(&out.main, &fill_extrusion_props_ubo_block, &props_)
	if cast_shadow {
		mln_engine.group_block(mln_engine.draws_shadow(out), &fill_extrusion_props_ubo_block, &props_)
	}
	if has_target && occluded {
		mln_engine.group_block(mln_engine.draws_target(out, &target), &fill_extrusion_props_ubo_block, &props_)
	}
}

@(private = "file")
render_fill_extrusion_layer_hit :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Fill_Extrusion),
	region: ^mln_engine.Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> mln_engine.Hit {
	// Without a fill extrusion layer, a build has no `hit`.
	when FEATURE_LAYER_FILL_EXTRUSION {
		evaluated := &values.evaluated.paint
		context_ := mln_style.Evaluation_Context {
			zoom          = mln_engine.view_zoom(region.view),
			feature       = feature,
			feature_state = feature_state,
		}
		base := f64(mln_style.evaluated_evaluate_shown(&evaluated.fill_extrusion_base, &context_))
		height := support.max_num(
			f64(mln_style.evaluated_evaluate_shown(&evaluated.fill_extrusion_height, &context_)),
			base,
		)
		roof_height := f64(mln_style.evaluated_evaluate_shown(&evaluated.fill_extrusion_roof_height, &context_))
		offset := mln_style.evaluated_uniform(&evaluated.fill_extrusion_translate) * region.pixels_to_tile_units
		if mln_style.evaluated_uniform(&evaluated.fill_extrusion_translate_anchor) == .Viewport {
			offset = glam.vec2_rotate(glam.vec2_from_angle(f32(mln_engine.view_bearing_rad(region.view))), offset)
		}
		// The roof as the tile's layout laid it out, at the tile's zoom.
		layout_context := mln_style.Evaluation_Context {
			zoom         = f64(region.tile_id.overscaled_z),
			feature      = feature,
			canonical    = &region.tile_id.canonical,
			world        = mln_engine.view_world(region.view),
			global_state = region.global_state,
		}
		evaluate :: proc(
			value: ^mln_style.Property_Value($T),
			context_: ^mln_style.Evaluation_Context,
			default: T,
		) -> T {
			switch &v in value {
			case mln_style.Property_Value_Undefined:
			case T:
				return v
			case mln_style.Property_Expression(T):
				return mln_style.property_expression_evaluate(&v, context_, default)
			}
			return default
		}
		layout := &values.style.layout
		roof := Roof_Style {
			shape       = evaluate(&layout.fill_extrusion_roof_shape, &layout_context, .Flat),
			direction   = evaluate(&layout.fill_extrusion_roof_direction, &layout_context, mln_style.NO_NUMBER),
			orientation = evaluate(&layout.fill_extrusion_roof_orientation, &layout_context, .Along),
			world       = mln_engine.view_world(region.view),
		}
		whole := roof_style_footprints(&roof, feature)
		footprints := whole if whole != nil else geometry
		extrusion := Extrusion {
			base        = base,
			height      = height,
			roof        = roof,
			roof_height = roof_height,
			offset      = offset,
		}
		return hit(region, footprints, &extrusion)
	} else {
		return mln_engine.Hit_Miss{}
	}
}

// What building the draws of a tile reads of the layer. Stack-built; its
// pointers are borrowed: valid until the tile's draws are built.
@(private = "file")
Tile_Builder :: struct {
	projection_variant: mln_gfx.Projection_Variant,
	// How the walls draw.
	walls:              Walls,
	// The static quad, and the indexes that instances of it draw; nil where
	// the walls don't draw as instances.
	static_vertices:    ^mln_engine.Vertex_Buffer,
	static_indices:     ^mln_engine.Index_Buffer,
	has_pattern:        bool,
	// Whether the layer draws into depth before it draws in color.
	depth_pass:         bool,
	// Whether the layer is opaque (the proc `opaque`), which doesn't draw into
	// depth first.
	opaque:             bool,
	// What the layer's ambient occlusion darkens.
	occludes:           Occludes,
	// The frame's shadow map when shadows are active; nil otherwise.
	shadow_map:         ^mln_engine.Texture,
}

// The vertices of `bucket` that its upload moved to `geometry`: those with their
// features' rows, or those without. A new handle: free it with
// `mln_engine.vertex_buffer_destroy`.
@(private = "file", require_results)
extrusion_vertices :: proc(
	geometry: ^mln_engine.Bucket_Geometry,
	bucket: ^Fill_Extrusion_Bucket,
) -> (
	vertices: mln_engine.Vertex_Buffer,
	ok: bool,
) {
	if !mln_engine.geometry_list_is_empty(&bucket.row_vertices) {
		return mln_engine.bucket_vertices(geometry, &bucket.row_vertices)
	}
	return mln_engine.bucket_vertices(geometry, &bucket.vertices)
}

// A tile without draws, which `tile_builder_build` fills in. Free it with
// `extrusion_tile_destroy`.
@(private = "file", require_results)
tile_builder_empty :: proc(self: ^Tile_Builder) -> Extrusion_Tile {
	tile := Extrusion_Tile {
		draws          = make([dynamic]Extrusion_Draw),
		shadow_casters = make([dynamic]Extrusion_Draw),
		has_shadows    = self.shadow_map != nil,
		opaque         = self.opaque,
		walls          = self.walls,
		occludes       = self.occludes,
		stands         = mln_gfx.projection_variant_stands(self.projection_variant),
	}
	if self.shadow_map != nil {
		tile.shadow_map_id = self.shadow_map.holder.id
	}
	return tile
}

// The draws of `tile`'s `bucket`, laid out with the layer's `evaluated`
// values: of its roofs and then of its walls, or of both in one mesh, each into
// depth, where the layer draws it, then in color. Free them with
// `extrusion_tile_destroy`.
@(private = "file", require_results)
tile_builder_build :: proc(
	self: ^Tile_Builder,
	res: ^mln_engine.Resources,
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	binders: ^Fill_Extrusion_Binders,
	evaluated: ^mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
) -> Extrusion_Tile {
	tile := tile_builder_empty(self)
	if walls_are_unified(self.walls) {
		tile_builder_build_unified(self, &tile, res, tile_bucket, binders, evaluated)
	} else {
		tile_builder_build_apart(self, &tile, res, tile_bucket, binders, evaluated)
	}
	return tile
}

// The draws of roofs and walls apart, into `tile`.
@(private = "file")
tile_builder_build_apart :: proc(
	self: ^Tile_Builder,
	tile: ^Extrusion_Tile,
	res: ^mln_engine.Resources,
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	binders: ^Fill_Extrusion_Binders,
	evaluated: ^mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
) {
	bucket, geometry := tile_bucket.bucket, &tile_bucket.contents.bucket_geometry
	indexed := !mln_engine.geometry_list_is_empty(&bucket.row_vertices)
	vertices, has_vertices := extrusion_vertices(geometry, bucket)
	defer mln_engine.vertex_buffer_destroy(&vertices)
	triangles, has_triangles := mln_engine.bucket_indexes(geometry, &bucket.triangles)
	defer mln_engine.store_shared_destroy(&triangles)
	if !has_vertices || !has_triangles {
		return
	}
	vertex_count := vertices.count
	// A wall from each vertex to the next, but from the last, which
	// ends a ring.
	walls := max(vertex_count - 1, 0)
	// The walls' own quads, which the bucket's upload made of its vertices if it
	// has a wall.
	quad_vertices: mln_engine.Vertex_Buffer
	has_quad_vertices: bool
	defer mln_engine.vertex_buffer_destroy(&quad_vertices)
	has_quads := self.walls == .Quads && len(bucket.wall_segments) != 0
	if has_quads {
		if indexed {
			quad_vertices, has_quad_vertices = mln_engine.derived_vertices(geometry, &bucket.row_vertices)
		} else {
			quad_vertices, has_quad_vertices = mln_engine.derived_vertices(geometry, &bucket.vertices)
		}
	}
	// Where each vertex is on its roof, in a bucket with roofs that
	// aren't flat: the roofs read it per vertex, the walls per instance,
	// or per vertex of their own quads.
	roofs: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&roofs)
	pitched := false
	if fill_extrusion_bucket_has_pitched_roofs(bucket) {
		roofs, pitched = mln_engine.bucket_vertices(geometry, &bucket.roofs)
	}
	wall_roofs: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&wall_roofs)
	has_wall_roofs := false
	if pitched && has_quads {
		wall_roofs, has_wall_roofs = mln_engine.derived_vertices(geometry, &bucket.roofs)
	} else if pitched && self.walls == .Instanced {
		wall_roofs, has_wall_roofs = mln_engine.vertex_buffer_clone(&roofs), true
	}

	uniforms := fill_extrusion_binders_row_uniforms(binders, evaluated)
	row_layout := fill_extrusion_binders_row_layout(binders, self.has_pattern) | u32(indexed) << 31
	roof_vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 2)
	defer destroy_bindings(&roof_vertices)
	wall_vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 4)
	defer destroy_bindings(&wall_vertices)
	wall_instances: [dynamic]mln_engine.Vertex_Binding
	defer destroy_bindings(&wall_instances)
	wall_vertex_count: int
	wall_ranges: [dynamic]mln_engine.Draw_Range
	defer delete(wall_ranges)
	// nil without a wall to draw.
	wall_indexes: ^mln_engine.Index_Buffer
	bucket_wall_indexes: mln_engine.Index_Buffer
	defer mln_engine.store_shared_destroy(&bucket_wall_indexes)
	if has_quads {
		has_indexes: bool
		bucket_wall_indexes, has_indexes = mln_engine.bucket_indexes(geometry, &bucket.wall_indices)
		if has_indexes {
			wall_indexes = &bucket_wall_indexes
		}
		wall_ranges = make([dynamic]mln_engine.Draw_Range, 0, len(bucket.wall_segments))
		for &segment in bucket.wall_segments {
			append(&wall_ranges, segment_base_range(&segment))
		}
	}
	if self.walls == .Quads {
		if has_quad_vertices {
			bindings := read_wall_quads(&quad_vertices, indexed)
			append(&wall_vertices, ..bindings[:])
			// The last quad only ends a wall.
			wall_vertex_count = max(quad_vertices.count - 4, 0)
		}
		if has_wall_roofs {
			append(&wall_vertices, bind_roofs(&wall_roofs))
		}
	} else {
		corner, outline := read_wall_instances(self.static_vertices, &vertices, indexed)
		append(&wall_vertices, corner)
		wall_instances = make([dynamic]mln_engine.Vertex_Binding, 0, 3)
		append(&wall_instances, ..outline[:])
		if has_wall_roofs {
			append(&wall_instances, bind_roofs(&wall_roofs))
		}
		wall_vertex_count = self.static_vertices.count
		wall_indexes = self.static_indices
		segment := fill_extrusion_segment(walls)
		wall_ranges = make([dynamic]mln_engine.Draw_Range, 0, 1)
		append(&wall_ranges, segment_base_range(&segment))
	}

	// A pattern draws over the color, and a bucket laid out for a color
	// by elevation draws the layer's one color once it has one.
	by_elevation := !self.has_pattern && !mln_engine.uniforms_contains(&uniforms, "color")
	elevation_colors := fill_extrusion_color_binder_elevation(&binders.fill_extrusion_color) if by_elevation else nil
	has_shadows := self.shadow_map != nil
	shaders := Extrusion_Shaders {
		source_only    = fill_extrusion_binders_source_rows(binders),
		has_pattern    = self.has_pattern,
		walls          = self.walls,
		pitched        = pitched,
		by_elevation   = elevation_colors != nil,
		wall_occlusion = self.occludes.walls,
		shadows        = has_shadows,
		projection     = self.projection_variant,
	}
	shader, walls_key := extrusion_shaders_keys(shaders, res, uniforms)
	// The walls are apart here, so there is a key for them.
	wall_shader, _ := walls_key.?
	defer mln_gfx.shader_key_destroy(&shader)
	defer mln_gfx.shader_key_destroy(&wall_shader)
	depth_shader, depth_wall_shader: mln_gfx.Shader_Key
	defer mln_gfx.shader_key_destroy(&depth_shader)
	defer mln_gfx.shader_key_destroy(&depth_wall_shader)
	if has_shadows || elevation_colors != nil {
		depth_shader, walls_key = extrusion_shaders_keys(extrusion_shaders_of_depth(shaders), res, uniforms)
		depth_wall_shader, _ = walls_key.?
	} else {
		depth_shader = mln_gfx.shader_key_clone(&shader)
		depth_wall_shader = mln_gfx.shader_key_clone(&wall_shader)
	}
	elevation_texture: mln_engine.Texture
	defer mln_engine.store_shared_destroy(&elevation_texture)
	if elevation_colors != nil {
		elevation_texture = elevation_colors_texture(elevation_colors, res)
	}
	color := extrusion_color_mode(self.opaque)

	if indexed {
		row_attributes := extrusion_row_vertex_attributes[:]
		append(&roof_vertices, mln_engine.vertex_binding_of(Extrusion_Row_Vertex, &vertices, row_attributes))
	} else {
		layout_attributes := fill_extrusion_layout_vertex_attributes[:]
		append(
			&roof_vertices,
			mln_engine.vertex_binding_of(Fill_Extrusion_Layout_Vertex, &vertices, layout_attributes),
		)
	}
	if pitched {
		append(&roof_vertices, bind_roofs(&roofs))
	}

	atlas_binding: Atlas_Binding
	defer atlas_binding_destroy(&atlas_binding)
	atlases: ^Atlas_Binding
	// Without a fill extrusion layer, a build has no `atlas_binding_pattern`.
	when FEATURE_LAYER_FILL_EXTRUSION {
		if self.has_pattern {
			textures := &tile_bucket.contents.textures
			atlas_binding = atlas_binding_pattern(textures, IMAGE_SLOT, false)
			atlases = &atlas_binding
		}
	}
	color_textures := Draw_Textures {
		atlases          = atlases,
		elevation_colors = &elevation_texture if elevation_colors != nil else nil,
		shadow_map       = self.shadow_map,
	}
	depth_textures := Draw_Textures {
		atlases = atlases,
	}
	// The draws in color clip where the layer draws into depth first.
	clip := self.depth_pass
	back_cull := mln_gfx.CULL_FACE_MODE_BACK_CCW
	two_sided := mln_gfx.CULL_FACE_MODE_DISABLED
	roof_ranges := make([dynamic]mln_engine.Draw_Range, 0, len(bucket.triangle_segments))
	defer delete(roof_ranges)
	for &segment in bucket.triangle_segments {
		append(&roof_ranges, segment_base_range(&segment))
	}
	roof_mesh := Shared_Geometry {
		vertices     = roof_vertices[:],
		vertex_count = vertex_count,
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = &triangles,
		ranges       = roof_ranges[:],
	}
	if !mln_engine.geometry_list_is_empty(&bucket.triangles) && vertex_count > 0 {
		if self.depth_pass {
			append(
				&tile.draws,
				extrusion_draw(res, &depth_shader, false, nil, back_cull, false, &roof_mesh, depth_textures),
			)
		}
		append(&tile.draws, extrusion_draw(res, &shader, false, color, back_cull, clip, &roof_mesh, color_textures))
		if has_shadows {
			append(
				&tile.shadow_casters,
				extrusion_draw(res, &depth_shader, false, nil, two_sided, false, &roof_mesh, depth_textures),
			)
		}
	}
	walls_geometry := Shared_Geometry {
		vertices     = wall_vertices[:],
		instances    = wall_instances[:] if self.walls == .Instanced else nil,
		vertex_count = wall_vertex_count,
		mode         = mln_gfx.DRAW_MODE_TRIANGLE_STRIP if self.walls == .Instanced else mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = wall_indexes,
		ranges       = wall_ranges[:],
	}
	// A tile with one vertex, or none with a wall that is drawn, has no wall.
	if wall_indexes != nil && walls > 0 && wall_vertex_count > 0 && len(wall_ranges) != 0 {
		if self.depth_pass {
			append(
				&tile.draws,
				extrusion_draw(res, &depth_wall_shader, true, nil, back_cull, false, &walls_geometry, depth_textures),
			)
		}
		append(
			&tile.draws,
			extrusion_draw(res, &wall_shader, true, color, back_cull, clip, &walls_geometry, color_textures),
		)
		if has_shadows {
			append(
				&tile.shadow_casters,
				extrusion_draw(res, &depth_wall_shader, true, nil, two_sided, false, &walls_geometry, depth_textures),
			)
		}
	}
	roof_rows := mln_gfx.shader_key_includes(&shader, mln_gfx.Variants_Per_Vertex{})
	wall_rows := mln_gfx.shader_key_includes(&wall_shader, mln_gfx.Variants_Per_Vertex{})
	rows: Maybe(mln_engine.Feature_Rows)
	if roof_rows || wall_rows {
		uploaded, has_rows := mln_engine.feature_rows_upload(res, geometry, &binders.interleaved_vertex_buffer)
		if has_rows {
			rows = uploaded
		}
	}
	if uploaded, ok := &rows.?; ok {
		for list in ([2][]Extrusion_Draw{tile.draws[:], tile.shadow_casters[:]}) {
			for &draw_ in list {
				if wall_rows if draw_.walls else roof_rows {
					mln_engine.feature_rows_bind(
						uploaded,
						res,
						&draw_.mesh,
						EXTRUSION_ROW_BUFFER,
						EXTRUSION_ROW_TEXTURE,
					)
				}
			}
		}
	}
	tile.rows = rows
	tile.row_layout = row_layout
}

// The draws of flat roofs and their walls in one mesh, into `tile`.
@(private = "file")
tile_builder_build_unified :: proc(
	self: ^Tile_Builder,
	tile: ^Extrusion_Tile,
	res: ^mln_engine.Resources,
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	binders: ^Fill_Extrusion_Binders,
	evaluated: ^mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
) {
	bucket, geometry := tile_bucket.bucket, &tile_bucket.contents.bucket_geometry
	if len(bucket.unified_ranges) == 0 {
		return
	}
	indexes, has_indexes := mln_engine.bucket_indexes(geometry, &bucket.unified_indices)
	defer mln_engine.store_shared_destroy(&indexes)
	pulled := self.walls == .Unified_Pulled
	vertices: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&vertices)
	has_vertices: bool
	if pulled {
		vertices, has_vertices = extrusion_vertices(geometry, bucket)
	} else {
		vertices, has_vertices = mln_engine.bucket_vertices(geometry, &bucket.unified_vertices)
	}
	if !has_indexes || !has_vertices {
		return
	}
	// A vertex of a mesh of its own has its feature's row in any case.
	indexed := pulled && !mln_engine.geometry_list_is_empty(&bucket.row_vertices)
	tile.row_layout = fill_extrusion_binders_row_layout(binders, false) | u32(indexed) << 31
	tile.vertex_count = u32(vertices.count)

	uniforms := fill_extrusion_binders_row_uniforms(binders, evaluated)
	by_elevation := !mln_engine.uniforms_contains(&uniforms, "color")
	elevation_colors := fill_extrusion_color_binder_elevation(&binders.fill_extrusion_color) if by_elevation else nil
	has_shadows := self.shadow_map != nil
	shaders := Extrusion_Shaders {
		source_only    = fill_extrusion_binders_source_rows(binders),
		walls          = self.walls,
		by_elevation   = elevation_colors != nil,
		wall_occlusion = self.occludes.walls,
		shadows        = has_shadows,
		projection     = self.projection_variant,
	}
	shader, _ := extrusion_shaders_keys(shaders, res, uniforms)
	defer mln_gfx.shader_key_destroy(&shader)
	depth_shader: mln_gfx.Shader_Key
	defer mln_gfx.shader_key_destroy(&depth_shader)
	has_depth := self.depth_pass || has_shadows
	if has_depth {
		depth_shader, _ = extrusion_shaders_keys(extrusion_shaders_of_depth(shaders), res, uniforms)
	}
	elevation_texture: mln_engine.Texture
	defer mln_engine.store_shared_destroy(&elevation_texture)
	if elevation_colors != nil {
		elevation_texture = elevation_colors_texture(elevation_colors, res)
	}
	color_textures := Draw_Textures {
		elevation_colors = &elevation_texture if elevation_colors != nil else nil,
		shadow_map       = self.shadow_map,
	}

	bindings: [1]mln_engine.Vertex_Binding
	if !pulled {
		unified_attributes := extrusion_unified_vertex_attributes[:]
		bindings[0] = mln_engine.vertex_binding_of(Extrusion_Unified_Vertex, &vertices, unified_attributes)
	}
	defer if !pulled {
		mln_engine.vertex_binding_destroy(&bindings[0])
	}
	mesh := Shared_Geometry {
		vertices     = nil if pulled else bindings[:],
		vertex_count = vertices.count,
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = &indexes,
		ranges       = bucket.unified_ranges[:],
	}
	back_cull := mln_gfx.CULL_FACE_MODE_BACK_CCW
	if self.depth_pass {
		append(&tile.draws, extrusion_draw(res, &depth_shader, false, nil, back_cull, false, &mesh, {}))
	}
	if has_shadows {
		two_sided := mln_gfx.CULL_FACE_MODE_DISABLED
		append(&tile.shadow_casters, extrusion_draw(res, &depth_shader, false, nil, two_sided, false, &mesh, {}))
	}
	color := extrusion_color_mode(self.opaque)
	// The draw in color clips where the layer draws into depth first.
	append(&tile.draws, extrusion_draw(res, &shader, false, color, back_cull, self.depth_pass, &mesh, color_textures))

	color_rows := mln_gfx.shader_key_includes(&shader, mln_gfx.Variants_Per_Vertex{})
	depth_rows := has_depth && mln_gfx.shader_key_includes(&depth_shader, mln_gfx.Variants_Per_Vertex{})
	if color_rows || depth_rows {
		uploaded, has_rows := mln_engine.feature_rows_upload(res, geometry, &binders.interleaved_vertex_buffer)
		if has_rows {
			tile.rows = uploaded
		}
	}
	for list in ([2][]Extrusion_Draw{tile.draws[:], tile.shadow_casters[:]}) {
		for &draw_ in list {
			if pulled {
				mln_engine.objects_mesh_read_as_storage(
					&draw_.mesh,
					res,
					WALL_VERTICES_ID,
					mln_engine.vertex_buffer_clone(&vertices),
				)
			}
			rows, has_rows := &tile.rows.?
			if has_rows && (depth_rows if draw_.priority == 0 else color_rows) {
				buffer := EXTRUSION_PULLED_ROWS if pulled else EXTRUSION_ROW_BUFFER
				mln_engine.feature_rows_bind(rows, res, &draw_.mesh, buffer, EXTRUSION_ROW_TEXTURE)
			}
		}
	}
}

// What the draws of the ground's occlusion around a tile's walls read of
// the layer. Stack-built; its pointers are borrowed: valid until the draws are
// made.
@(private = "file")
Ground_Geometry :: struct {
	// The static quad, whose corners a wall's quad on the ground reads,
	// and its triangle strip.
	corners:            ^mln_engine.Vertex_Buffer,
	strip:              ^mln_engine.Index_Buffer,
	projection_variant: mln_gfx.Projection_Variant,
	// The tile's rows of paint; nil without.
	rows:               ^mln_engine.Feature_Rows,
}

// The draws of the ground's occlusion around the walls of `tile_bucket`
// for `target`, laid out with the layer's `evaluated` values: an
// instance per bucket vertex, as the instanced walls'. nil for a
// bucket without walls. Free them with `ground_occlusion_destroy`.
@(private = "file", require_results)
ground_geometry_draws :: proc(
	self: ^Ground_Geometry,
	res: ^mln_engine.Resources,
	target: ^mln_engine.Target,
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	binders: ^Fill_Extrusion_Binders,
	evaluated: ^mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
) -> Maybe(Ground_Occlusion) {
	// Takes ownership of `shader` and `textures`.
	mesh_of :: proc(
		self: ^Ground_Geometry,
		res: ^mln_engine.Resources,
		corners: ^mln_engine.Vertex_Binding,
		instances: []mln_engine.Vertex_Binding,
		walls: int,
		shader: mln_gfx.Shader_Key,
		color_mode: mln_gfx.Color_Mode,
		textures: mln_engine.Textures,
		rows: ^mln_engine.Feature_Rows, // nil: the shader reads none.
	) -> mln_engine.Objects_Mesh {
		vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 1)
		append(&vertices, mln_engine.vertex_binding_clone(corners))
		segment := fill_extrusion_segment(walls)
		ranges := make([dynamic]mln_engine.Draw_Range, 0, 1)
		append(&ranges, segment_base_range(&segment))
		mesh := mln_engine.resources_mesh(
			res,
			{
				shader = shader,
				color_mode = color_mode,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode = mln_gfx.DRAW_MODE_TRIANGLE_STRIP,
				vertices = vertices,
				vertex_count = self.corners.count,
				instances = clone_bindings(instances),
				indexes = mln_engine.store_shared_clone(self.strip),
				ranges = ranges,
				textures = textures,
			},
		)
		if rows != nil {
			mln_engine.feature_rows_bind(rows, res, &mesh, EXTRUSION_ROW_BUFFER, EXTRUSION_ROW_TEXTURE)
		}
		return mesh
	}

	bucket, geometry := tile_bucket.bucket, &tile_bucket.contents.bucket_geometry
	indexed := !mln_engine.geometry_list_is_empty(&bucket.row_vertices)
	vertices, has_vertices := extrusion_vertices(geometry, bucket)
	defer mln_engine.vertex_buffer_destroy(&vertices)
	walls := max(vertices.count - 1, 0)
	if !has_vertices || walls == 0 {
		return nil
	}
	uniforms := fill_extrusion_binders_row_uniforms(binders, evaluated)
	corners, outline := read_wall_instances(self.corners, &vertices, indexed)
	defer mln_engine.vertex_binding_destroy(&corners)
	instances := make([dynamic]mln_engine.Vertex_Binding, 0, 2)
	defer destroy_bindings(&instances)
	append(&instances, ..outline[:])
	source_only := fill_extrusion_binders_source_rows(binders)
	occluded, resolve := ground_occlusion_keys(res, uniforms, source_only, self.projection_variant)
	reads_rows := mln_gfx.shader_key_includes(&occluded, mln_gfx.Variants_Per_Vertex{})
	rows := self.rows if reads_rows else nil
	sampled: mln_engine.Textures
	sampled[GROUND_OCCLUSION_SLOT] = mln_engine.store_shared_clone(&target.texture)
	kept_target := mln_engine.target_clone(target)
	// A pixel keeps the darkest of the quads over it.
	max_mode := mln_gfx.COLOR_MODE_MAX
	occluded_mesh := mesh_of(self, res, &corners, instances[:], walls, occluded, max_mode, {}, rows)
	blended := mln_gfx.COLOR_MODE_ALPHA_BLENDED
	resolve_mesh := mesh_of(self, res, &corners, instances[:], walls, resolve, blended, sampled, rows)
	return Ground_Occlusion{target = kept_target, occluded = occluded_mesh, resolve = resolve_mesh}
}

// Precomputed per-tile uniform values and projections shared across all draws
// (roof, wall, depth prepass, shadow caster, ground occlusion) of one tile.
// Stack-built: it owns nothing.
@(private = "file")
Extrusion_Tile_Uniforms :: struct {
	tile_id:          mln_engine.Unwrapped_Tile_ID,
	transform:        mln_engine.Tile_Transform,
	drawable:         Fill_Extrusion_Drawable_UBO,
	projection_zero:  mln_gfx.Projection_UBO,
	pattern_from:     [4]f32,
	pattern_to:       [4]f32,
	pixel_ratio_from: f32,
	pixel_ratio_to:   f32,
}

// How much the ground darkens at a wall, and how far from it, in meters, then
// in the tile's units.
@(private = "file")
Extrusion_Tile_Uniforms_Make_Ground_Occlusion :: struct {
	intensity: f32,
	radius:    [2]f32,
}

@(private = "file", require_results)
extrusion_tile_uniforms_make :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
	tile_id: mln_engine.Overscaled_Tile_ID,
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	binders: ^Fill_Extrusion_Binders,
	row_layout: u32,
	vertex_count: u32,
	ground_occlusion: Maybe(Extrusion_Tile_Uniforms_Make_Ground_Occlusion),
	has_pattern: bool,
	receives_shadow: bool,
	frame: ^mln_engine.Layer_Frame,
) -> Extrusion_Tile_Uniforms {
	occlusion := ground_occlusion.? or_else {}
	evaluated := &layer.paint
	state := frame.view
	zoom := f32(mln_engine.view_zoom(state))
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
	// The near-clipped projection keeps the depth buffer's precision for the
	// extrusions, but over terrain they test the frame's depth of the ground,
	// which the surface's projection draws, and the frame reports that
	// projection.
	transform := mln_engine.Tile_Transform {
		translate = mln_style.evaluated_uniform(&evaluated.fill_extrusion_translate),
		anchor    = mln_style.evaluated_uniform(&evaluated.fill_extrusion_translate_anchor),
		matrix_   = .Main if frame.terrain else .Near_Clipped,
	}
	projection_zero := mln_engine.tile_projection_ubo_with_depth(unwrapped, frame, transform, true, 0.0)

	int_zoom := mln_engine.view_integer_zoom(state)
	tile_ratio := f32(1.0) / mln_engine.unwrapped_tile_id_pixels_to_tile_units(unwrapped, 1.0, f32(int_zoom))
	pixel_coord_upper, pixel_coord_lower: [2]f32
	// Without a fill extrusion layer, a build has no `pattern_pixel_coord`.
	when FEATURE_LAYER_FILL_EXTRUSION {
		pixel_coord_upper, pixel_coord_lower = pattern_pixel_coord(unwrapped, int_zoom)
	}
	num_tiles := support.powi(f64(2.0), i32(unwrapped.canonical.z))
	height_factor := f32(-num_tiles / mln_style.TILE_SIZE_D / 8.0)

	shadow_tile: mln_engine.Shadow_Tile_Receiver
	if frame.shadow != nil && receives_shadow {
		shadow_tile = mln_engine.frame_shadow_tile_receiver(frame.shadow, unwrapped, transform)
	}

	factor :: mln_engine.paint_property_binder_interpolation_factor
	drawable := Fill_Extrusion_Drawable_UBO {
		pixel_coord_upper          = pixel_coord_upper,
		pixel_coord_lower          = pixel_coord_lower,
		height_factor              = height_factor,
		tile_ratio                 = tile_ratio,
		base_t                     = factor(&binders.fill_extrusion_base, zoom),
		height_t                   = factor(&binders.fill_extrusion_height, zoom),
		color_t                    = fill_extrusion_color_binder_interpolation_factor(
			&binders.fill_extrusion_color,
			zoom,
		),
		opacity_t                  = factor(&binders.fill_extrusion_opacity, zoom),
		roof_height_t              = factor(&binders.fill_extrusion_roof_height, zoom),
		roof_color_t               = factor(&binders.fill_extrusion_roof_color, zoom),
		row_layout                 = row_layout,
		ground_occlusion_intensity = occlusion.intensity,
		ground_occlusion_radius    = occlusion.radius,
		shadow_flat                = shadow_tile.flat,
		shadow_globe               = shadow_tile.globe.xyz,
		vertex_count               = vertex_count,
	}

	pattern_from, pattern_to: [4]f32
	pixel_ratio_from, pixel_ratio_to := f32(1.0), f32(1.0)
	if has_pattern {
		// Where the image `id` is in the tile's atlas, and its pixel ratio.
		place :: proc(
			tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
			id: string,
		) -> (
			tlbr: [4]f32,
			pixel_ratio: f32,
		) {
			position, found := mln_engine.layer_bucket_pattern(tile_bucket, id)
			if !found {
				return {}, 1.0
			}
			defer mln_engine.image_position_destroy(&position)
			return ([4]f32)(mln_engine.image_position_tlbr(&position)), position.pixel_ratio
		}
		pattern := mln_style.evaluated_faded(&evaluated.fill_extrusion_pattern)
		pattern_from, pixel_ratio_from = place(tile_bucket, pattern.from.image_id)
		pattern_to, pixel_ratio_to = place(tile_bucket, pattern.to.image_id)
	}

	return {
		tile_id = unwrapped,
		transform = transform,
		drawable = drawable,
		projection_zero = projection_zero,
		pattern_from = pattern_from,
		pattern_to = pattern_to,
		pixel_ratio_from = pixel_ratio_from,
		pixel_ratio_to = pixel_ratio_to,
	}
}

@(private = "file", require_results)
extrusion_tile_uniforms_projection :: proc(
	self: ^Extrusion_Tile_Uniforms,
	setback: f64,
	frame: ^mln_engine.Layer_Frame,
) -> mln_gfx.Projection_UBO {
	if setback == 0.0 {
		return self.projection_zero
	}
	return mln_engine.tile_projection_ubo_with_depth(self.tile_id, frame, self.transform, true, setback)
}

@(private = "file", require_results)
extrusion_tile_uniforms_tile_props :: proc(
	self: ^Extrusion_Tile_Uniforms,
	mesh: ^mln_engine.Objects_Mesh,
	res: ^mln_engine.Resources,
) -> Fill_Extrusion_Tile_Props_UBO {
	texture_size: mln_gfx.Size
	if texture := mln_engine.objects_mesh_texture(mesh, res, IMAGE_SLOT); texture != nil {
		texture_size = mln_engine.resources_texture_size(res, texture)
	}
	return {
		pattern_from = self.pattern_from,
		pattern_to = self.pattern_to,
		texsize = {f32(texture_size.width), f32(texture_size.height)},
		pixel_ratio_from = self.pixel_ratio_from,
		pixel_ratio_to = self.pixel_ratio_to,
	}
}

// The blocks of a pattern's draw: what `mln_engine.group_push_at` takes with
// the layouts `{fill_extrusion_drawable_ubo_block,
// fill_extrusion_tile_props_ubo_block}`.
@(private = "file")
Extrusion_Pattern_Blocks :: struct {
	drawable:   Fill_Extrusion_Drawable_UBO,
	tile_props: Fill_Extrusion_Tile_Props_UBO,
}

// Pushes `draw` of the extrusions' `mesh`, or its shadow caster's, into `group`
// with the blocks of its program, for each of `clips`: a pattern's draw also
// reads the tile's patterns. A shadow caster draws into `cascades` of the shadow
// map. A whole tile keeps its buffered walls and roofs, and
// only a fallback that finer tiles share needs its fragments clipped.
@(private = "file")
push_extrusion_draw :: proc(
	group: ^mln_engine.Group,
	mesh: ^mln_engine.Objects_Mesh,
	tile: mln_engine.Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: mln_engine.Draw,
	uniforms: ^Extrusion_Tile_Uniforms,
	clips: []Tile_Clip,
	has_pattern: bool,
	res: ^mln_engine.Resources,
	cascades := mln_engine.SHADOW_CASCADES_ALL,
) {
	blocks := Extrusion_Pattern_Blocks {
		drawable = uniforms.drawable,
	}
	if has_pattern {
		blocks.tile_props = extrusion_tile_uniforms_tile_props(uniforms, mesh, res)
	}
	layouts := []^mln_gfx.Block{&fill_extrusion_drawable_ubo_block, &fill_extrusion_tile_props_ubo_block}
	for clip in clips {
		drawable := &blocks.drawable
		drawable.tile_part, drawable.tile_mask_0, drawable.tile_mask_1 = clip.part, clip.mask[0], clip.mask[1]
		if has_pattern {
			mln_engine.group_push_at(group, mesh, tile, projection, draw, layouts, blocks)
		} else {
			mln_engine.group_push_at(group, mesh, tile, projection, draw, layouts[:1], blocks.drawable)
		}
		mln_engine.group_cast_into(group, cascades)
	}
}

// The static quad's vertices and the indexes of its strip, which the first call
// makes. Both Borrowed: valid until the layer is freed.
@(private = "file", require_results)
render_fill_extrusion_layer_static_quad :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	res: ^mln_engine.Resources,
) -> (
	vertices: ^mln_engine.Vertex_Buffer,
	strip: ^mln_engine.Index_Buffer,
) {
	if self.static_data_vertices == nil {
		corners := fill_extrusion_vertices()
		defer delete(corners, context.allocator)
		self.static_data_vertices = mln_engine.resources_vertices(res, corners)
	}
	if self.strip_indices == nil {
		indices := fill_extrusion_strip_indices()
		defer delete(indices, context.allocator)
		self.strip_indices = mln_engine.resources_indexes(res, indices)
	}
	vertices, _ = &self.static_data_vertices.?
	strip, _ = &self.strip_indices.?
	return vertices, strip
}

// `shadow_map` is nil without shadows. Free the tile with
// `extrusion_tile_destroy`.
@(private = "file", require_results)
render_fill_extrusion_layer_build_tile :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	res: ^mln_engine.Resources,
	render_data: mln_engine.Layer_Bucket(mln_style.Fill_Extrusion, Fill_Extrusion_Bucket),
	binders: ^Fill_Extrusion_Binders,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
	projection_variant: mln_gfx.Projection_Variant,
	has_pattern: bool,
	occludes: Occludes,
	shadow_map: ^mln_engine.Texture,
) -> Extrusion_Tile {
	bucket := render_data.bucket
	pitched := fill_extrusion_bucket_has_pitched_roofs(bucket)
	walls := walls_of(res, has_pattern, pitched, bucket.unified_row_overflow)
	static_vertices: ^mln_engine.Vertex_Buffer
	static_indices: ^mln_engine.Index_Buffer
	if walls == .Instanced {
		static_vertices, static_indices = render_fill_extrusion_layer_static_quad(self, res)
	}
	builder := Tile_Builder {
		projection_variant = projection_variant,
		walls              = walls,
		static_vertices    = static_vertices,
		static_indices     = static_indices,
		has_pattern        = has_pattern,
		// The layer draws into depth before it draws in color where it
		// is translucent or has a pattern.
		depth_pass         = translucent(layer) || has_pattern,
		opaque             = opaque(layer, has_pattern),
		occludes           = occludes,
		shadow_map         = shadow_map,
	}
	return tile_builder_build(&builder, res, render_data, binders, &layer.paint)
}

// The target that the ground's occlusion draws into in `frame`, the
// map's or a drape's, if it `darkens` the ground there: half the
// frame's size, or for the drapes, which share it one after another,
// half the largest's. The layer keeps it while its `occlusion` darkens
// the ground. A new handle: free it with `mln_engine.target_destroy`.
@(private = "file", require_results)
render_fill_extrusion_layer_occlusion_target :: proc(
	self: ^Render_Fill_Extrusion_Layer,
	res: ^mln_engine.Resources,
	frame: ^mln_engine.Layer_Frame,
	occlusion: Occlusion,
	darkens: bool,
) -> (
	target: mln_engine.Target,
	ok: bool,
) {
	if !occlusion_darkens_ground(occlusion) {
		if dropped, had_target := &self.occlusion_target.?; had_target {
			occlusion_target_destroy(dropped)
		}
		self.occlusion_target = nil
	}
	if !darkens {
		return
	}
	frame_size := frame.renderable_size
	half := mln_gfx.Size{support.div_ceil(frame_size.width, 2), support.div_ceil(frame_size.height, 2)}
	draped := mln_engine.layer_frame_is_drape(frame)
	// No occlusion where no wall draws its own.
	if self.occlusion_target == nil {
		self.occlusion_target = Occlusion_Target {
			target = mln_engine.resources_target(res, half, .Unsigned_Byte, mln_gfx.RGBA_TRANSPARENT),
			size   = half,
			draped = draped,
		}
	}
	kept, _ := &self.occlusion_target.?
	if draped && kept.draped {
		kept.size = {max(kept.size.width, half.width), max(kept.size.height, half.height)}
	} else {
		kept.size = half
	}
	kept.draped = draped
	mln_engine.target_set_size(&kept.target, res, kept.size)
	return mln_engine.target_clone(&kept.target), true
}

// The block of the layer's values that its draws share, which draw at
// `opacity`, times each extrusion's own where it has one. `shadow` is nil
// without shadows.
@(private = "file", require_results)
render_fill_extrusion_layer_props :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
	light: ^mln_engine.Evaluated_Light,
	state: ^mln_engine.View,
	opacity: f32,
	shadow: ^mln_engine.Frame_Shadow,
) -> Fill_Extrusion_Props_UBO {
	evaluated := &layer.paint
	crossfade := layer.crossfade
	occlusion := occlusion_of(layer)
	// The one color of every roof, where the layer has one.
	roof_color: [4]f32 = -1.0
	if color := mln_style.evaluated_uniform(&evaluated.fill_extrusion_roof_color); color != mln_style.COLOR_NONE {
		roof_color = mln_style.color_to_premultiplied(color)
	}
	frame_rx: mln_engine.Shadow_Frame_Receiver
	shadow_params: [4]f32
	if shadow != nil {
		frame_rx = shadow.fit.frame_receiver
		params := shadow.fit.params
		shadow_params = mln_engine.shadow_params_packed(&params)
	}
	ambient_light: [4]f32
	if color, intensity, ok := mln_style.light_properties_ambient(light); ok {
		ambient_light = mln_style.color_to_premultiplied(color) * intensity
		ambient_light.a = 1.0
	}
	vertical_gradient := mln_style.evaluated_uniform(&evaluated.fill_extrusion_vertical_gradient)
	return {
		color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.fill_extrusion_color)),
		roof_color = roof_color,
		roof_height = mln_style.evaluated_uniform(&evaluated.fill_extrusion_roof_height),
		ambient_light = ambient_light,
		light_color = fill_extrusion_bucket_light_color(light),
		wall_occlusion_intensity = occlusion.wall_intensity,
		light_position = mln_engine.light_position(light, state),
		base = mln_style.evaluated_uniform(&evaluated.fill_extrusion_base),
		height = mln_style.evaluated_uniform(&evaluated.fill_extrusion_height),
		light_intensity = fill_extrusion_bucket_light_intensity(light),
		vertical_gradient = 1.0 if vertical_gradient else 0.0,
		opacity = opacity,
		fade = crossfade.t,
		from_scale = crossfade.from_scale,
		to_scale = crossfade.to_scale,
		wall_occlusion_radius = occlusion.wall_radius,
		globe_light_position = mln_engine.globe_light_position(light, state),
		shadow_params = shadow_params,
		shadow_flat_z = frame_rx.flat_z,
		shadow_globe_row0 = frame_rx.globe_rows[0],
		shadow_globe_row1 = frame_rx.globe_rows[1],
		shadow_globe_row2 = frame_rx.globe_rows[2],
	}
}
