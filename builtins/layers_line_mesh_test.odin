#+test
#+private file
package mln_builtins

import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
layers__line__mesh__tests__subdivision_interpolates_z_at_tile_edges_and_keeps_climbs :: proc(t: ^testing.T) {
	testkit.begin(t)
	centers: [dynamic]Line_Center
	defer delete(centers)
	raised_positions(&centers, {{-10, 20}, {10, 20}, {10, 20}}, {-5.0, 15.0, 60.0}, 2, false)
	expected := []Line_Position{{{-10, 20}, -5.0}, {{0, 20}, 5.0}, {{10, 20}, 15.0}, {{10, 20}, 60.0}}
	positions := slice.mapper(
		centers[:],
		proc(center: Line_Center) -> Line_Position {return center.at},
		context.temp_allocator,
	)
	testing.expectf(t, slice.equal(positions, expected), "%v", positions)
}

@(test)
layers__line__mesh__tests__a_vertical_run_contributes_to_progress_in_ground_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	mesh := mesh_default()
	defer mesh_destroy(&mesh)
	options := LINE_OPTIONS_DEFAULT
	options.clip = Line_Clip {
		start = 0.1,
		end   = 0.9,
		row   = 2,
	}
	length := mesh_add_line(&mesh, {{0, 0}, {0, 0}, {6, 0}}, &options, {-1.0, 2.0, 2.0}, 2.0)
	testing.expect_value(t, length, 12.0)
	found := false
	for p, i in mesh.positions {
		found |= p == {{0, 0}, 2.0} && mesh.progress[i].a1 == {0.5, 2.0}
	}
	testing.expectf(t, found, "%v %v", mesh.positions, mesh.progress)
}

@(test)
layers__line__mesh__tests__distance_resets_keep_a_climbs_height_and_bound_work_for_extreme_z :: proc(t: ^testing.T) {
	testkit.begin(t)
	for top in ([]f32{80_000.0, max(f32)}) {
		mesh := mesh_default()
		defer mesh_destroy(&mesh)
		options := LINE_OPTIONS_DEFAULT
		mesh_add_line(&mesh, {{0, 0}, {0, 0}}, &options, {0.0, top}, 1.0)
		n := len(mesh.positions)
		if !testing.expectf(t, n > 0 && n < 1000, "%d", n) {
			return
		}
		testing.expect_value(t, mesh.positions[0].z, 0.0)
		testing.expect_value(t, mesh.positions[n - 1].z, top)
		if top == 80_000.0 {
			between := false
			for p in mesh.positions {
				between |= p.z > 0.0 && p.z < top
			}
			testing.expect(t, between)
		}
	}
}

// The buffers of a raised line's mesh. Make them with `mesh_default`; free them
// with `mesh_destroy`.
Mesh :: struct {
	vertices:  [dynamic]Line_Layout_Vertex, // Owned.
	progress:  [dynamic]Line_Progress_Vertex, // Owned.
	positions: [dynamic]Line_Position, // Owned.
	indexes:   [dynamic]u16, // Owned.
	segments:  [dynamic]Segment_Base, // Owned.
	scratch:   Line_Scratch, // Owned.
}

mesh_default :: proc() -> Mesh {
	return {scratch = line_scratch_default()}
}

mesh_destroy :: proc(self: ^Mesh) {
	delete(self.vertices)
	delete(self.progress)
	delete(self.positions)
	delete(self.indexes)
	delete(self.segments)
	line_scratch_destroy(&self.scratch)
}

// Adds `line` at the heights `meters`, not subdivided, and returns what
// `add_line` does.
mesh_add_line :: proc(
	self: ^Mesh,
	line: [][2]i16,
	options: ^Line_Options,
	meters: []f32,
	units_per_meter: f64,
) -> f64 {
	triangles := Indexed {
		indexes  = &self.indexes,
		segments = &self.segments,
	}
	elevation := Line_Elevation {
		meters          = meters,
		units_per_meter = units_per_meter,
		granularity     = 1,
	}
	output := Line_Output_Map{&self.vertices, &self.positions}
	return add_line(output, &self.progress, &triangles, &self.scratch, line, options, elevation)
}

// Where the shader moves the vertices of `line` on `side` for an offset
// of `offset` tile units, in the order the mesh adds them. In temp memory.
offset_vertices :: proc(line: [][2]i16, offset: f64, side: Vertex_Side) -> [][2]f64 {
	vertices: [dynamic]Line_Layout_Vertex
	defer delete(vertices)
	progress: [dynamic]Line_Progress_Vertex
	defer delete(progress)
	indexes: [dynamic]u16
	defer delete(indexes)
	segments: [dynamic]Segment_Base
	defer delete(segments)
	triangles := Indexed {
		indexes  = &indexes,
		segments = &segments,
	}
	scratch := line_scratch_default()
	defer line_scratch_destroy(&scratch)
	options := LINE_OPTIONS_DEFAULT
	add_line(Line_Output_Map{vertices = &vertices}, &progress, &triangles, &scratch, line, &options)
	// The right vertices' offsets are the opposite of the left ones'.
	sign: f64 = 1.0 if side == .Left else -1.0
	moved := make([dynamic][2]f64, context.temp_allocator)
	for v in vertices {
		if (v.a1[1] & 1 == 1) != bool_from_vertex_side(side) {
			continue
		}
		at := [2]f64{f64(v.a1[0] >> 1), f64(v.a1[1] >> 1)}
		append(&moved, at + ([2]f64)(v.a3) / 63.0 * offset * sign)
	}
	return moved[:]
}

@(test)
layers__line__mesh__tests__a_clipped_line_too_large_for_a_segment_keeps_its_heights_and_progress__case_1_map :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_large_line(t, false)
}

@(test)
layers__line__mesh__tests__a_clipped_line_too_large_for_a_segment_keeps_its_heights_and_progress__case_2_viewport :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_large_line(t, true)
}

expect_large_line :: proc(t: ^testing.T, viewport: bool) {
	// A line of 64,000 points out along y = 0 and back along y = 1000,
	// two vertices each: more than a segment draws, so later segments
	// draw copies of its vertices.
	line: [dynamic][2]i16
	defer delete(line)
	for x in -16_000 ..< 16_000 {
		append(&line, [2]i16{i16(x), 0})
	}
	for x := 15_999; x >= -16_000; x -= 1 {
		append(&line, [2]i16{i16(x), 1000})
	}
	meters: [dynamic]f32
	defer delete(meters)
	for p in line {
		append(&meters, f32(p.x) + f32(p.y))
	}
	mesh := mesh_default()
	defer mesh_destroy(&mesh)
	options := LINE_OPTIONS_DEFAULT
	options.clip = Line_Clip {
		start = 0.25,
		end   = 0.5,
		row   = 5,
	}
	facing: [dynamic]Viewport_Vertex
	defer delete(facing)
	corners: [dynamic]Viewport_Corner
	defer delete(corners)
	output: Line_Output = Line_Output_Map{&mesh.vertices, &mesh.positions}
	if viewport {
		output = Line_Output_Viewport{&facing, &corners}
	}
	triangles := Indexed {
		indexes  = &mesh.indexes,
		segments = &mesh.segments,
	}
	elevation := Line_Elevation {
		meters          = meters[:],
		units_per_meter = 1.0,
		granularity     = 1,
	}
	add_line(output, &mesh.progress, &triangles, &mesh.scratch, line[:], &options, elevation)
	testing.expect(t, len(mesh.segments) > 1)
	// The position, doubled, and flags of each vertex.
	vertices: [dynamic][2]i16
	defer delete(vertices)
	if viewport {
		for corner in corners {
			before, at, after := corner.points[0], corner.points[1], corner.points[2]
			for vertex in facing[len(mesh.positions):corner.end] {
				if !testing.expect_value(t, vertex.neighbors, [2][2]i16{before.xy, after.xy}) {
					return
				}
				append(&mesh.positions, at)
			}
			for p in ([]Line_Position{before, after}) {
				if !testing.expect_value(t, p.z, f32(p.xy.x) + f32(p.xy.y)) {
					return
				}
			}
		}
		for vertex in facing {
			append(&vertices, vertex.pos_normal)
		}
	} else {
		for vertex in mesh.vertices {
			append(&vertices, vertex.a1)
		}
	}
	if !testing.expect_value(t, len(mesh.positions), len(vertices)) {
		return
	}
	for vertex, i in vertices {
		xy := [2]i16{vertex.x >> 1, vertex.y >> 1}
		if !testing.expect_value(t, mesh.positions[i], Line_Position{xy, f32(xy.x) + f32(xy.y)}) {
			return
		}
	}

	// How far along the line a point of it is.
	distance :: proc(x, y: f64) -> f64 {
		switch y {
		case 0.0:
			return x + 16_000.0
		case 1000.0:
			return 31_999.0 + 1000.0 + (15_999.0 - x)
		}
		return 31_999.0 + y
	}
	if !testing.expect_value(t, len(mesh.progress), len(vertices)) {
		return
	}
	for vertex, i in vertices {
		x, y := f64(vertex.x >> 1), f64(vertex.y >> 1)
		along, row := mesh.progress[i].a1[0], mesh.progress[i].a1[1]
		if !testing.expectf(t, abs(f64(along) - distance(x, y) / 64_998.0) < 1e-6, "%v %v %v", x, y, along) {
			return
		}
		if !testing.expect_value(t, row, 5.0) {
			return
		}
	}
}

// A segment longer than what the distance's bits hold past where it
// starts over gets vertices along it where it does: each vertex holds
// the distance along the line from the last one where it started over.
// A ring's long closing edge gets them once, where its last corner
// draws it, and the ring's mesh starts at its first point.
@(test)
layers__line__mesh__tests__the_distance_along_a_line_starts_over_before_it_wraps :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		points: [][2]i16,
		closed: bool,
	}
	cases := []Case {
		{{{-8384, 0}, {8000, 0}, {16_383, 14_520}}, false},
		{{{-8192, -8192}, {-8192, 16_383}, {16_383, 16_383}, {-8192, -8192}}, true},
	}
	for c in cases {
		points := c.points
		line: [dynamic][2]i16
		defer delete(line)
		append(&line, ..points)
		vertices: [dynamic]Line_Layout_Vertex
		defer delete(vertices)
		progress: [dynamic]Line_Progress_Vertex
		defer delete(progress)
		indexes: [dynamic]u16
		defer delete(indexes)
		segments: [dynamic]Segment_Base
		defer delete(segments)
		triangles := Indexed {
			indexes  = &indexes,
			segments = &segments,
		}
		options := LINE_OPTIONS_DEFAULT
		options.closed = c.closed
		scratch := line_scratch_default()
		defer line_scratch_destroy(&scratch)
		add_line(Line_Output_Map{vertices = &vertices}, &progress, &triangles, &scratch, line[:], &options)

		// The position and distance of the left vertex before.
		last_at: [2]f64
		last_distance: f64
		first := true
		starts_over := 0
		for v in vertices {
			if v.a1[1] & 1 != 1 {
				continue
			}
			at := [2]f64{f64(v.a1[0] >> 1), f64(v.a1[1] >> 1)}
			packed := u32(v.a2[2] >> 2) | u32(v.a2[3]) << 6
			distance := f64(packed) / LINE_DISTANCE_SCALE
			if first {
				first = false
				testing.expectf(t, at == ([2]f64)(points[0]), "%v", points)
			} else if distance == 0.0 {
				starts_over += int(at == last_at)
			} else {
				expected := last_distance + linalg.distance(at, last_at)
				off := abs(distance - expected)
				testing.expectf(
					t,
					off <= 1.0 / LINE_DISTANCE_SCALE,
					"%v at %v, not %v, in %v",
					distance,
					at,
					expected,
					points,
				)
			}
			last_at, last_distance = at, distance
		}
		testing.expect(t, !first, "a vertex")
		testing.expectf(t, last_at == ([2]f64)(points[len(points) - 1]), "%v", points)
		testing.expectf(t, starts_over >= 2, "%d in %v", starts_over, points)
	}
}

@(test)
layers__line__mesh__tests__an_offset_line_turns_where_its_offset_segments_meet :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A right angle: its sharp corner adds a vertex 240 units before and
	// after it, which an offset of 512 moves past the corner on the
	// inside of the turn unless they move along the line with it.
	line := [][2]i16{{0, 0}, {1000, 0}, {1000, 1000}}
	expected := [][2]f64{{0.0, 512.0}, {248.0, 512.0}, {488.0, 512.0}, {488.0, 752.0}, {488.0, 1000.0}}
	for side in ([]Vertex_Side{.Left, .Right}) {
		vertices := offset_vertices(line, 512.0, side)
		testing.expectf(t, slice.equal(vertices, expected), "%v: %v", side, vertices)
	}
}

// The replay oracle's corpus (testdata/replay/line_add_line.md): each line that
// the oracle's render suite meshed, into empty buffers, makes the vertices,
// progress, indexes and segments that it made.
@(test)
port__layers__line__mesh__replay_line_add_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_lines(t, "testdata/replay/line_add_line.jsonl", 1000)
}

// As above, of generated lines (testdata/layers_line/README.md): rings and lines
// of too few points, ones as long as the distance's range, and ones that turn
// back on themselves among them.
@(test)
port__layers__line__mesh__generated_lines_mesh_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_lines(t, "testdata/layers_line/meshes.jsonl", 423)
}

// Replays the `count` cases of the file `name`, a line of JSON each, with one
// scratch.
replay_lines :: proc(t: ^testing.T, name: string, count: int) {
	path := testkit.package_file(name)
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	scratch := line_scratch_default()
	defer line_scratch_destroy(&scratch)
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
		if !replay_add_line(t, line_number, doc.root, &scratch) {
			return
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, line_number, count)
}

// Meshes the line of `replay_case` and compares what that makes with the case's
// result.
replay_add_line :: proc(
	t: ^testing.T,
	line_number: int,
	replay_case: serde_json.Value,
	scratch: ^Line_Scratch,
) -> bool {
	test, _ := serde_json.value_as_str(replay_member(replay_case, "test"))
	input, output := replay_member(replay_case, "in"), replay_member(replay_case, "out")

	line := make([dynamic][2]i16, context.temp_allocator)
	for point in replay_array(replay_member(input, "line")) {
		p := replay_integers(2, point)
		append(&line, ([2]i16)(p))
	}
	from := replay_member(input, "options")
	options := Line_Options {
		miter_limit = f32(replay_float(replay_member(from, "miter_limit"))),
		round_limit = f32(replay_float(replay_member(from, "round_limit"))),
	}
	options.closed, _ = serde_json.value_as_bool(replay_member(from, "closed"))
	overscaling, _ := serde_json.value_as_i64(replay_member(from, "overscaling"))
	options.overscaling = u32(overscaling)
	join, _ := serde_json.value_as_str(replay_member(from, "join"))
	switch join {
	case "Miter":
		options.join = .Miter
	case "Bevel":
		options.join = .Bevel
	case "Round":
		options.join = .Round
	case:
		return testing.expectf(t, false, "line %d (%s): the join %q", line_number, test, join)
	}
	cap_, _ := serde_json.value_as_str(replay_member(from, "cap"))
	switch cap_ {
	case "Butt":
		options.cap = .Butt
	case "Round":
		options.cap = .Round
	case "Square":
		options.cap = .Square
	case:
		return testing.expectf(t, false, "line %d (%s): the cap %q", line_number, test, cap_)
	}
	if clip := replay_member(from, "clip"); !serde_json.value_is_null(clip) {
		row, _ := serde_json.value_as_i64(replay_member(clip, "row"))
		options.clip = Line_Clip {
			start = replay_float(replay_member(clip, "start")),
			end   = replay_float(replay_member(clip, "end")),
			row   = u32(row),
		}
	}

	vertices: [dynamic]Line_Layout_Vertex
	defer delete(vertices)
	progress: [dynamic]Line_Progress_Vertex
	defer delete(progress)
	indexes: [dynamic]u16
	defer delete(indexes)
	segments: [dynamic]Segment_Base
	defer delete(segments)
	triangles := Indexed {
		indexes  = &indexes,
		segments = &segments,
	}
	add_line(Line_Output_Map{vertices = &vertices}, &progress, &triangles, scratch, line[:], &options)

	expected_vertices := replay_array(replay_member(output, "vertices"))
	expected_progress := replay_array(replay_member(output, "progress"))
	expected_indexes := replay_array(replay_member(output, "indexes"))
	expected_segments := replay_array(replay_member(output, "segments"))
	counts := [4]int{len(vertices), len(progress), len(indexes), len(segments)}
	expected_counts := [4]int {
		len(expected_vertices),
		len(expected_progress),
		len(expected_indexes),
		len(expected_segments),
	}
	if counts != expected_counts {
		return testing.expectf(t, false, "line %d (%s): %v, not %v", line_number, test, counts, expected_counts)
	}
	for vertex, i in vertices {
		parts := replay_array(expected_vertices[i])
		a1, a2, a3 := replay_integers(2, parts[0]), replay_integers(4, parts[1]), replay_integers(2, parts[2])
		expected := Line_Layout_Vertex {
			a1 = ([2]i16)(a1),
			a2 = ([4]u8)(a2),
			a3 = ([2]i8)(a3),
		}
		if vertex != expected {
			return testing.expectf(
				t,
				false,
				"line %d (%s), vertex %d: %v, not %v",
				line_number,
				test,
				i,
				vertex,
				expected,
			)
		}
	}
	for vertex, i in progress {
		parts := replay_array(expected_progress[i])
		expected := [2]f32{f32(replay_float(parts[0])), f32(replay_float(parts[1]))}
		if transmute([2]u32)vertex.a1 != transmute([2]u32)expected {
			return testing.expectf(
				t,
				false,
				"line %d (%s), progress %d: %v, not %v",
				line_number,
				test,
				i,
				vertex.a1,
				expected,
			)
		}
	}
	for index, i in indexes {
		expected, _ := serde_json.value_as_i64(expected_indexes[i])
		if i64(index) != expected {
			return testing.expectf(
				t,
				false,
				"line %d (%s), index %d: %d, not %d",
				line_number,
				test,
				i,
				index,
				expected,
			)
		}
	}
	for segment, i in segments {
		parts := replay_array(expected_segments[i])
		n := replay_integers(6, expected_segments[i])
		expected := Segment_Base {
			vertex_offset  = int(n[0]),
			index_offset   = int(n[1]),
			vertex_length  = int(n[2]),
			index_length   = int(n[3]),
			base_instance  = int(n[4]),
			instance_count = int(n[5]),
			sort_key       = f32(replay_float(parts[6])),
		}
		if segment != expected {
			return testing.expectf(
				t,
				false,
				"line %d (%s), segment %d: %v, not %v",
				line_number,
				test,
				i,
				segment,
				expected,
			)
		}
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

// The first `N` integers of a list.
replay_integers :: proc($N: int, v: serde_json.Value) -> [N]i64 {
	integers: [N]i64
	for value, i in replay_array(v)[:N] {
		integers[i], _ = serde_json.value_as_i64(value)
	}
	return integers
}

// The options of a line whose layout sets nothing.
LINE_OPTIONS_DEFAULT :: Line_Options {
	join        = .Miter,
	cap         = .Butt,
	miter_limit = 2.0,
	round_limit = 1.05,
	overscaling = 1,
}
