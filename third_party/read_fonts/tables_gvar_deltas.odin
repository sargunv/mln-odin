package mln_third_party_read_fonts

// Computation of glyph point deltas from the `gvar` table.
//
// Tuples in a glyph's variation data come in two shapes. A *dense* tuple
// carries a delta for every point and is simply accumulated. A *sparse* tuple
// carries deltas for a subset, and the deltas for the remaining points have to
// be inferred by interpolating between the nearest referenced points on either
// side, in the manner of the `IUP` hinting instruction.
//
// See [inferred deltas for un-referenced point numbers](https://learn.microsoft.com/en-us/typography/opentype/spec/gvar#inferred-deltas-for-un-referenced-point-numbers).
//
// Input coordinates have the type `C` and deltas the type `D`, which is `C`
// itself or, for an `i32`, `Fixed`. `ok` is false when a slice is too short or
// a tuple's deltas are malformed. A glyph whose variation data is missing or
// can't be read is not an error.

import "core:slice"
import font_types "mln:third_party/font_types"

// Caller-provided storage for `gvar_simple_deltas` and
// `glyph_variation_data_simple_deltas`.
//
// Both slices must be at least as long as the glyph's point count, including
// the phantom points.
Delta_Buffers :: struct($D: typeid) {
	// Receives the computed deltas.
	deltas: []font_types.Point(D),
	// Working space used to interpolate the deltas of points that a sparse
	// tuple does not reference.
	iup:    []font_types.Point(D),
}

// `c_` as a delta.
@(private = "file")
delta_from_coord :: #force_inline proc($D: typeid, c_: $C) -> D where C == D || (C == i32 && D == font_types.Fixed) {
	when C == D {
		return c_
	} else {
		return font_types.fixed_from_i32(c_)
	}
}

// `a * b`, in fixed-point arithmetic for the fixed-point types.
@(private = "file")
coord_mul :: #force_inline proc(a, b: $D) -> D {
	when D == font_types.Fixed {
		return font_types.fixed_mul(a, b)
	} else when D == font_types.F26_Dot6 {
		return font_types.f26_dot6_mul(a, b)
	} else {
		return a * b
	}
}

// `a / b`, in fixed-point arithmetic for the fixed-point types.
@(private = "file")
coord_div :: #force_inline proc(a, b: $D) -> D {
	when D == font_types.Fixed {
		return font_types.fixed_div(a, b)
	} else when D == font_types.F26_Dot6 {
		return font_types.f26_dot6_div(a, b)
	} else {
		return a / b
	}
}

// The original table.

// Computes the deltas for the points of a simple glyph at the given
// location in variation space.
//
// Looks the glyph's variation data up and hands off to
// `glyph_variation_data_simple_deltas`, which documents the arguments.
//
// Returns `varied = true` if the glyph has variation data, and `false` if it
// does not — in which case the deltas are zeroed. Note that they are zeroed
// whichever it returns, so they never retain values from a previous call.
gvar_simple_deltas :: proc(
	self: ^Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	varied: bool,
	ok: bool,
) {
	return gvar_simple_deltas_with_scalars(self, glyph_id, coords, {}, points, flags, contours, buffers)
}

// Computes the deltas for the points of a simple glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_compute_scalars`. It may be empty or cover only some of them;
// the rest are computed here.
gvar_simple_deltas_with_scalars :: proc(
	self: ^Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	varied: bool,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_simple_deltas_with_scalars(
		&selected,
		glyph_id,
		coords,
		scalars,
		points,
		flags,
		contours,
		buffers,
	)
}

// Computes the deltas for the component offsets of a composite glyph at
// the given location in variation space.
//
// Looks the glyph's variation data up and hands off to
// `glyph_variation_data_composite_deltas`.
//
// `deltas` must have one entry per component plus four for the phantom
// points.
//
// Returns `varied = true` if the glyph has variation data, and `false` if it
// does not — in which case `deltas` is zeroed.
gvar_composite_deltas :: proc(
	self: ^Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	deltas: []font_types.Point($D),
) -> (
	varied: bool,
	ok: bool,
) {
	return gvar_composite_deltas_with_scalars(self, glyph_id, coords, {}, deltas)
}

// Computes the deltas for a composite glyph's component offsets,
// reusing `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_compute_scalars`. It may be empty or cover only some of them;
// the rest are computed here.
gvar_composite_deltas_with_scalars :: proc(
	self: ^Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	deltas: []font_types.Point($D),
) -> (
	varied: bool,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_composite_deltas_with_scalars(&selected, glyph_id, coords, scalars, deltas)
}

// The extended table.

// Computes the deltas for the points of a simple glyph at the given
// location in variation space.
//
// Looks the glyph's variation data up and hands off to
// `glyph_variation_data_simple_deltas`, which documents the arguments.
//
// Returns `varied = true` if the glyph has variation data, and `false` if it
// does not — in which case the deltas are zeroed. Note that they are zeroed
// whichever it returns, so they never retain values from a previous call.
gvar_extended_simple_deltas :: proc(
	self: ^Gvar_Extended,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	varied: bool,
	ok: bool,
) {
	return gvar_extended_simple_deltas_with_scalars(self, glyph_id, coords, {}, points, flags, contours, buffers)
}

// Computes the deltas for the points of a simple glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_extended_compute_scalars`. It may be empty or cover only some of
// them; the rest are computed here.
gvar_extended_simple_deltas_with_scalars :: proc(
	self: ^Gvar_Extended,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	varied: bool,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_simple_deltas_with_scalars(
		&selected,
		glyph_id,
		coords,
		scalars,
		points,
		flags,
		contours,
		buffers,
	)
}

// Computes the deltas for the component offsets of a composite glyph at
// the given location in variation space.
//
// Looks the glyph's variation data up and hands off to
// `glyph_variation_data_composite_deltas`.
//
// `deltas` must have one entry per component plus four for the phantom
// points.
//
// Returns `varied = true` if the glyph has variation data, and `false` if it
// does not — in which case `deltas` is zeroed.
gvar_extended_composite_deltas :: proc(
	self: ^Gvar_Extended,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	deltas: []font_types.Point($D),
) -> (
	varied: bool,
	ok: bool,
) {
	return gvar_extended_composite_deltas_with_scalars(self, glyph_id, coords, {}, deltas)
}

// Computes the deltas for a composite glyph's component offsets,
// reusing `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_extended_compute_scalars`. It may be empty or cover only some of
// them; the rest are computed here.
gvar_extended_composite_deltas_with_scalars :: proc(
	self: ^Gvar_Extended,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	deltas: []font_types.Point($D),
) -> (
	varied: bool,
	ok: bool,
) {
	selected := Selected_Gvar(self^)
	return selected_gvar_composite_deltas_with_scalars(&selected, glyph_id, coords, scalars, deltas)
}

// Whichever of the two a font has.

// Computes the deltas for the points of a simple glyph at the given
// location in variation space.
//
// Looks the glyph's variation data up and hands off to
// `glyph_variation_data_simple_deltas`, which documents the arguments.
//
// Returns `varied = true` if the glyph has variation data, and `false` if it
// does not — in which case the deltas are zeroed. Note that they are zeroed
// whichever it returns, so they never retain values from a previous call.
selected_gvar_simple_deltas :: proc(
	self: ^Selected_Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	varied: bool,
	ok: bool,
) {
	return selected_gvar_simple_deltas_with_scalars(self, glyph_id, coords, {}, points, flags, contours, buffers)
}

// Computes the deltas for the points of a simple glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `selected_gvar_compute_scalars`. It may be empty or cover only some of
// them; the rest are computed here.
selected_gvar_simple_deltas_with_scalars :: proc(
	self: ^Selected_Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	varied: bool,
	ok: bool,
) {
	if check_simple_buffers(points, flags, buffers) != nil {
		return false, false
	}
	var_data, _, has_var_data := selected_gvar_glyph_variation_data(self, glyph_id)
	if !has_var_data {
		// Missing or malformed variation data for a glyph is not an error.
		slice.zero(buffers.deltas)
		return false, true
	}
	glyph_variation_data_simple_deltas_with_scalars(
		&var_data,
		coords,
		scalars,
		points,
		flags,
		contours,
		buffers,
	) or_return
	return true, true
}

// Computes the deltas for the component offsets of a composite glyph at
// the given location in variation space.
//
// Looks the glyph's variation data up and hands off to
// `glyph_variation_data_composite_deltas`.
//
// `deltas` must have one entry per component plus four for the phantom
// points.
//
// Returns `varied = true` if the glyph has variation data, and `false` if it
// does not — in which case `deltas` is zeroed.
selected_gvar_composite_deltas :: proc(
	self: ^Selected_Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	deltas: []font_types.Point($D),
) -> (
	varied: bool,
	ok: bool,
) {
	return selected_gvar_composite_deltas_with_scalars(self, glyph_id, coords, {}, deltas)
}

// Computes the deltas for a composite glyph's component offsets,
// reusing `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `selected_gvar_compute_scalars`. It may be empty or cover only some of
// them; the rest are computed here.
selected_gvar_composite_deltas_with_scalars :: proc(
	self: ^Selected_Gvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	deltas: []font_types.Point($D),
) -> (
	varied: bool,
	ok: bool,
) {
	var_data, _, has_var_data := selected_gvar_glyph_variation_data(self, glyph_id)
	if !has_var_data {
		slice.zero(deltas)
		return false, true
	}
	glyph_variation_data_composite_deltas_with_scalars(&var_data, coords, scalars, deltas) or_return
	return true, true
}

// The variation data of one glyph.

// Computes the deltas for the points of a simple glyph at the given
// location in variation space.
//
// Deltas for points that a sparse tuple does not reference are inferred by
// interpolation, so this needs the glyph's points and contour end points
// in addition to the buffers it writes.
//
// * `points` and `contours` describe the unvaried glyph. `points` must
//   include the four phantom points.
// * `flags` is used as scratch: the `Point_Flag.Has_Delta` marker is
//   cleared and set as tuples are processed.
// * `buffers` supplies the output and interpolation storage.
//
// `flags` and both buffers must be at least as long as `points`, which
// is what everything here is indexed by.
//
// The deltas are zeroed before anything else happens, so they never
// retain values from a previous call.
//
// See `gvar_simple_deltas` to look a glyph's data up first.
glyph_variation_data_simple_deltas :: proc(
	self: ^Glyph_Variation_Data,
	coords: []font_types.F2_Dot14,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	ok: bool,
) {
	return glyph_variation_data_simple_deltas_with_scalars(self, coords, {}, points, flags, contours, buffers)
}

// Computes the deltas for the points of a simple glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_compute_scalars`. It may be empty or cover only some of them;
// the rest are computed here.
glyph_variation_data_simple_deltas_with_scalars :: proc(
	self: ^Glyph_Variation_Data,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	buffers: ^Delta_Buffers($D),
) -> (
	ok: bool,
) {
	if check_simple_buffers(points, flags, buffers) != nil {
		return false
	}
	slice.zero(buffers.deltas)
	active := tuple_variation_data_active_tuples_at_with_scalars(self, coords, scalars)
	for tuple, scalar in active_tuple_variation_iter_next(&active) {
		tuple := tuple
		if tuple_variation_has_deltas_for_all_points(&tuple) {
			// The tuple covers every point, so nothing is interpolated.
			if tuple_variation_accumulate_dense_deltas(&tuple, buffers.deltas, scalar) != nil {
				return false
			}
			continue
		}
		// Prepare the working buffer by converting the points to 16.16,
		// then drop the markers left by the previous tuple. Kept as two
		// passes: fused, the read-modify-write on the flags blocks the
		// conversion from vectorizing.
		iup := buffers.iup
		for point, i in points[:min(len(points), len(iup))] {
			iup[i] = {delta_from_coord(D, point.x), delta_from_coord(D, point.y)}
		}
		for &flag in flags {
			flag -= {.Has_Delta}
		}
		if tuple_variation_accumulate_sparse_deltas(&tuple, iup, flags, scalar) != nil ||
		   !interpolate_deltas(points, flags, contours, iup) {
			return false
		}
		n := min(len(buffers.deltas), len(points), len(iup))
		for i in 0 ..< n {
			point := points[i]
			font_types.point_add_assign(
				&buffers.deltas[i],
				font_types.point_sub(
					iup[i],
					font_types.Point(D){delta_from_coord(D, point.x), delta_from_coord(D, point.y)},
				),
			)
		}
	}
	return true
}

// Computes the deltas for the component offsets of a composite glyph at
// the given location in variation space.
//
// Interpolation is meaningless for component offsets, so this skips the
// expensive part of `glyph_variation_data_simple_deltas` and needs no
// scratch.
//
// `deltas` must have one entry per component plus four for the phantom
// points, and is zeroed first.
//
// See `gvar_composite_deltas` to look a glyph's data up first.
glyph_variation_data_composite_deltas :: proc(
	self: ^Glyph_Variation_Data,
	coords: []font_types.F2_Dot14,
	deltas: []font_types.Point($D),
) -> (
	ok: bool,
) {
	return glyph_variation_data_composite_deltas_with_scalars(self, coords, {}, deltas)
}

// Computes the deltas for a composite glyph's component offsets,
// reusing `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_compute_scalars`. It may be empty or cover only some of them;
// the rest are computed here.
glyph_variation_data_composite_deltas_with_scalars :: proc(
	self: ^Glyph_Variation_Data,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
	deltas: []font_types.Point($D),
) -> (
	ok: bool,
) {
	slice.zero(deltas)
	active := tuple_variation_data_active_tuples_at_with_scalars(self, coords, scalars)
	for tuple, scalar in active_tuple_variation_iter_next(&active) {
		tuple := tuple
		if tuple_variation_has_deltas_for_all_points(&tuple) {
			// The tuple covers every component.
			if tuple_variation_accumulate_dense_deltas(&tuple, deltas, scalar) != nil {
				return false
			}
			continue
		}
		tuple_deltas := tuple_variation_deltas(&tuple)
		for tuple_delta in tuple_delta_iter_next(&tuple_deltas) {
			ix := int(tuple_delta.position)
			if ix < len(deltas) {
				font_types.point_add_assign(&deltas[ix], glyph_delta_apply_scalar(D, tuple_delta, scalar))
			}
		}
	}
	return true
}

// The buffer requirements shared by both entry points to simple glyph
// processing.
//
// Everything hinges on `points`, which carries the glyph's real point count:
// each of the others is indexed or zipped by point, so one that is short
// either truncates the result silently or fails later with a less useful
// error.
@(private = "file")
check_simple_buffers :: proc(
	points: []font_types.Point($C),
	flags: []Point_Flags,
	buffers: ^Delta_Buffers($D),
) -> Read_Error {
	count := len(points)
	if count < PHANTOM_POINT_COUNT || len(flags) < count || len(buffers.deltas) < count || len(buffers.iup) < count {
		return Read_Error_Invalid_Array_Len{}
	}
	return nil
}

// Interpolates the points that the current tuple did not reference, in the
// manner of the `IUP` hinting instruction.
//
// Points carrying an explicit delta are marked with `Point_Flag.Has_Delta` in
// `flags`. Each contour is handled independently. Returns `false` if a contour
// reaches past the end of any of the slices.
//
// Modeled after the FreeType implementation:
// <https://github.com/freetype/freetype/blob/bbfcd79eacb4985d4b68783565f4b494aa64516b/src/truetype/ttgxvar.c#L3881>
@(private)
interpolate_deltas :: proc(
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	out_points: []font_types.Point($D),
) -> (
	ok: bool,
) {
	start := 0
	for end in contours {
		end := int(end)
		// A contour ending before the previous one did is malformed. Skip it
		// without advancing, so the contours that follow still line up with
		// the points they describe.
		if end < start {
			continue
		}
		range := Range(int){start, end + 1}
		start = end + 1
		// Slicing all three to the same range once means everything below can
		// work in contour local indices, with no further bounds checks.
		if range.end > len(points) || range.end > len(flags) || range.end > len(out_points) {
			return false
		}
		contour := Contour(C, D) {
			points     = points[range.start:range.end],
			flags      = flags[range.start:range.end],
			out_points = out_points[range.start:range.end],
		}
		contour_interpolate_untouched(&contour)
	}
	return true
}

// One contour's worth of points, as input coordinates and the moved
// coordinates being derived from them.
//
// All three slices have the same length, so indices are interchangeable
// between them and are always in bounds.
@(private = "file")
Contour :: struct($C, $D: typeid) {
	points:     []font_types.Point(C),
	flags:      []Point_Flags,
	out_points: []font_types.Point(D),
}

// Infers the deltas of every point in this contour that the current tuple
// did not reference.
@(private = "file")
contour_interpolate_untouched :: proc(self: ^Contour($C, $D)) {
	flags := self.flags
	// The referenced points, in order.
	first := -1
	for flag, ix in flags {
		if .Has_Delta in flag {
			first = ix
			break
		}
	}
	if first < 0 {
		// Nothing in this contour is referenced, so the tuple does not
		// affect it at all.
		return
	}
	// Interpolate each run of unreferenced points between two references.
	last := first
	for next in first + 1 ..< len(flags) {
		if .Has_Delta not_in flags[next] {
			continue
		}
		contour_interpolate(self, {last + 1, next}, last, next)
		last = next
	}
	if last == first {
		// A single reference carries the whole contour with it.
		contour_shift(self, first)
	} else {
		// The points after the last reference and those before the first
		// wrap around, and are bracketed by that same pair. Both ranges are
		// empty when there is nothing to do.
		n := len(self.out_points)
		contour_interpolate(self, {last + 1, n}, last, first)
		contour_interpolate(self, {0, first}, last, first)
	}
}

// Shifts the whole contour by the delta of its one referenced point.
//
// Modeled after the FreeType implementation: <https://github.com/freetype/freetype/blob/bbfcd79eacb4985d4b68783565f4b494aa64516b/src/truetype/ttgxvar.c#L3776>
@(private = "file")
contour_shift :: proc(self: ^Contour($C, $D), reference: int) {
	ref_point := self.points[reference]
	delta := font_types.point_sub(
		self.out_points[reference],
		font_types.Point(D){delta_from_coord(D, ref_point.x), delta_from_coord(D, ref_point.y)},
	)
	zeroed: D
	if delta.x == zeroed && delta.y == zeroed {
		return
	}
	// Every point but the reference itself, which already carries it.
	for &out_point in self.out_points[:reference] {
		font_types.point_add_assign(&out_point, delta)
	}
	for &out_point in self.out_points[reference + 1:] {
		font_types.point_add_assign(&out_point, delta)
	}
}

// Interpolates the unreferenced points in `range` between the referenced
// points at `ref1` and `ref2`.
//
// Modeled after the FreeType implementation: <https://github.com/freetype/freetype/blob/bbfcd79eacb4985d4b68783565f4b494aa64516b/src/truetype/ttgxvar.c#L3813>
//
// For details on the algorithm, see: <https://learn.microsoft.com/en-us/typography/opentype/spec/gvar#inferred-deltas-for-un-referenced-point-numbers>
@(private = "file")
contour_interpolate :: proc(self: ^Contour($C, $D), range: Range(int), ref1, ref2: int) {
	if range_is_empty(range) {
		return
	}
	for axis in 0 ..< 2 {
		// Order the references by coordinate, which can differ between
		// the two axes.
		lo, hi := ref1, ref2
		if point_axis(self.points[ref1], axis) > point_axis(self.points[ref2], axis) {
			lo, hi = ref2, ref1
		}
		in1 := delta_from_coord(D, point_axis(self.points[lo], axis))
		in2 := delta_from_coord(D, point_axis(self.points[hi], axis))
		out1 := point_axis(self.out_points[lo], axis)
		out2 := point_axis(self.out_points[hi], axis)
		// If the references share a coordinate but moved apart, the
		// inferred delta is zero and the coordinate is left alone.
		if in1 != in2 || out1 == out2 {
			scale: D
			if in1 != in2 {
				scale = coord_div(out2 - out1, in2 - in1)
			}
			d1 := out1 - in1
			d2 := out2 - in2
			for i in range.start ..< range.end {
				coord := delta_from_coord(D, point_axis(self.points[i], axis))
				// Outside the references the nearer delta is applied
				// wholesale; between them it is interpolated.
				value: D
				if coord <= in1 {
					value = coord + d1
				} else if coord >= in2 {
					value = coord + d2
				} else {
					value = out1 + coord_mul(coord - in1, scale)
				}
				point_axis_ptr(&self.out_points[i], axis)^ = value
			}
		}
	}
}

// The `x` (axis 0) or `y` (axis 1) coordinate of `p`.
@(private = "file")
point_axis :: #force_inline proc(p: font_types.Point($T), axis: int) -> T {
	return p.x if axis == 0 else p.y
}

@(private = "file")
point_axis_ptr :: #force_inline proc(p: ^font_types.Point($T), axis: int) -> ^T {
	return &p.x if axis == 0 else &p.y
}
