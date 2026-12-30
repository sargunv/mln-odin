package mln_third_party_harfrust

// Applying `kerx` tables: pair kerning (formats 0, 2 and 6), the
// state-machine driver of formats 1 and 4, and the subtable caches. The types
// are in aat_kerx.odin.
//
// The kerning procs are generic over the subtable's type and reach what differs
// through proc groups, which derive_gen writes from the `// impl(..)` markers:
// `simple_kerning`, `simple_kerning_*` and `state_table_driver_transition`.

import "base:intrinsics"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The payload is the entry's action index.
@(private = "file")
Kerx_State_Entry :: read_fonts.State_Entry(font_types.Big_Endian(u16))

@(private)
Kerx_State_Table :: read_fonts.Extended_State_Table(font_types.Big_Endian(u16))

// Applies the font's `kerx` table to the context's buffer. Returns false when
// the font has no table.
@(private)
kerx_apply :: proc(c_: ^Aat_Apply_Context) -> (ok: bool) {
	buffer_unsafe_to_concat(c_.buffer, nil, nil)

	aat_apply_context_setup_buffer_glyph_set(c_)

	cache := aat_data_kerx_cache(c_.layout.aat)
	if cache == nil {
		return false
	}
	aat_apply_context_setup_buffer_digest(c_, len(cache.subtables))
	safe_to_break := &cache.safe_to_break

	seen_cross_stream := false
	for &subtable_cache in cache.subtables {
		subtable := &subtable_cache.subtable

		if direction_is_horizontal(c_.buffer.direction) != read_fonts.kerx_subtable_is_horizontal(subtable) {
			continue
		}

		// Only simple, in-stream kerning may run alongside GPOS.
		if c_.plan.apply_gpos {
			if read_fonts.kerx_subtable_is_cross_stream(subtable) {
				continue
			}
			if kind, readable := subtable_cache.kind.?; readable {
				#partial switch _ in kind {
				case read_fonts.Subtable1, read_fonts.Subtable4:
					continue
				}
			}
		}

		c_.first_set = &subtable_cache.first_set
		c_.first_digest = subtable_cache.first_digest
		c_.second_set = &subtable_cache.second_set
		c_.second_set_gates = subtable_cache.second_set_gates
		c_.machine_class_cache = subtable_cache.class_cache
		c_.start_end_safe_to_break = subtable_cache.start_end_safe_to_break
		c_.safe_to_break = safe_to_break_accel_subtable(safe_to_break, subtable_cache.safe_to_break) or_return

		if !aat_apply_context_buffer_intersects_machine(c_) || !aat_apply_context_buffer_intersects_second(c_) {
			continue
		}

		reverse := read_fonts.kerx_subtable_process_direction(subtable) != direction_is_backward(c_.buffer.direction)

		if !seen_cross_stream && read_fonts.kerx_subtable_is_cross_stream(subtable) {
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
			aat_apply_context_reverse_buffer(c_)
		}

		switch &format in kind {
		case read_fonts.Kerx_Subtable0:
			if c_.plan.requested_kerning {
				apply_simple_kerning(c_, subtable, &format)
			}
		case read_fonts.Subtable1:
			driver: Driver1
			if !apply_state_machine_kerning(c_, subtable, &format, &format.state_table, &driver) {
				buffer_index_failed(c_.buffer)
			}
		case read_fonts.Kerx_Subtable2:
			if c_.plan.requested_kerning {
				apply_simple_kerning(c_, subtable, &format)
			}
		case read_fonts.Subtable4:
			driver := Driver4 {
				ankr_table = c_.layout.aat.tables.ankr,
			}
			if !apply_state_machine_kerning(c_, subtable, &format, &format.state_table, &driver) {
				buffer_index_failed(c_.buffer)
			}
		case read_fonts.Subtable6:
			if c_.plan.requested_kerning {
				apply_simple_kerning(c_, subtable, &format)
			}
		}

		if !c_.buffer.successful {
			break
		}
	}

	if c_.buffer_is_reversed {
		aat_apply_context_reverse_buffer(c_)
	}

	// Cross-stream offsets propagate beyond the matched pairs.
	if seen_cross_stream && .Has_Gpos_Attachment in c_.buffer.scratch_flags {
		buffer_unsafe_to_break(c_.buffer, nil, nil)
	}

	return true
}

// ---- Pair kerning ----

// HarfBuzz supports kerx tuple kerning "without the variation part": values
// are offsets to an array of tupleCount FWORDs, of which it applies the first.
@(private = "file")
resolve_tuple_kerning :: proc(value: i32, tuple_count: u32, data: read_fonts.Font_Data) -> (kerning: i32, ok: bool) {
	if tuple_count == 0 {
		return value, true
	}

	if value < 0 {
		return 0, false
	}
	first, err := read_fonts.font_data_read_at(data, i16, int(value))
	return i32(first), err == nil
}

// impl(SimpleKerning)
@(private)
kerx_subtable0_simple_kerning :: proc(
	self: ^read_fonts.Kerx_Subtable0,
	left, right: font_types.Glyph_Id,
) -> (
	value: i32,
	ok: bool,
) {
	return read_fonts.kerx_subtable0_kerning(self, left, right)
}

// impl(SimpleKerning)
@(private)
kerx_subtable0_resolve_tuple_kerning :: proc(
	self: ^read_fonts.Kerx_Subtable0,
	value: i32,
	tuple_count: u32,
) -> (
	kerning: i32,
	ok: bool,
) {
	return resolve_tuple_kerning(value, tuple_count, read_fonts.kerx_subtable0_offset_data(self))
}

// impl(SimpleKerning)
@(private)
kerx_subtable0_collect_glyphs :: proc(
	self: ^read_fonts.Kerx_Subtable0,
	first_set: ^read_fonts.U32_Set,
	second_set: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	for pair in read_fonts.kerx_subtable0_pairs(self) {
		read_fonts.u32_set_insert(first_set, u32(read_fonts.subtable0_pair_left(pair)))
		read_fonts.u32_set_insert(second_set, u32(read_fonts.subtable0_pair_right(pair)))
	}
}

// impl(SimpleKerning)
@(private)
kerx_subtable2_simple_kerning :: proc(
	self: ^read_fonts.Kerx_Subtable2,
	left, right: font_types.Glyph_Id,
) -> (
	value: i32,
	ok: bool,
) {
	return read_fonts.kerx_subtable2_kerning(self, left, right)
}

// impl(SimpleKerning)
@(private)
kerx_subtable2_resolve_tuple_kerning :: proc(
	self: ^read_fonts.Kerx_Subtable2,
	value: i32,
	tuple_count: u32,
) -> (
	kerning: i32,
	ok: bool,
) {
	return resolve_tuple_kerning(value, tuple_count, self.data)
}

// impl(SimpleKerning)
@(private)
kerx_subtable2_collect_glyphs :: proc(
	self: ^read_fonts.Kerx_Subtable2,
	first_set: ^read_fonts.U32_Set,
	second_set: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	typed_lookup_collect_glyphs(&self.left_offset_table, first_set, num_glyphs)
	typed_lookup_collect_glyphs(&self.right_offset_table, second_set, num_glyphs)
}

// impl(SimpleKerning)
@(private)
subtable6_simple_kerning :: proc(
	self: ^read_fonts.Subtable6,
	left, right: font_types.Glyph_Id,
) -> (
	value: i32,
	ok: bool,
) {
	return read_fonts.subtable6_kerning(self, left, right)
}

// `value` as it is: this subtable's `simple_kerning` has resolved the tuple.
// impl(SimpleKerning)
@(private)
subtable6_resolve_tuple_kerning :: proc(
	self: ^read_fonts.Subtable6,
	value: i32,
	tuple_count: u32,
) -> (
	kerning: i32,
	ok: bool,
) {
	return value, true
}

// impl(SimpleKerning)
@(private)
subtable6_collect_glyphs :: proc(
	self: ^read_fonts.Subtable6,
	first_set: ^read_fonts.U32_Set,
	second_set: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	switch &values in self {
	case read_fonts.Subtable6_Short_Values:
		typed_lookup_collect_glyphs(&values.rows, first_set, num_glyphs)
		typed_lookup_collect_glyphs(&values.columns, second_set, num_glyphs)
	case read_fonts.Subtable6_Long_Values:
		typed_lookup_collect_glyphs(&values.rows, first_set, num_glyphs)
		typed_lookup_collect_glyphs(&values.columns, second_set, num_glyphs)
	}
}

// `kind` is `subtable`'s parsed data, of a type that `simple_kerning` takes.
@(private = "file")
apply_simple_kerning :: proc(c_: ^Aat_Apply_Context, subtable: ^read_fonts.Kerx_Subtable, kind: ^$T) {
	ctx := apply_context_make(.Gpos, c_.layout, c_.scale, c_.buffer)
	apply_context_set_lookup_mask(&ctx, c_.plan.kern_mask)
	ctx.lookup_props = u32(LOOKUP_FLAGS_IGNORE_MARKS)
	apply_context_update_matchers(&ctx)

	horizontal := direction_is_horizontal(ctx.buffer.direction)
	cross_stream := read_fonts.kerx_subtable_is_cross_stream(subtable)

	first_set := c_.first_set
	second_set := c_.second_set

	i := 0
	iter := skipping_iterator_make(&ctx, false)
	for i < iter.buffer.len {
		if i >= len(iter.buffer.info) || iter.buffer.info[i].mask & c_.plan.kern_mask == 0 {
			i += 1
			continue
		}

		skipping_iterator_reset_fast(&iter, i)

		unsafe_to := 0
		if !skipping_iterator_next(&iter, &unsafe_to) {
			buffer_unsafe_to_concat(iter.buffer, i, unsafe_to)
			i += 1
			continue
		}

		j := iter.buf_idx

		if i >= len(iter.buffer.info) || j >= len(iter.buffer.info) {
			i = j
			continue
		}
		a := glyph_info_as_glyph(&iter.buffer.info[i])
		b := glyph_info_as_glyph(&iter.buffer.info[j])
		kern := i32(0)
		if read_fonts.u32_set_contains(first_set, u32(a)) && read_fonts.u32_set_contains(second_set, u32(b)) {
			if value, ok := simple_kerning(kind, a, b); ok {
				tuple_count := read_fonts.kerx_subtable_tuple_count(subtable)
				kern = simple_kerning_resolve_tuple_kerning(kind, value, tuple_count) or_else 0
			}
		}

		if kern != 0 {
			_ = apply_pair_kerning(iter.buffer.pos[:], i, j, kern, horizontal, cross_stream, c_.scale)
			if cross_stream {
				iter.buffer.scratch_flags |= {.Has_Gpos_Attachment}
			}

			buffer_unsafe_to_break(iter.buffer, i, j + 1)
		}

		i = j
	}
}

// ---- State entries ----

@(private = "file")
kerx_state_entry_action_index :: #force_inline proc(self: ^Kerx_State_Entry) -> u16 {
	return font_types.big_endian_get(self.payload)
}

@(private = "file")
kerx_state_entry_is_action_initiable :: #force_inline proc(self: ^Kerx_State_Entry) -> bool {
	return self.flags & 0x8000 != 0
}

@(private = "file")
kerx_state_entry_is_actionable :: #force_inline proc(self: ^Kerx_State_Entry) -> bool {
	return kerx_state_entry_action_index(self) != 0xFFFF
}

@(private = "file")
kerx_state_entry_has_advance :: #force_inline proc(self: ^Kerx_State_Entry) -> bool {
	return self.flags & 0x4000 == 0
}

@(private = "file")
kerx_state_entry_has_push :: #force_inline proc(self: ^Kerx_State_Entry) -> bool {
	return self.flags & 0x8000 != 0
}

@(private = "file")
kerx_state_entry_has_mark :: #force_inline proc(self: ^Kerx_State_Entry) -> bool {
	return self.flags & 0x8000 != 0
}

// ---- The state-machine driver ----

// Adds to `glyphs` those that can take the machine out of its start state.
// `data` starts with the machine.
@(private)
kerx_collect_initial_glyphs :: proc(
	machine: ^Kerx_State_Table,
	data: []u8,
	glyphs: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	classes := read_fonts.u32_set_empty(context.temp_allocator)

	// Classes are u16 values, so columns past 0x10000 are unreachable.
	for i in 0 ..< extended_class_count(machine.n_classes, data) {
		if entry, err := read_fonts.extended_state_table_entry(machine, START_OF_TEXT, u16(i)); err == nil {
			if entry.new_state == START_OF_TEXT &&
			   !kerx_state_entry_is_action_initiable(&entry) &&
			   !kerx_state_entry_is_actionable(&entry) {
				continue
			}
			read_fonts.u32_set_insert(&classes, u32(i))
		}
	}

	// And glyphs in those classes.

	if read_fonts.u32_set_contains(&classes, u32(read_fonts.CLASS_DELETED_GLYPH)) {
		read_fonts.u32_set_insert(glyphs, DELETED_GLYPH)
	}

	typed_lookup_collect_glyphs_filtered(&machine.class_table, glyphs, num_glyphs, class_in_set, &classes)
}

// A bit for each of the first 64 states: set when the end of the text
// triggers no action in it.
@(private = "file")
collect_start_end_safe_to_break :: proc(machine: ^Kerx_State_Table) -> u64 {
	result := u64(0)
	for state in i32(0) ..< 64 {
		entry, err := read_fonts.extended_state_table_entry(machine, state, u16(read_fonts.CLASS_END_OF_TEXT))
		if err != nil || !kerx_state_entry_is_actionable(&entry) {
			result |= 1 << uint(state)
		}
	}
	return result
}

// Runs `state_table` over the buffer, `driver` acting on each transition.
// `kind` is `subtable`'s parsed data. Returns false when an index fell outside
// the buffer.
@(private = "file")
apply_state_machine_kerning :: proc(
	c_: ^Aat_Apply_Context,
	subtable: ^read_fonts.Kerx_Subtable,
	kind: ^$T,
	state_table: ^Kerx_State_Table,
	driver: ^$D,
) -> (
	ok: bool,
) {
	state := START_OF_TEXT
	// Condition 3 below, precomputed for the start-of-text state: no
	// end-of-text action can fire if we stop while in the start state.
	start_state_safe_to_break_eot := (c_.start_end_safe_to_break & (1 << uint(START_OF_TEXT))) != 0
	c_.buffer.idx = 0
	drive: for {
		class := u16(read_fonts.CLASS_END_OF_TEXT)
		if c_.buffer.idx < c_.buffer.len {
			info := buffer_cur(c_.buffer, 0)
			if info == nil {
				return false
			}
			class = get_class(state_table, glyph_info_as_glyph(info), c_.machine_class_cache)
		}

		entry, err := read_fonts.extended_state_table_entry(state_table, state, class)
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
		   !kerx_state_entry_is_actionable(&entry) &&
		   kerx_state_entry_has_advance(&entry) {
			old_class := class
			for {
				_ = state_table_driver_transition(
					driver,
					kind,
					&entry,
					read_fonts.kerx_subtable_is_cross_stream(subtable),
					read_fonts.kerx_subtable_tuple_count(subtable),
					c_,
				)
				if c_.buffer.idx >= c_.buffer.len {
					break drive
				}
				buffer_next_glyph(c_.buffer)

				new_class := u16(read_fonts.CLASS_END_OF_TEXT)
				if c_.buffer.idx < c_.buffer.len {
					info := buffer_cur(c_.buffer, 0)
					if info == nil {
						return false
					}
					new_class = get_class(state_table, glyph_info_as_glyph(info), c_.machine_class_cache)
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

		is_safe_to_break := !kerx_state_entry_is_actionable(&entry) && // 1
			// 2
			(state == START_OF_TEXT ||
					(!kerx_state_entry_has_advance(&entry) && next_state == START_OF_TEXT) ||
					// 2c, 2c', 2c"
					safe_to_break_wouldbe_matches(
						&c_.safe_to_break,
						class,
						next_state,
						kerx_state_entry_has_advance(&entry),
					)) &&
			// 3
			((c_.start_end_safe_to_break & (u64(1) << uint(state))) != 0 if state < 64 else safe_to_break_eot_safe_high(&c_.safe_to_break, state))

		if !is_safe_to_break && buffer_backtrack_len(c_.buffer) > 0 && c_.buffer.idx < c_.buffer.len {
			buffer_unsafe_to_break_from_outbuffer(c_.buffer, buffer_backtrack_len(c_.buffer) - 1, c_.buffer.idx + 1)
		}

		_ = state_table_driver_transition(
			driver,
			kind,
			&entry,
			read_fonts.kerx_subtable_is_cross_stream(subtable),
			read_fonts.kerx_subtable_tuple_count(subtable),
			c_,
		)

		state = next_state

		if c_.buffer.idx >= c_.buffer.len || !c_.buffer.successful {
			break
		}

		if !advance_state_machine(c_.buffer, kerx_state_entry_has_advance(&entry)) {
			break
		}
	}
	return true
}

// ---- The drivers of formats 1 and 4 ----

// Applies the action list of `entry` to the glyphs pushed last. Returns false
// when an index fell outside the values or the buffer is out of operations.
@(private = "file")
driver1_perform_action :: #force_no_inline proc(
	self: ^Driver1,
	aat: ^read_fonts.Subtable1,
	entry: ^read_fonts.State_Entry(font_types.Big_Endian(u16)),
	has_cross_stream: bool,
	tuple_count: u32,
	c_: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	tuple_count := int(max(tuple_count, 1))
	action_index := int(kerx_state_entry_action_index(entry))

	// Contrary to the kerx spec's destructive pops, CoreText retains an
	// eight-slot circular history and walks it anew for each action list.
	cursor := self.stack_pos
	use_x_scale := direction_is_horizontal(c_.buffer.direction) != has_cross_stream
	for {
		if c_.buffer.max_ops <= 0 {
			c_.buffer.successful = false
			return false
		}
		c_.buffer.max_ops -= 1
		if action_index >= len(aat.values) {
			return false
		}
		v := i32(font_types.big_endian_get(aat.values[action_index]))
		// kerx ends a list with a single 0xFFFF, without popping a glyph.
		if v == -1 {
			break
		}
		if action_index + tuple_count - 1 >= len(aat.values) {
			return false
		}
		cursor = (cursor + len(self.stack) - 1) % len(self.stack)
		idx := self.stack[cursor]
		action_index += tuple_count
		if idx >= c_.buffer.len {
			continue
		}
		buffer_unsafe_to_break(c_.buffer, idx, c_.buffer.idx + 1)

		scaled_v := aat_apply_context_scale_x(c_, v) if use_x_scale else aat_apply_context_scale_y(c_, v)
		// Testing shows that CoreText only applies kern (cross-stream or not)
		// if none has been applied by previous subtables. That is, it does
		// NOT seem to accumulate as otherwise implied by specs.

		if idx >= len(c_.buffer.info) || idx >= len(c_.buffer.pos) {
			continue
		}
		pos := &c_.buffer.pos[idx]
		glyph_mask := c_.buffer.info[idx].mask

		if direction_is_horizontal(c_.buffer.direction) {
			if has_cross_stream {
				// The following flag is undocumented in the spec, but described
				// in the 'kern' table example.
				if v == -0x8000 {
					glyph_position_set_attach_type(pos, 0)
					glyph_position_set_attach_chain(pos, 0)
					pos.y_offset = 0
				} else if glyph_position_attach_type(pos) != 0 {
					pos.y_offset = intrinsics.saturating_add(pos.y_offset, scaled_v)
					c_.buffer.scratch_flags |= {.Has_Gpos_Attachment}
				}
			} else if glyph_mask & c_.plan.kern_mask != 0 {
				pos.x_advance = intrinsics.saturating_add(pos.x_advance, scaled_v)
				pos.x_offset = intrinsics.saturating_add(pos.x_offset, scaled_v)
			}
		} else {
			if has_cross_stream {
				// CoreText doesn't do crossStream kerning in vertical. We do.
				if v == -0x8000 {
					glyph_position_set_attach_type(pos, 0)
					glyph_position_set_attach_chain(pos, 0)
					pos.x_offset = 0
				} else if glyph_position_attach_type(pos) != 0 {
					pos.x_offset = intrinsics.saturating_add(pos.x_offset, scaled_v)
					c_.buffer.scratch_flags |= {.Has_Gpos_Attachment}
				}
			} else if glyph_mask & c_.plan.kern_mask != 0 {
				// A positive value moves the glyph away from the one
				// before it. Vertical advances are negative, so the
				// value is subtracted.
				pos.y_advance = intrinsics.saturating_sub(pos.y_advance, scaled_v)
				pos.y_offset = intrinsics.saturating_sub(pos.y_offset, scaled_v)
			}
		}
	}
	return true
}

// impl(StateTableDriver)
@(private)
driver1_transition :: #force_inline proc(
	self: ^Driver1,
	aat: ^read_fonts.Subtable1,
	entry: ^read_fonts.State_Entry(font_types.Big_Endian(u16)),
	has_cross_stream: bool,
	tuple_count: u32,
	c_: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	// CoreText ignores the kerx Reset flag.
	if kerx_state_entry_has_push(entry) {
		self.stack[self.stack_pos] = c_.buffer.idx
		self.stack_pos = (self.stack_pos + 1) % len(self.stack)
		self.depth = min(self.depth + 1, len(self.stack))
	}

	if kerx_state_entry_is_actionable(entry) && self.depth != 0 {
		return driver1_perform_action(self, aat, entry, has_cross_stream, tuple_count, c_)
	}
	return true
}

// Attaches the current glyph to the marked one. Returns false when an index
// fell outside the actions or the buffer.
@(private = "file")
driver4_perform_action :: #force_no_inline proc(
	self: ^Driver4,
	aat: ^read_fonts.Subtable4,
	entry: ^read_fonts.State_Entry(font_types.Big_Endian(u16)),
	c_: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	distance := self.mark - c_.buffer.idx
	if c_.buffer_is_reversed {
		distance = -distance
	}
	// A distance that doesn't fit the chain field leaves the glyph
	// unattached, as in GPOS.
	attach_chain, fits := support.try_int_cast(i16, distance)
	if !fits {
		pos := buffer_cur_pos(c_.buffer)
		if pos == nil {
			return false
		}
		glyph_position_set_attach_chain(pos, 0)
		return true
	}
	switch actions in aat.actions {
	case read_fonts.Subtable4_Actions_Control_Points:
		return true
	case read_fonts.Subtable4_Actions_Anchor_Points:
		ankr_table := (&self.ankr_table.?) or_break
		// The anchor point `index` of `glyph`, or `{0, 0}` without one.
		anchor_point :: proc(ankr_table: ^read_fonts.Ankr, glyph: font_types.Glyph_Id, index: int) -> [2]i16 {
			points, err := read_fonts.ankr_anchor_points(ankr_table, glyph)
			if err != nil || index >= len(points) {
				return {}
			}
			point := points[index]
			return {read_fonts.ankr_anchor_point_x(point), read_fonts.ankr_anchor_point_y(point)}
		}

		action_idx := int(kerx_state_entry_action_index(entry)) * 2
		if action_idx + 1 >= len(actions) {
			return false
		}
		mark_action_idx := int(font_types.big_endian_get(actions[action_idx]))
		curr_action_idx := int(font_types.big_endian_get(actions[action_idx + 1]))
		mark_anchor: [2]i16
		if self.mark < len(c_.buffer.info) {
			mark_glyph := glyph_info_as_glyph(&c_.buffer.info[self.mark])
			mark_anchor = anchor_point(ankr_table, mark_glyph, mark_action_idx)
		}

		curr := buffer_cur(c_.buffer, 0)
		if curr == nil {
			return false
		}
		curr_anchor := anchor_point(ankr_table, glyph_info_as_glyph(curr), curr_action_idx)

		x_offset := intrinsics.saturating_sub(
			aat_apply_context_scale_x(c_, i32(mark_anchor[0])),
			aat_apply_context_scale_x(c_, i32(curr_anchor[0])),
		)
		y_offset := intrinsics.saturating_sub(
			aat_apply_context_scale_y(c_, i32(mark_anchor[1])),
			aat_apply_context_scale_y(c_, i32(curr_anchor[1])),
		)
		pos := buffer_cur_pos(c_.buffer)
		if pos == nil {
			return false
		}
		pos.x_offset = x_offset
		pos.y_offset = y_offset
	case []font_types.Big_Endian(i16):
		action_idx := int(kerx_state_entry_action_index(entry)) * 4
		if action_idx + 3 >= len(actions) {
			return false
		}
		mark_x := i32(font_types.big_endian_get(actions[action_idx]))
		mark_y := i32(font_types.big_endian_get(actions[action_idx + 1]))
		curr_x := i32(font_types.big_endian_get(actions[action_idx + 2]))
		curr_y := i32(font_types.big_endian_get(actions[action_idx + 3]))
		x_offset := intrinsics.saturating_sub(
			aat_apply_context_scale_x(c_, mark_x),
			aat_apply_context_scale_x(c_, curr_x),
		)
		y_offset := intrinsics.saturating_sub(
			aat_apply_context_scale_y(c_, mark_y),
			aat_apply_context_scale_y(c_, curr_y),
		)
		pos := buffer_cur_pos(c_.buffer)
		if pos == nil {
			return false
		}
		pos.x_offset = x_offset
		pos.y_offset = y_offset
	}
	base_offset := cross_offset(c_.buffer, self.mark, c_.buffer_is_reversed) or_return
	pos := buffer_cur_pos(c_.buffer)
	if pos == nil {
		return false
	}
	if direction_is_horizontal(c_.buffer.direction) {
		pos.y_offset = intrinsics.saturating_add(pos.y_offset, base_offset)
	} else {
		pos.x_offset = intrinsics.saturating_add(pos.x_offset, base_offset)
	}
	glyph_position_set_attach_type(pos, ATTACH_TYPE_MARK)
	glyph_position_set_attach_chain(pos, attach_chain)
	c_.buffer.scratch_flags |= {.Has_Gpos_Attachment}
	return true
}

// impl(StateTableDriver)
@(private)
driver4_transition :: #force_inline proc(
	self: ^Driver4,
	aat: ^read_fonts.Subtable4,
	entry: ^read_fonts.State_Entry(font_types.Big_Endian(u16)),
	has_cross_stream: bool,
	tuple_count: u32,
	c_: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	if self.mark_set && kerx_state_entry_is_actionable(entry) && c_.buffer.idx < c_.buffer.len {
		driver4_perform_action(self, aat, entry, c_) or_return
	}

	if kerx_state_entry_has_mark(entry) {
		self.mark_set = true
		self.mark = c_.buffer.idx
	}

	return true
}

// ---- The subtable cache ----

// Returns memory from `allocator`; free it with
// `kerx_subtable_cache_destroy`. The safe-to-break data goes to the table's
// `safe_to_break`.
@(private)
kerx_subtable_cache_make :: proc(
	subtable: ^read_fonts.Kerx_Subtable,
	num_glyphs: u32,
	safe_to_break: ^Safe_To_Break_Accel,
	allocator := context.allocator,
) -> Kerx_Subtable_Cache {
	start_end_safe_to_break := u64(0)
	safe_to_break_subtable := safe_to_break_accel_empty_subtable(safe_to_break)
	first_set := read_fonts.u32_set_empty(allocator)
	second_set := read_fonts.u32_set_empty(allocator)
	second_set_gates := false
	kind: Maybe(read_fonts.Kerx_Subtable_Kind)
	if parsed, err := read_fonts.kerx_subtable_kind(subtable); err == nil {
		switch &format in parsed {
		case read_fonts.Kerx_Subtable0:
			simple_kerning_collect_glyphs(&format, &first_set, &second_set, num_glyphs)
		case read_fonts.Subtable1:
			if glyphs, ok := collect_second_glyphs(
				&format.state_table,
				num_glyphs,
				kerx_state_entry_is_actionable,
				allocator,
			); ok {
				read_fonts.u32_set_destroy(&second_set)
				second_set = glyphs
				second_set_gates = true
			}
			start_end_safe_to_break = collect_start_end_safe_to_break(&format.state_table)
			safe_to_break_subtable = safe_to_break_accel_build_extended(
				safe_to_break,
				&format.state_table,
				read_fonts.kerx_subtable_data(subtable),
				kerx_state_entry_is_actionable,
				kerx_state_entry_has_advance,
			)
			kerx_collect_initial_glyphs(
				&format.state_table,
				read_fonts.kerx_subtable_data(subtable),
				&first_set,
				num_glyphs,
			)
		case read_fonts.Kerx_Subtable2:
			simple_kerning_collect_glyphs(&format, &first_set, &second_set, num_glyphs)
		case read_fonts.Subtable4:
			if glyphs, ok := collect_second_glyphs(
				&format.state_table,
				num_glyphs,
				kerx_state_entry_is_actionable,
				allocator,
			); ok {
				read_fonts.u32_set_destroy(&second_set)
				second_set = glyphs
				second_set_gates = true
			}
			start_end_safe_to_break = collect_start_end_safe_to_break(&format.state_table)
			safe_to_break_subtable = safe_to_break_accel_build_extended(
				safe_to_break,
				&format.state_table,
				read_fonts.kerx_subtable_data(subtable),
				kerx_state_entry_is_actionable,
				kerx_state_entry_has_advance,
			)
			kerx_collect_initial_glyphs(
				&format.state_table,
				read_fonts.kerx_subtable_data(subtable),
				&first_set,
				num_glyphs,
			)
		case read_fonts.Subtable6:
			simple_kerning_collect_glyphs(&format, &first_set, &second_set, num_glyphs)
		}
		kind = parsed
	}
	class_cache := new(Class_Cache, allocator)
	class_cache^ = cache_make(16, 8, 256, u16) // Class_Cache's parameters
	return Kerx_Subtable_Cache {
		start_end_safe_to_break = start_end_safe_to_break,
		safe_to_break = safe_to_break_subtable,
		first_digest = set_digest(&first_set),
		first_set = first_set,
		second_set = second_set,
		second_set_gates = second_set_gates,
		class_cache = class_cache,
		subtable = subtable^,
		kind = kind,
	}
}

// The bytes this entry keeps for the life of the font. Its glyph sets
// and safe-to-break data can be far larger than the subtable.
@(private)
kerx_subtable_cache_retained_bytes :: proc(self: ^Kerx_Subtable_Cache) -> int {
	return(
		size_of(Kerx_Subtable_Cache) +
		size_of(Class_Cache) +
		set_heap_bytes(&self.first_set) +
		set_heap_bytes(&self.second_set) +
		safe_to_break_subtable_accel_bytes(self.safe_to_break) \
	)
}
