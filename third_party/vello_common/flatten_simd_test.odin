#+test
#+private file
package mln_third_party_vello_common

import "core:math"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import kurbo "mln:third_party/kurbo"

flatten :: proc(level: Level, path: ^kurbo.Bez_Path, affine: kurbo.Affine, cull_bbox: Rect_U16) -> [dynamic]Line {
	lines := make([dynamic]Line)
	ctx: Flatten_Ctx
	defer flatten_ctx_destroy(&ctx)
	flatten_fill(level, path.elements[:], affine, &lines, &ctx, cull_bbox)
	return lines
}

EVERYWHERE :: Rect_U16{0, 0, max(u16), max(u16)}

@(test)
port__flatten_simd__tests__lines_outside_cull_bbox_are_culled :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := kurbo.bez_path_make()
	defer kurbo.bez_path_destroy(&path)
	kurbo.bez_path_move_to(&path, {10, 70})
	// Left of the box: kept, as it adds winding.
	kurbo.bez_path_line_to(&path, {10, 10})
	// Above the row of strips of the box's top edge: culled.
	kurbo.bez_path_line_to(&path, {80, 10})
	// Right of the box: culled.
	kurbo.bez_path_line_to(&path, {80, 21})
	// Above the box, but in the row of strips of its top edge: kept.
	kurbo.bez_path_line_to(&path, {40, 21})
	// Across the box: kept.
	kurbo.bez_path_line_to(&path, {40, 70})
	// Below the box: culled, as is the line that closes the subpath.
	kurbo.bez_path_line_to(&path, {90, 70})
	kurbo.bez_path_close_path(&path)
	// Goes on from the first point of the closed subpath.
	kurbo.bez_path_line_to(&path, {30, 40})
	// Subpaths right of the box that aren't closed, the second one at the end.
	kurbo.bez_path_move_to(&path, {70, 30})
	kurbo.bez_path_line_to(&path, {75, 50})
	kurbo.bez_path_move_to(&path, {70, 55})
	kurbo.bez_path_line_to(&path, {75, 58})

	// The box's top edge is in the row of strips that begins at y = 20.
	lines := flatten(level_detect(), &path, kurbo.AFFINE_IDENTITY, {20, 22, 60, 60})
	defer delete(lines)
	expected := []Line {
		{{10, 70}, {10, 10}},
		{{80, 21}, {40, 21}},
		{{40, 21}, {40, 70}},
		{{10, 70}, {30, 40}},
		{{30, 40}, {10, 70}},
	}
	testing.expect_value(t, len(lines), len(expected))
	for line, i in lines[:min(len(lines), len(expected))] {
		testing.expect_value(t, line, expected[i])
	}
}

@(test)
port__flatten_simd__tests__cubic_flattening_does_not_depend_on_position :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := kurbo.bez_path_make()
	defer kurbo.bez_path_destroy(&path)
	kurbo.bez_path_move_to(&path, {21, 45})
	kurbo.bez_path_curve_to(&path, {42, 38}, {8, 12}, {41, 39})
	kurbo.bez_path_close_path(&path)

	at_origin := flatten(level_detect(), &path, kurbo.AFFINE_IDENTITY, EVERYWHERE)
	defer delete(at_origin)
	for dy in ([]int{2048, 4000, 16000, 60000}) {
		translated := flatten(level_detect(), &path, kurbo.affine_translate({0, f64(dy)}), EVERYWHERE)
		defer delete(translated)
		testing.expect_value(t, len(translated), len(at_origin))
		for a, i in at_origin[:min(len(at_origin), len(translated))] {
			b := translated[i]
			offset := [2]f32{0, f32(dy)}
			// The translated points differ only by their rounding to f32.
			for d in ([]f32{abs(a.p0.x - b.p0.x), abs(a.p0.y - (b.p0.y - offset.y)), abs(a.p1.x - b.p1.x), abs(a.p1.y - (b.p1.y - offset.y))}) {
				testing.expectf(t, d <= 1e-2, "the line %d is off after a move by %d", i, dy)
			}
		}
	}
}

@(test)
port__flatten_simd__tests__gently_s_shaped_cubics_flatten_to_finite_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The middle quadratic curve of each of these is straight as far as f32 can
	// tell.
	cubics := [][4]kurbo.Point {
		{{100, 100}, {93, 130}, {89, 140}, {82, 170}},
		{{0, 0}, {0, 6}, {4, 17}, {4, 23}},
		{{0, 0}, {1, 10}, {4, 17}, {5, 27}},
	}
	for level in test_levels() {
		for c, n in cubics {
			path := kurbo.bez_path_make()
			defer kurbo.bez_path_destroy(&path)
			kurbo.bez_path_move_to(&path, c[0])
			kurbo.bez_path_curve_to(&path, c[1], c[2], c[3])
			kurbo.bez_path_close_path(&path)
			lines := flatten(level, &path, kurbo.AFFINE_IDENTITY, EVERYWHERE)
			defer delete(lines)
			testing.expectf(t, len(lines) > 0, "the cubic %d has no lines", n)
			for l in lines {
				for v in ([]f32{l.p0.x, l.p0.y, l.p1.x, l.p1.y}) {
					testing.expectf(t, support.is_finite(v), "a line of the cubic %d isn't finite", n)
				}
			}
		}
	}
}

// Of all finite floats, one in 4099.
@(test)
port__flatten_simd__tests__accuracy :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bits: u64 = 0; bits <= u64(max(u32)); bits += 4099 {
		value := transmute(f32)u32(bits)
		if !support.is_finite(value) {
			continue
		}
		root := support.ceil(math.pow(f64(value), 1.0 / 6.0))
		want := clamp(support.saturating_cast(int, root), 1, MAX_QUADS)
		got := estimate_quads(f64(value))
		if got != want {
			testing.expectf(t, false, "the float of the bits %x: %d, not %d", bits, got, want)
			return
		}
	}
}
