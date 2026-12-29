package mln_builtins

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The size of a label placed along a line.
@(private)
Anchors_Line_Label :: struct {
	// The width of the label's shaped text, in shaping units.
	text_width: f32,
	// The width of the label's shaped icon, in shaping units.
	icon_width: f32,
	// The text's glyph size, in shaping units.
	glyph_size: f32,
	// Tile units per shaping unit.
	box_scale:  f32,
}

// The label's length along the line, in shaping units.
@(private = "file")
anchors_line_label_shaped_length :: proc(self: ^Anchors_Line_Label) -> f32 {
	return support.max_num(self.text_width, self.icon_width)
}

// The label's length along the line, in tile units.
@(private)
anchors_line_label_length :: proc(self: ^Anchors_Line_Label) -> f32 {
	return anchors_line_label_shaped_length(self) * self.box_scale
}

// The stretch of line, in tile units, over which the line's turns may
// add up to the maximum angle; 0 for a label without text, whose turns
// aren't checked.
@(private = "file")
anchors_line_label_angle_window :: proc(self: ^Anchors_Line_Label) -> f32 {
	return 0.0 if self.text_width == 0.0 else f32(3.0) / f32(5.0) * self.glyph_size * self.box_scale
}

// Whether the label fits on `line` at `anchor` without the line turning
// by more than `max_angle` within the angle window.
@(private = "file")
anchors_line_label_fits :: proc(
	self: ^Anchors_Line_Label,
	line: []mln_style.Geometry_Coordinate,
	anchor: ^Anchor,
	max_angle: f32,
) -> bool {
	window := anchors_line_label_angle_window(self)
	return window == 0.0 || check_max_angle(line, anchor, anchors_line_label_length(self), window, max_angle)
}

// An anchor that `line_anchors_where` found, and where it is along its line.
@(private)
Line_Anchor :: struct {
	// The anchor, its point rounded to the line's units.
	anchor:   Anchor,
	// The anchor's distance from the line's start, along it.
	distance: f32,
}

// The anchors of labels repeated along `line` about every `spacing` tile
// units, on the parts of the line within the tile where the whole label
// fits and the line turns by at most `max_angle` radians under it. The
// first is placed so that labels in an overscaled tile line up with those
// of its parent.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
line_anchors :: proc(
	line: []mln_style.Geometry_Coordinate,
	label: ^Anchors_Line_Label,
	spacing: f32,
	max_angle: f32,
	overscaling: f32,
	allocator := context.allocator,
) -> []Anchor {
	found := line_anchors_where(
		line,
		label,
		spacing,
		max_angle,
		overscaling,
		proc(point: [2]f32) -> bool {return true},
		context.temp_allocator,
	)
	anchors := make([dynamic]Anchor, 0, len(found), allocator)
	for line_anchor in found {
		append(&anchors, line_anchor.anchor)
	}
	return anchors[:]
}

// The anchors of `line_anchors` whose exact points, before rounding,
// `keep`, which gets `data`, keeps. They are chosen as if every anchor were
// kept, so that keeping a part of the line doesn't move them.
//
// Returns memory from `allocator`; free it with `delete`.
@(private)
line_anchors_where :: proc {
	line_anchors_where_plain,
	line_anchors_where_data,
}

@(private = "file", require_results)
line_anchors_where_plain :: proc(
	line: []mln_style.Geometry_Coordinate,
	label: ^Anchors_Line_Label,
	spacing: f32,
	max_angle: f32,
	overscaling: f32,
	keep: proc(point: [2]f32) -> bool,
	allocator := context.allocator,
) -> []Line_Anchor {
	return line_anchors_where_data(
		line,
		label,
		spacing,
		max_angle,
		overscaling,
		proc(point: [2]f32, keep: proc(point: [2]f32) -> bool) -> bool {return keep(point)},
		keep,
		allocator,
	)
}

@(private = "file", require_results)
line_anchors_where_data :: proc(
	line: []mln_style.Geometry_Coordinate,
	label: ^Anchors_Line_Label,
	spacing: f32,
	max_angle: f32,
	overscaling: f32,
	keep: proc(point: [2]f32, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> []Line_Anchor {
	if len(line) == 0 {
		return nil
	}
	first := line[0]
	label_length := anchors_line_label_length(label)

	// A line that starts on the tile's edge continues from the neighboring
	// tile.
	continued_line :=
		first.x == 0 || i32(first.x) == mln_style.EXTENT || first.y == 0 || i32(first.y) == mln_style.EXTENT

	// Keep at least a quarter of the spacing between long labels.
	spacing := spacing
	spacing = support.max_num(spacing, label_length + spacing / 4.0)

	// A line that doesn't continue gets a fixed extra offset, to avoid
	// collisions at T intersections.
	offset: f32
	if continued_line {
		offset = math.mod(spacing / 2.0 * overscaling, spacing)
	} else {
		fixed_extra_offset := label.glyph_size * 2.0
		offset = math.mod(
			(anchors_line_label_shaped_length(label) / 2.0 + fixed_extra_offset) * label.box_scale * overscaling,
			spacing,
		)
	}

	length := anchor_line_length(line)
	resampled := resample(line, label, offset, spacing, max_angle, length, keep, data, allocator)
	if !resampled.any_fits && !continued_line {
		// Try one anchor in the middle of the line. This matters most for
		// short lines in overscaled tiles, whose offset lines labels up with
		// the parent tile's rather than putting them near the line's start.
		resampled_destroy(&resampled)
		return resample(line, label, length / 2.0, spacing, max_angle, length, keep, data, allocator).kept[:]
	}
	return resampled.kept[:]
}

// What `resample` found. Free it with `resampled_destroy`.
@(private)
Resampled :: struct {
	// The anchors kept.
	kept:     [dynamic]Line_Anchor, // Owned.
	// Whether the label fits at any anchor, kept or not.
	any_fits: bool,
}

@(private)
resampled_destroy :: proc(self: ^Resampled) {
	delete(self.kept)
	self^ = {}
}

// The anchors at `offset` and every `spacing` after it along `line`, of
// length `length`, where the label fits and `keep`, which gets `data`, keeps the
// exact point.
// An anchor that isn't kept is checked for fit only until one fits.
//
// Returns memory from `allocator`; free it with `resampled_destroy`.
@(private)
resample :: proc(
	line: []mln_style.Geometry_Coordinate,
	label: ^Anchors_Line_Label,
	offset: f32,
	spacing: f32,
	max_angle: f32,
	length: f32,
	keep: proc(point: [2]f32, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> Resampled {
	assert(spacing > 0.0) // Layout keeps it at a pixel or more.
	half_label_length := anchors_line_label_length(label) / 2.0
	in_tile :: proc(v: f32) -> bool {
		return 0.0 <= v && v < f32(mln_style.EXTENT)
	}

	resampled := Resampled {
		kept = make([dynamic]Line_Anchor, allocator),
	}
	segment_start := f32(0.0)
	next := offset
	it := segments(line)
	for a, b in segments_next(&it) {
		segment_length := linalg.distance(a, b)
		segment_end := segment_start + segment_length
		angle := glam.vec2_to_angle(b - a)
		for next < segment_end {
			point := a + (b - a) * ((next - segment_start) / segment_length)
			if in_tile(point.x) &&
			   in_tile(point.y) &&
			   next >= half_label_length &&
			   next + half_label_length <= length {
				kept := keep(point, data)
				if kept || !resampled.any_fits {
					anchor := Anchor {
						point   = glam.vec2_round(point),
						angle   = angle,
						segment = it.index - 1,
					}
					if anchors_line_label_fits(label, line, &anchor, max_angle) {
						resampled.any_fits = true
						if kept {
							append(&resampled.kept, Line_Anchor{anchor = anchor, distance = next})
						}
					}
				}
			}
			// In a deeply overscaled tile even a pixel can be smaller
			// than the precision of the distance along the ancestor's line.
			previous := next
			next += spacing
			if next == previous {
				return resampled
			}
		}
		segment_start = segment_end
	}
	return resampled
}

// The anchor of a label at the middle of `line`, if it fits there without
// the line turning by more than `max_angle` radians under it.
@(private, require_results)
center_anchor :: proc(
	line: []mln_style.Geometry_Coordinate,
	label: ^Anchors_Line_Label,
	max_angle: f32,
) -> (
	anchor: Anchor,
	ok: bool,
) {
	center := anchor_line_length(line) / 2.0
	segment_start := f32(0.0)
	it := segments(line)
	for a, b in segments_next(&it) {
		segment_length := linalg.distance(a, b)
		if segment_start + segment_length > center {
			anchor = {
				point   = glam.vec2_round(a + (b - a) * ((center - segment_start) / segment_length)),
				angle   = glam.vec2_to_angle(b - a),
				segment = it.index - 1,
			}
			if !anchors_line_label_fits(label, line, &anchor, max_angle) {
				return {}, false
			}
			return anchor, true
		}
		segment_start += segment_length
	}
	return {}, false
}
