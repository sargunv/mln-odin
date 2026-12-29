#+test
#+private file
package mln_builtins

@(require) import "core:os" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "core:slice" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "core:strings" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "core:testing" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import mln_style "mln:style" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "mln:support" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import "mln:support/testkit" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
@(require) import serde_json "mln:third_party/serde_json" // feature: layer-fill, layer-fill-extrusion, layer-heatmap

when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
	area :: proc(points: [][2]i16, triangles: [][3]u32) -> f64 {
		sum := 0.0
		for triangle in triangles {
			corners: [3][2]f64
			for &corner, k in corners {
				point := points[triangle[k]]
				corner = ([2]f64)(point)
			}
			a, b, c := corners[0], corners[1], corners[2]
			sum += abs((b[0] - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (b[1] - a[1])) / 2.0
		}
		return sum
	}

	@(test)
	layers__tessellator__tests__holes_index_into_the_concatenated_rings :: proc(t: ^testing.T) {
		testkit.begin(t)
		square_ring :: proc(min_, max_: i16) -> [5][2]i16 {
			return {{min_, min_}, {max_, min_}, {max_, max_}, {min_, max_}, {min_, min_}}
		}
		// A closed outer ring, an empty ring and a closed hole.
		outer, hole := square_ring(0, 10), square_ring(2, 8)
		polygon := [3][][2]i16{outer[:], {}, hole[:]}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		triangles := tessellator_triangulate(&tessellator, polygon[:])
		points := make([dynamic][2]i16)
		defer delete(points)
		for ring in polygon {
			append(&points, ..ring)
		}
		for triangle in triangles {
			for i in triangle {
				testing.expect(t, int(i) < len(points))
			}
		}
		testing.expect_value(t, area(points[:], triangles), 100.0 - 36.0)
	}

	@(test)
	layers__tessellator__tests__an_empty_outer_ring_has_no_triangles :: proc(t: ^testing.T) {
		testkit.begin(t)
		hole := [3][2]i16{{2, 2}, {8, 2}, {8, 8}}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		testing.expect_value(t, len(tessellator_triangulate(&tessellator, [][][2]i16{{}, hole[:]})), 0)
	}

	// The thread's tessellator is kept from one use to the next, a nested use
	// gets one of its own, and the thread's end frees what is left.
	@(test)
	port__layers__tessellator__a_thread_reuses_its_shared_tessellator :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// How large the buffers were that the use was given.
		use :: proc(t: ^testing.T, nested: bool) -> int {
			tessellator := shared_tessellator_take()
			defer shared_tessellator_put(&tessellator)
			held := cap(tessellator.indices)
			if nested {
				testing.expect_value(t, use(t, false), 0)
			}
			ring := [3][2]i16{{2, 2}, {8, 2}, {8, 8}}
			testing.expect_value(t, len(tessellator_triangulate(&tessellator, [][][2]i16{ring[:]})), 1)
			return held
		}
		testing.expect_value(t, use(t, true), 0)
		testing.expect(t, use(t, false) > 0)
		// A thread's end frees it, and a later use starts anew.
		support.run_thread_destructors()
		testing.expect_value(t, use(t, false), 0)
	}

	// The replay oracle's corpus (testdata/replay/tessellator_triangulate.md):
	// each polygon that the render suite triangulates makes the oracle's
	// triangles.
	@(test)
	port__layers__tessellator__replay_tessellator_triangulate :: proc(t: ^testing.T) {
		testkit.begin(t)
		replay_corpus(t, "tessellator_triangulate", 1000, proc(input, output: serde_json.Value) -> bool {
			type, _ := serde_json.value_as_str(replay_member(input, "type"))
			return replay_triangulate(i16, input, output) if type == "i16" else replay_triangulate(f64, input, output)
		})
	}

	replay_triangulate :: proc($T: typeid, input, output: serde_json.Value) -> bool {
		polygon := make([dynamic][dynamic][2]T, context.temp_allocator)
		for from in replay_array(replay_member(input, "polygon")) {
			ring := make([dynamic][2]T, context.temp_allocator)
			for point in replay_array(from) {
				pair := replay_array(point)
				x, _ := serde_json.value_as_f64(pair[0])
				y, _ := serde_json.value_as_f64(pair[1])
				when T == i16 {
					append(&ring, [2]T{support.saturating_cast(i16, x), support.saturating_cast(i16, y)})
				} else {
					append(&ring, [2]T{x, y})
				}
			}
			append(&polygon, ring)
		}
		expected := make([dynamic][3]u32, context.temp_allocator)
		for from in replay_array(output) {
			triangle: [3]u32
			for index, k in replay_array(from) {
				i, _ := serde_json.value_as_i64(index)
				triangle[k] = u32(i)
			}
			append(&expected, triangle)
		}
		tessellator := tessellator_default()
		defer tessellator_destroy(&tessellator)
		return slice.equal(tessellator_triangulate(&tessellator, polygon[:]), expected[:])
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
}
