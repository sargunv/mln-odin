package mln_third_party_harfrust

// Mark and space positioning for fonts whose layout tables position none. A
// proc that returns `ok` returns false when an index fell outside the buffer.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// A stack value for one `position_marks` call.
@(private = "file")
Fallback_Shape_Context :: struct {
	plan:                        ^Shape_Plan, // Borrowed: valid until `position_marks` returns.
	units_per_em:                u16,
	scale:                       Scale,
	buffer:                      ^Buffer, // Borrowed: valid until `position_marks` returns.
	adjust_offsets_when_zeroing: bool,
	font:                        ^Shaper_Font, // Borrowed: valid until `position_marks` returns.
}

@(private = "file")
recategorize_combining_class :: proc(u: u32, class: u8) -> u8 {
	class := class
	if class >= 200 {
		return class
	}

	// Thai / Lao need some per-character work.
	if u &~ 0xFF == 0x0E00 {
		if class == 0 {
			switch u {
			case 0x0E31, 0x0E34, 0x0E35, 0x0E36, 0x0E37, 0x0E47, 0x0E4C, 0x0E4D, 0x0E4E:
				class = COMBINING_CLASS_ABOVE_RIGHT

			case 0x0EB1, 0x0EB4, 0x0EB5, 0x0EB6, 0x0EB7, 0x0EBB, 0x0ECC, 0x0ECD:
				class = COMBINING_CLASS_ABOVE

			case 0x0EBC:
				class = COMBINING_CLASS_BELOW
			}
		} else if u == 0x0E3A {
			// Thai virama is below-right
			class = COMBINING_CLASS_BELOW_RIGHT
		}
	}

	switch class {
	// Hebrew
	case MODIFIED_COMBINING_CLASS_CCC10:
		// sheva
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC11:
		// hataf segol
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC12:
		// hataf patah
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC13:
		// hataf qamats
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC14:
		// hiriq
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC15:
		// tsere
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC16:
		// segol
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC17:
		// patah
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC18:
		// qamats & qamats qatan
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC20:
		// qubuts
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC22:
		// meteg
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC23:
		// rafe
		return COMBINING_CLASS_ATTACHED_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC24:
		// shin dot
		return COMBINING_CLASS_ABOVE_RIGHT
	case MODIFIED_COMBINING_CLASS_CCC25:
		// sin dot
		return COMBINING_CLASS_ABOVE_LEFT
	case MODIFIED_COMBINING_CLASS_CCC19:
		// holam & holam haser for vav
		return COMBINING_CLASS_ABOVE_LEFT
	case MODIFIED_COMBINING_CLASS_CCC26:
		// point varika
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC21:
		// dagesh
		return class

	// Arabic and Syriac
	case MODIFIED_COMBINING_CLASS_CCC27:
		// fathatan
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC28:
		// dammatan
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC30:
		// fatha
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC31:
		// damma
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC33:
		// shadda
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC34:
		// sukun
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC35:
		// superscript alef
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC36:
		// superscript alaph
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC29:
		// kasratan
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC32:
		// kasra
		return COMBINING_CLASS_BELOW

	// Thai
	case MODIFIED_COMBINING_CLASS_CCC103:
		// sara u / sara uu
		return COMBINING_CLASS_BELOW_RIGHT
	case MODIFIED_COMBINING_CLASS_CCC107:
		// mai
		return COMBINING_CLASS_ABOVE_RIGHT

	// Lao
	case MODIFIED_COMBINING_CLASS_CCC118:
		// sign u / sign uu
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC122:
		// mai
		return COMBINING_CLASS_ABOVE

	// Tibetian
	case MODIFIED_COMBINING_CLASS_CCC129:
		// sign aa
		return COMBINING_CLASS_BELOW
	case MODIFIED_COMBINING_CLASS_CCC130:
		// sign i
		return COMBINING_CLASS_ABOVE
	case MODIFIED_COMBINING_CLASS_CCC132:
		// sign u
		return COMBINING_CLASS_BELOW

	case:
		return class
	}
}

@(private)
recategorize_marks :: proc(buffer: ^Buffer) {
	for &info in buffer_info_slice(buffer) {
		if glyph_info_general_category(&info) == GENERAL_CATEGORY_NON_SPACING_MARK {
			class := glyph_info_modified_combining_class(&info)
			class = recategorize_combining_class(info.glyph_id, class)
			glyph_info_set_modified_combining_class(&info, class)
		}
	}
}

// The infos and the positions of the glyphs in `start..<end`; false when the
// range reaches outside them. Borrowed: valid until the buffer next changes.
@(private = "file")
info_and_pos_range :: proc(
	buffer: ^Buffer,
	start: int,
	end: int,
) -> (
	infos: []Glyph_Info,
	positions: []Glyph_Position,
	ok: bool,
) {
	if start > end || end > len(buffer.info) || end > len(buffer.pos) {
		return nil, nil, false
	}
	return buffer.info[start:end], buffer.pos[start:end], true
}

@(private = "file")
zero_mark_advances :: proc(buffer: ^Buffer, start: int, end: int, adjust_offsets_when_zeroing: bool) -> (ok: bool) {
	infos, positions := info_and_pos_range(buffer, start, end) or_return
	for &info, i in infos {
		pos := &positions[i]
		if glyph_info_general_category(&info) == GENERAL_CATEGORY_NON_SPACING_MARK {
			if adjust_offsets_when_zeroing {
				pos.x_offset = intrinsics.saturating_sub(pos.x_offset, pos.x_advance)
				pos.y_offset = intrinsics.saturating_sub(pos.y_offset, pos.y_advance)
			}
			pos.x_advance = 0
			pos.y_advance = 0
		}
	}
	return true
}

// Positions one mark against `base_extents`, which it grows by the mark.
@(private = "file")
position_mark :: proc(
	units_per_em: u16,
	scale: ^Scale,
	direction: Direction,
	font: ^Shaper_Font,
	glyph: font_types.Glyph_Id,
	pos: ^Glyph_Position,
	base_extents: ^Glyph_Extents,
	combining_class: u8,
) {
	mark_extents, has_extents := shaper_font_glyph_extents(font, glyph)
	if !has_extents {
		return
	}

	y_gap := scale_scale_y(scale, i32(units_per_em) / 16)
	pos.x_offset = 0
	pos.y_offset = 0

	// We don't position LEFT and RIGHT marks.

	// X positioning
	switch combining_class {
	case COMBINING_CLASS_DOUBLE_BELOW, COMBINING_CLASS_DOUBLE_ABOVE:
		if !direction_is_horizontal(direction) {
			// Vertical text centers them, as the last arm does.
			position_mark_x_center(pos, base_extents, &mark_extents)
			break
		}
		pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_extents.x_bearing)
		pos.x_offset = intrinsics.saturating_add(
			pos.x_offset,
			base_extents.width if direction_is_forward(direction) else 0,
		)
		pos.x_offset = intrinsics.saturating_sub(pos.x_offset, mark_extents.width / 2)
		pos.x_offset = intrinsics.saturating_sub(pos.x_offset, mark_extents.x_bearing)

	case COMBINING_CLASS_ATTACHED_BELOW_LEFT, COMBINING_CLASS_BELOW_LEFT, COMBINING_CLASS_ABOVE_LEFT:
		// Left align.
		pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_extents.x_bearing)
		pos.x_offset = intrinsics.saturating_sub(pos.x_offset, mark_extents.x_bearing)

	case COMBINING_CLASS_ATTACHED_ABOVE_RIGHT, COMBINING_CLASS_BELOW_RIGHT, COMBINING_CLASS_ABOVE_RIGHT:
		// Right align.
		pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_extents.x_bearing)
		pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_extents.width)
		pos.x_offset = intrinsics.saturating_sub(pos.x_offset, mark_extents.width)
		pos.x_offset = intrinsics.saturating_sub(pos.x_offset, mark_extents.x_bearing)

	case:
		// Also attached below, attached above, below and above.
		position_mark_x_center(pos, base_extents, &mark_extents)
	}

	is_attached: bool
	switch combining_class {
	case COMBINING_CLASS_ATTACHED_BELOW_LEFT,
	     COMBINING_CLASS_ATTACHED_BELOW,
	     COMBINING_CLASS_ATTACHED_ABOVE,
	     COMBINING_CLASS_ATTACHED_ABOVE_RIGHT:
		is_attached = true
	}

	// Y positioning.
	switch combining_class {
	case COMBINING_CLASS_DOUBLE_BELOW,
	     COMBINING_CLASS_BELOW_LEFT,
	     COMBINING_CLASS_BELOW,
	     COMBINING_CLASS_BELOW_RIGHT,
	     COMBINING_CLASS_ATTACHED_BELOW_LEFT,
	     COMBINING_CLASS_ATTACHED_BELOW:
		if !is_attached {
			// Add gap.
			base_extents.height = intrinsics.saturating_sub(base_extents.height, y_gap)
		}

		pos.y_offset = intrinsics.saturating_sub(
			intrinsics.saturating_add(base_extents.y_bearing, base_extents.height),
			mark_extents.y_bearing,
		)

		// Never shift up "below" marks.
		if (y_gap > 0) == (pos.y_offset > 0) {
			base_extents.height = intrinsics.saturating_sub(base_extents.height, pos.y_offset)
			pos.y_offset = 0
		}

		base_extents.height = intrinsics.saturating_add(base_extents.height, mark_extents.height)

	case COMBINING_CLASS_DOUBLE_ABOVE,
	     COMBINING_CLASS_ABOVE_LEFT,
	     COMBINING_CLASS_ABOVE,
	     COMBINING_CLASS_ABOVE_RIGHT,
	     COMBINING_CLASS_ATTACHED_ABOVE,
	     COMBINING_CLASS_ATTACHED_ABOVE_RIGHT:
		if !is_attached {
			// Add gap.
			base_extents.y_bearing = intrinsics.saturating_add(base_extents.y_bearing, y_gap)
			base_extents.height = intrinsics.saturating_sub(base_extents.height, y_gap)
		}

		pos.y_offset = intrinsics.saturating_sub(
			base_extents.y_bearing,
			intrinsics.saturating_add(mark_extents.y_bearing, mark_extents.height),
		)

		// Don't shift down "above" marks too much.
		if (y_gap > 0) != (pos.y_offset > 0) {
			correction := -(pos.y_offset / 2)
			base_extents.y_bearing = intrinsics.saturating_add(base_extents.y_bearing, correction)
			base_extents.height = intrinsics.saturating_sub(base_extents.height, correction)
			pos.y_offset = intrinsics.saturating_add(pos.y_offset, correction)
		}

		base_extents.y_bearing = intrinsics.saturating_sub(base_extents.y_bearing, mark_extents.height)
		base_extents.height = intrinsics.saturating_add(base_extents.height, mark_extents.height)
	}
}

// The center-align arm of `position_mark`.
@(private = "file")
position_mark_x_center :: #force_inline proc(
	pos: ^Glyph_Position,
	base_extents: ^Glyph_Extents,
	mark_extents: ^Glyph_Extents,
) {
	// Center align.
	pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_extents.x_bearing)
	pos.x_offset = intrinsics.saturating_add(
		pos.x_offset,
		intrinsics.saturating_sub(base_extents.width, mark_extents.width) / 2,
	)
	pos.x_offset = intrinsics.saturating_sub(pos.x_offset, mark_extents.x_bearing)
}

@(private = "file")
position_around_base :: proc(ctx: ^Fallback_Shape_Context, base: int, end: int) -> (ok: bool) {
	horizontal_dir := Direction.Invalid
	units_per_em := ctx.units_per_em
	buffer_unsafe_to_break(ctx.buffer, base, end)

	if base >= len(ctx.buffer.info) || base >= len(ctx.buffer.pos) {
		return false
	}
	base_info := ctx.buffer.info[base]
	base_pos := ctx.buffer.pos[base]
	base_glyph := glyph_info_as_glyph(&base_info)

	base_extents, has_extents := shaper_font_glyph_extents(ctx.font, base_glyph)
	if !has_extents {
		return zero_mark_advances(ctx.buffer, base + 1, end, ctx.adjust_offsets_when_zeroing)
	}

	base_extents.y_bearing = intrinsics.saturating_add(base_extents.y_bearing, base_pos.y_offset)
	base_extents.x_bearing = base_pos.x_offset

	// Use horizontal advance for horizontal positioning.
	// Generally a better idea. Also works for zero-ink glyphs. See:
	// https://github.com/harfbuzz/harfbuzz/issues/1532
	base_extents.width = shaper_font_glyph_h_advance(ctx.font, base_glyph)

	lig_id := u32(glyph_info_lig_id(&base_info))
	num_lig_components := i32(glyph_info_lig_num_comps(&base_info))

	x_offset, y_offset: i32
	if direction_is_forward(ctx.buffer.direction) {
		x_offset = intrinsics.saturating_sub(0, base_pos.x_advance)
		y_offset = intrinsics.saturating_sub(0, base_pos.y_advance)
	}

	last_lig_component := i32(-1)
	last_combining_class := u8(255)
	component_extents := base_extents
	cluster_extents := base_extents
	direction := ctx.buffer.direction
	font := ctx.font

	infos, positions := info_and_pos_range(ctx.buffer, base + 1, end) or_return
	for &info, i in infos {
		pos := &positions[i]
		if glyph_info_modified_combining_class(&info) != 0 {
			if num_lig_components > 1 {
				this_lig_id := u32(glyph_info_lig_id(&info))
				this_lig_component := i32(glyph_info_lig_comp(&info)) - 1

				// Conditions for attaching to the last component.
				if lig_id == 0 || lig_id != this_lig_id || this_lig_component >= num_lig_components {
					this_lig_component = num_lig_components - 1
				}

				if last_lig_component != this_lig_component {
					last_lig_component = this_lig_component
					last_combining_class = 255
					component_extents = base_extents

					if horizontal_dir == .Invalid {
						if direction_is_horizontal(ctx.plan.direction) {
							horizontal_dir = ctx.plan.direction
						} else {
							horizontal_dir = .Left_To_Right
							if script, has_script := ctx.plan.script.?; has_script {
								horizontal_dir = direction_from_script(script) or_else .Left_To_Right
							}
						}
					}

					component :=
						this_lig_component if horizontal_dir == .Left_To_Right else num_lig_components - 1 - this_lig_component
					component_extents.x_bearing = clamp_i64_to_i32(
						i64(component_extents.x_bearing) +
						i64(component) * i64(component_extents.width) / i64(num_lig_components),
					)

					component_extents.width /= num_lig_components
				}
			}

			this_combining_class := glyph_info_modified_combining_class(&info)
			if last_combining_class != this_combining_class {
				last_combining_class = this_combining_class
				cluster_extents = component_extents
			}

			position_mark(
				units_per_em,
				&ctx.scale,
				direction,
				font,
				glyph_info_as_glyph(&info),
				pos,
				&cluster_extents,
				this_combining_class,
			)

			pos.x_advance = 0
			pos.y_advance = 0
			pos.x_offset = intrinsics.saturating_add(pos.x_offset, x_offset)
			pos.y_offset = intrinsics.saturating_add(pos.y_offset, y_offset)
		} else if direction_is_forward(direction) {
			x_offset = intrinsics.saturating_sub(x_offset, pos.x_advance)
			y_offset = intrinsics.saturating_sub(y_offset, pos.y_advance)
		} else {
			x_offset = intrinsics.saturating_add(x_offset, pos.x_advance)
			y_offset = intrinsics.saturating_add(y_offset, pos.y_advance)
		}
	}
	return true
}

@(private = "file")
position_cluster_impl :: proc(ctx: ^Fallback_Shape_Context, start: int, end: int) -> (ok: bool) {
	// Find the base glyph
	i := start
	for i < end {
		if i >= len(ctx.buffer.info) {
			return false
		}
		if !glyph_info_is_unicode_mark(&ctx.buffer.info[i]) {
			// Find mark glyphs
			if end > len(ctx.buffer.info) {
				return false
			}
			j := i + 1
			for &info in ctx.buffer.info[i + 1:end] {
				if !glyph_info_is_hidden(&info) &&
				   !glyph_info_is_default_ignorable(&info) &&
				   !glyph_info_is_unicode_mark(&info) {
					break
				}
				j += 1
			}

			position_around_base(ctx, i, j) or_return
			i = j - 1
		}
		i += 1
	}
	return true
}

@(private = "file")
position_cluster :: #force_inline proc(ctx: ^Fallback_Shape_Context, start: int, end: int) -> (ok: bool) {
	if end - start < 2 {
		return true
	}

	return position_cluster_impl(ctx, start, end)
}

@(private)
position_marks :: proc(
	plan: ^Shape_Plan,
	font: ^Shaper_Font,
	buffer: ^Buffer,
	adjust_offsets_when_zeroing: bool,
) -> (
	ok: bool,
) {
	ctx := Fallback_Shape_Context {
		plan                        = plan,
		units_per_em                = shaper_font_layout(font).units_per_em,
		scale                       = font.scale,
		buffer                      = buffer,
		adjust_offsets_when_zeroing = adjust_offsets_when_zeroing,
		font                        = font,
	}

	buffer_assert_gsubgpos_vars(ctx.buffer)

	start := 0
	count := ctx.buffer.len
	for i in 1 ..< count {
		if i >= len(ctx.buffer.info) {
			return false
		}
		info := &ctx.buffer.info[i]
		if !glyph_info_is_unicode_mark(info) && !glyph_info_is_hidden(info) && !glyph_info_is_default_ignorable(info) {
			position_cluster(&ctx, start, i) or_return
			start = i
		}
	}

	return position_cluster(&ctx, start, count)
}

@(private)
fallback_kern :: proc(_: ^Shape_Plan, _: ^Buffer) {
	// Does nothing: fallback kerning is deprecated in HarfBuzz.
}

@(private)
fallback_spaces :: proc(font: ^Shaper_Font, buffer: ^Buffer) {
	layout := shaper_font_layout(font)
	scale := font.scale
	horizontal := direction_is_horizontal(buffer.direction)
	infos, positions := buffer_infos_and_positions(buffer)
	for &info, i in infos[:min(len(infos), len(positions))] {
		pos := &positions[i]
		if !glyph_info_is_unicode_space(&info) || glyph_info_ligated(&info) {
			continue
		}
		space_type := glyph_info_unicode_space_fallback_type(&info)
		switch space_type {
		case SPACE_FALLBACK_SPACE_EM,
		     SPACE_FALLBACK_SPACE_EM_2,
		     SPACE_FALLBACK_SPACE_EM_3,
		     SPACE_FALLBACK_SPACE_EM_4,
		     SPACE_FALLBACK_SPACE_EM_5,
		     SPACE_FALLBACK_SPACE_EM_6,
		     SPACE_FALLBACK_SPACE_EM_16:
			length := (i32(layout.units_per_em) + i32(space_type) / 2) / i32(space_type)
			if horizontal {
				pos.x_advance = scale_scale_x(&scale, length)
			} else {
				pos.y_advance = intrinsics.saturating_sub(0, scale_scale_y(&scale, length))
			}

		case SPACE_FALLBACK_SPACE_4_EM_18:
			length := i32(i64(layout.units_per_em) * 4 / 18)
			if horizontal {
				pos.x_advance = scale_scale_x(&scale, length)
			} else {
				pos.y_advance = intrinsics.saturating_sub(0, scale_scale_y(&scale, length))
			}

		case SPACE_FALLBACK_SPACE_FIGURE:
			for u in '0' ..= '9' {
				if glyph, found := shaper_font_nominal_glyph(font, u32(u)); found {
					if horizontal {
						pos.x_advance = shaper_font_glyph_h_advance(font, glyph)
					} else {
						pos.y_advance = shaper_font_glyph_v_advance(font, glyph)
					}
					break
				}
			}

		case SPACE_FALLBACK_SPACE_PUNCTUATION:
			punct, found := shaper_font_nominal_glyph(font, u32('.'))
			if !found {
				punct, found = shaper_font_nominal_glyph(font, u32(','))
			}

			if found {
				if horizontal {
					pos.x_advance = shaper_font_glyph_h_advance(font, punct)
				} else {
					pos.y_advance = shaper_font_glyph_v_advance(font, punct)
				}
			}

		case SPACE_FALLBACK_SPACE_NARROW:
			// Half-space?
			// Unicode doc https://unicode.org/charts/PDF/U2000.pdf says ~1/4 or 1/5 of EM.
			// However, in my testing, many fonts have their regular space being about that
			// size. To me, a percentage of the space width makes more sense. Half is as
			// good as any.
			if horizontal {
				pos.x_advance /= 2
			} else {
				pos.y_advance /= 2
			}
		}
	}
}
