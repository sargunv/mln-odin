package mln_third_party_read_fonts

// The outline loading pass.
//
// Walks a glyph and the composite tree below it, filling the caller's buffers
// with points, flags and contour end points. The arithmetic belongs to a
// scale (`outline_scale_*`); the structure lives here and is shared by every
// scale.

import font_types "mln:third_party/font_types"

// Builds the outline a plan describes.
//
// `outline_plan_load` is the entry point; this is where the work lives,
// alongside the pass that does it. `C` and `D` are `S`'s coordinate and
// delta types, which the `where` clause ties to it.
@(private)
load :: proc(
	plan: ^Outline_Plan,
	ctx: ^Outline_Context,
	scale: ^$S,
	buffers: Buffers($C, $D),
	hinter: ^Hinter(C),
) -> (
	outline: Outline_Ref(C),
	err: Error,
) where (S == Outline_Scale26_Dot6 && C == font_types.F26_Dot6 && D == font_types.Fixed) ||
	(S == Outline_Scale_F32 && C == f32 && D == f32) ||
	(S == Unscaled && C == i32 && D == font_types.Fixed) {
	pass := Pass(S, C, D) {
		ctx          = ctx,
		scale        = scale,
		varies       = plan.applies_variations,
		coords       = outline_context_coords(ctx),
		gvar_scalars = outline_context_gvar_scalars(ctx),
		has_hvar     = outline_context_has_hvar(ctx),
		buffers      = buffers,
		hinter       = hinter,
		is_hinted    = hinter != nil && outline_scale_is_scaled(scale),
	}
	pass_load(&pass, plan.glyph_data, plan.glyph, 0) or_return
	return pass_finish(&pass), .None
}

// Slices `s[lo:hi]`, and reports a caller buffer sized too small, rather than
// panicking or silently truncating.
@(private = "file")
slice_try :: proc(s: []$T, lo, hi: int) -> ([]T, Error) {
	if lo < 0 || lo > hi || hi > len(s) {
		return nil, .Insufficient_Memory
	}
	return s[lo:hi], .None
}

@(private = "file")
Pass :: struct($S, $C, $D: typeid) {
	ctx:                   ^Outline_Context,
	scale:                 ^S,
	varies:                bool,
	coords:                []font_types.F2_Dot14,
	gvar_scalars:          []font_types.Fixed,
	has_hvar:              bool,
	buffers:               Buffers(C, D),
	point_count:           int,
	contour_count:         int,
	component_delta_count: int,
	phantom:               [PHANTOM_POINT_COUNT]font_types.Point(C),
	// nil for none.
	hinter:                ^Hinter(C),
	is_hinted:             bool,
}

@(private = "file")
pass_finish :: proc(self: ^Pass($S, $C, $D)) -> Outline_Ref(C) {
	point_count := self.point_count
	points := self.buffers.points[:point_count]
	// The outline is positioned relative to the left side bearing.
	x_shift := self.phantom[0].x
	if x_shift != C(0) {
		for &point in points {
			point.x -= x_shift
		}
	}
	return {
		points = points,
		flags = self.buffers.flags[:point_count],
		contours = self.buffers.contours[:self.contour_count],
		phantom = self.phantom,
	}
}

@(private = "file")
pass_load :: proc(
	self: ^Pass($S, $C, $D),
	glyph: Maybe(Glyph),
	gid: font_types.Glyph_Id,
	recurse_depth: int,
) -> Error {
	// `outline_plan_make` checks this too, but it is a separate argument to
	// `load`, so nothing makes the tree walked here the one surveyed.
	if recurse_depth > MAX_RECURSION_DEPTH {
		return .Limit_Exceeded
	}
	pass_setup_phantom_points(self, glyph, gid)
	if glyph, ok := glyph.?; ok {
		glyph := glyph
		switch &g in glyph {
		case Simple_Glyph:
			return pass_load_simple(self, &g, gid)
		case Composite_Glyph:
			return pass_load_composite(self, &g, gid, recurse_depth)
		}
	}
	return pass_load_empty(self, gid)
}

// Sets up the four points appended to every outline that carry its
// metrics.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructing_glyphs#phantom-points>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttgload.c#L1365>
@(private = "file")
pass_setup_phantom_points :: proc(self: ^Pass($S, $C, $D), glyph: Maybe(Glyph), gid: font_types.Glyph_Id) {
	x_min, y_max: i32
	if glyph, ok := glyph.?; ok {
		glyph := glyph
		x_min, y_max = i32(glyph_x_min(&glyph)), i32(glyph_y_max(&glyph))
	}
	lsb, advance := outline_context_h_metrics(self.ctx, gid)
	tsb, vadvance, has_v_metrics := outline_context_v_metrics(self.ctx, gid)
	if !has_v_metrics {
		ascent, descent := outline_context_h_line_metrics(self.ctx)
		tsb, vadvance = ascent - y_max, ascent - descent
	}
	scale := self.scale
	// horizontal:
	self.phantom[0] = {
		outline_scale_phantom_from_font_units(scale, x_min - lsb),
		outline_scale_phantom_from_font_units(scale, 0),
	}
	self.phantom[1] = {
		outline_scale_phantom_from_font_units(scale, x_min - lsb + advance),
		outline_scale_phantom_from_font_units(scale, 0),
	}
	// vertical:
	self.phantom[2] = {
		outline_scale_phantom_from_font_units(scale, 0),
		outline_scale_phantom_from_font_units(scale, y_max + tsb),
	}
	self.phantom[3] = {
		outline_scale_phantom_from_font_units(scale, 0),
		outline_scale_phantom_from_font_units(scale, y_max + tsb - vadvance),
	}
}

@(private = "file")
pass_load_empty :: proc(self: ^Pass($S, $C, $D), gid: font_types.Glyph_Id) -> Error {
	deltas: Maybe([PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed))
	if self.varies {
		if found, ok := outline_context_phantom_point_deltas(self.ctx, gid); ok {
			deltas = found
		}
	}
	outline_scale_load_empty_phantom(self.scale, &self.phantom, deltas)
	return .None
}

// Copies a glyph's contour end points into the buffer, checking that they
// ascend, and returns the range they occupy.
//
// They stay relative to the glyph until its points have been loaded; see the
// end of `pass_load_simple`.
@(private = "file")
pass_read_contours :: proc(self: ^Pass($S, $C, $D), glyph: ^Simple_Glyph) -> (range: Range(int), err: Error) {
	end_pts := simple_glyph_end_pts_of_contours(glyph)
	range = {self.contour_count, self.contour_count + len(end_pts)}
	contours := slice_try(self.buffers.contours, range.start, range.end) or_return
	previous: u16 = 0
	for i in 0 ..< min(len(end_pts), len(contours)) {
		end_pt := font_types.big_endian_get(end_pts[i])
		if end_pt < previous {
			// Unordered contour end points.
			return {}, .Malformed
		}
		previous = end_pt
		contours[i] = end_pt
	}
	return range, .None
}

@(private = "file")
pass_load_simple :: proc(self: ^Pass($S, $C, $D), glyph: ^Simple_Glyph, gid: font_types.Glyph_Id) -> Error {
	points_start := self.point_count
	point_count := simple_glyph_num_points(glyph)
	with_phantom := point_count + PHANTOM_POINT_COUNT
	point_range := Range(int){points_start, points_start + with_phantom}

	// Contour end points come first, so the delta pass can see them.
	contours_range := pass_read_contours(self, glyph) or_return

	// Looked up here rather than held on the pass: a composite's components
	// each have their own variation data.
	var_data: Maybe(Glyph_Variation_Data)
	if self.varies {
		if found, ok := outline_context_glyph_variation_data(self.ctx, gid); ok {
			var_data = found
		}
	}

	scaled := slice_try(self.buffers.points, point_range.start, point_range.end) or_return
	flags := slice_try(self.buffers.flags, point_range.start, point_range.end) or_return
	unscaled: []font_types.Point(i32)
	if outline_scale_needs_unscaled(S) {
		unscaled = slice_try(self.buffers.unscaled, 0, with_phantom) or_return
	}
	deltas: Delta_Buffers(D)
	if self.varies {
		deltas = {
			deltas = slice_try(self.buffers.deltas, 0, with_phantom) or_return,
			iup    = slice_try(self.buffers.iup, 0, with_phantom) or_return,
		}
	}
	contours := slice_try(self.buffers.contours, contours_range.start, contours_range.end) or_return

	self.phantom = outline_scale_load_simple_points(
		self.scale,
		Simple_Pass(C, D) {
			glyph = glyph,
			scaled = scaled,
			unscaled = unscaled,
			flags = flags,
			contours = contours,
			phantom = self.phantom,
			deltas = deltas,
			var_data = var_data,
			varies = self.varies,
			coords = self.coords,
			gvar_scalars = self.gvar_scalars,
			has_hvar = self.has_hvar,
			is_hinted = self.is_hinted,
		},
	) or_return

	self.point_count += point_count
	self.contour_count += contours_range.end - contours_range.start

	if self.is_hinted {
		pass_hint_glyph(
			self,
			simple_glyph_instructions(glyph),
			points_start,
			contours_range,
			point_count,
			gid,
			false,
		) or_return
	}

	if points_start != 0 {
		// Contour end points are read relative to this glyph, so shift them
		// into the outline's coordinate space.
		for &contour_end in self.buffers.contours[contours_range.start:contours_range.end] {
			contour_end += u16(points_start)
		}
	}
	return .None
}

// Runs the hinter over the points just written, if there are instructions
// and hinting is active.
//
// `points_start` is where this glyph's points begin in the outline, and
// `phantom_offset` is where its phantom points begin within them.
@(private = "file")
pass_hint_glyph :: proc(
	self: ^Pass($S, $C, $D),
	bytecode: []u8,
	points_start: int,
	contours_range: Range(int),
	phantom_offset: int,
	gid: font_types.Glyph_Id,
	is_composite: bool,
) -> Error {
	if !self.is_hinted {
		return .None
	}
	hinter := self.hinter
	if hinter == nil {
		return .None
	}
	point_range := Range(int){points_start, self.point_count + PHANTOM_POINT_COUNT}
	if len(bytecode) == 0 {
		// Even without instructions FreeType uses rounded phantom points when
		// hinting is requested and backward compatibility is off. It never
		// does this for composites.
		if !is_composite && !hinter_backward_compatibility(hinter) {
			scaled := self.buffers.points[point_range.start:point_range.end][phantom_offset:]
			for i in 0 ..< min(len(scaled), PHANTOM_POINT_COUNT) {
				self.phantom[i] = outline_scale_round_phantom(self.scale, scaled[i])
			}
		}
		return .None
	}
	scaled := slice_try(self.buffers.points, point_range.start, point_range.end) or_return
	flags := slice_try(self.buffers.flags, point_range.start, point_range.end) or_return
	unscaled := slice_try(self.buffers.unscaled, 0, len(scaled)) or_return
	if is_composite {
		// A composite has no font unit points of its own, so the hinter gets a
		// copy of the loaded ones. Its phantom points are appended here too,
		// and the touched markers left by the components are cleared.
		for phantom, i in self.phantom {
			scaled[phantom_offset + i] = phantom
			flags[phantom_offset + i] = {}
		}
		for i in 0 ..< min(len(unscaled), len(scaled)) {
			unscaled[i] = {
				outline_scale_coord_to_hinting_raw(self.scale, scaled[i].x),
				outline_scale_coord_to_hinting_raw(self.scale, scaled[i].y),
			}
		}
		for &flag in flags {
			flag -= POINT_FLAGS_TOUCHED
		}
	}
	// Hinting rounds the phantom points.
	for &point in scaled[phantom_offset:] {
		point = outline_scale_round_phantom(self.scale, point)
	}
	// The hinter reads contour end points relative to the glyph it is given,
	// but they are stored relative to the whole outline. Rebase them for the
	// call and put them back afterwards. Only a composite can start anywhere
	// but zero.
	contours := slice_try(self.buffers.contours, contours_range.start, contours_range.end) or_return
	rebase := u16(points_start) if is_composite else 0
	if rebase != 0 {
		for &contour in contours {
			contour -= rebase
		}
	}
	zone := Glyph_Zone(C) {
		glyph        = gid,
		bytecode     = bytecode,
		points       = scaled,
		unscaled     = unscaled,
		flags        = flags,
		contours     = contours,
		phantom      = &self.phantom,
		is_composite = is_composite,
		coords       = self.coords,
	}
	result := hinter_hint(hinter, &zone)
	if rebase != 0 {
		for &contour in contours {
			contour += rebase
		}
	}
	if hint_err, ok := result.?; ok {
		return error_from_hint_error(hint_err)
	}
	return .None
}

@(private = "file")
pass_load_composite :: proc(
	self: ^Pass($S, $C, $D),
	glyph: ^Composite_Glyph,
	gid: font_types.Glyph_Id,
	recurse_depth: int,
) -> Error {
	point_base := self.point_count
	contour_base := self.contour_count
	delta_base := self.component_delta_count
	have_deltas := false
	// Instructions found while counting the components, so a varied glyph
	// parses its component list once.
	counted_instructions: []u8
	has_counted := false
	var_data: Glyph_Variation_Data
	has_var_data := false
	if self.varies {
		var_data, has_var_data = outline_context_glyph_variation_data(self.ctx, gid)
	}
	if has_var_data {
		count, instructions := composite_glyph_count_and_instructions(glyph)
		counted_instructions, has_counted = instructions, true
		count += PHANTOM_POINT_COUNT
		deltas := slice_try(self.buffers.composite_deltas, delta_base, delta_base + count) or_return
		if glyph_variation_data_composite_deltas_with_scalars(&var_data, self.coords, self.gvar_scalars, deltas) {
			phantom_deltas := deltas[count - PHANTOM_POINT_COUNT:]
			for i in 0 ..< min(PHANTOM_POINT_COUNT, len(phantom_deltas)) {
				self.phantom[i] = outline_scale_add_phantom_delta(self.scale, self.phantom[i], phantom_deltas[i])
			}
			have_deltas = true
		}
		self.component_delta_count += count
	}
	for &point in self.phantom {
		point = outline_scale_scale_phantom(self.scale, point)
	}
	components := composite_glyph_components(glyph)
	i := 0
	for component in composite_glyph_components_next(&components) {
		component := component
		defer i += 1
		// Loading a component overwrites the phantom points, so save them and
		// restore unless the component says to keep its own.
		phantom := self.phantom
		start_point := self.point_count
		found, has_glyph := outline_context_glyph(self.ctx, component.glyph)
		if !has_glyph {
			return .Missing_Resource
		}
		component_glyph := loca_glyph_into_glyph(found)
		pass_load(self, component_glyph, component.glyph, recurse_depth + 1) or_return
		end_point := self.point_count
		if .Use_My_Metrics not_in component.flags {
			self.phantom = phantom
		}
		have_xform := component.flags & {.We_Have_A_Scale, .We_Have_An_X_And_Y_Scale, .We_Have_A_Two_By_Two} != {}
		if have_xform {
			points := self.buffers.points[start_point:end_point]
			outline_scale_transform_points(self.scale, points, &component.transform)
		}
		offset: font_types.Point(C)
		switch anchor in component.anchor {
		case Anchor_Offset:
			scale_offset :=
				have_xform &&
				.Scaled_Component_Offset in component.flags &&
				.Unscaled_Component_Offset not_in component.flags
			delta: Maybe(font_types.Point(D))
			if have_deltas && delta_base + i < len(self.buffers.composite_deltas) {
				delta = self.buffers.composite_deltas[delta_base + i]
			}
			// Only a hinted outline lands on the grid, and the hinter decides
			// whether both axes do.
			rounding: Offset_Rounding
			if self.is_hinted && .Round_Xy_To_Grid in component.flags {
				rounding = {
					x = self.hinter != nil && hinter_round_composite_x_offset(self.hinter),
					y = true,
				}
			}
			offset = outline_scale_component_offset(
				self.scale,
				{i32(anchor.x), i32(anchor.y)},
				&component.transform,
				scale_offset,
				delta,
				rounding,
			)
		case Anchor_Point:
			base_ix := point_base + int(anchor.base)
			if base_ix >= len(self.buffers.points) {
				return .Malformed
			}
			component_ix := start_point + int(anchor.component)
			if component_ix >= len(self.buffers.points) {
				return .Malformed
			}
			offset = font_types.point_sub(self.buffers.points[base_ix], self.buffers.points[component_ix])
		}
		if offset.x != C(0) || offset.y != C(0) {
			for &point in self.buffers.points[start_point:end_point] {
				font_types.point_add_assign(&point, offset)
			}
		}
	}
	// Unconditional: the reservation above happens whenever this glyph has
	// variation data, but `have_deltas` is only set when reading it succeeded.
	// Guarding the restore leaks the reservation on malformed data, and a
	// later composite then starts from a higher base.
	self.component_delta_count = delta_base
	// The hook decides whether there is anything to do for a composite with no
	// instructions.
	if self.is_hinted {
		instructions := counted_instructions if has_counted else composite_glyph_instructions(glyph)
		pass_hint_glyph(
			self,
			instructions,
			point_base,
			{contour_base, self.contour_count},
			self.point_count - point_base,
			gid,
			true,
		) or_return
	}
	return .None
}
