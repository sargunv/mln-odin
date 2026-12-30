package mln_third_party_harfrust

// Applying `kern` tables, OpenType and Apple: pair kerning (formats 0, 2 and
// 3), the state machine of format 1, and the subtable caches. The types are in
// aat_kern.odin.
//
// The subtables of formats 0, 2 and 3 join the proc groups `simple_kerning` and
// `simple_kerning_collect_glyphs`, which aat_kerx_2.odin describes.

import "base:intrinsics"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private = "file")
Kern_State_Entry :: read_fonts.State_Entry(read_fonts.No_Payload)

@(private = "file")
Kern_State_Table :: read_fonts.State_Table(read_fonts.No_Payload)

// The class of a glyph, through `cache`; out of bounds when the machine's class
// table can't be read. `get_class` does the same for the extended state tables.
@(private)
kern_get_class :: proc(machine: ^Kern_State_Table, glyph_id: font_types.Glyph_Id, cache: ^Class_Cache) -> u8 {
	if class, ok := cache_get(cache, u32(glyph_id)); ok {
		return u8(class)
	}
	// The class table is indexed by a 16-bit glyph id, so a wider id is out of
	// bounds. Truncating would alias it onto a different glyph, or onto
	// `DELETED_GLYPH`.
	class := read_fonts.CLASS_OUT_OF_BOUNDS
	if u32(glyph_id) <= u32(max(u16)) {
		if found, err := read_fonts.state_table_class(machine, font_types.Glyph_Id16(u16(glyph_id))); err == nil {
			class = found
		}
	}
	cache_set(cache, u32(glyph_id), u32(class))
	return class
}

// Applies the font's `kern` table to the buffer. Returns false when the font
// has no table.
@(private)
kern_apply :: proc(plan: ^Shape_Plan, layout: Layout_Data, scale: Scale, buffer: ^Buffer) -> (ok: bool) {
	c_ := aat_apply_context_make(plan, layout, scale, buffer)

	cache := aat_data_kern_cache(layout.aat)
	if cache == nil {
		return false
	}
	// A single intersection can stop at the first matching input glyph.
	if len(cache.subtables) > 1 {
		aat_apply_context_setup_buffer_glyph_set(&c_)
	}
	aat_apply_context_setup_buffer_digest(&c_, len(cache.subtables))
	safe_to_break := &cache.safe_to_break

	seen_cross_stream := false
	for &subtable_cache in cache.subtables {
		subtable := &subtable_cache.subtable

		if read_fonts.kern_subtable_is_variable(subtable) {
			continue
		}

		if direction_is_horizontal(c_.buffer.direction) != read_fonts.kern_subtable_is_horizontal(subtable) {
			continue
		}

		// Only simple, in-stream kerning may run alongside GPOS.
		if plan.apply_gpos {
			if read_fonts.kern_subtable_is_cross_stream(subtable) {
				continue
			}
			if kind, readable := subtable_cache.kind.?; readable {
				#partial switch _ in kind {
				case Kern_State_Table:
					continue
				}
			}
		}

		c_.first_set = &subtable_cache.first_set
		c_.first_digest = subtable_cache.first_digest
		c_.second_set = &subtable_cache.second_set
		c_.machine_class_cache = subtable_cache.class_cache
		c_.start_end_safe_to_break = subtable_cache.start_end_safe_to_break
		c_.safe_to_break = safe_to_break_accel_subtable(safe_to_break, subtable_cache.safe_to_break) or_return

		if !aat_apply_context_buffer_intersects_machine(&c_) {
			continue
		}

		reverse := direction_is_backward(c_.buffer.direction)
		is_cross_stream := read_fonts.kern_subtable_is_cross_stream(subtable)

		if !seen_cross_stream && is_cross_stream {
			seen_cross_stream = true

			// Attach all glyphs into a chain.
			for &pos in c_.buffer.pos[:min(c_.buffer.len, len(c_.buffer.pos))] {
				glyph_position_set_attach_type(&pos, ATTACH_TYPE_CURSIVE)
				glyph_position_set_attach_chain(&pos, -1 if direction_is_forward(c_.buffer.direction) else 1)
				// We intentionally don't set Scratch_Flag.Has_Gpos_Attachment,
				// since there needs to be a non-zero attachment for post-positioning to
				// be needed.
			}
		}

		kind := (&subtable_cache.kind.?) or_continue

		if reverse != c_.buffer_is_reversed {
			aat_apply_context_reverse_buffer(&c_)
		}

		switch &format in kind {
		case read_fonts.Kern_Subtable0:
			if plan.requested_kerning {
				apply_simple_kerning(&c_, &format, is_cross_stream, subtable_cache.pair_filter)
			}
		case Kern_State_Table:
			if !apply_state_machine_kerning(&c_, &format, is_cross_stream) {
				buffer_index_failed(c_.buffer)
			}
		case read_fonts.Kern_Subtable2:
			if plan.requested_kerning {
				apply_simple_kerning(&c_, &format, is_cross_stream, nil)
			}
		case read_fonts.Subtable3:
			if plan.requested_kerning {
				apply_simple_kerning(&c_, &format, is_cross_stream, nil)
			}
		}

		if !c_.buffer.successful {
			break
		}
	}
	if c_.buffer_is_reversed {
		aat_apply_context_reverse_buffer(&c_)
	}

	// Cross-stream offsets propagate beyond the matched pairs.
	if seen_cross_stream && .Has_Gpos_Attachment in c_.buffer.scratch_flags {
		buffer_unsafe_to_break(c_.buffer, nil, nil)
	}
	return true
}

// Kerns every pair of adjacent glyphs that `kern_mask` selects, skipping
// marks, by what `subtable` gives for the two glyphs where `pair_filter` (nil
// for none) or, for higher glyph ids, `first_set` and `second_set` allow a
// value. `T` is a type that `simple_kerning` takes.
@(private = "file")
machine_kern :: proc(
	layout: Layout_Data,
	scale: Scale,
	buffer: ^Buffer,
	kern_mask: Mask,
	cross_stream: bool,
	first_set: ^read_fonts.U32_Set,
	second_set: ^read_fonts.U32_Set,
	pair_filter: ^Pair_Filter,
	subtable: ^$T,
) {
	buffer_unsafe_to_concat(buffer, nil, nil)
	ctx := apply_context_make(.Gpos, layout, scale, buffer)
	apply_context_set_lookup_mask(&ctx, kern_mask)
	ctx.lookup_props = u32(LOOKUP_FLAGS_IGNORE_MARKS)
	apply_context_update_matchers(&ctx)

	horizontal := direction_is_horizontal(ctx.buffer.direction)
	i := 0
	iter := skipping_iterator_make(&ctx, false)
	for i < iter.buffer.len {
		if i >= len(iter.buffer.info) || iter.buffer.info[i].mask & kern_mask == 0 {
			i += 1
			continue
		}

		// With IgnoreMarks and no match function, an enabled ordinary glyph
		// is an immediate match. Let the iterator handle all other cases.
		j := i + 1
		next: ^Glyph_Info
		if j < iter.buffer.len && j < len(iter.buffer.info) {
			next = &iter.buffer.info[j]
		}
		if next == nil ||
		   next.mask & kern_mask == 0 ||
		   glyph_info_is_mark(next) ||
		   glyph_info_is_default_ignorable(next) {
			skipping_iterator_reset_fast(&iter, i)

			unsafe_to := 0
			if !skipping_iterator_next(&iter, &unsafe_to) {
				i = unsafe_to
				continue
			}

			j = iter.buf_idx
		}

		if i >= len(iter.buffer.info) || j >= len(iter.buffer.info) {
			i = j
			continue
		}
		left, right := iter.buffer.info[i].glyph_id, iter.buffer.info[j].glyph_id
		kern: i32
		possible: bool
		if pair_filter != nil && (left | right) < 256 {
			possible = pair_filter_may_contain(pair_filter, left, right)
		} else {
			possible = read_fonts.u32_set_contains(first_set, left) && read_fonts.u32_set_contains(second_set, right)
		}
		if possible {
			kern = simple_kerning(subtable, font_types.Glyph_Id(left), font_types.Glyph_Id(right)) or_else 0
		}

		if kern != 0 {
			_ = apply_pair_kerning(iter.buffer.pos[:], i, j, kern, horizontal, cross_stream, scale)
			if cross_stream {
				iter.buffer.scratch_flags |= {.Has_Gpos_Attachment}
			}

			buffer_unsafe_to_break(iter.buffer, i, j + 1)
		}

		i = j
	}
}

// Applies a pair kerning value in font units, splitting it across the two
// glyphs unless it is cross-stream, in which case only the second glyph moves;
// a cross-stream -0x8000 returns that glyph to the baseline. Returns false when
// `i` or `j` is outside `pos`.
@(private)
apply_pair_kerning :: proc(
	pos: []Glyph_Position,
	i: int,
	j: int,
	kern: i32,
	horizontal: bool,
	cross_stream: bool,
	scale: Scale,
) -> (
	ok: bool,
) {
	if cross_stream && kern == -0x8000 {
		if j >= len(pos) {
			return false
		}
		second := &pos[j]
		glyph_position_set_attach_type(second, 0)
		glyph_position_set_attach_chain(second, 0)
		if horizontal {
			second.y_offset = 0
		} else {
			second.x_offset = 0
		}
		return true
	}
	scale := scale
	scaled := scale_scale_x(&scale, kern) if horizontal != cross_stream else scale_scale_y(&scale, kern)
	if cross_stream {
		if j >= len(pos) {
			return false
		}
		second := &pos[j]
		if horizontal {
			second.y_offset = scaled
		} else {
			second.x_offset = scaled
		}
		return true
	}
	kern1 := scaled >> 1
	kern2 := scaled - kern1
	// A positive value moves the glyphs apart. Vertical advances are
	// negative, so there the value is subtracted.
	if i >= len(pos) {
		return false
	}
	first := &pos[i]
	if horizontal {
		first.x_advance = intrinsics.saturating_add(first.x_advance, kern1)
	} else {
		first.y_advance = intrinsics.saturating_sub(first.y_advance, kern1)
	}
	if j >= len(pos) {
		return false
	}
	second := &pos[j]
	if horizontal {
		second.x_advance = intrinsics.saturating_add(second.x_advance, kern2)
		second.x_offset = intrinsics.saturating_add(second.x_offset, kern2)
	} else {
		second.y_advance = intrinsics.saturating_sub(second.y_advance, kern2)
		second.y_offset = intrinsics.saturating_sub(second.y_offset, kern2)
	}
	return true
}

// `T` is a type that `simple_kerning` takes. `pair_filter` is nil for none.
@(private = "file")
apply_simple_kerning :: proc(c_: ^Aat_Apply_Context, subtable: ^$T, is_cross_stream: bool, pair_filter: ^Pair_Filter) {
	machine_kern(
		c_.layout,
		c_.scale,
		c_.buffer,
		c_.plan.kern_mask,
		is_cross_stream,
		c_.first_set,
		c_.second_set,
		pair_filter,
		subtable,
	)
}

// Inserts each glyph whose class is in `classes` into `set`.
@(private = "file")
class_subtable_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Class_Subtable,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	classes: ^read_fonts.U32_Set,
) {
	first_glyph := u32(read_fonts.class_subtable_first_glyph(self))
	class_array := read_fonts.class_subtable_class_array(self)
	for class, i in class_array {
		gid := first_glyph + u32(i)
		if read_fonts.u32_set_contains(classes, u32(class)) {
			read_fonts.u32_set_insert(set, gid)
		}
	}
}

// ---- The state machine ----

// Adds to `glyphs` those that can take the machine out of its start state.
@(private = "file")
collect_initial_glyphs :: proc(machine: ^Kern_State_Table, glyphs: ^read_fonts.U32_Set, num_glyphs: u32) {
	classes := read_fonts.u32_set_empty(context.temp_allocator)

	class_table, class_table_err := read_fonts.state_header_class_table(&machine.header)
	if class_table_err != nil {
		return
	}

	n_classes := read_fonts.state_header_state_size(&machine.header)
	for i in 0 ..< n_classes {
		if entry, err := read_fonts.state_table_entry(machine, START_OF_TEXT, u8(i)); err == nil {
			if entry.new_state == START_OF_TEXT &&
			   !kern_state_entry_is_action_initiable(&entry) &&
			   !kern_state_entry_is_actionable(&entry) {
				continue
			}
			read_fonts.u32_set_insert(&classes, u32(i))
		}
	}

	// And glyphs in those classes.

	if read_fonts.u32_set_contains(&classes, u32(read_fonts.CLASS_DELETED_GLYPH)) {
		read_fonts.u32_set_insert(glyphs, DELETED_GLYPH)
	}

	class_subtable_collect_glyphs_filtered(&class_table, glyphs, num_glyphs, &classes)
}

// A bit for each of the first 64 states: set when the end of the text
// triggers no action in it.
@(private = "file")
collect_start_end_safe_to_break :: proc(machine: ^Kern_State_Table) -> u64 {
	result := u64(0)
	for state in i32(0) ..< 64 {
		entry, err := read_fonts.state_table_entry(machine, state, read_fonts.CLASS_END_OF_TEXT)
		if err != nil || !kern_state_entry_is_actionable(&entry) {
			result |= 1 << uint(state)
		}
	}
	return result
}

// Runs `subtable` over the buffer. Returns false when an index fell outside the
// buffer.
@(private = "file")
apply_state_machine_kerning :: proc(
	c_: ^Aat_Apply_Context,
	subtable: ^Kern_State_Table,
	is_cross_stream: bool,
) -> (
	ok: bool,
) {
	driver: State_Machine_Driver
	state := START_OF_TEXT
	// Condition 3 below, precomputed for the start-of-text state: no
	// end-of-text action can fire if we stop while in the start state.
	start_state_safe_to_break_eot := (c_.start_end_safe_to_break & (1 << uint(START_OF_TEXT))) != 0
	c_.buffer.idx = 0
	drive: for {
		class := read_fonts.CLASS_END_OF_TEXT
		if c_.buffer.idx < c_.buffer.len {
			info := buffer_cur(c_.buffer, 0)
			if info == nil {
				return false
			}
			class = kern_get_class(subtable, glyph_info_as_glyph(info), c_.machine_class_cache)
		}

		entry, err := read_fonts.state_table_entry(subtable, state, class)
		if err != nil {
			break
		}

		next_state := entry.new_state

		// Fast path for when transitioning from start-state to start-state with
		// no action and advancing. Do so as long as the class remains the same.
		// This is common with runs of non-actionable glyphs.
		if state == START_OF_TEXT &&
		   next_state == START_OF_TEXT &&
		   start_state_safe_to_break_eot &&
		   !kern_state_entry_is_actionable(&entry) &&
		   kern_state_entry_has_advance(&entry) {
			old_class := class
			for {
				state_machine_transition(c_, subtable, &entry, is_cross_stream, &driver)
				if c_.buffer.idx >= c_.buffer.len {
					break drive
				}
				buffer_next_glyph(c_.buffer)

				new_class := read_fonts.CLASS_END_OF_TEXT
				if c_.buffer.idx < c_.buffer.len {
					info := buffer_cur(c_.buffer, 0)
					if info == nil {
						return false
					}
					new_class = kern_get_class(subtable, glyph_info_as_glyph(info), c_.machine_class_cache)
				}
				if new_class != old_class {
					break
				}
			}
			if c_.buffer.idx >= c_.buffer.len {
				break drive
			}
			continue drive
		}

		// Conditions under which it's guaranteed safe-to-break before current glyph:
		//
		// 1. There was no action in this transition; and
		//
		// 2. If we break before current glyph, the results will be the same. That
		//    is guaranteed if:
		//
		//    2a. We were already in start-of-text state; or
		//
		//    2b. We are epsilon-transitioning to start-of-text state; or
		//
		//    2c. Starting from start-of-text state seeing current glyph:
		//
		//        2c'. There won't be any actions; and
		//
		//        2c". We would end up in the same state that we were going to end up
		//             in now, including whether epsilon-transitioning.
		//
		//    and
		//
		// 3. If we break before current glyph, there won't be any end-of-text action
		//    after previous glyph.
		//
		// This triples the transitions we need to look up, but is worth returning
		// granular unsafe-to-break results. See eg.:
		//
		//   https://github.com/harfbuzz/harfbuzz/issues/2860

		// Condition 3.
		end_of_text_safe: bool
		if state < 0 {
			end_entry, end_err := read_fonts.state_table_entry(subtable, state, read_fonts.CLASS_END_OF_TEXT)
			end_of_text_safe = end_err != nil || !kern_state_entry_is_actionable(&end_entry)
		} else if state < 64 {
			end_of_text_safe = c_.start_end_safe_to_break & (u64(1) << uint(state)) != 0
		} else {
			end_of_text_safe = safe_to_break_eot_safe_high(&c_.safe_to_break, state)
		}

		is_safe_to_break := !kern_state_entry_is_actionable(&entry) && // 1
			// 2
			(state == START_OF_TEXT ||
					(!kern_state_entry_has_advance(&entry) && next_state == START_OF_TEXT) ||
					// 2c, 2c', 2c"
					safe_to_break_wouldbe_matches(
						&c_.safe_to_break,
						u16(class),
						next_state,
						kern_state_entry_has_advance(&entry),
					)) &&
			// 3
			end_of_text_safe

		if !is_safe_to_break && buffer_backtrack_len(c_.buffer) > 0 && c_.buffer.idx < c_.buffer.len {
			buffer_unsafe_to_break_from_outbuffer(c_.buffer, buffer_backtrack_len(c_.buffer) - 1, c_.buffer.idx + 1)
		}

		state_machine_transition(c_, subtable, &entry, is_cross_stream, &driver)

		state = next_state

		if c_.buffer.idx >= c_.buffer.len {
			break
		}

		if !advance_state_machine(c_.buffer, kern_state_entry_has_advance(&entry)) {
			break
		}
	}
	return true
}

@(private = "file")
state_machine_transition :: #force_inline proc(
	c_: ^Aat_Apply_Context,
	subtable: ^Kern_State_Table,
	entry: ^Kern_State_Entry,
	is_cross_stream: bool,
	driver: ^State_Machine_Driver,
) {
	scale := c_.scale
	use_x_scale := direction_is_horizontal(c_.buffer.direction) != is_cross_stream
	buffer := c_.buffer
	kern_mask := c_.plan.kern_mask

	if kern_state_entry_has_push(entry) {
		if driver.depth < len(driver.stack) {
			driver.stack[driver.depth] = buffer.idx
			driver.depth += 1
		} else {
			driver.depth = 0 // Probably not what CoreText does, but better?
		}
	}

	if !kern_state_entry_has_offset(entry) || driver.depth == 0 {
		return
	}

	value_offset := kern_state_entry_value_offset(entry)
	value, value_err := read_fonts.state_table_read_value(subtable, i16, int(value_offset))
	if value_err != nil {
		driver.depth = 0
		return
	}

	// From Apple 'kern' spec:
	// "Each pops one glyph from the kerning stack and applies the kerning value to it.
	// The end of the list is marked by an odd value...
	last := false
	for !last && driver.depth != 0 {
		driver.depth -= 1
		idx := driver.stack[driver.depth]
		v := i32(value)
		value_offset += 2
		next_value, next_err := read_fonts.state_table_read_value(subtable, i16, int(value_offset))
		value = 0 if next_err != nil else next_value
		if idx >= buffer.len {
			continue
		}

		// "The end of the list is marked by an odd value..."
		last = v & 1 != 0
		v &= ~i32(1)
		scaled_v := scale_scale_x(&scale, v) if use_x_scale else scale_scale_y(&scale, v)

		// Testing shows that CoreText only applies kern (cross-stream or not)
		// if none has been applied by previous subtables. That is, it does
		// NOT seem to accumulate as otherwise implied by specs.

		if idx >= len(buffer.info) || idx >= len(buffer.pos) {
			continue
		}
		pos := &buffer.pos[idx]
		glyph_mask := buffer.info[idx].mask

		if direction_is_horizontal(buffer.direction) {
			if is_cross_stream {
				// The following flag is undocumented in the spec, but described
				// in the 'kern' table example.
				if v == -0x8000 {
					glyph_position_set_attach_type(pos, 0)
					glyph_position_set_attach_chain(pos, 0)
					pos.y_offset = 0
				} else if glyph_position_attach_type(pos) != 0 {
					pos.y_offset = intrinsics.saturating_add(pos.y_offset, scaled_v)
					buffer.scratch_flags |= {.Has_Gpos_Attachment}
				}
			} else if glyph_mask & kern_mask != 0 {
				pos.x_advance = intrinsics.saturating_add(pos.x_advance, scaled_v)
				pos.x_offset = intrinsics.saturating_add(pos.x_offset, scaled_v)
			}
		} else {
			if is_cross_stream {
				// CoreText doesn't do crossStream kerning in vertical. We do.
				if v == -0x8000 {
					glyph_position_set_attach_type(pos, 0)
					glyph_position_set_attach_chain(pos, 0)
					pos.x_offset = 0
				} else if glyph_position_attach_type(pos) != 0 {
					pos.x_offset = intrinsics.saturating_add(pos.x_offset, scaled_v)
					buffer.scratch_flags |= {.Has_Gpos_Attachment}
				}
			} else if glyph_mask & kern_mask != 0 {
				// A positive value moves the glyph away from the one
				// before it. Vertical advances are negative, so the
				// value is subtracted.
				pos.y_advance = intrinsics.saturating_sub(pos.y_advance, scaled_v)
				pos.y_offset = intrinsics.saturating_sub(pos.y_offset, scaled_v)
			}
		}
	}
}

// ---- State entries ----

@(private = "file")
kern_state_entry_is_action_initiable :: #force_inline proc(self: ^Kern_State_Entry) -> bool {
	return self.flags & 0x8000 != 0
}

@(private = "file")
kern_state_entry_is_actionable :: #force_inline proc(self: ^Kern_State_Entry) -> bool {
	return self.flags & 0x3FFF != 0
}

@(private = "file")
kern_state_entry_has_offset :: #force_inline proc(self: ^Kern_State_Entry) -> bool {
	return self.flags & 0x3FFF != 0
}

@(private = "file")
kern_state_entry_value_offset :: #force_inline proc(self: ^Kern_State_Entry) -> u16 {
	return self.flags & 0x3FFF
}

@(private = "file")
kern_state_entry_has_advance :: #force_inline proc(self: ^Kern_State_Entry) -> bool {
	return self.flags & 0x4000 == 0
}

@(private = "file")
kern_state_entry_has_push :: #force_inline proc(self: ^Kern_State_Entry) -> bool {
	return self.flags & 0x8000 != 0
}

// ---- Pair kerning subtables ----

// impl(SimpleKerning)
@(private)
kern_subtable0_simple_kerning :: proc(
	self: ^read_fonts.Kern_Subtable0,
	left, right: font_types.Glyph_Id,
) -> (
	value: i32,
	ok: bool,
) {
	return read_fonts.kern_subtable0_kerning(self, left, right)
}

// impl(SimpleKerning)
@(private)
kern_subtable2_simple_kerning :: proc(
	self: ^read_fonts.Kern_Subtable2,
	left, right: font_types.Glyph_Id,
) -> (
	value: i32,
	ok: bool,
) {
	return read_fonts.kern_subtable2_kerning(self, left, right)
}

// impl(SimpleKerning)
@(private)
kern_subtable2_collect_glyphs :: proc(
	self: ^read_fonts.Kern_Subtable2,
	first_set: ^read_fonts.U32_Set,
	second_set: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	left_classes := &self.left_offset_table
	right_classes := &self.right_offset_table

	first_glyph := u32(read_fonts.subtable2_class_table_first_glyph(left_classes))
	last_glyph :=
		first_glyph + u32(intrinsics.saturating_sub(read_fonts.subtable2_class_table_n_glyphs(left_classes), 1))
	read_fonts.u32_set_insert_range(first_set, first_glyph, last_glyph)

	first_glyph = u32(read_fonts.subtable2_class_table_first_glyph(right_classes))
	last_glyph =
		first_glyph + u32(intrinsics.saturating_sub(read_fonts.subtable2_class_table_n_glyphs(right_classes), 1))
	read_fonts.u32_set_insert_range(second_set, first_glyph, last_glyph)
}

// impl(SimpleKerning)
@(private)
subtable3_simple_kerning :: proc(
	self: ^read_fonts.Subtable3,
	left, right: font_types.Glyph_Id,
) -> (
	value: i32,
	ok: bool,
) {
	return read_fonts.subtable3_kerning(self, left, right)
}

// impl(SimpleKerning)
@(private)
subtable3_collect_glyphs :: proc(
	self: ^read_fonts.Subtable3,
	first_set: ^read_fonts.U32_Set,
	second_set: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	last_glyph := u32(intrinsics.saturating_sub(read_fonts.subtable3_glyph_count(self), 1))
	read_fonts.u32_set_insert_range(first_set, 0, last_glyph)
	read_fonts.u32_set_insert_range(second_set, 0, last_glyph)
}

// ---- The subtable cache ----

@(private = "file")
pair_filter_insert :: proc(self: ^Pair_Filter, left, right: u32) {
	if (left | right) < 256 {
		self[left & 63] |= u64(1) << (right & 63)
	}
}

// Whether the pair of two glyph ids below 256 may have a kerning value.
@(private = "file")
pair_filter_may_contain :: #force_inline proc(self: ^Pair_Filter, left, right: u32) -> bool {
	return self[left & 63] & (u64(1) << (right & 63)) != 0
}

// Returns memory from `allocator`; free it with
// `kern_subtable_cache_destroy`. The safe-to-break data goes to the table's
// `safe_to_break`.
@(private)
kern_subtable_cache_make :: proc(
	subtable: ^read_fonts.Kern_Subtable,
	num_glyphs: u32,
	safe_to_break: ^Safe_To_Break_Accel,
	allocator := context.allocator,
) -> Kern_Subtable_Cache {
	start_end_safe_to_break := u64(0)
	safe_to_break_subtable := safe_to_break_accel_empty_subtable(safe_to_break)
	first_set := read_fonts.u32_set_empty(allocator)
	second_set := read_fonts.u32_set_empty(allocator)
	class_cache: ^Class_Cache
	pair_filter: ^Pair_Filter
	kind: Maybe(read_fonts.Kern_Subtable_Kind)
	if parsed, err := read_fonts.kern_subtable_kind(subtable); err == nil {
		switch &format in parsed {
		case read_fonts.Kern_Subtable0:
			pair_filter = new(Pair_Filter, allocator)
			for pair in read_fonts.kern_subtable0_pairs(&format) {
				left := u32(read_fonts.subtable0_pair_left(pair))
				right := u32(read_fonts.subtable0_pair_right(pair))
				read_fonts.u32_set_insert(&first_set, left)
				read_fonts.u32_set_insert(&second_set, right)
				pair_filter_insert(pair_filter, left, right)
			}
		case Kern_State_Table:
			class_cache = new(Class_Cache, allocator)
			class_cache^ = cache_make(16, 8, 256, u16) // Class_Cache's parameters
			start_end_safe_to_break = collect_start_end_safe_to_break(&format)
			safe_to_break_subtable = safe_to_break_accel_build_legacy(
				safe_to_break,
				&format,
				kern_state_entry_is_actionable,
				kern_state_entry_has_advance,
			)
			collect_initial_glyphs(&format, &first_set, num_glyphs)
		case read_fonts.Kern_Subtable2:
			simple_kerning_collect_glyphs(&format, &first_set, &second_set, num_glyphs)
		case read_fonts.Subtable3:
			simple_kerning_collect_glyphs(&format, &first_set, &second_set, num_glyphs)
		}
		kind = parsed
	}
	return Kern_Subtable_Cache {
		start_end_safe_to_break = start_end_safe_to_break,
		safe_to_break = safe_to_break_subtable,
		first_digest = set_digest(&first_set),
		first_set = first_set,
		second_set = second_set,
		class_cache = class_cache,
		pair_filter = pair_filter,
		subtable = subtable^,
		kind = kind,
	}
}

// The bytes this entry keeps for the life of the font. Its glyph sets
// and safe-to-break data can be far larger than the subtable.
@(private)
kern_subtable_cache_retained_bytes :: proc(self: ^Kern_Subtable_Cache) -> int {
	return(
		size_of(Kern_Subtable_Cache) +
		(size_of(Class_Cache) if self.class_cache != nil else 0) +
		(size_of(Pair_Filter) if self.pair_filter != nil else 0) +
		set_heap_bytes(&self.first_set) +
		set_heap_bytes(&self.second_set) +
		safe_to_break_subtable_accel_bytes(self.safe_to_break) \
	)
}
