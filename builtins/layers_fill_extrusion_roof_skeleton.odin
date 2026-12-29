package mln_builtins

@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// Roofs over a polygon's straight skeleton. Hipped, mansard and quadruple
// saltbox roofs slope down to the eaves on every side. Gabled and gambrel
// roofs have ridges that run out to gables.
//
// The skeleton is of the polygon's corners. A vertex along a wall has no
// slopes of its own: it is a point of the eaves, or of the gable it is
// under.

when FEATURE_LAYER_FILL_EXTRUSION {
	// The most vertices of a polygon whose skeleton is worked out, which takes
	// time by the square of them at worst.
	@(private)
	MAX_VERTICES :: 1024

	// The least distance in tile units from the eaves to the top of a roof
	// that is worth its slopes.
	@(private = "file")
	MIN_RUN :: f64(1.0)

	// How far from the line between its neighbors a vertex may be, in tile
	// units, to be along a wall rather than at a corner: as far as whole tile
	// units put one.
	@(private = "file")
	ALONG_WALL :: f64(0.75)

	// A slope of a roof's profile: from `from` of the way in from the eaves to
	// the top, where it is `fraction` of the way up, rising by `slope` to the
	// next.
	@(private = "file")
	Slope :: struct {
		from:     f64,
		fraction: f64,
		slope:    f64,
	}

	// A point from the origin, and how far in from the eaves it is.
	@(private = "file")
	Depth_Point :: struct {
		point: [2]f64,
		level: f64,
	}

	// The profile of a roof of `shape` from the eaves in to the top. Borrowed:
	// static.
	@(private = "file", require_results)
	profile :: proc(shape: mln_style.Fill_Extrusion_Roof_Shape_Type) -> []Slope {
		@(static, rodata)
		straight := [?]Slope{{from = 0.0, slope = 1.0}}
		@(static, rodata)
		mansard := [?]Slope {
			{from = 0.0, slope = MANSARD_BREAK / MANSARD_INSET},
			{
				from = MANSARD_INSET,
				fraction = MANSARD_BREAK,
				slope = (f64(1.0) - MANSARD_BREAK) / (f64(1.0) - MANSARD_INSET),
			},
		}
		@(static, rodata)
		quadruple_saltbox := [?]Slope {
			{from = 0.0, slope = f64(1.0) / SALTBOX_INSET},
			{from = SALTBOX_INSET, fraction = 1.0, slope = 0.0},
		}
		@(static, rodata)
		gambrel := [?]Slope {
			{from = 0.0, slope = GAMBREL_BREAK / GAMBREL_INSET},
			{
				from = GAMBREL_INSET,
				fraction = GAMBREL_BREAK,
				slope = (f64(1.0) - GAMBREL_BREAK) / (f64(1.0) - GAMBREL_INSET),
			},
		}
		#partial switch shape {
		case .Mansard:
			return mansard[:]
		case .Quadruple_Saltbox:
			return quadruple_saltbox[:]
		case .Gambrel:
			return gambrel[:]
		}
		return straight[:]
	}

	// How far up a roof of the profile `slopes` it is `depth` of the way in
	// from the eaves.
	@(private = "file", require_results)
	fraction :: proc(slopes: []Slope, depth: f64) -> f64 {
		if len(slopes) == 0 {
			return depth
		}
		slope := slopes[0]
		#reverse for candidate in slopes {
			if candidate.from <= depth {
				slope = candidate
				break
			}
		}
		return slope.fraction + (depth - slope.from) * slope.slope
	}

	// Where the edge from `a` to `b`, `depth_a` and `depth_b` in from the
	// eaves, is `level` in. The same point for the edge given from
	// either end, so that the faces on either side of it share it.
	@(private = "file", require_results)
	level_crossing :: proc(a: [2]f64, depth_a: f64, b: [2]f64, depth_b: f64, level: f64) -> [2]f64 {
		low, depth_low, high, depth_high := b, depth_b, a, depth_a
		if a.x < b.x || (a.x == b.x && a.y <= b.y) {
			low, depth_low, high, depth_high = a, depth_a, b, depth_b
		}
		span := depth_high - depth_low
		if span == 0.0 {
			return glam.d_vec2_midpoint(low, high)
		}
		return low + (high - low) * support.clamp_nan((level - depth_low) / span, 0.0, 1.0)
	}

	// The part of `triangle`, whose corners each have how far in from the eaves
	// they are, that is between `from` and `to` in: a convex polygon, in `kept`.
	@(private = "file", require_results)
	band :: proc(triangle: ^[3]Depth_Point, from, to: f64, kept: ^[12]Depth_Point) -> []Depth_Point {
		// Keeps two points in `kept` for each of `points` at most.
		cut :: proc(points: []Depth_Point, level: f64, above: bool, kept: []Depth_Point) -> []Depth_Point {
			if len(points) == 0 {
				return nil
			}
			count := 0
			previous := points[len(points) - 1]
			for point in points {
				if (previous.level < level && point.level > level) || (previous.level > level && point.level < level) {
					at := level_crossing(previous.point, previous.level, point.point, point.level, level)
					kept[count] = {at, level}
					count += 1
				}
				inside := point.level >= level if above else point.level <= level
				if inside {
					kept[count] = point
					count += 1
				}
				previous = point
			}
			return kept[:count]
		}
		above: [6]Depth_Point = ---
		return cut(cut(triangle[:], from, true, above[:]), to, false, kept[:])
	}

	// Whether `p` is along a wall from `a` to `b`: between them, and no more
	// than `ALONG_WALL` from the line through them.
	@(private = "file", require_results)
	on_wall :: proc(p, a, b: [2]f64) -> bool {
		wall_ := b - a
		along, length_squared := linalg.dot(p - a, wall_), linalg.length2(wall_)
		return(
			along > 0.0 &&
			along < length_squared &&
			abs(linalg.cross(p - a, wall_)) <= ALONG_WALL * math.sqrt(length_squared) \
		)
	}

	// Makes `along` whether each point of `ring` is along a wall rather than
	// at a corner: a copy of the point before it, or on the wall between the
	// points on either side of it and its copies, and on the wall between the
	// corners on either side. If too few corners are left, only the copies are
	// along. The same points whichever the ring starts at.
	@(private = "file")
	mark_walls :: proc(ring: [][2]f64, along: ^[dynamic]bool) {
		// The nearest point around the ring from point `i`, `step` at a time,
		// that isn't a copy of it.
		beside :: proc(ring: [][2]f64, i, step: int) -> (point: [2]f64, ok: bool) {
			for n in 1 ..< len(ring) {
				p := ring[(i + n * step) % len(ring)]
				if p != ring[i] {
					return p, true
				}
			}
			return {}, false
		}

		is_copy :: proc(ring: [][2]f64, i: int) -> bool {
			return ring[i] == ring[(i + len(ring) - 1) % len(ring)]
		}
		only_copies :: proc(ring: [][2]f64, along: []bool) {
			for &is_along, i in along {
				is_along = is_copy(ring, i)
			}
		}

		count := len(ring)
		clear(along)
		resize(along, count)
		for i in 0 ..< count {
			before, has_before := beside(ring, i, count - 1)
			after, has_after := beside(ring, i, 1)
			between := has_before && has_after && on_wall(ring[i], before, after)
			along[i] = is_copy(ring, i) || between
		}
		// The points between two corners that aren't all on the wall from one to
		// the other, as those around a bend, are corners too, but for copies.
		first, ok := slice.linear_search(along[:], false)
		if !ok {
			only_copies(ring, along[:])
			return
		}
		from := first
		for {
			to := (from + 1) % count
			for along[to] {
				to = (to + 1) % count
			}
			// The points between the two, around the ring.
			all_on_wall := true
			for i := (from + 1) % count; i != to && i != from; i = (i + 1) % count {
				if !(ring[i] == ring[from] || on_wall(ring[i], ring[from], ring[to])) {
					all_on_wall = false
					break
				}
			}
			if !all_on_wall {
				for i := (from + 1) % count; i != to && i != from; i = (i + 1) % count {
					along[i] = is_copy(ring, i)
				}
			}
			from = to
			if from == first {
				break
			}
		}
		corners := 0
		for is_along in along {
			corners += int(!is_along)
		}
		if corners < 3 {
			only_copies(ring, along[:])
		}
	}

	// A corner of the polygon: a point of the rings that the skeleton is of.
	@(private = "file")
	Corner :: struct {
		// Which of the polygon's points it is.
		point:    int,
		// The corners before and after it around its ring.
		previous: int,
		next:     int,
		// The first of its ring's points, and how many the ring has.
		ring:     [2]int,
	}

	// Where `wall_next` is along a wall.
	@(private = "file")
	Wall_Iter :: struct {
		// The first of the ring's points, and how many the ring has.
		start:    int,
		ring_len: int,
		// The face's corner, counted from `start`.
		from:     int,
		forward:  bool,
		// How many points the wall has in all, and how many `wall_next` has given.
		count:    int,
		given:    int,
	}

	// The polygon's points along the wall of the face of corner `k` of
	// `corners`, from the start of the face's edge to its end: from the corner
	// to the next if the edge runs `forward` around the ring. `wall_next` gives
	// them in turn, and `count` is how many they are.
	@(private = "file", require_results)
	wall :: proc(corners: []Corner, k: int, forward: bool) -> Wall_Iter {
		corner := corners[k]
		start, len_ := corner.ring[0], corner.ring[1]
		return {
			start = start,
			ring_len = len_,
			from = corner.point - start,
			forward = forward,
			count = (corners[corner.next].point + len_ - corner.point - 1) % len_,
		}
	}

	// The next of the polygon's points along the wall.
	@(private = "file")
	wall_next :: proc(it: ^Wall_Iter) -> (at: int, ok: bool) {
		if it.given >= it.count {
			return 0, false
		}
		it.given += 1
		step := it.given if it.forward else it.count + 1 - it.given
		return it.start + (it.from + step) % it.ring_len, true
	}

	// A gable: the wall at the end of a ridge, which rises to the ridge where
	// a hipped roof slopes down to the wall.
	@(private = "file")
	Gable :: struct {
		// The face of the wall's edge, which the roof doesn't have.
		face:   int,
		// Where the ridge meets the wall, and how far in from the eaves the
		// roof is there.
		top:    [2]f64,
		depth:  f64,
		// How many of the points along the wall are before the top, from the
		// start of the face's edge.
		before: int,
	}

	// What a face of a skeleton has to do with a roof's gables.
	@(private = "file")
	Ends :: struct {
		// Whether the face is a gable's, which the roof doesn't have.
		gable:        bool,
		// The gables that the face runs out to: past the end of its edge and
		// before the start.
		past_end:     Maybe(int),
		before_start: Maybe(int),
	}

	// What building a roof over a skeleton keeps for the next.
	//
	// Make one with `scratch_default`, never with the zero value, and free it with
	// `scratch_destroy`.
	@(private)
	Scratch :: struct {
		// The corners of the rings that the skeleton is of, one ring after
		// another, and where each ring ends.
		ring_points:  [dynamic][2]f64, // Owned.
		ring_ends:    [dynamic]int, // Owned.
		corners:      [dynamic]Corner, // Owned.
		// Whether each point of a ring is along a wall.
		along:        [dynamic]bool, // Owned.
		gables:       [dynamic]Gable, // Owned.
		// What each face has to do with the gables.
		ends:         [dynamic]Ends, // Owned.
		// How far in from the eaves the roof is over each of the polygon's
		// points, and the gable whose top is between it and the next point of
		// its ring.
		depths:       [dynamic]f64, // Owned.
		tops:         [dynamic]Maybe(int), // Owned.
		// The faces' corners, one face after another, and where each face ends.
		face_corners: [dynamic]Depth_Point, // Owned.
		face_ends:    [dynamic]int, // Owned.
		solver:       Wavefront_Solver, // Owned.
		skeleton:     Skeleton_Out, // Owned.
	}

	// Empty lists, which grow in memory from `allocator`. Free it with
	// `scratch_destroy`.
	@(private, require_results)
	scratch_default :: proc(allocator := context.allocator) -> Scratch {
		return {
			ring_points = make([dynamic][2]f64, allocator),
			ring_ends = make([dynamic]int, allocator),
			corners = make([dynamic]Corner, allocator),
			along = make([dynamic]bool, allocator),
			gables = make([dynamic]Gable, allocator),
			ends = make([dynamic]Ends, allocator),
			depths = make([dynamic]f64, allocator),
			tops = make([dynamic]Maybe(int), allocator),
			face_corners = make([dynamic]Depth_Point, allocator),
			face_ends = make([dynamic]int, allocator),
			solver = wavefront_solver_default(allocator),
			skeleton = skeleton_out_default(allocator),
		}
	}

	@(private)
	scratch_destroy :: proc(self: ^Scratch) {
		delete(self.ring_points)
		delete(self.ring_ends)
		delete(self.corners)
		delete(self.along)
		delete(self.gables)
		delete(self.ends)
		delete(self.depths)
		delete(self.tops)
		delete(self.face_corners)
		delete(self.face_ends)
		wavefront_solver_destroy(&self.solver)
		skeleton_out_destroy(&self.skeleton)
		self^ = {}
	}

	// The first corners of `ring`, its points that aren't along a wall, as many
	// as `buf` holds, which the result borrows.
	@(private, require_results)
	scratch_corners :: proc(self: ^Scratch, ring: [][2]f64, buf: [][2]f64) -> [][2]f64 {
		mark_walls(ring, &self.along)
		count := 0
		for point, i in ring {
			if count == len(buf) {
				break
			}
			if !self.along[i] {
				buf[count] = point
				count += 1
			}
		}
		return buf[:count]
	}

	// Makes `self.ring_points` the corners of `footprint`'s rings, which end at
	// `self.ring_ends`, and `self.corners` what each of them is.
	@(private = "file")
	scratch_find_corners :: proc(self: ^Scratch, footprint: ^Footprint) {
		clear(&self.corners)
		clear(&self.ring_points)
		clear(&self.ring_ends)
		start := 0
		it := footprint_rings(footprint)
		for points in footprint_rings_next(&it) {
			mark_walls(points, &self.along)
			first := len(self.corners)
			for point, i in points {
				if self.along[i] {
					continue
				}
				at := len(self.corners)
				append(
					&self.corners,
					Corner{point = start + i, previous = max(at - 1, 0), next = at + 1, ring = {start, len(points)}},
				)
				append(&self.ring_points, point)
			}
			last := max(len(self.corners) - 1, 0)
			if first < len(self.corners) {
				self.corners[first].previous = last
			}
			if last < len(self.corners) && last >= first {
				self.corners[last].next = first
			}
			append(&self.ring_ends, len(self.ring_points))
			start += len(points)
		}
	}

	// Finds the gables of the roof over `skeleton`, and how far in from the
	// eaves the roof is over the points along them.
	//
	// A gable is at the end of a ridge: where a hipped roof has a
	// triangular face from the wall's edge up to the ridge's end, between
	// the two faces that meet along the ridge. Those faces run on to the
	// wall, along the ridge's line.
	@(private = "file")
	scratch_find_gables :: proc(self: ^Scratch, skeleton: ^Skeleton_Out, footprint: ^Footprint) {
		position :: proc(skeleton: ^Skeleton_Out, i: int) -> (position_: [2]f64, ok: bool) {
			if i < 0 || i >= len(skeleton.vertices) {
				return {}, false
			}
			return skeleton.vertices[i].xy, true
		}
		// The points along the wall are in under the gable, by how far
		// along they are from its foot to its top.
		under :: proc(depth: f64, point, foot, top: [2]f64) -> f64 {
			along := linalg.dot(point - foot, top - foot) / linalg.length2(top - foot)
			return depth * support.clamp_nan(along, 0.0, 1.0)
		}

		for edge, k in skeleton.face_edges {
			vertices := skeleton_out_face_vertices(skeleton, k)
			if len(vertices) != 3 {
				continue
			}
			end, apex, start := vertices[0], vertices[1], vertices[2]
			forward := edge.start == k
			corner := self.corners[k]
			before, after := corner.next, corner.previous
			if forward {
				before, after = corner.previous, corner.next
			}
			if before >= len(skeleton.face_edges) || after >= len(skeleton.face_edges) {
				continue
			}
			face_before := skeleton_out_face_vertices(skeleton, before)
			face_after := skeleton_out_face_vertices(skeleton, after)
			// The ridge is the one arc from the apex beside the triangle's
			// own, between the faces on either side.
			count_after := len(face_after)
			if len(face_before) < 4 || count_after < 4 {
				continue
			}
			from, up, ridge := face_before[0], face_before[1], face_before[2]
			ridge_back := face_after[count_after - 3]
			down, to := face_after[count_after - 2], face_after[count_after - 1]
			if from != start || up != apex || down != apex || to != end || ridge != ridge_back {
				continue
			}
			a := position(skeleton, start) or_continue
			b := position(skeleton, end) or_continue
			apex_at := position(skeleton, apex) or_continue
			ridge_at := position(skeleton, ridge) or_continue
			wall_before := position(skeleton, skeleton.face_edges[before].start) or_continue
			// Where the ridge's line meets the wall, past the apex.
			along_ridge, across_wall := apex_at - ridge_at, b - a
			turn := linalg.cross(along_ridge, across_wall)
			past := linalg.cross(a - apex_at, across_wall) / turn
			across := linalg.cross(a - apex_at, along_ridge) / turn
			if !(past >= 0.0 && across > 0.0 && across < 1.0) {
				continue
			}
			top := a + across_wall * across
			if top == a || top == b {
				continue
			}
			// The faces on either side are as far in there as each other:
			// the ridge's line is as far from one's edge as from the
			// other's.
			side := glam.d_vec2_try_normalize(a - wall_before) or_continue
			depth := abs(linalg.cross(top - a, side))
			if !(support.is_finite(depth) && depth > 0.0) {
				continue
			}

			before_top := 0
			points := wall(self.corners[:], k, forward)
			wall_points := points.count
			for i in 0 ..< wall_points {
				at := wall_next(&points) or_break
				point := footprint.points[at]
				first_half := linalg.dot(point - a, across_wall) < linalg.dot(top - a, across_wall) && before_top == i
				before_top += int(first_half)
				self.depths[at] = under(depth, point, a if first_half else b, top)
			}
			// The top comes after as many of the wall's points around the
			// ring as are before it that way.
			steps := before_top if forward else wall_points - before_top
			ring_start, ring_len := corner.ring[0], corner.ring[1]
			self.tops[ring_start + (corner.point - ring_start + steps) % ring_len] = len(self.gables)

			self.ends[k].gable = true
			self.ends[before].past_end = len(self.gables)
			self.ends[after].before_start = len(self.gables)
			append(&self.gables, Gable{face = k, top = top, depth = depth, before = before_top})
		}
	}

	// Makes `self.face_corners` the corners of each face of `skeleton`
	// that the roof has, with how far in from the eaves each is, and
	// returns how far in the farthest is. `ok` is false if a face names a vertex or a face
	// that `skeleton` doesn't have.
	@(private = "file", require_results)
	scratch_find_faces :: proc(
		self: ^Scratch,
		skeleton: ^Skeleton_Out,
		footprint: ^Footprint,
	) -> (
		run: f64,
		ok: bool,
	) {
		clear(&self.face_corners)
		clear(&self.face_ends)
		for edge, k in skeleton.face_edges {
			ends := self.ends[k]
			if ends.gable {
				append(&self.face_ends, len(self.face_corners))
				continue
			}
			vertices := skeleton_out_face_vertices(skeleton, k)
			last := max(len(vertices) - 1, 0)
			for vertex, i in vertices {
				// A gable's top in place of the apex of its face, with the
				// points along its wall on this face's side of the top.
				gable: Gable
				is_top, first_half: bool
				if past_end, past := ends.past_end.?; past && i == 1 {
					gable, is_top, first_half = self.gables[past_end], true, true
				} else if before_start, before := ends.before_start.?; before && i + 1 == last {
					gable, is_top, first_half = self.gables[before_start], true, false
				}
				if !is_top {
					if vertex < 0 || vertex >= len(skeleton.vertices) {
						return 0, false
					}
					corner := skeleton.vertices[vertex]
					append(&self.face_corners, Depth_Point{corner.xy, corner.z})
					continue
				}
				if gable.face >= len(skeleton.face_edges) {
					return 0, false
				}
				if !first_half {
					append(&self.face_corners, Depth_Point{gable.top, gable.depth})
				}
				along := wall(self.corners[:], gable.face, skeleton.face_edges[gable.face].start == gable.face)
				for n in 0 ..< along.count {
					at := wall_next(&along) or_break
					if first_half == (n < gable.before) {
						append(&self.face_corners, Depth_Point{footprint.points[at], self.depths[at]})
					}
				}
				if first_half {
					append(&self.face_corners, Depth_Point{gable.top, gable.depth})
				}
			}
			// The points along the face's own wall, which are at the eaves.
			own := wall(self.corners[:], k, edge.start == k)
			for at in wall_next(&own) {
				append(&self.face_corners, Depth_Point{footprint.points[at], 0.0})
			}
			append(&self.face_ends, len(self.face_corners))
		}
		farthest := 0.0
		for corner in self.face_corners {
			farthest = support.max_num(farthest, corner.level)
		}
		return farthest, true
	}

	// Builds the roof of `skeleton_build` into `surface`, and returns whether
	// there is one. `self` may be the scratch of `work`, which the faces are
	// triangulated in too.
	@(private = "file", require_results)
	scratch_build :: proc(
		self: ^Scratch,
		footprint: ^Footprint,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		surface: ^Surface,
		work: ^Work,
		tessellator: ^Tessellator,
	) -> bool {
		if len(footprint.points) > MAX_VERTICES {
			return false
		}
		scratch_find_corners(self, footprint)
		skeleton := &self.skeleton
		wavefront_solver_build(&self.solver, self.ring_points[:], self.ring_ends[:], skeleton) or_return
		if len(skeleton.face_edges) != len(self.corners) || len(skeleton.vertices) < len(self.corners) {
			return false
		}

		clear(&self.gables)
		clear(&self.ends)
		resize(&self.ends, len(skeleton.face_edges))
		clear(&self.depths)
		resize(&self.depths, len(footprint.points))
		clear(&self.tops)
		resize(&self.tops, len(footprint.points))
		// A gable is a wall over an edge of a ring, which a ring that isn't
		// closed doesn't have all of.
		closed := true
		it := footprint_rings(footprint)
		for ring in footprint.polygon {
			points := footprint_rings_next(&it) or_break
			if len(ring) <= len(points) {
				closed = false
				break
			}
		}
		if closed && (shape == .Gabled || shape == .Gambrel) {
			scratch_find_gables(self, skeleton, footprint)
		}
		// How far in from the eaves the roof's top is.
		run := scratch_find_faces(self, skeleton, footprint) or_return
		if !support.is_finite(run) || run < MIN_RUN {
			return false
		}
		slopes := profile(shape)

		// A face is what one edge's slope covers: how far in a point of it
		// is, is how far it is from the edge.
		corners := make([dynamic]Depth_Point, 0, 8, context.temp_allocator)
		start := 0
		for edge, k in skeleton.face_edges {
			end := self.face_ends[k]
			clear(&corners)
			for corner in self.face_corners[start:end] {
				append(&corners, Depth_Point{corner.point, corner.level / run})
			}
			start = end
			if edge.start >= len(skeleton.vertices) || edge.end >= len(skeleton.vertices) {
				return false
			}
			foot := skeleton.vertices[edge.start].xy
			along := glam.d_vec2_try_normalize(skeleton.vertices[edge.end].xy - foot) or_continue
			if len(corners) < 3 {
				continue
			}
			// Into the face from its edge, which the face's farthest vertex
			// is on the side of.
			inward := glam.d_vec2_perp(along)
			farthest := 0.0
			for corner in corners {
				d := linalg.dot(corner.point - foot, inward)
				if abs(d) > abs(farthest) {
					farthest = d
				}
			}
			if farthest < 0.0 {
				inward = -inward
			}

			clear(&work.tessellated)
			for corner in corners {
				append(&work.tessellated, corner.point)
			}
			work_triangulate(work, {len(corners)}, tessellator)
			if len(slopes) == 1 {
				// Without the cuts between slopes, a face's vertices are its
				// corners.
				slope := slopes[0]
				gradient := inward * (slope.slope / run)
				first := u32(len(surface.roof.vertices))
				for corner in corners {
					rise := slope.fraction + (corner.level - slope.from) * slope.slope
					surface_push_vertex(surface, corner.point, rise, gradient)
				}
				for triangle in work.triangles {
					surface_triangle_indices(surface, triangle + first)
				}
				continue
			}
			for slope, i in slopes {
				level := slopes[i + 1].from if i + 1 < len(slopes) else math.INF_F64
				gradient := inward * (slope.slope / run)
				clear(surface.face) // A face has vertices of its own.
				for triangle in work.triangles {
					points := [3]Depth_Point{corners[triangle[0]], corners[triangle[1]], corners[triangle[2]]}
					banded: [12]Depth_Point = ---
					polygon: [12]Surface_Corner = ---
					piece := band(&points, slope.from, level, &banded)
					for point, corner in piece {
						rise := slope.fraction + (point.level - slope.from) * slope.slope
						polygon[corner] = {point.point, rise, gradient}
					}
					surface_polygon(surface, polygon[:len(piece)])
				}
			}
		}
		scratch_raise_walls(self, footprint, slopes, run, surface)
		surface.roof.run = run * SALTBOX_INSET if shape == .Quadruple_Saltbox else run
		return true
	}

	// Makes the outline of `surface`'s roof the rings of `footprint`, whose
	// walls rise to the eaves but for those under a gable, which rise to
	// the roof: with a vertex at the gable's top, and wherever a slope of
	// `slopes` ends on the way to it.
	@(private = "file")
	scratch_raise_walls :: proc(self: ^Scratch, footprint: ^Footprint, slopes: []Slope, run: f64, surface: ^Surface) {
		rise :: proc(slopes: []Slope, depth: f64) -> f32 {
			return f32(support.clamp_nan(fraction(slopes, depth), 0.0, 1.0))
		}
		// Adds a stop of the wall's top at `at`, `rise_` up, on the way to the
		// ring's vertex `next`, which rises to `next_rise`.
		stop :: proc(
			vertices: ^mln_style.Geometry_Coordinates,
			rises: ^[dynamic]f32,
			at: [2]i16,
			rise_: f32,
			next: [2]i16,
			next_rise: f32,
		) {
			is_last := vertices[len(vertices) - 1] == at && rises[len(rises) - 1] == rise_
			is_next := at == next && rise_ == next_rise
			if !is_last && !is_next {
				append(vertices, at)
				append(rises, rise_)
			}
		}

		origin := footprint.origin
		roof := surface.roof
		rings_resize(&roof.outline, len(footprint.polygon))
		start := 0
		for &vertices, ring_index in roof.outline {
			ring := footprint.polygon[ring_index]
			if ring_index >= len(footprint.ring_ends) {
				break
			}
			end := footprint.ring_ends[ring_index]
			clear(&vertices)
			count := end - start
			for vertex, i in ring {
				if count <= 0 {
					append(&vertices, vertex)
					append(&roof.rises, 0.0)
					continue
				}
				at := start + i % count
				here := Depth_Point{footprint.points[at], self.depths[at] / run}
				append(&vertices, vertex)
				append(&roof.rises, rise(slopes, here.level))
				if i + 1 >= len(ring) {
					continue
				}
				next_vertex := ring[i + 1]
				next_at := start + (i + 1) % count
				next := Depth_Point{footprint.points[next_at], self.depths[next_at] / run}
				next_rise := rise(slopes, next.level)

				// The wall's top from this vertex to the next, by way of
				// the gable's.
				ways: [2]Depth_Point
				way_count := 0
				if index, has_top := self.tops[at].?; has_top {
					gable := self.gables[index]
					ways[0] = {gable.top, gable.depth / run}
					way_count = 1
				}
				ways[way_count] = next
				way_count += 1
				from := here
				for to, way in ways[:way_count] {
					rising := to.level > from.level
					// The first of the slopes is the eaves', where no slope ends.
					for n in 1 ..< len(slopes) {
						level := slopes[n if rising else len(slopes) - n].from
						if !(support.min_num(from.level, to.level) < level &&
							   level < support.max_num(from.level, to.level)) {
							continue
						}
						point := level_crossing(from.point, from.level, to.point, to.level, level)
						stop(&vertices, &roof.rises, snap(point, origin), rise(slopes, level), next_vertex, next_rise)
					}
					if way + 1 < way_count {
						stop(
							&vertices,
							&roof.rises,
							snap(to.point, origin),
							rise(slopes, to.level),
							next_vertex,
							next_rise,
						)
					}
					from = to
				}
			}
			start = end
		}
	}

	// Builds the roof of `shape` over `footprint`'s straight skeleton into
	// `surface`. `false` for a polygon without one, such as one that crosses
	// itself, and for one too narrow or with too many vertices.
	@(private, require_results)
	skeleton_build :: proc(
		footprint: ^Footprint,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		surface: ^Surface,
		work: ^Work,
		tessellator: ^Tessellator,
	) -> bool {
		// The scratch is the work's, which the faces are triangulated in too.
		return scratch_build(&work.skeleton, footprint, shape, surface, work, tessellator)
	}
}
