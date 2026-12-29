#+test
#+private file
package mln_third_party_skrifa

// The golden tests give `compute_segments`, `link_segments`, `compute_edges`
// and `compute_blue_edges` the outlines and metrics that the oracle gave
// skrifa's, and compare the segments and edges with the ones it found
// (testdata/autohint-topo-09/README.md describes the text).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import read_fonts "mln:third_party/read_fonts"

@(test)
port__outline__autohint__topo__tests__segment_adjust_height_extreme_values_do_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	segment := SEGMENT_DEFAULT
	segment.height = max(i16)
	// Just don't panic with overflow
	segment_adjust_height(&segment, min(i32), max(i32))
	segment_adjust_height(&segment, max(i32), min(i32))
}

@(test)
port__outline__autohint__topo__a_cloned_axis_shares_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	axis := topo_axis_make(.Vertical, .Clockwise)
	defer topo_axis_destroy(&axis)
	append(&axis.segments, Segment{dir = .Right, pos = 3})
	append(&axis.edges, Edge{dir = .Left, fpos = 5})
	clone := topo_axis_clone(&axis)
	defer topo_axis_destroy(&clone)
	axis.segments[0].pos = 4
	clear(&axis.edges)
	testing.expect_value(t, clone.dim, Dimension.Vertical)
	testing.expect_value(t, clone.major_dir, Direction.Right)
	if testing.expect_value(t, len(clone.segments), 1) {
		testing.expect_value(t, clone.segments[0], Segment{dir = .Right, pos = 3})
	}
	if testing.expect_value(t, len(clone.edges), 1) {
		testing.expect_value(t, clone.edges[0], Edge{dir = .Left, fpos = 5})
	}
}

@(test)
port__outline__autohint__topo__golden__font_glyphs_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "testdata/autohint-topo-09/fonts.txt")
}

@(test)
port__outline__autohint__topo__golden__synthesized_outlines_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "testdata/autohint-topo-09/synthesized.txt")
}

// Mismatching lines reported before a golden test gives up.
GOLDEN_MAX_MISMATCHES :: 10

// What the topology analysis of one axis reads besides the outline.
Golden_Axis :: struct {
	top_to_bottom:  bool,
	y_scale:        i32,
	max_width:      Maybe(i32),
	metrics:        Scaled_Axis_Metrics, // Of its fields, only `scale` and `width_metrics` are set.
	scale:          Scale,
	unscaled_blues: [dynamic]Unscaled_Blue, // Owned.
	blues:          [dynamic]Scaled_Blue, // Owned.
}

golden_check :: proc(t: ^testing.T, rel: string) {
	path := testkit.package_file(rel)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return
	}
	defer delete(data)

	outline := outline_default()
	defer outline_destroy(&outline)
	axis := topo_axis_default()
	defer topo_axis_destroy(&axis)
	input: Golden_Axis
	defer {
		delete(input.unscaled_blues)
		delete(input.blues)
	}
	label: string
	group: Script_Group
	next_segment, next_edge: int
	actual := strings.builder_make()
	defer strings.builder_destroy(&actual)

	outlines, mismatches, line_number: int
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		line_number += 1
		rest := line
		tag, _ := strings.fields_iterator(&rest)
		strings.builder_reset(&actual)
		switch tag {
		case "outline":
			outlines += 1
			label, _ = strings.fields_iterator(&rest)
			outline.units_per_em = golden_int(t, &rest, i32)
			group = Script_Group(golden_int(t, &rest, u8))
			outline.orientation = nil
			if orientation, ok := golden_maybe(t, &rest, u8).?; ok {
				outline.orientation = Orientation(orientation)
			}
			clear(&outline.contours)
			clear(&outline.points)
			continue
		case "c":
			append(
				&outline.contours,
				Contour{first_ix = golden_int(t, &rest, u16), last_ix = golden_int(t, &rest, u16)},
			)
			continue
		case "p":
			append(
				&outline.points,
				Point {
					flags = transmute(read_fonts.Point_Flags)golden_int(t, &rest, u8),
					fx = golden_int(t, &rest, i32),
					fy = golden_int(t, &rest, i32),
					in_dir = Direction(golden_int(t, &rest, i8)),
					out_dir = Direction(golden_int(t, &rest, i8)),
					next_ix = golden_int(t, &rest, u16),
					prev_ix = golden_int(t, &rest, u16),
				},
			)
			continue
		case "axis":
			dim := Dimension(golden_int(t, &rest, u8))
			input.top_to_bottom = golden_int(t, &rest, u8) != 0
			input.metrics = Scaled_Axis_Metrics {
				dim   = dim,
				scale = golden_int(t, &rest, i32),
			}
			input.metrics.width_metrics.edge_distance_threshold = golden_int(t, &rest, i32)
			input.y_scale = golden_int(t, &rest, i32)
			input.max_width = golden_maybe(t, &rest, i32)
			input.scale = Scale {
				x_scale      = golden_int(t, &rest, i32),
				y_scale      = golden_int(t, &rest, i32),
				units_per_em = outline.units_per_em,
			}
			clear(&input.unscaled_blues)
			clear(&input.blues)
			continue
		case "b":
			unscaled := Unscaled_Blue {
				position  = golden_int(t, &rest, i32),
				overshoot = golden_int(t, &rest, i32),
				zones     = transmute(Blue_Zones)golden_int(t, &rest, u16),
			}
			append(&input.unscaled_blues, unscaled)
			append(
				&input.blues,
				Scaled_Blue {
					position = {scaled = golden_int(t, &rest, i32), fitted = golden_int(t, &rest, i32)},
					overshoot = {scaled = golden_int(t, &rest, i32), fitted = golden_int(t, &rest, i32)},
					zones = unscaled.zones,
					is_active = golden_int(t, &rest, u8) != 0,
				},
			)
			continue
		case "result":
			ok := golden_run(t, label, &outline, &axis, &input, group)
			next_segment = 0
			next_edge = 0
			fmt.sbprintf(
				&actual,
				"result %d %d %d %d",
				int(ok),
				i8(axis.major_dir),
				len(axis.segments),
				len(axis.edges),
			)
		case "s":
			if next_segment < len(axis.segments) {
				golden_write_segment(&actual, axis.segments[next_segment])
			}
			next_segment += 1
		case "e":
			if next_edge < len(axis.edges) {
				golden_write_edge(&actual, axis.edges[next_edge])
			}
			next_edge += 1
		case:
			testing.expectf(t, false, "%s:%d: unknown line %q", rel, line_number, line)
			return
		}
		if strings.to_string(actual) != line {
			testing.expectf(
				t,
				false,
				"%s:%d (%s, %v):\n  expected %s\n       got %s",
				rel,
				line_number,
				label,
				axis.dim,
				line,
				strings.to_string(actual),
			)
			mismatches += 1
			if mismatches == GOLDEN_MAX_MISMATCHES {
				return
			}
		}
	}
	testing.expectf(t, outlines > 0, "%s holds no outline", rel)
}

// Analyzes `outline` along the input's axis as `hint_outline_impl` does.
golden_run :: proc(
	t: ^testing.T,
	label: string,
	outline: ^Outline,
	axis: ^Topo_Axis,
	input: ^Golden_Axis,
	group: Script_Group,
) -> (
	ok: bool,
) {
	dim := input.metrics.dim
	topo_axis_reset(axis, dim, outline.orientation)
	ok = compute_segments(outline, axis, group)
	for point, ix in outline.points {
		u, v := point.fx, point.fy
		if dim == .Vertical {
			u, v = v, u
		}
		if point.u != u || point.v != v {
			testing.expectf(t, false, "%s: point %d: (u, v) is (%d, %d)", label, ix, point.u, point.v)
			break
		}
	}
	link_segments(outline, axis, input.metrics.scale, group, input.max_width)
	compute_edges(axis, &input.metrics, input.top_to_bottom, input.y_scale, group)
	compute_blue_edges(axis, &input.scale, input.unscaled_blues[:], input.blues[:], group)
	return ok
}

golden_write_segment :: proc(b: ^strings.Builder, s: Segment) {
	fmt.sbprintf(
		b,
		"s %d %d %d %d %d %d %d %d %d",
		transmute(u8)s.flags,
		i8(s.dir),
		s.pos,
		s.delta,
		s.min_coord,
		s.max_coord,
		s.height,
		s.score,
		s.len,
	)
	golden_write_maybe(b, s.link_ix)
	golden_write_maybe(b, s.serif_ix)
	fmt.sbprintf(b, " %d %d", s.first_ix, s.last_ix)
	golden_write_maybe(b, s.edge_ix)
	golden_write_maybe(b, s.edge_next_ix)
}

golden_write_edge :: proc(b: ^strings.Builder, e: Edge) {
	fmt.sbprintf(b, "e %d %d %d %d %d", e.fpos, e.opos, e.pos, transmute(u8)e.flags, i8(e.dir))
	if blue, ok := e.blue_edge.?; ok {
		fmt.sbprintf(b, " %d %d", blue.scaled, blue.fitted)
	} else {
		strings.write_string(b, " - -")
	}
	if blue, ok := e.blue_provenance.?; ok {
		fmt.sbprintf(b, " %d %d", blue.index, int(blue.is_shoot))
	} else {
		strings.write_string(b, " - -")
	}
	golden_write_maybe(b, e.link_ix)
	golden_write_maybe(b, e.serif_ix)
	fmt.sbprintf(b, " %d %d %d", e.scale, e.first_ix, e.last_ix)
}

golden_write_maybe :: proc(b: ^strings.Builder, value: Maybe(u16)) {
	if v, ok := value.?; ok {
		fmt.sbprintf(b, " %d", v)
	} else {
		strings.write_string(b, " -")
	}
}

// The next field of a golden line as a `T`.
golden_int :: proc(t: ^testing.T, rest: ^string, $T: typeid, loc := #caller_location) -> T {
	value, ok := golden_maybe(t, rest, T, loc).?
	testing.expect(t, ok, "a number is missing", loc = loc)
	return value
}

// The next field of a golden line as a `T`; `-` is nil.
golden_maybe :: proc(t: ^testing.T, rest: ^string, $T: typeid, loc := #caller_location) -> Maybe(T) {
	field, _ := strings.fields_iterator(rest)
	if field == "-" {
		return nil
	}
	value, ok := strconv.parse_i64(field, 10)
	testing.expectf(t, ok && i64(T(value)) == value, "%q is not a number the line allows", field, loc = loc)
	return T(value)
}
