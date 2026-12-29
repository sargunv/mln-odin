#+test
#+private file
package mln_builtins

@(require) import "core:fmt" // feature: layer-fill-extrusion
@(require) import "core:log" // feature: layer-fill-extrusion
@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:os" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import "core:strings" // feature: layer-fill-extrusion
@(require) import "core:testing" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import "mln:support/testkit" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion
@(require) import serde_json "mln:third_party/serde_json" // feature: layer-fill-extrusion

when FEATURE_LAYER_FILL_EXTRUSION {
	PITCHED :: [16]mln_style.Fill_Extrusion_Roof_Shape_Type {
		.Skillion,
		.Gabled,
		.Hipped,
		.Half_Hipped,
		.Pyramidal,
		.Mansard,
		.Gambrel,
		.Saltbox,
		.Round,
		.Dome,
		.Side_Hipped,
		.Side_Half_Hipped,
		.Double_Saltbox,
		.Quadruple_Saltbox,
		.Cone,
		.Onion,
	}

	// The shape's name.
	shape_name :: proc(shape: mln_style.Fill_Extrusion_Roof_Shape_Type) -> string {
		return mln_style.fill_extrusion_roof_shape_type_debug_names[shape]
	}

	// A closed ring of `points`. In temp memory, as the other rings are.
	ring :: proc(points: [][2]i16) -> mln_style.Geometry_Coordinates {
		closed := make(mln_style.Geometry_Coordinates, 0, len(points) + 1, context.temp_allocator)
		append(&closed, ..points)
		if len(closed) > 0 {
			first := closed[0]
			append(&closed, first)
		}
		return closed
	}

	rectangle :: proc(x, y, width, depth: i16) -> mln_style.Geometry_Coordinates {
		return ring({{x, y}, {x + width, y}, {x + width, y + depth}, {x, y + depth}})
	}

	// A rectangle that goes around the other way, as a hole does.
	courtyard :: proc(x, y, width, depth: i16) -> mln_style.Geometry_Coordinates {
		hole := rectangle(x, y, width, depth)
		slice.reverse(hole[:])
		return hole
	}

	l_shape :: proc() -> mln_style.Geometry_Coordinates {
		return ring({{100, 100}, {300, 100}, {300, 180}, {180, 180}, {180, 300}, {100, 300}})
	}

	// The roof of `shape` over `polygon`, built with a tessellator of its own.
	// Free the roof with `roof_destroy`.
	build_cloned :: proc(
		polygon: []mln_style.Geometry_Coordinates,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		direction: Direction,
	) -> (
		cloned: Roof,
		ok: bool,
	) {
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		built := roof_build(polygon, shape, direction, &tessellator)
		if built == nil {
			return {}, false
		}
		return roof_clone(built), true
	}

	roof :: proc(
		polygon: []mln_style.Geometry_Coordinates,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		facing: Maybe([2]f64),
	) -> (
		built: Roof,
		ok: bool,
	) {
		direction: Direction = Direction_Along{}
		if v, faces := facing.?; faces {
			direction = Direction_Facing(v)
		}
		return build_cloned(polygon, shape, direction)
	}

	// Returns `built`, or ends the test with `message` if `ok` is false.
	expect_roof :: proc(t: ^testing.T, built: Roof, ok: bool, message: string, loc := #caller_location) -> Roof {
		if !ok {
			testing.fail_now(t, message, loc)
		}
		return built
	}

	// A vertex of a roof's outline and its rise.
	Outline_Result :: struct {
		point: [2]i16,
		rise:  f32,
	}

	// The vertices of `roof`'s outline, each with how far up the roof its wall
	// rises. In temp memory.
	outline :: proc(roof_: ^Roof) -> [][]Outline_Result {
		walls := make([dynamic][]Outline_Result, context.temp_allocator)
		it := roof_rings(roof_)
		for points, rises in roof_rings_next(&it) {
			wall_ := make([]Outline_Result, min(len(points), len(rises)), context.temp_allocator)
			for &vertex, i in wall_ {
				vertex = {points[i], rises[i]}
			}
			append(&walls, wall_)
		}
		return walls[:]
	}

	// How far up the roof the wall rises at the first vertex of `walls` at x and
	// y.
	rise :: proc(walls: []Outline_Result, x, y: i16) -> (value: f32, ok: bool) {
		for vertex in walls {
			if vertex.point == {x, y} {
				return vertex.rise, true
			}
		}
		return 0, false
	}

	// `walls` without the vertices at `added`. In temp memory.
	walls_without :: proc(walls: []Outline_Result, added: [][2]i16) -> []Outline_Result {
		kept := make([dynamic]Outline_Result, context.temp_allocator)
		for vertex in walls {
			if !slice.contains(added, vertex.point) {
				append(&kept, vertex)
			}
		}
		return kept[:]
	}

	// Checks that the outline of `without` is `walls`.
	expect_only_ring :: proc(
		t: ^testing.T,
		walls: []Outline_Result,
		without: [][]Outline_Result,
		label: string,
		loc := #caller_location,
	) {
		testing.expectf(
			t,
			len(without) == 1 && slice.equal(walls, without[0]),
			"%s: [%v] != %v",
			label,
			walls,
			without,
			loc = loc,
		)
	}

	// The signed area of `roof`'s surface as seen from above. The underside of
	// an overhang cancels the part of the upper surface beyond the walls.
	area :: proc(roof_: ^Roof) -> f64 {
		at :: proc(roof_: ^Roof, i: u32) -> [2]f64 {
			p := roof_.vertices[i].at
			return ([2]f64)(p)
		}
		sum := 0.0
		for triangle in roof_.triangles {
			a, b, c := at(roof_, triangle[0]), at(roof_, triangle[1]), at(roof_, triangle[2])
			sum += linalg.cross(c - a, b - a) / 2.0
		}
		return sum
	}

	// A corner of the surface: its place, and its height.
	Corner :: struct {
		x:    i16,
		y:    i16,
		rise: i32,
	}

	// An edge, its lesser corner first.
	Corner_Edge :: struct {
		from: Corner,
		to:   Corner,
	}

	// An edge that isn't closed, and how many triangles and walls it has.
	Open_Edge :: struct {
		edge:  Corner_Edge,
		count: u32,
	}

	corner_make :: proc(at: [2]i16, fraction: f32) -> Corner {
		return {at.x, at.y, support.saturating_cast(i32, math.round(fraction * 4096.0))}
	}

	corner_less :: proc(a, b: Corner) -> bool {
		if a.x != b.x {
			return a.x < b.x
		}
		if a.y != b.y {
			return a.y < b.y
		}
		return a.rise < b.rise
	}

	add_edge :: proc(edges_: ^map[Corner_Edge]u32, a, b: Corner) {
		if a != b {
			edges_[{b, a} if corner_less(b, a) else {a, b}] += 1
		}
	}

	// Checks that `roof` closes the top of its polygon's walls: every edge of
	// its surface is shared by two of its triangles at the same heights, or by
	// one and the top of a wall, which the outline has. A triangle that stands
	// upright, which the surface has facing both ways, counts once.
	assert_closed :: proc(t: ^testing.T, roof_: ^Roof, label: string, loc := #caller_location) {
		edges_ := make(map[Corner_Edge]u32, context.temp_allocator)
		triangles := make(map[[3]Corner]struct{}, context.temp_allocator)
		for triangle in roof_.triangles {
			corners: [3]Corner
			for i, k in triangle {
				vertex_ := roof_.vertices[i]
				corners[k] = corner_make(vertex_.at, vertex_.fraction)
			}
			slice.sort_by(corners[:], corner_less)
			if corners not_in triangles {
				triangles[corners] = {}
				for i in 0 ..< 3 {
					add_edge(&edges_, corners[i], corners[(i + 1) % 3])
				}
			}
		}
		for points in outline(roof_) {
			for i in 0 ..< len(points) - 1 {
				from, to := points[i], points[i + 1]
				add_edge(&edges_, corner_make(from.point, from.rise), corner_make(to.point, to.rise))
			}
		}
		open := make([dynamic]Open_Edge, context.temp_allocator)
		for edge, count in edges_ {
			if count % 2 != 0 {
				append(&open, Open_Edge{edge, count})
			}
		}
		slice.sort_by(open[:], proc(a, b: Open_Edge) -> bool {
			if a.edge.from != b.edge.from {
				return corner_less(a.edge.from, b.edge.from)
			}
			return corner_less(a.edge.to, b.edge.to)
		})
		testing.expectf(
			t,
			len(open) == 0,
			"%s: %d open edges, such as %v",
			label,
			len(open),
			open[:min(len(open), 4)],
			loc = loc,
		)
	}

	a_roof_closes_the_top_of_its_walls :: proc(
		t: ^testing.T,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
		polygon: string,
	) {
		rings := make([dynamic]mln_style.Geometry_Coordinates, context.temp_allocator)
		switch polygon {
		case "rectangle":
			append(&rings, rectangle(100, 100, 200, 120))
		// Its ridge and its center are on half units.
		case "odd rectangle":
			append(&rings, rectangle(7, 11, 201, 101))
		case "l shape":
			append(&rings, l_shape())
		case "u shape":
			append(&rings, ring({{0, 0}, {300, 0}, {300, 200}, {220, 200}, {220, 80}, {80, 80}, {80, 200}, {0, 200}}))
		case "courtyard":
			append(&rings, rectangle(100, 100, 300, 300), courtyard(200, 200, 100, 100))
		case "two courtyards":
			append(&rings, rectangle(0, 0, 400, 200), courtyard(40, 40, 100, 120), courtyard(240, 50, 100, 110))
		case "turned":
			append(&rings, ring({{100, 40}, {260, 160}, {200, 240}, {40, 120}}))
		// Their steepest faces are narrower than a tile unit.
		case "small":
			append(&rings, rectangle(100, 100, 20, 20))
		case "tiny":
			append(&rings, ring({{100, 100}, {109, 101}, {108, 108}, {101, 107}}))
		case:
			append(&rings, ring({{60, 0}, {140, 0}, {200, 60}, {200, 140}, {140, 200}, {60, 200}, {0, 140}, {0, 60}}))
		}
		label := fmt.tprintf("%s over %s", shape_name(shape), polygon)
		facing: Maybe([2]f64)
		if shape == .Side_Hipped || shape == .Side_Half_Hipped {
			facing = [2]f64{1, 0}
		}
		built := expect_roof(t, roof(rings[:], shape, facing), fmt.tprintf("%s: no roof", label))
		defer roof_destroy(&built)
		assert_closed(t, &built, label)
		// The projected area, counting the underside with its sign, matches the
		// walls.
		ring_area :: proc(points: mln_style.Geometry_Coordinates) -> f64 {
			sum: i64
			for i in 0 ..< len(points) - 1 {
				e0, e1 := points[i], points[i + 1]
				sum += i64(e0.x) * i64(e1.y) - i64(e1.x) * i64(e0.y)
			}
			return f64(abs(sum)) / 2.0
		}
		holes_area := 0.0
		for hole in rings[1:] {
			holes_area += ring_area(hole)
		}
		polygon_area := ring_area(rings[0]) - holes_area
		// Up to the whole tile units its vertices are on.
		allowed := 0.02 * polygon_area + 4.0
		covered := area(&built)
		testing.expectf(t, abs(covered - polygon_area) <= allowed, "%s: covers %v of %v", label, covered, polygon_area)
		has_top := false
		for v in built.vertices {
			testing.expect(t, 0.0 <= v.fraction && v.fraction <= 1.0 && glam.vec2_is_finite(v.gradient), label)
			has_top |= v.fraction > 0.99
		}
		testing.expectf(t, has_top, "%s: no top", label)
		testing.expect(t, built.run > 0.0)
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_01_Skillion__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Skillion, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_02_Gabled__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gabled, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_03_Hipped__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Hipped, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_04_HalfHipped__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Half_Hipped, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_05_Pyramidal__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Pyramidal, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_06_Mansard__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Mansard, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_07_Gambrel__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Gambrel, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_08_Saltbox__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Saltbox, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_09_Round__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Round, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_10_Dome__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Dome, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_11_SideHipped__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Hipped, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_12_SideHalfHipped__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Side_Half_Hipped, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_13_DoubleSaltbox__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Double_Saltbox, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_14_QuadrupleSaltbox__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Quadruple_Saltbox, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_15_Cone__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Cone, "tiny")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_01___rectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_02___oddrectangle__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "odd rectangle")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_03___lshape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "l shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_04___ushape__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "u shape")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_05___courtyard__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "courtyard")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_06___twocourtyards__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "two courtyards")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_07___turned__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "turned")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_08___octagon__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "octagon")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_09___small__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "small")
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_roof_closes_the_top_of_its_walls__shape_16_Onion__polygon_10___tiny__ :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_roof_closes_the_top_of_its_walls(t, .Onion, "tiny")
	}

	a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it :: proc(
		t: ^testing.T,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
	) {
		// Along a gable and along the eaves.
		added := [2][2]i16{{300, 120}, {180, 240}}
		with_them := ring(
			{{100, 100}, {300, 100}, {300, 120}, {300, 180}, {180, 180}, {180, 240}, {180, 300}, {100, 300}},
		)
		// An L under a gabled roof has a gable at the end of each wing.
		without := expect_roof(t, roof({l_shape()}, shape, nil), "a roof")
		defer roof_destroy(&without)
		built := expect_roof(t, roof({with_them}, shape, nil), "a roof")
		defer roof_destroy(&built)
		assert_closed(t, &built, shape_name(shape))
		testing.expect_value(t, built.run, without.run)
		walls := outline(&built)[0]
		// Halfway from the gable's foot to its top, which is the roof's: on a
		// gambrel's upper slope.
		halfway: f32
		#partial switch shape {
		case .Gabled:
			halfway = 0.5
		case .Gambrel:
			halfway = 0.7114
		case:
			halfway = 0.0
		}
		at_gable, ok := rise(walls, added[0].x, added[0].y)
		testing.expect(t, ok, "the vertex")
		testing.expectf(t, ok && abs(at_gable - halfway) < 1e-3, "%v", at_gable)
		testing.expect_value(t, testkit.maybe(rise(walls, added[1].x, added[1].y)), Maybe(f32)(0.0))
		expect_only_ring(t, walls_without(walls, added[:]), outline(&without), shape_name(shape))
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it__shape_1_Gabled :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it(t, .Gabled)
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it__shape_2_Gambrel :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it(t, .Gambrel)
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it__shape_3_Hipped :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it(t, .Hipped)
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it__shape_4_Mansard :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_vertex_along_a_wall_is_under_the_roof_of_the_polygon_without_it(t, .Mansard)
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_rectangle_with_a_vertex_along_a_wall_has_the_roof_of_the_rectangle :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// A square, whose skeleton has no ridge for a gable to end.
		added := [2]i16{130, 100}
		for shape in ([?]mln_style.Fill_Extrusion_Roof_Shape_Type{.Gabled, .Gambrel, .Hipped, .Mansard}) {
			without := expect_roof(t, roof({rectangle(100, 100, 120, 120)}, shape, nil), "a roof")
			defer roof_destroy(&without)
			built := expect_roof(
				t,
				roof({ring({{100, 100}, {130, 100}, {220, 100}, {220, 220}, {100, 220}})}, shape, nil),
				"a roof",
			)
			defer roof_destroy(&built)
			testing.expectf(t, built.run == without.run, "%s: %v != %v", shape_name(shape), built.run, without.run)
			walls := outline(&built)[0]
			expect_only_ring(t, walls_without(walls, {added}), outline(&without), shape_name(shape))
		}
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_vertex_that_whole_tile_units_put_beside_a_wall_is_along_it :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// An L that isn't square to the tile, with a vertex 0.6 of a unit off
		// the wall at the end of a wing, a quarter of the way along.
		turned := ring({{200, 100}, {360, 220}, {348, 237}, {312, 284}, {216, 212}, {144, 308}, {80, 260}})
		built := expect_roof(t, roof({turned}, .Gabled, nil), "a roof")
		defer roof_destroy(&built)
		assert_closed(t, &built, "gabled")
		walls := outline(&built)[0]
		// The wall is a gable all the same, as the other wing's is.
		testing.expect_value(t, testkit.maybe(rise(walls, 336, 252)), Maybe(f32)(1.0))
		testing.expect_value(t, testkit.maybe(rise(walls, 112, 284)), Maybe(f32)(1.0))
		at_vertex, ok := rise(walls, 348, 237)
		testing.expect(t, ok, "the vertex")
		testing.expectf(t, ok && abs(at_vertex - 0.52) < 0.02, "%v", at_vertex)
	}

	@(test)
	layers__fill_extrusion__roof__tests__copies_of_a_polygon_in_two_tiles_have_the_same_roof :: proc(t: ^testing.T) {
		testkit.begin(t)
		for shape in PITCHED {
			name := shape_name(shape)
			here := expect_roof(t, roof({l_shape()}, shape, nil), "a roof")
			defer roof_destroy(&here)
			moved := l_shape()
			for &p in moved {
				p = {p.x - 8192, p.y + 4096}
			}
			there := expect_roof(t, roof({moved}, shape, nil), "a roof")
			defer roof_destroy(&there)
			testing.expect(t, slice.equal(here.triangles[:], there.triangles[:]), name)
			testing.expectf(t, here.run == there.run, "%s: %v != %v", name, here.run, there.run)
			if !testing.expect(t, len(here.vertices) == len(there.vertices), name) {
				return
			}
			for a, i in here.vertices {
				b := there.vertices[i]
				testing.expectf(t, [2]i16{a.at.x - 8192, a.at.y + 4096} == b.at, "%s: %v, %v", name, a.at, b.at)
				testing.expectf(t, a.fraction == b.fraction && a.gradient == b.gradient, "%s: %v != %v", name, a, b)
			}
		}
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_polygon_no_roof_can_be_laid_out_over_is_flat :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_none :: proc(t: ^testing.T, built: Roof, ok: bool, name, over: string, loc := #caller_location) {
			built := built
			testing.expectf(t, !ok, "%s over %s", name, over, loc = loc)
			if ok {
				roof_destroy(&built)
			}
		}
		for shape in PITCHED {
			name := shape_name(shape)
			expect_none(t, roof({}, shape, nil), name, "nothing")
			expect_none(t, roof({nil}, shape, nil), name, "an empty ring")
			expect_none(t, roof({ring({{0, 0}, {10, 0}})}, shape, nil), name, "a line")
			expect_none(t, roof({ring({{0, 0}, {50, 0}, {100, 0}})}, shape, nil), name, "a flat ring")
		}
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_polygon_that_crosses_itself_or_has_no_width_still_has_a_roof_or_none :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		polygons := [5][]mln_style.Geometry_Coordinates {
			{ring({{0, 0}, {100, 100}, {100, 0}, {0, 100}})},
			{ring({{0, 0}, {200, 0}, {200, 200}, {0, 0}, {10, 50}, {50, 10}})},
			{rectangle(10, 10, 1, 1)},
			{rectangle(-30000, -30000, 500, 1)},
			{rectangle(min(i16), min(i16), max(i16), max(i16)), rectangle(0, 0, 5, 5)},
		}
		for polygon in polygons {
			for shape in PITCHED {
				for facing in ([?]Maybe([2]f64){nil, {1, 0}, [2]f64{0.6, -0.8}}) {
					built := roof(polygon, shape, facing) or_continue
					defer roof_destroy(&built)
					for triangle in built.triangles {
						for i in triangle {
							testing.expect(t, int(i) < len(built.vertices))
						}
					}
					for v in built.vertices {
						testing.expect(t, !math.is_nan(v.fraction) && !math.is_inf(v.fraction))
						testing.expect(t, glam.vec2_is_finite(v.gradient))
					}
				}
			}
		}
	}

	along_follows_wings_while_across_uses_the_bounding_frame :: proc(
		t: ^testing.T,
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type,
	) {
		polygon := []mln_style.Geometry_Coordinates{l_shape()}
		along := expect_roof(t, build_cloned(polygon, shape, Direction_Along{}), "along")
		defer roof_destroy(&along)
		across := expect_roof(t, build_cloned(polygon, shape, Direction_Across{}), "across")
		defer roof_destroy(&across)
		assert_closed(t, &along, fmt.tprintf("%s along", shape_name(shape)))
		assert_closed(t, &across, fmt.tprintf("%s across", shape_name(shape)))

		// Both wing ends of the L have gables under `along` (straight skeleton).
		along_walls := outline(&along)[0]
		testing.expect_value(t, testkit.maybe(rise(along_walls, 300, 140)), Maybe(f32)(1.0))
		testing.expect_value(t, testkit.maybe(rise(along_walls, 140, 300)), Maybe(f32)(1.0))

		// `across` lays out over the bounding frame perpendicular to the longest axis.
		across_walls := outline(&across)[0]
		testing.expect(t, !slice.equal(across_walls, along_walls))
		testing.expect(t, testkit.maybe(rise(across_walls, 300, 140)) != Maybe(f32)(1.0))
	}

	@(test)
	layers__fill_extrusion__roof__tests__along_follows_wings_while_across_uses_the_bounding_frame__shape_1_Gabled :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		along_follows_wings_while_across_uses_the_bounding_frame(t, .Gabled)
	}

	@(test)
	layers__fill_extrusion__roof__tests__along_follows_wings_while_across_uses_the_bounding_frame__shape_2_Gambrel :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		along_follows_wings_while_across_uses_the_bounding_frame(t, .Gambrel)
	}

	a_hip_without_a_bearing_has_two_hipped_ends :: proc(
		t: ^testing.T,
		side, both: mln_style.Fill_Extrusion_Roof_Shape_Type,
	) {
		polygon := []mln_style.Geometry_Coordinates{rectangle(0, 0, 240, 100)}
		for direction in ([?]Direction{Direction_Along{}, Direction_Across{}}) {
			one := expect_roof(t, build_cloned(polygon, side, direction), shape_name(side))
			defer roof_destroy(&one)
			two := expect_roof(t, build_cloned(polygon, both, direction), shape_name(both))
			defer roof_destroy(&two)
			testing.expectf(t, roof_equal(&one, &two), "%v: %v != %v", direction, one, two)
		}
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_hip_without_a_bearing_has_two_hipped_ends__case_1_hip :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_hip_without_a_bearing_has_two_hipped_ends(t, .Side_Hipped, .Hipped)
	}

	@(test)
	layers__fill_extrusion__roof__tests__a_hip_without_a_bearing_has_two_hipped_ends__case_2_half_hip :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_hip_without_a_bearing_has_two_hipped_ends(t, .Side_Half_Hipped, .Half_Hipped)
	}

	@(test)
	layers__fill_extrusion__roof__tests__non_directional_shapes_ignore_orientation_and_bearing :: proc(t: ^testing.T) {
		testkit.begin(t)
		for polygon in ([?][]mln_style.Geometry_Coordinates{{rectangle(100, 100, 200, 120)}, {l_shape()}}) {
			for shape in ([?]mln_style.Fill_Extrusion_Roof_Shape_Type{.Hipped, .Mansard, .Pyramidal, .Dome, .Quadruple_Saltbox, .Cone, .Onion}) {
				along, has_along := build_cloned(polygon, shape, Direction_Along{})
				defer if has_along {
					roof_destroy(&along)
				}
				for direction in ([?]Direction{Direction_Across{}, Direction_Facing{0.6, -0.8}}) {
					other, has_other := build_cloned(polygon, shape, direction)
					testing.expect_value(t, has_other, has_along)
					if !has_other {
						continue
					}
					defer roof_destroy(&other)
					testing.expectf(
						t,
						has_along && roof_equal(&other, &along),
						"%s, %v: %v != %v",
						shape_name(shape),
						direction,
						other,
						along,
					)
				}
			}
		}
	}

	// Whether a solver of its own builds a skeleton of `points`, whose faces
	// have at least three vertices each.
	wavefront_solver_builds :: proc(t: ^testing.T, points: [][2]f64, ring_ends: []int) -> bool {
		solver := wavefront_solver_default()
		defer wavefront_solver_destroy(&solver)
		skeleton := skeleton_out_default()
		defer skeleton_out_destroy(&skeleton)
		wavefront_solver_build(&solver, points, ring_ends, &skeleton) or_return
		testing.expect_value(t, len(skeleton.face_edges), len(points))
		for _, k in skeleton.face_edges {
			testing.expect(t, len(skeleton_out_face_vertices(&skeleton, k)) >= 3)
		}
		return true
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_builds_valid_polygons__case_1_multi_hole_courtyard :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64 {
			{0, 0},
			{400, 0},
			{400, 200},
			{0, 200},
			{40, 40},
			{40, 160},
			{140, 160},
			{140, 40},
			{240, 40},
			{240, 160},
			{340, 160},
			{340, 40},
		}
		testing.expect(t, wavefront_solver_builds(t, points, {4, 8, 12}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_builds_valid_polygons__case_2_u_shape :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {300, 0}, {300, 200}, {220, 200}, {220, 80}, {80, 80}, {80, 200}, {0, 200}}
		testing.expect(t, wavefront_solver_builds(t, points, {8}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_builds_valid_polygons__case_3_touching_courtyards :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {20, 0}, {20, 10}, {0, 10}, {2, 2}, {2, 8}, {10, 5}, {10, 5}, {18, 8}, {18, 2}}
		testing.expect(t, wavefront_solver_builds(t, points, {4, 7, 10}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_builds_valid_polygons__case_4_pinched_ring :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{9, 7}, {17, 10}, {3, 2}, {0, 1}, {3, 10}, {3, 2}}
		testing.expect(t, wavefront_solver_builds(t, points, {6}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_01_empty :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{}
		testing.expect(t, !wavefront_solver_builds(t, points, {}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_02_too_few_vertices :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {10, 0}}
		testing.expect(t, !wavefront_solver_builds(t, points, {2}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_03_non_finite :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {math.nan_f64(), 0}, {5, 5}}
		testing.expect(t, !wavefront_solver_builds(t, points, {3}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_04_collinear_zero_area :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {5, 0}, {10, 0}}
		testing.expect(t, !wavefront_solver_builds(t, points, {3}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_05_self_crossing :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {10, 0}, {10, 10}, {4, 10}, {8, -2}, {0, 10}}
		testing.expect(t, !wavefront_solver_builds(t, points, {6}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_06_short_crossing_notch :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64 {
			{0, 0},
			{1000, 0},
			{1000, 1000},
			{0, 1000},
			{0, 500.001},
			{0.001, 500.001},
			{0.0005, 500.0015},
			{0.0005, 500.0005},
		}
		testing.expect(t, !wavefront_solver_builds(t, points, {8}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_07_crossing_touch_wedges :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {10, 0}, {5, 5}, {4, 8}, {6, 8}, {5, 5}}
		testing.expect(t, !wavefront_solver_builds(t, points, {6}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_08_hole_outside_outer_ring :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64{{0, 0}, {100, 0}, {100, 100}, {0, 100}, {120, 10}, {140, 10}, {140, 40}, {120, 40}}
		testing.expect(t, !wavefront_solver_builds(t, points, {4, 8}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_09_nested_holes :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64 {
			{0, 0},
			{100, 0},
			{100, 100},
			{0, 100},
			{20, 20},
			{20, 80},
			{80, 80},
			{80, 20},
			{40, 40},
			{40, 60},
			{60, 60},
			{60, 40},
		}
		testing.expect(t, !wavefront_solver_builds(t, points, {4, 8, 12}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__wavefront_solver_rejects_invalid_polygons__case_10_near_touching_sliver :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		points := [][2]f64 {
			{846, 3.6520000000000004e-6},
			{848, 3.659e-6},
			{849, 3.661e-6},
			{863, 3.654e-6},
			{866, 3.6690000000000004e-6},
			{856, 3.6730000000000002e-6},
			{872, 3.672e-6},
			{846, 3.7e-6},
			{842, 3.689e-6},
			{835, 3.6910000000000003e-6},
			{829, 3.6900000000000002e-6},
			{817, 3.6840000000000002e-6},
			{836, 3.666e-6},
		}
		testing.expect(t, !wavefront_solver_builds(t, points, {13}))
	}

	@(test)
	layers__fill_extrusion__roof__tests__touching_courtyards_keep_shared_corner_at_eaves :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygon := []mln_style.Geometry_Coordinates {
			rectangle(0, 0, 200, 100),
			ring({{20, 20}, {20, 80}, {100, 50}}),
			ring({{100, 50}, {180, 80}, {180, 20}}),
		}
		built := expect_roof(t, roof(polygon, .Hipped, nil), "touching courtyards")
		defer roof_destroy(&built)
		assert_closed(t, &built, "touching courtyards hipped")
		has_shared := false
		for v in built.vertices {
			has_shared |= v.at == {100, 50} && v.fraction == 0.0
		}
		testing.expect(t, has_shared, "the shared corner isn't at the eaves")
	}

	@(test)
	layers__fill_extrusion__roof__tests__consecutive_duplicate_on_shallow_bend_matches_deduplicated_hipped_roof :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// The places and heights of a roof's vertices, each once and in order.
		// In temp memory.
		unique :: proc(roof_: ^Roof) -> []Corner {
			corners := make([]Corner, len(roof_.vertices), context.temp_allocator)
			for v, i in roof_.vertices {
				corners[i] = corner_make(v.at, v.fraction)
			}
			slice.sort_by(corners, corner_less)
			return slice.unique(corners)
		}

		duplicated := []mln_style.Geometry_Coordinates {
			ring({{0, 0}, {10, 1}, {10, 1}, {20, 1}, {30, 0}, {30, 20}, {0, 20}}),
		}
		deduplicated := []mln_style.Geometry_Coordinates{ring({{0, 0}, {10, 1}, {20, 1}, {30, 0}, {30, 20}, {0, 20}})}
		with := expect_roof(t, roof(duplicated, .Hipped, nil), "with the duplicate")
		defer roof_destroy(&with)
		without := expect_roof(t, roof(deduplicated, .Hipped, nil), "without the duplicate")
		defer roof_destroy(&without)
		assert_closed(t, &with, "duplicated bend hipped")
		for rise_ in with.rises {
			testing.expect_value(t, rise_, 0.0)
		}
		testing.expect(t, slice.equal(unique(&with), unique(&without)))
		testing.expect(t, abs(area(&with) - area(&without)) <= 1e-6)
	}

	// The replay oracle's corpus (testdata/replay/roof_build.md): each roof
	// that the render suite built.
	@(test)
	port__layers_fill_extrusion_roof__replay_roof_build :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "testdata/replay/roof_build.jsonl", 216, replay_roof)
	}

	// Roofs that the render suite doesn't draw, of every shape, over random polygons
	// (testdata/layers_fill_extrusion/README.md).
	@(test)
	port__layers_fill_extrusion_roof__roofs_equal_the_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "testdata/layers_fill_extrusion/roofs.jsonl", 320, replay_roof, {189})
	}

	// Roofs over polygons whose points line up, coincide, cross or nearly do
	// (testdata/layers_fill_extrusion/README.md).
	@(test)
	port__layers_fill_extrusion_roof__roofs_over_edge_cases_equal_the_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "testdata/layers_fill_extrusion/roof_edges.jsonl", 98, replay_roof)
	}

	// A polygon of more than `MAX_VERTICES` points has the roof over its frame,
	// whose walls rise to it, and one of as many has the roof over its skeleton,
	// whose eaves are level.
	@(test)
	port__layers_fill_extrusion_roof__a_skeleton_is_worked_out_for_up_to_max_vertices :: proc(t: ^testing.T) {
		testkit.begin(t)
		TEETH :: MAX_VERTICES / 2 - 1
		comb := make([dynamic][2]i16, context.temp_allocator)
		for i in 0 ..< i16(TEETH) {
			append(&comb, [2]i16{i * 10, 0}, [2]i16{i * 10 + 5, 60})
		}
		append(&comb, [2]i16{TEETH * 10, 300}, [2]i16{0, 300})
		testing.expect_value(t, len(comb), MAX_VERTICES)
		level := expect_roof(t, roof({ring(comb[:])}, .Hipped, nil), "a roof over a skeleton")
		defer roof_destroy(&level)
		testing.expect_value(t, slice.max(level.rises[:]), 0.0)

		append(&comb, [2]i16{0, 150})
		framed := expect_roof(t, roof({ring(comb[:])}, .Hipped, nil), "a roof over a frame")
		defer roof_destroy(&framed)
		testing.expect_value(t, slice.max(framed.rises[:]), f32(0.4))
		testing.expect_value(t, framed.run, 150.0)
	}

	// Builds the roof of `replay_case` and compares it with the case's.
	replay_roof :: proc(t: ^testing.T, line_number: int, replay_case: serde_json.Value) -> bool {
		test, _ := serde_json.value_as_str(replay_member(replay_case, "test"))
		input, output := replay_member(replay_case, "in"), replay_member(replay_case, "out")

		polygon := replay_rings(replay_member(input, "polygon"))
		shape_text, _ := serde_json.value_as_str(replay_member(input, "shape"))
		shape: mln_style.Fill_Extrusion_Roof_Shape_Type
		found := false
		for name, candidate in mln_style.fill_extrusion_roof_shape_type_debug_names {
			if name == shape_text {
				shape, found = candidate, true
			}
		}
		if !found {
			return testing.expectf(t, false, "line %d (%s): the shape %q", line_number, test, shape_text)
		}
		direction: Direction
		way := replay_member(input, "direction")
		if text, ok := serde_json.value_as_str(way); ok {
			switch text {
			case "Along":
				direction = Direction_Along{}
			case "Across":
				direction = Direction_Across{}
			case:
				return testing.expectf(t, false, "line %d (%s): the direction %q", line_number, test, text)
			}
		} else {
			facing := replay_array(replay_member(way, "Facing"))
			direction = Direction_Facing{replay_float(facing[0]), replay_float(facing[1])}
		}

		roof_, built := build_cloned(polygon, shape, direction)
		expected_some := !serde_json.value_is_null(output)
		if built != expected_some {
			return testing.expectf(
				t,
				false,
				"line %d (%s): a roof %v, not %v",
				line_number,
				test,
				built,
				expected_some,
			)
		}
		if !built {
			return true
		}
		defer roof_destroy(&roof_)

		outline_ := replay_rings(replay_member(output, "outline"))
		if !replay_rings_equal(roof_.outline[:], outline_) {
			return testing.expectf(
				t,
				false,
				"line %d (%s): the outline %v, not %v",
				line_number,
				test,
				roof_.outline,
				outline_,
			)
		}
		rises := replay_array(replay_member(output, "rises"))
		vertices := replay_array(replay_member(output, "vertices"))
		triangles := replay_array(replay_member(output, "triangles"))
		counts := [3]int{len(roof_.rises), len(roof_.vertices), len(roof_.triangles)}
		expected_counts := [3]int{len(rises), len(vertices), len(triangles)}
		if counts != expected_counts {
			return testing.expectf(t, false, "line %d (%s): %v, not %v", line_number, test, counts, expected_counts)
		}
		for rise_, i in roof_.rises {
			expected := f32(replay_float(rises[i]))
			if !testkit.golden_float(rise_, expected) {
				return testing.expectf(
					t,
					false,
					"line %d (%s), rise %d: %v, not %v",
					line_number,
					test,
					i,
					rise_,
					expected,
				)
			}
		}
		for vertex_, i in roof_.vertices {
			gradient := replay_array(replay_member(vertices[i], "gradient"))
			expected := Surface_Vertex {
				at       = replay_point(replay_member(vertices[i], "at")),
				fraction = f32(replay_float(replay_member(vertices[i], "fraction"))),
				gradient = {f32(replay_float(gradient[0])), f32(replay_float(gradient[1]))},
			}
			if vertex_.at != expected.at ||
			   !testkit.golden_float(vertex_.fraction, expected.fraction) ||
			   !testkit.golden_float(vertex_.gradient.x, expected.gradient.x) ||
			   !testkit.golden_float(vertex_.gradient.y, expected.gradient.y) {
				return testing.expectf(
					t,
					false,
					"line %d (%s), vertex %d: %v, not %v",
					line_number,
					test,
					i,
					vertex_,
					expected,
				)
			}
		}
		for triangle, i in roof_.triangles {
			if expected := replay_triangle(triangles[i]); triangle != expected {
				return testing.expectf(
					t,
					false,
					"line %d (%s), triangle %d: %v, not %v",
					line_number,
					test,
					i,
					triangle,
					expected,
				)
			}
		}
		// Only an overhanging roof has these.
		downward := replay_array(replay_member(output, "downward"))
		if len(roof_.downward) != len(downward) {
			return testing.expectf(
				t,
				false,
				"line %d (%s): %d of the normals, not %d, say whether they point down",
				line_number,
				test,
				len(roof_.downward),
				len(downward),
			)
		}
		for down, i in roof_.downward {
			if value, _ := downward[i].(bool); down != value {
				return testing.expectf(t, false, "line %d (%s): normal %d points down: %t", line_number, test, i, down)
			}
		}
		flat_cap := replay_array(replay_member(output, "flat_cap"))
		if len(roof_.flat_cap) != len(flat_cap) {
			return testing.expectf(
				t,
				false,
				"line %d (%s): a flat cap of %d triangles, not %d",
				line_number,
				test,
				len(roof_.flat_cap),
				len(flat_cap),
			)
		}
		for triangle, i in roof_.flat_cap {
			if expected := replay_triangle(flat_cap[i]); triangle != expected {
				return testing.expectf(
					t,
					false,
					"line %d (%s), the flat cap's triangle %d: %v, not %v",
					line_number,
					test,
					i,
					triangle,
					expected,
				)
			}
		}
		run_ := replay_float(replay_member(output, "run"))
		if !testkit.golden_float(roof_.run, run_) {
			return testing.expectf(t, false, "line %d (%s): the run %v, not %v", line_number, test, roof_.run, run_)
		}
		return true
	}

	// The member `key` of `v`, or null.
	replay_member :: proc(v: serde_json.Value, key: string) -> serde_json.Value {
		member, _ := serde_json.value_get(v, key)
		return member
	}

	replay_array :: proc(v: serde_json.Value) -> []serde_json.Value {
		array, _ := v.(serde_json.Array)
		return array[:]
	}

	replay_float :: proc(v: serde_json.Value) -> f64 {
		f, _ := serde_json.value_as_f64(v)
		return f
	}

	replay_triangle :: proc(v: serde_json.Value) -> [3]u32 {
		triangle: [3]u32
		for index, k in replay_array(v)[:3] {
			value, _ := serde_json.value_as_i64(index)
			triangle[k] = u32(value)
		}
		return triangle
	}

	replay_point :: proc(v: serde_json.Value) -> [2]i16 {
		coordinates := replay_array(v)
		x, _ := serde_json.value_as_i64(coordinates[0])
		y, _ := serde_json.value_as_i64(coordinates[1])
		return {i16(x), i16(y)}
	}

	// In temp memory.
	replay_rings :: proc(v: serde_json.Value) -> []mln_style.Geometry_Coordinates {
		rings := make([dynamic]mln_style.Geometry_Coordinates, context.temp_allocator)
		for points in replay_array(v) {
			ring_ := make(mln_style.Geometry_Coordinates, context.temp_allocator)
			for point in replay_array(points) {
				append(&ring_, replay_point(point))
			}
			append(&rings, ring_)
		}
		return rings[:]
	}

	replay_rings_equal :: proc(a, b: []mln_style.Geometry_Coordinates) -> bool {
		if len(a) != len(b) {
			return false
		}
		for ring_, i in a {
			if !slice.equal(ring_[:], b[i][:]) {
				return false
			}
		}
		return true
	}

	// Calls `replay` with each of the `count` cases of the corpus at `path` in the
	// package's testdata, until it fails for one. The lines `rounded` are left out
	// where the C library's sines aren't macOS's: a corner of theirs lies so close
	// to the middle of two tile units that the last bits decide its place.
	replay_corpus :: proc(
		t: ^testing.T,
		path: string,
		count: int,
		replay: proc(t: ^testing.T, line_number: int, replay_case: serde_json.Value) -> bool,
		rounded: []int = nil,
	) {
		file := testkit.package_file(path)
		text, read_err := os.read_entire_file(file, context.allocator)
		if read_err != nil {
			testing.expectf(t, false, "could not read %s: %v", file, os.error_string(read_err))
			return
		}
		defer delete(text)
		rest := string(text)
		line_number := 0
		for line in strings.split_lines_iterator(&rest) {
			line_number += 1
			doc: serde_json.Document
			defer serde_json.document_destroy(&doc)
			if err := serde_json.document_parse(&doc, line); err != nil {
				testing.expectf(t, false, "line %d is not JSON", line_number)
				return
			}
			if !testkit.GOLDEN_BITS && slice.contains(rounded, line_number) {
				log.infof(
					"skipping line %d of %s: the last bits of macOS's sines decide its corners",
					line_number,
					path,
				)
				continue
			}
			if !replay(t, line_number, doc.root) {
				return
			}
			free_all(context.temp_allocator)
		}
		testing.expect_value(t, line_number, count)
	}

	// Returns memory from `allocator`; free it with `roof_destroy`.
	roof_clone :: proc(self: ^Roof, allocator := context.allocator) -> Roof {
		outline := make([dynamic]mln_style.Geometry_Coordinates, 0, len(self.outline), allocator)
		for ring in self.outline {
			append(&outline, slice.clone_to_dynamic(ring[:], allocator))
		}
		return {
			outline = outline,
			rises = slice.clone_to_dynamic(self.rises[:], allocator),
			vertices = slice.clone_to_dynamic(self.vertices[:], allocator),
			downward = slice.clone_to_dynamic(self.downward[:], allocator),
			flat_cap = slice.clone_to_dynamic(self.flat_cap[:], allocator),
			triangles = slice.clone_to_dynamic(self.triangles[:], allocator),
			run = self.run,
		}
	}

	roof_equal :: proc(a, b: ^Roof) -> bool {
		if len(a.outline) != len(b.outline) {
			return false
		}
		for ring, i in a.outline {
			if !slice.equal(ring[:], b.outline[i][:]) {
				return false
			}
		}
		if !slice.equal(a.rises[:], b.rises[:]) {
			return false
		}
		if len(a.vertices) != len(b.vertices) {
			return false
		}
		if !slice.equal(a.downward[:], b.downward[:]) || !slice.equal(a.flat_cap[:], b.flat_cap[:]) {
			return false
		}
		for i in 0 ..< len(a.vertices) {
			// Copies, so that a NaN differs from itself.
			x, y := a.vertices[i], b.vertices[i]
			if x != y {
				return false
			}
		}
		x, y := a.run, b.run
		return slice.equal(a.triangles[:], b.triangles[:]) && x == y
	}
}
