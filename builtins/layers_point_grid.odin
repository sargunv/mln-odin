package mln_builtins

import "base:intrinsics"
import "core:math/linalg"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The template that points are instances of, a quad and a 3 by 3 grid, and
// what draws with it.
//
// Circles instance `Point_Grid_Template` for every point (selecting its
// 6-index unit quad on flat projections and small globe circles, or its
// 54-index 3 by 3 grid when a map-aligned circle curves over the globe).
// Heatmap point buckets store four vertices per point (`add_point_quads`)
// and use `Point_Draw` to lazily instance the 3 by 3 grid at `4 * stride`
// when a globe kernel sags under the sphere.

// The per-vertex template coordinate in `[-1, 1]` read by instanced point
// programs (`programs_circle` and `programs_heatmap_grid`).
@(private)
EXTRUDE :: mln_gfx.Attribute {
	name     = "extrude",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

// Cells along each axis of the curved point grid.
@(private = "file")
GRID_CELLS :: u16(3)
// Vertices along each axis of the grid.
@(private = "file")
GRID_SIDE :: int(GRID_CELLS) + 1
// Vertices in the template (`4 * 4`, whose four corners form the unit quad).
@(private)
GRID_VERTICES :: GRID_SIDE * GRID_SIDE
// Triangle indices in the unit quad (`2 * 3`), stored at the start of the
// template index buffer.
@(private)
QUAD_INDEXES :: u32(6)
// Offset of the 3 by 3 grid indices in the template index buffer.
@(private = "file")
GRID_FIRST_INDEX :: QUAD_INDEXES
// Triangle indices in the 3 by 3 grid (`3 * 3 * 2 * 3`).
@(private)
GRID_INDEXES :: u32(GRID_CELLS) * u32(GRID_CELLS) * 6

// Chord sag threshold, in screen pixels, above which a map-aligned point
// switches from a single quad to the 3 by 3 grid on the globe.
//
// A single quad whose corners sit on the sphere at angular radius `a` sinks at
// its center by `R * (1 - cos(a * sqrt(2))) ≈ r² / R = r² * globe_extrude_scale`.
// Half a pixel keeps curvature error sub-pixel while keeping small points and
// zoomed-in tiles on single quads.
@(private)
MAX_QUAD_SAG_PX :: f32(0.5)

// Whether a map-aligned point of maximum screen radius `max_radius_px` sags
// more than `max_sag_px` on a single quad at `globe_extrude_scale` (radians
// per screen pixel) and `projection_transition`.
@(private, require_results)
needs_globe_grid :: proc(projection_transition, globe_extrude_scale, max_radius_px, max_sag_px: f32) -> bool {
	return(
		projection_transition > 0.0 &&
		globe_extrude_scale > 0.0 &&
		max_radius_px > 0.0 &&
		max_radius_px * max_radius_px * globe_extrude_scale > max_sag_px \
	)
}

// A vertex of the shared point-quad / 3 by 3 grid template.
@(private)
Point_Grid_Vertex :: struct {
	extrude: [2]f32,
}
#assert(size_of(Point_Grid_Vertex) == 8)
#assert(!intrinsics.type_struct_has_implicit_padding(Point_Grid_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private = "file", rodata)
point_grid_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "extrude", format = .Float2, offset = u32(offset_of(Point_Grid_Vertex, extrude))},
}

// Shared 16-vertex template holding both a 6-index unit quad (over the four
// corners) and a 54-index 3 by 3 grid, instanced once per point. Free it with
// `point_grid_template_destroy`.
@(private)
Point_Grid_Template :: struct {
	vertices: mln_engine.Vertex_Buffer, // Owned.
	indexes:  mln_engine.Index_Buffer, // Owned.
}

@(private)
point_grid_template_destroy :: proc(self: ^Point_Grid_Template) {
	mln_engine.vertex_buffer_destroy(&self.vertices)
	mln_engine.store_shared_destroy(&self.indexes)
	self^ = {}
}

// Builds the template buffers through `res`. Free it with
// `point_grid_template_destroy`.
@(private, require_results)
point_grid_template_make :: proc(res: ^mln_engine.Resources) -> Point_Grid_Template {
	vertices := grid_vertices(context.temp_allocator)
	indexes := grid_indexes(context.temp_allocator)
	vertex_buffer := mln_engine.resources_vertices(res, vertices)
	return {vertices = vertex_buffer, indexes = mln_engine.resources_indexes(res, indexes)}
}

// The per-vertex binding of the template's `extrude` coordinates. Free it with
// `mln_engine.vertex_binding_destroy`.
@(private, require_results)
point_grid_template_vertex_binding :: proc(self: ^Point_Grid_Template) -> mln_engine.Vertex_Binding {
	return mln_engine.vertex_binding_of(Point_Grid_Vertex, &self.vertices, point_grid_vertex_attributes[:])
}

// The template's triangle index buffer (unit quad followed by 3 by 3 grid):
// another handle of it. Free it with `mln_engine.store_shared_destroy`.
@(private, require_results)
point_grid_template_indexes :: proc(self: ^Point_Grid_Template) -> mln_engine.Index_Buffer {
	return mln_engine.store_shared_clone(&self.indexes)
}

// The instanced unit-quad draw range for `point_count` points starting at
// `first_instance`.
@(private, require_results)
point_grid_template_quad_range :: proc(first_instance, point_count: u32) -> mln_engine.Draw_Range {
	return {index_count = QUAD_INDEXES, first_instance = first_instance, instance_count = point_count}
}

// The instanced 3 by 3 grid draw range for `point_count` points starting
// at `first_instance`.
@(private, require_results)
point_grid_template_grid_range :: proc(first_instance, point_count: u32) -> mln_engine.Draw_Range {
	return {
		first_index = GRID_FIRST_INDEX,
		index_count = GRID_INDEXES,
		first_instance = first_instance,
		instance_count = point_count,
	}
}

// The instanced 3 by 3 grid draw range for `point_count` points from
// instance 0.
@(private, require_results)
point_grid_template_range :: proc(point_count: int) -> mln_engine.Draw_Range {
	return point_grid_template_grid_range(0, u32(point_count))
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
grid_vertices :: proc(allocator := context.allocator) -> []Point_Grid_Vertex {
	coords := [4]f32{-1.0, f32(-1.0) / f32(3.0), f32(1.0) / f32(3.0), 1.0}
	vertices := make([dynamic]Point_Grid_Vertex, 0, GRID_VERTICES, allocator)
	for y in coords {
		for x in coords {
			append(&vertices, Point_Grid_Vertex{extrude = {x, y}})
		}
	}
	return vertices[:]
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
grid_indexes :: proc(allocator := context.allocator) -> []u16 {
	side := GRID_CELLS + 1
	indexes := make([dynamic]u16, 0, int(QUAD_INDEXES + GRID_INDEXES), allocator)
	// Unit quad over the four outer corners of the 4 by 4 vertex grid.
	top_right := GRID_CELLS
	bottom_left := GRID_CELLS * side
	bottom_right := bottom_left + GRID_CELLS
	append(&indexes, 0, top_right, bottom_right, 0, bottom_left, bottom_right)
	for y in 0 ..< GRID_CELLS {
		for x in 0 ..< GRID_CELLS {
			lower := y * side + x
			upper := (y + 1) * side + x
			append(&indexes, lower, lower + 1, upper + 1, lower, upper, upper + 1)
		}
	}
	return indexes[:]
}

// Steps `binding` by four vertices per instance, reading vertex 0 of each
// point's quad (`add_point_quads`) once per point. Takes ownership of
// `binding`, which the result replaces.
@(private, require_results)
per_quad :: proc(binding: mln_engine.Vertex_Binding) -> mln_engine.Vertex_Binding {
	binding := binding
	// WebGL limits `vertexAttribPointer` strides to 255 bytes.
	assert(int(binding.stride) * 4 <= 255)
	binding.stride *= 4
	return binding
}

// A tile's point draw: its default single-quad mesh, an optional lazily
// created instanced 3 by 3 grid mesh sharing the same buffers, and the
// terrain heights shared by both.
//
// Free it with `point_draw_destroy`.
@(private)
Point_Draw :: struct {
	quad:           mln_engine.Objects_Mesh, // Owned.
	grid:           Maybe(mln_engine.Objects_Mesh), // Owned.
	heights:        mln_engine.Ground_Heights, // Owned.
	heights_buffer: Maybe(mln_engine.Vertex_Buffer), // Owned.
}

@(private)
point_draw_destroy :: proc(self: ^Point_Draw) {
	mln_engine.objects_mesh_destroy(&self.quad)
	if grid, ok := &self.grid.?; ok {
		mln_engine.objects_mesh_destroy(grid)
	}
	mln_engine.ground_heights_destroy(&self.heights)
	if buffer, ok := &self.heights_buffer.?; ok {
		mln_engine.vertex_buffer_destroy(buffer)
	}
	self^ = {}
}

// Updates paint attributes on the quad mesh and, if built, on the
// instanced grid mesh.
@(private)
point_draw_set_paint :: proc(self: ^Point_Draw, res: ^mln_engine.Resources, paint: ^mln_engine.Vertex_Binding) {
	mln_engine.objects_mesh_set_paint(&self.quad, res, paint)
	if grid, ok := &self.grid.?; ok {
		binding := per_quad(mln_engine.vertex_binding_clone(paint))
		defer mln_engine.vertex_binding_destroy(&binding)
		mln_engine.objects_mesh_set_paint(grid, res, &binding)
	}
}

// Over `ground`, unless it is nil, samples the ground height under each point's
// center in `tile` (`centers` has one entry per point) and binds it to the quad
// mesh and, if built, the grid mesh, as the attribute `name`, a static string.
// What the heights keep is memory from `allocator`.
@(private)
point_draw_stand :: proc(
	self: ^Point_Draw,
	res: ^mln_engine.Resources,
	ground: ^mln_engine.Frame_Ground,
	tile: mln_engine.Unwrapped_Tile_ID,
	name: string,
	centers: [][2]i16,
	allocator := context.allocator,
) {
	if ground == nil || mln_engine.ground_heights_is_valid_for(&self.heights, ground, tile) {
		return
	}
	bounds := point_bounds(centers)
	tile_ground := mln_engine.frame_ground_tile(ground, tile)
	heights := make([dynamic]f32, 0, len(centers) * 4, context.temp_allocator)
	for center in centers {
		height := mln_engine.tile_ground_height(&tile_ground, ([2]f32)(center))
		append(&heights, height, height, height, height)
	}
	buffer, ok := mln_engine.ground_heights_write_for(&self.heights, res, ground, tile, bounds, heights[:], allocator)
	if !ok {
		return
	}
	binding := mln_engine.height_binding(&buffer, name, allocator)
	defer mln_engine.vertex_binding_destroy(&binding)
	mln_engine.objects_mesh_set_paint(&self.quad, res, &binding)
	if grid, built := &self.grid.?; built {
		binding = per_quad(binding)
		mln_engine.objects_mesh_set_paint(grid, res, &binding)
	}
	if previous, held := &self.heights_buffer.?; held {
		mln_engine.vertex_buffer_destroy(previous)
	}
	self.heights_buffer = buffer
}

// Returns the quad mesh when `use_grid` is false, or the instanced 3 by 3
// grid mesh when `use_grid` is true (building it once via `build_grid`,
// which receives the cached terrain-height buffer if any, else nil, and
// `data`). Borrowed: valid until `self` changes.
//
// `build_grid` is called at most once; the draw owns the mesh that it returns
// (nil for none).
@(private, require_results)
point_draw_mesh :: proc(
	self: ^Point_Draw,
	use_grid: bool,
	build_grid: proc(heights: ^mln_engine.Vertex_Buffer, data: $D) -> Maybe(mln_engine.Objects_Mesh),
	data: D,
) -> ^mln_engine.Objects_Mesh {
	if !use_grid {
		return &self.quad
	}
	if self.grid == nil {
		heights, _ := &self.heights_buffer.?
		self.grid = build_grid(heights, data)
	}
	return (&self.grid.?) or_else &self.quad
}

// The least x and y of `points`, then the greatest; zeros for no points.
@(private = "file", require_results)
point_bounds :: proc(points: [][2]i16) -> [2][2]i16 {
	if len(points) == 0 {
		return {}
	}
	min_, max_ := points[0], points[0]
	for point in points[1:] {
		min_ = linalg.min(min_, point)
		max_ = linalg.max(max_, point)
	}
	return {min_, max_}
}
