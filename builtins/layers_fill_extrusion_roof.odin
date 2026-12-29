package mln_builtins

@(require) import "base:runtime" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// The roofs of `fill-extrusion-roof-shape`: the mesh of a polygon's roof
// and how high its walls rise under it.
//
// A roof's heights are fractions of its own height, 0 at the eaves and 1 at
// its top, which `fill-extrusion-roof-height` scales as it draws. A roof
// that slopes down to the eaves on every side stands on walls of one
// height. A gabled or gambrel roof that isn't given a direction follows
// the polygon's outline as those do, each wing of the polygon under a ridge
// of its own, and the wall at the end of a ridge rises to it as a gable:
// unless the polygon fills the rectangle around it but for a notch or a
// bump, which one ridge is enough for. Any other roof is laid out over its
// frame, that rectangle, and the polygon's outline cuts it: the walls rise
// to meet it, with a vertex wherever their top bends.
//
// The roof is worked out from the polygon's own corner, so that the tiles
// that hold copies of a polygon build the same roof for it. Where a tile
// holds only a part of a polygon, the roof is that of the whole polygon if
// the tile holds that beside the part (the `whole_polygons` of
// `mln_style.Geometry_Tile_Feature`), and else that of the part.

when FEATURE_LAYER_FILL_EXTRUSION {
	// A vertex of a roof's surface.
	@(private)
	Surface_Vertex :: struct {
		at:       [2]i16,
		// How far up the roof it is: 0 at the eaves, 1 at the top.
		fraction: f32,
		// How fast the surface rises across the tile there, in fractions of the
		// roof's height per tile unit.
		gradient: [2]f32,
	}

	// A polygon's roof.
	//
	// Make one with `roof_default`, never with the zero value, so that its lists
	// know their allocator, and free it with `roof_destroy`.
	@(private)
	Roof :: struct {
		// The polygon's rings, with a vertex added wherever a wall's top
		// bends. Owned, each ring from the list's allocator.
		outline:   [dynamic]mln_style.Geometry_Coordinates,
		// How far up the roof the wall rises at each vertex of `outline`, ring
		// after ring.
		rises:     [dynamic]f32, // Owned.
		vertices:  [dynamic]Surface_Vertex, // Owned.
		// Which surface normals point down. Empty for roofs without overhangs.
		downward:  [dynamic]bool, // Owned.
		// The flat cap of an overhanging roof, indexed into the outline.
		flat_cap:  [dynamic][3]u32, // Owned.
		// The surface's triangles face outwards, including under overhangs.
		triangles: [dynamic][3]u32, // Owned.
		// The distance in tile units that the roof rises over: its height is
		// this times the tangent of its pitch.
		run:       f64,
	}

	// A roof of nothing, whose lists `allocator` makes. Free it with
	// `roof_destroy`.
	@(private = "file", require_results)
	roof_default :: proc(allocator := context.allocator) -> Roof {
		return {
			outline = make([dynamic]mln_style.Geometry_Coordinates, allocator),
			rises = make([dynamic]f32, allocator),
			vertices = make([dynamic]Surface_Vertex, allocator),
			downward = make([dynamic]bool, allocator),
			flat_cap = make([dynamic][3]u32, allocator),
			triangles = make([dynamic][3]u32, allocator),
		}
	}

	@(private)
	roof_destroy :: proc(self: ^Roof) {
		for ring in self.outline {
			delete(ring)
		}
		delete(self.outline)
		delete(self.rises)
		delete(self.vertices)
		delete(self.downward)
		delete(self.flat_cap)
		delete(self.triangles)
		self^ = {}
	}

	// Where `roof_rings_next` is in a roof's rings.
	@(private)
	Roof_Rings_Iter :: struct {
		outline: []mln_style.Geometry_Coordinates, // Borrowed: the rings to come, valid until the roof changes.
		rises:   []f32, // Borrowed: the rises of those rings, valid until the roof changes.
	}

	// The rings of the outline, each with how far up the roof the wall
	// rises at each of its vertices:
	//
	//     it := roof_rings(roof)
	//     for ring, rises in roof_rings_next(&it) {..}
	@(private, require_results)
	roof_rings :: proc(self: ^Roof) -> Roof_Rings_Iter {
		return {outline = self.outline[:], rises = self.rises[:]}
	}

	// The next ring and its rises. Borrowed: valid until the roof changes.
	@(private)
	roof_rings_next :: proc(it: ^Roof_Rings_Iter) -> (ring: [][2]i16, rises: []f32, ok: bool) {
		if len(it.outline) == 0 {
			return nil, nil, false
		}
		ring = it.outline[0][:]
		it.outline = it.outline[1:]
		count := min(len(ring), len(it.rises))
		rises = it.rises[:count]
		it.rises = it.rises[count:]
		return ring, rises, true
	}

	// The vertices of the outline and of the surface together.
	@(private, require_results)
	roof_vertex_count :: proc(self: ^Roof) -> int {
		return len(self.rises) + len(self.vertices)
	}

	// Empties the roof, keeping its lists for the next.
	@(private = "file")
	roof_clear :: proc(self: ^Roof) {
		for &ring in self.outline {
			clear(&ring)
		}
		clear(&self.rises)
		clear(&self.vertices)
		clear(&self.downward)
		clear(&self.flat_cap)
		clear(&self.triangles)
		self.run = 0.0
	}

	// Makes the outline the rings of `polygon` as they are, their walls
	// all rising to the eaves.
	@(private)
	roof_level_outline :: proc(self: ^Roof, polygon: []mln_style.Geometry_Coordinates) {
		rings_resize(&self.outline, len(polygon))
		for &outline, i in self.outline {
			ring := polygon[i]
			clear(&outline)
			append(&outline, ..ring[:])
			for _ in ring {
				append(&self.rises, 0.0)
			}
		}
	}

	// Frees the rings past `count`, or adds empty ones from the list's
	// allocator.
	@(private)
	rings_resize :: proc(rings: ^[dynamic]$R/[dynamic]$T, count: int) {
		for len(rings) > count {
			delete(pop(rings))
		}
		for len(rings) < count {
			append(rings, make(R, rings.allocator))
		}
	}

	// The pitch in degrees of a roof of `shape` whose height isn't set.
	@(private, require_results)
	default_pitch :: proc(shape: mln_style.Fill_Extrusion_Roof_Shape_Type) -> f64 {
		switch shape {
		case .Flat:
			return 0.0
		case .Skillion:
			return 15.0
		case .Gabled, .Hipped, .Half_Hipped, .Side_Hipped, .Side_Half_Hipped, .Pyramidal, .Cone, .Saltbox, .Round:
			return 30.0
		// A dome as high as it is wide from its middle, and the steep
		// shapes.
		case .Mansard, .Gambrel, .Dome, .Double_Saltbox, .Quadruple_Saltbox:
			return 45.0
		case .Onion:
			return 60.0
		}
		return 0.0
	}

	// The roof's direction in tile space. A bearing becomes the unit
	// vector the main slope faces at this polygon.
	@(private)
	Direction :: union #no_nil {
		Direction_Along,
		Direction_Across,
		Direction_Facing,
	}

	@(private)
	Direction_Along :: struct {}

	@(private)
	Direction_Across :: struct {}

	@(private)
	Direction_Facing :: distinct [2]f64

	// The roof of `shape` over `polygon`, an outer ring and its holes, built in
	// `tessellator`'s scratch, which keeps it until the next. Nil for a flat
	// roof, and for a polygon that a roof can't be laid out over, which is flat
	// too.
	//
	// Borrowed: valid until the next roof built with `tessellator`, or its
	// destroy.
	@(private, require_results)
	roof_build :: proc(
		polygon: []mln_style.Geometry_Coordinates,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		direction: Direction,
		tessellator: ^Tessellator,
	) -> ^Roof {
		if shape == .Flat {
			return nil
		}
		shape, direction := shape, direction
		if shape == .Side_Hipped || shape == .Side_Half_Hipped {
			// The bearing of a one-ended hip points along the ridge toward
			// the hip. Without it there is no way to choose an end.
			if end, faces := direction.(Direction_Facing); faces {
				direction = Direction_Facing(glam.d_vec2_perp(([2]f64)(end)))
			} else if shape == .Side_Hipped {
				shape, direction = .Hipped, Direction_Along{}
			} else {
				shape = .Half_Hipped
			}
		}
		// The pieces that the faces are cut into, the planes and the walls' stops
		// are in temp memory: a tile can have thousands of roofs. The roof is in
		// the tessellator's.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(tessellator.roof.points.allocator == context.temp_allocator)
		// The scratch is the tessellator's, which triangulates the roof too.
		if !roof_scratch_build(&tessellator.roof, polygon, shape, direction, tessellator) {
			return nil
		}
		roof := &tessellator.roof.roof
		if len(roof.downward) > 0 {
			for triangle in tessellator_triangulate(tessellator, polygon) {
				append(&roof.flat_cap, triangle.xzy)
			}
		}
		return roof
	}

	// What building a roof keeps for the next: the roof, which `roof_build`
	// returns, and the lists it is worked out in.
	//
	// Make one with `roof_scratch_default`, never with the zero value, and free it
	// with `roof_scratch_destroy`.
	@(private)
	Roof_Scratch :: struct {
		roof:      Roof, // Owned.
		// The polygon's rings from its corner, one after another without the
		// vertex that closes each, and where each ends.
		points:    [dynamic][2]f64, // Owned.
		ring_ends: [dynamic]int, // Owned.
		face:      Face_Vertices, // Owned.
		work:      Work, // Owned.
	}

	// Empty lists, which `allocator` makes. Free it with
	// `roof_scratch_destroy`.
	@(private, require_results)
	roof_scratch_default :: proc(allocator := context.allocator) -> Roof_Scratch {
		return {
			roof = roof_default(allocator),
			points = make([dynamic][2]f64, allocator),
			ring_ends = make([dynamic]int, allocator),
			face = make(Face_Vertices, allocator),
			work = work_default(allocator),
		}
	}

	@(private)
	roof_scratch_destroy :: proc(self: ^Roof_Scratch) {
		roof_destroy(&self.roof)
		delete(self.points)
		delete(self.ring_ends)
		delete(self.face)
		work_destroy(&self.work)
		self^ = {}
	}

	// The lists that the roofs' builders fill and read on the way.
	//
	// Make one with `work_default`, never with the zero value, and free it with
	// `work_destroy`.
	@(private)
	Work :: struct {
		// The points that the tessellator triangulates, and their triangles.
		tessellated: [dynamic][2]f64, // Owned.
		triangles:   [dynamic][3]u32, // Owned.
		// The frame's hull, and the points it is found among.
		hull:        [dynamic][2]f64, // Owned.
		sorted:      [dynamic][2]f64, // Owned.
		// Where a wall's top bends.
		stops:       [dynamic][2]f64, // Owned.
		// What is left of a triangle, and of that, as lines cut it by turns.
		pieces:      [2]Piece, // Owned.
		// The part of a piece between two rings of a roof's profile.
		banded:      Piece, // Owned.
		// What a roof over a skeleton is worked out in.
		skeleton:    Scratch, // Owned.
	}

	// Empty lists, which `allocator` makes. Free it with `work_destroy`.
	@(private = "file", require_results)
	work_default :: proc(allocator := context.allocator) -> Work {
		return {
			tessellated = make([dynamic][2]f64, allocator),
			triangles = make([dynamic][3]u32, allocator),
			hull = make([dynamic][2]f64, allocator),
			sorted = make([dynamic][2]f64, allocator),
			stops = make([dynamic][2]f64, allocator),
			pieces = {make(Piece, allocator), make(Piece, allocator)},
			banded = make(Piece, allocator),
			skeleton = scratch_default(allocator),
		}
	}

	@(private)
	work_destroy :: proc(self: ^Work) {
		delete(self.tessellated)
		delete(self.triangles)
		delete(self.hull)
		delete(self.sorted)
		delete(self.stops)
		delete(self.pieces[0])
		delete(self.pieces[1])
		delete(self.banded)
		scratch_destroy(&self.skeleton)
		self^ = {}
	}

	// Triangulates `rings`, the rings of a polygon one after another in
	// `self.tessellated`, each ending at one of `ring_ends`, into
	// `self.triangles`.
	@(private)
	work_triangulate :: proc(self: ^Work, ring_ends: []int, tessellator: ^Tessellator) {
		clear(&self.triangles)
		// A triangle needs no earcut, and a simple quad has at most one reflex
		// corner, whose diagonal splits it into two triangles.
		if len(ring_ends) == 1 &&
		   ring_ends[0] <= len(self.tessellated) &&
		   triangulate_small(self.tessellated[:ring_ends[0]], &self.triangles) {
			return
		}
		start := 0
		rings := make([dynamic][][2]f64, 0, len(ring_ends), context.temp_allocator)
		for end in ring_ends {
			ring: [][2]f64
			if start <= end && end <= len(self.tessellated) {
				ring = self.tessellated[start:end]
			}
			start = end
			append(&rings, ring)
		}
		append(&self.triangles, ..tessellator_triangulate(tessellator, rings[:]))
	}

	// Builds the roof of `roof_build` into `self.roof`, and returns whether
	// there is one. `self` may be the scratch of `tessellator`, which
	// triangulates the roof too: the tessellator doesn't touch it.
	@(private = "file", require_results)
	roof_scratch_build :: proc(
		self: ^Roof_Scratch,
		polygon: []mln_style.Geometry_Coordinates,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		direction: Direction,
		tessellator: ^Tessellator,
	) -> bool {
		// The surface of an empty roof, for a builder to fill.
		attempt :: proc(self: ^Roof_Scratch, origin: [2]i16) -> Surface {
			roof_clear(&self.roof)
			return {origin = origin, roof = &self.roof, face = &self.face}
		}
		holds :: proc(roof: ^Roof) -> bool {
			return len(roof.triangles) > 0 && roof.run > 0.0
		}

		if len(polygon) == 0 {
			return false
		}
		outer := polygon[0][:]
		if len(outer) == 0 {
			return false
		}
		origin := outer[0]
		for p in outer[1:] {
			origin = linalg.min(origin, p)
		}
		clear(&self.points)
		clear(&self.ring_ends)
		for ring in polygon {
			closed := len(ring) > 1 && ring[0] == ring[len(ring) - 1]
			for p in ring[:len(ring) - int(closed)] {
				append(&self.points, local(p, origin))
			}
			append(&self.ring_ends, len(self.points))
		}
		footprint := Footprint {
			polygon   = polygon,
			origin    = origin,
			points    = self.points[:],
			ring_ends = self.ring_ends[:],
		}
		if len(footprint_outer(&footprint)) < 3 {
			return false
		}

		// The roof that follows the polygon's outline, or else the one laid
		// out over the frame. A roof over the skeleton has no direction: a
		// gabled or gambrel one that is given a direction is the frame's,
		// and so is one over a polygon that fills its frame. Over a
		// rectangle they all are.
		work := &self.work
		gabled := shape == .Gabled || shape == .Gambrel
		_, along := direction.(Direction_Along)
		skeletal := shape == .Hipped || shape == .Mansard || shape == .Quadruple_Saltbox || (gabled && along)
		frame_: Maybe(Frame)
		if skeletal {
			frame_ = footprint_fills_frame(&footprint, work) if gabled else footprint_is_rectangle(&footprint, work)
		}
		along_outline := false
		direction_ := direction
		if skeletal {
			if frame_ == nil {
				surface := attempt(self, origin)
				along_outline = skeleton_build(&footprint, shape, &surface, work, tessellator) && holds(&self.roof)
			}
			direction_ = Direction_Along{}
		} else if shape == .Pyramidal || shape == .Dome || shape == .Cone || shape == .Onion {
			surface := attempt(self, origin)
			along_outline = radial_build(&footprint, shape, &surface, work) && holds(&self.roof)
			direction_ = Direction_Along{}
		}
		if along_outline {
			return true
		}
		surface := attempt(self, origin)
		return planes_build(&footprint, shape, direction_, frame_, &surface, work, tessellator) && holds(&self.roof)
	}

	// How far from the corners of its frame a ring's four vertices may be, in
	// tile units, for the ring to be a rectangle: as far as whole tile units
	// put the corners of one.
	@(private = "file")
	RECTANGLE_TOLERANCE :: f64(0.75)

	// How much of its frame a polygon covers for a gabled or gambrel roof over
	// it to be the frame's: a rectangle but for a notch or a bump, which one
	// ridge is enough for. The roof over a smaller part of its frame, as an L
	// is, follows its outline.
	@(private = "file")
	FILLS_FRAME :: f64(0.9)

	// A polygon as its roof is worked out: from its own corner.
	//
	// Borrowed: stack-built for one `roof_scratch_build`.
	@(private)
	Footprint :: struct {
		polygon:   []mln_style.Geometry_Coordinates, // Borrowed: valid for the build.
		// The corner the roof is worked out from: the least x and y of the
		// outer ring.
		origin:    [2]i16,
		// The rings from `origin`, one after another without the vertex that
		// closes each, and where each ends.
		points:    [][2]f64, // Borrowed: valid for the build.
		ring_ends: []int, // Borrowed: valid for the build.
	}

	// The outer ring.
	@(private, require_results)
	footprint_outer :: proc(self: ^Footprint) -> [][2]f64 {
		if len(self.ring_ends) == 0 || self.ring_ends[0] > len(self.points) {
			return nil
		}
		return self.points[:self.ring_ends[0]]
	}

	// The polygon's frame if it has no holes and covers `FILLS_FRAME` of
	// that frame, as a rectangle does.
	@(private = "file", require_results)
	footprint_fills_frame :: proc(self: ^Footprint, work: ^Work) -> Maybe(Frame) {
		outer := footprint_outer(self)
		if len(self.ring_ends) != 1 {
			return nil
		}
		frame_, ok := frame_of(outer, Direction_Along{}, &work.hull, &work.sorted)
		if !ok {
			return nil
		}
		sum := 0.0
		for point, i in outer {
			sum += linalg.cross(point, outer[(i + 1) % len(outer)])
		}
		area := abs(sum) / 2.0
		if !(area >= FILLS_FRAME * 4.0 * frame_.half_u * frame_.half_v) {
			return nil
		}
		return frame_
	}

	// The polygon's frame if it is a rectangle without holes, whatever
	// vertices it has along its walls: its roof over its skeleton is the
	// roof of its frame's planes. Not asked of a ring with more vertices
	// than a skeleton is worked out of, whose roof is the frame's either
	// way.
	@(private = "file", require_results)
	footprint_is_rectangle :: proc(self: ^Footprint, work: ^Work) -> Maybe(Frame) {
		if len(self.ring_ends) != 1 || len(footprint_outer(self)) > MAX_VERTICES {
			return nil
		}
		// The first five corners: more than four are no rectangle's.
		buf: [5][2]f64
		outer := scratch_corners(&work.skeleton, footprint_outer(self), buf[:])
		if len(outer) != 4 {
			return nil
		}
		frame_, ok := frame_of(outer, Direction_Along{}, &work.hull, &work.sorted)
		if !ok {
			return nil
		}
		// Each corner at a corner of the frame of its own.
		corners: u8
		for point in outer {
			u := linalg.dot(point - frame_.center, frame_.u)
			v := linalg.dot(point - frame_.center, frame_.v)
			if abs(abs(u) - frame_.half_u) > RECTANGLE_TOLERANCE || abs(abs(v) - frame_.half_v) > RECTANGLE_TOLERANCE {
				return nil
			}
			corners |= 1 << (u8(u > 0.0) | u8(v > 0.0) << 1)
		}
		if corners != 0b1111 {
			return nil
		}
		return frame_
	}

	// Where `footprint_rings_next` is in a footprint's rings.
	@(private)
	Footprint_Rings_Iter :: struct {
		points:    [][2]f64, // Borrowed: the footprint's.
		ring_ends: []int, // Borrowed: where the rings to come end.
		start:     int,
	}

	// The rings: `it := footprint_rings(&footprint); for ring in
	// footprint_rings_next(&it) {..}`.
	@(private, require_results)
	footprint_rings :: proc(self: ^Footprint) -> Footprint_Rings_Iter {
		return {points = self.points, ring_ends = self.ring_ends, start = 0}
	}

	// The next ring. Borrowed: the footprint's.
	@(private)
	footprint_rings_next :: proc(it: ^Footprint_Rings_Iter) -> (ring: [][2]f64, ok: bool) {
		if len(it.ring_ends) == 0 {
			return nil, false
		}
		end := it.ring_ends[0]
		it.ring_ends = it.ring_ends[1:]
		if it.start <= end && end <= len(it.points) {
			ring = it.points[it.start:end]
		}
		it.start = end
		return ring, true
	}

	// `p` from `origin`.
	@(private, require_results)
	local :: proc(p, origin: [2]i16) -> [2]f64 {
		return ([2]f64)(p) - ([2]f64)(origin)
	}

	// The point of the tile at `point` from `origin`, on whole tile units, by
	// way of the nearest 256th: points that differ only by the rounding of how
	// they were worked out, as those that two faces of a roof share, come out
	// the same even halfway between units. A half rounds the same way wherever
	// the origin is.
	@(private, require_results)
	snap :: proc(point: [2]f64, origin: [2]i16) -> [2]i16 {
		unit :: proc(value: f64, origin: i16) -> i16 {
			nearest := support.floor(support.round(value * 256.0) / 256.0 + 0.5)
			return support.saturating_cast(i16, support.clamp_nan(nearest + f64(origin), f64(min(i16)), f64(max(i16))))
		}
		return {unit(point.x, origin.x), unit(point.y, origin.y)}
	}

	// Where the edge from `a` to `b` crosses the line `normal · p = offset`.
	// The same point, bit for bit, for the edge given from either end and for
	// the line given with both signs flipped, so that the triangles on either
	// side of an edge, and the faces on either side of a line, share it.
	@(private, require_results)
	crossing :: proc(a, b, normal: [2]f64, offset: f64) -> [2]f64 {
		low, high := b, a
		if a.x < b.x || (a.x == b.x && a.y <= b.y) {
			low, high = a, b
		}
		at_low, at_high := linalg.dot(normal, low) - offset, linalg.dot(normal, high) - offset
		span := at_low - at_high
		if span == 0.0 {
			return glam.d_vec2_midpoint(low, high)
		}
		return low + (high - low) * support.clamp_nan(at_low / span, 0.0, 1.0)
	}

	// The corners of a piece of a roof's face: a triangle of the polygon, cut
	// by the few lines the face ends at.
	@(private)
	Piece :: [dynamic][2]f64

	// The part of the convex polygon `points` where `normal · p <= offset`, in
	// `kept`, which mustn't hold `points`. Empty if less than a triangle is left.
	@(private, require_results)
	roof_clip :: proc(points: [][2]f64, normal: [2]f64, offset: f64, kept: ^Piece) -> [][2]f64 {
		clear(kept)
		if len(points) == 0 {
			return nil
		}
		previous := points[len(points) - 1]
		previous_at := linalg.dot(normal, previous) - offset
		for point in points {
			at := linalg.dot(normal, point) - offset
			if (previous_at < 0.0 && at > 0.0) || (previous_at > 0.0 && at < 0.0) {
				append(kept, crossing(previous, point, normal, offset))
			}
			if at <= 0.0 {
				append(kept, point)
			}
			previous, previous_at = point, at
		}
		return kept[:] if len(kept) >= 3 else nil
	}

	// Triangulates a ring of 3 or 4 vertices without earcut. Returns false for
	// one with more, and for a degenerate quad whose winding isn't clear, which
	// are left to earcut.
	@(private = "file", require_results)
	triangulate_small :: proc(ring: [][2]f64, out: ^[dynamic][3]u32) -> bool {
		switch len(ring) {
		case 3:
			append(out, [3]u32{0, 1, 2})
			return true
		case 4:
			// How the ring turns at the vertex after each.
			turns: [4]f64
			positive, negative: int
			for &turn, i in turns {
				a, b, c := ring[i], ring[(i + 1) % 4], ring[(i + 2) % 4]
				turn = linalg.cross(b - a, c - b)
				positive += int(turn > 0.0)
				negative += int(turn < 0.0)
			}
			split := 0
			switch {
			case positive == 4 || negative == 4:
			// One reflex corner: its diagonal lies strictly inside a simple quad.
			case positive == 3 && negative == 1, positive == 1 && negative == 3:
				for turn, i in turns {
					if turn < 0.0 if positive == 3 else turn > 0.0 {
						split = (i + 1) % 4
						break
					}
				}
			case:
				return false
			}
			a, b, c, d := u32(split), u32((split + 1) % 4), u32((split + 2) % 4), u32((split + 3) % 4)
			append(out, [3]u32{a, b, c}, [3]u32{a, c, d})
			return true
		}
		return false
	}

	// The vertices of the face of a roof's surface that is being built, which
	// its triangles share: the surface's vertex at each place and height.
	@(private = "file")
	Face_Vertices :: map[Face_Vertices_Key]u32

	// The x and y of a vertex, and how far up the roof it is in 65535ths.
	@(private = "file")
	Face_Vertices_Key :: struct {
		x:    i16,
		y:    i16,
		rise: u16,
	}

	// The surface of a roof as it is built, face by face.
	//
	// Borrowed: stack-built for one attempt at a roof.
	@(private)
	Surface :: struct {
		origin: [2]i16,
		roof:   ^Roof, // Borrowed: valid for the build.
		face:   ^Face_Vertices, // Borrowed: valid for the build.
	}

	// How far up the roof a vertex is, in 65535ths.
	@(private = "file", require_results)
	rise_key :: proc(fraction: f32) -> u16 {
		return support.saturating_cast(u16, support.round(fraction * f32(max(u16))))
	}

	// The vertex of the face at `point` from the origin, `fraction` of the
	// way up the roof, where the surface rises by `gradient`.
	@(private, require_results)
	surface_vertex :: proc(self: ^Surface, point: [2]f64, fraction: f64, gradient: [2]f64) -> u32 {
		at := snap(point, self.origin)
		fraction_ := f32(support.clamp_nan(fraction, 0.0, 1.0))
		key := Face_Vertices_Key{at.x, at.y, rise_key(fraction_)}
		_, index, added, _ := map_entry(self.face, key)
		if added {
			index^ = u32(len(self.roof.vertices))
			append(&self.roof.vertices, Surface_Vertex{at = at, fraction = fraction_, gradient = ([2]f32)(gradient)})
		}
		return index^
	}

	// Adds a vertex without looking for one at its place in the face. The next
	// index of `roof.vertices` is its.
	@(private)
	surface_push_vertex :: proc(self: ^Surface, point: [2]f64, fraction: f64, gradient: [2]f64) {
		append(
			&self.roof.vertices,
			Surface_Vertex {
				at = snap(point, self.origin),
				fraction = f32(support.clamp_nan(fraction, 0.0, 1.0)),
				gradient = ([2]f32)(gradient),
			},
		)
	}

	// Adds the triangle of three vertices that are already the roof's, but for
	// one with two corners at one place and height, which adds nothing.
	@(private)
	surface_triangle_indices :: proc(self: ^Surface, corners: [3]u32) {
		key :: proc(self: ^Surface, i: u32) -> Face_Vertices_Key {
			v := self.roof.vertices[i]
			return {v.at.x, v.at.y, rise_key(v.fraction)}
		}
		a, b, c := key(self, corners[0]), key(self, corners[1]), key(self, corners[2])
		if a == b || b == c || c == a {
			return
		}
		surface_triangle(self, corners)
	}

	// Adds a triangle of vertices deduplicated within the face. A triangle too
	// steep to have an area on whole tile units stands upright, and faces both
	// ways: it still closes the surface between the heights of its corners. One
	// with two corners at one place and height adds nothing.
	@(private)
	surface_triangle :: proc(self: ^Surface, corners: [3]u32) {
		at :: proc(self: ^Surface, i: u32) -> [2]f64 {
			return ([2]f64)(self.roof.vertices[i].at)
		}
		a, b, c := corners[0], corners[1], corners[2]
		if a == b || b == c || c == a {
			return
		}
		turn := linalg.cross(at(self, b) - at(self, a), at(self, c) - at(self, a))
		if turn <= 0.0 {
			append(&self.roof.triangles, [3]u32{a, b, c})
		}
		if turn >= 0.0 {
			append(&self.roof.triangles, [3]u32{a, c, b})
		}
	}

	// A corner of `surface_polygon`.
	@(private)
	Surface_Corner :: struct {
		point:    [2]f64, // The point, from the origin.
		rise:     f64, // How far up the roof it is.
		gradient: [2]f64, // How the surface rises there.
	}

	// Adds the convex polygon of `corners` to the face.
	@(private)
	surface_polygon :: proc(self: ^Surface, corners: []Surface_Corner) {
		if len(corners) < 3 {
			return
		}
		first := surface_vertex(self, corners[0].point, corners[0].rise, corners[0].gradient)
		previous := surface_vertex(self, corners[1].point, corners[1].rise, corners[1].gradient)
		for corner in corners[2:] {
			next := surface_vertex(self, corner.point, corner.rise, corner.gradient)
			surface_triangle(self, {first, previous, next})
			previous = next
		}
	}
}
