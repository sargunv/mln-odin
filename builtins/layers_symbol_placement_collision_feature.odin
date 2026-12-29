package mln_builtins

import "core:c/libc"
import "core:math"
import "core:math/linalg"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// derive(Wire)
@(private)
Collision_Box :: struct {
	// the box is centered around the anchor point
	anchor:                      [2]f32,

	// distances to the edges from the anchor
	x1:                          f32,
	y1:                          f32,
	x2:                          f32,
	y2:                          f32,
	signed_distance_from_anchor: f32,
}

// How a feature's collision shapes are represented.
// derive(Wire)
@(private)
Line_Collision :: union #no_nil {
	// Not along a line: `boxes` holds a single box around the anchor.
	Line_Collision_None,
	// Pre-built circles along the line in `boxes`, for a label centred on
	// its anchor with no line offset, whose unflipped and flipped spans
	// match.
	Line_Collision_Prebuilt,
	// Circles built at placement time along the label's projected glyph
	// path, each with this `radius` in tile units. Used when the label is
	// off-centre along its line or has a line offset, so its span depends
	// on the view's flip or offset path.
	Line_Collision_Along_Path,
}

@(private)
Line_Collision_None :: struct {}

@(private)
Line_Collision_Prebuilt :: struct {}

@(private)
Line_Collision_Along_Path :: struct {
	radius: f32,
}

// Free it with `collision_feature_destroy`.
// derive(Wire)
@(private)
Collision_Feature :: struct {
	// The feature's boxes, in its bucket's `Symbol_Instance_Pools`.
	boxes:           Pool_Range,
	indexed_feature: mln_engine.Indexed_Subfeature, // Owned.
	line_collision:  Line_Collision,
}

// Shares the indexed feature's names. Free it with `collision_feature_destroy`.
@(private, require_results)
collision_feature_clone :: proc(self: ^Collision_Feature) -> Collision_Feature {
	return {
		boxes = self.boxes,
		indexed_feature = mln_engine.indexed_subfeature_clone(&self.indexed_feature),
		line_collision = self.line_collision,
	}
}

@(private)
collision_feature_destroy :: proc(self: ^Collision_Feature) {
	mln_engine.indexed_subfeature_destroy(&self.indexed_feature)
	self^ = {}
}

@(private, require_results)
collision_feature_along_line :: proc(self: ^Collision_Feature) -> bool {
	_, none := self.line_collision.(Line_Collision_None)
	return !none
}

// How a label's shaped box is sized and placed as its collision box.
@(private)
Box_Layout :: struct {
	// Tile units per shaping unit.
	scale:   f32,
	// The padding around the scaled box, in tile units.
	padding: mln_style.Padding,
	// The label's rotation in degrees. A rotated label at a point collides
	// as its rotated box's envelope.
	rotate:  f32,
}

// The line a label follows.
@(private)
Along_Line :: struct {
	line:        []mln_style.Geometry_Coordinate, // Borrowed: valid during the call that takes the struct.
	// The tile's overscaling, which adds collision circles beyond the
	// label's ends for the labels that grow as a pitched map shows them
	// farther away.
	overscaling: f32,
	// `text-offset` / `text-radial-offset`, in `ONE_EM` units.
	offset:      [2]f32,
}

// The collision feature of shaped text: a box around `anchor`, or
// circles along the line for text that follows one.
//
// Adds the feature's boxes to `pool`, and copies `indexed_feature`. Free the
// feature with `collision_feature_destroy`.
@(private, require_results)
collision_feature_make_text :: proc(
	anchor: ^Anchor,
	shaped_text: ^mln_engine.Shaping,
	along_line: Maybe(Along_Line),
	layout: ^Box_Layout,
	indexed_feature: ^mln_engine.Indexed_Subfeature,
	pool: ^[dynamic]Collision_Box,
) -> Collision_Feature {
	bounds := shaped_text.bounds
	label: Maybe(Label_Box)
	if box, ok := label_box_make(bounds.left, bounds.top, bounds.right, bounds.bottom); ok {
		label = label_box_padded(label_box_scaled(box, layout.scale), &layout.padding)
	}
	return collision_feature_make(anchor, label, along_line, layout, indexed_feature, pool)
}

// The collision feature of a shaped icon: a box around `anchor`, also
// for icons that follow a line or the map's rotation, on the grounds
// that most icons are close enough to square. An icon fitted to its text
// collides with its fitted size.
//
// `shaped_icon` is nil without an icon. Adds the feature's boxes to `pool`, and
// copies `indexed_feature`. Free the feature with `collision_feature_destroy`.
@(private, require_results)
collision_feature_make_icon :: proc(
	anchor: ^Anchor,
	shaped_icon: ^mln_engine.Positioned_Icon,
	layout: ^Box_Layout,
	indexed_feature: ^mln_engine.Indexed_Subfeature,
	pool: ^[dynamic]Collision_Box,
) -> Collision_Feature {
	label: Maybe(Label_Box)
	if shaped_icon != nil {
		bounds := mln_engine.positioned_icon_text_fit_bounds(shaped_icon)
		collision_padding := shaped_icon.collision_padding
		scale := layout.scale
		if box, ok := label_box_make(bounds.left, bounds.top, bounds.right, bounds.bottom); ok {
			padding := mln_style.Padding {
				top    = collision_padding.top * scale,
				right  = collision_padding.right * scale,
				bottom = collision_padding.bottom * scale,
				left   = collision_padding.left * scale,
			}
			label = label_box_padded(label_box_padded(label_box_scaled(box, scale), &layout.padding), &padding)
		}
	}
	return collision_feature_make(anchor, label, nil, layout, indexed_feature, pool)
}

// Copies `indexed_feature`.
@(private = "file")
collision_feature_make :: proc(
	anchor: ^Anchor,
	label: Maybe(Label_Box),
	along_line: Maybe(Along_Line),
	layout: ^Box_Layout,
	indexed_feature: ^mln_engine.Indexed_Subfeature,
	pool: ^[dynamic]Collision_Box,
) -> Collision_Feature {
	boxes := pool_range_at_end(pool[:])
	line_collision: Line_Collision
	label_, has_label := label.?
	along_line_, has_line := along_line.?
	switch {
	case !has_label && has_line:
		line_collision = Line_Collision_Prebuilt{}
	case !has_label:
		line_collision = Line_Collision_None{}
	case has_line:
		size := label_.max - label_.min
		diameter := support.max_num(size.y, 10.0 * layout.scale)
		centered := along_line_.offset == {} && abs(label_.min.x + label_.max.x) <= 1e-3
		switch {
		case !(size.y > 0.0):
			line_collision = Line_Collision_Prebuilt{}
		case centered:
			circles := line_circles(along_line_, anchor, size.x, diameter)
			for circle in line_circles_next(&circles) {
				pool_range_push(&boxes, pool, circle)
			}
			line_collision = Line_Collision_Prebuilt{}
		case:
			line_collision = Line_Collision_Along_Path {
				radius = diameter / 2.0,
			}
		}
	case:
		box :=
			label_ if layout.rotate == 0.0 else label_box_rotated_envelope(label_, mln_style.deg2radf(layout.rotate))
		pool_range_push(
			&boxes,
			pool,
			Collision_Box{anchor = anchor.point, x1 = box.min.x, y1 = box.min.y, x2 = box.max.x, y2 = box.max.y},
		)
		line_collision = Line_Collision_None{}
	}
	return {
		boxes = boxes,
		indexed_feature = mln_engine.indexed_subfeature_clone(indexed_feature),
		line_collision = line_collision,
	}
}

// A label's box, relative to its anchor.
@(private = "file")
Label_Box :: struct {
	min: [2]f32,
	max: [2]f32,
}

// The box with these edges, or none for a label without one, whose
// edges are all 0.
@(private = "file")
label_box_make :: proc(left, top, right, bottom: f32) -> (label: Label_Box, ok: bool) {
	label = {
		min = {left, top},
		max = {right, bottom},
	}
	return label, label.min != {} || label.max != {}
}

@(private = "file")
label_box_scaled :: proc(self: Label_Box, scale: f32) -> Label_Box {
	return {min = self.min * scale, max = self.max * scale}
}

@(private = "file")
label_box_padded :: proc(self: Label_Box, padding: ^mln_style.Padding) -> Label_Box {
	return {min = self.min - [2]f32{padding.left, padding.top}, max = self.max + [2]f32{padding.right, padding.bottom}}
}

// The axis-aligned envelope of the box turned by `angle` radians.
@(private = "file")
label_box_rotated_envelope :: proc(self: Label_Box, angle: f32) -> Label_Box {
	rotation := glam.vec2_from_angle(angle)
	corners := [4][2]f32{self.min, {self.max.x, self.min.y}, {self.min.x, self.max.y}, self.max}
	for &corner in corners {
		corner = glam.vec2_rotate(rotation, corner)
	}
	envelope := Label_Box {
		min = corners[0],
		max = corners[0],
	}
	for corner in corners[1:] {
		envelope.min = glam.vec2_min(envelope.min, corner)
		envelope.max = glam.vec2_max(envelope.max, corner)
	}
	return envelope
}

// The collision circles, as square boxes of `diameter`, of a label of
// `length` along the line at `anchor`. The circles cover the label and,
// spaced out more and more, some of the line beyond each end, to collide
// labels that grow as a pitched map shows them farther away. None if the
// line doesn't reach back to the label's start.
//
// `it := line_circles(..); for circle in line_circles_next(&it)`.
@(private)
line_circles :: proc(along_line: Along_Line, anchor: ^Anchor, length, diameter: f32) -> Line_Circles_Iter {
	line, overscaling := along_line.line, along_line.overscaling
	radius := diameter / 2.0
	label_circles := max(support.saturating_cast(i32, math.floor(length / radius)), 1)
	// Overscaled tiles get more padding circles, slowly, to keep their cost
	// down.
	padding_circles := support.saturating_cast(
		i32,
		math.floor(f32(label_circles) * (1.0 + 0.4 * libc.log2f(overscaling)) / 2.0),
	)

	// The circles' centers, as distances along the line from the anchor. The
	// label's circles are `radius` apart, from one whose edge is on the
	// label's start; the padding circles are twice as far apart.
	first_center := -length / 2.0 + radius

	// Walk back far enough for the padding circles over an eighth of the
	// label's length before its start.
	segment := anchor.segment.? or_else 0
	start, behind := vertex_behind(line, anchor.point, segment, length / 2.0 + length / 8.0 - radius)
	line_start := -behind

	it := Line_Circles_Iter {
		segments     = segments(line[start:]),
		line_start   = line_start,
		first_center = first_center,
		radius       = radius,
		length       = length,
	}
	a, b, ok := segments_next(&it.segments)
	if !ok || !(line_start <= first_center) {
		return it
	}
	it.a, it.b = a, b
	it.segment_start = line_start
	it.segment_length = linalg.distance(a, b)
	it.i = -padding_circles
	it.end = label_circles + padding_circles
	return it
}

// The iterator that `line_circles` returns.
@(private)
Line_Circles_Iter :: struct {
	// The segments after the current one.
	segments:       Segments_Iter,
	// The current segment, and its start and length along the line, as
	// distances from the anchor.
	a:              [2]f32,
	b:              [2]f32,
	segment_start:  f32,
	segment_length: f32,
	line_start:     f32,
	first_center:   f32,
	radius:         f32,
	// The label's length.
	length:         f32,
	// The next circle and the one past the last: equal once the circles end.
	i:              i32,
	end:            i32,
}

@(private)
line_circles_next :: proc(it: ^Line_Circles_Iter) -> (circle: Collision_Box, ok: bool) {
	center_of :: proc(it: ^Line_Circles_Iter, i: i32) -> f32 {
		offset := f32(i) * it.radius
		center := it.first_center + offset
		if offset < 0.0 {
			center += offset
		}
		if offset > it.length {
			center += offset - it.length
		}
		return center
	}
	for it.i < it.end {
		center := center_of(it, it.i)
		it.i += 1
		if !(center >= it.line_start) {
			continue
		}
		for it.segment_start + it.segment_length < center {
			it.segment_start += it.segment_length
			it.a, it.b, ok = segments_next(&it.segments)
			if !ok {
				it.i = it.end
				return {}, false
			}
			it.segment_length = linalg.distance(it.a, it.b)
		}
		point := it.a + (it.b - it.a) * ((center - it.segment_start) / it.segment_length)
		// Use a circle within a radius of the anchor even for a label
		// without length. Scale the others' distances a bit for some
		// conservative padding in choosing which circles to use.
		radius := it.radius
		signed_distance := 0.0 if abs(center) < radius else center * 0.8
		return Collision_Box {
				anchor = point,
				x1 = -radius,
				y1 = -radius,
				x2 = radius,
				y2 = radius,
				signed_distance_from_anchor = signed_distance,
			},
			true
	}
	return {}, false
}
