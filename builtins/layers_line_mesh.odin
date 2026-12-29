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
// flags in the low bits, then its extrusion and distance along the line,
// and the direction `line-offset` moves it in. The last two bytes pad the
// vertex to the 4-byte stride that vertex buffers take.
@(private)
Line_Layout_Vertex :: struct {
	a1:      [2]i16,
	a2:      [4]u8,
	a3:      [2]i8,
	padding: [2]u8,
}
#assert(size_of(Line_Layout_Vertex) == 12)
#assert(offset_of(Line_Layout_Vertex, a1) == 0)
#assert(offset_of(Line_Layout_Vertex, a2) == 4)
#assert(offset_of(Line_Layout_Vertex, a3) == 8)
#assert(offset_of(Line_Layout_Vertex, padding) == 10)
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Layout_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
line_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos_normal", format = .Short2, offset = u32(offset_of(Line_Layout_Vertex, a1))},
	{name = "data", format = .U_Byte4, offset = u32(offset_of(Line_Layout_Vertex, a2))},
	{name = "offset_normal", format = .Byte2, offset = u32(offset_of(Line_Layout_Vertex, a3))},
}

// The vertex at `at` that the shader moves by `extrude` times half the
// line's width, and by `offset` times its offset. `round` marks a round
// cap or join, and `side` distinguishes the two vertices at this point.
// `distance` is in the buffer's units, `LINE_DISTANCE_SCALE` of the
// distance along the line.
@(private = "file", require_results)
line_layout_vertex_make :: proc(
	at: [2]i16,
	extrude, offset: [2]f64,
	round: Vertex_Round,
	side: Vertex_Side,
	distance: u32,
) -> Line_Layout_Vertex {
	// In units of 1/63.
	scale :: proc(v: f64) -> f64 {
		return support.clamp_nan(support.round(v * 63.0), -128.0, 127.0)
	}
	byte_ :: proc(v: f64) -> u8 {
		return support.saturating_cast(u8, scale(v) + 128.0)
	}
	return {
		a1 = {doubled(at.x) | i16(round == .Round), doubled(at.y) | i16(bool_from_vertex_side(side))},
		// The distance's low 6 bits above two unused ones, then its high
		// 8 bits.
		a2 = {byte_(extrude.x), byte_(extrude.y), u8((distance & 0x3F) << 2), u8(distance >> 6)},
		a3 = {support.saturating_cast(i8, scale(offset.x)), support.saturating_cast(i8, scale(offset.y))},
	}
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

// The distance along a line is stored in this fraction of tile units,
// trading precision for range.
@(private)
LINE_DISTANCE_SCALE :: f64(0.5)

// The longest distance along a line, in tile units, that fits the buffer's
// 14 bits.
@(private = "file")
MAX_LINE_DISTANCE :: f64(1 << 14) / LINE_DISTANCE_SCALE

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

// The longest miter vector that `line-offset` moves a join along, as a
// multiple of the offset: the longest that the offset's bytes hold.
@(private = "file")
MAX_OFFSET_MITER_LENGTH :: f64(2.0)

// The miter lengths over which `line-offset` eases from a join's miter
// vector to its vertices' own normals. The bisector of a turn this sharp
// points along the line rather than across it, so a join offset along it
// would move forward past its neighbors instead of to the side.
@(private = "file")
OFFSET_FALLBACK :: [2]f64{3.0, 8.0}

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
	// The part of the whole line that this one is. Distances along it are
	// then fractions of the whole line rather than tile units, and its
	// vertices also have `Line_Progress_Vertex`es, which `line-gradient`
	// reads.
	clip:        Maybe(Line_Clip),
}

// The part of a whole line that a clipped line is.
@(private)
Line_Clip :: struct {
	// Where the clipped line starts and ends, as fractions of the whole
	// line's length.
	start: f64,
	end:   f64,
	// The row of the tile's color ramp that covers `start` to `end`.
	row:   u32,
}

// The buffers that meshing a line reuses.
//
// Make it with `line_scratch_default`; free it with `line_scratch_destroy`.
@(private)
Line_Scratch :: struct {
	points:    [dynamic][2]i16, // Owned.
	triangles: [dynamic][3]u32, // Owned.
}

// Empty buffers, which grow in memory from `allocator`. Free it with
// `line_scratch_destroy`.
@(private, require_results)
line_scratch_default :: proc(allocator := context.allocator) -> Line_Scratch {
	return {points = make([dynamic][2]i16, allocator), triangles = make([dynamic][3]u32, allocator)}
}

@(private)
line_scratch_destroy :: proc(self: ^Line_Scratch) {
	delete(self.points)
	delete(self.triangles)
	self^ = {}
}

// Adds the mesh of `line` to `vertices`, and its triangles to `triangles`.
// A clipped line also adds a `Line_Progress_Vertex` for each vertex to
// `progress`. A line of fewer than two distinct points, or a ring of fewer
// than three, adds nothing. Borrows every argument.
@(private)
add_line :: proc(
	vertices: ^[dynamic]Line_Layout_Vertex,
	progress: ^[dynamic]Line_Progress_Vertex,
	triangles: ^Indexed,
	scratch: ^Line_Scratch,
	line: [][2]i16,
	options: ^Line_Options,
) {
	points := &scratch.points
	clear(points)
	append(points, ..line)
	resize(points, len(slice.unique(points[:])))
	if options.closed && len(points) > 0 && points[0] != points[len(points) - 1] {
		append(points, points[0])
	}
	if len(points) < (4 if options.closed else 2) {
		return
	}

	clip: Maybe(Clip)
	if options_clip, ok := options.clip.?; ok {
		clip = Clip {
			clip   = options_clip,
			length = mesh_line_length(points[:]),
		}
	}
	first := len(vertices)
	clear(&scratch.triangles)
	strip := Strip {
		vertices  = vertices,
		progress  = progress,
		first     = first,
		triangles = &scratch.triangles,
		clip      = clip,
	}
	strip_add_line(&strip, points[:], options)
	mesh := scratch.triangles[:]
	if clip != nil {
		with_progress := With_Progress {
			vertices = vertices,
			progress = progress,
		}
		indexed_add(triangles, &with_progress, first, mesh)
	} else {
		indexed_add(triangles, vertices, first, mesh)
	}
}

// The vertices of a clipped line and their progress, which a mesh too
// large for a segment copies together.
@(private)
With_Progress :: struct {
	vertices: ^[dynamic]Line_Layout_Vertex, // Borrowed: valid until `add_line` returns.
	progress: ^[dynamic]Line_Progress_Vertex, // Borrowed: valid until `add_line` returns.
}

// impl(VertexBuffer)
@(private, require_results)
with_progress_len :: proc(self: ^With_Progress) -> int {
	return len(self.vertices)
}

// impl(VertexBuffer)
@(private)
with_progress_push_copy :: proc(self: ^With_Progress, source: int) {
	dynamic_push_copy(self.vertices, source)
	progress, _ := slice.get(self.progress[:], source)
	append(self.progress, progress)
}

// The part of the whole line a line is; see `Line_Options.clip`.
@(private = "file")
Clip :: struct {
	clip:   Line_Clip,
	// The line's length in tile units.
	length: f64,
}

// How a line turns at a vertex.
@(private = "file")
Turn :: struct {
	// The normals of the segments before and after the vertex.
	prev_normal:    [2]f64,
	next_normal:    [2]f64,
	// The normal that bisects them: zero where the line turns back on
	// itself.
	join_normal:    [2]f64,
	cos_half_angle: f64,
	// How much longer than the line is wide a miter join is.
	miter_length:   f64,
}

@(private = "file", require_results)
turn_make :: proc(prev_normal, next_normal: [2]f64) -> Turn {
	join_normal := glam.d_vec2_normalize_or_zero(prev_normal + next_normal)
	cos_half_angle := linalg.dot(join_normal, next_normal)
	miter_length := math.INF_F64 if cos_half_angle == 0.0 else 1.0 / cos_half_angle
	return {
		prev_normal = prev_normal,
		next_normal = next_normal,
		join_normal = join_normal,
		cos_half_angle = cos_half_angle,
		miter_length = miter_length,
	}
}

@(private = "file", require_results)
turn_turns_left :: proc(self: ^Turn) -> bool {
	return linalg.cross(self.prev_normal, self.next_normal) > 0.0
}

// The direction `line-offset` moves the left vertex at this turn whose
// own normal is `normal_`. The two offset segments meet on the bisector,
// a miter length out, so every vertex of a join moves there, up to
// `MAX_OFFSET_MITER_LENGTH` and easing back to `normal_` past
// `OFFSET_FALLBACK`. Where the line goes straight on, or ends, that's
// the segment's normal.
@(private = "file", require_results)
turn_offset :: proc(self: ^Turn, normal_: [2]f64) -> [2]f64 {
	if self.miter_length <= OFFSET_FALLBACK[0] {
		return turn_miter_offset(self)
	}
	return linalg.lerp(turn_miter_offset(self), normal_, turn_offset_fallback(self))
}

@(private = "file", require_results)
turn_miter_offset :: proc(self: ^Turn) -> [2]f64 {
	return self.join_normal * support.min_num(self.miter_length, MAX_OFFSET_MITER_LENGTH)
}

// How far, from 0 to 1, `OFFSET_FALLBACK` eases this turn's offsets
// back to their vertices' normals.
@(private = "file", require_results)
turn_offset_fallback :: proc(self: ^Turn) -> f64 {
	start, end := expand_values(OFFSET_FALLBACK)
	return support.clamp_nan((self.miter_length - start) / (end - start), 0.0, 1.0)
}

// The direction `line-offset` moves the left vertex near this turn on
// the segment of `normal_`, which `turn_offset` would otherwise move
// past it, folding the line back on itself where it turns: across the
// segment by one offset, as any vertex of the segment, and along it as
// far as the join moves, up to what the offset's bytes hold.
@(private = "file", require_results)
turn_offset_near :: proc(self: ^Turn, normal_: [2]f64) -> [2]f64 {
	miter := turn_miter_offset(self)
	max_along := math.sqrt(MAX_OFFSET_MITER_LENGTH * MAX_OFFSET_MITER_LENGTH - 1.0)
	along := glam.d_vec2_clamp_length_max(miter - normal_ * linalg.dot(miter, normal_), max_along)
	return linalg.lerp(normal_ + along, normal_, turn_offset_fallback(self))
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

// A triangle strip being added to a line's vertices. Stack-built.
@(private = "file")
Strip :: struct {
	vertices:  ^[dynamic]Line_Layout_Vertex, // Borrowed: valid until `add_line` returns.
	// The progress of the vertices of a clipped line.
	progress:  ^[dynamic]Line_Progress_Vertex, // Borrowed: valid until `add_line` returns.
	// The line's first vertex, which the triangles count from.
	first:     int,
	triangles: ^[dynamic][3]u32, // Borrowed: valid until `add_line` returns.
	// The two vertices the next one makes a triangle with.
	last:      [2]Maybe(u32),
	// How far along the line the vertices being added are, in tile units.
	distance:  f64,
	clip:      Maybe(Clip),
}

// Adds the vertices of `points`, which have no repeated point and
// repeat the first at the end of a ring.
@(private = "file")
strip_add_line :: proc(self: ^Strip, points: [][2]i16, options: ^Line_Options) {
	n := len(points)
	closed := options.closed
	sharp_corner_offset: f64
	if overscaling := max(options.overscaling, 1); overscaling <= 16 {
		sharp_corner_offset = SHARP_CORNER_OFFSET * f64(mln_style.EXTENT) / (mln_style.TILE_SIZE_D * f64(overscaling))
	}

	// A ring's first point follows the one before its last, which is
	// the first again. An open line goes straight on past its ends.
	prev: Maybe([2]i16)
	if closed {
		prev = points[n - 2]
	}
	prev_normal := normal(points[n - 2], points[0]) if closed else normal(points[0], points[1])
	for at, i in points {
		next: Maybe([2]i16)
		if i + 1 < n {
			next = points[i + 1]
		} else if closed {
			next = points[1]
		}
		next_normal := prev_normal
		if next_at, ok := next.?; ok {
			next_normal = normal(at, next_at)
		}
		turn := turn_make(prev_normal, next_normal)
		join := prev != nil && next != nil
		corner := mesh_corner_make(options, join, &turn)
		// Past 16× overscaling a sharp corner gets no points around it,
		// which would land on the corner, offset apart from it.
		sharp := join && turn.cos_half_angle < COS_HALF_SHARP_CORNER && sharp_corner_offset > 0.0

		if from, ok := prev.?; ok {
			// A ring's first corner leaves this to its last.
			if sharp && i > 0 && distance(from, at) > 2.0 * sharp_corner_offset {
				before := toward(at, from, sharp_corner_offset)
				strip_advance(self, from, before, prev_normal)
				strip_add_pair(self, before, prev_normal, turn_offset_near(&turn, prev_normal), 0.0, 0.0, .Sharp)
				from = before
			}
			if i == 0 {
				// A ring's first corner starts as far along as its
				// closing edge, which its last corner draws, in the
				// range the distance's bits hold.
				self.distance = math.mod(self.distance + distance(from, at), MAX_LINE_DISTANCE)
			} else {
				strip_advance(self, from, at, prev_normal)
			}
		}

		strip_add_corner(self, corner, at, i > 0, next != nil, &turn)
		prev = at

		// A ring's last corner leaves this to its first.
		if next_at, ok := next.?; ok && sharp && i + 1 < n && distance(at, next_at) > 2.0 * sharp_corner_offset {
			after := toward(at, next_at, sharp_corner_offset)
			strip_advance(self, at, after, next_normal)
			strip_add_pair(self, after, next_normal, turn_offset_near(&turn, next_normal), 0.0, 0.0, .Sharp)
			prev = after
		}
		prev_normal = next_normal
	}
}

// Adds the segment from `from` to `to`, whose normal is `normal_`, to the
// distance along the line. One that would carry the distance past what
// the buffer holds gets pairs of vertices along it where the distance
// starts over.
@(private = "file")
strip_advance :: proc(self: ^Strip, from, to: [2]i16, normal_: [2]f64) {
	from := from
	length := distance(from, to)
	for self.clip == nil && self.distance + length >= MAX_LINE_DISTANCE {
		// Just past half the range, where `strip_add_pair` starts it over.
		reset := toward(from, to, support.max_num(MAX_LINE_DISTANCE / 2.0 - self.distance + 1.0, 1.0))
		self.distance += distance(from, reset)
		strip_add_pair(self, reset, normal_, normal_, 0.0, 0.0, .Sharp)
		from = reset
		length = distance(from, to)
	}
	self.distance += length
}

// Adds the vertices of `corner` at `at`: those that end the segment
// before it, if `ends`, and those that start the one after it, if
// `starts`.
@(private = "file")
strip_add_corner :: proc(self: ^Strip, corner: Mesh_Corner, at: [2]i16, ends, starts: bool, turn: ^Turn) {
	prev_normal, next_normal := turn.prev_normal, turn.next_normal
	join_normal, miter_length := turn.join_normal, turn.miter_length
	switch corner {
	case .Miter:
		normal_ := join_normal * miter_length
		strip_add_pair(self, at, normal_, turn_offset(turn, normal_), 0.0, 0.0, .Sharp)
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
		strip_add_pair(self, at, normal_, turn_offset(turn, normal_), 0.0, 0.0, .Sharp)
		strip_add_pair(self, at, -normal_, turn_offset(turn, -normal_), 0.0, 0.0, .Sharp)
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
			strip_add_pair(self, at, prev_normal, turn_offset(turn, prev_normal), left, right, .Sharp)
		}
		if corner == .Fake_Round {
			strip_add_pie_slices(self, at, turn)
		}
		strip_add_pair(self, at, next_normal, turn_offset(turn, next_normal), -left, -right, .Sharp)
	case .Butt, .Square, .Round:
		round: Vertex_Round = .Round if corner == .Round else .Sharp
		end: f64 = 0.0 if corner == .Butt else 1.0
		if ends {
			offset := turn_offset(turn, prev_normal)
			if round == .Round {
				strip_add_pair(self, at, prev_normal, offset, 0.0, 0.0, .Sharp)
			}
			strip_add_pair(self, at, prev_normal, offset, end, end, round)
			if end != 0.0 {
				// The cap ends this strip.
				self.last = {nil, nil}
			}
		}
		if starts {
			offset := turn_offset(turn, next_normal)
			strip_add_pair(self, at, next_normal, offset, -end, -end, round)
			if round == .Round {
				strip_add_pair(self, at, next_normal, offset, 0.0, 0.0, .Sharp)
			}
		}
	}
}

// Fills the outside of a turn with pie slices of about
// `DEGREES_PER_SLICE` each.
@(private = "file")
strip_add_pie_slices :: proc(self: ^Strip, at: [2]i16, turn: ^Turn) {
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
		self.last[int(turns_left)] = strip_push(self, at, normal_ * sign, offset, .Sharp, side)
	}
}

// Adds a vertex on each side of the line at `at`, extruded along
// `normal_`, and moved back along the line by `end_left` and `end_right`
// times the extrusion: forward for a negative one. `line-offset` moves
// the left vertex along `offset` and the right one along its opposite.
@(private = "file")
strip_add_pair :: proc(
	self: ^Strip,
	at: [2]i16,
	normal_, offset: [2]f64,
	end_left, end_right: f64,
	round: Vertex_Round,
) {
	along := glam.d_vec2_perp(normal_)
	left := strip_push(self, at, normal_ - along * end_left, offset, round, .Left)
	self.last = {self.last[1], left}
	right := strip_push(self, at, -normal_ - along * end_right, -offset, round, .Right)
	self.last = {self.last[1], right}

	// Past the most distance the buffer holds, the distance starts over
	// at zero, at a pair of vertices of its own.
	if self.clip == nil && self.distance > MAX_LINE_DISTANCE / 2.0 {
		self.distance = 0.0
		strip_add_pair(self, at, normal_, offset, end_left, end_right, round)
	}
}

// Pushes a vertex, makes a triangle of it and the strip's last two,
// and returns its index in the line.
@(private = "file")
strip_push :: proc(self: ^Strip, at: [2]i16, extrude, offset: [2]f64, round: Vertex_Round, side: Vertex_Side) -> u32 {
	distance_ := self.distance
	if part, ok := self.clip.?; ok {
		// The fraction of the whole line, in the buffer's range.
		clip := part.clip
		fraction := self.distance / part.length if part.length > 0.0 else 0.0
		append(self.progress, Line_Progress_Vertex{a1 = {f32(fraction), f32(clip.row)}})
		distance_ = (fraction * (clip.end - clip.start) + clip.start) * (MAX_LINE_DISTANCE - 1.0)
	}
	append(
		self.vertices,
		line_layout_vertex_make(
			at,
			extrude,
			offset,
			round,
			side,
			support.saturating_cast(u32, distance_ * LINE_DISTANCE_SCALE),
		),
	)
	vertex := u32(len(self.vertices) - 1 - self.first)
	a, has_a := self.last[0].?
	b, has_b := self.last[1].?
	if has_a && has_b {
		append(self.triangles, [3]u32{a, b, vertex})
	}
	return vertex
}

@(private = "file", require_results)
distance :: proc(a, b: [2]i16) -> f64 {
	return linalg.distance(([2]f64)(a), ([2]f64)(b))
}

// The length of `line` in tile units.
@(private, require_results)
mesh_line_length :: proc(line: [][2]i16) -> f64 {
	length := 0.0
	for i in 1 ..< len(line) {
		length += distance(line[i - 1], line[i])
	}
	return length
}

// The unit normal of the segment from `a` to `b`.
@(private = "file", require_results)
normal :: proc(a, b: [2]i16) -> [2]f64 {
	return glam.d_vec2_perp(glam.d_vec2_normalize(([2]f64)(b) - ([2]f64)(a)))
}

// The point `distance_` from `from` toward `to`, rounded to tile
// coordinates.
@(private = "file", require_results)
toward :: proc(from, to: [2]i16, distance_: f64) -> [2]i16 {
	step := glam.d_vec2_round(
		(([2]f64)(to) - ([2]f64)(from)) * (distance_ / linalg.distance(([2]f64)(from), ([2]f64)(to))),
	)
	return {from.x + support.saturating_cast(i16, step.x), from.y + support.saturating_cast(i16, step.y)}
}
