package mln_third_party_read_fonts

// Resolution of `COLR` paints at a location in variation space.

import "base:intrinsics"
import "core:c/libc"
import "core:math"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Unique paint identifier used for detecting cycles in the paint graph.
@(private)
Paint_Id :: int

// A `COLR` table bound to a location in variation space for resolving
// paints.
//
// See `resolve_paint`, `color_stops_resolve` and `resolve_clip_box`.
@(private)
Colr_Instance :: struct {
	tables:  ^Colr_Tables, // Borrowed: valid while the font is.
	coords:  []font_types.F2_Dot14, // Borrowed: valid while the font is.
	// The variation store's region scalars at `coords`, where they are
	// known. Any region past the end is computed for each delta.
	scalars: []font_types.Fixed, // Borrowed: valid while the font is.
}

// Computes a sequence of `N` variation deltas starting at the given
// variation index base.
@(private)
colr_instance_var_deltas :: proc(self: ^Colr_Instance, $N: int, var_index_base: u32) -> [N]font_types.F48_Dot16 {
	// FreeType never fails these lookups, so neither does this: an
	// unreadable delta is zero.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/fc01e7dd/src/sfnt/ttcolr.c#L574>
	deltas: [N]font_types.F48_Dot16
	var_store, has_var_store := &self.tables.var_store.?
	if !has_var_store || len(self.coords) == 0 || var_index_base == NO_VARIATION_INDEX {
		return deltas
	}
	// Avoid overflow if var_index_base + N > max(u32)
	actual_count := min(int(max(u32) - var_index_base), N)
	if index_map, ok := &self.tables.index_map.?; ok {
		for i in 0 ..< actual_count {
			var_index := var_index_base + u32(i)
			if delta_ix, err := delta_set_index_map_get(index_map, var_index); err == nil {
				deltas[i] =
					item_variation_store_compute_delta_with_scalars(
						var_store,
						delta_ix,
						self.coords,
						self.scalars,
					) or_else font_types.F48_DOT16_ZERO
			}
		}
	} else {
		for i in 0 ..< actual_count {
			var_index := var_index_base + u32(i)
			// Without a var index map, the mapping is implicit: the
			// index is a delta set index with the outer component in the
			// high word and the inner component in the low word.
			delta_ix := Delta_Set_Index {
				outer = u16(var_index >> 16),
				inner = u16(var_index),
			}
			deltas[i] =
				item_variation_store_compute_delta_with_scalars(
					var_store,
					delta_ix,
					self.coords,
					self.scalars,
				) or_else font_types.F48_DOT16_ZERO
		}
	}
	return deltas
}

// Resolves a clip box, applying variation deltas using the given instance.
@(private)
resolve_clip_box :: proc(instance: ^Colr_Instance, clip_box: ^Clip_Box) -> font_types.Bounding_Box(f32) {
	switch &box in clip_box {
	case Clip_Box_Format1:
		return {
			x_min = f32(i16(clip_box_format1_x_min(&box))),
			y_min = f32(i16(clip_box_format1_y_min(&box))),
			x_max = f32(i16(clip_box_format1_x_max(&box))),
			y_max = f32(i16(clip_box_format1_y_max(&box))),
		}
	case Clip_Box_Format2:
		deltas := colr_instance_var_deltas(instance, 4, clip_box_format2_var_index_base(&box))
		return {
			x_min = font_types.f_word_apply_delta(clip_box_format2_x_min(&box), deltas[0]),
			y_min = font_types.f_word_apply_delta(clip_box_format2_y_min(&box), deltas[1]),
			x_max = font_types.f_word_apply_delta(clip_box_format2_x_max(&box), deltas[2]),
			y_max = font_types.f_word_apply_delta(clip_box_format2_y_max(&box), deltas[3]),
		}
	}
	return {}
}

// Resolves a clip box for measuring glyph extents, as HarfBuzz does.
//
// Each variation delta is rounded to a whole unit before it is added.
@(private)
resolve_clip_box_for_extents :: proc(instance: ^Colr_Instance, clip_box: ^Clip_Box) -> font_types.Bounding_Box(f32) {
	switch &box in clip_box {
	case Clip_Box_Format1:
		return resolve_clip_box(instance, clip_box)
	case Clip_Box_Format2:
		deltas := colr_instance_var_deltas(instance, 4, clip_box_format2_var_index_base(&box))
		edge :: proc(value: font_types.F_Word, delta: font_types.F48_Dot16) -> f32 {
			return f32(i16(value)) + support.round(font_types.f48_dot16_to_f32(delta))
		}
		return {
			x_min = edge(clip_box_format2_x_min(&box), deltas[0]),
			y_min = edge(clip_box_format2_y_min(&box), deltas[1]),
			x_max = edge(clip_box_format2_x_max(&box), deltas[2]),
			y_max = edge(clip_box_format2_y_max(&box), deltas[3]),
		}
	}
	return {}
}

// A `Colr_Color_Stop` or `Var_Color_Stop` with its variation deltas applied.
@(private)
Resolved_Color_Stop :: struct {
	offset:        f32,
	palette_index: u16,
	alpha:         f32,
}

// Color stops from a `Color_Line` or `Var_Color_Line`.
//
// Only one of these fields is used at any given time, but this was chosen
// over the obvious union for simplicity in generating a single concrete type
// for the cursor `color_stops_resolve` returns.
@(private)
Color_Stops :: struct {
	stops:     []Colr_Color_Stop, // Borrowed: valid while the font is.
	var_stops: []Var_Color_Stop, // Borrowed: valid while the font is.
}

@(private = "file")
color_stops_from_color_line :: proc(value: Color_Line) -> Color_Stops {
	value := value
	return {stops = color_line_color_stops(&value)}
}

@(private = "file")
color_stops_from_var_color_line :: proc(value: Var_Color_Line) -> Color_Stops {
	value := value
	return {var_stops = var_color_line_color_stops(&value)}
}

// The cursor of `color_stops_resolve`.
@(private)
Color_Stops_Resolve_Iter :: struct {
	stops:     []Colr_Color_Stop, // Borrowed: valid while the font is.
	var_stops: []Var_Color_Stop, // Borrowed: valid while the font is.
	instance:  ^Colr_Instance, // Borrowed: valid while the cursor is used.
	// The next stop: an index into `stops` followed by `var_stops`.
	index:     int,
}

// Returns a cursor yielding resolved color stops with variation
// deltas applied, first the fixed stops and then the variable ones.
@(private)
color_stops_resolve :: proc(self: ^Color_Stops, instance: ^Colr_Instance) -> Color_Stops_Resolve_Iter {
	return {stops = self.stops, var_stops = self.var_stops, instance = instance}
}

// The next resolved color stop.
@(private)
color_stops_resolve_next :: proc(it: ^Color_Stops_Resolve_Iter) -> (stop: Resolved_Color_Stop, ok: bool) {
	index := it.index
	if index < len(it.stops) {
		it.index += 1
		s := it.stops[index]
		return {
				offset = font_types.f2_dot14_to_f32(colr_color_stop_stop_offset(s)),
				palette_index = colr_color_stop_palette_index(s),
				alpha = font_types.f2_dot14_to_f32(colr_color_stop_alpha(s)),
			},
			true
	}
	index -= len(it.stops)
	if index < len(it.var_stops) {
		it.index += 1
		s := it.var_stops[index]
		deltas := colr_instance_var_deltas(it.instance, 2, var_color_stop_var_index_base(s))
		return {
				offset = font_types.f2_dot14_apply_delta(var_color_stop_stop_offset(s), deltas[0]),
				palette_index = var_color_stop_palette_index(s),
				alpha = font_types.f2_dot14_apply_delta(var_color_stop_alpha(s), deltas[1]),
			},
			true
	}
	return {}, false
}

// Like `Maybe(Brush)`, with an extra variant for a valid brush that paints
// nothing.
@(private)
Maybe_Brush :: union #no_nil {
	Brush,
	// Valid brush but produces no rendering
	Maybe_Brush_Non_Rendering,
	// Not a brush
	Maybe_Brush_None,
}

@(private)
Maybe_Brush_Non_Rendering :: struct {}

@(private)
Maybe_Brush_None :: struct {}

// A `Paint` with its variation deltas applied.
//
// Created by `resolve_paint`. This is roughly equivalent to FreeType's
// [`FT_COLR_Paint`](https://freetype.org/freetype2/docs/reference/ft2-layer_management.html#ft_colr_paint).
@(private)
Resolved_Paint :: union #no_nil {
	Resolved_Paint_Colr_Layers,
	Resolved_Paint_Solid,
	Resolved_Paint_Linear_Gradient,
	Resolved_Paint_Radial_Gradient,
	Resolved_Paint_Sweep_Gradient,
	Resolved_Paint_Glyph,
	Resolved_Paint_Colr_Glyph,
	Resolved_Paint_Transform,
	Resolved_Paint_Translate,
	Resolved_Paint_Scale,
	Resolved_Paint_Rotate,
	Resolved_Paint_Skew,
	Resolved_Paint_Composite,
}

@(private)
Resolved_Paint_Colr_Layers :: struct {
	range: Range(int),
}

@(private)
Resolved_Paint_Solid :: struct {
	palette_index: u16,
	alpha:         f32,
}

@(private)
Resolved_Paint_Linear_Gradient :: struct {
	x0:          f32,
	y0:          f32,
	x1:          f32,
	y1:          f32,
	x2:          f32,
	y2:          f32,
	color_stops: Color_Stops,
	extend:      Extend,
}

@(private)
Resolved_Paint_Radial_Gradient :: struct {
	x0:          f32,
	y0:          f32,
	radius0:     f32,
	x1:          f32,
	y1:          f32,
	radius1:     f32,
	color_stops: Color_Stops,
	extend:      Extend,
}

@(private)
Resolved_Paint_Sweep_Gradient :: struct {
	center_x:    f32,
	center_y:    f32,
	start_angle: f32,
	end_angle:   f32,
	color_stops: Color_Stops,
	extend:      Extend,
}

@(private)
Resolved_Paint_Glyph :: struct {
	glyph: font_types.Glyph_Id,
	paint: Paint,
}

@(private)
Resolved_Paint_Colr_Glyph :: struct {
	glyph: font_types.Glyph_Id16,
}

@(private)
Resolved_Paint_Transform :: struct {
	xx:    f32,
	yx:    f32,
	xy:    f32,
	yy:    f32,
	dx:    f32,
	dy:    f32,
	paint: Paint,
}

@(private)
Resolved_Paint_Translate :: struct {
	dx:    f32,
	dy:    f32,
	paint: Paint,
}

@(private)
Resolved_Paint_Scale :: struct {
	scale_x:       f32,
	scale_y:       f32,
	around_center: Maybe(font_types.Point(f32)),
	paint:         Paint,
}

@(private)
Resolved_Paint_Rotate :: struct {
	angle:         f32,
	around_center: Maybe(font_types.Point(f32)),
	paint:         Paint,
}

@(private)
Resolved_Paint_Skew :: struct {
	x_skew_angle:  f32,
	y_skew_angle:  f32,
	around_center: Maybe(font_types.Point(f32)),
	paint:         Paint,
}

@(private)
Resolved_Paint_Composite :: struct {
	source_paint:   Paint,
	mode:           Composite_Mode,
	backdrop_paint: Paint,
}

// The matrix of a transform paint and the paint it applies to; `ok` is
// false for any other paint.
@(private)
resolved_paint_as_transform :: proc(
	self: ^Resolved_Paint,
) -> (
	transform: font_types.Matrix(f32),
	paint: Paint,
	ok: bool,
) {
	#partial switch &p in self {
	case Resolved_Paint_Rotate:
		// Not `sin` and `cos` apart, whose last bits can differ from these.
		sin_v, cos_v := support.sin_cos(math.to_radians(p.angle * 180.0))
		out_transform := font_types.matrix_identity(f32)
		out_transform.xx = cos_v
		out_transform.xy = -sin_v
		out_transform.yx = sin_v
		out_transform.yy = cos_v

		scalar_dot_product :: proc(a, b, c_, d: f32) -> f32 {
			return a * b + c_ * d
		}

		if center, has_center := p.around_center.?; has_center {
			out_transform.dx = scalar_dot_product(sin_v, center.y, 1.0 - cos_v, center.x)
			out_transform.dy = scalar_dot_product(-sin_v, center.x, 1.0 - cos_v, center.y)
		}
		return out_transform, p.paint, true
	case Resolved_Paint_Scale:
		out_transform := font_types.matrix_identity(f32)
		out_transform.xx = p.scale_x
		out_transform.yy = p.scale_y

		if center, has_center := p.around_center.?; has_center {
			out_transform.dx = center.x - p.scale_x * center.x
			out_transform.dy = center.y - p.scale_y * center.y
		}
		return out_transform, p.paint, true
	case Resolved_Paint_Skew:
		tan_x := libc.tanf(math.to_radians(p.x_skew_angle * 180.0))
		tan_y := libc.tanf(math.to_radians(p.y_skew_angle * 180.0))
		out_transform := font_types.matrix_identity(f32)
		out_transform.xy = -tan_x
		out_transform.yx = tan_y

		if center, has_center := p.around_center.?; has_center {
			out_transform.dx = tan_x * center.y
			out_transform.dy = -tan_y * center.x
		}
		return out_transform, p.paint, true
	case Resolved_Paint_Transform:
		return {xx = p.xx, yx = p.yx, xy = p.xy, yy = p.yy, dx = p.dx, dy = p.dy}, p.paint, true
	case Resolved_Paint_Translate:
		out_transform := font_types.matrix_identity(f32)
		out_transform.dx = p.dx
		out_transform.dy = p.dy
		return out_transform, p.paint, true
	}
	return {}, {}, false
}

// The brush of a fill paint, normalized as `Brush` says. A gradient's stops
// are written to `resolved_stops`, which the brush borrows.
@(private)
resolved_paint_as_brush :: proc(
	self: ^Resolved_Paint,
	instance: ^Colr_Instance,
	resolved_stops: ^Color_Stop_List,
) -> (
	brush: Maybe_Brush,
	err: Error,
) {
	#partial switch &p in self {
	case Resolved_Paint_Solid:
		return Brush(Brush_Solid{palette_index = p.palette_index, alpha = p.alpha}), .None
	case Resolved_Paint_Linear_Gradient:
		p0 := font_types.Point(f32){p.x0, p.y0}
		p1 := font_types.Point(f32){p.x1, p.y1}
		p2 := font_types.Point(f32){p.x2, p.y2}

		dot_product :: proc(a, b: font_types.Point(f32)) -> f32 {
			return a.x * b.x + a.y * b.y
		}
		cross_product :: proc(a, b: font_types.Point(f32)) -> f32 {
			return a.x * b.y - a.y * b.x
		}
		project_onto :: proc(vector, point: font_types.Point(f32)) -> font_types.Point(f32) {
			length := math.sqrt(point.x * point.x + point.y * point.y)
			if length == 0.0 {
				return {}
			}
			point_normalized := font_types.point_div_scalar(point, length)
			font_types.point_mul_assign_scalar(&point_normalized, dot_product(vector, point) / length)
			return point_normalized
		}

		make_sorted_resolved_stops(&p.color_stops, instance, resolved_stops)

		// If p0p1 or p0p2 are degenerate probably nothing should be drawn.
		// If p0p1 and p0p2 are parallel then one side is the first color and the other side is
		// the last color, depending on the direction.
		// For now, just use the first color.
		if p1 == p0 || p2 == p0 || cross_product(font_types.point_sub(p1, p0), font_types.point_sub(p2, p0)) == 0.0 {
			if len(resolved_stops) > 0 {
				stop := resolved_stops[0]
				return Brush(Brush_Solid{palette_index = stop.palette_index, alpha = stop.alpha}), .None
			}
			return Maybe_Brush_Non_Rendering{}, .None
		}

		// Follow implementation note in nanoemoji:
		// https://github.com/googlefonts/nanoemoji/blob/0ac6e7bb4d8202db692574d8530a9b643f1b3b3c/src/nanoemoji/svg.py#L188
		// to compute a new gradient end point P3 as the orthogonal
		// projection of the vector from p0 to p1 onto a line perpendicular
		// to line p0p2 and passing through p0.
		perpendicular_to_p2 := font_types.point_sub(p2, p0)
		perpendicular_to_p2 = {perpendicular_to_p2.y, -perpendicular_to_p2.x}
		p3 := font_types.point_add(p0, project_onto(font_types.point_sub(p1, p0), perpendicular_to_p2))

		if len(resolved_stops) == 0 {
			return Maybe_Brush_Non_Rendering{}, .None
		}
		first_stop := resolved_stops[0]
		last_stop := resolved_stops[len(resolved_stops) - 1]
		color_stop_range := last_stop.offset - first_stop.offset

		// Nothing can be drawn for this situation.
		if color_stop_range == 0.0 && p.extend != .Pad {
			return Maybe_Brush_Non_Rendering{}, .None
		}

		// In the Pad case, for providing normalized stops in the 0 to 1 range to the client,
		// insert a color stop at the end. Adding this stop will paint the equivalent gradient,
		// because: All font-specified color stops are in the same spot, mode is pad, so
		// everything before this spot is painted with the first color, everything after this spot
		// is painted with the last color. Not adding this stop would skip the projection below along
		// the p0-p3 axis and result in specifying non-normalized color stops to the shader.

		if color_stop_range == 0.0 && p.extend == .Pad {
			extra_stop := last_stop
			extra_stop.offset += 1.0
			append(resolved_stops, extra_stop)

			color_stop_range = 1.0
		}

		assert(color_stop_range != 0.0)

		if color_stop_range != 1.0 || first_stop.offset != 0.0 {
			p0_p3 := font_types.point_sub(p3, p0)
			p0_offset := font_types.point_mul_scalar(p0_p3, first_stop.offset)
			p3_offset := font_types.point_mul_scalar(p0_p3, last_stop.offset)

			p3 = font_types.point_add(p0, p3_offset)
			font_types.point_add_assign(&p0, p0_offset)

			scale_factor := 1.0 / color_stop_range
			start_offset := first_stop.offset

			for &stop in resolved_stops {
				stop.offset = (stop.offset - start_offset) * scale_factor
			}
		}

		return Brush(Brush_Linear_Gradient{p0 = p0, p1 = p3, color_stops = resolved_stops[:], extend = p.extend}),
			.None
	case Resolved_Paint_Radial_Gradient:
		c0 := font_types.Point(f32){p.x0, p.y0}
		c1 := font_types.Point(f32){p.x1, p.y1}
		radius0 := p.radius0
		radius1 := p.radius1

		make_sorted_resolved_stops(&p.color_stops, instance, resolved_stops)

		if len(resolved_stops) == 0 {
			return Maybe_Brush_Non_Rendering{}, .None
		}
		first_stop := resolved_stops[0]
		last_stop := resolved_stops[len(resolved_stops) - 1]
		color_stop_range := last_stop.offset - first_stop.offset
		// Nothing can be drawn for this situation.
		if color_stop_range == 0.0 && p.extend != .Pad {
			return Maybe_Brush_Non_Rendering{}, .None
		}

		// In the Pad case, for providing normalized stops in the 0 to 1 range to the client,
		// insert a color stop at the end. See Resolved_Paint_Linear_Gradient for more details.

		if color_stop_range == 0.0 && p.extend == .Pad {
			extra_stop := last_stop
			extra_stop.offset += 1.0
			append(resolved_stops, extra_stop)
			color_stop_range = 1.0
		}

		assert(color_stop_range != 0.0)

		// If the colorStopRange is 0 at this point, the default behavior of the shader is to
		// clamp to 1 color stops that are above 1, clamp to 0 for color stops that are below 0,
		// and repeat the outer color stops at 0 and 1 if the color stops are inside the
		// range. That will result in the correct rendering.
		if color_stop_range != 1.0 || first_stop.offset != 0.0 {
			c0_to_c1 := font_types.point_sub(c1, c0)
			radius_diff := radius1 - radius0
			scale_factor := 1.0 / color_stop_range

			c0_offset := font_types.point_mul_scalar(c0_to_c1, first_stop.offset)
			c1_offset := font_types.point_mul_scalar(c0_to_c1, last_stop.offset)
			stops_start_offset := first_stop.offset

			// Order of reassignments is important to avoid shadowing variables.
			c1 = font_types.point_add(c0, c1_offset)
			font_types.point_add_assign(&c0, c0_offset)
			radius1 = radius0 + radius_diff * last_stop.offset
			radius0 += radius_diff * first_stop.offset

			for &stop in resolved_stops {
				stop.offset = (stop.offset - stops_start_offset) * scale_factor
			}
		}

		return Brush(
				Brush_Radial_Gradient {
					c0 = c0,
					r0 = radius0,
					c1 = c1,
					r1 = radius1,
					color_stops = resolved_stops[:],
					extend = p.extend,
				},
			),
			.None
	case Resolved_Paint_Sweep_Gradient:
		// OpenType 1.9.1 adds a shift to the angle to ease specification of a 0 to 360
		// degree sweep.
		sweep_angle_to_degrees :: proc(angle: f32) -> f32 {
			return angle * 180.0 + 180.0
		}

		start_angle := sweep_angle_to_degrees(p.start_angle)
		end_angle := sweep_angle_to_degrees(p.end_angle)

		// Stop normalization for sweep:

		sector_angle := end_angle - start_angle

		make_sorted_resolved_stops(&p.color_stops, instance, resolved_stops)
		if len(resolved_stops) == 0 {
			return Maybe_Brush_Non_Rendering{}, .None
		}

		first_stop := resolved_stops[0]
		last_stop := resolved_stops[len(resolved_stops) - 1]
		color_stop_range := last_stop.offset - first_stop.offset

		start_angle_scaled := start_angle + sector_angle * first_stop.offset
		end_angle_scaled := start_angle + sector_angle * last_stop.offset

		start_offset := first_stop.offset

		// Nothing can be drawn for this situation.
		if color_stop_range == 0.0 && p.extend != .Pad {
			return Maybe_Brush_Non_Rendering{}, .None
		}

		// In the Pad case, if the color_stop_range is 0 insert a color stop at the end before
		// normalizing. Adding this stop will paint the equivalent gradient, because: All font
		// specified color stops are in the same spot, mode is pad, so everything before this
		// spot is painted with the first color, everything after this spot is painted with
		// the last color. Not adding this stop will skip the projection and result in
		// specifying non-normalized color stops to the shader.
		if color_stop_range == 0.0 && p.extend == .Pad {
			offset_last := last_stop
			offset_last.offset += 1.0
			append(resolved_stops, offset_last)
			color_stop_range = 1.0
		}

		assert(color_stop_range != 0.0)

		scale_factor := 1.0 / color_stop_range

		for &shift_stop in resolved_stops {
			shift_stop.offset = (shift_stop.offset - start_offset) * scale_factor
		}

		// https://docs.microsoft.com/en-us/typography/opentype/spec/colr#sweep-gradients
		// "The angles are expressed in counter-clockwise degrees from
		// the direction of the positive x-axis on the design
		// grid. [...]  The color line progresses from the start angle
		// to the end angle in the counter-clockwise direction;" -
		// Convert angles and stops from counter-clockwise to clockwise
		// for the shader if the gradient is not already reversed due to
		// start angle being larger than end angle.
		start_angle_scaled = 360.0 - start_angle_scaled
		end_angle_scaled = 360.0 - end_angle_scaled

		if start_angle_scaled >= end_angle_scaled {
			start_angle_scaled, end_angle_scaled = end_angle_scaled, start_angle_scaled
			slice.reverse(resolved_stops[:])
			for &stop in resolved_stops {
				stop.offset = 1.0 - stop.offset
			}
		}

		// https://learn.microsoft.com/en-us/typography/opentype/spec/colr#sweep-gradients
		// "If the color line's extend mode is reflect or repeat
		// and start and end angle are equal, nothing shall be drawn."
		if start_angle_scaled == end_angle_scaled && p.extend != .Pad {
			return Maybe_Brush_Non_Rendering{}, .None
		}

		return Brush(
				Brush_Sweep_Gradient {
					c0 = {p.center_x, p.center_y},
					start_angle = start_angle_scaled,
					end_angle = end_angle_scaled,
					color_stops = resolved_stops[:],
					extend = p.extend,
				},
			),
			.None
	}
	return Maybe_Brush_None{}, .None
}

@(private = "file")
make_sorted_resolved_stops :: proc(stops: ^Color_Stops, instance: ^Colr_Instance, out_stops: ^Color_Stop_List) {
	color_stop_iter := color_stops_resolve(stops, instance)
	clear(out_stops)
	for stop in color_stops_resolve_next(&color_stop_iter) {
		append(out_stops, color_stop_from_resolved_color_stop(stop))
	}
	// No offset is NaN, so this is a weak order, which every stable sort sorts
	// alike.
	slice.stable_sort_by(out_stops[:], proc(a, b: Color_Stop) -> bool {return a.offset < b.offset})
}

// Resolves this paint with the given instance.
//
// Resolving means that all numeric values are converted to 32-bit floating
// point, variation deltas are applied (also computed fully in floating
// point), and the various transform paints are collapsed into a single value
// for their category (transform, translate, scale, rotate and skew).
//
// This provides a simpler type for consumers that are more interested
// in extracting the semantics of the graph rather than working with the
// raw encoded structures.
@(private)
resolve_paint :: proc(instance: ^Colr_Instance, paint: ^Paint) -> (resolved: Resolved_Paint, err: Error) {
	switch &p in paint {
	case Paint_Colr_Layers:
		// A range that overflows, as it can on a 32-bit target, names no
		// layer the table could hold.
		start := int(paint_colr_layers_first_layer_index(&p))
		end, overflowed := intrinsics.overflow_add(start, int(paint_colr_layers_num_layers(&p)))
		if overflowed {
			return {}, .Malformed
		}
		resolved = Resolved_Paint_Colr_Layers {
			range = {start, end},
		}
	case Paint_Solid:
		resolved = Resolved_Paint_Solid {
			palette_index = paint_solid_palette_index(&p),
			alpha         = font_types.f2_dot14_to_f32(paint_solid_alpha(&p)),
		}
	case Paint_Var_Solid:
		deltas := colr_instance_var_deltas(instance, 1, paint_var_solid_var_index_base(&p))
		resolved = Resolved_Paint_Solid {
			palette_index = paint_var_solid_palette_index(&p),
			alpha         = font_types.f2_dot14_apply_delta(paint_var_solid_alpha(&p), deltas[0]),
		}
	case Paint_Linear_Gradient:
		color_line, color_line_err := paint_linear_gradient_color_line(&p)
		error_from_read_error(color_line_err) or_return
		extend := color_line_extend(&color_line)
		resolved = Resolved_Paint_Linear_Gradient {
			x0          = f32(i16(paint_linear_gradient_x0(&p))),
			y0          = f32(i16(paint_linear_gradient_y0(&p))),
			x1          = f32(i16(paint_linear_gradient_x1(&p))),
			y1          = f32(i16(paint_linear_gradient_y1(&p))),
			x2          = f32(i16(paint_linear_gradient_x2(&p))),
			y2          = f32(i16(paint_linear_gradient_y2(&p))),
			color_stops = color_stops_from_color_line(color_line),
			extend      = extend,
		}
	case Paint_Var_Linear_Gradient:
		color_line, color_line_err := paint_var_linear_gradient_color_line(&p)
		error_from_read_error(color_line_err) or_return
		extend := var_color_line_extend(&color_line)
		deltas := colr_instance_var_deltas(instance, 6, paint_var_linear_gradient_var_index_base(&p))
		resolved = Resolved_Paint_Linear_Gradient {
			x0          = font_types.f_word_apply_delta(paint_var_linear_gradient_x0(&p), deltas[0]),
			y0          = font_types.f_word_apply_delta(paint_var_linear_gradient_y0(&p), deltas[1]),
			x1          = font_types.f_word_apply_delta(paint_var_linear_gradient_x1(&p), deltas[2]),
			y1          = font_types.f_word_apply_delta(paint_var_linear_gradient_y1(&p), deltas[3]),
			x2          = font_types.f_word_apply_delta(paint_var_linear_gradient_x2(&p), deltas[4]),
			y2          = font_types.f_word_apply_delta(paint_var_linear_gradient_y2(&p), deltas[5]),
			color_stops = color_stops_from_var_color_line(color_line),
			extend      = extend,
		}
	case Paint_Radial_Gradient:
		color_line, color_line_err := paint_radial_gradient_color_line(&p)
		error_from_read_error(color_line_err) or_return
		extend := color_line_extend(&color_line)
		resolved = Resolved_Paint_Radial_Gradient {
			x0          = f32(i16(paint_radial_gradient_x0(&p))),
			y0          = f32(i16(paint_radial_gradient_y0(&p))),
			radius0     = f32(u16(paint_radial_gradient_radius0(&p))),
			x1          = f32(i16(paint_radial_gradient_x1(&p))),
			y1          = f32(i16(paint_radial_gradient_y1(&p))),
			radius1     = f32(u16(paint_radial_gradient_radius1(&p))),
			color_stops = color_stops_from_color_line(color_line),
			extend      = extend,
		}
	case Paint_Var_Radial_Gradient:
		color_line, color_line_err := paint_var_radial_gradient_color_line(&p)
		error_from_read_error(color_line_err) or_return
		extend := var_color_line_extend(&color_line)
		deltas := colr_instance_var_deltas(instance, 6, paint_var_radial_gradient_var_index_base(&p))
		resolved = Resolved_Paint_Radial_Gradient {
			x0          = font_types.f_word_apply_delta(paint_var_radial_gradient_x0(&p), deltas[0]),
			y0          = font_types.f_word_apply_delta(paint_var_radial_gradient_y0(&p), deltas[1]),
			radius0     = font_types.uf_word_apply_delta(paint_var_radial_gradient_radius0(&p), deltas[2]),
			x1          = font_types.f_word_apply_delta(paint_var_radial_gradient_x1(&p), deltas[3]),
			y1          = font_types.f_word_apply_delta(paint_var_radial_gradient_y1(&p), deltas[4]),
			radius1     = font_types.uf_word_apply_delta(paint_var_radial_gradient_radius1(&p), deltas[5]),
			color_stops = color_stops_from_var_color_line(color_line),
			extend      = extend,
		}
	case Paint_Sweep_Gradient:
		color_line, color_line_err := paint_sweep_gradient_color_line(&p)
		error_from_read_error(color_line_err) or_return
		extend := color_line_extend(&color_line)
		resolved = Resolved_Paint_Sweep_Gradient {
			center_x    = f32(i16(paint_sweep_gradient_center_x(&p))),
			center_y    = f32(i16(paint_sweep_gradient_center_y(&p))),
			start_angle = font_types.f2_dot14_to_f32(paint_sweep_gradient_start_angle(&p)),
			end_angle   = font_types.f2_dot14_to_f32(paint_sweep_gradient_end_angle(&p)),
			color_stops = color_stops_from_color_line(color_line),
			extend      = extend,
		}
	case Paint_Var_Sweep_Gradient:
		color_line, color_line_err := paint_var_sweep_gradient_color_line(&p)
		error_from_read_error(color_line_err) or_return
		extend := var_color_line_extend(&color_line)
		deltas := colr_instance_var_deltas(instance, 4, paint_var_sweep_gradient_var_index_base(&p))
		resolved = Resolved_Paint_Sweep_Gradient {
			center_x    = font_types.f_word_apply_delta(paint_var_sweep_gradient_center_x(&p), deltas[0]),
			center_y    = font_types.f_word_apply_delta(paint_var_sweep_gradient_center_y(&p), deltas[1]),
			start_angle = font_types.f2_dot14_apply_delta(paint_var_sweep_gradient_start_angle(&p), deltas[2]),
			end_angle   = font_types.f2_dot14_apply_delta(paint_var_sweep_gradient_end_angle(&p), deltas[3]),
			color_stops = color_stops_from_var_color_line(color_line),
			extend      = extend,
		}
	case Paint_Glyph:
		child_paint, child_paint_err := paint_glyph_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Glyph {
			glyph = font_types.Glyph_Id(paint_glyph_glyph_id(&p)),
			paint = child_paint,
		}
	case Paint_Glyph2:
		child_paint, child_paint_err := paint_glyph2_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Glyph {
			glyph = font_types.glyph_id_from_glyph_id24(paint_glyph2_glyph_id(&p)),
			paint = child_paint,
		}
	case Paint_Colr_Glyph:
		resolved = Resolved_Paint_Colr_Glyph {
			glyph = paint_colr_glyph_glyph_id(&p),
		}
	case Paint_Transform:
		affine, affine_err := paint_transform_transform(&p)
		error_from_read_error(affine_err) or_return
		child_paint, child_paint_err := paint_transform_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Transform {
			xx    = font_types.fixed_to_f32(affine2x3_xx(&affine)),
			yx    = font_types.fixed_to_f32(affine2x3_yx(&affine)),
			xy    = font_types.fixed_to_f32(affine2x3_xy(&affine)),
			yy    = font_types.fixed_to_f32(affine2x3_yy(&affine)),
			dx    = font_types.fixed_to_f32(affine2x3_dx(&affine)),
			dy    = font_types.fixed_to_f32(affine2x3_dy(&affine)),
			paint = child_paint,
		}
	case Paint_Var_Transform:
		affine, affine_err := paint_var_transform_transform(&p)
		error_from_read_error(affine_err) or_return
		child_paint, child_paint_err := paint_var_transform_paint(&p)
		error_from_read_error(child_paint_err) or_return
		deltas := colr_instance_var_deltas(instance, 6, var_affine2x3_var_index_base(&affine))
		resolved = Resolved_Paint_Transform {
			xx    = font_types.fixed_apply_delta(var_affine2x3_xx(&affine), deltas[0]),
			yx    = font_types.fixed_apply_delta(var_affine2x3_yx(&affine), deltas[1]),
			xy    = font_types.fixed_apply_delta(var_affine2x3_xy(&affine), deltas[2]),
			yy    = font_types.fixed_apply_delta(var_affine2x3_yy(&affine), deltas[3]),
			dx    = font_types.fixed_apply_delta(var_affine2x3_dx(&affine), deltas[4]),
			dy    = font_types.fixed_apply_delta(var_affine2x3_dy(&affine), deltas[5]),
			paint = child_paint,
		}
	case Paint_Translate:
		child_paint, child_paint_err := paint_translate_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Translate {
			dx    = f32(i16(paint_translate_dx(&p))),
			dy    = f32(i16(paint_translate_dy(&p))),
			paint = child_paint,
		}
	case Paint_Var_Translate:
		deltas := colr_instance_var_deltas(instance, 2, paint_var_translate_var_index_base(&p))
		child_paint, child_paint_err := paint_var_translate_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Translate {
			dx    = font_types.f_word_apply_delta(paint_var_translate_dx(&p), deltas[0]),
			dy    = font_types.f_word_apply_delta(paint_var_translate_dy(&p), deltas[1]),
			paint = child_paint,
		}
	case Paint_Scale:
		child_paint, child_paint_err := paint_scale_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x = font_types.f2_dot14_to_f32(paint_scale_scale_x(&p)),
			scale_y = font_types.f2_dot14_to_f32(paint_scale_scale_y(&p)),
			paint   = child_paint,
		}
	case Paint_Var_Scale:
		deltas := colr_instance_var_deltas(instance, 2, paint_var_scale_var_index_base(&p))
		child_paint, child_paint_err := paint_var_scale_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x = font_types.f2_dot14_apply_delta(paint_var_scale_scale_x(&p), deltas[0]),
			scale_y = font_types.f2_dot14_apply_delta(paint_var_scale_scale_y(&p), deltas[1]),
			paint   = child_paint,
		}
	case Paint_Scale_Around_Center:
		child_paint, child_paint_err := paint_scale_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x       = font_types.f2_dot14_to_f32(paint_scale_around_center_scale_x(&p)),
			scale_y       = font_types.f2_dot14_to_f32(paint_scale_around_center_scale_y(&p)),
			around_center = {
				f32(i16(paint_scale_around_center_center_x(&p))),
				f32(i16(paint_scale_around_center_center_y(&p))),
			},
			paint         = child_paint,
		}
	case Paint_Var_Scale_Around_Center:
		deltas := colr_instance_var_deltas(instance, 4, paint_var_scale_around_center_var_index_base(&p))
		child_paint, child_paint_err := paint_var_scale_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x       = font_types.f2_dot14_apply_delta(paint_var_scale_around_center_scale_x(&p), deltas[0]),
			scale_y       = font_types.f2_dot14_apply_delta(paint_var_scale_around_center_scale_y(&p), deltas[1]),
			around_center = {
				font_types.f_word_apply_delta(paint_var_scale_around_center_center_x(&p), deltas[2]),
				font_types.f_word_apply_delta(paint_var_scale_around_center_center_y(&p), deltas[3]),
			},
			paint         = child_paint,
		}
	case Paint_Scale_Uniform:
		scale := font_types.f2_dot14_to_f32(paint_scale_uniform_scale(&p))
		child_paint, child_paint_err := paint_scale_uniform_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x = scale,
			scale_y = scale,
			paint   = child_paint,
		}
	case Paint_Var_Scale_Uniform:
		deltas := colr_instance_var_deltas(instance, 1, paint_var_scale_uniform_var_index_base(&p))
		scale := font_types.f2_dot14_apply_delta(paint_var_scale_uniform_scale(&p), deltas[0])
		child_paint, child_paint_err := paint_var_scale_uniform_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x = scale,
			scale_y = scale,
			paint   = child_paint,
		}
	case Paint_Scale_Uniform_Around_Center:
		scale := font_types.f2_dot14_to_f32(paint_scale_uniform_around_center_scale(&p))
		child_paint, child_paint_err := paint_scale_uniform_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x       = scale,
			scale_y       = scale,
			around_center = {
				f32(i16(paint_scale_uniform_around_center_center_x(&p))),
				f32(i16(paint_scale_uniform_around_center_center_y(&p))),
			},
			paint         = child_paint,
		}
	case Paint_Var_Scale_Uniform_Around_Center:
		deltas := colr_instance_var_deltas(instance, 3, paint_var_scale_uniform_around_center_var_index_base(&p))
		scale := font_types.f2_dot14_apply_delta(paint_var_scale_uniform_around_center_scale(&p), deltas[0])
		child_paint, child_paint_err := paint_var_scale_uniform_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Scale {
			scale_x       = scale,
			scale_y       = scale,
			around_center = {
				font_types.f_word_apply_delta(paint_var_scale_uniform_around_center_center_x(&p), deltas[1]),
				font_types.f_word_apply_delta(paint_var_scale_uniform_around_center_center_y(&p), deltas[2]),
			},
			paint         = child_paint,
		}
	case Paint_Rotate:
		child_paint, child_paint_err := paint_rotate_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Rotate {
			angle = font_types.f2_dot14_to_f32(paint_rotate_angle(&p)),
			paint = child_paint,
		}
	case Paint_Var_Rotate:
		deltas := colr_instance_var_deltas(instance, 1, paint_var_rotate_var_index_base(&p))
		child_paint, child_paint_err := paint_var_rotate_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Rotate {
			angle = font_types.f2_dot14_apply_delta(paint_var_rotate_angle(&p), deltas[0]),
			paint = child_paint,
		}
	case Paint_Rotate_Around_Center:
		child_paint, child_paint_err := paint_rotate_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Rotate {
			angle         = font_types.f2_dot14_to_f32(paint_rotate_around_center_angle(&p)),
			around_center = {
				f32(i16(paint_rotate_around_center_center_x(&p))),
				f32(i16(paint_rotate_around_center_center_y(&p))),
			},
			paint         = child_paint,
		}
	case Paint_Var_Rotate_Around_Center:
		deltas := colr_instance_var_deltas(instance, 3, paint_var_rotate_around_center_var_index_base(&p))
		child_paint, child_paint_err := paint_var_rotate_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Rotate {
			angle         = font_types.f2_dot14_apply_delta(paint_var_rotate_around_center_angle(&p), deltas[0]),
			around_center = {
				font_types.f_word_apply_delta(paint_var_rotate_around_center_center_x(&p), deltas[1]),
				font_types.f_word_apply_delta(paint_var_rotate_around_center_center_y(&p), deltas[2]),
			},
			paint         = child_paint,
		}
	case Paint_Skew:
		child_paint, child_paint_err := paint_skew_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Skew {
			x_skew_angle = font_types.f2_dot14_to_f32(paint_skew_x_skew_angle(&p)),
			y_skew_angle = font_types.f2_dot14_to_f32(paint_skew_y_skew_angle(&p)),
			paint        = child_paint,
		}
	case Paint_Var_Skew:
		deltas := colr_instance_var_deltas(instance, 2, paint_var_skew_var_index_base(&p))
		child_paint, child_paint_err := paint_var_skew_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Skew {
			x_skew_angle = font_types.f2_dot14_apply_delta(paint_var_skew_x_skew_angle(&p), deltas[0]),
			y_skew_angle = font_types.f2_dot14_apply_delta(paint_var_skew_y_skew_angle(&p), deltas[1]),
			paint        = child_paint,
		}
	case Paint_Skew_Around_Center:
		child_paint, child_paint_err := paint_skew_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Skew {
			x_skew_angle  = font_types.f2_dot14_to_f32(paint_skew_around_center_x_skew_angle(&p)),
			y_skew_angle  = font_types.f2_dot14_to_f32(paint_skew_around_center_y_skew_angle(&p)),
			around_center = {
				f32(i16(paint_skew_around_center_center_x(&p))),
				f32(i16(paint_skew_around_center_center_y(&p))),
			},
			paint         = child_paint,
		}
	case Paint_Var_Skew_Around_Center:
		deltas := colr_instance_var_deltas(instance, 4, paint_var_skew_around_center_var_index_base(&p))
		child_paint, child_paint_err := paint_var_skew_around_center_paint(&p)
		error_from_read_error(child_paint_err) or_return
		resolved = Resolved_Paint_Skew {
			x_skew_angle  = font_types.f2_dot14_apply_delta(paint_var_skew_around_center_x_skew_angle(&p), deltas[0]),
			y_skew_angle  = font_types.f2_dot14_apply_delta(paint_var_skew_around_center_y_skew_angle(&p), deltas[1]),
			around_center = {
				font_types.f_word_apply_delta(paint_var_skew_around_center_center_x(&p), deltas[2]),
				font_types.f_word_apply_delta(paint_var_skew_around_center_center_y(&p), deltas[3]),
			},
			paint         = child_paint,
		}
	case Paint_Composite:
		source_paint, source_paint_err := paint_composite_source_paint(&p)
		error_from_read_error(source_paint_err) or_return
		backdrop_paint, backdrop_paint_err := paint_composite_backdrop_paint(&p)
		error_from_read_error(backdrop_paint_err) or_return
		resolved = Resolved_Paint_Composite {
			source_paint   = source_paint,
			mode           = paint_composite_composite_mode(&p),
			backdrop_paint = backdrop_paint,
		}
	}
	return resolved, .None
}
