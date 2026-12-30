package mln_builtins

import "core:math"
import "core:math/linalg"
import "mln:support"
import glam "mln:third_party/glam"

// Join geometry shared by line clipping and layout.

// The longest miter vector that `line-offset` moves a join along, as a
// multiple of the offset: the longest that the offset's bytes hold.
@(private = "file")
MAX_OFFSET_MITER_LENGTH :: f64(2.0)

// The miter lengths over which `line-offset` eases from a join's miter
// vector to its vertices' own normals. The bisector of a turn this sharp
// points along the line rather than across it, so a join offset along it
// would move forward past its neighbors instead of to the side.
@(private = "file")
OFFSET_FALLBACK :: [2]f64{3.0, 8.0}

// How a line turns at a vertex.
@(private)
Turn :: struct {
	// The normals of the segments before and after the vertex.
	prev_normal:    [2]f64,
	next_normal:    [2]f64,
	// The normal that bisects them: zero where the line turns back on
	// itself.
	join_normal:    [2]f64,
	cos_half_angle: f64,
	// How much longer than the line is wide a miter join is.
	miter_length:   f64,
}

@(private, require_results)
turn_make :: #force_inline proc(prev_normal, next_normal: [2]f64) -> Turn {
	join_normal := glam.d_vec2_normalize_or_zero(prev_normal + next_normal)
	cos_half_angle := linalg.dot(join_normal, next_normal)
	miter_length := math.INF_F64 if cos_half_angle == 0.0 else 1.0 / cos_half_angle
	return {
		prev_normal = prev_normal,
		next_normal = next_normal,
		join_normal = join_normal,
		cos_half_angle = cos_half_angle,
		miter_length = miter_length,
	}
}

// Change in the combined length of the two segments for a unit
// offset. The join moves along the incoming tangent and back
// along the outgoing one.
@(private, require_results)
turn_offset_distance :: proc(self: ^Turn) -> f64 {
	incoming := -glam.d_vec2_perp(self.prev_normal)
	outgoing := -glam.d_vec2_perp(self.next_normal)
	return(
		linalg.dot(incoming, turn_offset(self, self.prev_normal)) -
		linalg.dot(outgoing, turn_offset(self, self.next_normal)) \
	)
}

@(private, require_results)
turn_turns_left :: proc(self: ^Turn) -> bool {
	return linalg.cross(self.prev_normal, self.next_normal) > 0.0
}

// The direction `line-offset` moves the left vertex at this turn whose
// own normal is `normal_`. The two offset segments meet on the bisector,
// a miter length out, so every vertex of a join moves there, up to
// `MAX_OFFSET_MITER_LENGTH` and easing back to `normal_` past
// `OFFSET_FALLBACK`. Where the line goes straight on, or ends, that's
// the segment's normal.
@(private, require_results)
turn_offset :: proc(self: ^Turn, normal_: [2]f64) -> [2]f64 {
	if self.miter_length <= OFFSET_FALLBACK[0] {
		return turn_miter_offset(self)
	}
	return linalg.lerp(turn_miter_offset(self), normal_, turn_offset_fallback(self))
}

@(private, require_results)
turn_miter_offset :: proc(self: ^Turn) -> [2]f64 {
	return self.join_normal * support.min_num(self.miter_length, MAX_OFFSET_MITER_LENGTH)
}

// How far, from 0 to 1, `OFFSET_FALLBACK` eases this turn's offsets
// back to their vertices' normals.
@(private = "file", require_results)
turn_offset_fallback :: proc(self: ^Turn) -> f64 {
	start, end := expand_values(OFFSET_FALLBACK)
	return support.clamp_nan((self.miter_length - start) / (end - start), 0.0, 1.0)
}

// The direction `line-offset` moves the left vertex near this turn on
// the segment of `normal_`, which `turn_offset` would otherwise move
// past it, folding the line back on itself where it turns: across the
// segment by one offset, as any vertex of the segment, and along it as
// far as the join moves, up to what the offset's bytes hold.
@(private, require_results)
turn_offset_near :: proc(self: ^Turn, normal_: [2]f64) -> [2]f64 {
	miter := turn_miter_offset(self)
	max_along := math.sqrt(MAX_OFFSET_MITER_LENGTH * MAX_OFFSET_MITER_LENGTH - 1.0)
	along := glam.d_vec2_clamp_length_max(miter - normal_ * linalg.dot(miter, normal_), max_along)
	return linalg.lerp(normal_ + along, normal_, turn_offset_fallback(self))
}
