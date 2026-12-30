package mln_third_party_harfrust

// What the AAT tables' drivers share: the apply context, the safe-to-break
// data of state machines, and the glyphs a lookup covers. The types and
// constants are in aat_common.odin.

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Moves past the current glyph if `advance`; a transition that stays on it
// spends one operation. Returns false when the machine must stop.
@(private)
advance_state_machine :: #force_inline proc(buffer: ^Buffer, advance: bool) -> bool {
	if advance {
		buffer_next_glyph(buffer)
		return buffer.successful
	}
	return buffer_charge_ops(buffer, 1)
}

// The class of a glyph, through `cache`; out of bounds when the machine's
// class table can't be read.
@(private)
get_class :: proc(
	machine: ^read_fonts.Extended_State_Table($T),
	glyph_id: font_types.Glyph_Id,
	cache: ^Class_Cache,
) -> u16 {
	if class, ok := cache_get(cache, u32(glyph_id)); ok {
		return u16(class)
	}
	class, err := read_fonts.extended_state_table_class(machine, glyph_id)
	if err != nil {
		class = u16(read_fonts.CLASS_OUT_OF_BOUNDS)
	}
	cache_set(cache, u32(glyph_id), u32(class))
	return class
}

// ---- The apply context ----

// A context for one table application, which borrows `plan`, `layout` and
// `buffer`.
@(private)
aat_apply_context_make :: proc(
	plan: ^Shape_Plan,
	layout: Layout_Data,
	scale: Scale,
	buffer: ^Buffer,
) -> Aat_Apply_Context {
	return Aat_Apply_Context {
		plan = plan,
		layout = layout,
		scale = scale,
		buffer = buffer,
		has_glyph_classes = ot_data_has_glyph_classes(layout.ot),
		first_digest = SET_DIGEST_FULL,
	}
}

@(private)
aat_apply_context_scale_x :: #force_inline proc(self: ^Aat_Apply_Context, value: i32) -> i32 {
	return scale_scale_x(&self.scale, value)
}

@(private)
aat_apply_context_scale_y :: #force_inline proc(self: ^Aat_Apply_Context, value: i32) -> i32 {
	return scale_scale_y(&self.scale, value)
}

@(private)
aat_apply_context_reverse_buffer :: proc(self: ^Aat_Apply_Context) {
	buffer_reverse(self.buffer)
	self.buffer_is_reversed = !self.buffer_is_reversed
}

@(private)
aat_apply_context_setup_buffer_glyph_set :: proc(self: ^Aat_Apply_Context) {
	self.using_buffer_glyph_set = self.buffer.len >= 4

	if self.using_buffer_glyph_set {
		buffer_update_glyph_set(self.buffer)
	}
}

// Prepares the digest that rules out subtables cheaply, if a table has
// enough subtables to repay building it.
@(private)
aat_apply_context_setup_buffer_digest :: proc(self: ^Aat_Apply_Context, subtable_count: int) {
	self.using_buffer_digest = subtable_count >= MIN_DIGESTED_SUBTABLES
	if self.using_buffer_digest {
		buffer_update_digest(self.buffer)
	}
}

// Whether a glyph of the buffer is in `first_set`; true without a set.
@(private)
aat_apply_context_buffer_intersects_machine :: proc(self: ^Aat_Apply_Context) -> bool {
	first_set := self.first_set
	if first_set == nil {
		return true
	}
	if self.using_buffer_digest && !set_digest_may_intersect(&self.buffer.digest, &self.first_digest) {
		return false
	}
	if self.using_buffer_glyph_set {
		return read_fonts.u32_set_intersects_set(&self.buffer.glyph_set, first_set)
	}
	return buffer_has_glyph_of(self.buffer, first_set)
}

// A machine can act only when the buffer contains a completer glyph.
// Pair formats keep their finer per-pair check instead.
@(private)
aat_apply_context_buffer_intersects_second :: proc(self: ^Aat_Apply_Context) -> bool {
	if !self.second_set_gates || self.second_set == nil {
		return true
	}
	if self.using_buffer_glyph_set {
		return read_fonts.u32_set_intersects_set(&self.buffer.glyph_set, self.second_set)
	}
	return buffer_has_glyph_of(self.buffer, self.second_set)
}

@(private = "file")
buffer_has_glyph_of :: proc(buffer: ^Buffer, set: ^read_fonts.U32_Set) -> bool {
	for info in buffer_glyph_infos(buffer) {
		if read_fonts.u32_set_contains(set, info.glyph_id) {
			return true
		}
	}
	return false
}

// Appends `glyph` to the output, with the current glyph's metadata (or the
// last output glyph's, at the end of the text). Returns false when there is no
// such glyph.
@(private)
aat_apply_context_output_glyph :: proc(self: ^Aat_Apply_Context, glyph: u32) -> (ok: bool) {
	set_digest_add(&self.buffer.digest, glyph)
	if self.using_buffer_glyph_set {
		read_fonts.u32_set_insert(&self.buffer.glyph_set, glyph)
	}

	// Insertion state machines can emit glyphs during the end-of-text
	// transition, when there is no current input glyph. buffer_output_glyph
	// supports that by copying the previous output glyph's metadata.
	// Apply the AAT metadata to that new output glyph instead of indexing
	// past the end of the input buffer.
	at_end := self.buffer.idx == self.buffer.len
	if at_end {
		out_len := self.buffer.out_len
		buffer_output_glyph(self.buffer, glyph)
		if self.buffer.out_len == out_len {
			return true
		}
	}

	if glyph == DELETED_GLYPH {
		self.buffer.scratch_flags |= {SCRATCH_FLAG_AAT_HAS_DELETED}
		info := buffer_prev(self.buffer) if at_end else buffer_cur(self.buffer, 0)
		if info == nil {
			return false
		}
		glyph_info_set_aat_deleted(info)
	} else if self.has_glyph_classes {
		glyph_props := ot_data_glyph_props(self.layout.ot, font_types.Glyph_Id(glyph))
		info := buffer_prev(self.buffer) if at_end else buffer_cur(self.buffer, 0)
		if info == nil {
			return false
		}
		glyph_info_set_glyph_props(info, glyph_props)
	}
	if !at_end {
		buffer_output_glyph(self.buffer, glyph)
	}
	return true
}

// Replaces the current glyph and moves past it. Returns false when there is no
// current glyph.
@(private)
aat_apply_context_replace_glyph :: proc(self: ^Aat_Apply_Context, glyph: u32) -> (ok: bool) {
	if glyph == DELETED_GLYPH {
		self.buffer.scratch_flags |= {SCRATCH_FLAG_AAT_HAS_DELETED}
		info := buffer_cur(self.buffer, 0)
		if info == nil {
			return false
		}
		glyph_info_set_aat_deleted(info)
	}

	set_digest_add(&self.buffer.digest, glyph)
	if self.using_buffer_glyph_set {
		read_fonts.u32_set_insert(&self.buffer.glyph_set, glyph)
	}
	if self.has_glyph_classes {
		info := buffer_cur(self.buffer, 0)
		if info == nil {
			return false
		}
		glyph_info_set_glyph_props(info, ot_data_glyph_props(self.layout.ot, font_types.Glyph_Id(glyph)))
	}
	buffer_replace_glyph(self.buffer, glyph)
	return true
}

// Replaces the current glyph with `DELETED_GLYPH` and moves past it. Returns
// false when there is no current glyph.
@(private)
aat_apply_context_delete_glyph :: proc(self: ^Aat_Apply_Context) -> (ok: bool) {
	self.buffer.scratch_flags |= {SCRATCH_FLAG_AAT_HAS_DELETED}
	info := buffer_cur(self.buffer, 0)
	if info == nil {
		return false
	}
	glyph_info_set_aat_deleted(info)
	set_digest_add(&self.buffer.digest, DELETED_GLYPH)
	if self.using_buffer_glyph_set {
		read_fonts.u32_set_insert(&self.buffer.glyph_set, DELETED_GLYPH)
	}
	buffer_replace_glyph(self.buffer, DELETED_GLYPH)
	return true
}

// Replaces the input glyph at `i`. Returns false when `i` is outside the
// buffer.
@(private)
aat_apply_context_replace_glyph_inplace :: #force_inline proc(
	self: ^Aat_Apply_Context,
	i: int,
	glyph: u32,
) -> (
	ok: bool,
) {
	if i < 0 || i >= len(self.buffer.info) {
		return false
	}
	info := &self.buffer.info[i]
	info.glyph_id = glyph
	if glyph == DELETED_GLYPH {
		self.buffer.scratch_flags |= {SCRATCH_FLAG_AAT_HAS_DELETED}
		glyph_info_set_aat_deleted(info)
	}
	set_digest_add(&self.buffer.digest, glyph)
	if self.using_buffer_glyph_set {
		read_fonts.u32_set_insert(&self.buffer.glyph_set, glyph)
	}
	if self.has_glyph_classes {
		glyph_info_set_glyph_props(info, ot_data_glyph_props(self.layout.ot, font_types.Glyph_Id(glyph)))
	}
	return true
}

// The heap bytes that `set` keeps: a page of 512 bits with its length and
// page-map entry for every block of 512 glyph ids it has a member in. A
// lookup segment spanning the glyph space fills 128 pages from six bytes
// of font data, so this is charged to the table's preprocessing budget.
@(private)
set_heap_bytes :: proc(set: ^read_fonts.U32_Set) -> int {
	PAGE_BYTES :: 80
	pages := 0
	last_page := -1
	it := read_fonts.u32_set_iter_ranges(set)
	for start, end in read_fonts.u32_set_range_iter_next(&it) {
		first, last := int(start / 512), int(end / 512)
		pages += last - first + int(last_page != first)
		last_page = last
	}
	return pages * PAGE_BYTES
}

// A digest of the glyphs in `set`.
@(private)
set_digest :: proc(set: ^read_fonts.U32_Set) -> Set_Digest {
	digest: Set_Digest
	it := read_fonts.u32_set_iter_ranges(set)
	for start, end in read_fonts.u32_set_range_iter_next(&it) {
		set_digest_add_range(&digest, start, end)
	}
	return digest
}

// ---- Safe to break ----

@(private)
pack_wouldbe :: #force_inline proc(new_state: i32, advance: bool) -> i32 {
	// State indices are resolved from u16 offsets or indices, so shifting
	// preserves their sign and cannot collide with WOULDBE_NONE.
	return (new_state << 1) | i32(advance)
}

// Condition 2c: would starting from the start state on this class
// take a non-actionable transition to the same state, advancing
// the same way?
@(private)
safe_to_break_wouldbe_matches :: #force_inline proc(
	self: ^Safe_To_Break,
	class: u16,
	next_state: i32,
	advance: bool,
) -> bool {
	class := int(class)
	if class >= int(self.n_classes) {
		class = int(read_fonts.CLASS_OUT_OF_BOUNDS)
	}
	return class < len(self.wouldbe) && self.wouldbe[class] == pack_wouldbe(next_state, advance)
}

// Condition 3 for states 64 and up: no end-of-text action can fire
// out of this state.
@(private)
safe_to_break_eot_safe_high :: #force_inline proc(self: ^Safe_To_Break, state: i32) -> bool {
	ix := int(state) - 64
	word := ix / 64
	return word < len(self.eot_tail) && self.eot_tail[word] & (u64(1) << uint(ix % 64)) != 0
}

// Empty data, whose memory will come from `allocator`. Free it with
// `safe_to_break_accel_destroy`.
@(private)
safe_to_break_accel_default :: proc(allocator := context.allocator) -> Safe_To_Break_Accel {
	return Safe_To_Break_Accel{wouldbe = make([dynamic]i32, allocator), eot_tail = make([dynamic]u64, allocator)}
}

// Returns a view of the acceleration data described by a top-level
// subtable cache. Borrowed: valid until more data is added.
@(private)
safe_to_break_accel_subtable :: proc(
	self: ^Safe_To_Break_Accel,
	subtable: Safe_To_Break_Subtable,
) -> (
	view: Safe_To_Break,
	ok: bool,
) {
	wouldbe_start := int(subtable.wouldbe_start)
	wouldbe_end := int(subtable.wouldbe_end)
	eot_tail_start := int(subtable.eot_tail_start)
	eot_tail_end := int(subtable.eot_tail_end)

	if wouldbe_start > wouldbe_end || wouldbe_end > len(self.wouldbe) {
		return {}, false
	}
	if eot_tail_start > eot_tail_end || eot_tail_end > len(self.eot_tail) {
		return {}, false
	}
	return Safe_To_Break {
			n_classes = subtable.wouldbe_end - subtable.wouldbe_start,
			wouldbe = self.wouldbe[wouldbe_start:wouldbe_end],
			eot_tail = self.eot_tail[eot_tail_start:eot_tail_end],
		},
		true
}

// Describes a subtable that does not contain a state machine.
@(private)
safe_to_break_accel_empty_subtable :: proc(self: ^Safe_To_Break_Accel) -> Safe_To_Break_Subtable {
	return Safe_To_Break_Subtable {
		wouldbe_start = u32(len(self.wouldbe)),
		wouldbe_end = u32(len(self.wouldbe)),
		eot_tail_start = u32(len(self.eot_tail)),
		eot_tail_end = u32(len(self.eot_tail)),
	}
}

// Appends the data for an extended state table whose machine
// starts at the beginning of `data`. The predicates mirror the
// subtable kind's notion of actionable/advancing entries.
@(private)
safe_to_break_accel_build_extended :: #force_no_inline proc(
	self: ^Safe_To_Break_Accel,
	machine: ^read_fonts.Extended_State_Table($T),
	data: []u8,
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	can_advance: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
) -> Safe_To_Break_Subtable {
	n_classes := machine.n_classes
	wouldbe_start := len(self.wouldbe)
	eot_tail_start := len(self.eot_tail)

	// Cover the OUT_OF_BOUNDS column the runtime clamp can select
	// even on degenerate machines; extended_state_table_entry applies the
	// same clamp internally, so the aliasing matches.
	// Columns that cannot hold an entry need no slots: the drive
	// loops stop when extended_state_table_entry fails, before consulting
	// this table.
	wouldbe_len := max(extended_class_count(n_classes, data), int(read_fonts.CLASS_OUT_OF_BOUNDS) + 1)
	reserve(&self.wouldbe, wouldbe_start + wouldbe_len)
	for class in 0 ..< wouldbe_len {
		word := WOULDBE_NONE
		entry, err := read_fonts.extended_state_table_entry(machine, START_OF_TEXT, u16(class))
		if err == nil && !is_actionable(&entry) {
			word = pack_wouldbe(entry.new_state, can_advance(&entry))
		}
		append(&self.wouldbe, word)
	}

	// The state array runs from its offset to the end of the
	// subtable, matching how the table reader slices it; states
	// beyond it fail extended_state_table_entry and stay unsafe, like the
	// probes they replace.
	if n_classes > 0 {
		if parts, err := read_fonts.state_table_parts_read(read_fonts.Font_Data{data}); err == nil {
			n_cells := max(len(data) - int(parts.state_array_offset), 0) / size_of(u16)
			n_rows := min((n_cells + n_classes - 1) / n_classes, int(max(u16)) + 1)
			if n_rows > 64 {
				tail_start := len(self.eot_tail)
				resize(&self.eot_tail, tail_start + (n_rows - 64 + 63) / 64)
				for state in 64 ..< n_rows {
					entry, entry_err := read_fonts.extended_state_table_entry(
						machine,
						i32(state),
						u16(read_fonts.CLASS_END_OF_TEXT),
					)
					if entry_err == nil && !is_actionable(&entry) {
						ix := state - 64
						self.eot_tail[tail_start + ix / 64] |= u64(1) << uint(ix % 64)
					}
				}
			}
		}
	}

	return safe_to_break_subtable_make(
		wouldbe_len,
		wouldbe_start,
		len(self.wouldbe),
		eot_tail_start,
		len(self.eot_tail),
	)
}

// The legacy (`kern` Format1) counterpart of
// `safe_to_break_accel_build_extended`: one-byte state cells and u8 classes.
@(private)
safe_to_break_accel_build_legacy :: #force_no_inline proc(
	self: ^Safe_To_Break_Accel,
	machine: ^read_fonts.State_Table($T),
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	can_advance: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
) -> Safe_To_Break_Subtable {
	n_classes := int(read_fonts.state_header_state_size(&machine.header))
	wouldbe_start := len(self.wouldbe)
	eot_tail_start := len(self.eot_tail)

	wouldbe_len := min(max(n_classes, int(read_fonts.CLASS_OUT_OF_BOUNDS) + 1), 1 << 8)
	reserve(&self.wouldbe, wouldbe_start + wouldbe_len)
	for class in 0 ..< wouldbe_len {
		word := WOULDBE_NONE
		entry, err := read_fonts.state_table_entry(machine, START_OF_TEXT, u8(class))
		if err == nil && !is_actionable(&entry) {
			word = pack_wouldbe(entry.new_state, can_advance(&entry))
		}
		append(&self.wouldbe, word)
	}

	if n_classes > 0 {
		if state_array, err := read_fonts.state_header_state_array(&machine.header); err == nil {
			n_cells := len(read_fonts.raw_bytes_data(&state_array))
			n_rows := min((n_cells + n_classes - 1) / n_classes, int(max(u16)) + 1)
			if n_rows > 64 {
				tail_start := len(self.eot_tail)
				resize(&self.eot_tail, tail_start + (n_rows - 64 + 63) / 64)
				for state in 64 ..< n_rows {
					entry, entry_err := read_fonts.state_table_entry(machine, i32(state), read_fonts.CLASS_END_OF_TEXT)
					if entry_err == nil && !is_actionable(&entry) {
						ix := state - 64
						self.eot_tail[tail_start + ix / 64] |= u64(1) << uint(ix % 64)
					}
				}
			}
		}
	}

	return safe_to_break_subtable_make(
		wouldbe_len,
		wouldbe_start,
		len(self.wouldbe),
		eot_tail_start,
		len(self.eot_tail),
	)
}

@(private)
safe_to_break_subtable_make :: proc(
	wouldbe_len: int,
	wouldbe_start: int,
	wouldbe_end: int,
	eot_tail_start: int,
	eot_tail_end: int,
) -> Safe_To_Break_Subtable {
	assert(wouldbe_end - wouldbe_start == wouldbe_len)
	return Safe_To_Break_Subtable {
		wouldbe_start = u32(wouldbe_start),
		wouldbe_end = u32(wouldbe_end),
		eot_tail_start = u32(eot_tail_start),
		eot_tail_end = u32(eot_tail_end),
	}
}

// The bytes of `Safe_To_Break_Accel` that this subtable's view covers.
@(private)
safe_to_break_subtable_accel_bytes :: proc(self: Safe_To_Break_Subtable) -> int {
	return(
		int(self.wouldbe_end - self.wouldbe_start) * size_of(i32) +
		int(self.eot_tail_end - self.eot_tail_start) * size_of(u64) \
	)
}

// How many columns of the extended state table at the start of `data` can
// hold an entry. `nClasses` is not checked against the state array, which runs
// from its offset to the end of the subtable, matching how the table reader
// slices it; a column past its end fails `extended_state_table_entry` in every
// state. Classes are u16 values, so columns past 0x10000 are unreachable as
// well.
@(private)
extended_class_count :: proc(n_classes: int, data: []u8) -> int {
	n_cells := 0
	if parts, err := read_fonts.state_table_parts_read(read_fonts.Font_Data{data}); err == nil {
		n_cells = max(len(data) - int(parts.state_array_offset), 0) / size_of(u16)
	}
	return min(n_classes, n_cells, 1 << 16)
}

// Collects the glyphs whose class triggers an action from a reachable state.
// `ok` is false when the set cannot gate this machine: an end-of-text or
// out-of-bounds transition can act without a glyph from the class lookup,
// or the machine is malformed or has too many classes to collect cheaply.
// Legacy machines are excluded by their callers, since states can be negative.
// Returns memory from `allocator`; free it with `u32_set_destroy`.
@(private)
collect_second_glyphs :: #force_no_inline proc(
	machine: ^read_fonts.Extended_State_Table($T),
	num_glyphs: u32,
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	allocator := context.allocator,
) -> (
	glyphs: read_fonts.U32_Set,
	ok: bool,
) {
	// A class filter of one bitset page. The reserved columns are required
	// as well, so even a degenerate machine's OUT_OF_BOUNDS clamp is covered.
	if machine.n_classes < 4 || machine.n_classes > 512 {
		return {}, false
	}

	classes := read_fonts.u32_set_empty(context.temp_allocator)
	visited := read_fonts.u32_set_empty(context.temp_allocator)
	queue := make([dynamic]i32, context.temp_allocator)
	read_fonts.u32_set_insert(&visited, u32(START_OF_TEXT))
	append(&queue, START_OF_TEXT)
	for state in pop_safe(&queue) {
		for class in 0 ..< machine.n_classes {
			entry, err := read_fonts.extended_state_table_entry(machine, state, u16(class))
			if err != nil {
				return {}, false
			}
			if is_actionable(&entry) {
				if class == int(read_fonts.CLASS_END_OF_TEXT) || class == int(read_fonts.CLASS_OUT_OF_BOUNDS) {
					return {}, false
				}
				read_fonts.u32_set_insert(&classes, u32(class))
			}
			if read_fonts.u32_set_insert(&visited, u32(entry.new_state)) {
				append(&queue, entry.new_state)
			}
		}
	}

	glyphs = read_fonts.u32_set_empty(allocator)
	if read_fonts.u32_set_contains(&classes, u32(read_fonts.CLASS_DELETED_GLYPH)) {
		read_fonts.u32_set_insert(&glyphs, DELETED_GLYPH)
	}
	typed_lookup_collect_glyphs_filtered(&machine.class_table, &glyphs, num_glyphs, class_in_set, &classes)
	return glyphs, true
}

// ---- The glyphs a lookup covers ----

// The filter for the glyphs of a set of classes. `morx` and `kerx` share it so
// that they share one compiled copy of the lookup collectors.
@(private)
class_in_set :: proc(class: u16, classes: ^read_fonts.U32_Set) -> bool {
	return read_fonts.u32_set_contains(classes, u32(class))
}

// Adds all indices into `set`.
@(private)
typed_lookup_collect_glyphs :: proc(self: ^read_fonts.Typed_Lookup($T), set: ^read_fonts.U32_Set, num_glyphs: u32) {
	aat_lookup_collect_glyphs(&self.lookup, T, set, num_glyphs)
}

// For each valid index, reads the value of type `T`. If `filter` returns true
// for it, inserts the index into `set`.
@(private)
typed_lookup_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Typed_Lookup($T),
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	aat_lookup_collect_glyphs_filtered(&self.lookup, T, set, num_glyphs, filter, data)
}

// Adds all indices into `set`.
@(private)
aat_lookup_collect_glyphs :: proc(
	self: ^read_fonts.Aat_Lookup,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
) {
	switch &lookup in self {
	case read_fonts.Lookup0:
		lookup0_collect_glyphs(&lookup, T, set, num_glyphs)
	case read_fonts.Lookup2:
		lookup2_collect_glyphs(&lookup, T, set, num_glyphs)
	case read_fonts.Lookup4:
		lookup4_collect_glyphs(&lookup, T, set, num_glyphs)
	case read_fonts.Lookup6:
		lookup6_collect_glyphs(&lookup, T, set, num_glyphs)
	case read_fonts.Lookup8:
		lookup8_collect_glyphs(&lookup, T, set, num_glyphs)
	case read_fonts.Lookup10:
		lookup10_collect_glyphs(&lookup, T, set, num_glyphs)
	}
}

// For each valid index, reads the value of type `T`. If `filter` returns true
// for it, inserts the index into `set`.
@(private)
aat_lookup_collect_glyphs_filtered :: #force_no_inline proc(
	self: ^read_fonts.Aat_Lookup,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	switch &lookup in self {
	case read_fonts.Lookup0:
		lookup0_collect_glyphs_filtered(&lookup, T, set, num_glyphs, filter, data)
	case read_fonts.Lookup2:
		lookup2_collect_glyphs_filtered(&lookup, T, set, num_glyphs, filter, data)
	case read_fonts.Lookup4:
		lookup4_collect_glyphs_filtered(&lookup, T, set, num_glyphs, filter, data)
	case read_fonts.Lookup6:
		lookup6_collect_glyphs_filtered(&lookup, T, set, num_glyphs, filter, data)
	case read_fonts.Lookup8:
		lookup8_collect_glyphs_filtered(&lookup, T, set, num_glyphs, filter, data)
	case read_fonts.Lookup10:
		lookup10_collect_glyphs_filtered(&lookup, T, set, num_glyphs, filter, data)
	}
}

@(private = "file")
lookup0_collect_glyphs :: proc(self: ^read_fonts.Lookup0, $T: typeid, set: ^read_fonts.U32_Set, num_glyphs: u32) {
	read_fonts.u32_set_insert_range(set, 0, intrinsics.saturating_sub(num_glyphs, 1))
}

@(private = "file")
lookup0_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Lookup0,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	values, err := read_fonts.lookup0_values(self, T)
	if err != nil {
		return
	}
	for value, i in values[:min(len(values), int(num_glyphs))] {
		if filter(font_types.big_endian_get(value), data) {
			read_fonts.u32_set_insert(set, u32(i))
		}
	}
}

// Inserts the union of inclusive glyph ranges without repeatedly rewriting the
// same bitset pages. Malformed lookups may overlap ranges, list them out of
// order, or end one before its start. Sorts `ranges` in place.
@(private = "file")
insert_glyph_ranges :: proc(set: ^read_fonts.U32_Set, ranges: [][2]u32) {
	slice.sort_by(ranges, proc(a, b: [2]u32) -> bool {
		return a[0] < b[0] || (a[0] == b[0] && a[1] < b[1])
	})
	merged: Maybe([2]u32)
	for range in ranges {
		if range[0] == DELETED_GLYPH || range[0] > range[1] {
			continue
		}
		last, ok := merged.?
		if !ok {
			merged = range
		} else if range[0] <= last[1] + 1 {
			merged = [2]u32{last[0], max(last[1], range[1])}
		} else {
			read_fonts.u32_set_insert_range(set, last[0], last[1])
			merged = range
		}
	}
	if last, ok := merged.?; ok {
		read_fonts.u32_set_insert_range(set, last[0], last[1])
	}
}

@(private = "file")
lookup2_collect_glyphs :: proc(self: ^read_fonts.Lookup2, $T: typeid, set: ^read_fonts.U32_Set, num_glyphs: u32) {
	segments, err := read_fonts.lookup2_segments(self, T)
	if err != nil {
		return
	}
	for segment in segments {
		first_glyph := u32(font_types.big_endian_get(segment.first_glyph))
		if first_glyph != DELETED_GLYPH {
			read_fonts.u32_set_insert_range(set, first_glyph, u32(font_types.big_endian_get(segment.last_glyph)))
		}
	}
}

@(private = "file")
lookup2_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Lookup2,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	segments, err := read_fonts.lookup2_segments(self, T)
	if err != nil {
		return
	}
	ranges := make([dynamic][2]u32, 0, len(segments), context.temp_allocator)
	for segment in segments {
		if filter(font_types.big_endian_get(segment.value), data) {
			append(
				&ranges,
				[2]u32 {
					u32(font_types.big_endian_get(segment.first_glyph)),
					u32(font_types.big_endian_get(segment.last_glyph)),
				},
			)
		}
	}
	insert_glyph_ranges(set, ranges[:])
}

@(private = "file")
lookup4_collect_glyphs :: proc(self: ^read_fonts.Lookup4, $T: typeid, set: ^read_fonts.U32_Set, num_glyphs: u32) {
	segments := read_fonts.lookup4_segments(self)
	ranges := make([][2]u32, len(segments), context.temp_allocator)
	for segment, i in segments {
		ranges[i] = {
			u32(font_types.big_endian_get(segment.first_glyph)),
			u32(font_types.big_endian_get(segment.last_glyph)),
		}
	}
	insert_glyph_ranges(set, ranges)
}

@(private = "file")
lookup4_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Lookup4,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	// Walk disjoint segments once. Overlapping or unordered segments
	// contribute unfiltered ranges, keeping the result conservative
	// without repeatedly scanning aliased arrays or rewriting set pages.
	next_glyph := u32(0)
	unwalked := make([dynamic][2]u32, context.temp_allocator)
	for segment, segment_idx in read_fonts.lookup4_segments(self) {
		first_glyph := u32(font_types.big_endian_get(segment.first_glyph))
		last_glyph := u32(font_types.big_endian_get(segment.last_glyph))
		if first_glyph == DELETED_GLYPH || first_glyph > last_glyph {
			continue
		}
		if first_glyph < next_glyph {
			append(&unwalked, [2]u32{first_glyph, last_glyph})
			continue
		}
		next_glyph = last_glyph + 1
		if segment_values, err := read_fonts.lookup4_segment_values(self, T, segment_idx); err == nil {
			for value, i in segment_values {
				if filter(font_types.big_endian_get(value), data) {
					read_fonts.u32_set_insert(set, first_glyph + u32(i))
				}
			}
		}
	}
	insert_glyph_ranges(set, unwalked[:])
}

@(private = "file")
lookup6_collect_glyphs :: proc(self: ^read_fonts.Lookup6, $T: typeid, set: ^read_fonts.U32_Set, num_glyphs: u32) {
	entries, err := read_fonts.lookup6_entries(self, T)
	if err != nil {
		return
	}
	for entry in entries {
		glyph := u32(font_types.big_endian_get(entry.glyph))
		if glyph != DELETED_GLYPH {
			read_fonts.u32_set_insert(set, glyph)
		}
	}
}

@(private = "file")
lookup6_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Lookup6,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	entries, err := read_fonts.lookup6_entries(self, T)
	if err != nil {
		return
	}
	for entry in entries {
		if filter(font_types.big_endian_get(entry.value), data) {
			glyph := u32(font_types.big_endian_get(entry.glyph))
			if glyph == DELETED_GLYPH {
				continue
			}
			read_fonts.u32_set_insert(set, glyph)
		}
	}
}

@(private = "file")
lookup8_collect_glyphs :: proc(self: ^read_fonts.Lookup8, $T: typeid, set: ^read_fonts.U32_Set, num_glyphs: u32) {
	n_values := len(read_fonts.lookup8_value_array(self))
	first_glyph := u32(read_fonts.lookup8_first_glyph(self))
	if first_glyph == DELETED_GLYPH {
		return
	}
	read_fonts.u32_set_insert_range(set, first_glyph, first_glyph + u32(max(n_values - 1, 0)))
}

@(private = "file")
lookup8_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Lookup8,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	values := read_fonts.lookup8_value_array(self)
	first_glyph := u32(read_fonts.lookup8_first_glyph(self))
	if first_glyph == DELETED_GLYPH {
		return
	}
	for value, i in values {
		if filter(read_fonts.lookup_value_from_u16(T, font_types.big_endian_get(value)), data) {
			read_fonts.u32_set_insert(set, first_glyph + u32(i))
		}
	}
}

@(private = "file")
lookup10_collect_glyphs :: proc(self: ^read_fonts.Lookup10, $T: typeid, set: ^read_fonts.U32_Set, num_glyphs: u32) {
	n_values := read_fonts.lookup10_glyph_count(self)
	first_glyph := u32(read_fonts.lookup10_first_glyph(self))
	if first_glyph == DELETED_GLYPH {
		return
	}
	read_fonts.u32_set_insert_range(set, first_glyph, first_glyph + u32(intrinsics.saturating_sub(n_values, 1)))
}

@(private = "file")
lookup10_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Lookup10,
	$T: typeid,
	set: ^read_fonts.U32_Set,
	num_glyphs: u32,
	filter: proc(value: T, data: $D) -> bool,
	data: D,
) {
	first_glyph := u32(read_fonts.lookup10_first_glyph(self))
	if first_glyph == DELETED_GLYPH {
		return
	}
	for i in 0 ..< read_fonts.lookup10_glyph_count(self) {
		idx := first_glyph + u32(i)
		// TODO: Speed up by accessing the value array directly
		if value, err := read_fonts.lookup10_value(self, T, u16(idx)); err == nil {
			if filter(value, data) {
				read_fonts.u32_set_insert(set, idx)
			}
		}
	}
}
