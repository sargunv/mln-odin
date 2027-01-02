#+test
#+private file
package mln_builtins

@(require) import "core:log" // feature: layer-fill
@(require) import "core:math/linalg" // feature: layer-fill
@(require) import "core:os" // feature: layer-fill
@(require) import "core:slice" // feature: layer-fill
@(require) import "core:testing" // feature: layer-fill
@(require) import mln_engine "mln:engine" // feature: layer-fill
@(require) import mln_style "mln:style" // feature: layer-fill
@(require) import "mln:support" // feature: layer-fill
@(require) import "mln:support/testkit" // feature: layer-fill
@(require) import geo_types "mln:third_party/geo_types" // feature: layer-fill
@(require) import mlt_core "mln:third_party/mlt_core" // feature: layer-fill
@(require) import mln_wire "mln:wire" // feature: layer-fill

// Outside the `when`: the package has a `Line` that a declaration in a `when` may
// not shadow (`-vet-when-shadowing`), though a file's own may.
Line :: [4]i16

when FEATURE_LAYER_FILL {
	// `EXTENT` as a tile coordinate.
	EXTENT_I16 :: i16(mln_style.EXTENT)

	p :: proc(x, y: i16) -> mln_style.Geometry_Coordinate {
		return {x, y}
	}

	Triangle :: [6]i16

	// The buffers of a fill bucket.
	//
	// Free it with `buffers_destroy`.
	Buffers :: struct {
		fill_vertices:       [dynamic]Fill_Layout_Vertex, // Owned.
		fill_indexes:        [dynamic]u16, // Owned.
		fill_segments:       [dynamic]Segment_Base, // Owned.
		basic_line_indexes:  [dynamic]u16, // Owned.
		basic_line_segments: [dynamic]Segment_Base, // Owned.
		outline_ends:        [dynamic]Fill_Layout_Vertex, // Owned.
	}

	buffers_destroy :: proc(self: ^Buffers) {
		delete(self.fill_vertices)
		delete(self.fill_indexes)
		delete(self.fill_segments)
		delete(self.basic_line_indexes)
		delete(self.basic_line_segments)
		delete(self.outline_ends)
		self^ = {}
	}

	// Orders by each number in turn.
	line_less :: proc(a, b: Line) -> bool {
		for i in 0 ..< len(a) {
			if a[i] != b[i] {
				return a[i] < b[i]
			}
		}
		return false
	}

	// Adds the polygons of `geometry` to fresh buffers, and checks that the
	// outline's instances draw the segments its lines do. Free them with
	// `buffers_destroy`.
	generate :: proc(
		t: ^testing.T,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		canonical: mln_style.Canonical_Tile_ID,
		granularity: u32,
		loc := #caller_location,
	) -> Buffers {
		buffers: Buffers
		fill_buffers := Fill_Buffers {
			vertices = &buffers.fill_vertices,
			triangles = Indexed{indexes = &buffers.fill_indexes, segments = &buffers.fill_segments},
			lines = Indexed{indexes = &buffers.basic_line_indexes, segments = &buffers.basic_line_segments},
			arcs = nil,
		}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		fill_buffers_add_polygons(&fill_buffers, geometry, canonical, granularity, &tessellator)
		buffers.outline_ends = outline_ends(
			buffers.fill_vertices[:],
			buffers.basic_line_indexes[:],
			buffers.basic_line_segments[:],
		)
		lines := make([dynamic]Line, context.temp_allocator)
		for line in drawn_lines(t, buffers.fill_vertices[:], buffers.basic_line_indexes[:], buffers.basic_line_segments[:]) {
			if line[0] != line[2] || line[1] != line[3] {
				append(&lines, line)
			}
		}
		support.sort_unstable_by(lines[:], line_less)
		testing.expect(
			t,
			slice.equal(lines[:], instanced_lines(t, &buffers)),
			"the outline's instances draw other segments than its lines",
			loc = loc,
		)
		return buffers
	}

	// The segments of the outline's instances, one from each vertex to its
	// outline end, sorted. In temp memory.
	instanced_lines :: proc(t: ^testing.T, buffers: ^Buffers) -> []Line {
		testing.expect_value(t, len(buffers.fill_vertices), len(buffers.outline_ends))
		lines := make([dynamic]Line, context.temp_allocator)
		for vertex, i in buffers.fill_vertices[:min(len(buffers.fill_vertices), len(buffers.outline_ends))] {
			end := buffers.outline_ends[i]
			if vertex != end {
				append(&lines, Line{vertex.a1[0], vertex.a1[1], end.a1[0], end.a1[1]})
			}
		}
		support.sort_unstable_by(lines[:], line_less)
		return lines[:]
	}

	// The triangles and lines a draw of every segment fetches, in order. In temp
	// memory.
	drawn_triangles :: proc(
		t: ^testing.T,
		vertices: []Fill_Layout_Vertex,
		indexes: []u16,
		segments: []Segment_Base,
	) -> []Triangle {
		triangles := make([dynamic]Triangle, context.temp_allocator)
		for segment in segments {
			testing.expect(t, segment.vertex_length <= MAX_SEGMENT_VERTICES)
			for i := segment.index_offset; i + 3 <= segment.index_offset + segment.index_length; i += 3 {
				triangle: Triangle
				for k in 0 ..< 3 {
					index := int(indexes[i + k])
					testing.expect(t, index < segment.vertex_length, "an index past its segment's vertices")
					position := vertices[segment.vertex_offset + index].a1
					triangle[k * 2] = position[0]
					triangle[k * 2 + 1] = position[1]
				}
				append(&triangles, triangle)
			}
		}
		return triangles[:]
	}

	drawn_lines :: proc(
		t: ^testing.T,
		vertices: []Fill_Layout_Vertex,
		indexes: []u16,
		segments: []Segment_Base,
	) -> []Line {
		lines := make([dynamic]Line, context.temp_allocator)
		for segment in segments {
			testing.expect(t, segment.vertex_length <= MAX_SEGMENT_VERTICES)
			for i := segment.index_offset; i + 2 <= segment.index_offset + segment.index_length; i += 2 {
				a := vertices[segment.vertex_offset + int(indexes[i])].a1
				b := vertices[segment.vertex_offset + int(indexes[i + 1])].a1
				append(&lines, Line{a[0], a[1], b[0], b[1]})
			}
		}
		return lines[:]
	}

	// In temp memory.
	mesh_triangles :: proc(mesh: ^Subdivided_Polygon) -> []Triangle {
		triangles := make([]Triangle, len(mesh.triangles), context.temp_allocator)
		for corners, i in mesh.triangles {
			a, b, c := mesh.vertices[corners[0]], mesh.vertices[corners[1]], mesh.vertices[corners[2]]
			triangles[i] = {a.x, a.y, b.x, b.y, c.x, c.y}
		}
		return triangles
	}

	// In temp memory.
	mesh_lines :: proc(mesh: ^Subdivided_Polygon) -> []Line {
		lines := make([]Line, len(mesh.lines), context.temp_allocator)
		for ends, i in mesh.lines {
			a, b := mesh.vertices[ends[0]], mesh.vertices[ends[1]]
			lines[i] = {a.x, a.y, b.x, b.y}
		}
		return lines
	}

	any_line_outside_tile_x :: proc(lines: []Line) -> bool {
		for line in lines {
			for x in ([2]i16{line[0], line[2]}) {
				if x < 0 || i32(x) > mln_style.EXTENT {
					return true
				}
			}
		}
		return false
	}

	// The geometry of these rings of points. Free it with
	// `mln_style.tile_feature_geometry_collection_destroy`.
	geometry_of :: proc(rings: [][]mln_style.Geometry_Coordinate) -> mln_style.Tile_Feature_Geometry_Collection {
		copies := make([dynamic]mln_style.Geometry_Coordinates, 0, len(rings))
		for points in rings {
			append(&copies, slice.clone_to_dynamic(points))
		}
		return mln_style.Tile_Feature_Geometry_Collection{rings = copies}
	}

	// Makes `geometry` carry all of `triangles`.
	set_triangles :: proc(geometry: ^mln_style.Tile_Feature_Geometry_Collection, triangles: []u32) {
		mln_style.tile_feature_geometry_collection_set_triangles(geometry, slice.clone_to_dynamic(triangles))
	}

	@(test)
	layers__fill__mesh__tests__the_zoom_zero_globe_outline_stays_inside_the_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		wide := square(-2000, 1000, EXTENT_I16 + 2000, 2000)
		defer mln_style.tile_feature_geometry_collection_destroy(&wide)
		for zoom in ([2]u8{0, 1}) {
			buffers := generate(t, &wide, mln_style.canonical_tile_id_make(zoom, 0, 0), 8)
			defer buffers_destroy(&buffers)
			lines := drawn_lines(
				t,
				buffers.fill_vertices[:],
				buffers.basic_line_indexes[:],
				buffers.basic_line_segments[:],
			)
			testing.expect(t, len(lines) != 0)
			// Only the zoom 0 tile wraps onto itself; every other zoom keeps the
			// outline of its buffer.
			testing.expectf(t, (zoom != 0) == any_line_outside_tile_x(lines), "zoom %d", zoom)
		}
	}

	// MLT tiles carry triangles made for the flat tile: the globe subdivides the
	// polygon instead, outline included, exactly as it does a polygon without
	// them, while Mercator keeps the tile's own triangles.
	@(test)
	layers__fill__mesh__tests__the_globe_subdivides_pretessellated_polygons :: proc(t: ^testing.T) {
		testkit.begin(t)
		TRIANGLES :: [6]u32{0, 1, 2, 0, 2, 3}
		// How many vertices, triangle indexes and outline indexes the fill gets.
		counts :: proc(
			t: ^testing.T,
			geometry: ^mln_style.Tile_Feature_Geometry_Collection,
			granularity: u32,
		) -> [3]int {
			buffers := generate(t, geometry, mln_style.canonical_tile_id_make(1, 0, 0), granularity)
			defer buffers_destroy(&buffers)
			return {len(buffers.fill_vertices), len(buffers.fill_indexes), len(buffers.basic_line_indexes)}
		}
		triangles := TRIANGLES
		pretessellated := square(1000, 1000, 7000, 7000)
		defer mln_style.tile_feature_geometry_collection_destroy(&pretessellated)
		set_triangles(&pretessellated, triangles[:])
		plain := square(1000, 1000, 7000, 7000)
		defer mln_style.tile_feature_geometry_collection_destroy(&plain)
		testing.expect_value(t, counts(t, &plain, 8), counts(t, &pretessellated, 8))
		flat := counts(t, &pretessellated, 1)
		testing.expect_value(t, flat[0], 5)
		testing.expect_value(t, flat[1], len(TRIANGLES))
	}

	@(test)
	layers__fill__mesh__tests__a_subdivided_polygon_beyond_the_index_limit_splits_across_segments :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// A comb of 400 teeth hanging from a thin bar: 800 vertical edges each
		// crossing 127 cell rows need more vertices than a 16-bit index space
		// holds, so the fill spreads them over several segments, each within its
		// indexes, which together draw every triangle and outline of the
		// polygon subdivided at the granularity it asks for, once.
		TEETH :: i16(400)
		STEP :: EXTENT_I16 / (TEETH * 2)
		BAR :: EXTENT_I16 - STEP
		comb := make([dynamic]mln_style.Geometry_Coordinate, context.temp_allocator)
		for i in i16(0) ..< TEETH {
			x0 := i * 2 * STEP
			x1 := x0 + STEP
			append(&comb, p(x0, BAR))
			append(&comb, p(x0, 0))
			append(&comb, p(x1, 0))
			append(&comb, p(x1, BAR))
		}
		append(&comb, p(EXTENT_I16, BAR))
		append(&comb, p(EXTENT_I16, EXTENT_I16))
		append(&comb, p(0, EXTENT_I16))
		append(&comb, p(0, BAR))
		polygon := geometry_of({comb[:]})
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		tile_id := mln_style.canonical_tile_id_make(3, 4, 4)

		buffers := generate(t, &polygon, tile_id, 128)
		defer buffers_destroy(&buffers)

		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		full := subdivide_polygon(&polygon, tile_id, 128, true, &tessellator)
		defer subdivided_polygon_destroy(&full)
		add_tile_border_strips(&full, tile_id, TILE_BORDER_STRIP_WIDTH)
		testing.expect(t, len(full.vertices) > MAX_SEGMENT_VERTICES)
		testing.expect(t, len(buffers.fill_segments) > 1)
		expected_triangles := mesh_triangles(&full)
		triangles, lines := drawn(t, &buffers)
		testing.expect_value(t, len(triangles), len(expected_triangles))
		testing.expect(t, slice.equal(expected_triangles, triangles), "the segments draw other triangles")
		expected_lines := mesh_lines(&full)
		testing.expect_value(t, len(lines), len(expected_lines))
		testing.expect(t, slice.equal(expected_lines, lines), "the segments draw other lines")
	}

	// On the globe the subdivided rings share their vertices, so a hole that
	// touches the outer ring at a vertex starts two segments of the outline
	// there: the instanced outline draws the second from a copy of the vertex.
	// A polygon fills around its largest holes alone, and the rings of its
	// feature, which its mesh borrows, stay as they were.
	@(test)
	port__layers__fill__mesh__holes_over_the_limit_stay_in_the_feature :: proc(t: ^testing.T) {
		testkit.begin(t)
		HOLES :: 510
		geometry := square(0, 0, 8000, 8000)
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		for i in 0 ..< i16(HOLES) {
			x, y := 100 + 300 * (i % 25), 100 + 300 * (i / 25)
			// The last ones are the smallest.
			side := i16(50) if i < 500 else 10
			hole := square(x, y, x + side, y + side)
			defer mln_style.tile_feature_geometry_collection_destroy(&hole)
			slice.reverse(hole.rings[0][:])
			append(&geometry.rings, hole.rings[0])
			hole.rings[0] = {}
		}
		before := mln_style.tile_feature_geometry_collection_clone(&geometry)
		defer mln_style.tile_feature_geometry_collection_destroy(&before)
		buffers := generate(t, &geometry, mln_style.canonical_tile_id_make(14, 0, 0), 1)
		defer buffers_destroy(&buffers)
		testing.expect_value(t, len(buffers.fill_vertices), 5 * 501)
		testing.expect(t, mln_style.tile_feature_geometry_collection_equal(&geometry, &before), "the feature's rings")
	}

	@(test)
	layers__fill__mesh__tests__globe_outline_segments_from_a_shared_vertex :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygon := geometry_of(
			{
				{p(0, 0), p(0, 2000), p(0, 4000), p(4000, 4000), p(4000, 0), p(0, 0)},
				{p(0, 2000), p(1000, 1000), p(1000, 3000), p(0, 2000)},
			},
		)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		buffers := generate(t, &polygon, mln_style.canonical_tile_id_make(3, 4, 4), 8)
		defer buffers_destroy(&buffers)
		segments_from_the_shared_vertex := 0
		for vertex, i in buffers.fill_vertices {
			if vertex.a1 == {0, 2000} && vertex != buffers.outline_ends[i] {
				segments_from_the_shared_vertex += 1
			}
		}
		testing.expect_value(t, segments_from_the_shared_vertex, 2)
	}

	// Twice the area the triangles cover, counting overlaps twice.
	covered_area :: proc(triangles: []Triangle) -> i64 {
		sum: i64
		for t in triangles {
			x0, y0, x1, y1, x2, y2 := i64(t[0]), i64(t[1]), i64(t[2]), i64(t[3]), i64(t[4]), i64(t[5])
			sum += abs((x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0))
		}
		return sum
	}

	// The outlines and triangles a geometry draws. In temp memory.
	drawn :: proc(t: ^testing.T, buffers: ^Buffers) -> (triangles: []Triangle, lines: []Line) {
		triangles = drawn_triangles(t, buffers.fill_vertices[:], buffers.fill_indexes[:], buffers.fill_segments[:])
		lines = drawn_lines(t, buffers.fill_vertices[:], buffers.basic_line_indexes[:], buffers.basic_line_segments[:])
		return triangles, lines
	}

	// A tile with one layer, `polygons`, of these geometries, which mlt-core
	// stores with their triangles. Returns memory from `allocator`; free it with
	// `delete`.
	tessellated_mlt :: proc(
		geometries: []geo_types.Geometry(i32),
		allocator := context.allocator,
	) -> (
		bytes_: [dynamic]u8,
		err: mlt_core.Mlt_Error,
	) {
		builder := mlt_core.tile_layer_builder("polygons", u32(mln_style.EXTENT), allocator) or_return
		defer mlt_core.tile_layer_builder_destroy(&builder)
		for &geometry in geometries {
			feature := mlt_core.tile_layer_builder_feature(&builder, geo_types.geometry_clone(&geometry, allocator))
			mlt_core.tile_feature_builder_finish(&feature) or_return
		}
		config := mlt_core.encoder_config_with_fastpfor(
			mlt_core.encoder_config_with_tessellation(
				mlt_core.encoder_config_from_profile(mlt_core.Profile_Native(.Cellular4_G)),
				mlt_core.Tessellation_Always{},
			),
			false,
		)
		layer := mlt_core.tile_layer_builder_finish(&builder)
		defer mlt_core.tile_layer_destroy(&layer)
		return mlt_core.tile_layer_encode(&layer, config, allocator)
	}

	// The triangles of each polygon feature of `tile_`'s only layer, as
	// mlt-core reads them from the tile. In temp memory. Not ok after a failed
	// check.
	carried_triangles :: proc(
		t: ^testing.T,
		tile_: []u8,
		loc := #caller_location,
	) -> (
		carried: [][]Triangle,
		ok: bool,
	) {
		parser := mlt_core.parser_default()
		layers, parse_err := mlt_core.parser_parse_layers(&parser, tile_, context.temp_allocator)
		testing.expectf(t, parse_err == nil && len(layers) > 0, "parse: %v", parse_err, loc = loc) or_return
		decoder := mlt_core.decoder_default()
		defer mlt_core.decoder_destroy(&decoder)
		decoded, decode_err := mlt_core.layer_decode_all(layers[0], &decoder)
		defer mlt_core.parsed_layer_destroy(&decoded)
		testing.expectf(t, decode_err == nil, "decode: %v", decode_err, loc = loc) or_return
		layer, tag01 := &decoded.(mlt_core.Parsed_Layer01)
		testing.expect(t, tag01, "a version 1 layer", loc = loc) or_return
		values := &layer.geometry
		vertices := mlt_core.geometry_values_vertices(values)
		testing.expect(t, vertices != nil, "vertices", loc = loc) or_return
		indices := mlt_core.geometry_values_index_buffer(values)
		testing.expect(t, indices != nil, "an index buffer", loc = loc) or_return
		offsets := mlt_core.geometry_values_triangle_offsets(values)
		testing.expect(t, len(offsets) > 0, "triangle offsets", loc = loc) or_return
		carried = make([][]Triangle, len(offsets) - 1, context.temp_allocator)
		for &triangles, run in carried {
			first := int(offsets[run])
			triangles = make([]Triangle, int(offsets[run + 1]) - first, context.temp_allocator)
			for &triangle, n in triangles {
				for k in 0 ..< 3 {
					i := int(indices[(first + n) * 3 + k])
					triangle[k * 2] = i16(vertices[i * 2])
					triangle[k * 2 + 1] = i16(vertices[i * 2 + 1])
				}
			}
		}
		return carried, true
	}

	// A closed ring of `coords`, scaled by 20. Free it with
	// `geo_types.line_string_destroy`.
	scaled_ring :: proc(coords: [][2]i32) -> geo_types.Line_String(i32) {
		scaled := make([dynamic][2]i32, 0, len(coords))
		for coord in coords {
			append(&scaled, coord * 20)
		}
		return geo_types.Line_String(i32){scaled}
	}

	scaled_polygon :: proc(exterior: [][2]i32, interiors: ..[][2]i32) -> geo_types.Polygon(i32) {
		holes := make([dynamic]geo_types.Line_String(i32), 0, len(interiors))
		for hole in interiors {
			append(&holes, scaled_ring(hole))
		}
		return geo_types.polygon_make(scaled_ring(exterior), holes)
	}

	// The geometries that `mlt_polygons_fill_with_the_triangles_the_tile_carries`
	// encodes. Free each with `geo_types.geometry_destroy`.
	mlt_geometries :: proc() -> [3]geo_types.Geometry(i32) {
		square_ := [][2]i32{{0, 0}, {100, 0}, {100, 100}, {0, 100}}
		hole_a := [][2]i32{{10, 10}, {10, 20}, {20, 20}, {20, 10}}
		hole_b := [][2]i32{{30, 30}, {30, 40}, {40, 40}, {40, 30}}
		small := [][2]i32{{150, 150}, {190, 150}, {190, 190}}
		polygons := make([dynamic]geo_types.Polygon(i32))
		append(&polygons, scaled_polygon(square_, hole_a), scaled_polygon(small), scaled_polygon(small))
		return {
			scaled_polygon(square_, hole_a, hole_b),
			geo_types.Multi_Polygon(i32){polygons = polygons},
			scaled_polygon(square_),
		}
	}
}

when FEATURE_LAYER_FILL && mln_engine.FEATURE_MLT {
	// A polygon from an MLT tile that carries its triangles is filled with
	// them, and draws the area and outlines the earcut path draws. Rings with
	// holes and multi-polygons check that the indices skip the closing vertex
	// each decoded ring gets.
	@(test)
	layers__fill__mesh__tests__mlt_polygons_fill_with_the_triangles_the_tile_carries :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		geometries := mlt_geometries()
		defer for &geometry in geometries {
			geo_types.geometry_destroy(&geometry)
		}
		tile_, encode_err := tessellated_mlt(geometries[:])
		if !testing.expectf(t, encode_err == nil, "encode: %v", encode_err) {
			delete(tile_)
			return
		}
		carried, read := carried_triangles(t, tile_[:])
		data: mln_engine.Tile_Tile_Data = mln_engine.mlt_tile_create(mln_wire.shared_bytes_create(tile_))
		defer mln_engine.tile_tile_data_destroy(&data)
		if !read {
			return
		}
		layer, ok, layer_err := mln_engine.tile_tile_data_layer(&data, "polygons")
		defer mln_engine.tile_layer_destroy(&layer)
		if !testing.expectf(t, layer_err == nil && ok, "the polygons layer: %v", layer_err) {
			return
		}
		canonical := mln_style.canonical_tile_id_make(14, 0, 0)
		for expected, i in carried {
			feature, feature_err := mln_engine.tile_layer_feature(&layer, i)
			defer mln_engine.tile_data_feature_destroy(&feature)
			if !testing.expectf(t, feature_err == nil, "feature %d: %v", i, feature_err) {
				return
			}
			geometry, geometry_err := mln_engine.tile_data_feature_geometry(&feature)
			if !testing.expectf(t, geometry_err == nil, "feature %d: %v", i, geometry_err) {
				return
			}
			testing.expectf(
				t,
				len(mln_style.tile_feature_geometry_collection_triangles(geometry)) != 0,
				"feature %d",
				i,
			)

			tessellated := generate(t, geometry, canonical, 1)
			defer buffers_destroy(&tessellated)
			rings := make([dynamic]mln_style.Geometry_Coordinates, 0, len(geometry.rings))
			for ring in geometry.rings {
				append(&rings, slice.clone_to_dynamic(ring[:]))
			}
			without := mln_style.Tile_Feature_Geometry_Collection {
				rings = rings,
			}
			defer mln_style.tile_feature_geometry_collection_destroy(&without)
			earcut_ := generate(t, &without, canonical, 1)
			defer buffers_destroy(&earcut_)
			triangles, lines := drawn(t, &tessellated)
			earcut_triangles, earcut_lines := drawn(t, &earcut_)
			testing.expectf(t, slice.equal(expected, triangles), "feature %d: %v != %v", i, expected, triangles)
			testing.expectf(t, covered_area(earcut_triangles) == covered_area(triangles), "feature %d", i)
			testing.expectf(t, slice.equal(earcut_lines, lines), "feature %d: %v != %v", i, earcut_lines, lines)
		}
	}
}

when FEATURE_LAYER_FILL {
	// The tile the test above encodes is the oracle's, byte for byte.
	@(test)
	port__layers__fill__mesh__the_tests_tile_encodes_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		geometries := mlt_geometries()
		defer for &geometry in geometries {
			geo_types.geometry_destroy(&geometry)
		}
		tile_, encode_err := tessellated_mlt(geometries[:])
		defer delete(tile_)
		path := testkit.package_file("testdata/layers_fill_mesh/polygons.mlt")
		golden, read_err := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, read_err == nil, "%s: %v", path, read_err)
		testing.expectf(t, encode_err == nil && slice.equal(tile_[:], golden), "%v %2x", encode_err, tile_)
	}

	// Triangles that can't be drawn are ignored, and the polygon is
	// triangulated as one without them.
	@(test)
	layers__fill__mesh__tests__malformed_triangles_fall_back_to_earcut :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygon := geometry_of(
			{
				{p(0, 0), p(4000, 0), p(4000, 4000), p(0, 4000), p(0, 0)},
				{p(1000, 1000), p(1000, 2000), p(2000, 2000), p(2000, 1000), p(1000, 1000)},
			},
		)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		canonical := mln_style.canonical_tile_id_make(14, 0, 0)
		earcut_ := generate(t, &polygon, canonical, 1)
		defer buffers_destroy(&earcut_)
		earcut_triangles, earcut_lines := drawn(t, &earcut_)
		past_the_vertices := []u32{0, 1, 2, 0, 2, 10}
		incomplete := []u32{0, 1, 2, 0}
		wrapped := []u32{0, 1, max(u32)}
		for malformed_triangles in ([][]u32{past_the_vertices, incomplete, wrapped}) {
			malformed := mln_style.tile_feature_geometry_collection_clone(&polygon)
			defer mln_style.tile_feature_geometry_collection_destroy(&malformed)
			set_triangles(&malformed, malformed_triangles)
			buffers := generate(t, &malformed, canonical, 1)
			defer buffers_destroy(&buffers)
			triangles, lines := drawn(t, &buffers)
			testing.expectf(
				t,
				slice.equal(earcut_triangles, triangles) && slice.equal(earcut_lines, lines),
				"%v",
				malformed_triangles,
			)
			testing.expectf(
				t,
				slice.equal(earcut_.fill_indexes[:], buffers.fill_indexes[:]),
				"%v",
				malformed_triangles,
			)
		}
	}

	// A geometry with more vertices than a segment holds is filled with its
	// triangles all the same, from several segments.
	@(test)
	layers__fill__mesh__tests__pretessellated_geometries_beyond_a_segment_keep_their_triangles :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Rings of 20,001 vertices on a line, which have no area to outline.
		rings := make([dynamic]mln_style.Geometry_Coordinates, 0, 4)
		for y in i16(0) ..< 4 {
			ring := make(mln_style.Geometry_Coordinates, 0, 20_001)
			for x in i16(0) ..= 20_000 {
				append(&ring, p(x, y))
			}
			append(&rings, ring)
		}
		geometry := mln_style.Tile_Feature_Geometry_Collection {
			rings = rings,
		}
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		set_triangles(&geometry, {0, 1, 20_001, 0, 20_001, 80_003})
		buffers := generate(t, &geometry, mln_style.canonical_tile_id_make(14, 0, 0), 1)
		defer buffers_destroy(&buffers)
		triangles, lines := drawn(t, &buffers)
		testing.expectf(
			t,
			slice.equal(triangles, []Triangle{{0, 0, 1, 0, 0, 1}, {0, 0, 0, 1, 20_000, 3}}),
			"%v",
			triangles,
		)
		testing.expect_value(t, len(lines), 0)
	}

	// A ring without an area between two with one keeps its vertices for the
	// tile's triangles but draws no outline, and the outline after it still
	// follows its own ring.
	@(test)
	layers__fill__mesh__tests__pretessellated_outlines_skip_rings_without_an_area :: proc(t: ^testing.T) {
		testkit.begin(t)
		outer := []mln_style.Geometry_Coordinate{p(0, 0), p(4000, 0), p(4000, 4000), p(0, 4000), p(0, 0)}
		flat := []mln_style.Geometry_Coordinate{p(100, 100), p(200, 100), p(300, 100), p(100, 100)}
		hole := []mln_style.Geometry_Coordinate {
			p(1000, 1000),
			p(1000, 2000),
			p(2000, 2000),
			p(2000, 1000),
			p(1000, 1000),
		}
		geometry := geometry_of({outer, flat, hole})
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		pretessellated := mln_style.tile_feature_geometry_collection_clone(&geometry)
		defer mln_style.tile_feature_geometry_collection_destroy(&pretessellated)
		set_triangles(&pretessellated, {0, 1, 2})
		canonical := mln_style.canonical_tile_id_make(14, 0, 0)
		earcut_ := generate(t, &geometry, canonical, 1)
		defer buffers_destroy(&earcut_)
		_, earcut_lines := drawn(t, &earcut_)
		buffers := generate(t, &pretessellated, canonical, 1)
		defer buffers_destroy(&buffers)
		_, lines := drawn(t, &buffers)
		testing.expectf(t, slice.equal(earcut_lines, lines), "%v != %v", earcut_lines, lines)
	}

	// Twice the area that `triangles` over `vertices` cover at `cut` tile
	// units of distance, counting overlaps twice.
	area_at :: proc(vertices: []Moving, triangles: [][3]u32, cut: f64) -> f64 {
		sum := 0.0
		for t in triangles {
			a, b, c :=
				moving_at(&vertices[t[0]], cut), moving_at(&vertices[t[1]], cut), moving_at(&vertices[t[2]], cut)
			sum += abs(linalg.cross(b - a, c - a))
		}
		return sum
	}

	@(test)
	layers__fill__mesh__tests__a_subdivided_rounded_polygon_covers_what_it_does_whole_at_every_distance :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		Case :: struct {
			name:      string,
			polygon:   [][]mln_style.Geometry_Coordinate,
			area_cuts: []f64,
		}
		cases := []Case {
			// A large L with a hole, whose corners' cuts span many cells.
			{
				"large",
				{
					{{500, 500}, {7500, 500}, {7500, 4000}, {4000, 4000}, {4000, 7500}, {500, 7500}},
					{{1500, 1500}, {1500, 3000}, {3000, 3000}, {3000, 1500}},
				},
				{0.0, 100.0, 400.0, 1000.0, 2000.0},
			},
			// Corners whose arcs are a few units long, which round to fewer
			// places than they have vertices, across a cell's border: too
			// small for the area subdivision covers to hold to its rounding.
			{"short", {{{1018, 1018}, {1032, 1018}, {1032, 1032}, {1018, 1032}}}, nil},
			// Corners some of whose triangles round to lines at whole units,
			// which share vertices with triangles that keep an area: those
			// vertices still move with their corners. Away from 0, the flat
			// triangles that subdivision drops leave sub-unit gaps.
			{"thin", {{{1012, 1012}, {1064, 1012}, {1064, 1064}, {1012, 1064}}}, {0.0}},
		}
		for c in cases {
			polygon := geometry_of(c.polygon)
			defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
			check_subdivided(t, c.name, polygon.rings[:], c.area_cuts)
		}
	}

	// Checks that the subdivided mesh of `polygon` covers what the whole
	// one does at each of `area_cuts`, and that the polygon's vertices
	// move in it as they do whole.
	check_subdivided :: proc(
		t: ^testing.T,
		name: string,
		polygon: []mln_style.Geometry_Coordinates,
		area_cuts: []f64,
	) {
		rounded, rounds := round_polygon(polygon)
		defer rounded_polygon_destroy(&rounded)
		if !testing.expectf(t, rounds, "%s: rounds", name) {
			return
		}
		core_vertices := rounded.core.indices[:]
		core_points := make([dynamic][2]f64, context.temp_allocator)
		for i in core_vertices {
			append(&core_points, moving_at_max(&rounded.vertices[i]))
		}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		triangles := make([dynamic][3]u32, context.temp_allocator)
		for corners in tessellator_triangulate_flat(&tessellator, core_points[:], rounded.core.ends[:]) {
			append(&triangles, [3]u32{core_vertices[corners[0]], core_vertices[corners[1]], core_vertices[corners[2]]})
		}
		append(&triangles, ..rounded.corners[:])

		canonical := mln_style.canonical_tile_id_make(3, 4, 3)
		vertices, subdivided := subdivide_rounded(&rounded, triangles[:], canonical, 64)
		defer delete(vertices)
		defer delete(subdivided)
		for cut in area_cuts {
			whole := area_at(rounded.vertices[:], triangles[:], cut)
			pieces := area_at(vertices[:], subdivided[:], cut)
			// Subdivision rounds the vertices it adds to whole units.
			testing.expectf(t, abs(pieces - whole) < 1e-3 * whole, "%s at %v: %v vs %v", name, cut, pieces, whole)
		}
		// Each vertex of a triangle that subdivision keeps, one with an area
		// at whole units, still moves as it does whole, even where several
		// are at one place at their greatest distance.
		at_max :: proc(rounded: ^Rounded_Polygon, i: u32) -> [2]f64 {
			rounded_point := mesh_tile_point(moving_at_max(&rounded.vertices[i]))
			return ([2]f64)(rounded_point)
		}
		moves_alike :: proc(vertex, other: ^Moving) -> bool {
			for cut in ([4]f64{0.0, 1.0, 2.0, 1e9}) {
				if !(linalg.length(moving_at(other, cut) - moving_at(vertex, cut)) < 1e-9) {
					return false
				}
			}
			return true
		}
		any_moves_alike :: proc(vertex: ^Moving, vertices: []Moving, subdivided: [][3]u32) -> bool {
			for corners in subdivided {
				for j in corners {
					if moves_alike(vertex, &vertices[j]) {
						return true
					}
				}
			}
			return false
		}
		for corners in triangles {
			a, b, c := at_max(&rounded, corners[0]), at_max(&rounded, corners[1]), at_max(&rounded, corners[2])
			if linalg.cross(b - a, c - a) == 0.0 {
				continue
			}
			for i in corners {
				vertex := &rounded.vertices[i]
				testing.expectf(t, any_moves_alike(vertex, vertices[:], subdivided[:]), "%s: %v", name, vertex^)
			}
		}
	}
}

// The integers of a line of testdata/layers_fill_mesh/generated.txt.
Fields :: struct {
	rest: string, // Borrowed: valid while the file's text is.
}

next_u64 :: proc(fields: ^Fields) -> u64 {
	word, _ := support.split_whitespace_next(&fields.rest)
	value, ok := support.parse_int(u64, word)
	if !ok {
		signed, signed_ok := support.parse_int(i64, word)
		assert(signed_ok, "an integer")
		return u64(signed)
	}
	return value
}

next_int :: proc(fields: ^Fields) -> int {
	return int(next_u64(fields))
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)

// FNV-1a of `value`'s eight bytes, least first.
fnv :: proc(hash_: ^u64, value: int) {
	bits := u64(value)
	for _ in 0 ..< 8 {
		hash_^ = (hash_^ ~ (bits & 0xff)) * 0x100_0000_01b3
		bits >>= 8
	}
}

fnv_vertices :: proc(hash_: ^u64, vertices: []$V) {
	fnv(hash_, len(vertices))
	for vertex in vertices {
		for coordinate in vertex.a1 {
			fnv(hash_, int(coordinate))
		}
	}
}

fnv_indexed :: proc(hash_: ^u64, indexes: []u16, segments: []Segment_Base) {
	fnv(hash_, len(indexes))
	for index in indexes {
		fnv(hash_, int(index))
	}
	fnv(hash_, len(segments))
	for s in segments {
		fnv(hash_, s.vertex_offset)
		fnv(hash_, s.index_offset)
		fnv(hash_, s.vertex_length)
		fnv(hash_, s.index_length)
	}
}

when FEATURE_LAYER_FILL {
	// The cases that have other corners with Android's sines, whose last bits decide on
	// which side of a half unit one lies.
	ROUNDED_CASES :: []int{163, 232}

	// Every generated geometry, meshed twice into the same buffers as a bucket
	// meshes two features, makes the vertices, arcs, indexes, segments and
	// outline ends that the oracle made.
	@(test)
	port__layers__fill__mesh__generated_polygons_mesh_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := testkit.package_file("testdata/layers_fill_mesh/generated.txt")
		text, read_err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
			return
		}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		rest := string(text)
		cases := 0
		for line in support.lines_next(&rest) {
			cases += 1
			fields := Fields{line}
			case_ := next_int(&fields)
			rounds, outlines := next_int(&fields) != 0, next_int(&fields) != 0
			granularity := u32(next_int(&fields))
			z := u8(next_int(&fields))
			x := u32(next_int(&fields))
			y := u32(next_int(&fields))
			canonical := mln_style.canonical_tile_id_make(z, x, y)

			triangles := make([dynamic]u32)
			triangle_index_count := next_int(&fields)
			for _ in 0 ..< triangle_index_count {
				append(&triangles, u32(next_int(&fields)))
			}
			geometry := mln_style.tile_feature_geometry_collection_make()
			defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
			ring_count := next_int(&fields)
			for _ in 0 ..< ring_count {
				ring := make(mln_style.Geometry_Coordinates)
				point_count := next_int(&fields)
				for _ in 0 ..< point_count {
					p: [2]i16
					p.x = i16(next_int(&fields))
					p.y = i16(next_int(&fields))
					append(&ring, p)
				}
				append(&geometry.rings, ring)
			}
			mln_style.tile_feature_geometry_collection_set_triangles(&geometry, triangles)

			vertices: [dynamic]Fill_Layout_Vertex
			defer delete(vertices)
			arcs: [dynamic]Fill_Arc_Vertex
			defer delete(arcs)
			triangle_indexes, line_indexes: [dynamic]u16
			defer delete(triangle_indexes)
			defer delete(line_indexes)
			triangle_segments, line_segments: [dynamic]Segment_Base
			defer delete(triangle_segments)
			defer delete(line_segments)
			buffers := Fill_Buffers {
				vertices  = &vertices,
				triangles = {&triangle_indexes, &triangle_segments},
				arcs      = &arcs if rounds else nil,
			}
			if outlines {
				buffers.lines = Indexed{&line_indexes, &line_segments}
			}
			for _ in 0 ..< 2 {
				fill_buffers_add_polygons(&buffers, &geometry, canonical, granularity, &tessellator)
			}
			ends := outline_ends(vertices[:], line_indexes[:], line_segments[:])
			defer delete(ends)
			arc_ends := outline_ends(arcs[:], line_indexes[:], line_segments[:])
			defer delete(arc_ends)

			if ODIN_PLATFORM_SUBTARGET == .Android && slice.contains(ROUNDED_CASES, case_) {
				log.infof("skipping case %d: the last bits of macOS's sines decide its corners", case_)
				continue
			}

			counts := [4]int{len(vertices), len(arcs), len(triangle_indexes), len(line_indexes)}
			expected_counts: [4]int
			for &count in expected_counts {
				count = next_int(&fields)
			}
			testing.expectf(t, counts == expected_counts, "case %d: %v, not %v", case_, counts, expected_counts)

			hash_ := FNV_OFFSET
			fnv_vertices(&hash_, vertices[:])
			fnv_vertices(&hash_, ends[:])
			fnv_vertices(&hash_, arcs[:])
			fnv_vertices(&hash_, arc_ends[:])
			fnv_indexed(&hash_, triangle_indexes[:], triangle_segments[:])
			fnv_indexed(&hash_, line_indexes[:], line_segments[:])
			testing.expectf(t, hash_ == next_u64(&fields), "case %d differs", case_)
		}
		testing.expect_value(t, cases, 240)
	}
}
