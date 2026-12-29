#+test
#+private file
package mln_builtins

@(require) import "core:math" // feature: layer-fill
@(require) import "core:math/linalg" // feature: layer-fill
@(require) import "core:testing" // feature: layer-fill
@(require) import mln_style "mln:style" // feature: layer-fill
@(require) import "mln:support" // feature: layer-fill
@(require) import "mln:support/testkit" // feature: layer-fill
@(require) import glam "mln:third_party/glam" // feature: layer-fill

when FEATURE_LAYER_FILL {
	// In temp memory.
	ring :: proc(points: [][2]i16) -> mln_style.Geometry_Coordinates {
		coordinates := make(mln_style.Geometry_Coordinates, 0, len(points), context.temp_allocator)
		append(&coordinates, ..points)
		return coordinates
	}

	// `polygon` with its corners rounded. Free it with
	// `rounded_polygon_destroy`. Ends the test where nothing rounds.
	expect_rounds :: proc(
		t: ^testing.T,
		polygon: []mln_style.Geometry_Coordinates,
		loc := #caller_location,
	) -> Rounded_Polygon {
		rounded, ok := round_polygon(polygon)
		if !ok {
			testing.fail_now(t, "rounds", loc)
		}
		return rounded
	}

	// Twice the signed area of `triangles_` over `vertices` at `cut` tile
	// units of distance.
	area_at :: proc(polygon: ^Rounded_Polygon, triangles_: [][3]u32, cut: f64) -> f64 {
		at :: proc(polygon: ^Rounded_Polygon, i: u32, cut: f64) -> [2]f64 {
			return moving_at(&polygon.vertices[i], cut)
		}
		sum := 0.0
		for t in triangles_ {
			a, b, c := at(polygon, t[0], cut), at(polygon, t[1], cut), at(polygon, t[2], cut)
			sum += abs(linalg.cross(b - a, c - a))
		}
		return sum
	}

	// Twice the area that `polygon`'s outlines enclose at `cut` tile units
	// of distance: its outer ring's less its holes'.
	outlined_area_at :: proc(t: ^testing.T, polygon: ^Rounded_Polygon, cut: f64, loc := #caller_location) -> f64 {
		ring_area :: proc(polygon: ^Rounded_Polygon, outline: []u32, cut: f64) -> f64 {
			n := len(outline)
			sum := 0.0
			for k in 0 ..< n {
				from := moving_at(&polygon.vertices[outline[k]], cut)
				to := moving_at(&polygon.vertices[outline[(k + 1) % n]], cut)
				sum += linalg.cross(from, to)
			}
			return abs(sum)
		}
		if len(polygon.outlines) == 0 {
			testing.fail_now(t, "an outer ring", loc)
		}
		holes := 0.0
		for hole in polygon.outlines[1:] {
			holes += ring_area(polygon, hole[:], cut)
		}
		return ring_area(polygon, polygon.outlines[0][:], cut) - holes
	}

	// In temp memory.
	core_triangles :: proc(polygon: ^Rounded_Polygon) -> [dynamic][3]u32 {
		rings := make([dynamic][dynamic][2]f64, context.temp_allocator)
		flat := make([dynamic]u32, context.temp_allocator)
		for core_ring in polygon.core {
			points := make([dynamic][2]f64, context.temp_allocator)
			for i in core_ring {
				p := moving_at_max(&polygon.vertices[i])
				append(&points, p)
				append(&flat, i)
			}
			append(&rings, points)
		}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		core_ := make([dynamic][3]u32, context.temp_allocator)
		for t in tessellator_triangulate(&tessellator, rings[:]) {
			append(&core_, [3]u32{flat[t[0]], flat[t[1]], flat[t[2]]})
		}
		return core_
	}

	// The triangles of `polygon`: its core's and its corners'. In temp memory.
	triangles :: proc(polygon: ^Rounded_Polygon) -> [][3]u32 {
		all := core_triangles(polygon)
		append(&all, ..polygon.corners[:])
		return all[:]
	}

	// The vertices that move with the corner 0, which the first corner's arc is of.
	// In temp memory; they borrow `polygon`.
	first_arc :: proc(polygon: ^Rounded_Polygon) -> []^Moving {
		arc := make([dynamic]^Moving, context.temp_allocator)
		for &v in polygon.vertices {
			if corner, ok := v.corner.?; ok && corner == 0 {
				append(&arc, &v)
			}
		}
		return arc[:]
	}

	@(test)
	layers__fill__corners__tests__a_square_rounds_to_the_area_its_arcs_leave_at_every_distance :: proc(t: ^testing.T) {
		testkit.begin(t)
		square_ := ring({{100, 100}, {1100, 100}, {1100, 1100}, {100, 1100}, {100, 100}})
		polygon := expect_rounds(t, {square_})
		defer rounded_polygon_destroy(&polygon)
		triangles_ := triangles(&polygon)
		// Each corner's cut stops 3 units short of the edge's middle.
		max_cut := 497.0
		for distance in ([]f64{0.0, 10.0, 100.0, max_cut, 2000.0}) {
			cut := support.min_num(distance, max_cut)
			// A square less four corners, each the square of the cut less a
			// quarter of a circle of its radius. The arcs' chords cut a
			// little more.
			exact := 2.0 * (1e6 - 4.0 * (cut * cut - f64(math.PI / 4.0) * cut * cut))
			area := area_at(&polygon, triangles_, cut)
			testing.expectf(
				t,
				area <= exact + 1e-6 && area >= exact - 0.04 * cut * cut - 1e-6,
				"%v: %v vs %v",
				cut,
				area,
				exact,
			)
		}
	}

	@(test)
	layers__fill__corners__tests__an_arc_strays_from_its_circle_by_at_most_a_tile_unit :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			side:        i16,
			single_step: bool,
		}
		for c in ([]Case{{12, true}, {20, false}, {200, false}, {2000, false}, {8000, false}}) {
			side, single_step := c.side, c.single_step
			square_ := ring({{0, 0}, {side, 0}, {side, side}, {0, side}})
			polygon := expect_rounds(t, {square_})
			defer rounded_polygon_destroy(&polygon)
			// The first corner's arc, from the edge before it to the one
			// after, at its largest: a quarter circle about (cut, cut).
			arc := first_arc(&polygon)
			if single_step {
				testing.expectf(t, len(arc) == 2, "%d: expected a single step, not %d", side, len(arc))
			}
			if !testing.expect(t, len(arc) > 0) {
				return
			}
			cut := arc[0].max_cut
			center := [2]f64{cut, cut}
			for i in 0 ..< len(arc) - 1 {
				a, b := moving_at_max(arc[i]), moving_at_max(arc[i + 1])
				testing.expectf(t, abs(linalg.length(a - center) - cut) < 1e-6, "%d: %v is off the circle", side, a)
				stray := cut - linalg.length(glam.d_vec2_midpoint(a, b) - center)
				testing.expectf(t, stray <= ARC_TOLERANCE + 1e-9, "%d: a chord strays %v", side, stray)
			}
			triangles_ := triangles(&polygon)
			mesh := area_at(&polygon, triangles_, cut)
			outlined := outlined_area_at(t, &polygon, cut)
			testing.expectf(t, abs(mesh - outlined) < 1e-6 * outlined, "%d: %v vs %v", side, mesh, outlined)
		}
		// A sharp corner (~11°) whose arc's radius is under ARC_TOLERANCE
		// still rounds (its corner lies more than a unit from the arc) in a
		// single step.
		spike := ring({{100, 100}, {120, 104}, {120, 100}})
		polygon := expect_rounds(t, {spike})
		defer rounded_polygon_destroy(&polygon)
		arc := first_arc(&polygon)
		if !testing.expect_value(t, len(arc), 2) {
			return
		}
		cut := arc[0].max_cut
		triangles_ := triangles(&polygon)
		mesh := area_at(&polygon, triangles_, cut)
		outlined := outlined_area_at(t, &polygon, cut)
		testing.expectf(t, abs(mesh - outlined) < 1e-6 * outlined, "spike: %v vs %v", mesh, outlined)
	}

	@(test)
	layers__fill__corners__tests__a_corner_rounds_only_as_far_as_the_rest_of_the_polygon_allows :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		square_ := ring({{100, 100}, {1100, 100}, {1100, 1100}, {100, 1100}})
		// A hole 20 units in from the square's first corner, and a slot
		// down from the top that ends 30 units above its second.
		hole := ring({{120, 120}, {120, 150}, {150, 150}, {150, 120}})
		slotted := ring(
			{{100, 100}, {1100, 100}, {1100, 1100}, {1080, 1100}, {1080, 130}, {1060, 130}, {1060, 1100}, {100, 1100}},
		)
		// Enough edges to exercise the grid index alongside a hole near a corner.
		many_holes := make([dynamic]mln_style.Geometry_Coordinates, context.temp_allocator)
		append(&many_holes, square_)
		for k in i16(0) ..< 6 {
			x := 120 + k * 140
			append(&many_holes, ring({{x, 120}, {x, 150}, {x + 30, 150}, {x + 30, 120}}))
		}
		Case :: struct {
			name:    string,
			polygon: []mln_style.Geometry_Coordinates,
			area:    f64,
		}
		cases := []Case {
			{"hole", {square_, hole}, 1e6 - 900.0},
			{"slot", {slotted}, 1e6 - 20.0 * 970.0},
			{"many holes", many_holes[:], 1e6 - 6.0 * 900.0},
		}
		for c in cases {
			name, polygon, area := c.name, c.polygon, c.area
			rounded := expect_rounds(t, polygon)
			defer rounded_polygon_destroy(&rounded)
			triangles_ := triangles(&rounded)
			// With no distance the mesh covers the polygon once, and at any
			// distance it covers what its outlines enclose once: its
			// triangles don't overlap.
			testing.expect(t, abs(area_at(&rounded, triangles_, 0.0) - 2.0 * area) < 1e-6, name)
			for cut in ([]f64{10.0, 30.0, 1000.0}) {
				mesh := area_at(&rounded, triangles_, cut)
				outlined := outlined_area_at(t, &rounded, cut)
				testing.expectf(
					t,
					abs(mesh - outlined) < 1e-6 * outlined,
					"%s at %v: %v vs %v",
					name,
					cut,
					mesh,
					outlined,
				)
			}
		}
	}

	@(test)
	layers__fill__corners__tests__with_no_distance_the_vertices_draw_the_polygon_as_it_is :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Edges that no whole tile unit between their ends lies on.
		triangle := ring({{100, 100}, {1100, 403}, {100, 1207}})
		rounded := expect_rounds(t, {triangle})
		defer rounded_polygon_destroy(&rounded)
		// Where the shaders put each vertex with no distance. Only its vertices are
		// set, in temp memory.
		drawn: Rounded_Polygon
		drawn.vertices = make([dynamic]Moving, context.temp_allocator)
		for &v in rounded.vertices {
			pos, arc := moving_vertex(&v)
			max_, min_ := f64(arc.a1[2]), f64(arc.a1[3])
			offset := ([2]f64)(arc.a1.xy) / ARC_OFFSET_SCALE
			place := ([2]f64)(pos.a1)
			append(&drawn.vertices, moving_fixed(place + offset * support.clamp_nan(0.0, min_, max_)))
		}
		points := distinct_points(triangle[:], context.temp_allocator)
		if !testing.expect_value(t, len(points), 3) {
			return
		}
		sum := 0.0
		for i in 0 ..< 3 {
			sum += linalg.cross(points[(i + 2) % 3], points[i])
		}
		area := abs(sum)
		mesh := area_at(&drawn, triangles(&rounded), 0.0)
		testing.expectf(t, abs(mesh - area) < 1.0, "%v vs %v", mesh, area)
		if !testing.expect(t, len(rounded.outlines) > 0) {
			return
		}
		// Each point of the outline lies on the polygon's edges.
		for i in rounded.outlines[0] {
			p := drawn.vertices[i].base
			off_edges := math.inf_f64(1)
			for k in 0 ..< 3 {
				a, b := points[k], points[(k + 1) % 3]
				off_edge := abs(linalg.cross(p - a, b - a)) / linalg.length(b - a)
				off_edges = support.min_num(off_edges, off_edge)
			}
			testing.expectf(t, off_edges < 0.05, "%v is %v off the edges", p, off_edges)
		}
	}

	@(test)
	layers__fill__corners__tests__a_concave_corner_adds_the_area_its_arc_leaves :: proc(t: ^testing.T) {
		testkit.begin(t)
		// An L, whose corner at (500, 500) turns into the polygon.
		l := ring({{100, 100}, {1000, 100}, {1000, 500}, {500, 500}, {500, 1000}, {100, 1000}})
		polygon := expect_rounds(t, {l})
		defer rounded_polygon_destroy(&polygon)
		fans_of_concave := make([dynamic][3]u32, context.temp_allocator)
		for triangle in polygon.corners {
			if polygon.vertices[triangle[0]].base == {500.0, 500.0} {
				append(&fans_of_concave, triangle)
			}
		}
		// The concave corner's fan spans its arc from the corner, and so
		// grows with the distance from nothing.
		testing.expect_value(t, area_at(&polygon, fans_of_concave[:], 0.0), 0.0)
		testing.expect(t, area_at(&polygon, fans_of_concave[:], 100.0) > 0.0)
	}

	@(test)
	layers__fill__corners__tests__corners_stay_sharp_on_clip_lines_and_short_edges :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			name:            string,
			points:          mln_style.Geometry_Coordinates,
			rounded_corners: int,
		}
		cases := []Case {
			{"inside the tile", ring({{100, 100}, {1000, 100}, {1000, 1000}, {100, 1000}}), 4},
			// The edge at x = -64 is where the tile's buffer clipped it.
			{"clipped in the buffer", ring({{-64, 100}, {1000, 100}, {1000, 1000}, {-64, 1000}}), 2},
			// The edges at x = 0 and y = 0 lie on the tile's border, inside
			// its buffer.
			{"on the border", ring({{0, 0}, {1000, 0}, {1000, 1000}, {0, 1000}}), 4},
			{"too short", ring({{100, 100}, {105, 100}, {105, 105}, {100, 105}}), 0},
			// Each corner could round 2 units along its edges, which strays
			// under a unit from it.
			{"within a unit of its arc", ring({{100, 100}, {108, 100}, {108, 108}, {100, 108}}), 0},
			// The ring runs on almost straight at (500, 101).
			{"nearly straight", ring({{100, 100}, {500, 101}, {1000, 100}, {1000, 1000}, {100, 1000}}), 4},
		}
		for c in cases {
			rounded, _ := round_polygon({c.points})
			defer rounded_polygon_destroy(&rounded)
			corners := make(map[u32]struct{}, context.temp_allocator)
			for v in rounded.vertices {
				if corner, ok := v.corner.?; ok {
					corners[corner] = {}
				}
			}
			testing.expectf(t, len(corners) == c.rounded_corners, "%s: %d", c.name, len(corners))
		}
	}
}
