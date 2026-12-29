#+test
#+private file
package mln_builtins

@(require) import "core:os" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "core:slice" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "core:strings" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "core:testing" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import mln_engine "mln:engine" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import mln_style "mln:style" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "mln:support" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "mln:support/testkit" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import serde_json "mln:third_party/serde_json" // feature: layer-fill, layer-fill-extrusion, layer-heatmap

when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
	// `EXTENT` as a tile coordinate.
	E :: i16(mln_style.EXTENT)

	p :: proc(x, y: i16) -> mln_style.Geometry_Coordinate {
		return {x, y}
	}

	// The caller frees the mesh with `subdivided_polygon_destroy`.
	subdivide :: proc(
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		tile: mln_style.Canonical_Tile_ID,
		granularity: u32,
	) -> Subdivided_Polygon {
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		return subdivide_polygon(polygon, tile, granularity, true, &tessellator)
	}

	// Twice the signed area of a triangle of `vertices`.
	signed_area :: proc(vertices: [][2]i16, triangle: [3]u32) -> f64 {
		corners: [3][2]f64
		for &corner, k in corners {
			vertex := vertices[triangle[k]]
			corner = ([2]f64)(vertex)
		}
		a, b, c_ := corners[0], corners[1], corners[2]
		return (b[0] - a[0]) * (c_[1] - a[1]) - (b[1] - a[1]) * (c_[0] - a[0])
	}

	total_area :: proc(r: ^Subdivided_Polygon) -> f64 {
		sum := 0.0
		for triangle in r.triangles {
			sum += abs(signed_area(r.vertices[:], triangle)) / 2.0
		}
		return sum
	}

	// Asserts that the mesh covers `area` with triangles all wound the same way.
	assert_covers :: proc(t: ^testing.T, r: ^Subdivided_Polygon, area: f64) {
		testkit.expect_ulps_eq(t, area, total_area(r))
		for triangle in r.triangles {
			testing.expect(t, signed_area(r.vertices[:], triangle) < 0.0)
		}
	}

	Edge :: [2]u32

	edge_make :: proc(a, b: u32) -> Edge {
		return {min(a, b), max(a, b)}
	}

	// The caller frees the map with `delete`.
	edge_counts :: proc(r: ^Subdivided_Polygon) -> map[Edge]i32 {
		edges := make(map[Edge]i32)
		for triangle in r.triangles {
			for k in 0 ..< 3 {
				edges[edge_make(triangle[k], triangle[(k + 1) % 3])] += 1
			}
		}
		return edges
	}

	// Every triangle with an edge on the tile's polar side gets its own quad up
	// to the pole, and a polygon that reaches past that side has triangles on
	// both sides of it, so edges into a pole and edges along that side are
	// shared more than twice and are not part of the outline.
	touches_pole :: proc(r: ^Subdivided_Polygon, edge: Edge) -> bool {
		y0 := r.vertices[edge[0]].y
		y1 := r.vertices[edge[1]].y
		at_pole :: proc(y: i16) -> bool {
			return y == mln_engine.GLOBE_NORTH_POLE_Y || y == mln_engine.GLOBE_SOUTH_POLE_Y
		}
		if at_pole(y0) || at_pole(y1) {
			return true
		}
		if y0 != y1 {
			return false
		}
		has_vertex_at :: proc(r: ^Subdivided_Polygon, pole: i16) -> bool {
			for vertex in r.vertices {
				if vertex.y == pole {
					return true
				}
			}
			return false
		}
		return(
			(y0 == 0 && has_vertex_at(r, mln_engine.GLOBE_NORTH_POLE_Y)) ||
			(y0 == E && has_vertex_at(r, mln_engine.GLOBE_SOUTH_POLE_Y)) \
		)
	}

	// Asserts that the mesh is watertight: no vertex twice, every interior edge
	// shared by exactly two triangles, no T-junctions, and the lines exactly
	// the exposed edges. At zoom 0 the triangles left and right of the tile are
	// dropped, which exposes cut edges that were never outline, so a mesh
	// `clipped_at_zoom_zero` skips that last comparison, as does one built
	// without outlines.
	assert_watertight :: proc(t: ^testing.T, r: ^Subdivided_Polygon, clipped_at_zoom_zero: bool) {
		seen := make(map[[2]i16]struct{})
		defer delete(seen)
		for vertex, i in r.vertices {
			testing.expectf(t, vertex not_in seen, "duplicate vertex %d", i)
			seen[vertex] = {}
		}

		edges := edge_counts(r)
		defer delete(edges)
		for edge, count in edges {
			testing.expectf(
				t,
				count <= 2 || touches_pole(r, edge),
				"edge %v-%v is shared by %d triangles",
				r.vertices[edge[0]],
				r.vertices[edge[1]],
				count,
			)
		}

		// A T-junction is a boundary edge with a vertex strictly inside it.
		for edge, count in edges {
			if count != 1 {
				continue
			}
			ends: [2][2]f64
			for &end, k in ends {
				vertex := r.vertices[edge[k]]
				end = ([2]f64)(vertex)
			}
			a, b := ends[0], ends[1]
			for vertex, v in r.vertices {
				if v == int(edge[0]) || v == int(edge[1]) {
					continue
				}
				px, py := f64(vertex.x), f64(vertex.y)
				cross := (b[0] - a[0]) * (py - a[1]) - (b[1] - a[1]) * (px - a[0])
				dot := (px - a[0]) * (b[0] - a[0]) + (py - a[1]) * (b[1] - a[1])
				len2 := support.powi(b[0] - a[0], 2) + support.powi(b[1] - a[1], 2)
				testing.expectf(t, cross != 0.0 || dot <= 0.0 || dot >= len2, "T-junction at %v", vertex)
			}
		}

		if clipped_at_zoom_zero || len(r.lines) == 0 {
			return
		}
		exposed := make(map[Edge]struct{})
		defer delete(exposed)
		for edge, count in edges {
			if count == 1 && !touches_pole(r, edge) {
				exposed[edge] = {}
			}
		}
		outline := make(map[Edge]struct{})
		defer delete(outline)
		for pair in r.lines {
			edge := edge_make(pair[0], pair[1])
			if !touches_pole(r, edge) {
				testing.expectf(t, edge not_in outline, "outline edge %d-%d twice", edge[0], edge[1])
				outline[edge] = {}
			}
		}
		// The exposed edges are the outline's.
		testing.expect_value(t, len(outline), len(exposed))
		for edge in exposed {
			testing.expectf(t, edge in outline, "exposed edge %d-%d is not in the outline", edge[0], edge[1])
		}
	}

	// The caller frees the set with `delete`.
	y_coordinates :: proc(r: ^Subdivided_Polygon) -> map[i16]struct{} {
		ys := make(map[i16]struct{})
		for vertex in r.vertices {
			ys[vertex.y] = {}
		}
		return ys
	}

	@(test)
	layers__subdivision__tests__granularity_halves_each_zoom_down_to_its_minimum :: proc(t: ^testing.T) {
		testkit.begin(t)
		fill := mln_style.subdivision_granularity_expression_make(128, 2)
		surface := mln_style.subdivision_granularity_expression_with_surface_granularity(fill, 32)
		at :: mln_style.subdivision_granularity_expression_granularity_for_zoom_level
		testing.expect_value(t, at(fill, 0), 128)
		testing.expect_value(t, at(fill, 1), 64)
		testing.expect_value(t, at(fill, 6), 2)
		testing.expect_value(t, at(fill, 12), 2)
		testing.expect_value(t, at(mln_style.subdivision_granularity_expression_make(0, 0), 3), 1)
		// Past the surface granularity, each halving takes two zooms.
		testing.expect_value(t, at(surface, 2), 32)
		testing.expect_value(t, at(surface, 4), 8)
		testing.expect_value(t, at(surface, 5), 8)
		testing.expect_value(t, at(surface, 6), 4)
		testing.expect_value(t, at(surface, 7), 4)
		testing.expect_value(t, at(surface, 8), 2)
		testing.expect_value(t, at(surface, max(u8)), 2)
	}

	@(test)
	layers__subdivision__tests__a_granularity_of_one_keeps_the_polygon :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygon := square(0, 0, 20000, 20000)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		result := subdivide(&polygon, mln_style.canonical_tile_id_make(3, 1, 1), 1)
		defer subdivided_polygon_destroy(&result)
		testing.expectf(
			t,
			slice.equal(result.vertices[:], [][2]i16{p(0, 0), p(20000, 0), p(20000, 20000), p(0, 20000)}),
			"%v",
			result.vertices[:],
		)
		testing.expect_value(t, len(result.triangles), 2)
		assert_covers(t, &result, 20000.0 * 20000.0)
		testing.expectf(
			t,
			slice.equal(result.lines[:], [][2]u32{{0, 1}, {1, 2}, {2, 3}, {3, 0}}),
			"%v",
			result.lines[:],
		)
		assert_watertight(t, &result, false)
	}

	@(test)
	layers__subdivision__tests__subdivision_splits_on_cell_boundaries_and_keeps_the_area :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygon := square(0, 0, E, E)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		result := subdivide(&polygon, mln_style.canonical_tile_id_make(3, 1, 1), 4)
		defer subdivided_polygon_destroy(&result)
		// A 4x4 grid: 25 vertices, 32 triangles, 16 outline edges.
		testing.expect_value(t, len(result.vertices), 25)
		testing.expect_value(t, len(result.triangles), 32)
		testing.expect_value(t, len(result.lines), 16)
		assert_covers(t, &result, f64(mln_style.EXTENT) * f64(mln_style.EXTENT))
		assert_watertight(t, &result, false)
	}

	@(test)
	layers__subdivision__tests__border_strips_extend_each_edge_of_a_fill_that_ends_at_the_tile_border :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		tile := mln_style.canonical_tile_id_make(9, 255, 149)
		polygon := square(0, 0, E, E)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		result := subdivide(&polygon, tile, 4)
		defer subdivided_polygon_destroy(&result)
		add_tile_border_strips(&result, tile, TILE_BORDER_STRIP_WIDTH)

		// The grid's 32 triangles, two more for each of its 16 cell edges on the
		// border, and five outer vertices a side.
		testing.expect_value(t, len(result.triangles), 64)
		outside :: proc(c_: i16) -> bool {
			return c_ == -TILE_BORDER_STRIP_WIDTH || c_ == E + TILE_BORDER_STRIP_WIDTH
		}
		outer_vertices := 0
		for vertex in result.vertices {
			if outside(vertex.x) || outside(vertex.y) {
				outer_vertices += 1
			}
		}
		testing.expect_value(t, outer_vertices, 20)
		width := f64(TILE_BORDER_STRIP_WIDTH)
		assert_covers(t, &result, f64(mln_style.EXTENT) * f64(mln_style.EXTENT) + 4.0 * f64(mln_style.EXTENT) * width)
	}

	@(test)
	layers__subdivision__tests__border_strips_go_only_where_the_fill_ends_on_a_border_with_a_neighbor :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		full := square(0, 0, E, E)
		defer mln_style.tile_feature_geometry_collection_destroy(&full)
		buffered := square(-128, -128, E + 128, E + 128)
		defer mln_style.tile_feature_geometry_collection_destroy(&buffered)
		inner := square(1000, 1000, 3000, 3000)
		defer mln_style.tile_feature_geometry_collection_destroy(&inner)
		mid_latitude := mln_style.canonical_tile_id_make(9, 255, 149)
		Case :: struct {
			tile:    mln_style.Canonical_Tile_ID,
			polygon: ^mln_style.Tile_Feature_Geometry_Collection,
			// The sides with a strip: north, south, west, east.
			sides:   [4]bool,
		}
		for c_ in ([]Case {
				{mid_latitude, &full, {true, true, true, true}},
				// A fill that goes on past the border has triangles beyond it.
				{mid_latitude, &buffered, {}},
				{mid_latitude, &inner, {}},
				// Pole borders have no neighbor.
				{mln_style.canonical_tile_id_make(1, 0, 0), &full, {false, true, true, true}},
				{mln_style.canonical_tile_id_make(1, 1, 1), &full, {true, false, true, true}},
				// The zoom 0 tile's sides are the poles and the antimeridian.
				{mln_style.canonical_tile_id_make(0, 0, 0), &full, {}},
			}) {
			result := subdivide(c_.polygon, c_.tile, 4)
			defer subdivided_polygon_destroy(&result)
			add_tile_border_strips(&result, c_.tile, TILE_BORDER_STRIP_WIDTH)
			near, far := -TILE_BORDER_STRIP_WIDTH, E + TILE_BORDER_STRIP_WIDTH
			found: [4]bool
			for vertex in result.vertices {
				found[0] |= vertex.y == near
				found[1] |= vertex.y == far
				found[2] |= vertex.x == near
				found[3] |= vertex.x == far
			}
			testing.expectf(
				t,
				found == c_.sides,
				"%v, %v: %v, not %v",
				c_.tile,
				c_.polygon.rings[0][0],
				found,
				c_.sides,
			)
		}
	}

	@(test)
	layers__subdivision__tests__pole_tiles_get_quads_up_to_their_pole :: proc(t: ^testing.T) {
		testkit.begin(t)
		full := square(0, 0, E, E)
		defer mln_style.tile_feature_geometry_collection_destroy(&full)
		Case :: struct {
			tile:         mln_style.Canonical_Tile_ID,
			north, south: bool,
		}
		for c_ in ([]Case{{mln_style.canonical_tile_id_make(1, 0, 0), true, false}, {mln_style.canonical_tile_id_make(1, 0, 1), false, true}, {mln_style.canonical_tile_id_make(2, 1, 1), false, false}}) {
			result := subdivide(&full, c_.tile, 2)
			defer subdivided_polygon_destroy(&result)
			ys := y_coordinates(&result)
			defer delete(ys)
			north, south := mln_engine.GLOBE_NORTH_POLE_Y in ys, mln_engine.GLOBE_SOUTH_POLE_Y in ys
			testing.expectf(t, north == c_.north && south == c_.south, "%v: %v, %v", c_.tile, north, south)
			assert_watertight(t, &result, false)
		}
	}

	@(test)
	layers__subdivision__tests__pole_caps_reach_the_pole_where_the_input_touched_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The polygon's corner sits on the north pole row, so it is moved off it
		// before the caps are built; the cap at that corner's x still needs a
		// vertex on the pole itself.
		polygon := collection(
			{{{0, mln_engine.GLOBE_NORTH_POLE_Y}, {E, 0}, {E, E}, {0, E}, {0, mln_engine.GLOBE_NORTH_POLE_Y}}},
		)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		result := subdivide(&polygon, mln_style.canonical_tile_id_make(1, 0, 0), 64)
		defer subdivided_polygon_destroy(&result)
		reaches_the_pole := false
		for triangle in result.triangles {
			has :: proc(r: ^Subdivided_Polygon, triangle: [3]u32, vertex: [2]i16) -> bool {
				for i in triangle {
					if r.vertices[i] == vertex {
						return true
					}
				}
				return false
			}
			if has(&result, triangle, p(0, 0)) && has(&result, triangle, p(0, mln_engine.GLOBE_NORTH_POLE_Y)) {
				reaches_the_pole = true
				break
			}
		}
		testing.expect(t, reaches_the_pole)
	}

	@(test)
	layers__subdivision__tests__zoom_zero_drops_geometry_outside_the_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		wide := square(-2000, 1000, E + 2000, 2000)
		defer mln_style.tile_feature_geometry_collection_destroy(&wide)
		result := subdivide(&wide, mln_style.canonical_tile_id_make(0, 0, 0), 8)
		defer subdivided_polygon_destroy(&result)
		// A triangle with any vertex in the buffer is a wrapped copy of geometry
		// the tile itself draws.
		for triangle in result.triangles {
			for index in triangle {
				testing.expect(t, 0 <= result.vertices[index].x && result.vertices[index].x <= E)
			}
		}
		for line in result.lines {
			for index in line {
				testing.expect(t, 0 <= result.vertices[index].x && result.vertices[index].x <= E)
			}
		}
		assert_watertight(t, &result, true)
	}

	@(test)
	layers__subdivision__tests__a_world_polygon_with_a_buffer_subdivides_watertight :: proc(t: ^testing.T) {
		testkit.begin(t)
		BUFFER :: i16(512)
		world := square(-BUFFER, -BUFFER, E + BUFFER, E + BUFFER)
		defer mln_style.tile_feature_geometry_collection_destroy(&world)
		for z in ([]u8{0, 1}) {
			result := subdivide(&world, mln_style.canonical_tile_id_make(z, 0, 0), u32(128) >> z)
			defer subdivided_polygon_destroy(&result)
			assert_watertight(t, &result, z == 0)
		}
	}

	@(test)
	layers__subdivision__tests__a_vertex_line_gets_a_vertex_on_each_cell_boundary_it_crosses :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_subdivided :: proc(
			t: ^testing.T,
			line: [][2]i16,
			granularity: u32,
			is_ring: bool,
			expected: [][2]i16,
			loc := #caller_location,
		) {
			subdivided := subdivide_vertex_line(line, granularity, is_ring)
			defer delete(subdivided)
			testing.expectf(t, slice.equal(subdivided[:], expected), "%v, not %v", subdivided[:], expected, loc = loc)
		}
		half, quarter := E / 2, E / 4
		expect_subdivided(t, {p(0, 0), p(E, 0)}, 1, false, {p(0, 0), p(E, 0)})
		expect_subdivided(
			t,
			{p(0, 0), p(E, 0)},
			4,
			false,
			{p(0, 0), p(quarter, 0), p(half, 0), p(half + quarter, 0), p(E, 0)},
		)
		expect_subdivided(t, {p(0, 0), p(E, E)}, 2, false, {p(0, 0), p(half, half), p(E, E)})
		// A ring closes back at its start.
		expect_subdivided(t, {p(0, 0), p(E, 0), p(E, E)}, 1, true, {p(0, 0), p(E, 0), p(E, E), p(0, 0)})
	}

	// The replay oracle's corpora: what the render suite subdivides and extends
	// makes the oracle's meshes and lines.
	@(test)
	port__layers__subdivision__replay_subdivide_polygon :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "subdivide_polygon", 416, proc(input, output: serde_json.Value) -> bool {
			polygon := replay_polygon(replay_member(input, "polygon"))
			tessellator := tessellator_default()
			defer tessellator_destroy(&tessellator)
			outline, _ := serde_json.value_as_bool(replay_member(input, "outline"))
			mesh := subdivide_polygon(
				&polygon,
				replay_canonical(replay_member(input, "canonical")),
				replay_u32(replay_member(input, "granularity")),
				outline,
				&tessellator,
			)
			defer subdivided_polygon_destroy(&mesh)
			expected := replay_mesh(output)
			return subdivided_polygon_equal(&mesh, &expected)
		})
	}

	@(test)
	port__layers__subdivision__replay_subdivide_polygon_grid :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "subdivide_polygon_grid", 10, proc(input, output: serde_json.Value) -> bool {
			polygon := replay_polygon(replay_member(input, "polygon"))
			tessellator := tessellator_default()
			defer tessellator_destroy(&tessellator)
			outline, _ := serde_json.value_as_bool(replay_member(input, "outline"))
			mesh := subdivide_polygon_grid(
				&polygon,
				replay_u32(replay_member(input, "granularity")),
				outline,
				&tessellator,
			)
			defer subdivided_polygon_destroy(&mesh)
			expected := replay_mesh(output)
			return subdivided_polygon_equal(&mesh, &expected)
		})
	}

	@(test)
	port__layers__subdivision__replay_subdivide_triangles :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "subdivide_triangles", 3, proc(input, output: serde_json.Value) -> bool {
			points := replay_points(replay_member(input, "points"))
			triangles := replay_indices(3, replay_member(input, "triangles"))
			mesh, sources := subdivide_triangles(
				points[:],
				triangles[:],
				replay_canonical(replay_member(input, "canonical")),
				replay_u32(replay_member(input, "granularity")),
			)
			defer subdivided_polygon_destroy(&mesh)
			defer delete(sources)
			expected := replay_mesh(replay_member(output, "mesh"))
			expected_sources := make([dynamic]u32, context.temp_allocator)
			for source in replay_array(replay_member(output, "sources")) {
				append(&expected_sources, replay_u32(source))
			}
			return subdivided_polygon_equal(&mesh, &expected) && slice.equal(sources[:], expected_sources[:])
		})
	}

	@(test)
	port__layers__subdivision__replay_add_tile_border_strips :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "add_tile_border_strips", 127, proc(input, output: serde_json.Value) -> bool {
			from := replay_mesh(replay_member(input, "mesh"))
			mesh := subdivided_polygon_clone(&from)
			defer subdivided_polygon_destroy(&mesh)
			width, _ := serde_json.value_as_i64(replay_member(input, "width"))
			add_tile_border_strips(&mesh, replay_canonical(replay_member(input, "canonical")), i16(width))
			expected := replay_mesh(output)
			return subdivided_polygon_equal(&mesh, &expected)
		})
	}

	@(test)
	port__layers__subdivision__replay_subdivide_vertex_line :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "subdivide_vertex_line", 550, proc(input, output: serde_json.Value) -> bool {
			line := replay_points(replay_member(input, "line"))
			is_ring, _ := serde_json.value_as_bool(replay_member(input, "is_ring"))
			subdivided := subdivide_vertex_line(line[:], replay_u32(replay_member(input, "granularity")), is_ring)
			defer delete(subdivided)
			expected := replay_points(output)
			return slice.equal(subdivided[:], expected[:])
		})
	}

	// Calls `replay` with each case of the replay oracle's corpus of `function`
	// (testdata/replay/<function>.md), which holds `count`, until one fails.
	replay_corpus :: proc(
		t: ^testing.T,
		function: string,
		count: int,
		replay: proc(input, output: serde_json.Value) -> bool,
	) {
		path := testkit.package_file(
			strings.concatenate({"testdata/replay/", function, ".jsonl"}, context.temp_allocator),
		)
		text, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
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
			if !replay(replay_member(doc.root, "in"), replay_member(doc.root, "out")) {
				test, _ := serde_json.value_as_str(replay_member(doc.root, "test"))
				testing.expectf(t, false, "line %d (%s): the results differ", line_number, test)
				return
			}
			free_all(context.temp_allocator)
		}
		testing.expect_value(t, line_number, count)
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

	replay_u32 :: proc(v: serde_json.Value) -> u32 {
		i, _ := serde_json.value_as_i64(v)
		return u32(i)
	}

	replay_canonical :: proc(v: serde_json.Value) -> mln_style.Canonical_Tile_ID {
		parts := replay_array(v)
		return mln_style.canonical_tile_id_make(u8(replay_u32(parts[0])), replay_u32(parts[1]), replay_u32(parts[2]))
	}

	// These return temp memory.
	replay_points :: proc(v: serde_json.Value) -> mln_style.Geometry_Coordinates {
		points := make(mln_style.Geometry_Coordinates, context.temp_allocator)
		for point in replay_array(v) {
			pair := replay_array(point)
			x, _ := serde_json.value_as_i64(pair[0])
			y, _ := serde_json.value_as_i64(pair[1])
			append(&points, p(i16(x), i16(y)))
		}
		return points
	}

	replay_polygon :: proc(v: serde_json.Value) -> mln_style.Tile_Feature_Geometry_Collection {
		polygon := mln_style.tile_feature_geometry_collection_make(context.temp_allocator)
		for ring in replay_array(v) {
			append(&polygon.rings, replay_points(ring))
		}
		return polygon
	}

	replay_indices :: proc($N: int, v: serde_json.Value) -> [dynamic][N]u32 {
		lists := make([dynamic][N]u32, context.temp_allocator)
		for from in replay_array(v) {
			list: [N]u32
			for index, k in replay_array(from) {
				list[k] = replay_u32(index)
			}
			append(&lists, list)
		}
		return lists
	}

	replay_mesh :: proc(v: serde_json.Value) -> Subdivided_Polygon {
		return {
			vertices = replay_points(replay_member(v, "vertices")),
			triangles = replay_indices(3, replay_member(v, "triangles")),
			lines = replay_indices(2, replay_member(v, "lines")),
		}
	}
}

// Returns memory from `allocator`; free it with `subdivided_polygon_destroy`.
subdivided_polygon_clone :: proc(self: ^Subdivided_Polygon, allocator := context.allocator) -> Subdivided_Polygon {
	return {
		vertices = slice.clone_to_dynamic(self.vertices[:], allocator),
		triangles = slice.clone_to_dynamic(self.triangles[:], allocator),
		lines = slice.clone_to_dynamic(self.lines[:], allocator),
	}
}

subdivided_polygon_equal :: proc(a, b: ^Subdivided_Polygon) -> bool {
	return(
		slice.equal(a.vertices[:], b.vertices[:]) &&
		slice.equal(a.triangles[:], b.triangles[:]) &&
		slice.equal(a.lines[:], b.lines[:]) \
	)
}
