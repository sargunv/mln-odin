package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:math"
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion
import mln_wire "mln:wire"

// The vertices and indices are `mln_engine.Geometry_List`s, which a worker fills
// and the bucket's upload moves into the context's stores, which its draws read.

// derive(PaintPropertyBinders(mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Fill_Extrusion_Binders :: struct {
	features:                   mln_engine.Row_Features,
	interleaved_vertex_buffer:  mln_engine.Interleaved_Vertex_Buffer,
	fill_extrusion_color:       Fill_Extrusion_Color_Binder `attributes:"color"`,
	fill_extrusion_roof_color:  mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"roof_color"`,
	fill_extrusion_pattern:     mln_engine.Cross_Faded_Paint_Property_Binder(
		mln_style.Expression_Image,
	) `attributes:"pattern_from,pattern_to,pattern_pixel_ratio"`,
	fill_extrusion_base:        mln_engine.Paint_Property_Binder(f32) `attributes:"base"`,
	fill_extrusion_height:      mln_engine.Paint_Property_Binder(f32) `attributes:"height"`,
	fill_extrusion_opacity:     mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	fill_extrusion_roof_height: mln_engine.Paint_Property_Binder(f32) `attributes:"roof_height"`,
}

// `rows_layout` of the fields as the shaders name them. Patterned extrusions
// read an atlas rectangle and pixel ratio in place of the wall and roof colors.
// Both passes share the other fields.
@(private, require_results)
fill_extrusion_binders_row_layout :: proc(self: ^Fill_Extrusion_Binders, pattern: bool) -> u32 {
	color := Row_Field{&self.fill_extrusion_color.paint_property_binder_base, 0}
	roof := Row_Field{&self.fill_extrusion_roof_color.paint_property_binder_base, 0}
	if pattern {
		color = {&self.fill_extrusion_pattern.paint_property_binder_base, 0}
		roof = {&self.fill_extrusion_pattern.paint_property_binder_base, 2}
	}
	return rows_layout(
		&self.interleaved_vertex_buffer,
		fill_extrusion_binders_source_rows(self),
		[?]Row_Field {
			{&self.fill_extrusion_base.paint_property_binder_base, 0},
			{&self.fill_extrusion_height.paint_property_binder_base, 0},
			{&self.fill_extrusion_opacity.paint_property_binder_base, 0},
			{&self.fill_extrusion_roof_height.paint_property_binder_base, 0},
			color,
			roof,
		},
	)
}

// A vertex of the roof, and the wall instance from it to the next vertex of
// its ring.
@(private)
Fill_Extrusion_Layout_Vertex :: struct {
	a1: [2]i16,
	a2: [2]u16,
}
#assert(size_of(Fill_Extrusion_Layout_Vertex) == 8)
#assert(offset_of(Fill_Extrusion_Layout_Vertex, a1) == 0)
#assert(offset_of(Fill_Extrusion_Layout_Vertex, a2) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Extrusion_Layout_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_extrusion_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Fill_Extrusion_Layout_Vertex, a1))},
	{name = "decimals_ed", format = .U_Short2, offset = u32(offset_of(Fill_Extrusion_Layout_Vertex, a2))},
}

// A `Fill_Extrusion_Layout_Vertex` with its feature's row. Pulled walls have
// three storage bindings, for vertices, paint rows and terrain heights, so the
// row's index is in the vertex buffer.
@(private)
Extrusion_Row_Vertex :: struct {
	pos:         [2]i16,
	decimals_ed: [2]u16,
	feature:     u32,
}
#assert(size_of(Extrusion_Row_Vertex) == 12)
#assert(offset_of(Extrusion_Row_Vertex, decimals_ed) == 4)
#assert(offset_of(Extrusion_Row_Vertex, feature) == 8)
#assert(!intrinsics.type_struct_has_implicit_padding(Extrusion_Row_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
extrusion_row_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Extrusion_Row_Vertex, pos))},
	{name = "decimals_ed", format = .U_Short2, offset = u32(offset_of(Extrusion_Row_Vertex, decimals_ed))},
	{name = "feature", format = .U_Int, offset = u32(offset_of(Extrusion_Row_Vertex, feature))},
}

// A `Fill_Extrusion_Wall_Vertex` with its feature's row.
@(private)
Wall_Row_Vertex :: struct {
	corner: Fill_Extrusion_Static_Vertex,
	vertex: Extrusion_Row_Vertex,
}
#assert(size_of(Wall_Row_Vertex) == 16)
#assert(offset_of(Wall_Row_Vertex, vertex) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Wall_Row_Vertex))

// What a vertex of a bucket with roofs that aren't flat has besides its
// `Fill_Extrusion_Layout_Vertex`: where it is on its polygon's roof.
@(private)
Fill_Extrusion_Roof_Vertex :: struct {
	// How far up the roof the vertex is, in 65535ths, then how high the
	// roof is at its shape's pitch, in `ROOF_HEIGHT_STEPS` of a meter:
	// its height where the style sets none, and 0 for a flat roof, which
	// has no height. Then, of a vertex of the roof's surface, the slope
	// there at that height, east and south, in `ROOF_SLOPE_STEPS` from
	// `ROOF_SLOPE_ZERO`; of a vertex of the outline, how far up the roof
	// the next one is, where its wall ends.
	a1: [4]u16,
}
#assert(size_of(Fill_Extrusion_Roof_Vertex) == 8)
#assert(offset_of(Fill_Extrusion_Roof_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Extrusion_Roof_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_extrusion_roof_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "roof", format = .U_Short4, offset = u32(offset_of(Fill_Extrusion_Roof_Vertex, a1))},
}

// The steps of a meter that a roof vertex holds its roof's height in, and
// those of a slope of 1 that it holds its slope in, from the value of no
// slope. The shaders read them so.
@(private = "file")
ROOF_HEIGHT_STEPS :: f64(16.0)
@(private = "file")
ROOF_SLOPE_STEPS :: f64(1024.0)
@(private = "file")
ROOF_SLOPE_ZERO :: f64(32768.0)

// `fraction` of the way up a roof, in 65535ths.
@(private = "file", require_results)
fill_extrusion_roof_vertex_steps :: proc(fraction: f32) -> u16 {
	return support.saturating_cast(u16, support.round(support.clamp_nan(fraction, 0.0, 1.0) * f32(max(u16))))
}

// A vertex of the surface of a roof that is `height` steps high at its
// pitch, `fraction` of the way up it, where it slopes by `slope` at
// that height.
@(private = "file", require_results)
fill_extrusion_roof_vertex_surface :: proc(fraction: f32, height: u16, slope: [2]f64) -> Fill_Extrusion_Roof_Vertex {
	steps :: proc(slope: f64) -> u16 {
		step := support.clamp_nan(support.round(slope * ROOF_SLOPE_STEPS + ROOF_SLOPE_ZERO), 0.0, f64(max(u16)))
		return support.saturating_cast(u16, step)
	}
	return {a1 = {fill_extrusion_roof_vertex_steps(fraction), height, steps(slope.x), steps(slope.y)}}
}

// A vertex of the outline of such a roof, whose wall rises `fraction`
// of the way up it there and `next` at its other end.
@(private = "file", require_results)
fill_extrusion_roof_vertex_outline :: proc(fraction: f32, height: u16, next: f32) -> Fill_Extrusion_Roof_Vertex {
	return {a1 = {fill_extrusion_roof_vertex_steps(fraction), height, fill_extrusion_roof_vertex_steps(next), 0}}
}

// How a feature's roofs are laid out. Stack-built; never stored.
@(private)
Roof_Style :: struct {
	shape:       mln_style.Fill_Extrusion_Roof_Shape_Type,
	// The bearing that the main slope faces, in degrees clockwise from
	// north, or `mln_style.NO_NUMBER` to orient the roof by `orientation`.
	direction:   f32,
	// How the roof ridge is oriented relative to the footprint when
	// `direction` is `mln_style.NO_NUMBER`.
	orientation: mln_style.Fill_Extrusion_Roof_Orientation_Type,
	// The world the tile is of, which says where north is and how long a
	// meter is.
	world:       ^mln_style.World_Mapping, // Borrowed: valid while the tile is laid out.
}

// A flat roof. Not written after start.
@(private)
roof_style_flat := Roof_Style {
	shape       = .Flat,
	direction   = mln_style.NO_NUMBER,
	orientation = .Along,
	world       = &mln_style.mercator,
}

// The polygons that the roofs of `feature` are laid out over, in place
// of the tile's parts of them: whole, if the roofs aren't flat and the
// tile holds them so; nil otherwise. Each tile that holds a part of a polygon
// then lays out the same roof over it, and draws all of its extrusion. A
// flat roof is the same over each part.
//
// Borrowed from `feature`, or in temp memory.
@(private, require_results)
roof_style_footprints :: proc(
	self: ^Roof_Style,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if self.shape == .Flat {
		return nil
	}
	return mln_style.geometry_tile_feature_whole_polygons(feature)
}

// The point an extrusion of `polygon` stands on over terrain: the floored
// mean of the vertices of its rings, holes too, each ring's closing vertex
// left out.
//
// A ring `R` is a slice or `[dynamic]` of `[2]i16`.
@(private, require_results)
polygon_centroid :: proc(
	polygon: []$R,
) -> [2]i16 where intrinsics.type_is_slice(R) ||
	intrinsics.type_is_dynamic_array(R) {
	sum: [2]i64
	count: i64
	for &points in polygon {
		ring := points[:]
		closed := len(ring) > 1 && ring[0] == ring[len(ring) - 1]
		for p in ring[:len(ring) - int(closed)] {
			sum += ([2]i64)(p)
			count += 1
		}
	}
	count = max(count, 1)
	// A mean of tile coordinates, so it fits an i16.
	return {i16(support.div_euclid(sum.x, count)), i16(support.div_euclid(sum.y, count))}
}

// A corner of the wall quad every instance draws: x picks the instance's
// vertex (0) or the next one (1), y the base (0) or the top (1).
@(private)
Fill_Extrusion_Static_Vertex :: [2]i16

// A corner of a wall drawn without instancing, and the outline vertex the
// wall starts at. A wall reads the next outline vertex four corners
// further on.
@(private)
Fill_Extrusion_Wall_Vertex :: struct {
	corner: Fill_Extrusion_Static_Vertex,
	vertex: Fill_Extrusion_Layout_Vertex,
}
#assert(size_of(Fill_Extrusion_Wall_Vertex) == 12)
#assert(offset_of(Fill_Extrusion_Wall_Vertex, corner) == 0)
#assert(offset_of(Fill_Extrusion_Wall_Vertex, vertex) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Extrusion_Wall_Vertex))

// The roof vertices of the quads of `wall_quad_vertices`: each of `roofs`
// for each corner of its wall. Returns memory from `allocator`; free it with
// `delete`.
@(private, require_results)
wall_quad_roofs :: proc(
	roofs: []Fill_Extrusion_Roof_Vertex,
	allocator := context.allocator,
) -> [dynamic]Fill_Extrusion_Roof_Vertex {
	quads := make([dynamic]Fill_Extrusion_Roof_Vertex, 0, 4 * len(roofs), allocator)
	for roof in roofs {
		append(&quads, roof, roof, roof, roof)
	}
	return quads
}

// The quads of the walls of `vertices`: each vertex with each corner of the
// static quad, in its order. The quad of the wall from a vertex is its four
// corners, and the next four are the next vertex's. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
wall_quad_vertices :: proc(
	vertices: []Fill_Extrusion_Layout_Vertex,
	allocator := context.allocator,
) -> [dynamic]Fill_Extrusion_Wall_Vertex {
	corners := fill_extrusion_vertices()
	defer delete(corners, context.allocator)
	quads := make([dynamic]Fill_Extrusion_Wall_Vertex, 0, len(corners) * len(vertices), allocator)
	for vertex in vertices {
		for corner in corners {
			append(&quads, Fill_Extrusion_Wall_Vertex{corner = corner, vertex = vertex})
		}
	}
	return quads
}

// `wall_quad_vertices` of `vertices` with their features' rows. Returns memory
// from `allocator`; free it with `delete`.
@(private, require_results)
wall_quad_row_vertices :: proc(
	vertices: []Extrusion_Row_Vertex,
	allocator := context.allocator,
) -> [dynamic]Wall_Row_Vertex {
	corners := fill_extrusion_vertices()
	defer delete(corners, context.allocator)
	quads := make([dynamic]Wall_Row_Vertex, 0, len(corners) * len(vertices), allocator)
	for vertex in vertices {
		for corner in corners {
			append(&quads, Wall_Row_Vertex{corner = corner, vertex = vertex})
		}
	}
	return quads
}

// The triangles of the quads of `wall_quad_vertices` whose walls are drawn, and
// their segments, for the walls of vertices whose first `a2` (`decimals_ed`)
// words are at `words`, `stride` bytes apart: the lowest bit of a word marks a
// vertex without a wall, which ends a ring or lies on an edge that the tile's
// boundary clipped, and the last vertex has none. Returns memory from
// `allocator`; free both with `delete`.
@(private, require_results)
build_wall_indices :: proc(
	words: [^]u16,
	stride: int,
	count: int,
	allocator := context.allocator,
) -> (
	indices: [dynamic]u16,
	segments: [dynamic]Segment_Base,
) {
	CHUNK_QUADS :: MAX_SEGMENT_VERTICES / 4
	walls := max(count - 1, 0)
	indices = make([dynamic]u16, 0, 6 * walls, allocator)
	segments = make([dynamic]Segment_Base, allocator)
	at := uintptr(words)
	for chunk_start := 0; chunk_start < walls; chunk_start += CHUNK_QUADS {
		quads := min(CHUNK_QUADS, walls - chunk_start)
		index_offset := len(indices)
		for local in 0 ..< quads {
			word := (^u16)(at)^
			at += uintptr(stride)
			if word & 1 == 0 {
				base := u16(4 * local)
				// Wound counter-clockwise, as the shared quad indexes are.
				append(&indices, base, base + 2, base + 1, base + 1, base + 2, base + 3)
			}
		}
		index_length := len(indices) - index_offset
		if index_length > 0 {
			append(&segments, segment_base_with_lengths(4 * chunk_start, index_offset, 4 * quads, index_length))
		}
	}
	return
}

// A polygon's centroid, and the number of vertices it laid out.
@(private)
Fill_Extrusion_Bucket_Centroid :: struct {
	point:        [2]i16,
	vertex_count: u32,
}

// The least x and y, then the greatest, as the engine's point bounds are.
@(private)
Fill_Extrusion_Bucket_Position_Bounds :: [2][2]i16

// Free it with `fill_extrusion_bucket_destroy`. `fill_extrusion_bucket_write`
// and `fill_extrusion_bucket_read` are written by hand: they need the binders'
// table.
@(private)
Fill_Extrusion_Bucket :: struct {
	layout:                  mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated), // Owned, from `allocator`.
	// The tile units in a meter on the ground at the tile's center
	// (`tile_units_per_ground_meter`), the scale that the layer's
	// distances in meters take across the tile.
	units_per_meter:         f64,
	vertices:                mln_engine.Geometry_List(Fill_Extrusion_Layout_Vertex), // Owned.
	// The vertices with their features' rows, of a bucket whose paint differs by
	// feature: `fill_extrusion_bucket_finish` makes them in place of `vertices`.
	row_vertices:            mln_engine.Geometry_List(Extrusion_Row_Vertex), // Owned.
	// Exclusive end of each feature's vertices, used only during layout; nil
	// where no layer's paint differs by feature. Doesn't cross the wire.
	row_ends:                Maybe([dynamic]int), // Owned.
	// Where each of `vertices` is on its roof, in a bucket with a roof that
	// isn't flat: empty in any other, whose draws are those of flat roofs.
	roofs:                   mln_engine.Geometry_List(Fill_Extrusion_Roof_Vertex), // Owned.
	// Each polygon's centroid (`polygon_centroid`), which its extrusion
	// stands on over terrain, with the number of `vertices` it laid out,
	// in their order.
	centroids:               [dynamic]Fill_Extrusion_Bucket_Centroid, // Owned.
	// Whether any layer sharing this bucket may darken its walls near the
	// ground, so upload retains vertex positions for terrain sampling.
	keep_positions:          bool,
	// Positions kept at upload when `keep_positions` is set so wall occlusion
	// can follow changes to the terrain. Doesn't cross the wire.
	positions:               [dynamic][2]i16, // Owned.
	// Inclusive `{min, max}` bounds of the vertices, for culling shadow casters
	// and sampling the ground, computed once at upload. Doesn't cross the wire.
	position_bounds:         Fill_Extrusion_Bucket_Position_Bounds,
	triangles:               mln_engine.Geometry_List(u16), // Owned.
	triangle_segments:       [dynamic]Segment_Base, // Owned.
	// The triangles of the walls that are drawn (`build_wall_indices`), and
	// their segments, for walls that draw as quads or are pulled: made at
	// upload. Don't cross the wire.
	wall_indices:            mln_engine.Geometry_List(u16), // Owned.
	wall_segments:           [dynamic]Segment_Base, // Owned.
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	paint_property_binders:  mln_engine.Layer_Binders(Fill_Extrusion_Binders), // Owned.
	allocator:               runtime.Allocator, // the layout's
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `fill_extrusion_bucket_destroy`.
@(private, require_results)
fill_extrusion_bucket_clone :: proc(
	self: ^Fill_Extrusion_Bucket,
	allocator := context.allocator,
) -> Fill_Extrusion_Bucket {
	row_ends: Maybe([dynamic]int)
	if ends, ok := self.row_ends.?; ok {
		row_ends = slice.clone_to_dynamic(ends[:], allocator)
	}
	return {
		layout = mln_style.fill_extrusion_layout_properties_clone(&self.layout, allocator),
		units_per_meter = self.units_per_meter,
		vertices = mln_engine.geometry_list_clone(&self.vertices, allocator),
		row_vertices = mln_engine.geometry_list_clone(&self.row_vertices, allocator),
		row_ends = row_ends,
		roofs = mln_engine.geometry_list_clone(&self.roofs, allocator),
		centroids = slice.clone_to_dynamic(self.centroids[:], allocator),
		keep_positions = self.keep_positions,
		positions = slice.clone_to_dynamic(self.positions[:], allocator),
		position_bounds = self.position_bounds,
		triangles = mln_engine.geometry_list_clone(&self.triangles, allocator),
		triangle_segments = slice.clone_to_dynamic(self.triangle_segments[:], allocator),
		wall_indices = mln_engine.geometry_list_clone(&self.wall_indices, allocator),
		wall_segments = slice.clone_to_dynamic(self.wall_segments[:], allocator),
		subdivision_granularity = self.subdivision_granularity,
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			fill_extrusion_binders_type.clone,
			allocator,
		),
		allocator = allocator,
	}
}

@(private)
fill_extrusion_bucket_destroy :: proc(self: ^Fill_Extrusion_Bucket) {
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	mln_style.fill_extrusion_layout_properties_destroy(&self.layout, allocator)
	mln_engine.geometry_list_destroy(&self.vertices)
	mln_engine.geometry_list_destroy(&self.row_vertices)
	if ends, ok := self.row_ends.?; ok {
		delete(ends)
	}
	mln_engine.geometry_list_destroy(&self.roofs)
	delete(self.centroids)
	delete(self.positions)
	mln_engine.geometry_list_destroy(&self.triangles)
	delete(self.triangle_segments)
	mln_engine.geometry_list_destroy(&self.wall_indices)
	delete(self.wall_segments)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	self^ = {}
}

// Writes the fields in order but `row_ends` and those made at upload:
// `positions`, `position_bounds`, `wall_indices` and `wall_segments`.
@(private = "file")
fill_extrusion_bucket_write :: proc(self: ^Fill_Extrusion_Bucket, w: ^mln_wire.Writer) {
	mln_style.fill_extrusion_layout_properties_write(&self.layout, w)
	mln_wire.f64_write(&self.units_per_meter, w)
	mln_engine.geometry_list_write(&self.vertices, w)
	mln_engine.geometry_list_write(&self.row_vertices, w)
	mln_engine.geometry_list_write(&self.roofs, w)
	mln_wire.write_varint(w, u64(len(self.centroids)))
	for &centroid in self.centroids {
		mln_wire.i16_write(&centroid.point[0], w)
		mln_wire.i16_write(&centroid.point[1], w)
		mln_wire.u32_write(&centroid.vertex_count, w)
	}
	mln_wire.bool_write(&self.keep_positions, w)
	mln_engine.geometry_list_write(&self.triangles, w)
	// Written out, since `mln_wire`'s procs for lists don't know this package's
	// types.
	mln_wire.write_varint(w, u64(len(self.triangle_segments)))
	for &segment in self.triangle_segments {
		segment_base_write(&segment, w)
	}
	mln_style.subdivision_granularity_setting_write(&self.subdivision_granularity, w)
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &fill_extrusion_binders_type)
}

// Reads what `fill_extrusion_bucket_write` wrote, into memory from
// `context.allocator`. Free it with `fill_extrusion_bucket_destroy`.
@(private = "file")
fill_extrusion_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Fill_Extrusion_Bucket, ok: bool) {
	read: {
		value.allocator = context.allocator
		value.layout = mln_style.fill_extrusion_layout_properties_read(type_of(value.layout), r) or_break read
		value.units_per_meter = mln_wire.f64_read(f64, r) or_break read
		value.vertices = mln_engine.geometry_list_read(type_of(value.vertices), r) or_break read
		value.row_vertices = mln_engine.geometry_list_read(type_of(value.row_vertices), r) or_break read
		value.roofs = mln_engine.geometry_list_read(type_of(value.roofs), r) or_break read
		centroid_count := mln_wire.reader_length_of(r, Fill_Extrusion_Bucket_Centroid) or_break read
		value.centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid, centroid_count)
		for &centroid in value.centroids {
			centroid.point[0] = mln_wire.i16_read(i16, r) or_break read
			centroid.point[1] = mln_wire.i16_read(i16, r) or_break read
			centroid.vertex_count = mln_wire.u32_read(u32, r) or_break read
		}
		value.keep_positions = mln_wire.bool_read(bool, r) or_break read
		value.positions = make([dynamic][2]i16)
		value.triangles = mln_engine.geometry_list_read(type_of(value.triangles), r) or_break read
		segment_count := mln_wire.reader_length_of(r, Segment_Base) or_break read
		value.triangle_segments = make([dynamic]Segment_Base, segment_count)
		for &segment in value.triangle_segments {
			segment = segment_base_read(Segment_Base, r) or_break read
		}
		value.wall_indices = mln_engine.geometry_list_default(u16)
		value.wall_segments = make([dynamic]Segment_Base)
		value.subdivision_granularity = mln_style.subdivision_granularity_setting_read(
			mln_style.Subdivision_Granularity_Setting,
			r,
		) or_break read
		value.paint_property_binders = mln_engine.layer_binders_read(r, &fill_extrusion_binders_type) or_break read
		return value, true
	}
	fill_extrusion_bucket_destroy(&value)
	return {}, false
}

// The direction of the normal each vertex of `ring` gives the walls on
// either side of it, for lighting that blends across a rounded corner. Where
// the ring turns by under 35°, the walls share a wall's own normal if it is
// at least twice as long as the other, and otherwise the sum of both walls'
// normals weighted by their lengths. At a sharper turn, or next to an edge
// that `has_wall` rejects, each wall keeps its own (nil). A closed ring's
// first and last vertex join its last and first wall.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
shared_wall_normals :: proc(
	ring: [][2]i16,
	$has_wall: proc(a, b: [2]i16) -> bool,
	allocator := context.allocator,
) -> []Maybe([2]f64) {
	n := len(ring)
	// The normal of the wall from vertex i to vertex i + 1, as long as it.
	perps := make([dynamic]Maybe([2]f64), 0, max(n - 1, 0))
	defer delete(perps)
	for i in 1 ..< n {
		a, b := ring[i - 1], ring[i]
		perp: Maybe([2]f64)
		if has_wall(a, b) {
			perp = [2]f64{-(f64(b.y) - f64(a.y)), f64(b.x) - f64(a.x)}
		}
		append(&perps, perp)
	}
	closed := n > 2 && ring[0] == ring[n - 1]
	normals := make([dynamic]Maybe([2]f64), 0, n, allocator)
	for i in 0 ..< n {
		incoming, outgoing: Maybe([2]f64)
		if i > 0 {
			incoming = perps[i - 1]
		} else if closed {
			incoming = perps[n - 2]
		}
		if i + 1 < n {
			outgoing = perps[i]
		} else if closed {
			outgoing = perps[0]
		}
		a, has_a := incoming.?
		b, has_b := outgoing.?
		normal: Maybe([2]f64)
		if has_a && has_b {
			len_a, len_b := support.hypot(a.x, a.y), support.hypot(b.x, b.y)
			if linalg.dot(a, b) < math.cos(mln_style.deg2rad(35.0)) * len_a * len_b {
				normal = nil
			} else if len_a >= 2.0 * len_b {
				normal = a
			} else if len_b >= 2.0 * len_a {
				normal = b
			} else {
				normal = a + b
			}
		}
		append(&normals, normal)
	}
	return normals[:]
}

// The distance from `a` to `b`, cast to `u16` through a wider integer,
// keeping the low bits.
@(private = "file", require_results)
dist_u16 :: proc(a, b: [2]f64) -> u16 {
	return u16(support.saturating_cast(i64, linalg.distance(a, b)))
}

// A bucket with no features of the layers of `paint_property_binders`,
// laid out as `layout` says and split as `subdivision_granularity`
// says, in a tile with `units_per_meter` tile units in a meter on the
// ground (`tile_units_per_ground_meter`).
//
// Takes ownership of `layout`, whose memory is from `allocator`, and of
// `paint_property_binders`. Returns memory from `allocator`; free it with
// `fill_extrusion_bucket_destroy`.
@(private, require_results)
fill_extrusion_bucket_make :: proc(
	layout: mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	paint_property_binders: mln_engine.Layer_Binders(Fill_Extrusion_Binders),
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	units_per_meter: f64,
	allocator := context.allocator,
) -> Fill_Extrusion_Bucket {
	row_ends: Maybe([dynamic]int)
	for &layer in paint_property_binders.layers {
		if layer.binders.interleaved_vertex_buffer.stride != 0 {
			row_ends = make([dynamic]int, allocator)
			break
		}
	}
	return {
		layout = layout,
		units_per_meter = units_per_meter,
		vertices = mln_engine.geometry_list_default(Fill_Extrusion_Layout_Vertex, allocator),
		row_vertices = mln_engine.geometry_list_default(Extrusion_Row_Vertex, allocator),
		row_ends = row_ends,
		roofs = mln_engine.geometry_list_default(Fill_Extrusion_Roof_Vertex, allocator),
		centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid, allocator),
		positions = make([dynamic][2]i16, allocator),
		triangles = mln_engine.geometry_list_default(u16, allocator),
		triangle_segments = make([dynamic]Segment_Base, allocator),
		wall_indices = mln_engine.geometry_list_default(u16, allocator),
		wall_segments = make([dynamic]Segment_Base, allocator),
		subdivision_granularity = subdivision_granularity,
		paint_property_binders = paint_property_binders,
		allocator = allocator,
	}
}

// A vertex at `p`, whose wall to the next vertex is drawn unless
// `is_discarded`. Its walls share `shared_normal`, if any, where they
// meet.
@(private, require_results)
fill_extrusion_bucket_layout_vertex :: proc(
	p: [2]i16,
	edge_distance: u16,
	is_discarded: bool,
	shared_normal: Maybe([2]f64),
) -> Fill_Extrusion_Layout_Vertex {
	// The shared normal's angle from -π, in 2^14ths of a turn, above a
	// bit that says there is one.
	normal: u16
	if n, ok := shared_normal.?; ok {
		turn := support.atan2(n.y, n.x) / mln_engine.M2PI + 0.5
		normal = ((support.saturating_cast(u16, support.round(turn * 16384.0)) % 16384) << 2) | 2
	}
	return {
		a1 = p,
		// The edge distance, which fill-extrusion patterns wrap along.
		a2 = {normal | u16(is_discarded), edge_distance},
	}
}

@(private, require_results)
fill_extrusion_bucket_light_color :: proc(light: ^mln_engine.Evaluated_Light) -> [3]f32 {
	color := mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&light.color))
	return color.rgb
}

@(private, require_results)
fill_extrusion_bucket_light_intensity :: proc(light: ^mln_engine.Evaluated_Light) -> f32 {
	return mln_style.evaluated_uniform(&light.intensity)
}

// Whether the bucket has anything to draw.
@(private, require_results)
fill_extrusion_bucket_has_data :: proc(self: ^Fill_Extrusion_Bucket) -> bool {
	return len(self.triangle_segments) != 0
}

// Whether a roof of the bucket isn't flat, which its draws then read
// `roofs` for.
@(private, require_results)
fill_extrusion_bucket_has_pitched_roofs :: proc(self: ^Fill_Extrusion_Bucket) -> bool {
	return !mln_engine.geometry_list_is_empty(&self.roofs)
}

// How the roofs of `feature` are laid out, as the bucket's layout says
// for it in the tile of `cx`, whose world the result borrows.
@(private = "file", require_results)
fill_extrusion_bucket_roof_style :: proc(
	self: ^Fill_Extrusion_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
	feature: ^mln_style.Geometry_Tile_Feature,
) -> Roof_Style {
	// Every roof of most layers is flat.
	if shape, ok := self.layout.fill_extrusion_roof_shape.(mln_style.Fill_Extrusion_Roof_Shape_Type);
	   ok && shape == .Flat {
		return roof_style_flat
	}
	context_ := mln_style.Evaluation_Context {
		zoom      = f64(cx.parameters.tile_id.overscaled_z),
		feature   = feature,
		canonical = &cx.parameters.tile_id.canonical,
		world     = &cx.parameters.world,
	}
	shape := mln_style.evaluated_evaluate(&self.layout.fill_extrusion_roof_shape, &context_)
	if shape == .Flat {
		return roof_style_flat
	}
	direction := mln_style.evaluated_evaluate(&self.layout.fill_extrusion_roof_direction, &context_)
	orientation := mln_style.evaluated_evaluate(&self.layout.fill_extrusion_roof_orientation, &context_)
	return {shape = shape, direction = direction, orientation = orientation, world = &cx.parameters.world}
}

// What names the roofs' files, which exist only with the layer type. The rest of
// this file is outside, for derive_gen's markers.
when FEATURE_LAYER_FILL_EXTRUSION {
	// The roof over `polygon`, an outer ring and its holes whose centroid
	// is `centroid`, in the tile `canonical`, built in `tessellator`'s
	// scratch, which the result borrows. `ok` is false for a flat roof, and for a polygon
	// that no other can be laid out over, which is flat too.
	@(private, require_results)
	roof_style_lay_out :: proc(
		self: ^Roof_Style,
		polygon: []mln_style.Geometry_Coordinates,
		canonical: mln_style.Canonical_Tile_ID,
		centroid: [2]i16,
		tessellator: ^Tessellator,
	) -> (
		laid_out: Laid_Out_Roof,
		ok: bool,
	) {
		if self.shape == .Flat {
			return {}, false
		}
		canonical := canonical
		// A meter east and a meter north at the polygon, in tile units.
		per_meter := mercator_tile_units_per_meter(canonical)
		east, north := [2]f64{1, 0} * per_meter, [2]f64{0, -1} * per_meter
		if frame, framed := mln_style.world_mapping_tile_ground_frame(self.world, &canonical, ([2]f64)(centroid));
		   framed {
			east, north = frame.east, frame.north
		}
		direction: Direction
		switch self.orientation {
		case .Along:
			direction = Direction_Along{}
		case .Across:
			direction = Direction_Across{}
		}
		if self.direction > mln_style.NO_NUMBER {
			sin, cos := support.sin_cos(math.to_radians(f64(self.direction)))
			if facing, faces := glam.d_vec2_try_normalize(east * sin + north * cos); faces {
				direction = Direction_Facing(facing)
			}
		}
		roof := roof_build(polygon, self.shape, direction, tessellator)
		if roof == nil {
			return {}, false
		}
		// The roof's triangles index its outline's vertices and its own in
		// one segment: a roof spread over several would draw from copies of
		// them, and a copy of an outline vertex draws a wall.
		if roof_vertex_count(roof) > MAX_SEGMENT_VERTICES {
			return {}, false
		}
		units_per_meter := math.sqrt(linalg.length(east) * linalg.length(north))
		height := roof.run / units_per_meter * support.tan(math.to_radians(default_pitch(self.shape)))
		pitch_height_steps := support.saturating_cast(
			u16,
			support.clamp_nan(support.round(height * ROOF_HEIGHT_STEPS), 1.0, f64(max(u16))),
		)
		return {roof = roof, pitch_height_steps = pitch_height_steps, units_per_meter = units_per_meter}, true
	}

	// A polygon's roof, laid out in its tile. Stack-built; never stored.
	@(private)
	Laid_Out_Roof :: struct {
		roof:               ^Roof, // Borrowed: valid until the next roof built with the same tessellator.
		// How high the roof is at its shape's pitch, in `ROOF_HEIGHT_STEPS`
		// of a meter, as its vertices hold it: its height where the style sets
		// none.
		pitch_height_steps: u16,
		// The tile units in a meter at the polygon.
		units_per_meter:    f64,
	}

	// How high the roof is at its shape's pitch, in meters.
	@(private, require_results)
	laid_out_roof_pitch_height :: proc(self: ^Laid_Out_Roof) -> f64 {
		return f64(self.pitch_height_steps) / ROOF_HEIGHT_STEPS
	}

	// A roof vertex of its own, which draws no wall.
	@(private = "file", require_results)
	roof_vertex :: proc(p: [2]i16) -> Fill_Extrusion_Layout_Vertex {
		return fill_extrusion_bucket_layout_vertex(p, 0, true, nil)
	}

	// `triangles` with the `skip` vertices before theirs in the mesh counted.
	// Returns memory from `allocator`; free it with `delete`.
	@(private = "file", require_results)
	skipping :: proc(triangles: [][3]u32, skip: u32, allocator := context.allocator) -> [][3]u32 {
		mesh := make([][3]u32, len(triangles), allocator)
		for triangle, i in triangles {
			mesh[i] = triangle + skip
		}
		return mesh
	}

	// Lengthens `roofs` to `len_` with zero values. Its buffer grows to twice
	// its capacity at least: `resize` allocates exactly `len_`, so that a
	// polygon at a time would copy it for each.
	@(private = "file")
	grow_roofs :: proc(roofs: ^[dynamic]Fill_Extrusion_Roof_Vertex, len_: int) {
		if len_ > cap(roofs) {
			reserve(roofs, max(len_, 2 * cap(roofs)))
		}
		resize(roofs, len_)
	}

	// Appends the outline of `polygon`: each vertex of a ring is a wall
	// instance up to the next one, the last vertex ends the ring. Edges on
	// the lines the tile was clipped at have no walls, and neither do rings
	// in the tile's buffer, which the neighbouring tile draws. With rounded
	// corners, the walls of an arc share their normals.
	//
	// A ring `R` is a slice or `[dynamic]` of `[2]i16`.
	@(private = "file")
	fill_extrusion_bucket_add_outline :: proc(
		self: ^Fill_Extrusion_Bucket,
		polygon: []$R,
		rounded: bool,
	) where intrinsics.type_is_slice(R) ||
		intrinsics.type_is_dynamic_array(R) {
		vertices := mln_engine.geometry_list_values(&self.vertices)
		for &points in polygon {
			ring := points[:]
			outside := is_entirely_outside(ring)
			normals: []Maybe([2]f64) // Nothing if not `rounded`.
			defer delete(normals, context.allocator)
			if rounded {
				normals = shared_wall_normals(ring, proc(a, b: [2]i16) -> bool {
					return a != b && !is_boundary_edge(a, b)
				})
			}
			edge_distance := 0
			for p, i in ring {
				last := i + 1 == len(ring)
				next := p if last else ring[i + 1]
				is_discarded := outside || last || is_boundary_edge(p, next)

				shared_normal := normals[i] if rounded else nil
				append(
					vertices,
					fill_extrusion_bucket_layout_vertex(p, u16(edge_distance), is_discarded, shared_normal),
				)

				// Walls that aren't drawn don't move the pattern along.
				if !is_discarded {
					dist := int(dist_u16(([2]f64)(p), ([2]f64)(next)))
					if edge_distance + dist > int(max(u16)) {
						edge_distance = 0
					}

					edge_distance += dist
				}
			}
		}
	}

	// Adds the walls and the roof of one polygon, an outer ring and its holes.
	// The roof's vertices are the outline's, unless it is the globe's
	// subdivided `roof` (nil: none), which has vertices of its own.
	//
	// A ring `R` is a slice or `[dynamic]` of `[2]i16`.
	@(private = "file")
	fill_extrusion_bucket_add_polygon :: proc(
		self: ^Fill_Extrusion_Bucket,
		polygon: []$R,
		rounded: bool,
		roof: ^Subdivided_Polygon,
		tessellator: ^Tessellator,
	) where intrinsics.type_is_slice(R) ||
		intrinsics.type_is_dynamic_array(R) {
		first := mln_engine.geometry_list_len(&self.vertices)
		fill_extrusion_bucket_add_outline(self, polygon, rounded)
		vertices := mln_engine.geometry_list_values(&self.vertices)
		triangles := Indexed {
			indexes  = mln_engine.geometry_list_values(&self.triangles),
			segments = &self.triangle_segments,
		}
		if roof != nil {
			roof_first := len(vertices)
			for p in roof.vertices {
				append(vertices, roof_vertex(p))
			}
			// The roof's mesh starts at the outline when both fit in a
			// segment, so that the next polygon's roof, after its own
			// outline, continues the segment rather than starting one: a
			// segment is a draw.
			mesh_first := first if len(vertices) - first <= MAX_SEGMENT_VERTICES else roof_first
			mesh := skipping(roof.triangles[:], u32(roof_first - mesh_first))
			defer delete(mesh)
			indexed_add(&triangles, vertices, mesh_first, mesh)
		} else {
			// A roof too large for a segment copies the vertices it
			// spreads over several, and copies of the outline's would
			// draw walls: it gets vertices of its own.
			roof_first := first
			if len(vertices) - first > MAX_SEGMENT_VERTICES {
				roof_first = len(vertices)
				for &ring in polygon {
					for p in ring {
						append(vertices, roof_vertex(p))
					}
				}
			}
			// Counter-clockwise. The triangles are the tessellator's scratch, which
			// this is the one reader of.
			mesh := tessellator_triangulate(tessellator, polygon)
			for &triangle in mesh {
				triangle = triangle.xzy
			}
			indexed_add(&triangles, vertices, roof_first, mesh)
		}
	}

	// Adds the extrusions of the polygons of `geometry`, a feature's in
	// the tile `canonical`, under the roofs of `style`. Borrows every argument.
	@(private)
	fill_extrusion_bucket_add_geometry :: proc(
		self: ^Fill_Extrusion_Bucket,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		canonical: mln_style.Canonical_Tile_ID,
		style: ^Roof_Style,
		tessellator: ^Tessellator,
	) {
		flat := style.shape == .Flat
		distance := f64(mln_style.evaluated_uniform(&self.layout.fill_extrusion_rounded_corner_distance))
		rounded := flat && distance > 0.0
		polygons := mln_style.classify_rings(geometry)
		defer {
			support.destroy_all(polygons[:], mln_style.tile_feature_geometry_collection_destroy)
			delete(polygons, context.allocator)
		}
		for &polygon in polygons {
			// Optimize polygons with many interior rings for earcut
			// tessellation.
			mln_engine.limit_holes(&polygon, 500)
			centroid := polygon_centroid(polygon.rings[:])

			if rounded {
				rounded_polygon := round_polygon_corners(&polygon, distance * self.units_per_meter)
				mln_style.tile_feature_geometry_collection_destroy(&polygon)
				polygon = rounded_polygon
			}

			// The neighbouring tile draws a polygon that lies in this tile's
			// buffer.
			if len(polygon.rings) == 0 || is_entirely_outside(polygon.rings[0][:]) {
				continue
			}

			granularity := mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
				self.subdivision_granularity.fill,
				canonical.z,
			)
			first := mln_engine.geometry_list_len(&self.vertices)
			pitched :=
				!flat && fill_extrusion_bucket_add_pitched(self, &polygon, canonical, style, centroid, tessellator)
			if pitched {
				// Its vertices are in.
			} else if granularity >= 2 {
				// On the globe the walls follow subdivided rings and the roof
				// is a subdivided mesh of its own.
				subdivided_rings := make([dynamic]mln_style.Geometry_Coordinates, 0, len(polygon.rings))
				defer {
					for ring in subdivided_rings {
						delete(ring)
					}
					delete(subdivided_rings)
				}
				for ring in polygon.rings {
					append(&subdivided_rings, subdivide_vertex_line(ring[:], granularity, true))
				}
				roof := subdivide_polygon(&polygon, canonical, granularity, false, tessellator)
				defer subdivided_polygon_destroy(&roof)
				fill_extrusion_bucket_add_polygon(self, subdivided_rings[:], rounded, &roof, tessellator)
			} else {
				fill_extrusion_bucket_add_polygon(self, polygon.rings[:], rounded, nil, tessellator)
			}
			// A flat roof's vertices in a bucket with roofs that aren't.
			if fill_extrusion_bucket_has_pitched_roofs(self) {
				grow_roofs(mln_engine.geometry_list_values(&self.roofs), mln_engine.geometry_list_len(&self.vertices))
			}
			append(
				&self.centroids,
				Fill_Extrusion_Bucket_Centroid{centroid, u32(mln_engine.geometry_list_len(&self.vertices) - first)},
			)
		}
	}

	// Adds the walls and the roof of `polygon`, an outer ring and its holes
	// whose centroid is `centroid`, under the roof of `style`, which isn't
	// flat. Adds nothing and returns `false` for a polygon that such a roof
	// can't be laid out over, which is flat. On the globe, the roof and the
	// walls under it aren't split on the tile's grid as a flat one's are:
	// a building is too small to bend with the globe.
	@(private = "file", require_results)
	fill_extrusion_bucket_add_pitched :: proc(
		self: ^Fill_Extrusion_Bucket,
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		canonical: mln_style.Canonical_Tile_ID,
		style: ^Roof_Style,
		centroid: [2]i16,
		tessellator: ^Tessellator,
	) -> bool {
		laid_out := roof_style_lay_out(style, polygon.rings[:], canonical, centroid, tessellator) or_return
		// A vertex holds its slope as the roof's rise over a tile unit at
		// the height its pitch gives it.
		height := laid_out.pitch_height_steps
		height_units := laid_out_roof_pitch_height(&laid_out) * laid_out.units_per_meter
		built := laid_out.roof

		first := mln_engine.geometry_list_len(&self.vertices)
		// The vertices before this roof are those of flat roofs.
		roofs := mln_engine.geometry_list_values(&self.roofs)
		grow_roofs(roofs, first)
		fill_extrusion_bucket_add_outline(self, built.outline[:], false)
		rings := roof_rings(built)
		for _, rises in roof_rings_next(&rings) {
			for rise, i in rises {
				next := rises[i + 1] if i + 1 < len(rises) else rise
				append(roofs, fill_extrusion_roof_vertex_outline(rise, height, next))
			}
		}

		vertices := mln_engine.geometry_list_values(&self.vertices)
		surface_first := len(vertices)
		// A flattened fan would cover recesses. At zero height draw the
		// triangulated footprint from the outline instead. Pitched walls have no
		// shared normal, leaving bits 2–4 of the first of `a2` for the flat cap,
		// the bulb and the underside respectively.
		onion := len(built.downward) > 0
		if onion {
			for &vertex in vertices[first:surface_first] {
				vertex.a2[0] |= 4
			}
			for vertex, i in built.vertices {
				append(
					vertices,
					Fill_Extrusion_Layout_Vertex{a1 = vertex.at, a2 = {1 | 8 | u16(built.downward[i]) << 4, 0}},
				)
			}
		} else {
			for vertex in built.vertices {
				append(vertices, roof_vertex(vertex.at))
			}
		}
		for vertex in built.vertices {
			gradient := ([2]f64)(vertex.gradient)
			append(roofs, fill_extrusion_roof_vertex_surface(vertex.fraction, height, gradient * height_units))
		}
		mesh := make([dynamic][3]u32, 0, len(built.triangles) + len(built.flat_cap))
		defer delete(mesh)
		for triangle in built.triangles {
			append(&mesh, triangle + u32(surface_first - first))
		}
		append(&mesh, ..built.flat_cap[:])
		triangles := Indexed {
			indexes  = mln_engine.geometry_list_values(&self.triangles),
			segments = &self.triangle_segments,
		}
		indexed_add(&triangles, vertices, first, mesh[:])
		return true
	}
}

@(private, rodata)
fill_extrusion_bucket_type := mln_engine.Bucket_Type(Fill_Extrusion_Bucket) {
	upload = fill_extrusion_bucket_upload,
	max_elevation = fill_extrusion_bucket_max_elevation,
	min_elevation = fill_extrusion_bucket_min_elevation,
	clone = proc(self: ^Fill_Extrusion_Bucket) -> Fill_Extrusion_Bucket {
		return fill_extrusion_bucket_clone(self)
	},
	destroy = fill_extrusion_bucket_destroy,
	write = fill_extrusion_bucket_write,
	read = fill_extrusion_bucket_read,
}

@(private = "file")
fill_extrusion_bucket_upload :: proc(self: ^Fill_Extrusion_Bucket, up: ^mln_engine.Upload) {
	// Walls that aren't instances of the static quad are quads of their
	// own, made of the vertices before those move.
	indexed := !mln_engine.geometry_list_is_empty(&self.row_vertices)
	caps := mln_engine.upload_caps(up)
	wall_quads := caps != nil && !layer_instanced_walls(caps)
	moved := mln_engine.geometry_list_is_moved(&self.vertices) || mln_engine.geometry_list_is_moved(&self.row_vertices)
	// Pulled walls, of flat roofs alone, draw the same triangles as quads do.
	if caps != nil && (wall_quads || !fill_extrusion_bucket_has_pitched_roofs(self)) && !moved {
		indices: [dynamic]u16
		segments: [dynamic]Segment_Base
		allocator := self.wall_segments.allocator
		if row_vertices := mln_engine.geometry_list_data(&self.row_vertices); len(row_vertices) != 0 {
			words := ([^]u16)(&row_vertices[0].decimals_ed)
			indices, segments = build_wall_indices(words, size_of(Extrusion_Row_Vertex), len(row_vertices), allocator)
		} else if vertices := mln_engine.geometry_list_data(&self.vertices); len(vertices) != 0 {
			words := ([^]u16)(&vertices[0].a2)
			indices, segments = build_wall_indices(
				words,
				size_of(Fill_Extrusion_Layout_Vertex),
				len(vertices),
				allocator,
			)
		}
		if indices != nil {
			mln_engine.geometry_list_destroy(&self.wall_indices)
			self.wall_indices = mln_engine.geometry_list_make(indices)
			delete(self.wall_segments)
			self.wall_segments = segments
		}
	}
	if wall_quads {
		if indexed {
			mln_engine.upload_derive(
				up,
				&self.row_vertices,
				proc(vertices: []Extrusion_Row_Vertex) -> [dynamic]Wall_Row_Vertex {
					return wall_quad_row_vertices(vertices)
				},
			)
		} else {
			mln_engine.upload_derive(
				up,
				&self.vertices,
				proc(vertices: []Fill_Extrusion_Layout_Vertex) -> [dynamic]Fill_Extrusion_Wall_Vertex {
					return wall_quad_vertices(vertices)
				},
			)
		}
		if fill_extrusion_bucket_has_pitched_roofs(self) {
			mln_engine.upload_derive(
				up,
				&self.roofs,
				proc(roofs: []Fill_Extrusion_Roof_Vertex) -> [dynamic]Fill_Extrusion_Roof_Vertex {
					return wall_quad_roofs(roofs)
				},
			)
		}
	}
	if caps != nil && !moved {
		vertices := mln_engine.geometry_list_data(&self.vertices)
		row_vertices := mln_engine.geometry_list_data(&self.row_vertices)
		// One of them is empty.
		min_, max_: [2]i16 = max(i16), min(i16)
		for &vertex in vertices {
			min_, max_ = linalg.min(min_, vertex.a1), linalg.max(max_, vertex.a1)
		}
		for &vertex in row_vertices {
			min_, max_ = linalg.min(min_, vertex.pos), linalg.max(max_, vertex.pos)
		}
		self.position_bounds = {} if min_.x > max_.x else {min_, max_}
		if self.keep_positions {
			clear(&self.positions)
			reserve(&self.positions, len(vertices) + len(row_vertices))
			for &vertex in vertices {
				append(&self.positions, vertex.a1)
			}
			for &vertex in row_vertices {
				append(&self.positions, vertex.pos)
			}
		}
	}
	if indexed {
		mln_engine.upload_list(up, &self.row_vertices)
	} else {
		mln_engine.upload_list(up, &self.vertices)
	}
	if fill_extrusion_bucket_has_pitched_roofs(self) {
		mln_engine.upload_list(up, &self.roofs)
	}
	mln_engine.upload_indexes(up, &self.triangles)
	if len(self.wall_segments) != 0 {
		mln_engine.upload_indexes(up, &self.wall_indices)
	}
	mln_engine.upload_rows(up, &self.paint_property_binders, &fill_extrusion_binders_type)
}

// Pairs the vertices with their features' rows, once every feature is added.
@(private)
fill_extrusion_bucket_finish :: proc(self: ^Fill_Extrusion_Bucket) {
	ends, has_rows := self.row_ends.?
	if !has_rows {
		return
	}
	defer delete(ends)
	self.row_ends = nil
	rows_interleave(
		&self.vertices,
		&self.row_vertices,
		ends[:],
		proc(vertex: Fill_Extrusion_Layout_Vertex, feature: u32) -> Extrusion_Row_Vertex {
			return {pos = vertex.a1, decimals_ed = vertex.a2, feature = feature}
		},
	)
}

// The tallest extrusion's roof elevation: `max(height, base)` across
// layers, matching the shader clamp `height >= base`.
@(private = "file")
fill_extrusion_bucket_max_elevation :: proc(self: ^Fill_Extrusion_Bucket) -> f32 {
	tallest: f32
	for &layer in self.paint_property_binders.layers {
		binders := &layer.binders
		if height, ok := mln_engine.paint_property_binder_max(&binders.fill_extrusion_height).?; ok {
			tallest = support.max_num(tallest, height)
		}
		if base, ok := mln_engine.paint_property_binder_max(&binders.fill_extrusion_base).?; ok {
			tallest = support.max_num(tallest, base)
		}
	}
	return tallest
}

// The lowest data-driven base of `layer_id` in this bucket (0 or
// negative), used to extend the far plane below ground. Because shaders
// clamp `height >= base`, `base` is always the lowest drawn vertex.
@(private = "file")
fill_extrusion_bucket_min_elevation :: proc(self: ^Fill_Extrusion_Bucket, layer_id: string) -> f32 {
	binders := mln_engine.layer_binders_get(&self.paint_property_binders, layer_id)
	if binders == nil {
		return 0.0
	}
	value := mln_engine.paint_property_binder_data_min(&binders.fill_extrusion_base).? or_else 0.0
	return value if value < 0.0 else 0.0
}

// The pattern layout of fill-extrusion layers, which have no sort key: a marker,
// never a value (`Pattern_Layout`).
@(private)
Fill_Extrusion_Layout_Spec :: struct {
	type:   mln_style.Fill_Extrusion,
	bucket: Fill_Extrusion_Bucket,
	layout: mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
}

// The layout of the fill extrusion layer type. Not written after start.
@(private)
fill_extrusion_pattern_layout_type := pattern_layout_type(
	Fill_Extrusion_Layout_Spec,
	&mln_style.fill_extrusion_style_layer_type,
	&fill_extrusion_bucket_type,
)

// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_evaluate_layout :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
	parameters: ^mln_style.Property_Evaluation_Parameters,
) -> mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated) where S ==
	Fill_Extrusion_Layout_Spec {
	return mln_style.fill_extrusion_layout_properties_evaluate(&layer.style.layout, parameters)
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_pattern_property :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
) -> ^mln_style.Evaluated(mln_style.Expression_Image) where S ==
	Fill_Extrusion_Layout_Spec {
	return &layer.paint.fill_extrusion_pattern
}

// Only polygons have an area to extrude.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_draws :: proc(
	$S: typeid,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> bool where S ==
	Fill_Extrusion_Layout_Spec {
	return mln_style.geometry_tile_feature_feature_type(feature) == .Polygon
}

// Fill extrusions have no sort key.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_sorted :: proc(
	$S: typeid,
	leader: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
) -> bool where S ==
	Fill_Extrusion_Layout_Spec {
	return false
}

// Fill extrusions have no sort key.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_sort_key :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	feature: ^mln_style.Geometry_Tile_Feature,
	zoom: f64,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> f32 where S ==
	Fill_Extrusion_Layout_Spec {
	return 0.0
}

// Clones `layout`, which the bucket keeps.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_create_bucket :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
) -> Fill_Extrusion_Bucket where S ==
	Fill_Extrusion_Layout_Spec {
	units_per_meter := tile_units_per_ground_meter(&cx.parameters.world, cx.parameters.tile_id.canonical)
	bucket := fill_extrusion_bucket_make(
		mln_style.fill_extrusion_layout_properties_clone(layout),
		mln_engine.build_cx_binders(cx, &fill_extrusion_binders_type),
		cx.parameters.subdivision_granularity,
		units_per_meter,
	)
	for layer in cx.layers {
		if mln_style.occludes_walls(layer.style) {
			bucket.keep_positions = true
			break
		}
	}
	return bucket
}

// impl(PatternLayoutSpec)
@(private)
fill_extrusion_layout_spec_add_feature :: proc(
	$S: typeid,
	bucket: ^Fill_Extrusion_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
	index: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	patterns: ^mln_engine.Pattern_Layer_Map,
	tessellator: ^Tessellator,
) where S ==
	Fill_Extrusion_Layout_Spec {
	first := mln_engine.geometry_list_len(&bucket.vertices)
	when FEATURE_LAYER_FILL_EXTRUSION {
		roof := fill_extrusion_bucket_roof_style(bucket, cx, feature)
		whole := roof_style_footprints(&roof, feature)
		fill_extrusion_bucket_add_geometry(
			bucket,
			whole if whole != nil else geometry,
			cx.parameters.tile_id.canonical,
			&roof,
			tessellator,
		)
	}
	end := mln_engine.geometry_list_len(&bucket.vertices)
	overhangs := false
	when FEATURE_LAYER_FILL_EXTRUSION {
		overhangs = roof.shape == .Onion
	}
	if overhangs {
		// A line of sight can hit the bulge without reaching a wall.
		positions := make(mln_style.Geometry_Coordinates, 0, end - first, context.temp_allocator)
		for vertex in mln_engine.geometry_list_data(&bucket.vertices)[first:end] {
			append(&positions, vertex.a1)
		}
		drawn := mln_style.Tile_Feature_Geometry_Collection {
			rings = make([dynamic]mln_style.Geometry_Coordinates, 0, 1, context.temp_allocator),
		}
		append(&drawn.rings, positions)
		mln_engine.build_cx_index(cx, index, &drawn)
	} else {
		mln_engine.build_cx_index(cx, index, geometry)
	}
	ends, has_rows := &bucket.row_ends.?
	if !has_rows || end == first {
		return
	}
	row := len(ends)
	append(ends, end)
	mln_engine.build_cx_populate(
		cx,
		&bucket.paint_property_binders,
		&fill_extrusion_binders_type,
		index,
		feature,
		row + 1,
		nil,
		patterns,
	)
	for &layer in bucket.paint_property_binders.layers {
		if fill_extrusion_color_binder_elevation(&layer.binders.fill_extrusion_color) != nil {
			add_elevation_colors(bucket.paint_property_binders.layers[:], cx, feature, row)
			break
		}
	}
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_finish :: proc(
	$S: typeid,
	bucket: ^Fill_Extrusion_Bucket,
) -> bool where S ==
	Fill_Extrusion_Layout_Spec {
	fill_extrusion_bucket_finish(bucket)
	return fill_extrusion_bucket_has_data(bucket)
}

// Does nothing.
// impl(PatternLayoutSpec)
@(private)
fill_extrusion_layout_spec_record_sdf_pattern :: proc(
	$S: typeid,
	bucket: ^Fill_Extrusion_Bucket,
	layer_id: string,
	sdf: bool,
) where S ==
	Fill_Extrusion_Layout_Spec {

}

// impl(PatternLayoutSpec)
@(private)
fill_extrusion_layout_spec_destroy_layout :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	allocator := context.allocator,
) where S ==
	Fill_Extrusion_Layout_Spec {
	mln_style.fill_extrusion_layout_properties_destroy(layout, allocator)
}
