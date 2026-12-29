package mln_builtins

@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// The roofs that rise to a point over the polygon: a pyramid's flat sides
// and a dome's curved ones, each from an edge of the polygon to the top.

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

	// Builds the roof of `shape`, a pyramid or a dome, over `footprint` into
	// `surface`: a side from each edge to the top, over the middle of its
	// frame. `false` for a polygon with holes, and for one whose edges don't
	// all face that point.
	@(private, require_results)
	radial_build :: proc(
		footprint: ^Footprint,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		surface: ^Surface,
		work: ^Work,
	) -> bool {
		// A step of a side.
		Step :: struct {
			inset:    f64,
			fraction: f64,
			slope:    f64,
		}
		corner :: proc(from, top, inward: [2]f64, distance: f64, step: Step) -> Surface_Triangle_Corner {
			return {linalg.lerp(from, top, step.inset), step.fraction, inward * (step.slope / distance)}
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

		// How far in toward the top, how far up, and how steep the side is at
		// each step, in fractions of the roof's height per distance in from
		// the eaves, with the edge 1 away from the top. A dome's side is a
		// quarter circle, upright at the eaves, where the slope is that of
		// half a step up.
		storage: [DOME_STEPS + 1]Step
		steps: []Step
		if shape == .Dome {
			FRAC_PI_2 :: f64(math.PI) / f64(2.0)
			for &step, i in storage {
				sin, cos := support.sin_cos(FRAC_PI_2 * f64(i) / f64(DOME_STEPS))
				slope_sin, slope_cos := support.sin_cos(FRAC_PI_2 * support.max_num(f64(i), 0.5) / f64(DOME_STEPS))
				step = {
					inset    = 1.0 - cos,
					fraction = sin,
					slope    = 0.0 if i == DOME_STEPS else slope_cos / slope_sin,
				}
			}
			steps = storage[:]
		} else {
			storage[0] = {0.0, 0.0, 1.0}
			storage[1] = {1.0, 1.0, 1.0}
			steps = storage[:2]
		}

		for edge in edges_ {
			a, b, inward := edge.start, edge.end, edge.inward
			// How far the top is from the edge's line, which the side rises
			// over.
			distance := linalg.dot(top - a, inward)
			clear(surface.face) // A face has vertices of its own.
			for i in 0 ..< len(steps) - 1 {
				low, high := steps[i], steps[i + 1]
				low_a, low_b := corner(a, top, inward, distance, low), corner(b, top, inward, distance, low)
				high_a, high_b := corner(a, top, inward, distance, high), corner(b, top, inward, distance, high)
				surface_triangle(surface, {low_a, low_b, high_b})
				surface_triangle(surface, {low_a, high_b, high_a})
			}
		}
		roof_level_outline(surface.roof, footprint.polygon)
		surface.roof.run = run
		return true
	}
}
