package mln_builtins

@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// Roofs that rise radially from each edge of the polygon to a common apex.

when FEATURE_LAYER_FILL_EXTRUSION {
	// How far inside every edge's line the top has to be, in tile units, for
	// each edge to have a side of the roof.
	@(private = "file")
	MIN_MARGIN :: f64(1e-3)

	// The steps a dome's side rises in, from the eaves to the top.
	@(private = "file")
	DOME_STEPS :: 8

	// The edges of a ring, each as its start, its end and the unit vector into
	// the ring from it.
	@(private = "file")
	Edges :: [dynamic]Edges_Edge

	// An edge of `Edges`.
	@(private = "file")
	Edges_Edge :: struct {
		start:  [2]f64,
		end:    [2]f64,
		inward: [2]f64, // The unit vector into the ring from it.
	}

	// The edges of `ring` with a length, for a ring wound either way. Returns
	// memory from `allocator`.
	@(private = "file", require_results)
	edges :: proc(ring: [][2]f64, allocator := context.allocator) -> Edges {
		area := 0.0
		for point, i in ring {
			area += linalg.cross(point, ring[(i + 1) % len(ring)])
		}
		side := 1.0 if area >= 0.0 else -1.0
		edges_ := make(Edges, 0, len(ring), allocator)
		for a, i in ring {
			b := ring[(i + 1) % len(ring)]
			along := glam.d_vec2_try_normalize(b - a) or_continue
			append(&edges_, Edges_Edge{a, b, glam.d_vec2_perp(along) * side})
		}
		return edges_
	}

	// How far inside the nearest edge's line `point` is: positive where every
	// edge faces it.
	@(private = "file", require_results)
	margin :: proc(edges_: []Edges_Edge, point: [2]f64) -> f64 {
		least := math.INF_F64
		for edge in edges_ {
			least = support.min_num(least, linalg.dot(point - edge.start, edge.inward))
		}
		return least
	}

	// A step of a roof's profile, with the apex one unit in and up.
	@(private)
	Radial_Step :: struct {
		// How far in toward the apex it is.
		inset:    f64,
		// How far up the roof it is.
		fraction: f64,
		// How steep the side is there, in fractions of the roof's height per
		// distance in from the eaves, with the edge 1 away from the apex.
		slope:    f64,
	}

	// The profile of a roof of `shape` from the eaves in to the apex. Returns
	// memory from `allocator`.
	@(private, require_results)
	radial_profile :: proc(
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		allocator := context.allocator,
	) -> []Radial_Step {
		// A steep flank rounds into a shoulder, then sweeps up to the tip.
		// Each ring is inside the previous one, even at the widest part.
		@(static, rodata)
		onion := [?]Radial_Step {
			{0.0, 0.0, 6.0},
			{0.02, 0.16, 3.4},
			{0.08, 0.29, 1.5},
			{0.20, 0.40, 0.66},
			{0.40, 0.49, 0.34},
			{0.64, 0.57, 0.40},
			{0.82, 0.66, 0.75},
			{0.94, 0.80, 1.9},
			{1.0, 1.0, 5.0},
		}
		// Halve the radius at each step so interpolating the light across a
		// triangle follows the spokes even near the tip.
		@(static, rodata)
		cone := [?]Radial_Step {
			{0.0, 0.0, 1.0},
			{0.5, 0.5, 1.0},
			{0.75, 0.75, 1.0},
			{0.875, 0.875, 1.0},
			{0.9375, 0.9375, 1.0},
			{1.0, 1.0, 1.0},
		}
		@(static, rodata)
		straight := [?]Radial_Step{{0.0, 0.0, 1.0}, {1.0, 1.0, 1.0}}

		#partial switch shape {
		// A quarter circle, upright at the eaves, where the slope is that of
		// half a step up.
		case .Dome:
			FRAC_PI_2 :: f64(math.PI) / f64(2.0)
			steps := make([]Radial_Step, DOME_STEPS + 1, allocator)
			for &step, i in steps {
				sin, cos := support.sin_cos(FRAC_PI_2 * f64(i) / f64(DOME_STEPS))
				slope_sin, slope_cos := support.sin_cos(FRAC_PI_2 * support.max_num(f64(i), 0.5) / f64(DOME_STEPS))
				step = {
					inset    = 1.0 - cos,
					fraction = sin,
					slope    = 0.0 if i == DOME_STEPS else slope_cos / slope_sin,
				}
			}
			return steps
		case .Onion:
			return slice.clone(onion[:], allocator)
		case .Cone:
			return slice.clone(cone[:], allocator)
		}
		return slice.clone(straight[:], allocator)
	}

	// The height and slope where a footprint clips the profile between rings.
	@(private, require_results)
	radial_sample :: proc(steps: []Radial_Step, inset: f64) -> (fraction, slope: f64) {
		for i in 1 ..< len(steps) {
			start, end := steps[i - 1], steps[i]
			if inset <= end.inset {
				t := support.clamp_nan((inset - start.inset) / (end.inset - start.inset), 0.0, 1.0)
				return start.fraction + t * (end.fraction - start.fraction),
					start.slope + t * (end.slope - start.slope)
			}
		}
		return 1.0, 0.0
	}

	// Builds the roof of `shape` over `footprint` into `surface`: a side from
	// each edge to the top, over the middle of its frame. `false` for a polygon
	// with holes, and for one whose edges don't all face that point.
	@(private, require_results)
	radial_build :: proc(
		footprint: ^Footprint,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		surface: ^Surface,
		work: ^Work,
	) -> bool {
		// How fast the side of an edge rises in from it, with the slope 1.
		edge_gradient :: proc(edge: Edges_Edge, top: [2]f64) -> [2]f64 {
			return edge.inward / linalg.dot(top - edge.start, edge.inward)
		}
		Corners :: struct {
			a, b: u32,
		}

		if len(footprint.ring_ends) != 1 {
			return false
		}
		ring := footprint_outer(footprint)
		edges_ := edges(ring, context.temp_allocator)
		frame_ := frame_of(ring, Direction_Along{}, &work.hull, &work.sorted) or_return
		top := frame_.center
		run := margin(edges_[:], top)
		if run <= MIN_MARGIN {
			return false
		}

		steps := radial_profile(shape, context.temp_allocator)
		for edge, i in edges_ {
			// Smooth the light across each shared spoke, except at the tip
			// where each sector keeps its own slope.
			face := edge_gradient(edge, top)
			gradient_a, gradient_b := face, face
			if shape == .Cone || shape == .Onion {
				n := len(edges_)
				gradient_a = (edge_gradient(edges_[(i + n - 1) % n], top) + face) * 0.5
				gradient_b = (face + edge_gradient(edges_[(i + 1) % n], top)) * 0.5
			}
			clear(surface.face) // A face has vertices of its own.
			previous: Maybe(Corners)
			for step in steps {
				at_tip := step.fraction == 1.0
				high := Corners {
					a = surface_vertex(
						surface,
						linalg.lerp(edge.start, top, step.inset),
						step.fraction,
						(face if at_tip else gradient_a) * step.slope,
					),
					b = surface_vertex(
						surface,
						linalg.lerp(edge.end, top, step.inset),
						step.fraction,
						(face if at_tip else gradient_b) * step.slope,
					),
				}
				if low, ok := previous.?; ok {
					surface_triangle(surface, {low.a, low.b, high.b})
					surface_triangle(surface, {low.a, high.b, high.a})
				}
				previous = high
			}
		}
		roof_level_outline(surface.roof, footprint.polygon)
		surface.roof.run = run
		return true
	}
}
