package mln_builtins

@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion

// The roofs laid out over a frame: each is the lowest of a few planes
// over the frame's rectangle, cut by the polygon's outline.

when FEATURE_LAYER_FILL_EXTRUSION {
	// How far up a half-hipped roof its gable ends rise before they hip.
	@(private = "file")
	HALF_HIP :: f64(0.5)

	// How far in from the eaves a gambrel's slope breaks, in half-widths, and
	// how far up the roof: with the roof as high as its half-width, the lower
	// slope is 60° and the upper 30°.
	@(private)
	GAMBREL_INSET :: f64(0.366)
	@(private)
	GAMBREL_BREAK :: f64(0.634)

	// The same of a mansard, in half-spans: a steeper lower slope under a
	// shallower top.
	@(private)
	MANSARD_INSET :: f64(0.3)
	@(private)
	MANSARD_BREAK :: f64(0.75)

	// Where a saltbox's ridge is, in half-widths from the middle toward the
	// short slope.
	@(private = "file")
	SALTBOX_RIDGE :: f64(1.0) / f64(3.0)

	// The sloped part of a flat-topped saltbox, as a fraction of the half-span.
	@(private)
	SALTBOX_INSET :: f64(0.5)

	// The planes a round roof's vault is made of.
	@(private = "file")
	ROUND_PLANES :: 12

	// How close to a line a point is on it, in fractions of the roof's height.
	@(private = "file")
	ON_LINE :: f64(1e-9)

	// A plane of a roof: how far up the roof it is at a point, `at` at the
	// origin and rising by `gradient` per unit.
	@(private = "file")
	Plane :: struct {
		at:       f64,
		gradient: [2]f64,
	}

	@(private = "file", require_results)
	plane_fraction :: proc(self: ^Plane, point: [2]f64) -> f64 {
		return self.at + linalg.dot(self.gradient, point)
	}

	// The lines where the profile bends, from the eaves toward the apex:
	//
	//     it := plane_rings(plane, profile)
	//     for line in plane_rings_next(&it) {..}
	@(private = "file")
	Plane_Rings_Iter :: struct {
		plane: Plane,
		steps: []Radial_Step, // Borrowed: the profile's steps from the one before the next ring, valid while it lives.
	}

	@(private = "file", require_results)
	plane_rings :: proc(self: Plane, profile: []Radial_Step) -> Plane_Rings_Iter {
		return {plane = self, steps = profile}
	}

	@(private = "file")
	plane_rings_next :: proc(it: ^Plane_Rings_Iter) -> (line: Face_Edge, ok: bool) {
		if len(it.steps) < 3 {
			return {}, false
		}
		it.steps = it.steps[1:]
		return {it.plane.gradient, it.steps[0].inset - it.plane.at}, true
	}

	// The two planes that fall by `slope` per unit either way along `axis`
	// from a ridge `rise` above where they are `extent` from it.
	@(private = "file", require_results)
	falling :: proc(axis: [2]f64, extent, slope, rise: f64) -> [2]Plane {
		at := rise + slope * extent
		return {{at = at, gradient = -axis * slope}, {at = at, gradient = axis * slope}}
	}

	// The planes of a roof of `shape` in a frame whose half sides are `half_u`
	// along the ridge and `half_v` across it, from its center, with x along the
	// ridge and y the way the main slope faces. Returns memory from `allocator`.
	@(private = "file", require_results)
	shape_planes :: proc(
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		half_u, half_v: f64,
		allocator := context.allocator,
	) -> []Plane {
		extend :: proc(planes: ^[dynamic]Plane, pair: [2]Plane) {
			append(planes, pair[0], pair[1])
		}
		along, across := [2]f64{1, 0}, [2]f64{0, 1}
		span := support.min_num(half_u, half_v)
		planes := make([dynamic]Plane, 0, ROUND_PLANES, allocator)
		switch shape {
		case .Flat:
		// From the top over the back wall down to the wall it faces.
		case .Skillion:
			append(&planes, Plane{at = 0.5, gradient = across * (-0.5 / half_v)})
		case .Gabled:
			extend(&planes, falling(across, half_v, 1.0 / half_v, 0.0))
		// The same pitch on every side.
		case .Hipped:
			extend(&planes, falling(across, half_v, 1.0 / span, 0.0))
			extend(&planes, falling(along, half_u, 1.0 / span, 0.0))
		// On a radial roof these planes measure inset from the frame.
		// The profile gives the actual height at that inset.
		case .Pyramidal, .Dome, .Cone, .Onion:
			extend(&planes, falling(across, half_v, 1.0 / half_v, 0.0))
			extend(&planes, falling(along, half_u, 1.0 / half_u, 0.0))
		// The hips rise from partway up the gables at the main slopes'
		// pitch. A frame too short for them to reach the ridge is as high
		// as they get.
		case .Half_Hipped:
			top := support.min_num(HALF_HIP + half_u / half_v, 1.0)
			extend(&planes, falling(across, half_v, 1.0 / half_v, 0.0))
			extend(&planes, falling(along, half_u, 1.0 / half_v, HALF_HIP))
			for &plane in planes {
				plane = {
					at       = plane.at / top,
					gradient = plane.gradient / top,
				}
			}
		case .Side_Hipped, .Side_Half_Hipped:
			extend(&planes, falling(across, half_v, 1.0 / half_v, 0.0))
			rise := HALF_HIP if shape == .Side_Half_Hipped else 0.0
			// Keep the ridge at least halfway across a short frame.
			slope := support.max_num(1.0 / half_v, (1.0 - rise) / half_u)
			append(&planes, Plane{at = rise + slope * half_u, gradient = -along * slope})
		case .Gambrel:
			inset := GAMBREL_INSET * half_v
			extend(&planes, falling(across, half_v, GAMBREL_BREAK / inset, 0.0))
			extend(&planes, falling(across, half_v - inset, (1.0 - GAMBREL_BREAK) / (half_v - inset), GAMBREL_BREAK))
		case .Mansard:
			inset := MANSARD_INSET * span
			lower, upper := MANSARD_BREAK / inset, (1.0 - MANSARD_BREAK) / (span - inset)
			extend(&planes, falling(across, half_v, lower, 0.0))
			extend(&planes, falling(across, half_v - inset, upper, MANSARD_BREAK))
			extend(&planes, falling(along, half_u, lower, 0.0))
			extend(&planes, falling(along, half_u - inset, upper, MANSARD_BREAK))
		// The long slope faces the roof's direction.
		case .Saltbox:
			ridge := -SALTBOX_RIDGE * half_v
			append(&planes, Plane{at = half_v / (half_v - ridge), gradient = across * (-1.0 / (half_v - ridge))})
			append(&planes, Plane{at = half_v / (half_v + ridge), gradient = across * (1.0 / (half_v + ridge))})
		case .Double_Saltbox, .Quadruple_Saltbox:
			run := half_v if shape == .Double_Saltbox else span
			slope := 1.0 / (SALTBOX_INSET * run)
			extend(&planes, falling(across, half_v, slope, 0.0))
			if shape == .Quadruple_Saltbox {
				extend(&planes, falling(along, half_u, slope, 0.0))
			}
			append(&planes, Plane{at = 1.0})
		// The chords of half an ellipse over the width.
		case .Round:
			for i in 0 ..< ROUND_PLANES {
				from_sin, from_cos := support.sin_cos(math.PI * f64(i) / f64(ROUND_PLANES))
				to_sin, to_cos := support.sin_cos(math.PI * f64(i + 1) / f64(ROUND_PLANES))
				slope := (to_sin - from_sin) / (half_v * (to_cos - from_cos))
				append(&planes, Plane{at = from_sin - slope * half_v * from_cos, gradient = across * slope})
			}
		}
		return planes[:]
	}

	// The line `normal · p = offset`.
	@(private = "file")
	Face_Edge :: struct {
		normal: [2]f64,
		offset: f64,
	}

	// A face of a roof of planes: the part of the frame where one plane is the
	// lowest, which is convex.
	@(private = "file")
	Face :: struct {
		plane: Plane,
		// The lines the face ends at, each where another plane is as low: the
		// face is where `normal · p <= offset` for each.
		edges: [dynamic]Face_Edge, // Owned.
	}

	@(private = "file")
	face_destroy :: proc(self: ^Face) {
		delete(self.edges)
		self^ = {}
	}

	// A roof of planes over a frame.
	@(private = "file")
	Planes :: struct {
		planes:  []Plane, // Owned, from the allocator of `faces`.
		faces:   [dynamic]Face, // Owned.
		// The profile of a roof whose planes measure how far in from the frame
		// a point is; nil if they measure its height.
		profile: []Radial_Step, // Owned, from the allocator of `faces`.
	}

	// The roof of `shape` over `frame`, worked out in `pieces`. Returns memory
	// from `allocator`; free it with `planes_destroy`.
	@(private = "file", require_results)
	planes_make :: proc(
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		frame: ^Frame,
		pieces: ^[2]Piece,
		allocator := context.allocator,
	) -> Planes {
		// From the frame's axes to the polygon's.
		planes := shape_planes(shape, frame.half_u, frame.half_v, allocator)
		for &plane in planes {
			gradient := frame.u * plane.gradient.x + frame.v * plane.gradient.y
			plane = {
				at       = plane.at - linalg.dot(gradient, frame.center),
				gradient = gradient,
			}
		}
		// A little more than the frame, so that the polygon's vertices on
		// its sides are inside.
		around := frame_corners(frame, 1.0)
		faces := make([dynamic]Face, 0, len(planes), allocator)
		each_plane: for plane, k in planes {
			// Where each other plane is as low as this one: `normal · p = offset`.
			region := around[:]
			cuts := 0
			for other, j in planes {
				if j == k {
					continue
				}
				normal, offset := plane.gradient - other.gradient, other.at - plane.at
				if normal == {} {
					// A plane as low all over, which the first of the
					// two is the face of, or lower.
					if offset < 0.0 || (offset == 0.0 && j < k) {
						continue each_plane
					}
					continue
				}
				region = roof_clip(region, normal, offset, &pieces[cuts % 2])
				cuts += 1
			}
			if len(region) < 3 {
				continue
			}
			// The lines the face has a side on: the others pass it by.
			edges_ := make([dynamic]Face_Edge, 0, 4, allocator)
			for other, j in planes {
				if j == k {
					continue
				}
				normal, offset := plane.gradient - other.gradient, other.at - plane.at
				if normal == {} {
					continue
				}
				for p, i in region {
					next := region[(i + 1) % len(region)]
					if abs(linalg.dot(normal, p) - offset) <= ON_LINE &&
					   abs(linalg.dot(normal, next) - offset) <= ON_LINE {
						append(&edges_, Face_Edge{normal, offset})
						break
					}
				}
			}
			append(&faces, Face{plane = plane, edges = edges_})
		}
		profile: []Radial_Step
		if shape == .Cone || shape == .Dome || shape == .Onion {
			profile = radial_profile(shape, allocator)
		}
		return {planes = planes, faces = faces, profile = profile}
	}

	@(private = "file")
	planes_destroy :: proc(self: ^Planes) {
		delete(self.planes, self.faces.allocator)
		delete(self.profile, self.faces.allocator)
		support.destroy_list(&self.faces, face_destroy)
		self^ = {}
	}

	// How far up the roof it is at `point`.
	@(private = "file", require_results)
	planes_fraction :: proc(self: ^Planes, point: [2]f64) -> f64 {
		lowest := math.INF_F64
		for &plane in self.planes {
			lowest = support.min_num(lowest, plane_fraction(&plane, point))
		}
		depth := support.clamp_nan(lowest, 0.0, 1.0)
		if self.profile == nil {
			return depth
		}
		fraction, _ := radial_sample(self.profile, depth)
		return fraction
	}

	// Adds to `stops` the points between `a` and `b` where the roof over
	// the edge from one to the other bends at a face boundary or profile ring.
	@(private = "file")
	planes_bends :: proc(self: ^Planes, a, b: [2]f64, stops: ^[dynamic][2]f64) {
		for face in self.faces {
			// The part of the edge in the face, and the lines it ends at.
			from, to := 0.0, 1.0
			enters, leaves: Maybe(Face_Edge)
			for edge in face.edges {
				normal, offset := edge.normal, edge.offset
				at_a, at_b := linalg.dot(normal, a) - offset, linalg.dot(normal, b) - offset
				if at_a <= 0.0 && at_b <= 0.0 {
					continue
				}
				if at_a >= 0.0 && at_b >= 0.0 {
					to = -1.0
					break
				}
				t := at_a / (at_a - at_b)
				if at_a > 0.0 && t > from {
					from, enters = t, edge
				} else if at_a < 0.0 && t < to {
					to, leaves = t, edge
				}
			}
			if from < to {
				if edge, ok := enters.?; ok {
					append(stops, crossing(a, b, edge.normal, edge.offset))
				}
				if edge, ok := leaves.?; ok {
					append(stops, crossing(a, b, edge.normal, edge.offset))
				}
				rings := plane_rings(face.plane, self.profile)
				for ring in plane_rings_next(&rings) {
					at_a, at_b := linalg.dot(ring.normal, a) - ring.offset, linalg.dot(ring.normal, b) - ring.offset
					if at_a == at_b {
						continue
					}
					if t := at_a / (at_a - at_b); from < t && t < to {
						append(stops, crossing(a, b, ring.normal, ring.offset))
					}
				}
			}
		}
	}

	// The horizontal distance over which the roof rises to its top.
	@(private = "file", require_results)
	run :: proc(shape: mln_style.Fill_Extrusion_Roof_Shape_Type, frame: ^Frame) -> f64 {
		#partial switch shape {
		case .Skillion:
			return 2.0 * frame.half_v
		case .Gabled, .Half_Hipped, .Side_Hipped, .Side_Half_Hipped, .Gambrel, .Saltbox, .Round:
			return frame.half_v
		case .Double_Saltbox:
			return SALTBOX_INSET * frame.half_v
		case .Quadruple_Saltbox:
			return SALTBOX_INSET * frame_half_span(frame)
		}
		return frame_half_span(frame)
	}

	// Makes `corners` those of `piece`, a part of a face whose height is
	// `plane`'s.
	@(private = "file")
	plane_corners :: proc(
		corners: ^[dynamic]Surface_Corner,
		piece: [][2]f64,
		plane: ^Plane,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		frame: ^Frame,
	) {
		clear(corners)
		for p in piece {
			gradient := plane.gradient
			// Light the vault with the ellipse's tangent on both sides of each
			// join. At the vertical eaves use the first chord.
			if shape == .Round {
				y := linalg.dot(p - frame.center, frame.v) / frame.half_v
				z := support.max_num(
					math.sqrt(support.max_num(1.0 - y * y, 0.0)),
					support.tan(f64(math.PI) / f64(2 * ROUND_PLANES)),
				)
				gradient = frame.v * (-y / (frame.half_v * z))
			}
			append(corners, Surface_Corner{p, plane_fraction(plane, p), gradient})
		}
	}

	// Makes `corners` those of `piece`, a part of a face where `plane` measures
	// how far in from the frame it is, and `profile` gives its height there.
	@(private = "file")
	profile_corners :: proc(
		corners: ^[dynamic]Surface_Corner,
		piece: [][2]f64,
		plane: ^Plane,
		profile: []Radial_Step,
		frame: ^Frame,
	) {
		clear(corners)
		for p in piece {
			depth := plane_fraction(plane, p)
			height, slope := radial_sample(profile, depth)
			// Interpolate the gradients of the two corner spokes across this
			// side of the shrinking rectangle.
			gradient := plane.gradient
			if depth < 1.0 - ON_LINE {
				d := frame.center - p
				u, v := frame.u / frame.half_u, frame.v / frame.half_v
				gradient = (u * linalg.dot(d, u) + v * linalg.dot(d, v)) / (2.0 * (1.0 - depth))
			}
			append(corners, Surface_Corner{p, height, gradient * slope})
		}
	}

	// Builds the roof of `shape` over `footprint`, laid out over its frame,
	// oriented by `direction`, into `surface`. `known` is that frame if the
	// caller has it. `false` for a polygon without a frame.
	@(private, require_results)
	planes_build :: proc(
		footprint: ^Footprint,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		direction: Direction,
		known: Maybe(Frame),
		surface: ^Surface,
		work: ^Work,
		tessellator: ^Tessellator,
	) -> bool {
		frame_, is_known := known.?
		if !is_known {
			frame_ = frame_of(footprint_outer(footprint), direction, &work.hull, &work.sorted) or_return
		}
		planes := planes_make(shape, &frame_, &work.pieces, context.temp_allocator)
		defer planes_destroy(&planes)
		if len(planes.faces) == 0 {
			return false
		}

		// Each triangle of the polygon, cut into the faces it lies in.
		clear(&work.tessellated)
		append(&work.tessellated, ..footprint.points[:])
		work_triangulate(work, footprint.ring_ends, tessellator)
		corners := make([dynamic]Surface_Corner, 0, 8, context.temp_allocator)
		for &face in planes.faces {
			clear(surface.face) // A face has vertices of its own.
			for triangle in work.triangles {
				points := [3][2]f64 {
					footprint.points[triangle[0]],
					footprint.points[triangle[1]],
					footprint.points[triangle[2]],
				}
				piece := points[:]
				cuts := 0
				for edge in face.edges {
					piece = roof_clip(piece, edge.normal, edge.offset, &work.pieces[cuts % 2])
					cuts += 1
				}
				if len(piece) == 0 {
					continue
				}
				if planes.profile == nil {
					plane_corners(&corners, piece, &face.plane, shape, &frame_)
					surface_polygon(surface, corners[:])
					continue
				}
				// Clip to the side once, then split only at rings this piece
				// crosses.
				rings := plane_rings(face.plane, planes.profile)
				for ring in plane_rings_next(&rings) {
					inside, outside := true, true
					for p in piece {
						at := linalg.dot(ring.normal, p)
						inside &&= at >= ring.offset
						outside &&= at <= ring.offset
					}
					if inside {
						continue
					}
					if outside {
						break
					}
					banded := roof_clip(piece, ring.normal, ring.offset, &work.banded)
					profile_corners(&corners, banded, &face.plane, planes.profile, &frame_)
					surface_polygon(surface, corners[:])
					piece = roof_clip(piece, -ring.normal, -ring.offset, &work.pieces[cuts % 2])
					cuts += 1
				}
				profile_corners(&corners, piece, &face.plane, planes.profile, &frame_)
				surface_polygon(surface, corners[:])
			}
		}

		// The walls rise to the roof, with a vertex wherever it bends over them:
		// also where a bend is at the same whole tile unit as the vertex before
		// it, higher up, as the surface is there.
		roof := surface.roof
		rings_resize(&roof.outline, len(footprint.polygon))
		for &vertices, ring_index in roof.outline {
			ring := footprint.polygon[ring_index]
			clear(&vertices)
			for vertex, i in ring {
				a := local(vertex, footprint.origin)
				append(&vertices, vertex)
				append(&roof.rises, f32(planes_fraction(&planes, a)))
				if i + 1 >= len(ring) {
					continue
				}
				next := ring[i + 1]
				b := local(next, footprint.origin)
				next_rise := f32(planes_fraction(&planes, b))
				clear(&work.stops)
				planes_bends(&planes, a, b, &work.stops)
				support.sort_unstable_by_cmp_with_data(
					work.stops[:],
					proc(p, q: [2]f64, data: rawptr) -> slice.Ordering {
						a := (^[2]f64)(data)^
						return support.total_cmp(linalg.length2(p - a), linalg.length2(q - a))
					},
					&a,
				)
				for stop in work.stops {
					at, rise := snap(stop, footprint.origin), f32(planes_fraction(&planes, stop))
					is_last := vertices[len(vertices) - 1] == at && roof.rises[len(roof.rises) - 1] == rise
					is_next := at == next && rise == next_rise
					if !is_last && !is_next {
						append(&vertices, at)
						append(&roof.rises, rise)
					}
				}
			}
		}
		// The roof's top is the highest it gets over the polygon, which the
		// outline may cut below the frame's: with the same slopes, over a
		// shorter run.
		top := f32(0.0)
		for vertex in roof.vertices {
			top = support.max_num(top, vertex.fraction)
		}
		if top <= 0.0 {
			return false
		}
		if top < 1.0 {
			for &vertex in roof.vertices {
				vertex.fraction = support.min_num(vertex.fraction / top, 1.0)
				vertex.gradient /= top
			}
			for &rise in roof.rises {
				rise = support.min_num(rise / top, 1.0)
			}
		}
		roof.run = run(shape, &frame_) * f64(top)
		return true
	}
}
