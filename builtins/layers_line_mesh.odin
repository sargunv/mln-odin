package mln_builtins

import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Line meshes: a strip of triangles along a line, whose vertices hold the
// directions to extrude and offset them in, so that the line shaders draw
// one mesh at any line width, gap width and offset.

// Whether a vertex is rounded or sharp.
@(private = "file")
Vertex_Round :: enum {
	Sharp,
	Round,
}

// Which side of the line a vertex is on.
@(private)
Vertex_Side :: enum {
	Left,
	Right,
}

// The flag of the side `s` in a vertex, which is set on the right.
@(private, require_results)
bool_from_vertex_side :: proc(s: Vertex_Side) -> bool {
	return s == .Right
}

// A vertex of a line mesh: its position, doubled, with the round and up
// flags in the low bits, then its extrusion and offset directions.
@(private)
Line_Layout_Vertex :: struct {
	a1: [2]i16,
	a2: [4]i8,
}
#assert(size_of(Line_Layout_Vertex) == 8)
#assert(offset_of(Line_Layout_Vertex, a1) == 0)
#assert(offset_of(Line_Layout_Vertex, a2) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Layout_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
line_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos_normal", format = .Short2, offset = u32(offset_of(Line_Layout_Vertex, a1))},
	{name = "data", format = .Byte4, offset = u32(offset_of(Line_Layout_Vertex, a2))},
}

// The vertex at `at` that the shader moves by `extrude` times half the
// line's width, and by `offset` times its offset. `round` marks a round
// cap or join, and `side` distinguishes the two vertices at this point.
@(private = "file", require_results)
line_layout_vertex_make :: proc(
	at: [2]i16,
	extrude, offset: [2]f64,
	round: Vertex_Round,
	side: Vertex_Side,
) -> Line_Layout_Vertex {
	// In units of 1/63.
	byte_ :: proc(v: f64) -> i8 {
		return support.saturating_cast(i8, support.round(v * 63.0))
	}
	return {
		a1 = {doubled(at.x) | i16(round == .Round), doubled(at.y) | i16(bool_from_vertex_side(side))},
		a2 = {byte_(extrude.x), byte_(extrude.y), byte_(offset.x), byte_(offset.y)},
	}
}

// Dashes and image patterns repeat along the painted path: the distance along
// the line, its change per unit of offset, which the shader adds at draw time,
// and the clip's origin in blocks of 65536 tile units, which the shader reduces
// by the repeat period separately so that distant clips retain sub-dash
// precision.
@(private)
Line_Path_Vertex :: struct {
	path: [3]f32,
}
#assert(size_of(Line_Path_Vertex) == 12)
#assert(offset_of(Line_Path_Vertex, path) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Path_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
line_path_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "path", format = .Float3, offset = u32(offset_of(Line_Path_Vertex, path))},
}

// A vertex of a clipped line's mesh, for `line-gradient`: how far along
// the clipped line it is, from 0 at its start to 1 at its end, and the row
// of the tile's color ramp that covers the clipped line's part of the whole
// line.
@(private)
Line_Progress_Vertex :: struct {
	a1: [2]f32,
}
#assert(size_of(Line_Progress_Vertex) == 8)
#assert(offset_of(Line_Progress_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Progress_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
line_progress_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "progress", format = .Float2, offset = u32(offset_of(Line_Progress_Vertex, a1))},
}

// A corner whose half angle has a cosine under this, cos(37.5°), tilts a
// dash pattern visibly, since its inner and outer edges have the same
// distance along the line. Points `SHARP_CORNER_OFFSET` on either side
// of it confine the tilt to that stretch.
@(private = "file")
COS_HALF_SHARP_CORNER :: f64(0.793_353_340_291_235_2)

// How far from a sharp corner, in pixels, the points that confine its tilt
// are.
@(private = "file")
SHARP_CORNER_OFFSET :: f64(15.0)

// The angle each pie slice of a fake round join spans.
@(private = "file")
DEGREES_PER_SLICE :: f64(20.0)

// How a line is meshed: the shape of its joins and caps, from its layout
// properties.
@(private)
Line_Options :: struct {
	// Whether the line is a polygon's ring, which ends where it starts and
	// has a join there instead of caps.
	closed:      bool,
	join:        mln_style.Line_Join_Type,
	cap:         mln_style.Line_Cap_Type,
	miter_limit: f32,
	round_limit: f32,
	// How many times the tile is magnified past its data's zoom.
	overscaling: u32,
	// The part of the whole line covered by this clip's gradient ramp.
	clip:        Maybe(Line_Clip),
}

// The part of a whole line that a clipped line is.
@(private)
Line_Clip :: struct {
	// Where the clipped line starts and ends, as fractions of the whole
	// line's length.
	start:     f64,
	end:       f64,
	// The same range in tile units, if the source provides it.
	distances: Maybe(mln_style.Line_Distances),
	// The row of the tile's color ramp that covers `start` to `end`.
	row:       u32,
}

// A line position in tile coordinates and meters. Raised meshes keep
// one per map vertex or viewport corner to sample the terrain.
@(private)
Line_Position :: struct {
	xy: [2]i16,
	z:  f32,
}
#assert(size_of(Line_Position) == 8)
#assert(offset_of(Line_Position, xy) == 0)
#assert(offset_of(Line_Position, z) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Position))

// The position on the map, without its height.
@(private = "file", require_results)
line_position_map :: #force_inline proc(self: Line_Position) -> [2]f64 {
	return ([2]f64)(self.xy)
}

// How far `to` is, in tile units, of which a meter of height is
// `units_per_meter`.
@(private = "file", require_results)
line_position_distance :: #force_inline proc(self, to: Line_Position, units_per_meter: f64) -> f64 {
	rise := (f64(to.z) - f64(self.z)) * units_per_meter
	return math.sqrt(linalg.length2(line_position_map(self) - line_position_map(to)) + rise * rise)
}

// The position the fraction `t` of the way to `to`, rounded to tile
// coordinates.
@(private = "file", require_results)
line_position_interpolate :: proc(self, to: Line_Position, t: f64) -> Line_Position {
	from := line_position_map(self)
	xy := from + glam.d_vec2_round((line_position_map(to) - from) * t)
	return {
		xy = {support.saturating_cast(i16, xy.x), support.saturating_cast(i16, xy.y)},
		z = f32(f64(self.z) * (1.0 - t) + f64(to.z) * t),
	}
}

// The unit normal, on the map, of the segment to `to`. Not ok for a vertical
// one.
@(private = "file", require_results)
line_position_normal :: #force_inline proc(self, to: Line_Position) -> (normal: [2]f64, ok: bool) {
	along := glam.d_vec2_try_normalize(line_position_map(to) - line_position_map(self)) or_return
	return glam.d_vec2_perp(along), true
}

// A point of the centerline that a line is meshed along.
@(private)
Line_Center :: struct {
	at:   Line_Position,
	// Whether it is where the line crosses the grid, not a point of the line.
	grid: bool,
}

// Terrain toggles trigger a new layout. Only ground offsets need the terrain grid.
@(private, require_results)
line_pieces :: proc(mode: mln_style.Height_Mode, granularity: u32, terrain: bool) -> u32 {
	return max(granularity, mln_engine.FRAME_GROUND_MESH_SIZE) if terrain && mode == .Ground else granularity
}

// Adds the positions of `line` at the heights `meters` to `out`, subdivided at
// the same grid as a flat line. A segment with no horizontal length can still
// carry a change in height. Borrows every argument.
@(private)
raised_positions :: proc(out: ^[dynamic]Line_Center, line: [][2]i16, meters: []f32, granularity: u32, closed: bool) {
	n := min(len(line), len(meters))
	if n == 0 {
		return
	}
	Segment :: struct {
		out:        ^[dynamic]Line_Center,
		start, end: Line_Position,
	}
	cell_size := support.max_num(support.floor(f64(mln_style.EXTENT) / f64(max(granularity, 1))), 1.0)
	first := Line_Position{line[0], meters[0]}
	append(out, Line_Center{at = first})
	start := first
	for i in 1 ..< (n + 1 if closed else n) {
		end := Line_Position{line[i], meters[i]} if i < n else first
		if granularity >= 2 {
			segment := Segment{out, start, end}
			grid_crossings(
				start.xy,
				end.xy,
				cell_size,
				&segment,
				proc(segment: ^Segment, t: f64, at: [2]f64) {
					xy := [2]i16{support.saturating_cast(i16, at.x), support.saturating_cast(i16, at.y)}
					// A grid corner can round both crossings to one position.
					if xy != segment.end.xy && segment.out[len(segment.out) - 1].at.xy != xy {
						z := line_position_interpolate(segment.start, segment.end, t).z
						append(segment.out, Line_Center{{xy, z}, true})
					}
				},
			)
		}
		if end != start {
			append(out, Line_Center{at = end})
		}
		start = end
	}
}

// A viewport corner shares a height sample with all the vertices up to
// `end` (exclusive).
@(private)
Viewport_Corner :: struct {
	// The points before, at and after the corner.
	points: [3]Line_Position,
	end:    u32,
}
#assert(size_of(Viewport_Corner) == 28)
#assert(!intrinsics.type_struct_has_implicit_padding(Viewport_Corner))

// Static inputs for a join formed in screen space. Only the three heights
// need updating when the terrain changes.
@(private)
Viewport_Vertex :: struct {
	pos_normal: [2]i16,
	// Padding, minimum cosine, cap direction + 1, fraction along the join.
	join:       [4]u16,
	// The points before and after the corner.
	neighbors:  [2][2]i16,
	// How far the neighbors are.
	lengths:    [2]f32,
}
#assert(size_of(Viewport_Vertex) == 28)
#assert(!intrinsics.type_struct_has_implicit_padding(Viewport_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
viewport_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos_normal", format = .Short2, offset = u32(offset_of(Viewport_Vertex, pos_normal))},
	{name = "join_data", format = .U_Short4, offset = u32(offset_of(Viewport_Vertex, join))},
	{name = "neighbors", format = .Short4, offset = u32(offset_of(Viewport_Vertex, neighbors))},
	{name = "lengths", format = .Float2, offset = u32(offset_of(Viewport_Vertex, lengths))},
}

// The vertex heights of a source line.
@(private)
Line_Elevation :: struct {
	meters:          []f32, // Borrowed: valid until `add_line` returns.
	units_per_meter: f64,
	granularity:     u32,
}

// Where the mesh of a line goes: vertices that lie in the map plane, or ones that
// face the viewport.
@(private)
Line_Output :: union #no_nil {
	Line_Output_Map,
	Line_Output_Viewport,
}

@(private)
Line_Output_Map :: struct {
	vertices:  ^[dynamic]Line_Layout_Vertex, // Borrowed: valid until `add_line` returns.
	// The positions of the vertices of a raised line, nil for a flat one.
	positions: ^[dynamic]Line_Position, // Borrowed: valid until `add_line` returns.
}

@(private)
Line_Output_Viewport :: struct {
	vertices: ^[dynamic]Viewport_Vertex, // Borrowed: valid until `add_line` returns.
	corners:  ^[dynamic]Viewport_Corner, // Borrowed: valid until `add_line` returns.
}

// The buffers that meshing a line reuses.
//
// Make it with `line_scratch_default`; free it with `line_scratch_destroy`.
@(private)
Line_Scratch :: struct {
	points:    [dynamic]Line_Center, // Owned.
	triangles: [dynamic][3]u32, // Owned.
}

// Empty buffers, which grow in memory from `allocator`. Free it with
// `line_scratch_destroy`.
@(private, require_results)
line_scratch_default :: proc(allocator := context.allocator) -> Line_Scratch {
	return {points = make([dynamic]Line_Center, allocator), triangles = make([dynamic][3]u32, allocator)}
}

@(private)
line_scratch_destroy :: proc(self: ^Line_Scratch) {
	delete(self.points)
	delete(self.triangles)
	self^ = {}
}

// The attributes of a line's vertices beside those of `Line_Output`.
@(private)
Line_Attributes :: struct {
	// The gradient progress of every vertex of the mesh once a line of it is
	// clipped, and none before: zeros for the vertices of a line that isn't.
	progress: ^[dynamic]Line_Progress_Vertex, // Borrowed: valid until `add_line` returns.
	// The painted path of every vertex, nil where nothing repeats along it.
	path:     ^[dynamic]Line_Path_Vertex, // Borrowed: valid until `add_line` returns.
}

@(private = "file")
line_attributes_push_copy :: proc(self: ^Line_Attributes, source: int) {
	if len(self.progress) != 0 {
		dynamic_push_copy(self.progress, source)
	}
	if self.path != nil {
		dynamic_push_copy(self.path, source)
	}
}

// Adds the mesh of `line` to `output`, and packs its triangles into
// `triangles` for drawing unless that is nil. Queries use the strip indices in
// `scratch` directly. A line of fewer than two distinct points, or a ring of
// fewer than three, adds nothing. Borrows every argument.
//
// `elevation` has the heights of a raised line. Returns the length in tile units
// for the color ramp of a clipped line, and 0 for another one.
@(private)
add_line :: proc(
	output: Line_Output,
	attributes: Line_Attributes,
	triangles: ^Indexed,
	scratch: ^Line_Scratch,
	line: [][2]i16,
	options: ^Line_Options,
	elevation: Maybe(Line_Elevation) = nil,
) -> f64 {
	clear(&scratch.triangles)
	points := &scratch.points
	clear(points)
	units_per_meter: f64
	if elevation, ok := elevation.?; ok {
		raised_positions(points, line, elevation.meters, elevation.granularity, options.closed)
		units_per_meter = elevation.units_per_meter
	} else {
		resize(points, len(line))
		count := 0
		for p in line {
			if count > 0 && points[count - 1].at.xy == p {
				continue
			}
			points[count] = {
				at = {xy = p},
			}
			count += 1
		}
		resize(points, count)
	}
	if options.closed && len(points) > 0 && points[0] != points[len(points) - 1] {
		append(points, points[0])
	}
	if len(points) < (4 if options.closed else 2) {
		return 0.0
	}

	first: int
	switch out in output {
	case Line_Output_Map:
		first = len(out.vertices)
	case Line_Output_Viewport:
		first = len(out.vertices)
	}
	strip := Strip {
		units_per_meter = units_per_meter,
		triangles       = &scratch.triangles,
	}
	length, correction: f64
	if clip, ok := options.clip.?; ok {
		for i in 1 ..< len(points) {
			length += line_position_distance(points[i - 1].at, points[i].at, units_per_meter)
		}
		// Only a source that clipped the original geometry can
		// measure its distances before simplification and rounding.
		start, scale: f64
		if distances, has_distances := clip.distances.?; has_distances {
			start = distances.start
			scale = (distances.end - distances.start) / length if length > 0.0 else 0.0
			correction = distances.offset
		} else {
			// Vector tiles may carry just the fractional clip range.
			start, scale = length * clip.start / (clip.end - clip.start), 1.0
			#partial switch math.classify(start) {
			case .NaN, .Inf, .Neg_Inf:
				start = 0.0
			case:
				start = support.max_num(start, 0.0)
			}
		}
		strip.progress = Progress {
			row    = f32(clip.row),
			start  = math.mod(start, PATH_BLOCK),
			blocks = f32(support.floor(start / PATH_BLOCK)),
			scale  = scale,
			length = length,
		}
		grow_progress(attributes.progress, first)
	}
	switch out in output {
	case Line_Output_Map:
		builder := Map_Builder {
			buffers = {vertices = out.vertices, positions = out.positions, attributes = attributes},
			offset = {correction = correction},
			first = first,
			strip = strip,
		}
		map_builder_add_line(&builder, points[:], options)
		if triangles != nil {
			indexed_add(triangles, &builder.buffers, first, scratch.triangles[:])
		}
	case Line_Output_Viewport:
		start := len(out.corners)
		builder := Viewport_Builder {
			buffers = {vertices = out.vertices, corners = out.corners, attributes = attributes, first = first},
			first = first,
			strip = strip,
		}
		viewport_builder_add_line(&builder, points[:], options)
		if triangles != nil {
			// Only oversized strips need random access to a vertex's corner.
			if count := len(out.vertices) - first; count > MAX_SEGMENT_VERTICES {
				ids := make([]u32, count, context.temp_allocator)
				at := 0
				for corner, i in out.corners[start:] {
					end := int(corner.end) - first
					slice.fill(ids[at:end], u32(start + i))
					at = end
				}
				builder.buffers.corner_ids = ids
			}
			indexed_add(triangles, &builder.buffers, first, scratch.triangles[:])
		}
	}
	return length
}

// Lengthens `progress` to `len_` with zeros. Its buffer grows to twice its
// capacity at least: `resize` allocates exactly `len_`.
@(private = "file")
grow_progress :: proc(progress: ^[dynamic]Line_Progress_Vertex, len_: int) {
	if len_ > cap(progress) {
		reserve(progress, max(len_, 2 * cap(progress)))
	}
	resize(progress, len_)
}

// The tile units of a block of a clip's origin (`Line_Path_Vertex`).
@(private = "file")
PATH_BLOCK :: f64(65536.0)

// The clip's gradient row and the mapping from rendered to source distance.
@(private = "file")
Progress :: struct {
	row:    f32,
	// Distance to the clip's start, split at a multiple of `PATH_BLOCK`.
	start:  f64,
	blocks: f32,
	// Source distance per unit of rendered length.
	scale:  f64,
	// The length of the rendered piece in tile units.
	length: f64,
}

// What a vertex of a line draws: a join of the segments on either side of
// it, or a cap where the line ends.
@(private = "file")
Mesh_Corner :: enum {
	Miter,
	// A triangle that fills the gap on the outside of the turn.
	Bevel,
	// A bevel too long for the extrusion's range, drawn across the corner
	// instead.
	Flip_Bevel,
	// A bevel of several triangles, which looks round at the widths lines
	// are drawn at.
	Fake_Round,
	// A join or cap whose ends the fragment shader rounds.
	Round,
	Butt,
	Square,
}

// The corner of a vertex where the line turns by `turn`: a join if
// `join`, and a cap otherwise.
@(private = "file", require_results)
mesh_corner_make :: proc(options: ^Line_Options, join: bool, turn: ^Turn) -> Mesh_Corner {
	if !join {
		switch options.cap {
		case .Butt:
			return .Butt
		case .Square:
			return .Square
		case .Round:
			return .Round
		}
		return {}
	}
	miter_length := turn.miter_length
	miter_limit: f64
	switch {
	case options.join == .Round && miter_length >= f64(options.round_limit):
		return .Fake_Round if miter_length <= 2.0 else .Round
	case options.join == .Bevel:
		miter_limit = 1.05
	case:
		miter_limit = f64(options.miter_limit)
	}
	if miter_length <= miter_limit {
		return .Miter
	}
	// The extrusion reaches 128 / 63, about 2, times the width.
	return .Bevel if miter_length <= 2.0 else .Flip_Bevel
}

// The attributes of a vertex in the map plane, which travel together when a
// segment runs out of 16-bit indices and the next segment repeats some of its
// vertices.
@(private)
Line_Map_Buffers :: struct {
	vertices:   ^[dynamic]Line_Layout_Vertex, // Borrowed: valid until `add_line` returns.
	// The positions of the vertices of a raised line, nil for a flat one.
	positions:  ^[dynamic]Line_Position, // Borrowed: valid until `add_line` returns.
	attributes: Line_Attributes,
}

// impl(VertexBuffer)
@(private, require_results)
line_map_buffers_len :: proc(self: ^Line_Map_Buffers) -> int {
	return len(self.vertices)
}

// impl(VertexBuffer)
@(private)
line_map_buffers_push_copy :: proc(self: ^Line_Map_Buffers, source: int) {
	dynamic_push_copy(self.vertices, source)
	line_attributes_push_copy(&self.attributes, source)
	if self.positions != nil {
		dynamic_push_copy(self.positions, source)
	}
}

// The same of a vertex that faces the viewport, whose heights are its corner's.
@(private)
Line_Viewport_Buffers :: struct {
	vertices:   ^[dynamic]Viewport_Vertex, // Borrowed: valid until `add_line` returns.
	corners:    ^[dynamic]Viewport_Corner, // Borrowed: valid until `add_line` returns.
	attributes: Line_Attributes,
	// The line's first vertex.
	first:      int,
	// The corner of each of the line's vertices, where a segment can't draw
	// them all. In temp memory.
	corner_ids: []u32,
}

// impl(VertexBuffer)
@(private, require_results)
line_viewport_buffers_len :: proc(self: ^Line_Viewport_Buffers) -> int {
	return len(self.vertices)
}

// impl(VertexBuffer)
@(private)
line_viewport_buffers_push_copy :: proc(self: ^Line_Viewport_Buffers, source: int) {
	dynamic_push_copy(self.vertices, source)
	line_attributes_push_copy(&self.attributes, source)
	corner := self.corners[self.corner_ids[source - self.first]]
	corner.end = u32(len(self.vertices))
	append(self.corners, corner)
}

// At a turn the offset moves the endpoints along the segment as well
// as across it. This accumulates that change in length once per segment so
// the shader can apply any painted offset without rebuilding the mesh.
@(private = "file")
Offset_Distance :: struct {
	tangent:    [2]f64,
	last:       [2]f64,
	correction: f64,
}

// What adds the vertices of a line in the map plane. Stack-built.
@(private = "file")
Map_Builder :: struct {
	buffers: Line_Map_Buffers,
	offset:  Offset_Distance,
	// The line's first vertex, which the triangles count from.
	first:   int,
	strip:   Strip,
}

// What adds the vertices of a line that faces the viewport. Stack-built.
@(private = "file")
Viewport_Builder :: struct {
	buffers: Line_Viewport_Buffers,
	// The line's first vertex, which the triangles count from.
	first:   int,
	strip:   Strip,
}

// The triangle and distance state of one line, whatever its vertices are.
@(private = "file")
Strip :: struct {
	units_per_meter: f64,
	triangles:       ^[dynamic][3]u32, // Borrowed: valid until `add_line` returns.
	// The two vertices the next one makes a triangle with.
	last:            [2]Maybe(u32),
	// How far along the line the vertices being added are, in tile units.
	distance:        f64,
	progress:        Maybe(Progress),
}

// Makes a triangle of the vertex `index` and the strip's last two, and adds its
// progress and its place on the painted path to `attributes`. The path changes by
// `correction` per unit of offset there.
@(private = "file")
strip_vertex :: #force_inline proc(self: ^Strip, index: u32, attributes: ^Line_Attributes, correction: f64) {
	a, has_a := self.last[0].?
	b, has_b := self.last[1].?
	if has_a && has_b {
		append(self.triangles, [3]u32{a, b, index})
	}
	distance, blocks := self.distance, f32(0.0)
	if clip, ok := &self.progress.?; ok {
		fraction := self.distance / clip.length if clip.length > 0.0 else 0.0
		append(attributes.progress, Line_Progress_Vertex{a1 = {f32(fraction), clip.row}})
		distance, blocks = clip.start + self.distance * clip.scale, clip.blocks
	} else if len(attributes.progress) != 0 {
		append(attributes.progress, Line_Progress_Vertex{})
	}
	if attributes.path != nil {
		along := f32(support.min_num(distance, f64(max(f32))))
		append(attributes.path, Line_Path_Vertex{path = {along, f32(correction), blocks}})
	}
}

// Adds the vertices of `points`, which have no repeated point and
// repeat the first at the end of a ring.
@(private = "file")
viewport_builder_add_line :: proc(self: ^Viewport_Builder, points: []Line_Center, options: ^Line_Options) {
	// The shader fans these pairs across a round join.
	ROUND_JOIN :: 6
	n := len(points)
	closed := options.closed
	pairs: u32 = 2
	miter_limit: f64
	switch options.join {
	case .Miter:
		miter_limit = f64(options.miter_limit)
	case .Round:
		pairs, miter_limit = ROUND_JOIN, f64(options.round_limit)
	case .Bevel:
		miter_limit = 1.05
	}
	// An outer miter fits when cos(half angle) >= 1/limit. Use 65534
	// so the default 2 is exact and reserve 65535 for limits below 1.
	threshold := max(u16) if miter_limit < 1.0 else support.saturating_cast(u16, support.round(65534.0 / miter_limit))
	for center, i in points {
		at := center.at
		before, after := at, at
		if i > 0 {
			before = points[i - 1].at
			self.strip.distance += line_position_distance(before, at, self.strip.units_per_meter)
		} else if closed {
			before = points[n - 2].at
		}
		if i + 1 < n {
			after = points[i + 1].at
		} else if closed {
			after = points[1].at
		}
		// A grid sample can bend on terrain or the globe. Reserve the
		// fine round fan for authored turns.
		count := 3 if center.grid && pairs == ROUND_JOIN else pairs
		viewport_builder_add_corner(self, {before, at, after}, threshold, count, options.cap)
	}
}

// Adds the vertices of the corner in the middle of `points`: `pairs` of them
// where the line turns, and those of the cap `cap_` where it ends, which is where
// the point before or after it is the corner itself. A miter whose half angle has
// a cosine under `threshold` doesn't fit.
@(private = "file")
viewport_builder_add_corner :: proc(
	self: ^Viewport_Builder,
	points: [3]Line_Position,
	threshold: u16,
	pairs: u32,
	cap_: mln_style.Line_Cap_Type,
) {
	a, at, b := points[0], points[1], points[2]
	vertex := Viewport_Vertex {
		pos_normal = {doubled(at.xy.x), doubled(at.xy.y)},
		neighbors  = {a.xy, b.xy},
		lengths    = {
			f32(line_position_distance(at, a, self.strip.units_per_meter)),
			f32(line_position_distance(at, b, self.strip.units_per_meter)),
		},
	}
	vertex.join[1] = threshold
	if a == at || b == at {
		round := cap_ == .Round
		if a == at && cap_ != .Butt {
			viewport_builder_add_pair(self, vertex, 0, 0, round)
		}
		viewport_builder_add_pair(self, vertex, 1, 0, false)
		if b == at && cap_ != .Butt {
			viewport_builder_add_pair(self, vertex, 2, 0, round)
		}
	} else {
		// A ring starts with the outgoing pair. The closing corner
		// emits the full fan at the end of the strip.
		start := pairs - 1 if self.strip.last[1] == nil else 0
		for i in start ..< pairs {
			turn := support.saturating_cast(u16, support.round(f64(i) * 63.0 / f64(max(pairs - 1, 1))))
			viewport_builder_add_pair(self, vertex, 1, turn, false)
		}
	}
	append(self.buffers.corners, Viewport_Corner{points, u32(len(self.buffers.vertices))})
}

// Adds a vertex on each side of the line, `vertex` with the cap direction
// `along`, the fraction `turn`, in 1/63, along its join, and the round flag.
@(private = "file")
viewport_builder_add_pair :: proc(self: ^Viewport_Builder, vertex: Viewport_Vertex, along, turn: u16, round: bool) {
	vertex := vertex
	vertex.pos_normal.x |= i16(round)
	vertex.join[2], vertex.join[3] = along, turn
	for side in i16(0) ..= 1 {
		index := u32(len(self.buffers.vertices) - self.first)
		strip_vertex(&self.strip, index, &self.buffers.attributes, 0.0)
		side_vertex := vertex
		side_vertex.pos_normal.y |= side
		append(self.buffers.vertices, side_vertex)
		self.strip.last = {self.strip.last[1], index}
	}
}

// Advances along the segment from `from` to `to`, whose normal is `normal_`.
@(private = "file")
map_builder_advance :: #force_inline proc(self: ^Map_Builder, from, to: Line_Position, normal_: [2]f64) {
	self.offset.tangent = -glam.d_vec2_perp(normal_)
	self.strip.distance += line_position_distance(from, to, self.strip.units_per_meter)
}

// Adds the vertices of `points`, which have no repeated point and
// repeat the first at the end of a ring.
@(private = "file")
map_builder_add_line :: proc(self: ^Map_Builder, points: []Line_Center, options: ^Line_Options) {
	n := len(points)
	closed := options.closed
	sharp_corner_offset: f64
	if overscaling := max(options.overscaling, 1); overscaling <= 16 {
		sharp_corner_offset = SHARP_CORNER_OFFSET * f64(mln_style.EXTENT) / (mln_style.TILE_SIZE_D * f64(overscaling))
	}

	// A ring's first point follows the one before its last, which is
	// the first again. An open line goes straight on past its ends.
	prev: Maybe(Line_Position)
	if closed {
		prev = points[n - 2].at
	}
	// Vertical runs borrow their incoming width direction, or the
	// outgoing one at the start. A wholly vertical line has no map
	// direction, so give it an east-west width.
	prev_normal := [2]f64{1.0, 0.0}
	for i in 1 ..< n {
		i := n - i if closed else i
		if normal, ok := line_position_normal(points[i - 1].at, points[i].at); ok {
			prev_normal = normal
			break
		}
	}
	for center, i in points {
		at := center.at
		next: Maybe(Line_Position)
		if i + 1 < n {
			next = points[i + 1].at
		} else if closed {
			next = points[1].at
		}
		next_normal := prev_normal
		if next_at, ok := next.?; ok {
			next_normal = line_position_normal(at, next_at) or_else prev_normal
		}
		turn := turn_make(prev_normal, next_normal)
		join := prev != nil && next != nil
		corner := mesh_corner_make(options, join, &turn)
		// Past 16× overscaling a sharp corner gets no points around it,
		// which would land on the corner, offset apart from it.
		sharp := join && turn.cos_half_angle < COS_HALF_SHARP_CORNER && sharp_corner_offset > 0.0

		if from, ok := prev.?; ok {
			// A ring's first corner leaves this to its last.
			if sharp && i > 0 {
				length := linalg.distance(line_position_map(from), line_position_map(at))
				if length > 2.0 * sharp_corner_offset {
					before := line_position_interpolate(at, from, sharp_corner_offset / length)
					map_builder_advance(self, from, before, prev_normal)
					map_builder_add_pair(
						self,
						before,
						prev_normal,
						turn_offset_near(&turn, prev_normal),
						0.0,
						0.0,
						.Sharp,
					)
					from = before
				}
			}
			if i == 0 {
				// A ring's first corner starts one closing edge along.
				self.strip.distance = line_position_distance(from, at, self.strip.units_per_meter)
			} else {
				map_builder_advance(self, from, at, prev_normal)
			}
		}

		map_builder_add_corner(self, corner, at, i > 0, next != nil, &turn)
		prev = at

		// A ring's last corner leaves this to its first.
		if next_at, ok := next.?; ok && sharp && i + 1 < n {
			length := linalg.distance(line_position_map(at), line_position_map(next_at))
			if length > 2.0 * sharp_corner_offset {
				after := line_position_interpolate(at, next_at, sharp_corner_offset / length)
				map_builder_advance(self, at, after, next_normal)
				map_builder_add_pair(self, after, next_normal, turn_offset_near(&turn, next_normal), 0.0, 0.0, .Sharp)
				prev = after
			}
		}
		prev_normal = next_normal
	}
}

// Adds the vertices of `corner` at `at`: those that end the segment
// before it, if `ends`, and those that start the one after it, if
// `starts`.
@(private = "file")
map_builder_add_corner :: proc(
	self: ^Map_Builder,
	corner: Mesh_Corner,
	at: Line_Position,
	ends, starts: bool,
	turn: ^Turn,
) {
	prev_normal, next_normal := turn.prev_normal, turn.next_normal
	join_normal, miter_length := turn.join_normal, turn.miter_length
	switch corner {
	case .Miter:
		normal_ := join_normal * miter_length
		map_builder_add_pair(self, at, normal_, turn_offset(turn, normal_), 0.0, 0.0, .Sharp)
	case .Flip_Bevel:
		normal_: [2]f64
		if miter_length > 100.0 {
			// The segments are almost parallel.
			normal_ = -next_normal
		} else {
			direction: f64 = -1.0 if turn_turns_left(turn) else 1.0
			bevel_length :=
				miter_length * linalg.length(prev_normal + next_normal) / linalg.length(prev_normal - next_normal)
			normal_ = glam.d_vec2_perp(join_normal) * bevel_length * direction
		}
		map_builder_add_pair(self, at, normal_, turn_offset(turn, normal_), 0.0, 0.0, .Sharp)
		map_builder_add_pair(self, at, -normal_, turn_offset(turn, -normal_), 0.0, 0.0, .Sharp)
	case .Bevel, .Fake_Round:
		turns_left := turn_turns_left(turn)
		offset := -math.sqrt(miter_length * miter_length - 1.0)
		left, right: f64
		if turns_left {
			left, right = offset, 0.0
		} else {
			left, right = 0.0, offset
		}
		if ends {
			map_builder_add_pair(self, at, prev_normal, turn_offset(turn, prev_normal), left, right, .Sharp)
		}
		if corner == .Fake_Round {
			map_builder_add_pie_slices(self, at, turn)
		}
		map_builder_add_pair(self, at, next_normal, turn_offset(turn, next_normal), -left, -right, .Sharp)
	case .Butt, .Square, .Round:
		round: Vertex_Round = .Round if corner == .Round else .Sharp
		end: f64 = 0.0 if corner == .Butt else 1.0
		if ends {
			offset := turn_offset(turn, prev_normal)
			if round == .Round {
				map_builder_add_pair(self, at, prev_normal, offset, 0.0, 0.0, .Sharp)
			}
			map_builder_add_pair(self, at, prev_normal, offset, end, end, round)
			if end != 0.0 {
				// The cap ends this strip.
				self.strip.last = {nil, nil}
			}
		}
		if starts {
			offset := turn_offset(turn, next_normal)
			map_builder_add_pair(self, at, next_normal, offset, -end, -end, round)
			if round == .Round {
				map_builder_add_pair(self, at, next_normal, offset, 0.0, 0.0, .Sharp)
			}
		}
	}
}

// Fills the outside of a turn with pie slices of about
// `DEGREES_PER_SLICE` each.
@(private = "file")
map_builder_add_pie_slices :: proc(self: ^Map_Builder, at: Line_Position, turn: ^Turn) {
	approx_angle := 2.0 * math.sqrt(2.0 - 2.0 * turn.cos_half_angle)
	slices := support.saturating_cast(u32, support.round(math.to_degrees(approx_angle) / DEGREES_PER_SLICE))
	cos_angle := linalg.dot(turn.prev_normal, turn.next_normal)
	turns_left := turn_turns_left(turn)
	side: Vertex_Side = .Right if turns_left else .Left
	sign: f64 = -1.0 if turns_left else 1.0
	// A fake round join is never sharp enough to ease its offset back.
	offset := turn_miter_offset(turn) * sign
	for m in 1 ..< slices {
		t := f64(m) / f64(slices)
		if t != 0.5 {
			// An approximation of spherical interpolation, from
			// https://observablehq.com/@mourner/approximating-geometric-slerp
			t2 := t - 0.5
			a := 1.0904 + cos_angle * (-3.2452 + cos_angle * (3.55645 - cos_angle * 1.43519))
			b := 0.848_013 + cos_angle * (-1.06021 + cos_angle * 0.215_638)
			t += t * t2 * (t - 1.0) * (a * t2 * t2 + b)
		}
		normal_ := glam.d_vec2_normalize(linalg.lerp(turn.prev_normal, turn.next_normal, t))
		// Each slice fans out from the vertex on the inside of the turn.
		self.strip.last[int(turns_left)] = map_builder_push(self, at, normal_ * sign, offset, .Sharp, side)
	}
}

// Adds a vertex on each side of the line at `at`, extruded along
// `normal_`, and moved back along the line by `end_left` and `end_right`
// times the extrusion: forward for a negative one. `line-offset` moves
// the left vertex along `offset` and the right one along its opposite.
@(private = "file")
map_builder_add_pair :: proc(
	self: ^Map_Builder,
	at: Line_Position,
	normal_, offset: [2]f64,
	end_left, end_right: f64,
	round: Vertex_Round,
) {
	if self.buffers.attributes.path != nil {
		path := &self.offset
		path.correction += linalg.dot(path.tangent, offset - path.last)
		path.last = offset
		// Further pairs at this join are at the same distance.
		path.tangent = {}
	}
	along := glam.d_vec2_perp(normal_)
	left := map_builder_push(self, at, normal_ - along * end_left, offset, round, .Left)
	self.strip.last = {self.strip.last[1], left}
	right := map_builder_push(self, at, -normal_ - along * end_right, -offset, round, .Right)
	self.strip.last = {self.strip.last[1], right}
}

// Pushes a vertex, makes a triangle of it and the strip's last two,
// and returns its index in the line.
@(private = "file")
map_builder_push :: #force_inline proc(
	self: ^Map_Builder,
	at: Line_Position,
	extrude, offset: [2]f64,
	round: Vertex_Round,
	side: Vertex_Side,
) -> u32 {
	index := u32(len(self.buffers.vertices) - self.first)
	strip_vertex(&self.strip, index, &self.buffers.attributes, self.offset.correction)
	append(self.buffers.vertices, line_layout_vertex_make(at.xy, extrude, offset, round, side))
	if self.buffers.positions != nil {
		append(self.buffers.positions, at)
	}
	return index
}
