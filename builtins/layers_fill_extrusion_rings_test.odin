#+test
#+private file
package mln_builtins

@(require) import "core:log" // feature: layer-fill-extrusion
@(require) import "core:os" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import "core:strings" // feature: layer-fill-extrusion
@(require) import "core:testing" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support/testkit" // feature: layer-fill-extrusion
@(require) import serde_json "mln:third_party/serde_json" // feature: layer-fill-extrusion

when FEATURE_LAYER_FILL_EXTRUSION {
	@(test)
	layers__fill_extrusion__rings__tests__rounding_keeps_corners_on_clip_lines_sharp :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The edge at x = -64 is where the tile's buffer clipped the feature.
		polygon := collection({{{-64, 0}, {100, 0}, {100, 100}, {-64, 100}, {-64, 0}}})
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		rounded_polygon := round_polygon_corners(&polygon, 10.0)
		defer mln_style.tile_feature_geometry_collection_destroy(&rounded_polygon)
		rounded := rounded_polygon.rings[0]

		// Two rounded corners of four points, the two sharp ones, and the
		// closing vertex.
		testing.expect_value(t, len(rounded), 2 * 4 + 2 + 1)
		testing.expect_value(t, rounded[0], [2]i16{-64, 0})
		testing.expect(t, slice.contains(rounded[:], [2]i16{-64, 100}))
		testing.expect(t, !slice.contains(rounded[:], [2]i16{100, 0}))
	}

	@(test)
	layers__fill_extrusion__rings__tests__rounding_keeps_degenerate_rings :: proc(t: ^testing.T) {
		testkit.begin(t)
		polygon := collection({{}, {{1, 1}}, {{1, 1}, {1, 1}}, {{0, 0}, {9, 0}, {0, 0}}})
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		rounded := round_polygon_corners(&polygon, 10.0)
		defer mln_style.tile_feature_geometry_collection_destroy(&rounded)
		testing.expectf(
			t,
			mln_style.tile_feature_geometry_collection_equal(&rounded, &polygon),
			"%v != %v",
			rounded.rings,
			polygon.rings,
		)
	}

	@(test)
	layers__fill_extrusion__rings__tests__a_ring_is_entirely_outside_only_past_one_edge :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			ring:    [3][2]i16,
			outside: bool,
		}
		for c in ([?]Case {
				{{{8200, 0}, {9000, 100}, {8193, 9000}}, true},
				{{{0, -5}, {100, -1}, {50, -2000}}, true},
				// Each vertex is outside, but past different edges.
				{{{-10, 100}, {100, -10}, {-10, -10}}, false},
				{{{8192, 0}, {9000, 100}, {9000, 9000}}, false},
			}) {
			ring: [3][2]i16
			for p, i in c.ring {
				ring[i] = p
			}
			got := is_entirely_outside(ring[:])
			testing.expectf(t, got == c.outside, "%v: expected %v, got %v", ring, c.outside, got)
		}
	}

	// Rounded polygons that the render suite doesn't draw
	// (testdata/layers_fill_extrusion/README.md).
	@(test)
	port__layers_fill_extrusion_rings__rounded_corners_equal_the_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "testdata/layers_fill_extrusion/rounded_corners.jsonl", 200, replay_rounding)
	}

	// Rounded corners on half units and arcs of the fewest steps, and a ring that
	// has two vertices once rounded (testdata/layers_fill_extrusion/README.md).
	@(test)
	port__layers_fill_extrusion_rings__rounded_edge_cases_equal_the_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "testdata/layers_fill_extrusion/corner_edges.jsonl", 2, replay_rounding_edge)
	}

	// The tile's own edges are in it.
	@(test)
	port__layers_fill_extrusion_rings__a_ring_on_an_edge_of_the_tile_is_not_outside :: proc(t: ^testing.T) {
		testkit.begin(t)
		E :: i16(mln_style.EXTENT)
		testing.expect(t, is_entirely_outside({{-1, 0}, {-1, 9}, {-9, 9}}))
		testing.expect(t, !is_entirely_outside({{0, 0}, {-1, 9}, {-9, 9}}))
		testing.expect(t, is_entirely_outside({{0, -1}, {9, -1}, {9, -9}}))
		testing.expect(t, !is_entirely_outside({{0, 0}, {9, -1}, {9, -9}}))
		testing.expect(t, is_entirely_outside({{0, E + 1}, {9, E + 1}, {9, E + 9}}))
		testing.expect(t, !is_entirely_outside({{0, E}, {9, E + 1}, {9, E + 9}}))
	}

	// Rounds the polygon of `replay_case` and compares it with the case's.
	replay_rounding :: proc(t: ^testing.T, line_number: int, replay_case: serde_json.Value) -> bool {
		input := replay_member(replay_case, "in")
		polygon := mln_style.Tile_Feature_Geometry_Collection {
			rings = replay_rings(replay_member(input, "polygon")),
		}
		distance := replay_float(replay_member(input, "distance"))
		rounded := round_polygon_corners(&polygon, distance)
		defer mln_style.tile_feature_geometry_collection_destroy(&rounded)
		expected := replay_rings(replay_member(replay_case, "out"))
		return testing.expectf(
			t,
			replay_rings_equal(rounded.rings[:], expected[:]),
			"line %d: %v, not %v",
			line_number,
			rounded.rings,
			expected,
		)
	}

	// `replay_rounding`, but for the case that Android's sines leave on the other side of a
	// half unit.
	replay_rounding_edge :: proc(t: ^testing.T, line_number: int, replay_case: serde_json.Value) -> bool {
		if ODIN_PLATFORM_SUBTARGET == .Android && line_number == 1 {
			log.info("skipping line 1: the last bits of macOS's sines decide its corners")
			return true
		}
		return replay_rounding(t, line_number, replay_case)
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

	replay_point :: proc(v: serde_json.Value) -> [2]i16 {
		coordinates := replay_array(v)
		x, _ := serde_json.value_as_i64(coordinates[0])
		y, _ := serde_json.value_as_i64(coordinates[1])
		return {i16(x), i16(y)}
	}

	// In temp memory.
	replay_rings :: proc(v: serde_json.Value) -> [dynamic]mln_style.Geometry_Coordinates {
		rings := make([dynamic]mln_style.Geometry_Coordinates, context.temp_allocator)
		for points in replay_array(v) {
			ring_ := make(mln_style.Geometry_Coordinates, context.temp_allocator)
			for point in replay_array(points) {
				append(&ring_, replay_point(point))
			}
			append(&rings, ring_)
		}
		return rings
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
	// package's testdata, until it fails for one.
	replay_corpus :: proc(
		t: ^testing.T,
		path: string,
		count: int,
		replay: proc(t: ^testing.T, line_number: int, replay_case: serde_json.Value) -> bool,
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
			if !replay(t, line_number, doc.root) {
				return
			}
			free_all(context.temp_allocator)
		}
		testing.expect_value(t, line_number, count)
	}
}
