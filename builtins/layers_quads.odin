package mln_builtins

import "core:slice"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The built-in layers' quads: a tile's, the quads that draw the parts of
// a raster or raster-dem tile that its mask keeps, and their grids on the
// globe, which the layers that draw whole tiles share.

// The most quads a segment draws: as many as its 16-bit indices reach.
@(private = "file")
SEGMENT_QUADS :: MAX_SEGMENT_VERTICES / 4

// The attributes of position-only vertices, `[2]i16` each.
@(private = "file", rodata)
position_attributes := [?]mln_engine.Vertex_Attribute{{name = "pos", format = .Short2}}

// `buffer`'s position-only vertices, `[2]i16` each, as the attribute
// `pos`. The binding holds a handle of its own to `buffer`; free it with
// `mln_engine.vertex_binding_destroy`.
@(private, require_results)
positions :: proc(buffer: ^mln_engine.Vertex_Buffer) -> mln_engine.Vertex_Binding {
	return mln_engine.vertex_binding_make(buffer, u32(size_of([2]i16)), position_attributes[:])
}

// The tile's four corners, as position-only vertices (`a_pos`). Returns memory
// from `allocator`; free it with `delete`.
@(private, require_results)
tile_vertices :: proc(allocator := context.allocator) -> [][2]i16 {
	extent := i16(mln_style.EXTENT)
	return slice.clone([][2]i16{{0, 0}, {extent, 0}, {0, extent}, {extent, extent}}, allocator)
}

// The two triangles of a quad of four vertices: top left, top right,
// bottom left, bottom right. Returns memory from `allocator`; free it with
// `delete`.
@(private, require_results)
quad_triangle_indices :: proc(allocator := context.allocator) -> []u16 {
	return slice.clone([]u16{0, 1, 2, 1, 2, 3}, allocator)
}

// The draw call of a quad's two triangles.
@(private)
QUAD_RANGE :: mln_engine.Draw_Range {
	index_count    = 6,
	instance_count = 1,
}

// The quad of a whole tile that samples a whole image. Returns memory from
// `allocator`; free it with `delete`.
@(private = "file", require_results)
raster_vertices :: proc(allocator := context.allocator) -> []mln_engine.Raster_Layout_Vertex {
	e := i16(mln_style.EXTENT)
	t := u16(mln_style.EXTENT)
	return slice.clone(
		[]mln_engine.Raster_Layout_Vertex{{{0, 0}, {0, 0}}, {{e, 0}, {t, 0}}, {{0, e}, {0, t}}, {{e, e}, {t, t}}},
		allocator,
	)
}

// The draw calls that draw `quads` quads that are in the vertex buffer,
// one after the other, from the shared quad indexes
// (`mln_engine.resources_quad_indexes`). Returns memory from `allocator`; free
// it with `delete`.
@(private, require_results)
quads_ranges :: proc(quads: int, allocator := context.allocator) -> [dynamic]mln_engine.Draw_Range {
	ranges := make([dynamic]mln_engine.Draw_Range, 0, support.div_ceil(quads, SEGMENT_QUADS), allocator)
	for first := 0; first < quads; first += SEGMENT_QUADS {
		count := min(SEGMENT_QUADS, quads - first)
		segment := segment_base_with_lengths(4 * first, 0, 4 * count, 6 * count)
		append(&ranges, segment_base_range(&segment))
	}
	return ranges
}

// The draw calls that draw `quads` quads from the shared quad indexes
// (`mln_engine.resources_quad_indexes`), for a shader that reads each quad from
// storage buffers by its number: the instance index plus the vertex index
// over four. Each call starts at its first quad's instance, not vertex. Returns
// memory from `allocator`; free it with `delete`.
@(private, require_results)
pulled_quads_ranges :: proc(quads: int, allocator := context.allocator) -> [dynamic]mln_engine.Draw_Range {
	ranges := quads_ranges(quads, allocator)
	for &range in ranges {
		range.first_instance = u32(range.base_vertex) / 4
		range.base_vertex = 0
	}
	return ranges
}

// The vertices, indices and segments of a quad for each tile of `mask`,
// none for a mask that keeps the whole tile, which draws the tile's quad.
// Returns memory from `allocator`; free each list with `delete`.
@(private, require_results)
mask_quads :: proc(
	mask: ^mln_engine.Tile_Mask,
	allocator := context.allocator,
) -> (
	vertices: [dynamic]mln_engine.Raster_Layout_Vertex,
	indices: [dynamic]u16,
	segments: [dynamic]Segment_Base,
) {
	vertices = make([dynamic]mln_engine.Raster_Layout_Vertex, allocator)
	indices = make([dynamic]u16, allocator)
	segments = make([dynamic]Segment_Base, allocator)
	if mln_engine.tile_mask_is_whole(mask) || mln_engine.tile_mask_is_empty(mask) {
		return
	}
	for id in mln_engine.tile_mask_parts(mask) {
		extent := mln_style.EXTENT >> (id.z & 31)
		left, top := i32(id.x) * extent, i32(id.y) * extent
		first := len(vertices)
		for corner in ([4][2]i32{{left, top}, {left + extent, top}, {left, top + extent}, {left + extent, top + extent}}) {
			append(&vertices, mln_engine.Raster_Layout_Vertex{([2]i16)(corner), ([2]u16)(corner)})
		}
		triangles := Indexed {
			indexes  = &indices,
			segments = &segments,
		}
		indexed_add(&triangles, &vertices, first, [][3]u32{{0, 1, 2}, {1, 2, 3}})
	}
	return
}

// The pole-capped globe grid of the parts of a tile that its mask keeps:
// its vertices, indices and segments. Each part is gridded like the tile
// it stands in for, so it meets that tile's neighbours edge to edge;
// texture positions stay inside the tile so the pole rows sample the
// tile's edge.
//
// Free it with `globe_mesh_data_destroy`.
@(private)
Globe_Mesh_Data :: struct {
	vertices: [dynamic]mln_engine.Raster_Layout_Vertex, // Owned.
	indices:  [dynamic]u16, // Owned.
	segments: [dynamic]Segment_Base, // Owned.
}

@(private)
globe_mesh_data_destroy :: proc(self: ^Globe_Mesh_Data) {
	delete(self.vertices)
	delete(self.indices)
	delete(self.segments)
	self^ = {}
}

// The globe grid of the parts of the tile `canonical` that `mask` keeps.
// Returns memory from `allocator`; free it with `globe_mesh_data_destroy`.
@(private, require_results)
globe_mesh_data :: proc(
	canonical: mln_style.Canonical_Tile_ID,
	mask: ^mln_engine.Tile_Mask,
	allocator := context.allocator,
) -> Globe_Mesh_Data {
	vertices := make([dynamic]mln_engine.Raster_Layout_Vertex, allocator)
	indices := make([dynamic]u16, allocator)
	segments := make([dynamic]Segment_Base, allocator)
	for part in mln_engine.tile_mask_parts(mask) {
		// The part's grid is the grid of the tile it stands in for. A literal,
		// as a source's zoom past 32 would reach the asserts of
		// `canonical_tile_id_make`.
		shift := part.z & 31
		stands_for := mln_style.Canonical_Tile_ID {
			z = canonical.z + part.z,
			x = (canonical.x << shift) + part.x,
			y = (canonical.y << shift) + part.y,
		}
		mesh := mln_engine.tile_mesh(
			stands_for,
			false,
			mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.tile,
			allocator,
		)
		defer mln_engine.tile_mesh_destroy(&mesh)
		first := len(vertices)
		extent := mln_style.EXTENT >> shift
		for vertex in mesh.vertices {
			x, y := vertex[0], vertex[1]
			at_pole := y == mln_engine.GLOBE_NORTH_POLE_Y || y == mln_engine.GLOBE_SOUTH_POLE_Y
			position := [2]i16 {
				i16(i32(part.x) * extent + (i32(x) >> shift)),
				y if at_pole else i16(i32(part.y) * extent + (i32(y) >> shift)),
			}
			// Texture positions stay inside the tile.
			clamp_ :: proc(value: i16) -> u16 {
				return u16(clamp(i32(value), 0, mln_style.EXTENT))
			}
			texture := [2]u16{clamp_(position.x), clamp_(position.y)}
			append(&vertices, mln_engine.Raster_Layout_Vertex{position, texture})
		}
		triangles := Indexed {
			indexes  = &indices,
			segments = &segments,
		}
		primitives := make([][3]u32, len(mesh.triangles), allocator)
		defer delete(primitives, allocator)
		for &primitive, i in primitives {
			primitive = ([3]u32)(mesh.triangles[i])
		}
		indexed_add(&triangles, &vertices, first, primitives)
	}
	return {vertices = vertices, indices = indices, segments = segments}
}

// The geometry of a raster or raster-dem tile's draw: `vertex_count`
// vertices of `vertices`, and `ranges` of `indexes`.
//
// Free it with `tile_geometry_destroy`.
@(private)
Tile_Geometry :: struct {
	vertices:     mln_engine.Vertex_Buffer, // Owned.
	vertex_count: int,
	indexes:      mln_engine.Index_Buffer, // Owned.
	ranges:       [dynamic]mln_engine.Draw_Range, // Owned.
}

// Handles of its own of the same buffers, with a copy of the ranges from
// `allocator`. Free it with `tile_geometry_destroy`.
@(private, require_results)
tile_geometry_clone :: proc(self: ^Tile_Geometry, allocator := context.allocator) -> Tile_Geometry {
	return {
		vertices = mln_engine.vertex_buffer_clone(&self.vertices),
		vertex_count = self.vertex_count,
		indexes = mln_engine.store_shared_clone(&self.indexes),
		ranges = slice.clone_to_dynamic(self.ranges[:], allocator),
	}
}

@(private)
tile_geometry_destroy :: proc(self: ^Tile_Geometry) {
	mln_engine.vertex_buffer_destroy(&self.vertices)
	mln_engine.store_shared_destroy(&self.indexes)
	delete(self.ranges)
	self^ = {}
}

// The geometry of `vertices`, drawn by `segments` of `indices`, made
// through `res`. Its ranges are memory from `allocator`; free it with
// `tile_geometry_destroy`.
@(private = "file", require_results)
tile_geometry_make :: proc(
	res: ^mln_engine.Resources,
	vertices: []mln_engine.Raster_Layout_Vertex,
	indices: []u16,
	segments: []Segment_Base,
	allocator := context.allocator,
) -> Tile_Geometry {
	vertex_buffer := mln_engine.resources_vertices(res, vertices)
	indexes := mln_engine.resources_indexes(res, indices)
	ranges := make([dynamic]mln_engine.Draw_Range, 0, len(segments), allocator)
	for &segment in segments {
		append(&ranges, segment_base_range(&segment))
	}
	return {vertices = vertex_buffer, vertex_count = len(vertices), indexes = indexes, ranges = ranges}
}

// A layer's geometry of raster or raster-dem tiles by their masks: the
// whole tile's quad, made once, and the globe's grids.
//
// Free it with `masked_tile_geometry_destroy`.
@(private)
Masked_Tile_Geometry :: struct {
	quad:         Maybe(Masked_Tile_Geometry_Quad), // Owned.
	globe_meshes: Globe_Tile_Mesh_Cache, // Owned.
}

// The buffers of the whole tile's quad.
@(private)
Masked_Tile_Geometry_Quad :: struct {
	vertices: mln_engine.Vertex_Buffer, // Owned.
	indexes:  mln_engine.Index_Buffer, // Owned.
}

@(private)
masked_tile_geometry_destroy :: proc(self: ^Masked_Tile_Geometry) {
	if quad, ok := &self.quad.?; ok {
		mln_engine.vertex_buffer_destroy(&quad.vertices)
		mln_engine.store_shared_destroy(&quad.indexes)
	}
	globe_tile_mesh_cache_destroy(&self.globe_meshes)
	self^ = {}
}

// The whole tile's quad, made through `res` the first time. Its ranges are
// memory from `allocator`; free it with `tile_geometry_destroy`.
@(private, require_results)
masked_tile_geometry_quad :: proc(
	self: ^Masked_Tile_Geometry,
	res: ^mln_engine.Resources,
	allocator := context.allocator,
) -> Tile_Geometry {
	if self.quad == nil {
		vertices := raster_vertices(context.temp_allocator)
		indices := quad_triangle_indices(context.temp_allocator)
		vertex_buffer := mln_engine.resources_vertices(res, vertices)
		self.quad = Masked_Tile_Geometry_Quad {
			vertices = vertex_buffer,
			indexes  = mln_engine.resources_indexes(res, indices),
		}
	}
	quad, _ := &self.quad.?
	return {
		vertices = mln_engine.vertex_buffer_clone(&quad.vertices),
		vertex_count = 4,
		indexes = mln_engine.store_shared_clone(&quad.indexes),
		ranges = slice.clone_to_dynamic([]mln_engine.Draw_Range{QUAD_RANGE}, allocator),
	}
}

// The geometry of the parts of the tile `canonical` that `mask` keeps,
// made through `res`: nothing for a tile that better tiles cover, on
// the globe the pole-capped grid of the parts, and otherwise the mask's
// quads or the whole tile's quad. Drawing nothing, a covered tile still
// binds the quad's indexes, which a draw needs uploaded.
//
// Its ranges are memory from `allocator`; free it with `tile_geometry_destroy`.
@(private, require_results)
masked_tile_geometry_of_mask :: proc(
	self: ^Masked_Tile_Geometry,
	res: ^mln_engine.Resources,
	projection: mln_gfx.Projection_Variant,
	canonical: mln_style.Canonical_Tile_ID,
	mask: ^mln_engine.Tile_Mask,
	allocator := context.allocator,
) -> Tile_Geometry {
	if mln_engine.tile_mask_is_empty(mask) {
		geometry := masked_tile_geometry_quad(self, res, allocator)
		geometry.vertex_count = 0
		clear(&geometry.ranges)
		return geometry
	}
	if projection == .Globe {
		return tile_geometry_clone(globe_tile_mesh_cache_get(&self.globe_meshes, res, canonical, mask), allocator)
	}
	if mln_engine.tile_mask_is_whole(mask) {
		return masked_tile_geometry_quad(self, res, allocator)
	}
	vertices, indices, segments := mask_quads(mask, context.temp_allocator)
	if len(vertices) == 0 {
		return masked_tile_geometry_quad(self, res, allocator)
	}
	return tile_geometry_make(res, vertices[:], indices[:], segments[:], allocator)
}

// Lets go of the globe's grids in a frame of plain Mercator.
@(private)
masked_tile_geometry_prepare :: proc(self: ^Masked_Tile_Geometry, projection: mln_gfx.Projection_Variant) {
	if projection == .Mercator {
		mln_style.sorted_map_clear(&self.globe_meshes.meshes)
	}
}

@(private = "file")
Entry :: struct {
	mesh:     Tile_Geometry, // Owned.
	last_use: u64,
}

@(private = "file")
entry_destroy :: proc(self: ^Entry) {
	tile_geometry_destroy(&self.mesh)
	self^ = {}
}

// The key of `Globe_Tile_Mesh_Cache.meshes`: a tile's zoom, whether it is in
// the row at the north pole and in that at the south pole, and its mask.
@(private)
Globe_Tile_Mesh_Cache_Mesh :: struct {
	zoom:          u8,
	at_north_pole: bool,
	at_south_pole: bool,
	mask:          mln_engine.Tile_Mask, // Owned.
}

// The order of the cache's `meshes`.
@(private = "file", require_results)
globe_tile_mesh_cache_mesh_cmp :: proc(a, b: Globe_Tile_Mesh_Cache_Mesh) -> slice.Ordering {
	a, b := a, b
	if order := slice.cmp(a.zoom, b.zoom); order != .Equal {
		return order
	}
	if order := slice.cmp(int(a.at_north_pole), int(b.at_north_pole)); order != .Equal {
		return order
	}
	if order := slice.cmp(int(a.at_south_pole), int(b.at_south_pole)); order != .Equal {
		return order
	}
	return mln_engine.tile_mask_cmp(&a.mask, &b.mask)
}

@(private = "file")
globe_tile_mesh_cache_mesh_destroy :: proc(self: ^Globe_Tile_Mesh_Cache_Mesh) {
	mln_engine.tile_mask_destroy(&self.mask)
	self^ = {}
}

// The grids a layer has built so far, one per zoom, pole row and mask: the
// mesh depends on nothing else.
//
// Make it with `globe_tile_mesh_cache_make`; free it with
// `globe_tile_mesh_cache_destroy`.
@(private)
Globe_Tile_Mesh_Cache :: struct {
	uses:   u64,
	// Its `allocator` is that of the keys' masks and the entries' ranges.
	meshes: mln_style.Sorted_Map(Globe_Tile_Mesh_Cache_Mesh, Entry), // Owned.
}

@(private = "file")
GLOBE_TILE_MESH_CACHE_MAX_MESHES :: 64

@(private)
globe_tile_mesh_cache_destroy :: proc(self: ^Globe_Tile_Mesh_Cache) {
	mln_style.sorted_map_destroy(&self.meshes)
	self^ = {}
}

// An empty cache. Returns memory from `allocator`; free with
// `globe_tile_mesh_cache_destroy`.
@(private, require_results)
globe_tile_mesh_cache_make :: proc(allocator := context.allocator) -> Globe_Tile_Mesh_Cache {
	return {
		meshes = mln_style.sorted_map_make(
			Globe_Tile_Mesh_Cache_Mesh,
			Entry,
			globe_tile_mesh_cache_mesh_destroy,
			entry_destroy,
			globe_tile_mesh_cache_mesh_cmp,
			allocator,
		),
	}
}

// The globe grid of the parts of the tile `canonical` that `mask`
// keeps, made through `res`. Borrowed: valid until the cache changes.
@(private, require_results)
globe_tile_mesh_cache_get :: proc(
	self: ^Globe_Tile_Mesh_Cache,
	res: ^mln_engine.Resources,
	canonical: mln_style.Canonical_Tile_ID,
	mask: ^mln_engine.Tile_Mask,
) -> ^Tile_Geometry {
	allocator := self.meshes.allocator
	// Borrows `mask` for the lookup.
	key := Globe_Tile_Mesh_Cache_Mesh {
		zoom          = canonical.z,
		at_north_pole = canonical.y == 0,
		at_south_pole = canonical.y == (u32(1) << (canonical.z & 31)) - 1,
		mask          = mask^,
	}
	entry, found := mln_style.sorted_map_get(&self.meshes, key)
	// Tiles that are loading go through many masks; the one used longest
	// ago makes room, so the meshes every frame draws stay. The draws share
	// the meshes' buffers, so they keep theirs.
	if !found && mln_style.sorted_map_len(&self.meshes) >= GLOBE_TILE_MESH_CACHE_MAX_MESHES {
		oldest := 0
		for &mesh, i in mln_style.sorted_map_values(&self.meshes) {
			if mesh.last_use < mln_style.sorted_map_values(&self.meshes)[oldest].last_use {
				oldest = i
			}
		}
		removed, _ := mln_style.sorted_map_remove(&self.meshes, mln_style.sorted_map_keys(&self.meshes)[oldest])
		entry_destroy(&removed)
	}
	self.uses += 1
	if !found {
		data := globe_mesh_data(canonical, mask, allocator)
		defer globe_mesh_data_destroy(&data)
		mesh := tile_geometry_make(res, data.vertices[:], data.indices[:], data.segments[:], allocator)
		key.mask = mln_engine.tile_mask_clone(mask, allocator)
		_, _ = mln_style.sorted_map_insert(&self.meshes, key, Entry{mesh = mesh})
		entry, _ = mln_style.sorted_map_get(&self.meshes, key)
	}
	entry.last_use = self.uses
	return &entry.mesh
}
