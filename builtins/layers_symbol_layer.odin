package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// A tile's draws read the bucket's layout vertices and copies of what
// placement lays out, which the draws of each of the bucket's buffers share,
// however many segments they draw apart. When placement, sorting or feature
// state change the bucket, the draw update copies just the affected attributes,
// triangle indices or paint rows. Both kinds of icon share their paint, including
// when only one is visible.

// The slots of the programs' textures that the draws bind, and the id of the
// buffer of the programs that read the rows from one.
//
// `port__layers__symbol__layer__const_asserts` looks them up in the programs.
@(private = "file")
GROUND_DEPTH_SLOT :: mln_gfx.Texture_Slot(2)
@(private = "file")
TEXTURE_SLOT :: mln_gfx.Texture_Slot(0)
@(private = "file")
TEXTURE_ICON_SLOT :: mln_gfx.Texture_Slot(1)
@(private)
SYMBOL_ROW_TEXTURE :: mln_gfx.Texture_Slot(3)
@(private)
SYMBOL_ROW_BUFFER :: mln_gfx.FIRST_VERTICES_ID

when ODIN_TEST {
	// The file's precomputed lookups, some of whose names other layer types' files
	// have too, for the test that looks them up again.
	@(private)
	SYMBOL_LAYER_GROUND_DEPTH_SLOT :: GROUND_DEPTH_SLOT
	@(private)
	SYMBOL_LAYER_TEXTURE_SLOT :: TEXTURE_SLOT
	@(private)
	SYMBOL_LAYER_TEXTURE_ICON_SLOT :: TEXTURE_ICON_SLOT
}

@(private)
Symbol_Type :: enum {
	Text,
	Icon_RGBA,
	Icon_SDF,
}

// The program of the symbols of this type, whose text has images in it or not
// (`has_text_images`), and which reads the rows from a buffer or a texture.
// Borrowed: static.
@(private = "file", require_results)
symbol_type_program :: proc(self: Symbol_Type, has_text_images, buffer: bool) -> ^mln_gfx.Program {
	switch {
	case self == .Text && has_text_images:
		return &programs_symbol_text_and_icon_buffer if buffer else &programs_symbol_text_and_icon
	case self == .Icon_RGBA:
		return &programs_symbol_icon_buffer if buffer else &programs_symbol_icon
	}
	return &programs_symbol_sdf_buffer if buffer else &programs_symbol_sdf
}

// The bucket's buffer of the symbols of this type. Borrowed: valid while
// `bucket` lives.
@(private = "file", require_results)
symbol_type_buffer :: proc(self: Symbol_Type, bucket: ^Symbol_Bucket) -> ^Buffer {
	switch self {
	case .Text:
		return &bucket.text
	case .Icon_RGBA:
		return &bucket.icon
	case .Icon_SDF:
		return &bucket.sdf_icon
	}
	return nil
}

// The per-world-copy placed buffer state of the symbols of this type; nil for
// nil `placed`. Borrowed: valid while `placed` is.
@(private = "file", require_results)
symbol_type_placed_buffer :: proc(self: Symbol_Type, placed: ^Symbol_Placement_State) -> ^Buffer_Placement_State {
	if placed == nil {
		return nil
	}
	switch self {
	case .Text:
		return &placed.text
	case .Icon_RGBA:
		return &placed.icon
	case .Icon_SDF:
		return &placed.sdf_icon
	}
	return nil
}

@(private)
Symbol_Property_Values :: struct {
	alignment:  Label_Alignment,
	// Whether the symbols' glyphs or icons are placed along their lines.
	along_line: bool,
}

// What a symbol draw draws, which its uniforms read.
@(private = "file")
Symbol_Draw_Data :: struct {
	// Whether the draw draws the symbols' halos, before their fills.
	halo:                      bool,
	// Whether the draw draws the symbols' fills.
	fill:                      bool,
	bucket_variable_placement: bool,
	row_layout:                u32,
	palette_layout:            u32,
	symbol_type:               Symbol_Type,
	alignment:                 Label_Alignment,
	along_line:                bool,
	text_fit:                  mln_style.Icon_Text_Fit_Type,
	is_offset:                 bool,
	// Whether the draw draws the icons that turn with the map, which have
	// triangles of their own.
	map_aligned:               bool,
	// The segment of those triangles the draw draws, for a layer that
	// sorts its features by key, or all of them (nil).
	segment:                   Maybe(int),
	// The sort key that orders the draw among those of all the layer's tiles,
	// 0 when the layer has no `symbol-sort-key`.
	sort_key:                  f32,
}

// The draw calls of the draw's part of `ranges`, one per segment of the triangles
// it draws of, without the empty ones. Each draws the triangles once for the halos, where the draw draws them, then once
// for the fills, as instances in that order, so the fills cover the
// halos. Returns memory from `allocator`; free it with `delete`, or give it to
// a mesh.
@(private = "file", require_results)
symbol_draw_data_ranges :: proc(
	self: ^Symbol_Draw_Data,
	ranges: []mln_engine.Draw_Range,
	allocator := context.allocator,
) -> [dynamic]mln_engine.Draw_Range {
	ranges := ranges
	if i, one := self.segment.?; one {
		ranges = ranges[i:][:1] if i < len(ranges) else nil
	}
	instance_count := u32(self.halo) + u32(self.fill)
	drawn := make([dynamic]mln_engine.Draw_Range, 0, len(ranges), allocator)
	for range in ranges {
		if range.index_count != 0 {
			range := range
			range.instance_count = instance_count
			append(&drawn, range)
		}
	}
	return drawn
}

// The values of the icons of `layout` that rotate in `rotation`.
@(private, require_results)
icon_property_values :: proc(
	layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated),
	rotation: Alignment,
) -> Symbol_Property_Values {
	return {
		alignment = label_alignment_icon(layout, rotation),
		along_line = rotation == .Map && mln_style.evaluated_uniform(&layout.symbol_placement) != .Point,
	}
}

@(private, require_results)
text_property_values :: proc(
	layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated),
) -> Symbol_Property_Values {
	return {
		alignment = label_alignment_text(layout),
		along_line = mln_style.evaluated_uniform(&layout.text_rotation_alignment) != .Viewport &&
		mln_style.evaluated_uniform(&layout.symbol_placement) != .Point,
	}
}

// Whether the vertex shader shifts the bucket's text to its variable anchors, so
// that its vertices change only when placement runs and not with the camera.
@(private, require_results)
uses_gpu_variable_anchors :: proc(bucket: ^Symbol_Bucket) -> bool {
	layout := &bucket.layout.symbol_layout_properties
	if mln_style.evaluated_uniform(&layout.symbol_placement) != .Point ||
	   !symbol_bucket_has_variable_text_anchors(bucket) ||
	   !symbol_bucket_has_text_data(bucket) {
		return false
	}
	alignment := label_alignment_text(layout)
	fit_icons :=
		mln_style.evaluated_uniform(&layout.icon_text_fit) != .None &&
		(symbol_bucket_has_icon_data(bucket) || symbol_bucket_has_sdf_icon_data(bucket))
	return alignment.pitch == .Viewport && alignment.rotation == .Viewport && !fit_icons
}

// The attributes of the layout vertices (`Symbol_Layout_Vertex`).
//
// A binding borrows it, and the next four, as it is
// (`mln_engine.vertex_binding_make`).
@(private = "file", rodata)
layout_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos_offset", format = .Short4, offset = u32(offset_of(Symbol_Layout_Vertex, a1))},
	{name = "data", format = .U_Short4, offset = u32(offset_of(Symbol_Layout_Vertex, a2))},
	{name = "pixeloffset", format = .Short4, offset = u32(offset_of(Symbol_Layout_Vertex, a3))},
	{name = "tex_origin", format = .U_Short2, offset = u32(offset_of(Symbol_Layout_Vertex, a4))},
}

// The symbols' heights: the layout vertices' `symbol-height-offset`s, or those
// placement gave them over the ground (`elevation_attributes`), an `f32` a vertex.
@(private = "file", rodata)
height_offset_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "height_offset", format = .Float, offset = u32(offset_of(Symbol_Layout_Vertex, a5))},
}

@(private = "file", rodata)
elevation_attributes := [?]mln_engine.Vertex_Attribute{{name = "height_offset", format = .Float}}

@(private = "file", rodata)
projected_pos_attributes := [?]mln_engine.Vertex_Attribute{{name = "projected_pos", format = .Float4}}

@(private = "file", rodata)
fade_opacity_attributes := [?]mln_engine.Vertex_Attribute{{name = "fade_opacity", format = .Float}}

// The size of a layout vertex.
@(private = "file")
LAYOUT_SIZE :: u32(size_of(Symbol_Layout_Vertex))

// Layout vertices and optional feature indices, with the positions, opacities and
// heights supplied by placement.
//
// Free them with `symbol_vertices_destroy`.
@(private = "file")
Symbol_Vertices :: struct {
	features:  Maybe(mln_engine.Vertex_Binding), // Owned.
	layout:    Maybe(mln_engine.Vertex_Binding), // Owned.
	// The heights: the layout vertices', or `elevation`'s.
	height:    Maybe(mln_engine.Vertex_Binding), // Owned.
	projected: Maybe(mln_engine.Vertex_Binding), // Owned.
	opacity:   Maybe(mln_engine.Vertex_Binding), // Owned.
	// The heights over the ground, where placement gives them.
	elevation: Maybe(mln_engine.Vertex_Buffer), // Owned.
}

@(private = "file")
symbol_vertices_destroy :: proc(self: ^Symbol_Vertices) {
	set_binding(&self.features, nil)
	set_binding(&self.layout, nil)
	set_binding(&self.height, nil)
	set_binding(&self.projected, nil)
	set_binding(&self.opacity, nil)
	if elevation, ok := &self.elevation.?; ok {
		mln_engine.vertex_buffer_destroy(elevation)
	}
	self^ = {}
}

// Destroys the binding that `held` has and puts `binding` there, whose
// ownership it takes.
@(private = "file")
set_binding :: proc(held: ^Maybe(mln_engine.Vertex_Binding), binding: Maybe(mln_engine.Vertex_Binding)) {
	if old, ok := &held.?; ok {
		mln_engine.vertex_binding_destroy(old)
	}
	held^ = binding
}

// A new handle of the buffer that `held`'s binding reads, nil without one. Free
// it with `mln_engine.vertex_buffer_destroy`.
@(private = "file", require_results)
binding_buffer :: proc(held: ^Maybe(mln_engine.Vertex_Binding)) -> Maybe(mln_engine.Vertex_Buffer) {
	if binding, ok := &held.?; ok {
		return mln_engine.vertex_buffer_clone(&binding.buffer)
	}
	return nil
}

// The vertices of `buffer`'s symbols, through `res`, including the row indices of
// data-driven paint where the draws are `indexed`. Not ok where the bucket's
// upload kept no such indices. `placed` is nil where placement gave none, here and
// below. Free the vertices with `symbol_vertices_destroy`.
@(private = "file", require_results)
symbol_vertices_make :: proc(
	res: ^mln_engine.Resources,
	geometry: ^mln_engine.Bucket_Geometry,
	buffer: ^Buffer,
	placed: ^Buffer_Placement_State,
	layer_id: string,
	indexed: bool,
) -> (
	vertices: Symbol_Vertices,
	ok: bool,
) {
	if indexed {
		features := mln_engine.bucket_vertices(geometry, &buffer.features) or_return
		defer mln_engine.vertex_buffer_destroy(&features)
		vertices.features = mln_engine.vertex_binding_of(
			mln_engine.Feature_Row_Vertex,
			&features,
			mln_engine.feature_row_vertex_attributes[:],
		)
	}
	if layout_data, has_layout := mln_engine.bucket_vertices(geometry, &buffer.attribute_data); has_layout {
		defer mln_engine.vertex_buffer_destroy(&layout_data)
		vertices.layout = mln_engine.vertex_binding_make(&layout_data, LAYOUT_SIZE, layout_attributes[:])
		vertices.height = mln_engine.vertex_binding_make(&layout_data, LAYOUT_SIZE, height_offset_attributes[:])
	}
	symbol_vertices_set_projected_pos(&vertices, res, buffer, placed, layer_id)
	symbol_vertices_set_fade_opacity(&vertices, res, buffer, placed)
	symbol_vertices_set_elevation(&vertices, res, geometry, buffer, placed)
	return vertices, true
}

// The most bindings that symbols' vertices have.
@(private = "file")
SYMBOL_VERTICES_BINDINGS :: 5

// What the draws bind of the vertices, in `buf`: those they have of `features`,
// `layout`, `height`, `projected` and `opacity`. Borrowed: valid until the
// vertices change.
@(private = "file", require_results)
symbol_vertices_bindings :: proc(
	self: ^Symbol_Vertices,
	buf: ^[SYMBOL_VERTICES_BINDINGS]^mln_engine.Vertex_Binding,
) -> []^mln_engine.Vertex_Binding {
	held := [SYMBOL_VERTICES_BINDINGS]^Maybe(mln_engine.Vertex_Binding) {
		&self.features,
		&self.layout,
		&self.height,
		&self.projected,
		&self.opacity,
	}
	count := 0
	for binding in held {
		if found, ok := &binding.?; ok {
			buf[count] = found
			count += 1
		}
	}
	return buf[:count]
}

// Sets the symbols' heights to the heights placement gave them over the
// ground, or, where it gave none, to their `symbol-height-offset`s.
// Returns whether that changed what the draws bind.
@(private = "file")
symbol_vertices_set_elevation :: proc(
	self: ^Symbol_Vertices,
	res: ^mln_engine.Resources,
	geometry: ^mln_engine.Bucket_Geometry,
	buffer: ^Buffer,
	placed: ^Buffer_Placement_State,
) -> bool {
	elevations := placed.elevation_attribute_data[:] if placed != nil else nil
	if len(elevations) != 0 {
		if elevation, new_buffer := place(res, elevations, &self.elevation); new_buffer {
			defer mln_engine.vertex_buffer_destroy(&elevation)
			set_binding(
				&self.height,
				mln_engine.vertex_binding_make(&elevation, u32(size_of(f32)), elevation_attributes[:]),
			)
			return true
		}
	} else if elevation, ok := &self.elevation.?; ok {
		mln_engine.vertex_buffer_destroy(elevation)
		self.elevation = nil
		if layout_data, has_layout := mln_engine.bucket_vertices(geometry, &buffer.attribute_data); has_layout {
			defer mln_engine.vertex_buffer_destroy(&layout_data)
			set_binding(
				&self.height,
				mln_engine.vertex_binding_make(&layout_data, LAYOUT_SIZE, height_offset_attributes[:]),
			)
			return true
		}
	}
	return false
}

// Sets the dynamic layout vertices, which placement updates: the
// layer's own when it has them. Returns whether that changed what the
// draws bind.
@(private = "file")
symbol_vertices_set_projected_pos :: proc(
	self: ^Symbol_Vertices,
	res: ^mln_engine.Resources,
	buffer: ^Buffer,
	placed: ^Buffer_Placement_State,
	layer_id: string,
) -> bool {
	vertex_buf := binding_buffer(&self.projected)
	defer if held, ok := &vertex_buf.?; ok {
		mln_engine.vertex_buffer_destroy(held)
	}
	data := buffer_placement_state_dynamic_attribute_data(placed, layer_id) if placed != nil else nil
	fallback: []Symbol_Dynamic_Layout_Vertex
	defer delete(fallback, context.allocator)
	if len(data) == 0 && len(buffer.placed_symbols) != 0 {
		fallback = buffer_default_dynamic_attributes(buffer)
		data = fallback
	}
	projected, new_buffer := place(res, data, &vertex_buf)
	if !new_buffer {
		return false
	}
	defer mln_engine.vertex_buffer_destroy(&projected)
	size := u32(size_of(Symbol_Dynamic_Layout_Vertex))
	set_binding(&self.projected, mln_engine.vertex_binding_make(&projected, size, projected_pos_attributes[:]))
	return true
}

// Sets the opacity vertices, which placement updates. Returns whether
// that changed what the draws bind.
@(private = "file")
symbol_vertices_set_fade_opacity :: proc(
	self: ^Symbol_Vertices,
	res: ^mln_engine.Resources,
	buffer: ^Buffer,
	placed: ^Buffer_Placement_State,
) -> bool {
	vertex_buf := binding_buffer(&self.opacity)
	defer if held, ok := &vertex_buf.?; ok {
		mln_engine.vertex_buffer_destroy(held)
	}
	data := placed.opacity_attribute_data[:] if placed != nil else nil
	fallback: []Symbol_Opacity_Vertex
	defer delete(fallback)
	if len(data) == 0 && !mln_engine.geometry_list_is_empty(&buffer.attribute_data) {
		fallback = make([]Symbol_Opacity_Vertex, mln_engine.geometry_list_len(&buffer.attribute_data))
		slice.fill(fallback, symbol_bucket_opacity_attributes(true, 1.0))
		data = fallback
	}
	opacity, new_buffer := place(res, data, &vertex_buf)
	if !new_buffer {
		return false
	}
	defer mln_engine.vertex_buffer_destroy(&opacity)
	size := u32(size_of(Symbol_Opacity_Vertex))
	set_binding(&self.opacity, mln_engine.vertex_binding_make(&opacity, size, fade_opacity_attributes[:]))
	return true
}

// What the draws of one of a tile's bucket's buffers share, however many
// segments they draw apart: the vertices they read, which a refresh copies
// what placement changed into once for all of them, the indices of their
// triangles, and the shader that reads their paint.
//
// Free them with `shared_vertices_destroy`.
@(private = "file")
Shared_Vertices :: struct {
	vertices:       Symbol_Vertices, // Owned.
	shader:         mln_gfx.Shader_Key, // Owned.
	row_layout:     u32,
	palette_layout: u32,
	// Visible triangles in draw order, separately for each alignment, once a
	// draw needs them.
	indexes:        [2]Maybe(Symbol_Indexes), // Owned.
	// Counts the changes to what `vertices` bind, which a draw binds again
	// when it draws next.
	revision:       u32,
}

@(private = "file")
shared_vertices_destroy :: proc(self: ^Shared_Vertices) {
	symbol_vertices_destroy(&self.vertices)
	mln_gfx.shader_key_destroy(&self.shader)
	for &held in self.indexes {
		if indexes, ok := &held.?; ok {
			symbol_indexes_destroy(indexes)
		}
	}
	self^ = {}
}

// The visible quads, with a range per original segment so that sorted draws and
// both halo and fill passes can share the same index buffer. Free them with
// `symbol_indexes_destroy`.
@(private = "file")
Symbol_Indexes :: struct {
	buffer: mln_engine.Index_Buffer, // Owned.
	ranges: [dynamic]mln_engine.Draw_Range, // Owned.
	// Whether the triangles changed since: the next draw that needs them writes
	// them over `buffer`.
	dirty:  bool,
}

@(private = "file")
symbol_indexes_destroy :: proc(self: ^Symbol_Indexes) {
	mln_engine.store_shared_destroy(&self.buffer)
	delete(self.ranges)
	self^ = {}
}

// Copies `changes` of the bucket's `buffer` into the vertices.
@(private = "file")
shared_vertices_refresh :: proc(
	self: ^Shared_Vertices,
	res: ^mln_engine.Resources,
	cx: ^Refresh_Cx,
	buffer: ^Buffer,
	placed: ^Buffer_Placement_State,
	changes: mln_engine.Bucket_Changes,
) {
	vertices := &self.vertices
	rebound := false
	if changes.dynamic_ {
		rebound |= symbol_vertices_set_projected_pos(vertices, res, buffer, placed, cx.layer_id)
	}
	if changes.opacity {
		rebound |= symbol_vertices_set_fade_opacity(vertices, res, buffer, placed)
		rebound |= symbol_vertices_set_elevation(vertices, res, cx.geometry, buffer, placed)
	}
	if rebound {
		self.revision += 1
	}
}

// The indices of the visible triangles of `buffer` that `draw` draws of, which the
// draws share, and its draw calls. The indices are a new handle: the caller drops
// it with `mln_engine.store_shared_destroy`, and frees the ranges with `delete`, or
// gives both to a mesh.
@(private = "file", require_results)
shared_vertices_indexes :: proc(
	self: ^Shared_Vertices,
	res: ^mln_engine.Resources,
	buffer: ^Buffer,
	placed: ^Buffer_Placement_State,
	draw: ^Symbol_Draw_Data,
) -> (
	mln_engine.Index_Buffer,
	[dynamic]mln_engine.Draw_Range,
) {
	held := &self.indexes[int(draw.map_aligned)]
	existing, has_existing := &held.?
	if !has_existing || existing.dirty {
		triangles := buffer_triangles(buffer, draw.map_aligned)
		source := triangles.indexes[:]
		opacity: []Symbol_Opacity_Vertex
		if placed != nil {
			source = buffer_placement_state_indexes(placed, buffer, draw.map_aligned)
			opacity = placed.opacity_attribute_data[:]
		}
		visible, ranges := triangles_visible_indexes(triangles, source, opacity)
		defer delete(visible)
		if has_existing && mln_engine.resources_update_indexes(res, &existing.buffer, visible[:]) {
			delete(existing.ranges)
			existing.ranges = ranges
			existing.dirty = false
		} else {
			if has_existing {
				symbol_indexes_destroy(existing)
			}
			held^ = Symbol_Indexes {
				buffer = mln_engine.resources_dynamic_indexes(res, visible[:], len(source)),
				ranges = ranges,
			}
		}
	}
	indexes, _ := &held.?
	return mln_engine.store_shared_clone(&indexes.buffer), symbol_draw_data_ranges(draw, indexes.ranges[:])
}

// Puts a copy of `vertices`, which placement updates, into `placed`, the
// vertices that a draw reads, where they are as many, so that the upload
// writes them over their buffer, or else into a buffer of their own, which
// `placed` then holds, and which this returns: a new handle, which the caller
// drops with `mln_engine.vertex_buffer_destroy`.
@(private = "file")
place :: proc(
	res: ^mln_engine.Resources,
	vertices: []$V,
	placed: ^Maybe(mln_engine.Vertex_Buffer),
) -> (
	buffer: mln_engine.Vertex_Buffer,
	ok: bool,
) {
	held, has_held := &placed.?
	if has_held && mln_engine.resources_update_vertices(res, held, vertices) {
		return {}, false
	}
	buffer = mln_engine.resources_dynamic_vertices(res, vertices)
	if has_held {
		mln_engine.vertex_buffer_destroy(held)
	}
	placed^ = mln_engine.vertex_buffer_clone(&buffer)
	return buffer, true
}

// A draw the layer keeps of a tile: the halo or the fill of the text or the
// icons of one of the bucket's buffers, or of one of its segments. Free it with
// `symbol_draw_destroy`.
@(private = "file")
Symbol_Draw :: struct {
	mesh:    mln_engine.Objects_Mesh, // Owned.
	// Gives the mesh the textures of its tile's atlases before each frame
	// draws it.
	atlases: Atlas_Binding, // Owned.
	data:    Symbol_Draw_Data,
	// Whether placement shows any of the draw's symbols. A draw that shows
	// none doesn't draw, and doesn't copy the bucket's attributes again
	// until it shows some.
	visible: bool,
	// The `revision` of the shared vertices (`Shared_Vertices`) that the mesh
	// binds.
	bound:   u32,
	// What the refresh under way copies into the draw.
	changes: mln_engine.Bucket_Changes,
}

@(private = "file")
symbol_draw_destroy :: proc(self: ^Symbol_Draw) {
	mln_engine.objects_mesh_destroy(&self.mesh)
	atlas_binding_destroy(&self.atlases)
	self^ = {}
}

// What the layer keeps of a tile: its draws, as they were built for the
// tile's bucket, and what the draws of each of its buffers share.
//
// Free it with `symbol_tile_destroy`.
@(private)
Symbol_Tile :: struct {
	text_rows: Maybe(mln_engine.Feature_Rows), // Owned.
	icon_rows: Maybe(mln_engine.Feature_Rows), // Owned.
	draws:     [dynamic]Symbol_Draw, // Owned.
	// What the draws of the text, the icons and the SDF icons share, by
	// `Symbol_Type`; nil for a kind that the tile doesn't draw.
	shared:    [Symbol_Type]^Shared_Vertices, // Owned.
}

@(private = "file")
symbol_tile_destroy :: proc(self: ^Symbol_Tile) {
	for held in ([2]^Maybe(mln_engine.Feature_Rows){&self.text_rows, &self.icon_rows}) {
		if rows, ok := &held.?; ok {
			mln_engine.feature_rows_destroy(rows)
		}
	}
	support.destroy_list(&self.draws, symbol_draw_destroy)
	for shared in self.shared {
		if shared != nil {
			shared_vertices_destroy(shared)
			free(shared)
		}
	}
	self^ = {}
}

// The size of the texture `mesh` binds at `slot`, zero for none.
@(private = "file", require_results)
texture_size :: proc(
	res: ^mln_engine.Resources,
	mesh: ^mln_engine.Objects_Mesh,
	slot: mln_gfx.Texture_Slot,
) -> [2]f32 {
	texture := mln_engine.objects_mesh_texture(mesh, res, slot)
	if texture == nil {
		return {}
	}
	size := mln_engine.resources_texture_size(res, texture)
	return {f32(size.width), f32(size.height)}
}

// The tile bucket and dirty flags for refreshing draws.
// Stack-built; what it points at is borrowed: valid until the refresh ends.
@(private = "file")
Refresh_Cx :: struct {
	geometry: ^mln_engine.Bucket_Geometry,
	bucket:   ^Symbol_Bucket,
	placed:   ^Symbol_Placement_State, // nil before placement.
	layer_id: string,
	refresh:  mln_engine.Bucket_Changes,
}

// The segments of `triangles` that a draw of `segment`, or of all of them (nil),
// draws: none for a segment past them. Borrowed: valid until `triangles`
// changes.
@(private = "file", require_results)
drawn_segments :: proc(triangles: ^Triangles, segment: Maybe(int)) -> []Segment_Base {
	i, one := segment.?
	if !one {
		return triangles.segments[:]
	}
	return triangles.segments[i:][:1] if i < len(triangles.segments) else nil
}

// Copies again what placement, sorting or feature state changed of the
// bucket into the tile's draws that show any symbols: into the vertices
// they share, once for the draws of each buffer, and their triangles.
@(private = "file")
symbol_tile_refresh :: proc(self: ^Symbol_Tile, res: ^mln_engine.Resources, cx: ^Refresh_Cx) {
	has_variable_placement := cx.placed != nil && cx.placed.has_variable_placement
	for &draw in self.draws {
		// This property can be set after the initial appearance of the
		// tile, as part of the layout process.
		draw.data.bucket_variable_placement = has_variable_placement
	}
	if !mln_engine.bucket_changes_any(cx.refresh) {
		return
	}

	if cx.refresh.paint {
		if paint, ok := mln_style.sorted_map_get(&cx.bucket.paint_properties, cx.layer_id); ok {
			if rows, held := &self.text_rows.?; held {
				mln_engine.feature_rows_update(rows, res, &paint.text_binders.interleaved_vertex_buffer)
			}
			if rows, held := &self.icon_rows.?; held {
				mln_engine.feature_rows_update(rows, res, &paint.icon_binders.interleaved_vertex_buffer)
			}
		}
	}

	// The triangles changed for the draws that show no symbols
	// too, which write the new indices over the shared ones once they show some.
	if cx.refresh.sort {
		for shared in self.shared {
			if shared == nil {
				continue
			}
			for &held_indexes in shared.indexes {
				if indexes, ok := &held_indexes.?; ok {
					indexes.dirty = true
				}
			}
		}
	}

	// What changed for each draw: nothing for one that shows no
	// symbols, and everything for one that showed none before.
	changes: [Symbol_Type]mln_engine.Bucket_Changes
	for &draw in self.draws {
		buffer := symbol_type_buffer(draw.data.symbol_type, cx.bucket)
		placed_buf := symbol_type_placed_buffer(draw.data.symbol_type, cx.placed)
		was_visible := draw.visible
		if cx.refresh.opacity || cx.refresh.sort {
			opacities := placed_buf.opacity_attribute_data[:] if placed_buf != nil else nil
			draw.visible = buffer_segment_has_visible_vertices(
				buffer,
				opacities,
				draw.data.map_aligned,
				draw.data.segment,
			)
		}
		if !draw.visible {
			draw.changes = {}
		} else if was_visible {
			draw.changes = cx.refresh
		} else {
			draw.changes = mln_engine.BUCKET_CHANGES_ALL
		}
		mln_engine.bucket_changes_bitor_assign(&changes[draw.data.symbol_type], draw.changes)
	}

	for shared, kind in self.shared {
		if shared != nil && mln_engine.bucket_changes_any(changes[kind]) {
			shared_vertices_refresh(
				shared,
				res,
				cx,
				symbol_type_buffer(kind, cx.bucket),
				symbol_type_placed_buffer(kind, cx.placed),
				changes[kind],
			)
		}
	}

	for &draw in self.draws {
		kind := draw.data.symbol_type
		draw_changes := draw.changes
		draw.changes = {}
		shared := self.shared[kind]
		if shared == nil || !mln_engine.bucket_changes_any(draw_changes) {
			continue
		}
		if draw.bound != shared.revision {
			buf: [SYMBOL_VERTICES_BINDINGS]^mln_engine.Vertex_Binding
			mln_engine.objects_mesh_set_vertices(&draw.mesh, res, symbol_vertices_bindings(&shared.vertices, &buf))
			draw.bound = shared.revision
		}
		buffer := symbol_type_buffer(kind, cx.bucket)
		placed_buf := symbol_type_placed_buffer(kind, cx.placed)
		if draw_changes.sort {
			indexes, ranges := shared_vertices_indexes(shared, res, buffer, placed_buf, &draw.data)
			mln_engine.objects_mesh_replace_indexes(&draw.mesh, res, indexes, ranges)
		}
	}
}

// What orders the frame's draws of all the layer's tiles.
@(private)
Draw_Order_Key :: struct {
	sort_key: f32,
	is_text:  bool,
	tile_id:  mln_engine.Unwrapped_Tile_ID,
}

// At equal keys, text draws over icons, and tiles follow the order of their ids.
// A stable sort keeps the order of a tile's draws that are equal here.
@(private, require_results)
draw_order_key_cmp :: proc(self, other: Draw_Order_Key) -> slice.Ordering {
	if order := compare_sort_keys(self.sort_key, other.sort_key); order != .Equal {
		return order
	}
	if self.is_text != other.is_text {
		return .Greater if self.is_text else .Less
	}
	return mln_engine.unwrapped_tile_id_cmp(self.tile_id, other.tile_id)
}

// One of the frame's draws: `draw`, which the layer keeps of the frame's tile of
// the index `tile_index`.
@(private)
Ordered_Draw :: struct {
	key:        Draw_Order_Key,
	tile_index: int,
	draw:       ^Symbol_Draw, // Borrowed: valid during the layer's prepare.
}

// Sorts `draws` into the order that they draw in.
@(private)
sort_ordered_draws :: proc(draws: []Ordered_Draw) {
	slice.stable_sort_by_cmp(draws, proc(a, b: Ordered_Draw) -> slice.Ordering {
		return draw_order_key_cmp(a.key, b.key)
	})
}

// Make it with `render_symbol_layer_make`; free it with
// `render_symbol_layer_destroy`.
@(private)
Render_Symbol_Layer :: struct {
	// The frame's draws that show symbols, which `collect_visible_draws` adds
	// and `render_symbol_layer_push_draws` sorts, kept from frame to frame for
	// their memory.
	ordered_draws: [dynamic]Ordered_Draw, // Owned.

	// The passes the layer's draws were built for.
	draws_passes:  mln_engine.Passes,
}

@(private = "file")
render_symbol_layer_destroy :: proc(self: ^Render_Symbol_Layer) {
	delete(self.ordered_draws)
	self^ = {}
}

// The matrices of the draws of the tiles of one zoom in one alignment.
@(private = "file")
Cached_Symbol_Matrices :: struct {
	zoom:                 u8,
	alignment:            Label_Alignment,
	identity_label_plane: bool,
	label_plane:          [16]f32,
	coord:                [16]f32,
}

// A `text-translate` or `icon-translate` and its anchor.
@(private = "file")
Cached_Translate :: struct {
	value:  [2]f32,
	anchor: mln_style.Translate_Anchor_Type,
}

// What the draws of a layer's tiles share in a frame: the values that are the
// same for all of them, and the last matrices, paint and size, which the next
// draw mostly needs again.
//
// Stack-built; its pointers are borrowed: valid while the draws are pushed.
@(private = "file")
Draw_Uniforms_Cache :: struct {
	layer_id:         string,
	zoom:             f32,
	pitched_scale:    f32,
	// The gamma scale of labels pitched with the map.
	map_gamma_scale:  f32,
	text_translate:   Cached_Translate,
	icon_translate:   Cached_Translate,
	matrices:         Maybe(Cached_Symbol_Matrices),
	// nil before the first bucket.
	paint_properties: ^Paint_Properties,
	paint_bucket:     mln_engine.Simple_Identity,
	size:             Maybe(Zoom_Evaluated_Size),
	size_bucket:      mln_engine.Simple_Identity,
	size_is_text:     bool,
}

// Borrows `layer_id`.
@(private = "file", require_results)
draw_uniforms_cache_make :: proc(
	layer_id: string,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Symbol),
	state: ^mln_engine.View,
) -> Draw_Uniforms_Cache {
	paint := &layer.paint
	return {
		layer_id = layer_id,
		zoom = f32(mln_engine.view_zoom(state)),
		pitched_scale = f32(mln_engine.projection_map_aligned_scale(mln_engine.view_projection(state), state)),
		map_gamma_scale = f32(
			math.cos(mln_engine.view_pitch(state)) * mln_engine.view_camera_to_center_distance(state),
		),
		text_translate = {
			mln_style.evaluated_uniform(&paint.text_translate),
			mln_style.evaluated_uniform(&paint.text_translate_anchor),
		},
		icon_translate = {
			mln_style.evaluated_uniform(&paint.icon_translate),
			mln_style.evaluated_uniform(&paint.icon_translate_anchor),
		},
	}
}

// The layer's paint in `bucket`; not ok where the bucket holds none. Borrowed:
// valid while `bucket` is.
@(private = "file", require_results)
draw_uniforms_cache_paint_properties :: proc(
	self: ^Draw_Uniforms_Cache,
	bucket_id: mln_engine.Simple_Identity,
	bucket: ^Symbol_Bucket,
) -> (
	paint: ^Paint_Properties,
	ok: bool,
) {
	if self.paint_properties == nil || self.paint_bucket != bucket_id {
		paint = mln_style.sorted_map_get(&bucket.paint_properties, self.layer_id) or_return
		self.paint_properties, self.paint_bucket = paint, bucket_id
	}
	return self.paint_properties, true
}

// The text or the icon size of `bucket` at the zoom of `state`.
@(private = "file", require_results)
draw_uniforms_cache_size :: proc(
	self: ^Draw_Uniforms_Cache,
	bucket_id: mln_engine.Simple_Identity,
	bucket: ^Symbol_Bucket,
	is_text: bool,
	state: ^mln_engine.View,
) -> Zoom_Evaluated_Size {
	if size, ok := self.size.?; ok && self.size_bucket == bucket_id && self.size_is_text == is_text {
		return size
	}
	size_binder := &bucket.text_size_binder if is_text else &bucket.icon_size_binder
	size := symbol_size_binder_evaluate_for_zoom(size_binder, mln_engine.view_zoom(state))
	self.size, self.size_bucket, self.size_is_text = size, bucket_id, is_text
	return size
}

// The matrices of a draw of the tile `tile_id`, its label plane the identity
// where `identity_label_plane`.
@(private = "file", require_results)
draw_uniforms_cache_matrices :: proc(
	self: ^Draw_Uniforms_Cache,
	tile_id: mln_engine.Unwrapped_Tile_ID,
	alignment: Label_Alignment,
	identity_label_plane: bool,
	state: ^mln_engine.View,
) -> ^Cached_Symbol_Matrices {
	zoom := tile_id.canonical.z
	if held, ok := &self.matrices.?;
	   ok && held.zoom == zoom && held.alignment == alignment && held.identity_label_plane == identity_label_plane {
		return held
	}
	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(tile_id, 1.0, self.zoom)
	label_plane := linalg.MATRIX4F64_IDENTITY
	if !identity_label_plane {
		label_plane = label_plane_matrix(alignment, state, pixels_to_tile_units)
	}
	gl_coord := gl_coord_matrix(alignment, state, pixels_to_tile_units)
	self.matrices = Cached_Symbol_Matrices {
		zoom                 = zoom,
		alignment            = alignment,
		identity_label_plane = identity_label_plane,
		label_plane          = glam.mat4_to_cols_array(glam.d_mat4_as_mat4(label_plane)),
		coord                = glam.mat4_to_cols_array(glam.d_mat4_as_mat4(gl_coord)),
	}
	held, _ := &self.matrices.?
	return held
}

// The blocks and the projection of `draw`, of the tile `tile_id` and its
// `bucket`, in `frame`, with the textures of `res`, and `cache`, the values of the
// layer that the tiles share. Not ok where the bucket holds no paint of the
// layer's.
@(private = "file", require_results)
render_symbol_layer_uniforms :: proc(
	cache: ^Draw_Uniforms_Cache,
	tile_id: mln_engine.Overscaled_Tile_ID,
	bucket_id: mln_engine.Simple_Identity,
	bucket: ^Symbol_Bucket,
	draw: ^Symbol_Draw,
	frame: ^mln_engine.Layer_Frame,
	res: ^mln_engine.Resources,
) -> (
	drawable: Symbol_Drawable_UBO,
	projection: mln_gfx.Projection_UBO,
	ok: bool,
) {
	state := frame.view
	zoom := cache.zoom
	paint_properties := draw_uniforms_cache_paint_properties(cache, bucket_id, bucket) or_return

	data := &draw.data
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile_id)
	is_text := data.symbol_type == .Text

	translate := &cache.text_translate if is_text else &cache.icon_translate
	projection = mln_engine.tile_projection_ubo(unwrapped, frame, mln_engine.TILE_TRANSFORM_NONE)
	// The translation stays out of the matrices on every projection: the
	// shader adds it to point anchors, and placement to the positions it
	// lays out (variable anchors, line labels), so it applies once.
	tile_translation := mln_engine.render_tile_tile_unit_translation(
		unwrapped,
		translate.value,
		translate.anchor,
		state,
	)

	alignment := data.alignment
	along_line := data.along_line
	has_variable_placement := data.bucket_variable_placement && (is_text || data.text_fit != .None)
	gpu_variable_placement := has_variable_placement && is_text && uses_gpu_variable_anchors(bucket)
	matrices := draw_uniforms_cache_matrices(
		cache,
		unwrapped,
		alignment,
		along_line || (has_variable_placement && !gpu_variable_placement),
		state,
	)

	// Line labels rotate as their placement projects them along their
	// lines (`reproject_line_labels`). Pitched point labels rotate with
	// the label plane matrix's projection. Unpitched point labels need
	// their rotation applied after projection.
	rotate_in_shader := alignment.rotation == .Map && alignment.pitch == .Viewport && !along_line

	size := draw_uniforms_cache_size(cache, bucket_id, bucket, is_text, state)

	fill_color_t, halo_color_t, opacity_t, halo_width_t, halo_blur_t: f32
	if is_text {
		b := &paint_properties.text_binders
		fill_color_t = mln_engine.paint_property_binder_interpolation_factor(&b.text_color, zoom)
		halo_color_t = mln_engine.paint_property_binder_interpolation_factor(&b.text_halo_color, zoom)
		opacity_t = mln_engine.paint_property_binder_interpolation_factor(&b.text_opacity, zoom)
		halo_width_t = mln_engine.paint_property_binder_interpolation_factor(&b.text_halo_width, zoom)
		halo_blur_t = mln_engine.paint_property_binder_interpolation_factor(&b.text_halo_blur, zoom)
	} else {
		b := &paint_properties.icon_binders
		fill_color_t = mln_engine.paint_property_binder_interpolation_factor(&b.icon_color, zoom)
		halo_color_t = mln_engine.paint_property_binder_interpolation_factor(&b.icon_halo_color, zoom)
		opacity_t = mln_engine.paint_property_binder_interpolation_factor(&b.icon_opacity, zoom)
		halo_width_t = mln_engine.paint_property_binder_interpolation_factor(&b.icon_halo_width, zoom)
		halo_blur_t = mln_engine.paint_property_binder_interpolation_factor(&b.icon_halo_blur, zoom)
	}

	size_stops := i32(2)
	if size_kind_is_feature_constant(size.kind) {
		size_stops = 0
	} else if size_kind_is_zoom_constant(size.kind) {
		size_stops = 1
	}

	palette := &paint_properties.text_binders
	drawable = {
		label_plane_matrix = matrices.label_plane,
		coord_matrix       = matrices.coord,
		texsize            = texture_size(res, &draw.mesh, TEXTURE_SLOT),
		texsize_icon       = texture_size(res, &draw.mesh, TEXTURE_ICON_SLOT),
		is_text_prop       = i32(is_text),
		rotate_symbol      = i32(rotate_in_shader),
		pitch_with_map     = i32(alignment.pitch == .Map),
		size_stops         = size_stops,
		row_layout         = data.row_layout,
		palette_layout     = data.palette_layout,
		palette_1_t        = mln_engine.paint_property_binder_interpolation_factor(&palette.palette_1, zoom),
		palette_2_t        = mln_engine.paint_property_binder_interpolation_factor(&palette.palette_2, zoom),
		palette_3_t        = mln_engine.paint_property_binder_interpolation_factor(&palette.palette_3, zoom),
		is_offset          = i32(data.is_offset),
		size_t             = size.size_t,
		size               = size.size,
		fill_color_t       = fill_color_t,
		halo_color_t       = halo_color_t,
		opacity_t          = opacity_t,
		halo_width_t       = halo_width_t,
		halo_blur_t        = halo_blur_t,
		is_along_line      = i32(along_line),
		is_variable_anchor = 2 if gpu_variable_placement else i32(has_variable_placement),
		pitched_scale      = cache.pitched_scale,
		translation        = tile_translation,
		gamma_scale        = cache.map_gamma_scale if alignment.pitch == .Map else 1.0,
		draws_halo         = i32(data.halo),
	}
	return drawable, projection, true
}

// Whether the color glyphs of the tile of `data` don't fit the palette of
// `layer`: until the tiles laid out for it arrive, a channel can hold the
// coverage of another entry, or its color still be read from a uniform that has
// moved to the rows.
@(private = "file", require_results)
has_stale_palette :: proc(
	data: mln_engine.Layer_Bucket(mln_style.Symbol, Symbol_Bucket),
	layer: ^mln_engine.Evaluated_Layer(mln_style.Symbol),
) -> bool {
	if data.bucket.text_images != .Fixed_Color || data.layer == layer {
		return false
	}
	old := &data.layer.paint.text_override_colors
	new := &layer.paint.text_override_colors
	return(
		!slice.equal(mln_style.sorted_map_keys(&old.entries), mln_style.sorted_map_keys(&new.entries)) ||
		!mln_style.evaluated_map_non_constant_keys_eq(old, new) \
	)
}

// Adds to the layer's draws of the frame those of `cached`, what it keeps of the
// tile of the index `tile_index`, that show any symbols: not the text where its
// palette is stale (`stale_palette`), and not the labels along lines that are all
// off screen by `placed`, what placement keeps of the tile's bucket (nil before
// placement).
@(private = "file")
collect_visible_draws :: proc(
	self: ^Render_Symbol_Layer,
	cached: ^Symbol_Tile,
	placed: ^Symbol_Placement_State,
	layer_id: string,
	tile_id: mln_engine.Unwrapped_Tile_ID,
	tile_index: int,
	stale_palette: bool,
) {
	for &draw in cached.draws {
		is_text := draw.data.symbol_type == .Text
		if !draw.visible || (stale_palette && is_text) {
			continue
		}
		if draw.data.along_line {
			placed_buf := symbol_type_placed_buffer(draw.data.symbol_type, placed)
			if placed_buf != nil && buffer_placement_state_is_all_clipped(placed_buf, layer_id) {
				continue
			}
		}
		append(&self.ordered_draws, Ordered_Draw{{draw.data.sort_key, is_text, tile_id}, tile_index, &draw})
	}
}

// Pushes into `out` the draws that `collect_visible_draws` added, of `tiles`, in
// `passes`, sorted across the tiles by
// `draw_order_key_cmp`: all icons before all text, so that their programs don't take
// turns, and by `symbol-sort-key` whichever tile loaded first. They hide behind the
// ground in front of them where they draw with a variant that stands on terrain
// (`stands`).
@(private = "file")
render_symbol_layer_push_draws :: proc(
	self: ^Render_Symbol_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Symbol, Symbol_Tile),
	tiles: []mln_engine.Frame_Tile(Input),
	passes: mln_engine.Passes,
	stands: bool,
	out: ^mln_engine.Draws,
) {
	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	layer := cx.values.evaluated
	frame := cx.frame
	ground := frame.ground if stands else nil
	depth := mln_engine.frame_ground_depth(ground) if ground != nil else nil

	sort_ordered_draws(self.ordered_draws[:])

	cache := draw_uniforms_cache_make(layer_id, layer, frame.view)
	for ordered, rank in self.ordered_draws {
		tile := tiles[ordered.tile_index]
		tile_id := mln_engine.frame_tile_id(tile)
		render_data := tile.data.? or_continue
		draw := ordered.draw
		blocks, projection := render_symbol_layer_uniforms(
			&cache,
			tile_id,
			render_data.id,
			render_data.bucket,
			draw,
			frame,
			&cx.res,
		) or_continue
		if depth != nil {
			mln_engine.objects_mesh_set_texture(&draw.mesh, &cx.res, GROUND_DEPTH_SLOT, depth)
		}
		frame_draw := mln_engine.DRAW_DEFAULT
		frame_draw.order = i64(rank)
		frame_draw.opaque = .Opaque in passes
		atlas_binding_bind(&draw.atlases, &draw.mesh, &cx.res, frame)
		mln_engine.group_push_at(
			&out.main,
			&draw.mesh,
			tile_id,
			&projection,
			frame_draw,
			{&symbol_drawable_ubo_block},
			blocks,
		)
	}

	block := props(&layer.paint)
	mln_engine.group_block(&out.main, &symbol_evaluated_props_ubo_block, &block)
}

// The block that the frame's draws of a layer of the paint values
// `evaluated` share.
@(private = "file", require_results)
props :: proc(evaluated: ^mln_style.Symbol_Paint_Properties(.Possibly_Evaluated)) -> Symbol_Evaluated_Props_UBO {
	// The colors of a glyph's layers, which are composited in linear light.
	linear :: proc(evaluated: ^mln_style.Symbol_Paint_Properties(.Possibly_Evaluated), channel: int) -> [4]f32 {
		color := mln_style.symbol_paint_properties_palette_color(evaluated, channel)
		return mln_style.color_to_linear_premultiplied(mln_style.evaluated_uniform(color))
	}
	return {
		palette_1 = linear(evaluated, 0),
		palette_2 = linear(evaluated, 1),
		palette_3 = linear(evaluated, 2),
		text_fill_color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.text_color)),
		text_halo_color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.text_halo_color)),
		text_opacity = mln_style.evaluated_uniform(&evaluated.text_opacity),
		text_halo_width = mln_style.evaluated_uniform(&evaluated.text_halo_width),
		text_halo_blur = mln_style.evaluated_uniform(&evaluated.text_halo_blur),
		lighting_mix = support.clamp_nan(mln_style.evaluated_uniform(&evaluated.symbol_lighting_mix), 0.0, 1.0),
		icon_fill_color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.icon_color)),
		icon_halo_color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&evaluated.icon_halo_color)),
		icon_opacity = mln_style.evaluated_uniform(&evaluated.icon_opacity),
		icon_halo_width = mln_style.evaluated_uniform(&evaluated.icon_halo_width),
		icon_halo_blur = mln_style.evaluated_uniform(&evaluated.icon_halo_blur),
	}
}

// What the layer draws of a tile.
@(private = "file")
Input :: mln_engine.Features(Symbol_Layout, mln_style.Symbol, Symbol_Bucket)

// The symbol layer type. Not written after start.
@(private)
render_symbol_layer_type := mln_engine.Layer_Type(Render_Symbol_Layer, mln_style.Symbol, Input, Symbol_Tile) {
	style        = &mln_style.symbol_style_layer_type,
	layout       = &symbol_layout_type,
	// Symbols draw the lower of two tiles' overlapping symbols over the
	// higher's.
	TILE_ORDER   = mln_engine.Tile_Order.By_Y,
	// Over terrain, the symbols stand on the ground under their anchors,
	// which placement gives them from the surface the frame drew, hide
	// behind the ground in front, and are fogged as the ground at their
	// anchors.
	TERRAIN      = mln_engine.Render_Layer_Ground_Depth.Occlusion,
	// Symbols fade out with the tiles they were placed on.
	FADES_TILES  = true,
	PLACES       = true,
	RETAIN_DRAWS = true,
	new          = render_symbol_layer_make,
	evaluate     = render_symbol_layer_evaluate,
	shaders      = render_symbol_layer_shaders,
	prepare      = render_symbol_layer_prepare,
	destroy      = render_symbol_layer_destroy,
	destroy_tile = symbol_tile_destroy,
}

// Returns memory from `allocator`; free it with `render_symbol_layer_destroy`.
@(private = "file")
render_symbol_layer_make :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Symbol),
	allocator: runtime.Allocator,
) -> Render_Symbol_Layer {
	return {ordered_draws = make([dynamic]Ordered_Draw, allocator)}
}

@(private = "file")
render_symbol_layer_evaluate :: proc(
	self: ^Render_Symbol_Layer,
	cx: mln_engine.Evaluate_Cx(mln_style.Symbol),
) -> mln_engine.Evaluation {
	evaluated := &cx.evaluated.paint
	icon_color := mln_style.SYMBOL_PAINT_PROPERTIES_DEFAULT_ICON_COLOR
	icon_halo_color := mln_style.SYMBOL_PAINT_PROPERTIES_DEFAULT_ICON_HALO_COLOR
	has_icon_opacity :=
		mln_style.evaluated_constant_or(&evaluated.icon_color, icon_color).a > 0.0 ||
		mln_style.evaluated_constant_or(&evaluated.icon_halo_color, icon_halo_color).a > 0.0
	text_color := mln_style.SYMBOL_PAINT_PROPERTIES_DEFAULT_TEXT_COLOR
	text_halo_color := mln_style.SYMBOL_PAINT_PROPERTIES_DEFAULT_TEXT_HALO_COLOR
	has_text_opacity :=
		mln_style.evaluated_constant_or(&evaluated.text_color, text_color).a > 0.0 ||
		mln_style.evaluated_constant_or(&evaluated.text_halo_color, text_halo_color).a > 0.0

	if (mln_style.evaluated_constant_or(&evaluated.icon_opacity, 1.0) > 0.0 && has_icon_opacity) ||
	   (mln_style.evaluated_constant_or(&evaluated.text_opacity, 1.0) > 0.0 && has_text_opacity) {
		evaluation := mln_engine.EVALUATION_TRANSLUCENT
		evaluation.lighting_mix = mln_style.evaluated_uniform(&evaluated.symbol_lighting_mix)
		return evaluation
	}
	return mln_engine.EVALUATION_NONE
}

// The text's shaders (of plain SDF glyphs, and of text mixed with icons or
// the glyphs of a color font) and the icons', where the layer has them, of
// the variants that read the constant paint values from uniforms; the
// icons' of SDF icons too where the layer colors its icons.
@(private = "file")
render_symbol_layer_shaders :: proc(self: ^Render_Symbol_Layer, cx: ^mln_engine.Shaders_Cx(mln_style.Symbol)) {
	layout := &cx.values.style.layout
	transitioning := &cx.values.transitioning
	has_text := !mln_style.property_value_is_undefined(&layout.text_field)
	has_icon := !mln_style.property_value_is_undefined(&layout.icon_image)
	sdf_icon :=
		!mln_style.transitioning_value_is_undefined(&transitioning.icon_color) ||
		!mln_style.transitioning_value_is_undefined(&transitioning.icon_halo_color)
	paint := &cx.values.evaluated.paint
	buffer := cx.res.context_.caps.binds_vertex_buffers
	if has_text {
		uniforms := symbol_text_binders_palette_uniforms(symbol_text_binders_uniforms(paint))
		source_only := symbol_text_binders_source_rows_for(paint)
		for mixed in ([?]bool{false, true}) {
			program := symbol_type_program(.Text, mixed, buffer)
			key := mln_engine.resources_shader_key(&cx.res, program, uniforms, cx.projection)
			mln_engine.shaders_cx_add(cx, rows_shader(key, source_only))
		}
	}
	if has_icon {
		uniforms := symbol_icon_binders_uniforms(paint)
		source_only := symbol_icon_binders_source_rows_for(paint)
		key := mln_engine.resources_shader_key(
			&cx.res,
			symbol_type_program(.Icon_RGBA, false, buffer),
			uniforms,
			cx.projection,
		)
		mln_engine.shaders_cx_add(cx, rows_shader(key, source_only))
		if sdf_icon {
			sdf_key := mln_engine.resources_shader_key(
				&cx.res,
				symbol_type_program(.Icon_SDF, false, buffer),
				uniforms,
				cx.projection,
			)
			mln_engine.shaders_cx_add(cx, rows_shader(sdf_key, source_only))
		}
	}
}

// The atlases' textures given to one tile's draws.
// Free it with `tile_atlases_destroy`.
@(private = "file")
Tile_Atlases :: struct {
	text:  Maybe(Atlas_Binding), // Owned.
	// The icons', which filter as they turn: of those that don't
	// turn with the map, and of those that do.
	icons: [2]Maybe(Atlas_Binding), // Owned.
}

@(private = "file")
tile_atlases_destroy :: proc(self: ^Tile_Atlases) {
	if text, ok := &self.text.?; ok {
		atlas_binding_destroy(text)
	}
	for &held in self.icons {
		if icons, ok := &held.?; ok {
			atlas_binding_destroy(icons)
		}
	}
	self^ = {}
}

// Destroys what the layer keeps of the entry's tile.
@(private = "file")
destroy_symbol_tile :: proc(entry: ^mln_engine.Tile_Entry(Symbol_Tile)) {
	if value, ok := &entry.value.?; ok {
		symbol_tile_destroy(value)
		entry.value^ = nil
	}
}

// Whether no symbol of `bucket` shows in the layer `layer_id`, by its state
// `placed`: all of them are hidden or, along lines, off screen.
@(private = "file", require_results)
shows_no_symbol :: proc(bucket: ^Symbol_Bucket, placed: ^Symbol_Placement_State, layer_id: string) -> bool {
	layout := &bucket.layout.symbol_layout_properties
	along_line := mln_style.evaluated_uniform(&layout.symbol_placement) != .Point
	for kind in Symbol_Type {
		buffer := symbol_type_buffer(kind, bucket)
		if !buffer_has_triangles(buffer) {
			continue
		}
		state := symbol_type_placed_buffer(kind, placed)
		if len(state.opacity_attribute_data) == 0 {
			return false
		}
		// Whether all of the buffer's symbols follow their lines.
		only_lines := along_line
		if kind == .Text {
			only_lines &&= mln_style.evaluated_uniform(&layout.text_rotation_alignment) != .Viewport
		} else {
			only_lines &&= len(buffer.triangles.segments) == 0
		}
		if !state.all_hidden && !(only_lines && buffer_placement_state_is_all_clipped(state, layer_id)) {
			return false
		}
	}
	return true
}

// One segment, or all the segments, of the triangles of a buffer of a tile's bucket,
// which draw apart from the others.
@(private)
Draw_Group :: struct {
	kind:        Symbol_Type,
	// Of the triangles of the icons that turn with the map.
	map_aligned: bool,
	sort_key:    f32,
	// One segment, for a layer that sorts its features by key, or all
	// segments of the buffer (nil).
	segment:     Maybe(int),
}

// Adds to `groups` those of `buffer`, a tile's buffer of the symbols of `kind`: one for
// each segment where the layer sorts them (`sort_segments`). Without that or a
// constant key (`constant_sort_key`), their sort key is 0.
@(private)
add_draw_groups :: proc(
	groups: ^[dynamic]Draw_Group,
	buffer: ^Buffer,
	kind: Symbol_Type,
	constant_sort_key, sort_segments: bool,
) {
	// Icons of both alignments draw each segment of either apart,
	// in the order of their vertices, which is the order of the
	// features.
	if sort_segments || buffer_mixes_alignments(buffer) {
		Listed_Segment :: struct {
			map_aligned: bool,
			index:       int,
			segment:     ^Segment_Base,
		}
		// Not in temp memory, where `groups` may grow.
		segments: [dynamic]Listed_Segment
		defer delete(segments)
		for map_aligned in ([2]bool{false, true}) {
			for &segment, i in buffer_triangles(buffer, map_aligned).segments {
				append(&segments, Listed_Segment{map_aligned, i, &segment})
			}
		}
		slice.stable_sort_by(segments[:], proc(a, b: Listed_Segment) -> bool {
			return a.segment.vertex_offset < b.segment.vertex_offset
		})
		for listed in segments {
			sort_key := listed.segment.sort_key if sort_segments || constant_sort_key else 0.0
			append(groups, Draw_Group{kind, listed.map_aligned, sort_key, listed.index})
		}
		return
	}
	for map_aligned in ([2]bool{false, true}) {
		segments := buffer_triangles(buffer, map_aligned).segments[:]
		if len(segments) != 0 {
			append(groups, Draw_Group{kind, map_aligned, segments[0].sort_key if constant_sort_key else 0.0, nil})
			return
		}
	}
}

// Pushes the frame's draws of the layer: builds those of a tile that it keeps none
// of, once a symbol of the tile shows, refreshes those of a tile whose bucket
// changed, and pushes the ones that show symbols, sorted across the tiles.
@(private = "file")
render_symbol_layer_prepare :: proc(
	self: ^Render_Symbol_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Symbol, Symbol_Tile),
	render_tiles: []mln_engine.Frame_Tile(Input),
	out: ^mln_engine.Draws,
) {
	passes := cx.base.passes
	if passes != self.draws_passes {
		mln_engine.tile_map_clear(cx.tiles)
		self.draws_passes = passes
	}

	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	placement := mln_engine.render_layer_prepare_cx_placement(cx, Symbol_Placement)
	clear(&self.ordered_draws)
	for tile, tile_index in render_tiles {
		tile_id := mln_engine.frame_tile_id(tile)
		entry := mln_engine.tile_map_entry(cx.tiles, tile_id) or_continue
		render_data, drawn := mln_engine.frame_tile_data_for_any_pass(tile, passes)
		if !drawn {
			destroy_symbol_tile(&entry)
			continue
		}
		bucket := render_data.bucket
		refresh := mln_engine.tile_entry_take_changes(&entry)
		paint_properties, has_paint := mln_style.sorted_map_get(&bucket.paint_properties, layer_id)
		assert(has_paint)
		if !has_paint {
			continue
		}
		placed: ^Symbol_Placement_State
		if placement != nil {
			placed = symbol_placement_bucket_state(placement, render_data.id, tile_id.wrap)
		}
		stale_palette := has_stale_palette(render_data, cx.values.evaluated)

		// A tile the layer keeps draws of refreshes them.
		if cached, ok := &entry.value.?; ok && len(cached.draws) != 0 {
			refresh_cx := Refresh_Cx {
				geometry = &render_data.contents.bucket_geometry,
				bucket   = bucket,
				placed   = placed,
				layer_id = layer_id,
				refresh  = refresh,
			}
			symbol_tile_refresh(cached, &cx.res, &refresh_cx)
			collect_visible_draws(self, cached, placed, layer_id, tile.tile.id, tile_index, stale_palette)
			continue
		}
		destroy_symbol_tile(&entry)
		if placed != nil && shows_no_symbol(bucket, placed, layer_id) {
			continue
		}
		if built := symbol_tile_build(cx, render_data, paint_properties, placed, layer_id); len(built.draws) != 0 {
			entry.value^ = built
			cached, _ := &entry.value.?
			collect_visible_draws(self, cached, placed, layer_id, tile.tile.id, tile_index, stale_palette)
		} else {
			symbol_tile_destroy(&built)
		}
	}

	stands := mln_gfx.projection_variant_stands(cx.base.projection_variant)
	render_symbol_layer_push_draws(self, cx, render_tiles, passes, stands, out)
}

// The draws of a tile with the data `render_data`, whose bucket holds the paint
// `paint_properties` of the layer `layer_id` and which placement keeps `placed` of
// (nil before placement): one without draws where it has nothing to draw. Free it with
// `symbol_tile_destroy`.
@(private = "file", require_results)
symbol_tile_build :: proc(
	cx: ^mln_engine.Render_Layer_Prepare_Cx(mln_style.Symbol, Symbol_Tile),
	render_data: intrinsics.type_field_type(Input, "data"),
	paint_properties: ^Paint_Properties,
	placed: ^Symbol_Placement_State,
	layer_id: string,
) -> Symbol_Tile {
	bucket := render_data.bucket
	evaluated := &render_data.layer.paint
	bucket_layout := &bucket.layout.symbol_layout_properties
	atlases := &render_data.contents.textures
	layout := &cx.values.style.layout
	is_offset := !mln_style.property_value_is_undefined(&layout.icon_offset)
	color_mode := mln_gfx.COLOR_MODE_ALPHA_BLENDED if .Translucent in cx.base.passes else mln_gfx.COLOR_MODE_UNBLENDED

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == context.temp_allocator)
	groups := make([dynamic]Draw_Group, context.temp_allocator)
	{
		constant_sort_key := mln_style.property_value_is_constant(&layout.symbol_sort_key)
		// A bucket laid out before a layout change can still have the
		// previous sort-key expression until it is rebuilt.
		sort_segments :=
			mln_style.property_value_is_expression(&layout.symbol_sort_key) ||
			(constant_sort_key && !mln_style.evaluated_is_constant(&bucket_layout.symbol_sort_key))
		if mln_engine.tile_atlas_textures_icon(atlases) != nil {
			add_draw_groups(&groups, &bucket.icon, .Icon_RGBA, constant_sort_key, sort_segments)
			add_draw_groups(&groups, &bucket.sdf_icon, .Icon_SDF, constant_sort_key, sort_segments)
		}
		if mln_engine.tile_atlas_textures_glyph(atlases) != nil {
			add_draw_groups(&groups, &bucket.text, .Text, constant_sort_key, sort_segments)
		}
	}

	black := mln_style.COLOR_BLACK
	text_halo :=
		mln_style.evaluated_constant_or(&evaluated.text_halo_color, black).a > 0.0 &&
		mln_style.evaluated_constant_or(&evaluated.text_halo_width, 1.0) != 0.0
	text_fill :=
		mln_style.evaluated_constant_or(&evaluated.text_color, black).a > 0.0 || bucket.text_images == .Fixed_Color

	icon_halo :=
		mln_style.evaluated_constant_or(&evaluated.icon_halo_color, black).a > 0.0 &&
		mln_style.evaluated_constant_or(&evaluated.icon_halo_width, 1.0) != 0.0
	icon_fill := mln_style.evaluated_constant_or(&evaluated.icon_color, black).a > 0.0
	has_variable_placement := placed != nil && placed.has_variable_placement

	tile_atlases: Tile_Atlases
	defer tile_atlases_destroy(&tile_atlases)
	symbol_tile := Symbol_Tile {
		draws = make([dynamic]Symbol_Draw),
	}
	for group in groups {
		is_text := group.kind == .Text
		sdf_icons := group.kind == .Icon_SDF
		// Whether the program draws the halos and the fills.
		halo, fill: bool
		if is_text {
			halo, fill = text_halo, text_fill
		} else if sdf_icons {
			halo, fill = icon_halo, icon_fill
		} else {
			halo, fill = false, true
		}
		if !halo && !fill {
			continue
		}
		buffer := symbol_type_buffer(group.kind, bucket)
		placed_buf := symbol_type_placed_buffer(group.kind, placed)
		triangles := buffer_triangles(buffer, group.map_aligned)
		indexes_slice := triangles.indexes[:]
		if placed_buf != nil {
			indexes_slice = buffer_placement_state_indexes(placed_buf, buffer, group.map_aligned)
		}
		if len(indexes_slice) == 0 {
			continue
		}
		opacities := placed_buf.opacity_attribute_data[:] if placed_buf != nil else nil
		visible := buffer_segment_has_visible_vertices(buffer, opacities, group.map_aligned, group.segment)

		values: Symbol_Property_Values
		if is_text {
			values = text_property_values(bucket_layout)
		} else {
			values = icon_property_values(bucket_layout, .Map if group.map_aligned else .Viewport)
		}
		rows := &symbol_tile.text_rows if is_text else &symbol_tile.icon_rows
		if symbol_tile.shared[group.kind] == nil {
			program := symbol_type_program(
				group.kind,
				bucket.text_images != .None,
				cx.res.context_.caps.binds_vertex_buffers,
			)
			uniforms: mln_engine.Uniforms
			source_only: bool
			row_layout, palette_layout: u32
			values: ^mln_engine.Interleaved_Vertex_Buffer
			if is_text {
				b := &paint_properties.text_binders
				uniforms = symbol_text_binders_palette_uniforms(symbol_text_binders_row_uniforms(b, evaluated))
				source_only = symbol_text_binders_source_rows(b)
				row_layout = symbol_text_binders_row_layout(b)
				palette_layout = symbol_text_binders_palette_layout(b, &uniforms)
				values = &b.interleaved_vertex_buffer
			} else {
				b := &paint_properties.icon_binders
				uniforms = symbol_icon_binders_row_uniforms(b, evaluated)
				source_only = symbol_icon_binders_source_rows(b)
				row_layout = symbol_icon_binders_row_layout(b)
				values = &b.interleaved_vertex_buffer
			}
			shader := rows_shader(
				mln_engine.resources_shader_key(&cx.res, program, uniforms, cx.base.projection_variant),
				source_only,
			)
			defer mln_gfx.shader_key_destroy(&shader)
			indexed := mln_gfx.shader_key_includes(&shader, mln_gfx.Variants_Per_Vertex{})
			geometry := &render_data.contents.bucket_geometry
			if indexed && rows^ == nil {
				rows^ = mln_engine.feature_rows_upload(&cx.res, geometry, values) or_continue
			}
			vertices := symbol_vertices_make(&cx.res, geometry, buffer, placed_buf, layer_id, indexed) or_continue
			symbol_tile.shared[group.kind] = new_clone(
				Shared_Vertices {
					vertices = vertices,
					shader = mln_gfx.shader_key_clone(&shader),
					row_layout = row_layout,
					palette_layout = palette_layout,
				},
			)
		}
		shared := symbol_tile.shared[group.kind]

		// The draws of a tile share the atlases' textures.
		held_atlases := &tile_atlases.text if is_text else &tile_atlases.icons[int(group.map_aligned)]
		if held_atlases^ == nil {
			// Without a symbol layer, a build has no `atlas_binding_text` and no
			// `atlas_binding_icon`.
			when FEATURE_LAYER_SYMBOL {
				if is_text {
					text_size := symbol_size_binder_evaluate_for_zoom(
						&bucket.text_size_binder,
						mln_engine.view_zoom(cx.frame.view),
					)
					text_size_is_zoom_constant :=
						bucket.text_images < .Foreground && size_kind_is_zoom_constant(text_size.kind)
					held_atlases^ = atlas_binding_text(
						atlases,
						TEXTURE_ICON_SLOT,
						TEXTURE_SLOT,
						values.alignment.rotation,
						text_size_is_zoom_constant,
					)
				} else {
					icon_scaled :=
						mln_style.evaluated_constant_or(&bucket_layout.icon_size, 1.0) != 1.0 ||
						bucket.icons_need_linear
					held_atlases^ = atlas_binding_icon(
						atlases,
						TEXTURE_ICON_SLOT,
						TEXTURE_SLOT,
						values.alignment.rotation,
						sdf_icons || icon_scaled,
					)
				}
			}
		}
		draw_atlases, _ := &held_atlases.?

		segments := drawn_segments(triangles, group.segment)
		// A draw's instances keep its halos under its fills only within
		// one draw call, which draws one segment, so the halos and the
		// fills of several segments draw apart, all halos first.
		halo_and_fill := [2][2]bool{{halo, fill}, {}}
		draw_count := 1
		if halo && fill && len(segments) > 1 {
			halo_and_fill = {{true, false}, {false, true}}
			draw_count = 2
		}
		for pair in halo_and_fill[:draw_count] {
			data := Symbol_Draw_Data {
				halo                      = pair[0],
				fill                      = pair[1],
				bucket_variable_placement = has_variable_placement,
				row_layout                = shared.row_layout,
				palette_layout            = shared.palette_layout,
				symbol_type               = group.kind,
				alignment                 = values.alignment,
				along_line                = values.along_line,
				text_fit                  = mln_style.evaluated_uniform(&bucket_layout.icon_text_fit),
				is_offset                 = is_offset,
				map_aligned               = group.map_aligned,
				segment                   = group.segment,
				sort_key                  = group.sort_key,
			}
			res := &cx.res
			shader := mln_gfx.shader_key_clone(&shared.shader)
			textures := atlas_binding_textures(draw_atlases, &shader)
			indexes, ranges := shared_vertices_indexes(shared, res, buffer, placed_buf, &data)
			bindings := make([dynamic]mln_engine.Vertex_Binding, 0, SYMBOL_VERTICES_BINDINGS)
			buf: [SYMBOL_VERTICES_BINDINGS]^mln_engine.Vertex_Binding
			for binding in symbol_vertices_bindings(&shared.vertices, &buf) {
				append(&bindings, mln_engine.vertex_binding_clone(binding))
			}
			mesh := mln_engine.resources_mesh(
				res,
				{
					shader = shader,
					color_mode = color_mode,
					cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
					mode = mln_gfx.DRAW_MODE_TRIANGLES,
					vertices = bindings,
					vertex_count = mln_engine.geometry_list_len(&buffer.attribute_data),
					indexes = indexes,
					ranges = ranges,
					textures = textures,
				},
			)
			if mln_gfx.shader_key_includes(&shared.shader, mln_gfx.Variants_Per_Vertex{}) {
				if held, ok := &rows.?; ok {
					mln_engine.feature_rows_bind(held, res, &mesh, SYMBOL_ROW_BUFFER, SYMBOL_ROW_TEXTURE)
				}
			}
			append(
				&symbol_tile.draws,
				Symbol_Draw {
					mesh = mesh,
					atlases = atlas_binding_clone(draw_atlases),
					data = data,
					visible = visible,
					bound = shared.revision,
				},
			)
		}
	}
	return symbol_tile
}
