package mln_builtins

import "base:intrinsics"
import "core:math"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// A line integrates the Gaussian between its endpoints. Splitting
// a segment at a vertex or tile boundary preserves the integral.
//
// A Gaussian convolved with a polygon is its solid fill minus a boundary
// integral. In polar coordinates about the fragment, the Gaussian mass
// beyond radius r per radian is exp(-r²/2) / (2π), in units of sigma.
// Each directed edge subtracts that tail on the inside and adds it on the
// outside. Oppositely directed edges of adjacent tile pieces cancel.
//
// Over terrain, a polygon is a mesh of triangles that stand on the ground,
// and its heat is the sum of theirs. Where two triangles that share an
// edge lie on either side of it on the screen, their strips of the edge
// cancel. Where a ridge folds the mesh onto itself on the screen, the two
// lie on one side, and their strips add up. So an edge that two triangles
// share has one strip, which knows both third vertices and draws, for
// both triangles, only where they fold.
//
// Adding many short edges to a fill loses their tails at half precision.
// Keep points in red, multiples of 1/256 in green (exact through 8), and
// the signed remainder in blue. On unsigned targets red and green store
// positive and negative mass in units of the layer's density range. Blue
// and alpha store the rounding residuals at 32 times that scale so short
// edges can contribute less than a byte step.

// The four meshes share a program. Each instance supplies one triangle
// or segment and one set of paint attributes, regardless of strip size.
// derive(Wire)
@(private)
Shape :: enum {
	Fill,
	Boundary,
	// Shared interior edges of a terrain mesh, drawn only on standing
	// projections where adjacent triangles fold onto the same side.
	Fold,
	Line,
}

@(private)
Shape_Instance :: struct {
	a: [2]i16,
	b: [2]i16,
	c: [2]i16,
}
#assert(size_of(Shape_Instance) == 12)
#assert(offset_of(Shape_Instance, a) == 0)
#assert(offset_of(Shape_Instance, b) == 4)
#assert(offset_of(Shape_Instance, c) == 8)
#assert(!intrinsics.type_struct_has_implicit_padding(Shape_Instance))

// The attributes that `mln_engine.vertex_binding_of` takes beside the type.
@(private, rodata)
shape_instance_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "start_pos", format = .Short2, offset = u32(offset_of(Shape_Instance, a))},
	{name = "end_pos", format = .Short2, offset = u32(offset_of(Shape_Instance, b))},
	{name = "third_pos", format = .Short2, offset = u32(offset_of(Shape_Instance, c))},
}

@(private = "file", require_results)
shape_instance_make :: proc(points: [3]mln_style.Geometry_Coordinate) -> Shape_Instance {
	a, b, c := points[0], points[1], points[2]
	return {a = a, b = b, c = c}
}

// The third vertex of the triangle across a strip's edge, from the start
// to the end. A strip whose edge only one triangle has repeats its own
// third vertex.
@(private)
Neighbor :: struct {
	pos: [2]i16,
}
#assert(size_of(Neighbor) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Neighbor))

// The attributes that `mln_engine.vertex_binding_of` takes beside the type.
@(private, rodata)
neighbor_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "neighbor_pos", format = .Short2, offset = u32(offset_of(Neighbor, pos))},
}

// An instance's neighbor position where it has none: its third vertex.
@(private)
OWN_THIRD :: mln_engine.Vertex_Attribute {
	name   = "neighbor_pos",
	format = .Short2,
	offset = u32(offset_of(Shape_Instance, c)),
}

// Make it with `shape_bucket_make`; free it with `shape_bucket_destroy`.
// `shape_bucket_write` and `shape_bucket_read` are written by hand: they need
// the binders' table.
@(private)
Shape_Bucket :: struct {
	shape:     Shape,
	instances: mln_engine.Geometry_List(Shape_Instance), // Owned.
	// One for each instance, or none where no instance has a neighbor. Owned.
	neighbors: mln_engine.Geometry_List(Neighbor),
	binders:   mln_engine.Layer_Binders(Heatmap_Binders), // Owned.
	// Each instance's start, end and third position, plus its neighbor when
	// `shape_bucket_has_neighbors`, kept before the instances move so terrain
	// heights and fallback masks can read them. Owned. Not part of the wire
	// form.
	positions: [dynamic][2]i16,
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `shape_bucket_destroy`.
@(private, require_results)
shape_bucket_clone :: proc(self: ^Shape_Bucket, allocator := context.allocator) -> Shape_Bucket {
	return {
		shape = self.shape,
		instances = mln_engine.geometry_list_clone(&self.instances, allocator),
		neighbors = mln_engine.geometry_list_clone(&self.neighbors, allocator),
		binders = mln_engine.layer_binders_clone(&self.binders, heatmap_binders_type.clone, allocator),
		positions = slice.clone_to_dynamic(self.positions[:], allocator),
	}
}

@(private)
shape_bucket_destroy :: proc(self: ^Shape_Bucket) {
	mln_engine.geometry_list_destroy(&self.instances)
	mln_engine.geometry_list_destroy(&self.neighbors)
	mln_engine.layer_binders_destroy(&self.binders)
	delete(self.positions)
	self^ = {}
}

// Writes the fields in order but `positions`, the binders with
// `heatmap_binders_type`.
@(private)
shape_bucket_write :: proc(self: ^Shape_Bucket, w: ^mln_wire.Writer) {
	shape_write(&self.shape, w)
	mln_engine.geometry_list_write(&self.instances, w)
	mln_engine.geometry_list_write(&self.neighbors, w)
	mln_engine.layer_binders_write(&self.binders, w, &heatmap_binders_type)
}

// Reads what `shape_bucket_write` wrote, with no positions, into memory from
// `context.allocator`. Free it with `shape_bucket_destroy`.
@(private)
shape_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Shape_Bucket, ok: bool) {
	value.positions = make([dynamic][2]i16)
	read: {
		value.shape = shape_read(Shape, r) or_break read
		value.instances = mln_engine.geometry_list_read(type_of(value.instances), r) or_break read
		value.neighbors = mln_engine.geometry_list_read(type_of(value.neighbors), r) or_break read
		value.binders = mln_engine.layer_binders_read(r, &heatmap_binders_type) or_break read
		return value, true
	}
	shape_bucket_destroy(&value)
	return {}, false
}

// A bucket of no instances of `shape`. Takes ownership of `binders`. Its lists
// grow in memory from `allocator`; free it with `shape_bucket_destroy`.
@(private, require_results)
shape_bucket_make :: proc(
	shape: Shape,
	binders: mln_engine.Layer_Binders(Heatmap_Binders),
	allocator := context.allocator,
) -> Shape_Bucket {
	return {
		shape = shape,
		binders = binders,
		instances = mln_engine.geometry_list_default(Shape_Instance, allocator),
		neighbors = mln_engine.geometry_list_default(Neighbor, allocator),
		positions = make([dynamic][2]i16, allocator),
	}
}

// Whether each instance has a neighbor position of its own.
@(private, require_results)
shape_bucket_has_neighbors :: proc(self: ^Shape_Bucket) -> bool {
	return(
		!mln_engine.geometry_list_is_empty(&self.neighbors) &&
		mln_engine.geometry_list_len(&self.neighbors) == mln_engine.geometry_list_len(&self.instances) \
	)
}

@(private)
shape_bucket_upload :: proc(self: ^Shape_Bucket, up: ^mln_engine.Upload) {
	if mln_engine.upload_caps(up) != nil && !mln_engine.geometry_list_is_moved(&self.instances) {
		instances := mln_engine.geometry_list_data(&self.instances)
		positions: [dynamic][2]i16
		if shape_bucket_has_neighbors(self) {
			positions = make([dynamic][2]i16, 0, 4 * len(instances), self.positions.allocator)
			for n, i in mln_engine.geometry_list_data(&self.neighbors) {
				v := instances[i]
				append(&positions, v.a, v.b, v.c, n.pos)
			}
		} else {
			positions = make([dynamic][2]i16, 0, 3 * len(instances), self.positions.allocator)
			for v in instances {
				append(&positions, v.a, v.b, v.c)
			}
		}
		delete(self.positions)
		self.positions = positions
	}
	mln_engine.upload_list(up, &self.instances)
	if !mln_engine.geometry_list_is_empty(&self.neighbors) {
		mln_engine.upload_list(up, &self.neighbors)
	}
	upload_paint(up, &self.binders)
}

// Adds the lines of `geometry`, closed if `close`, cut to the tile if `clip`.
// `include_bottom` keeps those along the tile's south edge then.
@(private)
shape_bucket_add_lines :: proc(
	self: ^Shape_Bucket,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	close: bool,
	granularity: u32,
	clip: bool,
	include_bottom: bool,
) {
	EXTENT :: i16(mln_style.EXTENT)
	for ring in geometry.rings {
		// Close the original ring before clipping. Closing a clipped
		// ring would draw a hot line down every tile boundary.
		subdivided: mln_style.Geometry_Coordinates
		defer delete(subdivided)
		line := ring[:]
		if granularity >= 2 || (close && len(line) != 0 && line[0] != line[len(line) - 1]) {
			subdivided = subdivide_vertex_line(line, granularity, close)
			line = subdivided[:]
		}
		for i in 0 ..< len(line) - 1 {
			segment := [2]mln_style.Geometry_Coordinate{line[i], line[i + 1]}
			if clip {
				segment = clip_to_box(segment, 0, 0, EXTENT, EXTENT, include_bottom) or_continue
			}
			shape_bucket_segment(self, segment)
		}
	}
}

// `edges` takes the polygons' boundaries, and `folds`, which may be nil, the
// edges that the triangles of their terrain meshes share.
//
// It uses the thread's shared tessellator, so a test that calls this ends with
// `defer support.run_thread_destructors()`.
@(private)
shape_bucket_add_polygons :: proc(
	self: ^Shape_Bucket,
	edges: ^Shape_Bucket,
	folds: ^Shape_Bucket,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	granularity: u32,
	clip: bool,
) {
	reaches_outside :: proc(polygon: ^mln_style.Tile_Feature_Geometry_Collection) -> bool {
		EXTENT :: i16(mln_style.EXTENT)
		for ring in polygon.rings {
			for p in ring {
				if p.x < 0 || p.x > EXTENT || p.y < 0 || p.y > EXTENT {
					return true
				}
			}
		}
		return false
	}
	tessellator := shared_tessellator_take()
	defer shared_tessellator_put(&tessellator)
	polygons := mln_style.classify_rings(geometry)
	defer delete(polygons, context.allocator)
	for &polygon in polygons {
		if clip && reaches_outside(&polygon) {
			clipped := mln_engine.clip_polygon_to_tile(&polygon)
			mln_style.tile_feature_geometry_collection_destroy(&polygon)
			parts := mln_style.classify_rings(&clipped)
			mln_style.tile_feature_geometry_collection_destroy(&clipped)
			defer delete(parts, context.allocator)
			for part in parts {
				shape_bucket_polygon(self, edges, folds, part, granularity, &tessellator)
			}
		} else {
			shape_bucket_polygon(self, edges, folds, polygon, granularity, &tessellator)
		}
	}
}

@(private)
shape_bucket_triangle :: proc(self, edges: ^Shape_Bucket, points: [3]mln_style.Geometry_Coordinate) {
	filled, ok := shape_bucket_fill_triangle(self, points)
	if !ok {
		return
	}
	a, b, c := filled[0], filled[1], filled[2]
	append(
		mln_engine.geometry_list_values(&edges.instances),
		shape_instance_make({a, b, c}),
		shape_instance_make({b, c, a}),
		shape_instance_make({c, a, b}),
	)
}

// Fills the triangle, unless it has no area (then not ok), and returns its
// points clockwise with y down (positive `mln_style.signed_area`), which is
// back-facing in clip space.
@(private = "file")
shape_bucket_fill_triangle :: proc(
	self: ^Shape_Bucket,
	points: [3]mln_style.Geometry_Coordinate,
) -> (
	filled: [3]mln_style.Geometry_Coordinate,
	ok: bool,
) {
	points := points
	winding := mln_style.signed_area(points[:])
	if winding == 0.0 {
		return {}, false
	}
	if winding < 0.0 {
		points[0], points[1] = points[1], points[0]
	}
	append(mln_engine.geometry_list_values(&self.instances), shape_instance_make(points))
	return points, true
}

// Orders the edges from `side[0]` to `side[1]`, whichever way they run: by the
// lesser of the two ends, then the greater, each by x, then y.
@(private = "file")
edge_key :: proc(side: [3]mln_style.Geometry_Coordinate) -> u64 {
	key :: proc(p: mln_style.Geometry_Coordinate) -> u64 {
		return u64(i64(p.x) - i64(min(i16))) << 16 | u64(i64(p.y) - i64(min(i16)))
	}
	a, b := key(side[0]), key(side[1])
	return min(a, b) << 32 | max(a, b)
}

// Adds a strip for each edge of `triangles`, counterclockwise triangles
// of a mesh: shared opposite-direction edges go into `folds` with the
// adjacent triangle's third vertex as neighbor, and outer edges go into
// `self`.
@(private = "file")
shape_bucket_mesh_edges :: proc(self, folds: ^Shape_Bucket, triangles: [][3]mln_style.Geometry_Coordinate) {
	sides := make([dynamic][3]mln_style.Geometry_Coordinate, 0, 3 * len(triangles))
	defer delete(sides)
	for triangle in triangles {
		a, b, c := triangle[0], triangle[1], triangle[2]
		append(&sides, [3]mln_style.Geometry_Coordinate{a, b, c})
		append(&sides, [3]mln_style.Geometry_Coordinate{b, c, a})
		append(&sides, [3]mln_style.Geometry_Coordinate{c, a, b})
	}
	support.sort_unstable_by_key(sides[:], edge_key)
	outer := mln_engine.geometry_list_values(&self.instances)
	fold_instances := mln_engine.geometry_list_values(&folds.instances)
	fold_neighbors := mln_engine.geometry_list_values(&folds.neighbors)
	rest := sides[:]
	for len(rest) != 0 {
		first := rest[0]
		count := 0
		for count < len(rest) {
			side := rest[count]
			if !((side[0] == first[0] && side[1] == first[1]) || (side[0] == first[1] && side[1] == first[0])) {
				break
			}
			count += 1
		}
		group := rest[:count]
		rest = rest[count:]
		if len(group) == 2 && group[0][0] == group[1][1] && group[0][1] == group[1][0] {
			d := group[1][2]
			append(fold_instances, shape_instance_make(group[0]))
			append(fold_neighbors, Neighbor{pos = d})
			continue
		}
		for side in group {
			append(outer, shape_instance_make(side))
		}
	}
}

@(private)
shape_bucket_segment :: proc(self: ^Shape_Bucket, points: [2]mln_style.Geometry_Coordinate) {
	a, b := points[0], points[1]
	if a != b {
		append(mln_engine.geometry_list_values(&self.instances), shape_instance_make({a, b, b}))
	}
}

// `folds` may be nil. Takes ownership of `polygon`, whose holes it limits.
@(private = "file")
shape_bucket_polygon :: proc(
	self: ^Shape_Bucket,
	edges: ^Shape_Bucket,
	folds: ^Shape_Bucket,
	polygon: mln_style.Tile_Feature_Geometry_Collection,
	granularity: u32,
	t: ^Tessellator,
) {
	polygon := polygon
	defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
	if len(polygon.rings) == 0 {
		return
	}
	area := mln_style.signed_area(polygon.rings[0][:])
	if area == 0.0 {
		return
	}
	mln_engine.limit_holes(&polygon, 500)
	// Without a heatmap layer, a build may have no `subdivide_polygon_grid` and no
	// `tessellator_triangulate`.
	when FEATURE_LAYER_HEATMAP {
		if folds != nil {
			// A ridge can fold the projected surface back onto itself.
			// The triangles then overlap and both add heat. The edges
			// they share keep strips in `folds`, which smooth the fold.
			mesh := subdivide_polygon_grid(&polygon, granularity, false, t)
			defer subdivided_polygon_destroy(&mesh)
			triangles := make([dynamic][3]mln_style.Geometry_Coordinate, 0, len(mesh.triangles))
			defer delete(triangles)
			for tri in mesh.triangles {
				corners := [3]mln_style.Geometry_Coordinate {
					mesh.vertices[tri[0]],
					mesh.vertices[tri[1]],
					mesh.vertices[tri[2]],
				}
				if filled, ok := shape_bucket_fill_triangle(self, corners); ok {
					append(&triangles, filled)
				}
			}
			shape_bucket_mesh_edges(edges, folds, triangles[:])
			return
		}
		boundary :: proc(edges: ^Shape_Bucket, area: f64, a, b: mln_style.Geometry_Coordinate) {
			if a == b {
				return
			}
			a, b := a, b
			if !(area > 0.0) {
				a, b = b, a
			}
			append(mln_engine.geometry_list_values(&edges.instances), shape_instance_make({a, b, b}))
		}
		fill :: proc(self: ^Shape_Bucket, points: []mln_style.Geometry_Coordinate, triangles: [][3]u32) {
			instances := mln_engine.geometry_list_values(&self.instances)
			if needed := len(instances) + len(triangles); needed > cap(instances) {
				// Grows by doubling, as this runs once per polygon: `reserve`
				// alone grows to just the length.
				reserve(instances, max(needed, 2 * cap(instances)))
			}
			for tri in triangles {
				shape_bucket_fill_triangle(self, {points[tri[0]], points[tri[1]], points[tri[2]]})
			}
		}
		if granularity >= 2 {
			mesh := subdivide_polygon_grid(&polygon, granularity, true, t)
			defer subdivided_polygon_destroy(&mesh)
			fill(self, mesh.vertices[:], mesh.triangles[:])
			for line in mesh.lines {
				boundary(edges, area, mesh.vertices[line[0]], mesh.vertices[line[1]])
			}
		} else {
			points := make([dynamic]mln_style.Geometry_Coordinate)
			defer delete(points)
			for ring in polygon.rings {
				append(&points, ..ring[:])
			}
			fill(self, points[:], tessellator_triangulate(t, polygon.rings[:]))
			for ring in polygon.rings {
				for a, i in ring {
					boundary(edges, area, a, ring[i + 1 if i + 1 < len(ring) else 0])
				}
			}
		}
	}
}

@(private)
Shape_Corner :: struct {
	corner: [2]i16,
}
#assert(size_of(Shape_Corner) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Shape_Corner))

// The attributes that `mln_engine.vertex_binding_of` takes beside the type.
@(private, rodata)
shape_corner_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "corner", format = .Short2, offset = u32(offset_of(Shape_Corner, corner))},
}

// X selects the start (−), end (+) or third vertex (0). A fill has
// Y = 0. Boundary strips use ±1 at the edge and ±2 at the strip's reach,
// at most four sigma, which the vertex shader shortens where the edge's
// tail stays below 1/16 of a color ramp step, and narrows at the
// ends to the circle of that reach around each endpoint. They share the
// fill's endpoints so the rasterizer chooses the side even when the
// sample is exactly on an edge.
@(private = "file")
POLYGON :: [15][2]i16 {
	{-1, 0},
	{1, 0},
	{0, 0},
	{-2, -1},
	{-1, -1},
	{1, -1},
	{2, -1},
	{-2, -2},
	{2, -2},
	{-2, 1},
	{-1, 1},
	{1, 1},
	{2, 1},
	{-2, 2},
	{2, 2},
}
@(private = "file")
// odinfmt: disable
POLYGON_INDEXES :: [27]u16{
	0, 1, 2,
	3, 4, 7,  4, 5, 7,   5, 8, 7,   5, 6, 8,
	9,10,13, 10,11,13,  11,14,13,  11,12,14,
}
// odinfmt: enable

// The line grid steps by half the strip's reach (Y = 3..7) across the
// strip and past each endpoint. The source line is already subdivided lengthwise.
// Small kernels use only the four outer corners.
@(private = "file")
LINE_COLUMNS :: [6]i16{-3, -2, -1, 1, 2, 3}
@(private = "file")
LINE_ROWS :: [5]i16{3, 4, 5, 6, 7}

// Free it with `shape_template_destroy`.
@(private)
Shape_Template :: struct {
	vertices: mln_engine.Vertex_Buffer, // Owned.
	indexes:  mln_engine.Index_Buffer, // Owned.
}

@(private)
shape_template_destroy :: proc(self: ^Shape_Template) {
	mln_engine.vertex_buffer_destroy(&self.vertices)
	mln_engine.store_shared_destroy(&self.indexes)
	self^ = {}
}

@(private)
SHAPE_TEMPLATE_VERTEX_COUNT :: len(POLYGON) + len(LINE_COLUMNS) * len(LINE_ROWS)

// Builds the template buffers through `res`. Free it with
// `shape_template_destroy`.
@(private, require_results)
shape_template_make :: proc(res: ^mln_engine.Resources) -> Shape_Template {
	vertices := make([dynamic]Shape_Corner, 0, SHAPE_TEMPLATE_VERTEX_COUNT)
	defer delete(vertices)
	for corner in POLYGON {
		append(&vertices, Shape_Corner{corner = corner})
	}
	for y in LINE_ROWS {
		for x in LINE_COLUMNS {
			append(&vertices, Shape_Corner{corner = {x, y}})
		}
	}
	COLS :: u16(len(LINE_COLUMNS))
	ROWS :: u16(len(LINE_ROWS))
	indexes := make([dynamic]u16)
	defer delete(indexes)
	for index in POLYGON_INDEXES {
		append(&indexes, index)
	}
	quad :: proc(indexes: ^[dynamic]u16, x, y, width, height: u16) {
		a := u16(len(POLYGON)) + y * COLS + x
		b := a + height * COLS
		append(indexes, a, a + width, b + width, a, b + width, b)
	}
	quad(&indexes, 0, 0, COLS - 1, ROWS - 1)
	for y in 0 ..< ROWS - 1 {
		for x in 0 ..< COLS - 1 {
			quad(&indexes, x, y, 1, 1)
		}
	}
	return {
		vertices = mln_engine.resources_vertices(res, vertices[:]),
		indexes = mln_engine.resources_indexes(res, indexes[:]),
	}
}

// The draw calls of `bucket`'s instances: for lines, the four outer corners'
// quad, then the grid. Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
shape_template_ranges :: proc(
	bucket: ^Shape_Bucket,
	allocator := context.allocator,
) -> [dynamic]mln_engine.Draw_Range {
	range :: proc(bucket: ^Shape_Bucket, first_index, index_count: u32) -> mln_engine.Draw_Range {
		return {
			first_index = first_index,
			index_count = index_count,
			instance_count = u32(mln_engine.geometry_list_len(&bucket.instances)),
		}
	}
	ranges := make([dynamic]mln_engine.Draw_Range, 0, 2, allocator)
	switch bucket.shape {
	case .Fill:
		append(&ranges, range(bucket, 0, 3))
	case .Boundary, .Fold:
		append(&ranges, range(bucket, 3, 24))
	case .Line:
		FIRST :: u32(len(POLYGON_INDEXES))
		CELLS :: u32((len(LINE_COLUMNS) - 1) * (len(LINE_ROWS) - 1))
		append(&ranges, range(bucket, FIRST, 6), range(bucket, FIRST + 6, 6 * CELLS))
	}
	return ranges
}

// Owen's T for an endpoint at tangential distance t and perpendicular
// distance h. Columns sample u = t / (h + t), so the shader needs no atan.
// Rows cover h in [0, 4] standard deviations. T is in [0, 1/4]. Store it
// in two channels so linear filtering preserves small differences between
// the two endpoints of a short edge. An RG sample decodes as
// (256 R + G) / 1028, since 4 × 65535 / 255 = 1028.
//
// The table is 33 texels on a side, which the shaders' lookups assume.
// Neighboring fragments look up texels rows apart, so a larger table
// misses in small texture caches. Linear filtering between these texels
// stays within 0.0032 of T.
//
// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`.
@(private, require_results)
integral_table :: proc(allocator := context.allocator) -> mln_style.Premultiplied_Image {
	SIDE :: 33
	SUBSTEPS :: 8
	STEP :: f64(1.0) / f64(SIDE - 1)
	// A part of the integral: its width, and what h² is multiplied by in its
	// exponent.
	Subinterval :: struct {
		width:    f64,
		exponent: f64,
	}
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {u32(SIDE), u32(SIDE)}, allocator)
	angles: [SIDE]f64
	for &angle, i in angles {
		u := f64(i) * STEP
		angle = support.atan2(u, 1.0 - u)
	}
	intervals: [SIDE - 1][SUBSTEPS]Subinterval
	for &subintervals, i in intervals {
		start, end := angles[i], angles[i + 1]
		width := (end - start) / f64(SUBSTEPS)
		for &subinterval, k in subintervals {
			scale := 1.0 / math.cos(start + (f64(k) + 0.5) * width)
			subinterval = {width / math.TAU, -0.5 * scale * scale}
		}
	}
	for row in 0 ..< len(image.data) / (4 * SIDE) {
		pixels := image.data[row * 4 * SIDE:][:4 * SIDE]
		h := 4.0 * f64(row) * STEP
		mass := 0.0
		copy(pixels[:4], []u8{0, 0, 0, 255})
		for &subintervals, i in intervals {
			for subinterval in subintervals {
				mass += math.exp(h * h * subinterval.exponent) * subinterval.width
			}
			texel := support.saturating_cast(u16, support.round(mass * 4.0 * 65535.0))
			copy(pixels[4 * (i + 1):], []u8{u8(texel >> 8), u8(texel), 0, 255})
		}
	}
	return image
}
