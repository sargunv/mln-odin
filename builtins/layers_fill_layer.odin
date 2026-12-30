package mln_builtins

import "base:runtime"
@(require) import "core:math/linalg" // feature: layer-fill
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The ids of the buffers that the draws bind, `outlineVertices` and on of
// `programs_fill_outline_pulled`, and those that read the rows of paint.
// `port__layers__fill__layer__const_asserts` checks them and the slots below
// against the programs.
@(private)
OUTLINE_VERTICES_ID :: mln_gfx.FIRST_VERTICES_ID + mln_gfx.Vertices_Binding(0)
@(private)
OUTLINE_ENDS_ID :: mln_gfx.FIRST_VERTICES_ID + mln_gfx.Vertices_Binding(1)
// `featureRows` of `programs_fill_outline_pulled`.
@(private)
FILL_PULLED_ROWS :: mln_gfx.FIRST_VERTICES_ID + mln_gfx.Vertices_Binding(2)
// `featureRows` of the programs that read rows from a buffer.
@(private)
FILL_ROW_BUFFER :: mln_gfx.FIRST_VERTICES_ID

// The slot of the `feature_rows` texture of the programs that read rows from it.
@(private)
FILL_ROW_TEXTURE :: mln_gfx.Texture_Slot(0)

// The slot of the patterns' `image` texture, which the draws bind.
@(private = "file")
IMAGE_SLOT :: mln_gfx.Texture_Slot(1)

when ODIN_TEST {
	// The fill's `IMAGE_SLOT`, which other layer types' files have too, for the
	// test that looks it up.
	@(private)
	FILL_LAYER_IMAGE_SLOT :: IMAGE_SLOT
}

// The outlines' line width, which the style spec doesn't give. The render
// tests' expected images have outlines of 1 px and of 2 px; the outline
// shaders fade the pixels on both sides of a fill's edge by their distance
// from it, which a 2 px line covers. A device that
// draws no lines this wide draws each segment of an outline as an instance
// of a quad, which the instanced outline shaders lay over the pixels such a
// line covers. One that rasterizes on the CPU, where an instance costs about
// as much as a draw, draws its 1 px lines instead.
//
// A device that binds vertex buffers for shaders to read as storage buffers
// draws the quads without instances, four vertices a segment without
// attributes: the shader reads the segment's ends and paint values from the
// buffers the instances would, by the vertex's index. A layer with a
// pattern, and a bucket whose fills round their corners, draw instances
// there too.
@(private = "file")
LINE_WIDTH :: f32(2.0)

// Whether the layer draws the outlines as quads, which read the buckets'
// outline ends, rather than as lines (`LINE_WIDTH`).
@(private, require_results)
draws_outline_quads :: proc(caps: ^mln_gfx.Caps) -> bool {
	return caps.max_line_width < LINE_WIDTH && !caps.cpu_rasterizer
}

// How a layer's outlines draw.
@(private = "file")
Outlines :: enum {
	// The bucket's lines.
	Lines,
	// Instances of a quad, one per bucket vertex.
	Instanced,
	// Quads without attributes, whose shader reads the bucket's vertices,
	// their outline ends and paint values by vertex index.
	Pulled,
}

// How the outlines of a layer draw on `res`'s device, with a `pattern`
// or not, of a bucket whose fills round their corners or not.
@(private = "file", require_results)
outlines_of :: proc(res: ^mln_engine.Resources, pattern: bool, rounds_corners: bool) -> Outlines {
	if !draws_outline_quads(&res.context_.caps) {
		return .Lines
	}
	if res.context_.caps.binds_vertex_buffers && !pattern && !rounds_corners {
		return .Pulled
	}
	return .Instanced
}

// The programs of a layer's fills and outlines, with a `pattern` or not,
// whose outlines draw as `outlines` say, and which read the rows of paint from
// `buffers` or a texture. Both Borrowed: static.
@(private = "file", require_results)
fill_programs :: proc(pattern: bool, outlines: Outlines, buffers: bool) -> (fill, outline: ^mln_gfx.Program) {
	if pattern {
		fill = &programs_fill_pattern_buffer if buffers else &programs_fill_pattern
		switch outlines {
		case .Lines:
			outline = &programs_fill_outline_pattern_buffer if buffers else &programs_fill_outline_pattern
		case .Instanced, .Pulled:
			outline =
				&programs_fill_outline_pattern_instanced_buffer if buffers else &programs_fill_outline_pattern_instanced
		}
		return fill, outline
	}
	fill = &programs_fill_buffer if buffers else &programs_fill
	switch outlines {
	case .Lines:
		outline = &programs_fill_outline_buffer if buffers else &programs_fill_outline
	case .Instanced:
		outline = &programs_fill_outline_instanced_buffer if buffers else &programs_fill_outline_instanced
	case .Pulled:
		outline = &programs_fill_outline_pulled
	}
	return fill, outline
}

// What picks the variants of a layer's or a tile's shaders.
@(private = "file")
Fill_Shaders :: struct {
	// The paint properties the draws read from uniforms.
	uniforms:       mln_engine.Uniforms,
	// Whether the rows of paint hold one stop per field.
	source_only:    bool,
	rounds_corners: bool,
	projection:     mln_gfx.Projection_Variant,
}

// The key of the shader of `program`, whose draws draw as `lines` or not. Free
// it with `mln_gfx.shader_key_destroy`, or hand it on.
@(private = "file", require_results)
fill_shaders_key :: proc(
	self: ^Fill_Shaders,
	res: ^mln_engine.Resources,
	program: ^mln_gfx.Program,
	lines: bool,
) -> mln_gfx.Shader_Key {
	key := rows_shader(mln_engine.resources_shader_key(res, program, self.uniforms, self.projection), self.source_only)
	if self.rounds_corners {
		key = mln_gfx.shader_key_with_define(key, FILL_ROUNDED_CORNERS)
	}
	// A hardware line knows only its centerline and clips against the stencil.
	if !lines && shader_tile_clip(&res.context_.caps, self.projection) {
		key = mln_gfx.shader_key_with_define(key, FILL_PROGRAMS_TILE_CLIP)
	}
	return key
}

// The attributes of an instanced outline's ends, which read the bucket's
// vertices and outline ends.
@(private = "file", rodata)
outline_pos_attributes := [?]mln_engine.Vertex_Attribute{{name = "outline_pos", format = .Short2}}

// The attributes of a segment's start in a bucket whose vertices name their
// features' rows.
@(private = "file", rodata)
outline_row_pos_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "outline_pos", format = .Short2},
	{name = "feature", format = .U_Int, offset = u32(offset_of(Fill_Row_Vertex, feature))},
}

@(private = "file", rodata)
outline_end_attributes := [?]mln_engine.Vertex_Attribute{{name = "outline_end", format = .Short2}}

// The attributes of how an instanced outline's ends move with the corner
// distance, which read the bucket's arcs.
@(private = "file", rodata)
outline_pos_arc_attributes := [?]mln_engine.Vertex_Attribute{{name = "outline_pos_arc", format = .Short4}}

@(private = "file", rodata)
outline_end_arc_attributes := [?]mln_engine.Vertex_Attribute{{name = "outline_end_arc", format = .Short4}}

// Whether a fill of `paint`, with a `pattern` or not, covers what is under
// it: one opaque color, drawn straight onto the frame rather than through
// a layer composite, which a layer draws only in the translucent pass.
@(private, require_results)
fills_opaque :: proc(pattern: bool, paint: ^mln_style.Fill_Paint_Properties(.Possibly_Evaluated)) -> bool {
	return(
		!pattern &&
		mln_style.evaluated_constant_or(&paint.fill_color, {}).a >= 1.0 &&
		mln_style.evaluated_constant_or(&paint.fill_opacity, 0.0) >= 1.0 &&
		composite_of_paint(paint) == nil \
	)
}

// How a fill blends: an opaque one replaces what is under it, which its
// shaders' alpha of 1 makes the same as blending it.
@(private, require_results)
fill_color_mode :: proc(opaque: bool) -> mln_gfx.Color_Mode {
	return mln_gfx.COLOR_MODE_UNBLENDED if opaque else mln_gfx.COLOR_MODE_ALPHA_BLENDED
}

// A draw the layer keeps of a tile. Free it with `fill_draw_destroy`.
@(private)
Fill_Draw :: struct {
	mesh:      mln_engine.Objects_Mesh, // Owned.
	// The sub-layer of the layer's depth the draw is at.
	sub_layer: mln_engine.Sub_Layer,
	depth:     mln_gfx.Depth_Mask_Type,
	// Gives the mesh its pattern's atlas before each frame draws it.
	atlases:   Maybe(Atlas_Binding), // Owned.
}

@(private = "file")
fill_draw_destroy :: proc(self: ^Fill_Draw) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	if atlases, ok := &self.atlases.?; ok {
		atlas_binding_destroy(atlases)
	}
	self^ = {}
}

// A draw of `geometry` with `shader` and `color_mode`, without culling, which
// binds the textures of `atlases` (nil for none) before each frame draws it.
// Takes ownership of `shader` and `geometry`, and borrows `atlases`, of which
// it keeps a clone. Free it with `fill_draw_destroy`.
@(private, require_results)
fill_draw_make :: proc(
	res: ^mln_engine.Resources,
	shader: mln_gfx.Shader_Key,
	color_mode: mln_gfx.Color_Mode,
	sub_layer: mln_engine.Sub_Layer,
	depth: mln_gfx.Depth_Mask_Type,
	geometry: Fill_Geometry,
	atlases: ^Atlas_Binding,
) -> Fill_Draw {
	shader := shader
	textures: mln_engine.Textures
	kept: Maybe(Atlas_Binding)
	if atlases != nil {
		textures = atlas_binding_textures(atlases, &shader)
		kept = atlas_binding_clone(atlases)
	}
	mesh := mln_engine.resources_mesh(
	res,
	{
		shader         = shader,
		color_mode     = color_mode,
		cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
		mode           = geometry.mode,
		vertices       = geometry.vertices,
		// With no ranges, it draws nothing and has no vertices.
		vertex_count   = 0 if len(geometry.ranges) == 0 else geometry.vertex_count,
		instances      = geometry.instances,
		indexes        = geometry.indexes,
		ranges         = geometry.ranges,
		textures       = textures,
	},
	)
	return {mesh = mesh, sub_layer = sub_layer, depth = depth, atlases = kept}
}

// What a draw draws: `vertex_count` vertices that `vertices` read, of each
// instance that `instances` read, and the `ranges` of `indexes`, drawn as
// `mode`. `fill_draw_make` takes it over; free one that it didn't with
// `fill_geometry_destroy`.
@(private)
Fill_Geometry :: struct {
	vertices:     [dynamic]mln_engine.Vertex_Binding, // Owned.
	vertex_count: int,
	instances:    Maybe([dynamic]mln_engine.Vertex_Binding), // Owned.
	mode:         mln_gfx.Draw_Mode,
	indexes:      mln_engine.Index_Buffer, // Owned.
	ranges:       [dynamic]mln_engine.Draw_Range, // Owned.
}

@(private = "file")
fill_geometry_destroy :: proc(self: ^Fill_Geometry) {
	vertices_destroy(&self.vertices)
	if instances, ok := &self.instances.?; ok {
		vertices_destroy(instances)
	}
	mln_engine.store_shared_destroy(&self.indexes)
	delete(self.ranges)
	self^ = {}
}

// What the layer keeps of a tile: its fill and its outline, as they were
// built for the tile's bucket. Free it with `fill_tile_destroy`.
@(private)
Fill_Tile :: struct {
	// The features' paint, where a draw reads any.
	rows:                  Maybe(mln_engine.Feature_Rows), // Owned.
	// `fill_binders_row_layout`, and whether the bucket's vertices name their
	// rows (`Fill_Outline_Drawable_UBO.row_layout`).
	row_layout:            u32,
	// Whether the draws fill with the layer's pattern.
	pattern:               bool,
	// Whether the cached fill mesh reads `color` and `opacity` from the
	// frame's uniforms rather than feature rows.
	uniform_paint:         bool,
	// Whether the fill draws opaque (`fills_opaque`): unblended and
	// writing depth, in the opaque pass where its layer draws there.
	// `fill_tile_set_opaque` changes it as the layer's values
	// do.
	opaque:                bool,
	// Whether the outline uses rasterized `mln_gfx.draw_mode_lines` primitives (e.g.
	// CPU WebGPU adapters), which keep stencil clipping because the shader
	// only knows the centerline rather than the rasterized pixel offset.
	hardware_line_outline: bool,
	// The fill of the bucket's triangles, if it has any.
	fill:                  Maybe(Fill_Draw), // Owned.
	// The outline of the bucket's lines, if the layer outlines and the
	// bucket has any.
	outline:               Maybe(Fill_Draw), // Owned.
}

@(private)
fill_tile_destroy :: proc(self: ^Fill_Tile) {
	if rows, ok := &self.rows.?; ok {
		mln_engine.feature_rows_destroy(rows)
	}
	if fill, ok := &self.fill.?; ok {
		fill_draw_destroy(fill)
	}
	if outline, ok := &self.outline.?; ok {
		fill_draw_destroy(outline)
	}
	self^ = {}
}

// Updates whether the fill draws opaque from the frame's `paint` values
// when its cached mesh reads `color` and `opacity` from uniforms.
@(private)
fill_tile_update_opaque :: proc(
	self: ^Fill_Tile,
	res: ^mln_engine.Resources,
	paint: ^mln_style.Fill_Paint_Properties(.Possibly_Evaluated),
) {
	fill_tile_set_opaque(self, res, self.uniform_paint && fills_opaque(self.pattern, paint))
}

// Makes the fill draw `opaque` or not from the next draw on: its mesh
// blends and its draw writes depth to match.
@(private = "file")
fill_tile_set_opaque :: proc(self: ^Fill_Tile, res: ^mln_engine.Resources, opaque: bool) {
	if opaque == self.opaque {
		return
	}
	self.opaque = opaque
	if fill, ok := &self.fill.?; ok {
		mln_engine.objects_mesh_set_color_mode(&fill.mesh, res, fill_color_mode(opaque))
		fill.depth = fill_depth(opaque)
	}
}

// The depth mask of a fill without a pattern: only an opaque one writes
// depth.
@(private, require_results)
fill_depth :: proc(opaque: bool) -> mln_gfx.Depth_Mask_Type {
	return .Read_Write if opaque else .Read_Only
}

// The blocks of a draw, of the program of a fill, an outline, or either
// with a pattern.
@(private = "file")
Fill_Blocks :: union #no_nil {
	Fill_Drawable_UBO,
	Fill_Outline_Drawable_UBO,
	Fill_Blocks_Pattern,
}

// The blocks of a draw with a pattern, which `mln_engine.group_push_at` takes
// with the layouts `{fill_pattern_drawable_ubo_block,
// fill_pattern_tile_props_ubo_block}`.
@(private = "file")
Fill_Blocks_Pattern :: struct {
	drawable:   Fill_Pattern_Drawable_UBO,
	tile_props: Fill_Pattern_Tile_Props_UBO,
}

// Pushes `draw` of `mesh` of the tile `tile`, with the blocks and
// `projection`, into `group`.
@(private = "file")
fill_blocks_push :: proc(
	self: Fill_Blocks,
	group: ^mln_engine.Group,
	mesh: ^mln_engine.Objects_Mesh,
	tile: mln_engine.Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: mln_engine.Draw,
) {
	switch blocks in self {
	case Fill_Drawable_UBO:
		mln_engine.group_push_at(group, mesh, tile, projection, draw, {&fill_drawable_ubo_block}, blocks)
	case Fill_Outline_Drawable_UBO:
		mln_engine.group_push_at(group, mesh, tile, projection, draw, {&fill_outline_drawable_ubo_block}, blocks)
	case Fill_Blocks_Pattern:
		layouts := []^mln_gfx.Block{&fill_pattern_drawable_ubo_block, &fill_pattern_tile_props_ubo_block}
		mln_engine.group_push_at(group, mesh, tile, projection, draw, layouts, blocks)
	}
}

// The instanced outlines' quad: its vertices and indexes, which every
// instanced outline reads. Free it with `outline_quad_destroy`.
@(private = "file")
Outline_Quad :: struct {
	vertex_count: int,
	indexes:      mln_engine.Index_Buffer, // Owned.
	vertices:     mln_engine.Vertex_Binding, // Owned.
}

@(private = "file")
outline_quad_destroy :: proc(self: ^Outline_Quad) {
	mln_engine.store_shared_destroy(&self.indexes)
	mln_engine.vertex_binding_destroy(&self.vertices)
	self^ = {}
}

// The quad, whose corners every instanced outline reads per vertex,
// made through `res`. Free it with `outline_quad_destroy`.
@(private = "file", require_results)
outline_quad_make :: proc(res: ^mln_engine.Resources) -> Outline_Quad {
	corners := fill_outline_vertices(context.temp_allocator)
	vertices := mln_engine.resources_vertices(res, corners)
	defer mln_engine.vertex_buffer_destroy(&vertices)
	strip := quad_strip_indices(context.temp_allocator)
	indexes := mln_engine.resources_indexes(res, strip)
	return {vertex_count = vertices.count, indexes = indexes, vertices = positions(&vertices)}
}

// Free each binding with `mln_engine.vertex_binding_destroy`, then the list
// with `delete`.
@(private = "file", require_results)
vertices_clone :: proc(vertices: []mln_engine.Vertex_Binding) -> [dynamic]mln_engine.Vertex_Binding {
	clone := make([dynamic]mln_engine.Vertex_Binding, 0, len(vertices))
	for &binding in vertices {
		append(&clone, mln_engine.vertex_binding_clone(&binding))
	}
	return clone
}

@(private = "file")
vertices_destroy :: proc(vertices: ^[dynamic]mln_engine.Vertex_Binding) {
	support.destroy_all(vertices[:], mln_engine.vertex_binding_destroy)
	delete(vertices^)
	vertices^ = nil
}

// How a layer of `paint` composites; nil if it draws straight onto the frame.
@(private = "file", require_results)
composite_of_paint :: proc(
	paint: ^mln_style.Fill_Paint_Properties(.Possibly_Evaluated),
) -> Maybe(mln_engine.Composite) {
	return mln_engine.composite_of(
		mln_style.evaluated_uniform(&paint.fill_layer_opacity),
		mln_style.evaluated_uniform(&paint.fill_layer_blend),
	)
}

// What building the draws of a tile reads of the layer. Stack-built; its
// pointers are borrowed: valid until the layer's `tile` hook returns.
@(private = "file")
Tile_Builder :: struct {
	// The programs of the fills and the outlines, with or without a
	// pattern.
	fill_program:          ^mln_gfx.Program, // Borrowed: static.
	outline_program:       ^mln_gfx.Program, // Borrowed: static.
	// Whether the layer fills with a pattern.
	pattern:               bool,
	// Whether the layer's outline color is its fill color.
	outline_is_fill_color: bool,
	projection_variant:    mln_gfx.Projection_Variant,
	// The quad of the instanced outlines, where the layer draws them; nil
	// elsewhere.
	outline_quad:          ^Outline_Quad,
	// The triangles of the pulled outlines' quads
	// (`mln_engine.resources_quad_indexes`), where the layer draws them; nil
	// elsewhere.
	pulled_indexes:        ^mln_engine.Index_Buffer,
	// Whether the fills draw opaque (`fills_opaque`).
	opaque:                bool,
}

// The draws of `tile`'s `bucket`, laid out with `evaluated`, if it has
// any to draw. Free them with `fill_tile_destroy`.
@(private = "file", require_results)
tile_builder_build :: proc(
	self: ^Tile_Builder,
	res: ^mln_engine.Resources,
	tile_bucket: mln_engine.Layer_Bucket(mln_style.Fill, Fill_Bucket),
	binders: ^Fill_Binders,
	evaluated: ^mln_style.Fill_Paint_Properties(.Possibly_Evaluated),
) -> Maybe(Fill_Tile) {
	bucket, geometry := tile_bucket.bucket, &tile_bucket.contents.bucket_geometry
	uniforms := fill_binders_row_uniforms(binders, evaluated)
	shaders := Fill_Shaders {
		uniforms       = uniforms,
		source_only    = fill_binders_source_rows(binders),
		rounds_corners = bucket.rounds_corners,
		projection     = self.projection_variant,
	}
	// The vertices, and how their buffer reads as the fills' attributes.
	indexed := !mln_engine.geometry_list_is_empty(&bucket.row_vertices)
	positions: mln_engine.Vertex_Buffer
	defer mln_engine.vertex_buffer_destroy(&positions)
	has_positions: bool
	if indexed {
		positions, has_positions = mln_engine.bucket_vertices(geometry, &bucket.row_vertices)
	} else {
		positions, has_positions = mln_engine.bucket_vertices(geometry, &bucket.vertices)
	}
	if !has_positions {
		return nil
	}
	fill_vertex_count := positions.count
	vertices := make([dynamic]mln_engine.Vertex_Binding, 0, 2)
	defer vertices_destroy(&vertices)
	if indexed {
		append(&vertices, mln_engine.vertex_binding_of(Fill_Row_Vertex, &positions, fill_row_vertex_attributes[:]))
	} else {
		append(
			&vertices,
			mln_engine.vertex_binding_of(Fill_Layout_Vertex, &positions, fill_layout_vertex_attributes[:]),
		)
	}
	if bucket.rounds_corners {
		arcs, has_arcs := mln_engine.bucket_vertices(geometry, &bucket.arcs)
		if !has_arcs {
			return nil
		}
		defer mln_engine.vertex_buffer_destroy(&arcs)
		append(&vertices, mln_engine.vertex_binding_of(Fill_Arc_Vertex, &arcs, fill_arc_vertex_attributes[:]))
	}

	// The outline draws in the fill color unless it has one of its own,
	// which a pattern doesn't default to.
	do_outline :=
		mln_style.evaluated_uniform(&evaluated.fill_antialias) && (!self.pattern || self.outline_is_fill_color)
	// The outlines fade at their edges, so they blend.
	color_mode := mln_gfx.COLOR_MODE_ALPHA_BLENDED
	hardware_line_outline := self.pulled_indexes == nil && self.outline_quad == nil
	// The keys are zeroed where a draw takes them over.
	fill_shader := fill_shaders_key(&shaders, res, self.fill_program, false)
	defer mln_gfx.shader_key_destroy(&fill_shader)
	outline_shader: mln_gfx.Shader_Key
	defer mln_gfx.shader_key_destroy(&outline_shader)
	if do_outline {
		outline_shader = fill_shaders_key(&shaders, res, self.outline_program, hardware_line_outline)
	}
	fill_rows := mln_gfx.shader_key_includes(&fill_shader, mln_gfx.Variants_Per_Vertex{})
	outline_rows := do_outline && mln_gfx.shader_key_includes(&outline_shader, mln_gfx.Variants_Per_Vertex{})
	// Destroyed on every path that doesn't give them to the tile.
	rows: Maybe(mln_engine.Feature_Rows)
	defer if uploaded, ok := &rows.?; ok {
		mln_engine.feature_rows_destroy(uploaded)
	}
	if fill_rows || outline_rows {
		uploaded, has_rows := mln_engine.feature_rows_upload(
			res,
			geometry,
			&binders.interleaved_vertex_buffer,
			fill_binders_depends_on_feature_state(binders),
		)
		if !has_rows {
			return nil
		}
		rows = uploaded
	}

	uniform_paint :=
		mln_engine.uniforms_contains(&uniforms, "color") && mln_engine.uniforms_contains(&uniforms, "opacity")
	opaque := self.opaque && uniform_paint
	fill_depth_, outline_sub_layer := mln_gfx.Depth_Mask_Type.Read_Write, mln_engine.Sub_Layer.L2
	if !self.pattern {
		fill_depth_ = fill_depth(opaque)
		outline_sub_layer = .L2 if self.outline_is_fill_color else .L0
	}
	if fill_vertex_count == 0 {
		return nil
	}

	atlases_: Maybe(Atlas_Binding)
	defer if binding, ok := &atlases_.?; ok {
		atlas_binding_destroy(binding)
	}
	// Without a fill layer, a build may have no `atlas_binding_pattern`.
	when FEATURE_LAYER_FILL {
		icons := &tile_bucket.contents.textures
		if self.pattern && mln_engine.tile_atlas_textures_icon(icons) != nil {
			atlases_ = atlas_binding_pattern(icons, IMAGE_SLOT, true)
		}
	}
	atlases, _ := &atlases_.?

	fill: Maybe(Fill_Draw)
	if !mln_engine.geometry_list_is_empty(&bucket.triangles) {
		if indexes, kept := mln_engine.bucket_indexes(geometry, &bucket.triangles); kept {
			// The fill and a line outline read the same attributes.
			fill_geometry := Fill_Geometry {
				vertices     = vertices_clone(vertices[:]),
				vertex_count = fill_vertex_count,
				mode         = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes      = indexes,
				ranges       = make([dynamic]mln_engine.Draw_Range, 0, len(bucket.triangle_segments)),
			}
			for &segment in bucket.triangle_segments {
				append(&fill_geometry.ranges, segment_base_range(&segment))
			}
			fill = fill_draw_make(res, fill_shader, fill_color_mode(opaque), .L1, fill_depth_, fill_geometry, atlases)
			fill_shader = {}
		}
	}

	// The bucket's lines, or a quad for each vertex, from it to its
	// outline end.
	outline: Maybe(Fill_Draw)
	if do_outline && len(bucket.basic_line_segments) != 0 {
		ends: mln_engine.Vertex_Buffer
		defer mln_engine.vertex_buffer_destroy(&ends)
		has_ends: bool
		if !hardware_line_outline {
			if indexed {
				ends, has_ends = mln_engine.derived_vertices(geometry, &bucket.row_vertices)
			} else {
				ends, has_ends = mln_engine.derived_vertices(geometry, &bucket.vertices)
			}
		}
		if !hardware_line_outline && !has_ends {
			// The bucket's upload kept no ends to draw the quads to.
		} else if self.pulled_indexes != nil {
			quad_geometry := Fill_Geometry {
				vertex_count = 4 * fill_vertex_count,
				mode         = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes      = mln_engine.store_shared_clone(self.pulled_indexes),
				ranges       = pulled_quads_ranges(fill_vertex_count),
			}
			draw := fill_draw_make(
				res,
				outline_shader,
				color_mode,
				outline_sub_layer,
				.Read_Only,
				quad_geometry,
				atlases,
			)
			outline_shader = {}
			mln_engine.objects_mesh_read_as_storage(
				&draw.mesh,
				res,
				OUTLINE_VERTICES_ID,
				mln_engine.vertex_buffer_clone(&positions),
			)
			mln_engine.objects_mesh_read_as_storage(
				&draw.mesh,
				res,
				OUTLINE_ENDS_ID,
				mln_engine.vertex_buffer_clone(&ends),
			)
			outline = draw
		} else if quad := self.outline_quad; quad != nil {
			instances := make([dynamic]mln_engine.Vertex_Binding, 0, 4)
			stride := u32(size_of(Fill_Row_Vertex)) if indexed else u32(size_of(Fill_Layout_Vertex))
			start := outline_row_pos_attributes[:] if indexed else outline_pos_attributes[:]
			append(&instances, mln_engine.vertex_binding_make(&positions, stride, start))
			append(
				&instances,
				mln_engine.vertex_binding_make(&ends, u32(size_of(Fill_Layout_Vertex)), outline_end_attributes[:]),
			)
			if bucket.rounds_corners {
				arc_stride := u32(size_of(Fill_Arc_Vertex))
				if arcs, kept := mln_engine.bucket_vertices(geometry, &bucket.arcs); kept {
					defer mln_engine.vertex_buffer_destroy(&arcs)
					append(
						&instances,
						mln_engine.vertex_binding_make(&arcs, arc_stride, outline_pos_arc_attributes[:]),
					)
				}
				if end_arcs, kept := mln_engine.derived_vertices(geometry, &bucket.arcs); kept {
					defer mln_engine.vertex_buffer_destroy(&end_arcs)
					append(
						&instances,
						mln_engine.vertex_binding_make(&end_arcs, arc_stride, outline_end_arc_attributes[:]),
					)
				}
			}
			quad_geometry := Fill_Geometry {
				vertices     = make([dynamic]mln_engine.Vertex_Binding, 0, 1),
				vertex_count = quad.vertex_count,
				instances    = instances,
				mode         = mln_gfx.DRAW_MODE_TRIANGLE_STRIP,
				indexes      = mln_engine.store_shared_clone(&quad.indexes),
				ranges       = make([dynamic]mln_engine.Draw_Range, 0, 1),
			}
			append(&quad_geometry.vertices, mln_engine.vertex_binding_clone(&quad.vertices))
			segment := fill_outline_segment(fill_vertex_count)
			append(&quad_geometry.ranges, segment_base_range(&segment))
			outline = fill_draw_make(
				res,
				outline_shader,
				color_mode,
				outline_sub_layer,
				.Read_Only,
				quad_geometry,
				atlases,
			)
			outline_shader = {}
		} else {
			// What is made of the geometry so far, which is dropped where the
			// bucket has no lines.
			line_geometry := Fill_Geometry {
				vertices     = vertices_clone(vertices[:]),
				vertex_count = fill_vertex_count,
				mode         = mln_gfx.draw_mode_lines(LINE_WIDTH),
			}
			defer fill_geometry_destroy(&line_geometry)
			kept: bool
			line_geometry.indexes, kept = mln_engine.bucket_indexes(geometry, &bucket.basic_lines)
			if kept {
				line_geometry.ranges = make([dynamic]mln_engine.Draw_Range, 0, len(bucket.basic_line_segments))
				for &segment in bucket.basic_line_segments {
					append(&line_geometry.ranges, segment_base_range(&segment))
				}
				outline = fill_draw_make(
					res,
					outline_shader,
					color_mode,
					outline_sub_layer,
					.Read_Only,
					line_geometry,
					atlases,
				)
				outline_shader, line_geometry = {}, {}
			}
		}
	}

	if fill == nil && outline == nil {
		return nil
	}
	if uploaded, ok := &rows.?; ok {
		if draw, drawn := &fill.?; drawn && fill_rows {
			mln_engine.feature_rows_bind(uploaded, res, &draw.mesh, FILL_ROW_BUFFER, FILL_ROW_TEXTURE)
		}
		if draw, drawn := &outline.?; drawn && outline_rows {
			buffer := FILL_PULLED_ROWS if self.pulled_indexes != nil else FILL_ROW_BUFFER
			mln_engine.feature_rows_bind(uploaded, res, &draw.mesh, buffer, FILL_ROW_TEXTURE)
		}
	}
	kept_rows := rows
	rows = nil
	return Fill_Tile {
		rows = kept_rows,
		row_layout = fill_binders_row_layout(binders) | u32(indexed) << 31,
		pattern = self.pattern,
		uniform_paint = uniform_paint,
		opaque = opaque,
		hardware_line_outline = hardware_line_outline,
		fill = fill,
		outline = outline,
	}
}

// Make it with `render_fill_layer_make`; free it with
// `render_fill_layer_destroy`.
@(private)
Render_Fill_Layer :: struct {
	// The instanced outlines' quad (`fill_outline_vertices`),
	// from the first tile the layer builds them for.
	outline_quad:   Maybe(Outline_Quad), // Owned.
	// The triangles of the pulled outlines' quads
	// (`mln_engine.resources_quad_indexes`), from the first tile the layer builds
	// them for.
	pulled_indexes: Maybe(mln_engine.Index_Buffer), // Owned.
}

@(private = "file")
render_fill_layer_destroy :: proc(self: ^Render_Fill_Layer) {
	if quad, ok := &self.outline_quad.?; ok {
		outline_quad_destroy(quad)
	}
	if indexes, ok := &self.pulled_indexes.?; ok {
		mln_engine.store_shared_destroy(indexes)
	}
	self^ = {}
}

// Uniform data computed once per tile and shared across its fill and outline
// draws. Stack-built: it owns nothing.
@(private = "file")
Fill_Tile_Uniforms :: struct {
	projection:      mln_gfx.Projection_UBO,
	zoom:            f32,
	corner_distance: f32,
	opacity_t:       f32,
	binders:         ^Fill_Binders, // Borrowed: valid until the frame ends.
	row_layout:      u32,
	// Of a layer with a pattern.
	pattern:         Maybe(Fill_Blocks_Pattern),
}

// Computes the per-tile projection, corner distance, and (for pattern
// layers) pattern coordinate and atlas-lookup uniforms once.
@(private = "file", require_results)
fill_tile_uniforms_make :: proc(
	layer_id: string,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill),
	tile_id: mln_engine.Unwrapped_Tile_ID,
	bucket: mln_engine.Layer_Bucket(mln_style.Fill, Fill_Bucket),
	binders: ^Fill_Binders,
	cached: ^Fill_Tile,
	frame: ^mln_engine.Layer_Frame,
) -> Fill_Tile_Uniforms {
	evaluated := &layer.paint
	zoom := f32(mln_engine.view_zoom(frame.view))
	// An expression can evaluate below the property's minimum of 0.
	corner_distance := f32(
		f64(support.max_num(mln_style.evaluated_uniform(&evaluated.fill_rounded_corner_distance), 0.0)) *
		bucket.bucket.units_per_meter,
	)
	opacity_t := mln_engine.paint_property_binder_interpolation_factor(&binders.fill_opacity, zoom)

	transform := mln_engine.TILE_TRANSFORM_NONE
	transform.translate = mln_style.evaluated_uniform(&evaluated.fill_translate)
	transform.anchor = mln_style.evaluated_uniform(&evaluated.fill_translate_anchor)
	projection := mln_engine.tile_projection_ubo(tile_id, frame, transform)

	pattern_blocks: Maybe(Fill_Blocks_Pattern)
	// Without a layer type that draws patterns, a build has no
	// `pattern_pixel_coord`.
	when FEATURE_LAYER_FILL {
		if cached.pattern {
			// Where the tile is in pixels at the nearest integer zoom, which the
			// pattern is laid out over.
			int_zoom := mln_engine.view_integer_zoom(frame.view)
			tile_ratio := f32(1.0) / mln_engine.unwrapped_tile_id_pixels_to_tile_units(tile_id, 1.0, f32(int_zoom))
			pixel_coord_upper, pixel_coord_lower := pattern_pixel_coord(tile_id, int_zoom)
			pattern_t, _ := mln_engine.cross_faded_paint_property_binder_interpolation_factor(
				&binders.fill_pattern,
				zoom,
			)
			drawable := Fill_Pattern_Drawable_UBO {
				pixel_coord_upper = pixel_coord_upper,
				pixel_coord_lower = pixel_coord_lower,
				tile_ratio        = tile_ratio,
				pattern_from_t    = pattern_t,
				pattern_to_t      = pattern_t,
				opacity_t         = opacity_t,
				color_t           = mln_engine.paint_property_binder_interpolation_factor(&binders.fill_color, zoom),
				corner_distance   = corner_distance,
				row_layout        = cached.row_layout,
			}
			faded := mln_style.evaluated_faded(&evaluated.fill_pattern)
			tlbr :: proc(bucket: mln_engine.Layer_Bucket(mln_style.Fill, Fill_Bucket), id: string) -> [4]f32 {
				position, found := mln_engine.layer_bucket_pattern(bucket, id)
				if !found {
					return {}
				}
				defer mln_engine.image_position_destroy(&position)
				return ([4]f32)(mln_engine.image_position_tlbr(&position))
			}
			pixel_ratio :: proc(bucket: mln_engine.Layer_Bucket(mln_style.Fill, Fill_Bucket), id: string) -> f32 {
				position, found := mln_engine.layer_bucket_pattern(bucket, id)
				if !found {
					return 1.0
				}
				defer mln_engine.image_position_destroy(&position)
				return position.pixel_ratio
			}
			from, to := faded.from.image_id, faded.to.image_id
			tile_props := Fill_Pattern_Tile_Props_UBO {
				pattern_from     = tlbr(bucket, from),
				pattern_to       = tlbr(bucket, to),
				sdf              = 1.0 if fill_bucket_is_sdf_pattern(bucket.bucket, layer_id) else 0.0,
				pixel_ratio_from = pixel_ratio(bucket, from),
				pixel_ratio_to   = pixel_ratio(bucket, to),
			}
			pattern_blocks = Fill_Blocks_Pattern{drawable, tile_props}
		}
	}

	return {
		projection = projection,
		zoom = zoom,
		corner_distance = corner_distance,
		opacity_t = opacity_t,
		binders = binders,
		row_layout = cached.row_layout,
		pattern = pattern_blocks,
	}
}

// The blocks of `draw`, the fill or the `outline`. `ok` is false for a pattern
// while the tile has no atlas.
@(private = "file", require_results)
fill_tile_uniforms_blocks :: proc(
	self: ^Fill_Tile_Uniforms,
	draw: ^Fill_Draw,
	outline: bool,
	res: ^mln_engine.Resources,
) -> (
	blocks: Fill_Blocks,
	ok: bool,
) {
	if pattern, has_pattern := self.pattern.?; has_pattern {
		texture_size: mln_gfx.Size
		if texture := mln_engine.objects_mesh_texture(&draw.mesh, res, IMAGE_SLOT); texture != nil {
			texture_size = mln_engine.resources_texture_size(res, texture)
		}
		// A pattern has nothing to sample before its tile has an atlas, and
		// the shaders divide by the atlas size.
		if texture_size.width == 0 || texture_size.height == 0 {
			return {}, false
		}
		pattern.tile_props.texsize = {f32(texture_size.width), f32(texture_size.height)}
		return Fill_Blocks(pattern), true
	}

	if outline {
		blocks = Fill_Outline_Drawable_UBO {
			outline_color_t = mln_engine.paint_property_binder_interpolation_factor(
				&self.binders.fill_outline_color,
				self.zoom,
			),
			opacity_t       = self.opacity_t,
			row_layout      = self.row_layout,
			corner_distance = self.corner_distance,
		}
	} else {
		blocks = Fill_Drawable_UBO {
			color_t         = mln_engine.paint_property_binder_interpolation_factor(
				&self.binders.fill_color,
				self.zoom,
			),
			opacity_t       = self.opacity_t,
			corner_distance = self.corner_distance,
			row_layout      = self.row_layout,
		}
	}
	return blocks, true
}

// The block of the layer's values that its draws share.
@(private = "file", require_results)
render_fill_layer_props :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill),
	frame: ^mln_engine.Layer_Frame,
) -> Fill_Evaluated_Props_UBO {
	evaluated := &layer.paint
	color := mln_style.FILL_PAINT_PROPERTIES_DEFAULT_FILL_COLOR
	outline_color := mln_style.FILL_PAINT_PROPERTIES_DEFAULT_FILL_OUTLINE_COLOR
	opacity := mln_style.FILL_PAINT_PROPERTIES_DEFAULT_FILL_OPACITY
	return {
		color = mln_style.color_to_premultiplied(mln_style.evaluated_constant_or(&evaluated.fill_color, color)),
		outline_color = mln_style.color_to_premultiplied(
			mln_style.evaluated_constant_or(&evaluated.fill_outline_color, outline_color),
		),
		opacity = mln_style.evaluated_constant_or(&evaluated.fill_opacity, opacity),
		fade = layer.crossfade.t,
		from_scale = layer.crossfade.from_scale,
		to_scale = layer.crossfade.to_scale,
		lighting_mix = layer_lighting_mix(frame, mln_style.evaluated_uniform(&evaluated.fill_lighting_mix)),
	}
}

// What the layer lays out: features with their patterns.
@(private = "file")
Input :: mln_engine.Features(Pattern_Layout(Fill_Layout_Spec), mln_style.Fill, Fill_Bucket)

// Not written after start.
@(private)
render_fill_layer_type := mln_engine.Layer_Type(Render_Fill_Layer, mln_style.Fill, Input, Fill_Tile) {
	style        = &mln_style.fill_style_layer_type,
	layout       = &fill_pattern_layout_type,
	TERRAIN      = mln_engine.On_Terrain_Drapes{},
	RETAIN_DRAWS = true,
	crossfades   = render_fill_layer_crossfades,
	new          = render_fill_layer_make,
	evaluate     = render_fill_layer_evaluate,
	shaders      = render_fill_layer_shaders,
	tile         = render_fill_layer_tile,
	prepare      = render_fill_layer_prepare,
	query_radius = render_fill_layer_query_radius,
	hit          = render_fill_layer_hit,
	destroy      = render_fill_layer_destroy,
	destroy_tile = fill_tile_destroy,
}

@(private = "file")
render_fill_layer_crossfades :: proc(values: ^mln_engine.Layer_Values(mln_style.Fill)) -> bool {
	pattern := &values.transitioning.fill_pattern
	return(
		!mln_style.transitioning_value_is_undefined(pattern) ||
		mln_style.transitioning_value_has_transition(pattern) \
	)
}

@(private = "file")
render_fill_layer_query_radius :: proc(
	data: mln_engine.Layer_Bucket(mln_style.Fill, Fill_Bucket),
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill),
) -> f32 {
	translate := mln_style.evaluated_uniform(&layer.paint.fill_translate)
	return linalg.length(translate)
}

@(private = "file")
render_fill_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Fill),
	allocator: runtime.Allocator,
) -> Render_Fill_Layer {
	return {}
}

// An undefined outline color is the fill color. The layer draws in the
// opaque pass too where it is opaque, and a drape by the map's bearing
// where it is translated in the viewport.
@(private = "file")
render_fill_layer_evaluate :: proc(
	self: ^Render_Fill_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Fill),
) -> mln_engine.Evaluation {
	evaluated := &cx.evaluated.paint
	transitioning := &cx.values.transitioning
	if mln_style.transitioning_value_is_undefined(&transitioning.fill_outline_color) {
		// The paint's memory is the evaluated layer's block's (`Evaluated_Layer`).
		allocator := cx.evaluated.arc.allocator
		outline_color := mln_style.evaluated_clone(&evaluated.fill_color, allocator)
		mln_style.evaluated_destroy(&evaluated.fill_outline_color, allocator)
		evaluated.fill_outline_color = outline_color
	}
	has_pattern := !mln_style.transitioning_value_is_undefined(&transitioning.fill_pattern)
	opaque := fills_opaque(has_pattern, evaluated)
	shows := mln_style.evaluated_uniform(&evaluated.fill_layer_opacity) > 0.0
	evaluation := mln_engine.EVALUATION_NONE
	if shows {
		evaluation = mln_engine.EVALUATION_OPAQUE if opaque else mln_engine.EVALUATION_TRANSLUCENT
	}
	translated := mln_style.evaluated_uniform(&evaluated.fill_translate) != {0.0, 0.0}
	evaluation.drapes_by_bearing =
		shows && mln_style.evaluated_uniform(&evaluated.fill_translate_anchor) == .Viewport && translated
	evaluation.drapes_by_zoom =
		shows &&
		(has_pattern ||
				translated ||
				.Zoom in
					(mln_style.evaluated_dependencies(&evaluated.fill_color) |
							mln_style.evaluated_dependencies(&evaluated.fill_outline_color) |
							mln_style.evaluated_dependencies(&evaluated.fill_opacity)))
	evaluation.lighting_mix = draped_lighting_mix(mln_style.evaluated_uniform(&evaluated.fill_lighting_mix))
	return evaluation
}

// The fills' shader and the outlines', where they draw, of the
// variant that reads the constant paint values from uniforms.
@(private = "file")
render_fill_layer_shaders :: proc(self: ^Render_Fill_Layer, cx: ^mln_engine.Shaders_Cx(mln_style.Fill)) {
	paint := &cx.values.evaluated.paint
	transitioning := &cx.values.transitioning
	pattern := !mln_style.transitioning_value_is_undefined(&transitioning.fill_pattern)
	rounds_corners := mln_style.rounds_corners(cx.values.style)
	outlines := outlines_of(&cx.res, pattern, rounds_corners)
	fill_program, outline_program := fill_programs(pattern, outlines, cx.res.context_.caps.binds_vertex_buffers)
	shaders := Fill_Shaders {
		uniforms       = fill_binders_uniforms(paint),
		source_only    = fill_binders_source_rows_for(paint),
		rounds_corners = rounds_corners,
		projection     = cx.projection,
	}
	outline_is_fill_color := mln_style.transitioning_value_is_undefined(&transitioning.fill_outline_color)
	do_outline := mln_style.evaluated_uniform(&paint.fill_antialias) && (!pattern || outline_is_fill_color)
	mln_engine.shaders_cx_add(cx, fill_shaders_key(&shaders, &cx.res, fill_program, false))
	lines := outlines == .Lines
	if !shader_tile_clip(&cx.res.context_.caps, cx.projection) || (do_outline && lines) {
		mln_engine.shaders_cx_add_clip_masks(cx)
	}
	if do_outline {
		mln_engine.shaders_cx_add(cx, fill_shaders_key(&shaders, &cx.res, outline_program, lines))
	}
	if composite_of_paint(paint) != nil {
		mln_engine.shaders_cx_add_composite(cx)
	}
}

// The draws of a tile's fill and outline, if its bucket has any to draw. Takes
// ownership of `previous`, which it destroys.
@(private = "file")
render_fill_layer_tile :: proc(
	self: ^Render_Fill_Layer,
	cx: ^mln_engine.Tile_Cx(mln_style.Fill),
	tile: mln_engine.Frame_Tile(Input),
	data: mln_engine.Layer_Bucket(mln_style.Fill, Fill_Bucket),
	previous: Maybe(Fill_Tile),
) -> Maybe(Fill_Tile) {
	previous := previous
	defer if dropped, ok := &previous.?; ok {
		fill_tile_destroy(dropped)
	}
	render_data, shown := mln_engine.frame_tile_data_for_pass(tile, .Translucent)
	if !shown {
		return nil
	}
	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	binders := mln_engine.layer_binders_get(&render_data.bucket.paint_property_binders, layer_id)
	if binders == nil {
		return nil
	}
	pattern := !mln_style.transitioning_value_is_undefined(&cx.values.transitioning.fill_pattern)
	outlines := outlines_of(&cx.res, pattern, render_data.bucket.rounds_corners)
	// The outlines draw as lines, or as quads on a device that draws no
	// `LINE_WIDTH` lines and rasterizes on the GPU.
	fill_program, outline_program := fill_programs(pattern, outlines, cx.res.context_.caps.binds_vertex_buffers)

	if outlines == .Instanced && self.outline_quad == nil {
		self.outline_quad = outline_quad_make(&cx.res)
	}
	if outlines == .Pulled && self.pulled_indexes == nil {
		self.pulled_indexes = mln_engine.resources_quad_indexes(&cx.res)
	}

	builder := Tile_Builder {
		fill_program          = fill_program,
		outline_program       = outline_program,
		pattern               = pattern,
		outline_is_fill_color = mln_style.transitioning_value_is_undefined(
			&cx.values.transitioning.fill_outline_color,
		),
		projection_variant    = cx.base.projection_variant,
		opaque                = fills_opaque(pattern, &cx.values.evaluated.paint),
	}
	if quad, ok := &self.outline_quad.?; ok && outlines == .Instanced {
		builder.outline_quad = quad
	}
	if indexes, ok := &self.pulled_indexes.?; ok && outlines == .Pulled {
		builder.pulled_indexes = indexes
	}
	return tile_builder_build(&builder, &cx.res, render_data, binders, &render_data.layer.paint)
}

// Pushes the frame's draws of the layer, those of each of its tiles.
@(private = "file")
render_fill_layer_prepare :: proc(
	self: ^Render_Fill_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Fill, Fill_Tile),
	render_tiles: []mln_engine.Frame_Tile(Input),
	out: ^mln_engine.Draws,
) {
	Tile_Draw :: struct {
		draw:      ^Maybe(Fill_Draw), // Borrowed: valid until the call returns.
		outline:   bool,
		opaque:    bool,
		tile_clip: bool,
	}

	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	layer := cx.values.evaluated
	can_tile_clip :=
		cx.res.context_.caps.shader_tile_clip &&
		!mln_engine.layer_frame_is_drape(cx.frame) &&
		!mln_engine.view_is_globe(cx.frame.view) &&
		!cx.frame.terrain
	shader_clips_all := can_tile_clip
	for tile in render_tiles {
		mask := &tile.tile.mask
		shader_clips_all &&= mln_engine.tile_mask_is_whole(mask) || mln_engine.tile_mask_is_empty(mask)
	}
	for tile in render_tiles {
		if mln_engine.tile_mask_is_empty(&tile.tile.mask) {
			continue
		}
		tile_id := mln_engine.frame_tile_draw_id(tile)
		tile_clip := can_tile_clip && mln_engine.tile_mask_is_whole(&tile.tile.mask)
		render_data := mln_engine.frame_tile_data_for_pass(tile, .Translucent) or_continue
		bucket := render_data.bucket
		binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer_id)
		if binders == nil {
			continue
		}
		changes, cached := mln_engine.tile_map_take_changes(cx.tiles, mln_engine.frame_tile_id(tile)) or_continue
		res := &cx.res
		// The fill turns opaque or translucent with the frame's values
		// when the mesh reads color and opacity from uniforms.
		fill_tile_update_opaque(cached, res, &layer.paint)
		if changes.paint && fill_binders_depends_on_feature_state(binders) {
			if rows, ok := &cached.rows.?; ok {
				mln_engine.feature_rows_update(rows, res, &binders.interleaved_vertex_buffer)
			}
		}

		uniforms := fill_tile_uniforms_make(
			layer_id,
			layer,
			mln_engine.overscaled_tile_id_to_unwrapped(tile_id),
			render_data,
			binders,
			cached,
			cx.frame,
		)
		tile_draws := [?]Tile_Draw {
			{&cached.fill, false, cached.opaque, tile_clip},
			{&cached.outline, true, false, tile_clip && !cached.hardware_line_outline},
		}
		// Where every tile clips in its shader, all fills draw before the outlines, so
		// that the two don't take turns with the depth range and pipeline. Where one
		// clips to stencil masks, a tile's two draws stay together and share its
		// stencil reference.
		fills_first := shader_clips_all && !cached.hardware_line_outline
		for tile_draw in tile_draws {
			draw := (&tile_draw.draw.?) or_continue
			mln_engine.objects_mesh_set_shader_define(&draw.mesh, res, FILL_PROGRAMS_TILE_CLIP, tile_draw.tile_clip)
			blocks := fill_tile_uniforms_blocks(&uniforms, draw, tile_draw.outline, res) or_continue
			// The draws draw in the order their meshes were made, those of
			// `fills_first` ahead of every other.
			order := mln_engine.objects_mesh_seq(&draw.mesh)
			if fills_first && !tile_draw.outline {
				order -= max(i64)
			}
			how := mln_engine.Draw {
				order = order,
				opaque = tile_draw.opaque,
				depth = mln_engine.Depth_Layer{sub_layer = draw.sub_layer, mask = draw.depth},
				clip = !tile_draw.tile_clip,
			}
			if atlases, has_atlases := &draw.atlases.?; has_atlases {
				atlas_binding_bind(atlases, &draw.mesh, res, cx.frame)
			}
			fill_blocks_push(blocks, &out.main, &draw.mesh, tile_id, &uniforms.projection, how)
		}
	}

	group := &out.main
	mln_engine.group_composite(group, composite_of_paint(&layer.paint))
	props := render_fill_layer_props(layer, cx.frame)
	mln_engine.group_block(group, &fill_evaluated_props_ubo_block, &props)
}

// Whether the query's region, moved against the fill's translation, meets the
// polygons.
@(private = "file")
render_fill_layer_hit :: proc(
	self: ^Render_Fill_Layer,
	values: ^mln_engine.Layer_Values(mln_style.Fill),
	region: ^mln_engine.Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> mln_engine.Hit {
	evaluated := &values.evaluated.paint
	translated_query_geometry, translated := mln_engine.translate_query_geometry(
		region.geometry,
		mln_style.evaluated_uniform(&evaluated.fill_translate),
		mln_style.evaluated_uniform(&evaluated.fill_translate_anchor),
		f32(-mln_engine.view_bearing_rad(region.view)),
		region.pixels_to_tile_units,
	)
	defer delete(translated_query_geometry)

	return mln_engine.hit_from_bool(
		mln_engine.polygon_intersects_multi_polygon(
			translated_query_geometry[:] if translated else region.geometry,
			geometry.rings[:],
		),
	)
}
