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

// The cross-direction offset of the glyph at `index`, summed along its
// cursive chain. `reversed` reads the chains as AAT stores them, in the
// original buffer order. `ok` is false if `index` is outside the buffer.
@(private)
cross_offset :: proc(buffer: ^Buffer, index: int, reversed: bool) -> (offset: i32, ok: bool) {
	cross :: proc(p: ^Glyph_Position, horizontal: bool) -> i32 {
		return p.y_offset if horizontal else p.x_offset
	}
	horizontal := direction_is_horizontal(buffer.direction)
	pos := buffer.pos[:buffer.len] if buffer.len <= len(buffer.pos) else nil
	index := index
	if index < 0 || index >= len(pos) {
		return 0, false
	}
	this := &pos[index]
	offset = cross(this, horizontal)
	// An acyclic chain has at most len - 1 links. Cursive lookups with
	// different flags can form a cycle, so bound the walk by the glyph
	// count, as HarfBuzz does.
	for _ in 1 ..< len(pos) {
		chain := int(glyph_position_attach_chain(this))
		if glyph_position_attach_type(this) & ATTACH_TYPE_CURSIVE == 0 || chain == 0 {
			break
		}
		// Stop at a parent outside the buffer.
		parent := index - chain if reversed else index + chain
		if parent < 0 || parent >= len(pos) {
			break
		}
		index, this = parent, &pos[parent]
		offset = intrinsics.saturating_add(offset, cross(this, horizontal))
	}
	return offset, true
}

// Running totals of the advances (`{x, y}`) in `pos`: entry `k` is the sum over
// `pos[:k]`. Empty if no mark is attached, as only marks use the totals.
//
// A mark can sit up to `max(i16)` glyphs from its base, so summing the
// advances between them once per mark is quadratic in a run of marks.
// Propagation never changes advances, so the totals stay valid throughout.
//
// Corrections use the exact i64 advance sum and saturate once. At extreme
// offsets with mixed-sign advances, this can differ from HarfBuzz's repeated
// saturating additions/subtractions, which lose excess at each step.
//
// Returns memory from `allocator`.
@(private)
advance_sums :: proc(pos: []Glyph_Position, allocator := context.allocator) -> [][2]i64 {
	attached_mark := false
	for &p in pos {
		if glyph_position_attach_chain(&p) != 0 && glyph_position_attach_type(&p) == ATTACH_TYPE_MARK {
			attached_mark = true
			break
		}
	}
	if !attached_mark {
		return nil
	}
	sums := make([][2]i64, len(pos) + 1, allocator)
	sum: [2]i64
	for p, i in pos {
		sum += {i64(p.x_advance), i64(p.y_advance)}
		sums[i + 1] = sum
	}
	return sums
}

// Adjusts offsets of attached glyphs (both cursive and mark) to accumulate
// offset of glyph they are attached to. `sums` is `advance_sums` of `pos`. `ok`
// is false if an index fell outside `pos`.
//
// See https://github.com/harfbuzz/harfbuzz/blob/7d936359a27abb2d7cb14ecc102463bb15c11843/src/OT/Layout/GPOS/GPOS.hh#L75
@(private)
propagate_attachment_offsets :: proc(
	pos: []Glyph_Position,
	sums: [][2]i64,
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
		propagate_attachment_offsets(pos, sums, len_, j, direction, nesting_level - 1)
	}

	// Read only after the recursion, which updates the parent's offsets.
	parent := pos[j]
	this := pos[i]
	add :: intrinsics.saturating_add
	switch kind {
	case ATTACH_TYPE_MARK:
		if direction_is_horizontal(direction) {
			this.x_offset = add(this.x_offset, parent.x_offset)
		} else {
			this.y_offset = add(this.y_offset, parent.y_offset)
		}

		// i is the position of the mark; j is the base.
		// Undo the advances between them, as a difference of two
		// running totals so that the cost does not grow with the distance.
		start, end: int
		sign: i64
		if j < i {
			// This is the common case: mark follows base.
			// And currently the only way in OpenType.
			if direction_is_forward(direction) {
				start, end, sign = j, i, -1
			} else {
				start, end, sign = j + 1, i + 1, 1
			}
		} else {
			// This can happen with `kerx`: a mark attaching
			// to a base after it in the logical order.
			if direction_is_forward(direction) {
				start, end, sign = i, j, 1
			} else {
				start, end, sign = i + 1, j + 1, -1
			}
		}
		if end >= len(sums) {
			return false
		}
		between := sums[end] - sums[start]
		this.x_offset = clamp_i64_to_i32(i64(this.x_offset) + sign * between.x)
		this.y_offset = clamp_i64_to_i32(i64(this.y_offset) + sign * between.y)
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
		sums := advance_sums(pos[:len_] if len_ <= len(pos) else nil, context.temp_allocator)
		// https://github.com/harfbuzz/harfbuzz/issues/5514
		if direction_is_forward(direction) {
			for i in 0 ..< len_ {
				if i < len(pos) && glyph_position_attach_chain(&pos[i]) != 0 {
					propagate_attachment_offsets(pos, sums, len_, i, direction, MAX_NESTING_LEVEL)
				}
			}
		} else {
			#reverse for &p, i in pos[:min(len_, len(pos))] {
				if glyph_position_attach_chain(&p) != 0 {
					propagate_attachment_offsets(pos, sums, len_, i, direction, MAX_NESTING_LEVEL)
				}
			}
		}
	}
}
