package mln_third_party_read_fonts

// The [glyf (Glyph Data)](https://docs.microsoft.com/en-us/typography/opentype/spec/glyf) table
//
// The table itself is in generated_glyf.odin, hinting bytecode in
// tables_glyf_bytecode*.odin, and outlines in tables_glyf_outline*.odin.
//
// A type can be a point's coordinate if each of the proc groups
// `point_coord_from_fixed($C, x)`, `point_coord_from_i32($C, x)`,
// `point_coord_to_f32(v)` and `point_coord_midpoint(a, b)` has a member for it:
// `F26_Dot6`, `Fixed`, `i32` and `f32`. Multiply and divide the fixed-point
// ones with font_types' `fixed_mul`, `f26_dot6_div` and so on, not with the
// operators.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// Number of "phantom" points appended to the end of a glyph outline.
//
// These are not part of the glyph's contours. They carry the horizontal and
// vertical side bearings and advances so that variation deltas and the
// TrueType interpreter can adjust glyph metrics along with the outline.
//
// See [phantom points](https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructing_glyphs#phantom-points).
PHANTOM_POINT_COUNT :: 4

// Flags describing the properties of a point.
//
// Some properties, such as on- and off-curve flags are intrinsic to the point
// itself. Others, designated as markers are set and cleared while an outline
// is being transformed during variation application and hinting.
Point_Flag :: enum u8 {
	On_Curve           = u8(Simple_Glyph_Flag.On_Curve_Point),
	// Marks this point as a candidate for weak interpolation.
	//
	// Used by the automatic hinter.
	Weak_Interpolation = 1,
	// Marker for points that have an explicit delta in a glyph variation
	// tuple.
	Has_Delta          = 2,
	// Marker for points where the distance to next point is very small.
	//
	// Used by the automatic hinter.
	Near               = 3,
	// Marker that signifies that the x coordinate of a point has been touched
	// by an IUP hinting instruction.
	Touched_X          = 4,
	// Marker that signifies that the y coordinate of a point has been touched
	// by an IUP hinting instruction.
	Touched_Y          = 5,
	Off_Curve_Cubic    = u8(Simple_Glyph_Flag.Cubic),
}

// A point without `.On_Curve` and `.Off_Curve_Cubic` is an off curve
// quadratic point, per FreeType and TrueType convention.
//
// Any byte is a valid `Point_Flags`: buffers of them alias caller memory.
Point_Flags :: distinct bit_set[Point_Flag;u8]

// Both coordinates of a point have been touched.
POINT_FLAGS_TOUCHED :: Point_Flags{.Touched_X, .Touched_Y}

// The flags that are not markers.
@(private)
POINT_FLAGS_CURVE :: Point_Flags{.On_Curve, .Off_Curve_Cubic}

// Creates a point flag from the given bits. These are truncated
// to ignore markers.
point_flags_from_bits :: #force_inline proc "contextless" (bits_: u8) -> Point_Flags {
	return transmute(Point_Flags)bits_ & POINT_FLAGS_CURVE
}

// Returns true if this is an off curve quadratic point.
point_flags_is_off_curve_quad :: #force_inline proc "contextless" (self: Point_Flags) -> bool {
	return self & POINT_FLAGS_CURVE == {}
}

// Returns true if this is an off curve cubic point.
point_flags_is_off_curve_cubic :: #force_inline proc "contextless" (self: Point_Flags) -> bool {
	return self & POINT_FLAGS_CURVE == {.Off_Curve_Cubic}
}

// Returns a copy with all markers cleared.
point_flags_without_markers :: #force_inline proc "contextless" (self: Point_Flags) -> Point_Flags {
	return self & POINT_FLAGS_CURVE
}

// Returns the total number of points.
simple_glyph_num_points :: proc(self: ^Simple_Glyph) -> int {
	end_pts := simple_glyph_end_pts_of_contours(self)
	if len(end_pts) == 0 {
		return 0
	}
	return int(font_types.big_endian_get(end_pts[len(end_pts) - 1])) + 1
}

// Returns true if the contours in the simple glyph may overlap.
simple_glyph_has_overlapping_contours :: proc(self: ^Simple_Glyph) -> bool {
	// Checks the first flag for the OVERLAP_SIMPLE bit.
	// Spec says: "When used, it must be set on the first flag byte for
	// the glyph."
	bits, err := font_data_read_at(Font_Data{simple_glyph_glyph_data(self)}, u8, 0)
	if err != nil {
		return false
	}
	return .Overlap_Simple in simple_glyph_flags_from_bits_truncate(bits)
}

// Reads points and flags into the provided buffers.
//
// Drops all flag bits except on-curve and cubic. The lengths of the
// buffers must equal the value returned by `simple_glyph_num_points`.
//
// ## Performance
//
// As the name implies, this is faster than using the iterator returned by
// `simple_glyph_points` so should be used when it is possible to
// preallocate buffers.
simple_glyph_read_points_fast :: proc(
	self: ^Simple_Glyph,
	points: []font_types.Point($C),
	flags: []Point_Flags,
) -> (
	err: Read_Error,
) {
	n_points := simple_glyph_num_points(self)
	if len(points) != n_points || len(flags) != n_points {
		return Read_Error_Invalid_Array_Len{}
	}
	if n_points == 0 {
		return nil
	}
	cursor := font_data_cursor(Font_Data{simple_glyph_glyph_data(self)})
	// The flag run can use two bytes per point (a flag plus its repeat
	// count), so the encoded flags may be longer than n_points; read over
	// all the available data and stop once every point has a flag.
	flags_data := cursor_read_array(&cursor, u8, cursor_remaining_bytes(&cursor)) or_return
	flags_iter := 0
	// Keep track of the actual number of flag bytes read so that we can
	// create a new cursor for reading coordinates
	read_flags_bytes := 0
	i := 0
	for flags_iter < len(flags_data) {
		flag_bits := flags_data[flags_iter]
		flags_iter += 1
		read_flags_bytes += 1
		if .Repeat_Flag in simple_glyph_flags_from_bits_truncate(flag_bits) {
			if flags_iter >= len(flags_data) {
				return Read_Error_Out_Of_Bounds{}
			}
			count := min(int(flags_data[flags_iter]) + 1, n_points - i)
			flags_iter += 1
			read_flags_bytes += 1
			for &f in flags[i:i + count] {
				f = transmute(Point_Flags)flag_bits
			}
			i += count
		} else {
			flags[i] = transmute(Point_Flags)flag_bits
			i += 1
		}
		if i == n_points {
			break
		}
	}
	// Reads the bytes from slices, since a `Cursor` checks bounds and makes an
	// error for each byte, which is significantly slower.
	glyph_data := simple_glyph_glyph_data(self)
	if read_flags_bytes > len(glyph_data) {
		return Read_Error_Out_Of_Bounds{}
	}
	coords := glyph_data[read_flags_bytes:]
	bytes := 0
	x := i32(0)
	for point_flags, k in flags {
		delta := i32(0)
		flag := simple_glyph_flags_from_bits_truncate(transmute(u8)point_flags)
		if .X_Short_Vector in flag {
			if bytes >= len(coords) {
				return Read_Error_Out_Of_Bounds{}
			}
			delta = i32(coords[bytes])
			bytes += 1
			if .X_Is_Same_Or_Positive_X_Short_Vector not_in flag {
				delta = -delta
			}
		} else if .X_Is_Same_Or_Positive_X_Short_Vector not_in flag {
			if bytes + 1 >= len(coords) {
				return Read_Error_Out_Of_Bounds{}
			}
			hi := coords[bytes]
			lo := coords[bytes + 1]
			bytes += 2
			delta = i32(transmute(i16)(u16(hi) << 8 | u16(lo)))
		}
		x += delta
		points[k].x = point_coord_from_i32(C, x)
	}
	y := i32(0)
	for &point_flags, k in flags {
		delta := i32(0)
		flag := simple_glyph_flags_from_bits_truncate(transmute(u8)point_flags)
		if .Y_Short_Vector in flag {
			if bytes >= len(coords) {
				return Read_Error_Out_Of_Bounds{}
			}
			delta = i32(coords[bytes])
			bytes += 1
			if .Y_Is_Same_Or_Positive_Y_Short_Vector not_in flag {
				delta = -delta
			}
		} else if .Y_Is_Same_Or_Positive_Y_Short_Vector not_in flag {
			if bytes + 1 >= len(coords) {
				return Read_Error_Out_Of_Bounds{}
			}
			hi := coords[bytes]
			lo := coords[bytes + 1]
			bytes += 2
			delta = i32(transmute(i16)(u16(hi) << 8 | u16(lo)))
		}
		y += delta
		points[k].y = point_coord_from_i32(C, y)
		point_flags &= POINT_FLAGS_CURVE
	}
	return nil
}

// Iterates over the points of a glyph.
Simple_Glyph_Points_Iter :: Point_Iter

// The next point of the glyph.
simple_glyph_points_next :: point_iter_next

// Returns an iterator over the points in the glyph.
//
// ## Performance
//
// This is slower than `simple_glyph_read_points_fast` but
// provides access to the points without requiring a preallocated buffer.
simple_glyph_points :: proc(self: ^Simple_Glyph) -> Simple_Glyph_Points_Iter {
	iter, _ := simple_glyph_points_impl(self)
	return iter
}

@(private = "file")
simple_glyph_points_impl :: proc(self: ^Simple_Glyph) -> (iter: Point_Iter, ok: bool) {
	end_points := simple_glyph_end_pts_of_contours(self)
	if len(end_points) == 0 {
		return
	}
	n_points, overflow := intrinsics.overflow_add(font_types.big_endian_get(end_points[len(end_points) - 1]), u16(1))
	if overflow {
		return
	}
	data := simple_glyph_glyph_data(self)
	lens, err := resolve_coords_len(data, n_points)
	if err != nil {
		return
	}
	total_len := lens.flags + lens.x_coords + lens.y_coords
	if len(data) < int(total_len) {
		return
	}

	flags, rest := data[:lens.flags], data[lens.flags:]
	x_coords, y_coords := rest[:lens.x_coords], rest[lens.x_coords:]

	return point_iter_make(flags, x_coords, y_coords), true
}

// Point with associated on-curve and cubic flags in a simple glyph.
//
// This type is a simpler representation of the data in the blob.
Curve_Point :: struct {
	// X coordinate.
	x:        i16,
	// Y coordinate.
	y:        i16,
	// True if this is an on-curve point.
	on_curve: bool,
	// True if the CUBIC flag is set, including on on-curve points.
	cubic:    bool,
}

@(private)
Point_Iter :: struct {
	flags:        Cursor,
	x_coords:     Cursor,
	y_coords:     Cursor,
	flag_repeats: u16,
	cur_flags:    Simple_Glyph_Flags,
	cur_x:        i16,
	cur_y:        i16,
}

@(private)
point_iter_next :: proc(self: ^Point_Iter) -> (point: Curve_Point, ok: bool) {
	if !point_iter_advance_flags(self) {
		return
	}
	point_iter_advance_points(self)
	return {
			x = self.cur_x,
			y = self.cur_y,
			on_curve = .On_Curve_Point in self.cur_flags,
			cubic = .Cubic in self.cur_flags,
		},
		true
}

@(private)
point_iter_make :: proc(flags: []u8, x_coords: []u8, y_coords: []u8) -> Point_Iter {
	return {
		flags = font_data_cursor(Font_Data{flags}),
		x_coords = font_data_cursor(Font_Data{x_coords}),
		y_coords = font_data_cursor(Font_Data{y_coords}),
	}
}

// Reads the next flags, or counts down a repeat; false at the end of the flags.
@(private = "file")
point_iter_advance_flags :: proc(self: ^Point_Iter) -> bool {
	if self.flag_repeats == 0 {
		bits, err := cursor_read(&self.flags, u8)
		if err != nil {
			return false
		}
		self.cur_flags = simple_glyph_flags_from_bits_truncate(bits)
		repeats := u8(0)
		if .Repeat_Flag in self.cur_flags {
			if count, count_err := cursor_read(&self.flags, u8); count_err == nil {
				repeats = count
			}
		}
		self.flag_repeats = u16(repeats) + 1
	}
	self.flag_repeats -= 1
	return true
}

// The next delta of one axis, by the axis' two flags.
@(private = "file")
point_iter_next_delta :: proc(coords: ^Cursor, is_short, same_or_positive: bool) -> i16 {
	switch {
	case is_short && same_or_positive:
		return i16(read_or_zero(coords, u8))
	case is_short:
		return -i16(read_or_zero(coords, u8))
	case same_or_positive:
		return 0
	}
	return read_or_zero(coords, i16)
}

@(private = "file")
point_iter_advance_points :: proc(self: ^Point_Iter) {
	flags := self.cur_flags
	self.cur_x += point_iter_next_delta(
		&self.x_coords,
		.X_Short_Vector in flags,
		.X_Is_Same_Or_Positive_X_Short_Vector in flags,
	)
	self.cur_y += point_iter_next_delta(
		&self.y_coords,
		.Y_Short_Vector in flags,
		.Y_Is_Same_Or_Positive_Y_Short_Vector in flags,
	)
}

// The next value, or zero past the end of the data.
@(private = "file")
read_or_zero :: proc(cursor: ^Cursor, $T: typeid) -> T {
	return cursor_read(cursor, T) or_else 0
}

// Resolves the lengths of the coordinate arrays. Taken from ttf_parser:
// https://docs.rs/ttf-parser/latest/src/ttf_parser/tables/glyf.rs.html#1-677
//
// The length depends on *Simple Glyph Flags*, so we have to process them all to find it.
@(private = "file")
resolve_coords_len :: proc(data: []u8, points_total: u16) -> (lengths: Field_Lengths, err: Read_Error) {
	cursor := font_data_cursor(Font_Data{data})
	flags_left := u32(points_total)
	x_coords_len := u32(0)
	y_coords_len := u32(0)
	for flags_left > 0 {
		flags := simple_glyph_flags_from_bits_truncate(cursor_read(&cursor, u8) or_return)

		// The number of times a glyph point repeats.
		repeats := u32(1)
		if .Repeat_Flag in flags {
			repeats += u32(cursor_read(&cursor, u8) or_return)
		}

		if repeats > flags_left {
			return {}, Read_Error_Malformed_Data("repeat count too large in glyf")
		}

		// On each axis, a short coordinate is 1 byte long, and any other is 2
		// bytes long unless it is the same as the last. Computing this without
		// branches is surprisingly faster.
		x_short := Simple_Glyph_Flags{.X_Short_Vector}
		x_long := Simple_Glyph_Flags{.X_Short_Vector, .X_Is_Same_Or_Positive_X_Short_Vector}
		y_short := Simple_Glyph_Flags{.Y_Short_Vector}
		y_long := Simple_Glyph_Flags{.Y_Short_Vector, .Y_Is_Same_Or_Positive_Y_Short_Vector}
		x_coords_len += u32(transmute(u8)(flags & x_short) != 0) * repeats
		x_coords_len += u32(transmute(u8)(flags & x_long) == 0) * repeats * 2

		y_coords_len += u32(transmute(u8)(flags & y_short) != 0) * repeats
		y_coords_len += u32(transmute(u8)(flags & y_long) == 0) * repeats * 2

		flags_left -= repeats
	}

	position := cursor_position(&cursor) or_return
	return {flags = u32(position), x_coords = x_coords_len, y_coords = y_coords_len}, nil
}

@(private = "file")
Field_Lengths :: struct {
	flags:    u32,
	x_coords: u32,
	y_coords: u32,
}

// Transform for a composite component.
//
// Start from `TRANSFORM_DEFAULT`, the identity, not from the zero value.
Transform :: struct {
	// X scale factor.
	xx: font_types.F2_Dot14,
	// YX skew factor.
	yx: font_types.F2_Dot14,
	// XY skew factor.
	xy: font_types.F2_Dot14,
	// Y scale factor.
	yy: font_types.F2_Dot14,
}

// The identity.
TRANSFORM_DEFAULT :: Transform {
	xx = font_types.F2_DOT14_ONE,
	yy = font_types.F2_DOT14_ONE,
}

// A reference to another glyph. Part of a `Composite_Glyph`.
Component :: struct {
	// Component flags.
	flags:     Composite_Glyph_Flags,
	// Glyph identifier.
	glyph:     font_types.Glyph_Id,
	// Anchor for component placement.
	anchor:    Anchor,
	// Component transformation matrix.
	transform: Transform,
}

// Anchor position for a composite component.
Anchor :: union #no_nil {
	Anchor_Offset,
	Anchor_Point,
}

Anchor_Offset :: struct {
	x: i16,
	y: i16,
}

Anchor_Point :: struct {
	base:      u16,
	component: u16,
}

// Iterates over the components of a glyph.
Composite_Glyph_Components_Iter :: Component_Iter

// The next component of the glyph.
composite_glyph_components_next :: component_iter_next

// Returns an iterator over the components of the composite glyph.
composite_glyph_components :: proc(self: ^Composite_Glyph) -> Composite_Glyph_Components_Iter {
	return {cursor = font_data_cursor({composite_glyph_component_data(self)})}
}

// Iterates over the glyph identifiers and flags of a glyph's components.
Composite_Glyph_Component_Glyphs_And_Flags_Iter :: Component_Glyph_Id_Flags_Iter

// The glyph identifier and flags of the next component.
composite_glyph_component_glyphs_and_flags_next :: component_glyph_id_flags_iter_next

// Returns an iterator that yields the glyph identifier and flags of each
// component in the composite glyph.
composite_glyph_component_glyphs_and_flags :: proc(
	self: ^Composite_Glyph,
) -> Composite_Glyph_Component_Glyphs_And_Flags_Iter {
	return {cursor = font_data_cursor({composite_glyph_component_data(self)})}
}

// Returns the component count and TrueType interpreter instructions
// in a single pass.
//
// `instructions` is nil if no component has the flag or the data ends early,
// and a non-nil empty slice for no bytes.
composite_glyph_count_and_instructions :: proc(self: ^Composite_Glyph) -> (count: int, instructions: []u8) {
	iter := composite_glyph_component_glyphs_and_flags(self)
	has_instructions := false
	for _, flags in component_glyph_id_flags_iter_next(&iter) {
		count += 1
		// ISO OFF permits this flag on any component; instructions follow the last.
		has_instructions |= .We_Have_Instructions in flags
	}
	if !has_instructions {
		return count, nil
	}
	size, err := cursor_read(&iter.cursor, u16)
	if err != nil {
		return count, nil
	}
	instructions, _ = cursor_read_array(&iter.cursor, u8, int(size))
	return count, instructions
}

// Returns the TrueType interpreter instructions.
//
// nil as for `composite_glyph_count_and_instructions`.
composite_glyph_instructions :: proc(self: ^Composite_Glyph) -> []u8 {
	_, instructions := composite_glyph_count_and_instructions(self)
	return instructions
}

@(private)
Component_Iter :: struct {
	cur_flags: Composite_Glyph_Flags,
	done:      bool,
	cursor:    Cursor,
}

@(private = "file")
read_component_glyph :: proc(cursor: ^Cursor, flags: Composite_Glyph_Flags) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if .Gid_Is_24_Bit in flags {
		raw := read_ok(cursor, font_types.Uint24) or_return
		return font_types.Glyph_Id(font_types.uint24_to_u32(raw)), true
	}
	raw := read_ok(cursor, font_types.Glyph_Id16) or_return
	return font_types.Glyph_Id(raw), true
}

@(private = "file")
read_ok :: proc(cursor: ^Cursor, $T: typeid) -> (value: T, ok: bool) {
	err: Read_Error
	value, err = cursor_read(cursor, T)
	return value, err == nil
}

component_iter_next :: proc(self: ^Component_Iter) -> (component: Component, ok: bool) {
	if self.done {
		return
	}
	flags := composite_glyph_flags_from_bits_truncate(read_ok(&self.cursor, u16) or_return)
	self.cur_flags = flags
	glyph := read_component_glyph(&self.cursor, flags) or_return
	args_are_words := .Arg_1_And_2_Are_Words in flags
	args_are_xy_values := .Args_Are_Xy_Values in flags
	anchor: Anchor
	switch {
	case args_are_xy_values && args_are_words:
		x := read_ok(&self.cursor, i16) or_return
		y := read_ok(&self.cursor, i16) or_return
		anchor = Anchor_Offset {
			x = x,
			y = y,
		}
	case args_are_xy_values && !args_are_words:
		x := read_ok(&self.cursor, i8) or_return
		y := read_ok(&self.cursor, i8) or_return
		anchor = Anchor_Offset {
			x = i16(x),
			y = i16(y),
		}
	case !args_are_xy_values && args_are_words:
		base := read_ok(&self.cursor, u16) or_return
		component_ := read_ok(&self.cursor, u16) or_return
		anchor = Anchor_Point {
			base      = base,
			component = component_,
		}
	case:
		base := read_ok(&self.cursor, u8) or_return
		component_ := read_ok(&self.cursor, u8) or_return
		anchor = Anchor_Point {
			base      = u16(base),
			component = u16(component_),
		}
	}
	transform := TRANSFORM_DEFAULT
	if .We_Have_A_Scale in flags {
		transform.xx = read_ok(&self.cursor, font_types.F2_Dot14) or_return
		transform.yy = transform.xx
	} else if .We_Have_An_X_And_Y_Scale in flags {
		transform.xx = read_ok(&self.cursor, font_types.F2_Dot14) or_return
		transform.yy = read_ok(&self.cursor, font_types.F2_Dot14) or_return
	} else if .We_Have_A_Two_By_Two in flags {
		transform.xx = read_ok(&self.cursor, font_types.F2_Dot14) or_return
		transform.yx = read_ok(&self.cursor, font_types.F2_Dot14) or_return
		transform.xy = read_ok(&self.cursor, font_types.F2_Dot14) or_return
		transform.yy = read_ok(&self.cursor, font_types.F2_Dot14) or_return
	}
	self.done = .More_Components not_in flags

	return {flags = flags, glyph = glyph, anchor = anchor, transform = transform}, true
}

// Iterator that only returns glyph identifiers and flags for each component.
//
// Significantly faster in cases where we're just processing the glyph
// tree, counting components or accessing instructions.
@(private)
Component_Glyph_Id_Flags_Iter :: struct {
	cur_flags: Composite_Glyph_Flags,
	done:      bool,
	cursor:    Cursor,
}

component_glyph_id_flags_iter_next :: proc(
	self: ^Component_Glyph_Id_Flags_Iter,
) -> (
	glyph: font_types.Glyph_Id,
	flags: Composite_Glyph_Flags,
	ok: bool,
) {
	if self.done {
		return
	}
	flags = composite_glyph_flags_from_bits_truncate(read_ok(&self.cursor, u16) or_return)
	self.cur_flags = flags
	glyph = read_component_glyph(&self.cursor, flags) or_return
	args_are_words := .Arg_1_And_2_Are_Words in flags
	if args_are_words {
		cursor_advance_by(&self.cursor, 4)
	} else {
		cursor_advance_by(&self.cursor, 2)
	}
	if .We_Have_A_Scale in flags {
		cursor_advance_by(&self.cursor, 2)
	} else if .We_Have_An_X_And_Y_Scale in flags {
		cursor_advance_by(&self.cursor, 4)
	} else if .We_Have_A_Two_By_Two in flags {
		cursor_advance_by(&self.cursor, 8)
	}
	self.done = .More_Components not_in flags
	return glyph, flags, true
}

// Compute the flags that describe this anchor
anchor_compute_flags :: proc(self: Anchor) -> Composite_Glyph_Flags {
	switch a in self {
	case Anchor_Offset:
		if min(a.x, a.y) < i16(min(i8)) || max(a.x, a.y) > i16(max(i8)) {
			return {.Args_Are_Xy_Values, .Arg_1_And_2_Are_Words}
		}
		return {.Args_Are_Xy_Values}
	case Anchor_Point:
		if max(a.base, a.component) > u16(max(u8)) {
			return {.Arg_1_And_2_Are_Words}
		}
	}
	return {}
}

// Compute the flags that describe this transform
transform_compute_flags :: proc(self: Transform) -> Composite_Glyph_Flags {
	if self.yx != font_types.F2_DOT14_ZERO || self.xy != font_types.F2_DOT14_ZERO {
		return {.We_Have_A_Two_By_Two}
	}
	if self.xx != self.yy {
		return {.We_Have_An_X_And_Y_Scale}
	}
	if self.xx != font_types.F2_DOT14_ONE {
		return {.We_Have_A_Scale}
	}
	return {}
}

// impl(PointCoord)
f26_dot6_from_fixed :: proc($T: typeid, x: font_types.Fixed) -> T where T == font_types.F26_Dot6 {
	return font_types.fixed_to_f26dot6(x)
}

// impl(PointCoord)
f26_dot6_point_coord_from_i32 :: #force_inline proc($T: typeid, x: i32) -> T where T == font_types.F26_Dot6 {
	return font_types.f26_dot6_from_i32(x)
}

// impl(PointCoord)
f26_dot6_point_coord_to_f32 :: #force_inline proc(self: font_types.F26_Dot6) -> f32 {
	return font_types.f26_dot6_to_f32(self)
}

// impl(PointCoord)
f26_dot6_midpoint :: #force_inline proc(self, other: font_types.F26_Dot6) -> font_types.F26_Dot6 {
	// FreeType uses integer division on 26.6 to compute midpoints.
	// See: https://github.com/freetype/freetype/blob/de8b92dd7ec634e9e2b25ef534c54a3537555c11/src/base/ftoutln.c#L123
	return font_types.F26_Dot6(midpoint_i32(i32(self), i32(other)))
}

// impl(PointCoord)
fixed_from_fixed :: proc($T: typeid, x: font_types.Fixed) -> T where T == font_types.Fixed {
	return x
}

// impl(PointCoord)
fixed_point_coord_from_i32 :: proc($T: typeid, x: i32) -> T where T == font_types.Fixed {
	return font_types.fixed_from_i32(x)
}

// impl(PointCoord)
fixed_point_coord_to_f32 :: proc(self: font_types.Fixed) -> f32 {
	return font_types.fixed_to_f32(self)
}

// impl(PointCoord)
fixed_midpoint :: proc(self, other: font_types.Fixed) -> font_types.Fixed {
	return font_types.Fixed(midpoint_i32(i32(self), i32(other)))
}

// impl(PointCoord)
i32_from_fixed :: proc($T: typeid, x: font_types.Fixed) -> T where T == i32 {
	return font_types.fixed_to_i32(x)
}

// impl(PointCoord)
i32_from_i32 :: proc($T: typeid, x: i32) -> T where T == i32 {
	return x
}

// impl(PointCoord)
i32_to_f32 :: proc(self: i32) -> f32 {
	return f32(self)
}

// impl(PointCoord)
i32_midpoint :: proc(self, other: i32) -> i32 {
	return midpoint_i32(self, other)
}

// Midpoint function that avoids overflow on large values.
@(private = "file")
midpoint_i32 :: #force_inline proc "contextless" (a, b: i32) -> i32 {
	// The sum may wrap: only fuzzing or a broken font gets here with such
	// values, and path conversion, which calls this, is sensitive to its speed.
	return (a + b) / 2
}

// impl(PointCoord)
f32_from_fixed :: proc($T: typeid, x: font_types.Fixed) -> T where T == f32 {
	return font_types.fixed_to_f32(x)
}

// impl(PointCoord)
f32_from_i32 :: proc($T: typeid, x: i32) -> T where T == f32 {
	return f32(x)
}

// impl(PointCoord)
f32_to_f32 :: proc(self: f32) -> f32 {
	return self
}

// impl(PointCoord)
f32_midpoint :: proc(self, other: f32) -> f32 {
	// HarfBuzz uses a lerp here so we copy the style to
	// preserve compatibility
	return self + 0.5 * (other - self)
}
