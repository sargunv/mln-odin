package mln_third_party_harfrust

// OpenType GPOS lookups.

import "base:intrinsics"

// Applies the font's GPOS lookups that `plan` chose.
@(private)
gpos_position :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) {
	table, ok := ot_data_gpos(shaper_font_layout(font).ot)
	apply_layout_table(plan, font, buffer, &table if ok else nil)
}

// The kinds of a position's attachment.
@(private)
ATTACH_TYPE_MARK :: u8(1)
@(private)
ATTACH_TYPE_CURSIVE :: u8(2)

// Adjusts offsets of attached glyphs (both cursive and mark) to accumulate
// offset of glyph they are attached to. `ok` is false if an index fell outside
// `pos`.
//
// See https://github.com/harfbuzz/harfbuzz/blob/7d936359a27abb2d7cb14ecc102463bb15c11843/src/OT/Layout/GPOS/GPOS.hh#L75
@(private)
propagate_attachment_offsets :: proc(
	pos: []Glyph_Position,
	len_: int,
	i: int,
	direction: Direction,
	nesting_level: int,
) -> (
	ok: bool,
) {
	if i >= len(pos) {
		return false
	}
	chain := glyph_position_attach_chain(&pos[i])
	kind := glyph_position_attach_type(&pos[i])

	glyph_position_set_attach_chain(&pos[i], 0)

	j := i + int(chain)
	if j < 0 || j >= len_ {
		return true
	}

	if nesting_level == 0 {
		return true
	}

	if j >= len(pos) {
		return false
	}
	if glyph_position_attach_chain(&pos[j]) != 0 {
		// A failure further up the chain still accumulates this glyph below.
		propagate_attachment_offsets(pos, len_, j, direction, nesting_level - 1)
	}

	// Read only after the recursion, which updates the parent's offsets.
	parent := pos[j]
	this := pos[i]
	add :: intrinsics.saturating_add
	sub :: intrinsics.saturating_sub
	switch kind {
	case ATTACH_TYPE_MARK:
		if direction_is_horizontal(direction) {
			this.x_offset = add(this.x_offset, parent.x_offset)
		} else {
			this.y_offset = add(this.y_offset, parent.y_offset)
		}

		// i is the position of the mark; j is the base.
		if j < i {
			// This is the common case: mark follows base.
			// And currently the only way in OpenType.
			if direction_is_forward(direction) {
				for k in pos[j:i] {
					this.x_offset = sub(this.x_offset, k.x_advance)
					this.y_offset = sub(this.y_offset, k.y_advance)
				}
			} else {
				for k in pos[j + 1:i + 1] {
					this.x_offset = add(this.x_offset, k.x_advance)
					this.y_offset = add(this.y_offset, k.y_advance)
				}
			}
		} else {
			// This can happen with `kerx`: a mark attaching
			// to a base after it in the logical order.
			if direction_is_forward(direction) {
				for k in pos[i:j] {
					this.x_offset = add(this.x_offset, k.x_advance)
					this.y_offset = add(this.y_offset, k.y_advance)
				}
			} else {
				for k in pos[i + 1:j + 1] {
					this.x_offset = sub(this.x_offset, k.x_advance)
					this.y_offset = sub(this.y_offset, k.y_advance)
				}
			}
		}
	case ATTACH_TYPE_CURSIVE:
		if direction_is_horizontal(direction) {
			this.y_offset = add(this.y_offset, parent.y_offset)
		} else {
			this.x_offset = add(this.x_offset, parent.x_offset)
		}
	}
	pos[i] = this
	return true
}

@(private)
position_start :: proc(buffer: ^Buffer) {
	if buffer.len > len(buffer.pos) {
		return
	}
	for &pos in buffer.pos[:buffer.len] {
		glyph_position_set_attach_chain(&pos, 0)
		glyph_position_set_attach_type(&pos, 0)
	}
}

@(private)
position_finish_advances :: proc(buffer: ^Buffer) {
	// HarfBuzz's step of this name does nothing either.
}

@(private)
position_finish_offsets :: proc(buffer: ^Buffer) {
	buffer_assert_gsubgpos_vars(buffer)

	len_ := buffer.len
	direction := buffer.direction

	// Handle attachments
	if .Has_Gpos_Attachment in buffer.scratch_flags {
		pos := buffer.pos[:]
		// https://github.com/harfbuzz/harfbuzz/issues/5514
		if direction_is_forward(direction) {
			for i in 0 ..< len_ {
				if i < len(pos) && glyph_position_attach_chain(&pos[i]) != 0 {
					propagate_attachment_offsets(pos, len_, i, direction, MAX_NESTING_LEVEL)
				}
			}
		} else {
			#reverse for &p, i in pos[:min(len_, len(pos))] {
				if glyph_position_attach_chain(&p) != 0 {
					propagate_attachment_offsets(pos, len_, i, direction, MAX_NESTING_LEVEL)
				}
			}
		}
	}
}
