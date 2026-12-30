package mln_third_party_harfrust

// The buffer operations that shaping works with. The types, constants and
// public API are in buffer.odin.
//
// A walk over the clusters of a buffer computes the end of each as it starts:
//
//	count := buffer.len
//	for start, end := 0, 0; start < count; start = end {
//		end = buffer_next_cluster(buffer, start)
//		..
//	}
//
// `buffer_next_grapheme` and `buffer_next_syllable` serve in the same way, and
// `buffer_group_end` with a proc that joins neighbors.

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The glyph to which this attaches to, relative to current glyphs;
// negative for going back, positive for forward.
@(private)
glyph_position_attach_chain :: #force_inline proc(self: ^Glyph_Position) -> i16 {
	return (^[2]i16)(&self.var)[0]
}

@(private)
glyph_position_set_attach_chain :: #force_inline proc(self: ^Glyph_Position, n: i16) {
	(^[2]i16)(&self.var)[0] = n
}

// The attachment type.
// Note! if the attach chain is zero, the value of the attach type is
// irrelevant.
@(private)
glyph_position_attach_type :: #force_inline proc(self: ^Glyph_Position) -> u8 {
	return (^[4]u8)(&self.var)[2]
}

@(private)
glyph_position_set_attach_type :: #force_inline proc(self: ^Glyph_Position, n: u8) {
	(^[4]u8)(&self.var)[2] = n
}

// The first byte of `Glyph_Info.vars` the variable takes.
@(private)
buffer_var_shape_start :: #force_inline proc(self: Buffer_Var_Shape) -> u8 {
	return (self.var_index - 1) * 4 + self.index * self.width
}

// One bit per byte of `Glyph_Info.vars` the variable takes.
@(private)
buffer_var_shape_bits :: #force_inline proc(self: Buffer_Var_Shape) -> u8 {
	start := buffer_var_shape_start(self)
	end := start + self.width
	assert(end <= 8)
	return u8((u16(1) << end) - (u16(1) << start))
}

@(private)
glyph_info_as_glyph :: #force_inline proc(self: ^Glyph_Info) -> font_types.Glyph_Id {
	return font_types.Glyph_Id(self.glyph_id)
}

@(private)
glyph_info_as_gid16 :: #force_inline proc(self: ^Glyph_Info) -> (gid: font_types.Glyph_Id16, ok: bool) {
	raw := support.try_int_cast(u16, self.glyph_id) or_return
	return font_types.Glyph_Id16(raw), true
}

@(private)
glyph_info_init_unicode_props :: proc(self: ^Glyph_Info, scratch_flags: ^Scratch_Flags) {
	u := self.glyph_id
	props: u16
	if u < len(general_category_ascii) {
		props = u16(general_category_ascii[u])
	} else {
		gc := general_category_for(u)
		props = u16(gc)
		if u32_is_default_ignorable(u) {
			props |= transmute(u16)Unicode_Props{.Ignorable}
			scratch_flags^ |= {.Has_Default_Ignorables}

			switch u {
			case 0x200C:
				props |= transmute(u16)Unicode_Props{.Cf_Zwnj}
			case 0x200D:
				props |= transmute(u16)Unicode_Props{.Cf_Zwj}

			// Mongolian Free Variation Selectors need to be remembered
			// because although we need to hide them like default-ignorables,
			// they need to non-ignorable during shaping.  This is similar to
			// what we do for joiners in Indic-like shapers, but since the
			// FVSes are GC=Mn, we have use a separate bit to remember them.
			// Fixes:
			// https://github.com/harfbuzz/harfbuzz/issues/234
			case 0x180B ..= 0x180D, 0x180F:
				props |= transmute(u16)Unicode_Props{.Hidden}

			// TAG characters need similar treatment. Fixes:
			// https://github.com/harfbuzz/harfbuzz/issues/463
			case 0xE0020 ..= 0xE007F:
				props |= transmute(u16)Unicode_Props{.Hidden}

			// COMBINING GRAPHEME JOINER should not be skipped during GSUB either.
			// https://github.com/harfbuzz/harfbuzz/issues/554
			case 0x034F:
				props |= transmute(u16)Unicode_Props{.Hidden}
				scratch_flags^ |= {.Has_CGJ}
			}
		}

		if general_category_is_mark(gc) {
			scratch_flags^ |= {.Has_Continuations}
			props |= transmute(u16)Unicode_Props{.Continuation}
			props |= u16(u32_modified_combining_class(u)) << 8
		}
	}

	glyph_info_set_unicode_props(self, props)
}

@(private)
glyph_info_unhide :: #force_inline proc(self: ^Glyph_Info) {
	n := glyph_info_unicode_props(self)
	n &~= transmute(u16)Unicode_Props{.Hidden}
	glyph_info_set_unicode_props(self, n)
}

// Returns `true` if the buffer contains no items.
@(private)
buffer_is_empty :: proc(self: ^Buffer) -> bool {
	return self.len == 0
}

// Reverses the buffer contents.
@(private)
buffer_reverse :: #force_inline proc(self: ^Buffer) {
	if buffer_is_empty(self) {
		return
	}

	buffer_reverse_range(self, 0, self.len)
}

// Reverses the buffer contents between `start` and `end`.
@(private)
buffer_reverse_range :: proc(self: ^Buffer, start: int, end: int) {
	if end - start < 2 {
		return
	}

	if infos, ok := glyphs_range(self.info[:], start, end); ok {
		slice.reverse(infos)
	}
	if self.have_positions {
		if positions, ok := glyphs_range(self.pos[:], start, end); ok {
			slice.reverse(positions)
		}
	}
}

@(private)
buffer_allocate_var :: #force_inline proc(self: ^Buffer, shape: Buffer_Var_Shape) {
	bits := buffer_var_shape_bits(shape)
	assert(self.allocated_var_bits & bits == 0, "Variable already allocated")
	self.allocated_var_bits |= bits
}

@(private)
buffer_try_allocate_var :: #force_inline proc(self: ^Buffer, shape: Buffer_Var_Shape) -> bool {
	bits := buffer_var_shape_bits(shape)
	if self.allocated_var_bits & bits != 0 {
		return false
	}
	self.allocated_var_bits |= bits
	return true
}

@(private)
buffer_deallocate_var :: #force_inline proc(self: ^Buffer, shape: Buffer_Var_Shape) {
	bits := buffer_var_shape_bits(shape)
	assert(self.allocated_var_bits & bits == bits, "Deallocating unallocated var")
	self.allocated_var_bits &~= bits
}

@(private)
buffer_assert_var :: #force_inline proc(self: ^Buffer, shape: Buffer_Var_Shape) {
	bits := buffer_var_shape_bits(shape)
	assert(self.allocated_var_bits & bits == bits, "Variable not allocated")
}

// The glyph infos in use. Borrowed: valid until the buffer next changes.
@(private)
buffer_info_slice :: #force_inline proc(self: ^Buffer) -> []Glyph_Info {
	assert(self.len <= len(self.info))
	infos, _ := glyphs_range(self.info[:], 0, self.len)
	return infos
}

// Returns the glyph infos and positions together, for walking both at
// once. Borrowed: valid until the buffer next changes.
@(private)
buffer_infos_and_positions :: #force_inline proc(self: ^Buffer) -> (infos: []Glyph_Info, positions: []Glyph_Position) {
	count := self.len
	assert(count <= len(self.info) && count <= len(self.pos))
	infos, _ = glyphs_range(self.info[:], 0, count)
	positions, _ = glyphs_range(self.pos[:], 0, count)
	return infos, positions
}

// The output glyphs: `pos`'s memory while the output is separate, else `info`.
// Borrowed: valid until the buffer next changes.
@(private)
buffer_out_info :: #force_inline proc(self: ^Buffer) -> []Glyph_Info {
	if self.have_separate_output {
		return slice.reinterpret([]Glyph_Info, self.pos[:])
	}
	return self.info[:]
}

// Marks the buffer unsuccessful after an index fell outside it.
//
// Buffer operations skip the out-of-range access but keep their
// bookkeeping, so shaping loops still advance and then stop on the
// failure as they do when an allocation fails. A malformed font can get
// here, so there is no assert.
@(private)
buffer_index_failed :: proc(self: ^Buffer) {
	self.successful = false
}

@(private = "file")
buffer_set_out_info :: #force_inline proc(self: ^Buffer, i: int, info: Glyph_Info) {
	if slot := glyphs_at(buffer_out_info(self), i); slot != nil {
		slot^ = info
	} else {
		buffer_index_failed(self)
	}
}

// Below this many elements, copy inline instead of calling memmove:
// AAT state machines move a couple of glyphs at a time, and the call
// plus memmove's size dispatch costs more cycles than the copy.
@(private = "file")
BUFFER_SMALL_COPY :: 16

// Block-copies `info[src:src + count]` to `out_info[dst:dst + count]`.
// The caller must have made room in the out buffer already. In the
// shared-array case the destination never starts past the source
// (`dst <= src`), which makes the ascending inline copy overlap-safe.
@(private = "file")
buffer_copy_infos_to_out :: proc(self: ^Buffer, src: int, dst: int, count: int) {
	if !buffer_try_copy_infos_to_out(self, src, dst, count) {
		buffer_index_failed(self)
	}
}

@(private = "file")
buffer_try_copy_infos_to_out :: proc(self: ^Buffer, src: int, dst: int, count: int) -> (ok: bool) {
	if self.have_separate_output {
		out := buffer_out_info(self)
		to := glyphs_range(out, dst, dst + count) or_return
		from := glyphs_range(self.info[:], src, src + count) or_return
		if count < BUFFER_SMALL_COPY {
			// Deliberately not `copy`: avoiding the memmove call for small
			// counts is this fast path's entire point.
			for &slot, i in to {
				slot = from[i]
			}
		} else {
			copy(to, from)
		}
	} else {
		assert(dst <= src)
		// Destination and source share the array; `dst <= src` makes the
		// ascending copy overlap-safe.
		window := glyphs_range(self.info[:], dst, src + count) or_return
		offset := src - dst
		if count < BUFFER_SMALL_COPY {
			for i in 0 ..< count {
				window[i] = window[offset + i]
			}
		} else {
			copy(window, window[offset:])
		}
	}
	return true
}

// Block-copies `out_info[src:src + count]` to `info[dst:dst + count]`.
// In the shared-array case the destination never starts before the
// source (`dst >= src`), so the inline copy must run descending to keep
// memmove semantics on overlap.
@(private = "file")
buffer_copy_out_to_infos :: proc(self: ^Buffer, src: int, dst: int, count: int) {
	if !buffer_try_copy_out_to_infos(self, src, dst, count) {
		buffer_index_failed(self)
	}
}

@(private = "file")
buffer_try_copy_out_to_infos :: proc(self: ^Buffer, src: int, dst: int, count: int) -> (ok: bool) {
	if self.have_separate_output {
		out := buffer_out_info(self)
		from := glyphs_range(out, src, src + count) or_return
		to := glyphs_range(self.info[:], dst, dst + count) or_return
		if count < BUFFER_SMALL_COPY {
			// Deliberately not `copy`; see buffer_try_copy_infos_to_out.
			for &slot, i in to {
				slot = from[i]
			}
		} else {
			copy(to, from)
		}
	} else {
		assert(dst >= src)
		// Destination and source share the array; `dst >= src` needs the
		// descending copy to stay overlap-safe.
		window := glyphs_range(self.info[:], src, dst + count) or_return
		offset := dst - src
		if count < BUFFER_SMALL_COPY {
			#reverse for info, i in window[:count] {
				window[offset + i] = info
			}
		} else {
			copy(window[offset:], window[:count])
		}
	}
	return true
}

// The input glyph `i` after the current one; nil past the end. Borrowed: valid
// until the buffer next changes.
@(private)
buffer_cur :: #force_inline proc(self: ^Buffer, i: int) -> ^Glyph_Info {
	return glyphs_at(self.info[:], self.idx + i)
}

// The current glyph's position; nil past the end. Borrowed: valid until the
// buffer next changes.
@(private)
buffer_cur_pos :: #force_inline proc(self: ^Buffer) -> ^Glyph_Position {
	return glyphs_at(self.pos[:], self.idx)
}

// The last output glyph; nil when there is none. Borrowed: valid until the
// buffer next changes.
@(private)
buffer_prev :: #force_inline proc(self: ^Buffer) -> ^Glyph_Info {
	return glyphs_at(buffer_out_info(self), self.out_len - 1)
}

@(private)
buffer_update_digest :: proc(self: ^Buffer) {
	self.digest = {}
	infos, _ := glyphs_range(self.info[:], 0, self.len)
	for info in infos {
		set_digest_add(&self.digest, info.glyph_id)
	}
}

@(private)
buffer_update_glyph_set :: proc(self: ^Buffer) {
	read_fonts.u32_set_clear(&self.glyph_set)
	infos, _ := glyphs_range(self.info[:], 0, self.len)
	// Ids up to max(u16) share at most 128 pages of the set, so the order in
	// which they arrive does not matter. They are added a chunk at a time.
	//
	// Wider ids can need a page each. The set keeps its pages in a sorted map
	// that every new page is inserted into, so a page per glyph in descending
	// order would cost quadratic time to build. Insert them in ascending order
	// so that each new page is appended instead.
	wide_glyphs := make([dynamic]u32, context.temp_allocator)
	ids: [64]u32
	count := 0
	for info in infos {
		if info.glyph_id > u32(max(u16)) {
			append(&wide_glyphs, info.glyph_id)
			continue
		}
		ids[count] = info.glyph_id
		count += 1
		if count == len(ids) {
			read_fonts.u32_set_extend_unsorted(&self.glyph_set, ids[:])
			count = 0
		}
	}
	read_fonts.u32_set_extend_unsorted(&self.glyph_set, ids[:count])
	if len(wide_glyphs) > 0 {
		slice.sort(wide_glyphs[:])
		read_fonts.u32_set_extend_unsorted(&self.glyph_set, wide_glyphs[:])
	}
}

@(private)
buffer_backtrack_len :: #force_inline proc(self: ^Buffer) -> int {
	return self.out_len if self.have_output else self.idx
}

@(private)
buffer_lookahead_len :: #force_inline proc(self: ^Buffer) -> int {
	return self.len - self.idx
}

@(private = "file")
buffer_next_serial :: #force_inline proc(self: ^Buffer) -> u8 {
	// A `serial` overflow/wrap-around here is perfectly fine.
	self.serial += 1

	if self.serial == 0 {
		self.serial += 1
	}

	return self.serial
}

// Reverses the buffer contents, keeping the items of each run that `group`
// joins in their original order, and merging each run's clusters when
// `merge_clusters` is set.
@(private)
buffer_reverse_groups :: proc(self: ^Buffer, $group: proc(a, b: ^Glyph_Info) -> bool, merge_clusters: bool) {
	if buffer_is_empty(self) {
		return
	}

	start := 0
	i := 1

	for i < self.len {
		a := glyphs_at(self.info[:], i - 1)
		b := glyphs_at(self.info[:], i)
		if a == nil || b == nil {
			buffer_index_failed(self)
			break
		}
		if !group(a, b) {
			if merge_clusters {
				buffer_merge_clusters(self, start, i)
			}

			buffer_reverse_range(self, start, i)
			start = i
		}

		i += 1
	}

	if merge_clusters {
		buffer_merge_clusters(self, start, i)
	}

	buffer_reverse_range(self, start, i)

	buffer_reverse(self)
}

// The end of the run starting at `start` whose neighbors `group` joins; at
// least `start + 1`.
@(private)
buffer_group_end :: proc(self: ^Buffer, start: int, $group: proc(a, b: ^Glyph_Info) -> bool) -> int {
	end := start + 1

	for end < self.len {
		a := glyphs_at(self.info[:], end - 1)
		b := glyphs_at(self.info[:], end)
		if a == nil || b == nil {
			break
		}
		if !group(a, b) {
			break
		}
		end += 1
	}

	return end
}

// Copies the rest of the input to the output and makes the output the
// buffer's contents. Returns false, leaving the contents as they are, when the
// buffer is unsuccessful.
@(private)
buffer_sync :: proc(self: ^Buffer) -> bool {
	assert(self.have_output)
	assert(self.idx <= self.len)

	if !self.successful {
		self.have_output = false
		self.out_len = 0
		self.idx = 0
		return false
	}

	buffer_next_glyphs(self, self.len - self.idx)

	if self.have_separate_output {
		// Swap info and pos buffers.
		self.info, self.pos = transmute([dynamic]Glyph_Info)self.pos, transmute([dynamic]Glyph_Position)self.info
		self.have_separate_output = false
	}

	self.len = self.out_len

	self.have_output = false
	self.out_len = 0
	self.idx = 0
	return true
}

@(private)
buffer_clear_output :: proc(self: ^Buffer) {
	self.have_output = true
	self.have_positions = false

	self.idx = 0
	self.out_len = 0
	self.have_separate_output = false
}

@(private)
buffer_clear_positions :: proc(self: ^Buffer) {
	self.have_output = false
	self.have_positions = true

	self.out_len = 0
	self.have_separate_output = false

	// Only the live items: the arrays keep the largest size the buffer has had
	// since `buffer_clear`, which can be far more than `len`.
	positions, _ := glyphs_range(self.pos[:], 0, self.len)
	slice.zero(positions)
}

@(private)
buffer_replace_glyphs :: proc(self: ^Buffer, num_in: int, num_out: int, glyph_data: []u32) {
	if !buffer_make_room_for(self, num_in, num_out) {
		return
	}

	assert(self.idx + num_in <= self.len)

	buffer_merge_clusters(self, self.idx, self.idx + num_in)

	orig_info := glyphs_at(self.info[:], self.idx)
	out_len := self.out_len
	out, out_ok := glyphs_range(buffer_out_info(self), out_len, out_len + num_out)
	if orig_info != nil && out_ok && num_out <= len(glyph_data) {
		// The output may overwrite the current glyph.
		orig := orig_info^
		for &out_info, i in out {
			out_info = orig
			out_info.glyph_id = glyph_data[i]
		}
	} else {
		buffer_index_failed(self)
	}

	self.idx += num_in
	self.out_len += num_out
}

@(private)
buffer_replace_glyph :: proc(self: ^Buffer, glyph_index: u32) {
	if self.have_separate_output || self.out_len != self.idx {
		if !buffer_make_room_for(self, 1, 1) {
			return
		}

		buffer_copy_cur_to_out(self, self.out_len)
	}

	buffer_set_out_glyph(self, self.out_len, glyph_index)

	self.idx += 1
	self.out_len += 1
}

@(private)
buffer_output_glyph :: proc(self: ^Buffer, glyph_index: u32) {
	if !buffer_make_room_for(self, 0, 1) {
		return
	}

	if self.idx == self.len && self.out_len == 0 {
		return
	}

	out_len := self.out_len
	if self.idx < self.len {
		buffer_copy_cur_to_out(self, out_len)
	} else if info := glyphs_at(buffer_out_info(self), out_len - 1); info != nil {
		buffer_set_out_info(self, out_len, info^)
	} else {
		buffer_index_failed(self)
	}

	buffer_set_out_glyph(self, out_len, glyph_index)

	self.out_len += 1
}

@(private)
buffer_output_info :: proc(self: ^Buffer, glyph_info: Glyph_Info) {
	if !buffer_make_room_for(self, 0, 1) {
		return
	}

	buffer_set_out_info(self, self.out_len, glyph_info)
	self.out_len += 1
}

// Copies glyph at idx to output but doesn't advance idx.
@(private)
buffer_copy_glyph :: proc(self: ^Buffer) {
	if !buffer_make_room_for(self, 0, 1) {
		return
	}

	buffer_copy_cur_to_out(self, self.out_len)
	self.out_len += 1
}

// Copies the current glyph to `out_info[out]`.
@(private = "file")
buffer_copy_cur_to_out :: #force_inline proc(self: ^Buffer, out: int) {
	if info := glyphs_at(self.info[:], self.idx); info != nil {
		buffer_set_out_info(self, out, info^)
	} else {
		buffer_index_failed(self)
	}
}

@(private = "file")
buffer_set_out_glyph :: #force_inline proc(self: ^Buffer, out: int, glyph_index: u32) {
	if info := glyphs_at(buffer_out_info(self), out); info != nil {
		info.glyph_id = glyph_index
	} else {
		buffer_index_failed(self)
	}
}

// Copies glyph at idx to output and advance idx.
//
// If there's no output, just advance idx.
@(private)
buffer_next_glyph :: #force_inline proc(self: ^Buffer) {
	if self.have_output {
		if self.have_separate_output || self.out_len != self.idx {
			if !buffer_ensure(self, self.out_len + 1) {
				return
			}

			buffer_copy_cur_to_out(self, self.out_len)
		}

		self.out_len += 1
	}

	self.idx += 1
}

// Copies n glyphs at idx to output and advance idx.
//
// If there's no output, just advance idx.
@(private)
buffer_next_glyphs :: #force_inline proc(self: ^Buffer, n: int) {
	if self.have_output {
		if self.have_separate_output || self.out_len != self.idx {
			if !buffer_ensure(self, self.out_len + n) {
				return
			}

			buffer_copy_infos_to_out(self, self.idx, self.out_len, n)
		}

		self.out_len += n
	}

	self.idx += n
}

// Advance idx without copying to output.
@(private)
buffer_skip_glyph :: proc(self: ^Buffer) {
	self.idx += 1
}

// Sets the bits `value` of `mask` on the glyphs whose cluster is in
// `cluster_start..<cluster_end`. `cluster_order` is found out and set by the
// first range that needs it.
@(private)
buffer_set_masks :: proc(
	self: ^Buffer,
	value: Mask,
	mask: Mask,
	cluster_start: u32,
	cluster_end: u32,
	cluster_order: ^Maybe(Cluster_Order),
) {
	// Charge one buffer pass per feature, including binary-searched ranges.
	if mask == 0 || self.max_ops < 0 {
		return
	}

	not_mask := ~mask
	bits := value & mask

	self.max_ops -= i32(self.len)
	if self.max_ops < 0 {
		self.successful = false
		return
	}

	if cluster_start >= cluster_end {
		return
	}

	infos := buffer_info_slice(self)
	if !(cluster_start == 0 && cluster_end == max(u32)) {
		order, known := cluster_order.?
		if !known {
			order = cluster_order_detect(infos)
			cluster_order^ = order
		}
		start, end: int
		switch order {
		case .Ascending:
			start = clusters_partition_point(infos, .Ascending, cluster_start)
			end = clusters_partition_point(infos, .Ascending, cluster_end)
		case .Descending:
			start = clusters_partition_point(infos, .Descending, cluster_end)
			end = clusters_partition_point(infos, .Descending, cluster_start)
		case .Unsorted:
			for &info in infos {
				if cluster_start <= info.cluster && info.cluster < cluster_end {
					info.mask = (info.mask & not_mask) | bits
				}
			}
			return
		}
		infos = infos[start:end]
	}
	for &info in infos {
		info.mask = (info.mask & not_mask) | bits
	}
}

@(private = "file")
cluster_order_detect :: proc(infos: []Glyph_Info) -> Cluster_Order {
	if len(infos) < 2 {
		return .Ascending
	}
	descending := infos[0].cluster > infos[len(infos) - 1].cluster
	for i in 1 ..< len(infos) {
		a, b := infos[i - 1].cluster, infos[i].cluster
		if a < b if descending else a > b {
			return .Unsorted
		}
	}
	return .Descending if descending else .Ascending
}

// The first of `infos` whose cluster is `cluster` or more in ascending order,
// less than `cluster` in descending order.
@(private = "file")
clusters_partition_point :: proc(infos: []Glyph_Info, order: Cluster_Order, cluster: u32) -> int {
	low, high := 0, len(infos)
	for low < high {
		mid := low + (high - low) / 2
		before := infos[mid].cluster >= cluster if order == .Descending else infos[mid].cluster < cluster
		if before {
			low = mid + 1
		} else {
			high = mid
		}
	}
	return low
}

@(private)
buffer_merge_clusters :: #force_inline proc(self: ^Buffer, start: int, end: int) {
	if end - start < 2 {
		return
	}

	if !cluster_level_is_monotone(cluster_level_make(self.cluster_level)) {
		buffer_unsafe_to_break(self, start, end)
		return
	}

	buffer_merge_clusters_impl(self, start, end)
}

@(private = "file")
buffer_merge_clusters_impl :: proc(self: ^Buffer, start: int, end: int) {
	self.max_ops -= i32(end - start)
	if self.max_ops < 0 {
		self.successful = false
		return
	}

	if !buffer_try_merge_clusters(self, start, end) {
		buffer_index_failed(self)
	}
}

@(private = "file")
buffer_try_merge_clusters :: proc(self: ^Buffer, start: int, end: int) -> (ok: bool) {
	start := start
	end := end
	infos := self.info[:]
	cluster := min_cluster(infos, start, end) or_return
	charged_start, charged_end := start, end

	// Extend end
	if cluster != (cluster_at(infos, end - 1) or_return) {
		for end < self.len && (cluster_at(infos, end - 1) or_return) == (cluster_at(infos, end) or_return) {
			end += 1
		}
	}

	// Extend start
	if cluster != (cluster_at(infos, start) or_return) {
		for self.idx < start && (cluster_at(infos, start - 1) or_return) == (cluster_at(infos, start) or_return) {
			start -= 1
		}
	}

	// If we hit the start of buffer, continue in out-buffer.
	start_cluster := cluster_at(infos, start) or_return
	i := self.out_len
	if self.idx == start && start_cluster != cluster {
		for ; i != 0; i -= 1 {
			info := glyphs_at(buffer_out_info(self), i - 1)
			if info == nil {
				return false
			}
			if info.cluster != start_cluster {
				break
			}
			buffer_set_cluster(info, cluster, 0)
		}
	}

	// `buffer_merge_clusters_impl` only charged the range the caller named; the
	// extensions and the out-buffer walk can cover the whole buffer, and a chain
	// of merges over descending clusters revisits all of it.
	self.max_ops -= i32(charged_start - start + end - charged_end + self.out_len - i)
	if self.max_ops < 0 {
		self.successful = false
	}

	merged := glyphs_range(infos, start, end) or_return
	for &info in merged {
		buffer_set_cluster(&info, cluster, 0)
	}
	return true
}

@(private)
buffer_merge_grapheme_clusters :: proc(self: ^Buffer, start: int, end: int) {
	if end - start < 2 {
		return
	}

	if !cluster_level_is_graphemes(cluster_level_make(self.cluster_level)) {
		buffer_unsafe_to_break(self, start, end)
		return
	}

	buffer_merge_clusters_impl(self, start, end)
}

@(private)
buffer_merge_out_clusters :: proc(self: ^Buffer, start: int, end: int) {
	if end - start < 2 {
		return
	}

	if !cluster_level_is_monotone(cluster_level_make(self.cluster_level)) {
		return
	}

	buffer_merge_out_clusters_impl(self, start, end)
}

@(private)
buffer_merge_out_grapheme_clusters :: proc(self: ^Buffer, start: int, end: int) {
	if end - start < 2 {
		return
	}

	if !cluster_level_is_graphemes(cluster_level_make(self.cluster_level)) {
		buffer_unsafe_to_break_in_outbuffer(self, start, end)
		return
	}

	buffer_merge_out_clusters_impl(self, start, end)
}

@(private = "file")
buffer_merge_out_clusters_impl :: proc(self: ^Buffer, start: int, end: int) {
	self.max_ops -= i32(end - start)
	if self.max_ops < 0 {
		self.successful = false
		// Not every caller stops on failure, and the merge can walk the whole
		// buffer; once the budget is gone, do no more work.
		return
	}

	if !buffer_try_merge_out_clusters(self, start, end) {
		buffer_index_failed(self)
	}
}

@(private = "file")
buffer_try_merge_out_clusters :: proc(self: ^Buffer, start: int, end: int) -> (ok: bool) {
	start := start
	end := end
	out := buffer_out_info(self)
	cluster := min_cluster(out, start, end) or_return

	// The caller only paid for `start..<end`; glyphs the extension below rewrites
	// are charged here.
	extended := 0

	// Extend start
	if cluster != (cluster_at(out, start) or_return) {
		for start != 0 && (cluster_at(out, start - 1) or_return) == (cluster_at(out, start) or_return) {
			start -= 1
			extended += 1
		}
	}

	// Extend end
	if cluster != (cluster_at(out, end - 1) or_return) {
		for end < self.out_len && (cluster_at(out, end - 1) or_return) == (cluster_at(out, end) or_return) {
			end += 1
			extended += 1
		}
	}

	// If we hit the end of out-buffer, continue in buffer.
	end_cluster := cluster_at(out, end - 1) or_return
	if end == self.out_len && end_cluster != cluster {
		for i in self.idx ..< self.len {
			info := glyphs_at(self.info[:], i)
			if info == nil {
				return false
			}
			if info.cluster != end_cluster {
				break
			}
			buffer_set_cluster(info, cluster, 0)
			extended += 1
		}
	}

	self.max_ops -= i32(extended)
	if self.max_ops < 0 {
		self.successful = false
	}

	merged := glyphs_range(out, start, end) or_return
	for &info in merged {
		buffer_set_cluster(&info, cluster, 0)
	}
	return true
}

// Merge clusters for deleting current glyph, and skip it.
@(private)
buffer_delete_glyph :: proc(self: ^Buffer) {
	if !buffer_merge_deleted_cluster(self) {
		buffer_index_failed(self)
	}
	buffer_skip_glyph(self)
}

@(private = "file")
buffer_merge_deleted_cluster :: proc(self: ^Buffer) -> (ok: bool) {
	cur := glyphs_at(self.info[:], self.idx)
	if cur == nil {
		return false
	}
	cluster, mask := cur.cluster, cur.mask
	next_cluster, has_next := cluster_at(self.info[:], self.idx + 1)
	prev_cluster: Maybe(u32)
	if self.out_len != 0 {
		prev_cluster = cluster_at(buffer_out_info(self), self.out_len - 1) or_return
	}

	if (self.idx + 1 < self.len && has_next && next_cluster == cluster) || prev_cluster == cluster {
		// Cluster survives; do nothing.
		return true
	}

	if old_cluster, has_prev := prev_cluster.?; has_prev {
		// Merge cluster backward.
		if cluster < old_cluster && self.max_ops >= 0 {
			i := self.out_len
			for ; i != 0; i -= 1 {
				info := glyphs_at(buffer_out_info(self), i - 1)
				if info == nil {
					return false
				}
				if info.cluster != old_cluster {
					break
				}
				buffer_set_cluster(info, cluster, mask)
			}
			self.max_ops -= i32(self.out_len - i)
			if self.max_ops < 0 {
				self.successful = false
			}
		}
		return true
	}

	if self.idx + 1 < self.len {
		// Merge cluster forward.
		buffer_merge_clusters(self, self.idx, self.idx + 2)
	}
	return true
}

// Merges the clusters of the glyphs `filter` picks into their neighbors and
// deletes those glyphs, with their positions.
@(private)
buffer_delete_glyphs_inplace :: proc(self: ^Buffer, $filter: proc(info: ^Glyph_Info) -> bool) {
	// Merge clusters and delete filtered glyphs.
	// NOTE! We can't use out-buffer as we have positioning data.
	j := 0

	for i in 0 ..< self.len {
		slot := glyphs_at(self.info[:], i)
		if slot == nil {
			buffer_index_failed(self)
			break
		}
		info := slot^
		if filter(&info) {
			// Merge clusters.
			// Same logic as delete_glyph(), but for in-place removal

			cluster, mask := info.cluster, info.mask
			if next, ok := cluster_at(self.info[:], i + 1); ok && i + 1 < self.len && next == cluster {
				// Cluster survives; do nothing.
				continue
			}

			if j != 0 {
				// Merge cluster backward.
				old_cluster := cluster_at(self.info[:], j - 1) or_else cluster
				if cluster < old_cluster && self.max_ops >= 0 {
					kept, _ := glyphs_range(self.info[:], 0, j)
					#reverse for &kept_info in kept {
						if kept_info.cluster != old_cluster {
							break
						}
						buffer_set_cluster(&kept_info, cluster, mask)
						self.max_ops -= 1
					}
					if self.max_ops < 0 {
						self.successful = false
					}
				}
				continue
			}

			if i + 1 < self.len {
				// Merge cluster forward.
				buffer_merge_clusters(self, i, i + 2)
			}

			continue
		}

		if j != i {
			if to := glyphs_at(self.info[:], j); to != nil {
				to^ = info
			}
			if pos := glyphs_at(self.pos[:], i); pos != nil {
				if to := glyphs_at(self.pos[:], j); to != nil {
					to^ = pos^
				}
			}
		}

		j += 1
	}

	self.len = j
}

@(private)
buffer_unsafe_to_break :: proc(self: ^Buffer, start: Maybe(int), end: Maybe(int)) {
	buffer_set_glyph_flags(self, {.Unsafe_To_Break, .Unsafe_To_Concat}, start, end, true, nil)
}

// `start` and `end` are indices of the output.
@(private)
buffer_unsafe_to_break_in_outbuffer :: proc(self: ^Buffer, start: int, end: int) {
	assert(start <= end && end <= self.out_len)
	if end - start < 2 {
		return
	}
	cluster := buffer_infos_find_min_cluster(self, buffer_out_info(self), start, end, nil)
	buffer_infos_set_glyph_flags(
		self,
		true,
		start,
		end,
		cluster,
		transmute(Mask)Glyph_Flags{.Unsafe_To_Break, .Unsafe_To_Concat},
	)
}

@(private)
buffer_safe_to_insert_tatweel :: proc(self: ^Buffer, start: Maybe(int), end: Maybe(int)) {
	if .Produce_Safe_To_Insert_Tatweel not_in self.flags {
		buffer_unsafe_to_break(self, start, end)
		return
	}

	buffer_set_glyph_flags(self, {.Safe_To_Insert_Tatweel}, start, end, true, nil)
}

@(private = "file")
buffer_set_glyph_flags_impl :: proc(
	self: ^Buffer,
	mask: Mask,
	start: int,
	end: int,
	interior: bool,
	from_out_buffer: bool,
) {
	if !from_out_buffer || !self.have_output {
		if !interior {
			infos, _ := glyphs_range(self.info[:], start, end)
			for &info in infos {
				info.mask |= mask
			}
		} else {
			cluster := buffer_infos_find_min_cluster(self, self.info[:], start, end, nil)
			buffer_infos_set_glyph_flags(self, false, start, end, cluster, mask)
		}
	} else {
		// A font whose lookup mixes reverse and forward subtables can ask for a
		// range that ends before `idx`: no input glyph is flagged then, and
		// flagging the interior marks the buffer unsuccessful.
		if !interior {
			range_end := self.out_len
			out, _ := glyphs_range(buffer_out_info(self), start, range_end)
			for &info in out {
				info.mask |= mask
			}

			infos, _ := glyphs_range(self.info[:], self.idx, end)
			for &info in infos {
				info.mask |= mask
			}
		} else {
			cluster := buffer_infos_find_min_cluster(self, self.info[:], self.idx, end, nil)
			cluster = buffer_infos_find_min_cluster(self, buffer_out_info(self), start, self.out_len, cluster)

			out_len := self.out_len
			buffer_infos_set_glyph_flags(self, true, start, out_len, cluster, mask)
			buffer_infos_set_glyph_flags(self, false, self.idx, end, cluster, mask)
		}
	}
}

// Adds glyph flags in mask to infos with clusters between start and end.
// The start index will be from out-buffer if from_out_buffer is true.
// If interior is true, then the cluster having the minimum value is skipped.
@(private = "file")
buffer_set_glyph_flags :: proc(
	self: ^Buffer,
	flags: Glyph_Flags,
	start: Maybe(int),
	end: Maybe(int),
	interior: Maybe(bool),
	from_out_buffer: Maybe(bool),
) {
	// If the range is not specified, ie. whole buffer, allow it.
	// But if range *is* specified, reject if range is too large.
	range_start, has_start := start.?
	range_end, has_end := end.?
	// The cast rejects a range that ends before it starts as well.
	if has_start && has_end && uint(range_end - range_start) > 255 {
		return
	}

	start := start.? or_else 0
	end := min(end.? or_else self.len, self.len)
	interior := interior.? or_else false
	from_out_buffer := from_out_buffer.? or_else false

	if interior && !from_out_buffer && end - start < 2 {
		return
	}

	buffer_set_glyph_flags_impl(self, transmute(Mask)flags, start, end, interior, from_out_buffer)
}

@(private)
buffer_unsafe_to_concat :: proc(self: ^Buffer, start: Maybe(int), end: Maybe(int)) {
	if .Produce_Unsafe_To_Concat not_in self.flags {
		return
	}

	buffer_set_glyph_flags(self, {.Unsafe_To_Concat}, start, end, false, nil)
}

@(private)
buffer_unsafe_to_break_from_outbuffer :: proc(self: ^Buffer, start: Maybe(int), end: Maybe(int)) {
	buffer_set_glyph_flags(self, {.Unsafe_To_Break, .Unsafe_To_Concat}, start, end, true, true)
}

@(private)
buffer_unsafe_to_concat_from_outbuffer :: proc(self: ^Buffer, start: Maybe(int), end: Maybe(int)) {
	if .Produce_Unsafe_To_Concat not_in self.flags {
		return
	}

	buffer_set_glyph_flags(self, {.Unsafe_To_Concat}, start, end, false, true)
}

// Moves to output index `i`, copying input glyphs to the output or taking
// output glyphs back. Returns false when the buffer is unsuccessful.
@(private)
buffer_move_to :: proc(self: ^Buffer, i: int) -> bool {
	if !self.have_output {
		assert(i <= self.len)
		self.idx = i
		return true
	}

	if !self.successful {
		return false
	}

	assert(i <= self.out_len + (self.len - self.idx))

	if self.out_len < i {
		count := i - self.out_len
		if !buffer_make_room_for(self, count, count) {
			return false
		}

		self.max_ops -= i32(count)
		if self.max_ops < 0 {
			self.successful = false
			return false
		}

		buffer_copy_infos_to_out(self, self.idx, self.out_len, count)

		self.idx += count
		self.out_len += count
	} else if self.out_len > i {
		// Tricky part: rewinding...
		count := self.out_len - i

		// This will blow in our face if memory allocation fails later
		// in this same lookup...
		//
		// We used to shift with extra 32 items.
		// But that would leave empty slots in the buffer in case of allocation
		// failures.  See comments in shift_forward().  This can cause O(N^2)
		// behavior more severely than adding 32 empty slots can...
		if self.idx < count && !buffer_shift_forward(self, count - self.idx) {
			return false
		}

		assert(self.idx >= count)

		self.max_ops -= i32(count)
		if self.max_ops < 0 {
			self.successful = false
			return false
		}

		self.idx -= count
		self.out_len -= count

		buffer_copy_out_to_infos(self, self.out_len, self.idx, count)
	}

	return true
}

@(private, require_results)
buffer_ensure :: #force_inline proc(self: ^Buffer, size: int) -> bool {
	if size <= len(self.info) {
		return true
	}
	return buffer_enlarge(self, size)
}

@(private = "file", require_results)
buffer_enlarge :: proc(self: ^Buffer, size: int) -> bool {
	if size > self.max_len {
		self.successful = false
		return false
	}

	// `resize` alone allocates exactly `size`, and calls `memset` for each glyph
	// pushed.
	for len(self.info) < size {
		append(&self.info, Glyph_Info{})
	}
	for len(self.pos) < size {
		append(&self.pos, Glyph_Position{})
	}
	return true
}

@(private = "file", require_results)
buffer_make_room_for :: proc(self: ^Buffer, num_in: int, num_out: int) -> bool {
	if !buffer_ensure(self, self.out_len + num_out) {
		return false
	}

	if !self.have_separate_output && self.out_len + num_out > self.idx + num_in {
		// Also without `have_output`: a lookup that mixes reverse and forward
		// subtables outputs glyphs then.
		self.have_separate_output = true
		buffer_copy_infos_to_out(self, 0, 0, self.out_len)
	}

	return true
}

@(private = "file")
buffer_shift_forward :: proc(self: ^Buffer, count: int) -> bool {
	assert(self.have_output)
	if !buffer_ensure(self, self.len + count) {
		return false
	}

	self.max_ops -= i32(self.len - self.idx)
	if self.max_ops < 0 {
		self.successful = false
		return false
	}

	// Destination starts past the source; the inline copy runs
	// descending to keep memmove semantics on overlap.
	moved := self.len - self.idx
	window, ok := glyphs_range(self.info[:], self.idx, self.len + count)
	if !ok {
		buffer_index_failed(self)
		return false
	}
	if moved < BUFFER_SMALL_COPY {
		#reverse for info, i in window[:moved] {
			window[count + i] = info
		}
	} else {
		copy(window[count:], window[:moved])
	}

	gap, _ := glyphs_range(window, moved, count)
	slice.zero(gap)

	self.len += count
	self.idx += count

	return true
}

// Sorts `info[start:end]` stably, `cmp(a, b)` telling that `a` goes after `b`,
// and merges the clusters each move crosses.
@(private)
buffer_sort :: proc(self: ^Buffer, start: int, end: int, $cmp: proc(a, b: ^Glyph_Info) -> bool) {
	assert(!self.have_positions)

	for i in start + 1 ..< end {
		slot := glyphs_at(self.info[:], i)
		if slot == nil {
			buffer_index_failed(self)
			return
		}
		item := slot^
		j := i
		for j > start {
			prev := glyphs_at(self.info[:], j - 1)
			if prev == nil || !cmp(prev, &item) {
				break
			}
			j -= 1
		}

		if i == j {
			continue
		}

		// Move item i to occupy place for item j, shift what's in between.
		buffer_merge_clusters(self, j, i + 1)
		if moved, ok := glyphs_range(self.info[:], j, i + 1); ok {
			last := moved[i - j]
			copy(moved[1:], moved[:i - j])
			moved[0] = last
		}
	}
}

@(private)
buffer_set_cluster :: proc(info: ^Glyph_Info, cluster: u32, mask: Mask) {
	if info.cluster != cluster {
		glyph_flags := transmute(Mask)GLYPH_FLAGS_ALL
		info.mask = (info.mask &~ glyph_flags) | (mask & glyph_flags)
	}

	info.cluster = cluster
}

// Charges `count` operations to the work limit, failing the buffer once it is
// spent. Returns false then.
@(private)
buffer_charge_ops :: #force_inline proc(self: ^Buffer, count: int) -> bool {
	self.max_ops = intrinsics.saturating_sub(self.max_ops, i32(min(count, int(max(i32)))))
	if self.max_ops < 0 {
		self.successful = false
		return false
	}
	return true
}

// Charges `count` operations without a branch, marking the buffer unsuccessful
// once the budget is spent. Unlike `buffer_charge_ops` it has no result to exit
// early on, so the hot matching loops stay branchless; the loops that repeat
// walks check `successful` to stop.
@(private)
buffer_spend_ops :: #force_inline proc(self: ^Buffer, count: int) {
	self.max_ops = intrinsics.saturating_sub(self.max_ops, i32(min(count, int(max(i32)))))
	self.successful &= self.max_ops >= 0
}

// Called around `shape`.
@(private)
buffer_enter :: proc(self: ^Buffer) {
	self.serial = 0
	self.scratch_flags = {}

	if max_len, overflowed := intrinsics.overflow_mul(self.len, BUFFER_MAX_LEN_FACTOR); !overflowed {
		self.max_len = max(max_len, BUFFER_MAX_LEN_MIN)
	}

	// The product can exceed 32 bits; clamp it before narrowing.
	ops := i64(self.len) * i64(BUFFER_MAX_OPS_FACTOR)
	self.max_ops = i32(clamp(ops, i64(BUFFER_MAX_OPS_MIN), i64(BUFFER_MAX_OPS_DEFAULT)))
}

// Called around `shape`.
@(private)
buffer_leave :: proc(self: ^Buffer) {
	self.max_len = BUFFER_MAX_LEN_DEFAULT
	self.max_ops = BUFFER_MAX_OPS_DEFAULT
	self.serial = 0
}

@(private)
buffer_infos_find_min_cluster :: proc(
	self: ^Buffer,
	info: []Glyph_Info,
	start: int,
	end: int,
	cluster: Maybe(u32),
) -> u32 {
	cluster := cluster.? or_else max(u32)

	if start == end {
		return cluster
	}

	infos, ok := glyphs_range(info, start, end)
	if !ok {
		return cluster
	}
	if !cluster_level_is_monotone(cluster_level_make(self.cluster_level)) {
		for glyph_info in infos {
			cluster = min(cluster, glyph_info.cluster)
		}
	}

	first := infos[0].cluster
	last := infos[len(infos) - 1].cluster
	return min(cluster, first, last)
}

@(private)
buffer_infos_set_glyph_flags :: #force_inline proc(
	self: ^Buffer,
	out_info: bool,
	start: int,
	end: int,
	cluster: u32,
	mask: Mask,
) {
	if start == end {
		return
	}

	// Charged as in HarfBuzz's hb_buffer_t::_infos_set_glyph_flags().
	self.max_ops -= i32(end - start)
	if self.max_ops < 0 {
		self.successful = false
	}

	cluster_level := self.cluster_level

	infos := buffer_out_info(self) if out_info else self.info[:]
	if !set_cluster_flags(infos, cluster_level, start, end, cluster, mask) {
		buffer_index_failed(self)
	}
}

// The end of the syllable starting at `start`, at most `MAX_SYLLABLE_LENGTH`
// glyphs on; `start` itself at the end of the buffer.
@(private)
buffer_next_syllable :: proc(self: ^Buffer, start: int) -> int {
	if start >= self.len {
		return start
	}

	end := start + min(self.len - start, MAX_SYLLABLE_LENGTH)
	infos, ok := glyphs_range(self.info[:], start, end)
	if !ok {
		return end
	}
	syllable := glyph_info_syllable(&infos[0])
	count := 0
	for &info in infos {
		if glyph_info_syllable(&info) != syllable {
			break
		}
		count += 1
	}
	return start + count
}

@(private)
buffer_allocate_lig_id :: proc(self: ^Buffer) -> u8 {
	lig_id := buffer_next_serial(self) & 0x07

	if lig_id == 0 {
		lig_id = buffer_allocate_lig_id(self)
	}

	return lig_id
}

@(private = "file")
cluster_group :: proc(a, b: ^Glyph_Info) -> bool {
	return a.cluster == b.cluster
}

// Sets `mask` on the glyphs in `start..<end` outside `cluster`, as far as the
// cluster level allows.
@(private = "file")
set_cluster_flags :: #force_inline proc(
	infos: []Glyph_Info,
	cluster_level: Cluster_Level_Code,
	start: int,
	end: int,
	cluster: u32,
	mask: Mask,
) -> (
	ok: bool,
) {
	cluster_first := cluster_at(infos, start) or_return
	cluster_last := cluster_at(infos, end - 1) or_return

	if !cluster_level_is_monotone(cluster_level_make(cluster_level)) ||
	   (cluster != cluster_first && cluster != cluster_last) {
		flagged := glyphs_range(infos, start, end) or_return
		for &info in flagged {
			if info.cluster != cluster {
				info.mask |= mask
			}
		}
		return true
	}

	// Monotone clusters
	if cluster == cluster_first {
		for i := end; start < i; i -= 1 {
			info := glyphs_at(infos, i - 1)
			if info == nil {
				return false
			}
			if info.cluster == cluster_first {
				break
			}
			if cluster != info.cluster {
				info.mask |= mask
			}
		}
	} else {
		for i in start ..< end {
			info := glyphs_at(infos, i)
			if info == nil {
				return false
			}
			if info.cluster == cluster_last {
				break
			}
			if cluster != info.cluster {
				info.mask |= mask
			}
		}
	}
	return true
}

// The end of the cluster starting at `start`. The top of this file has the loop.
@(private)
buffer_next_cluster :: proc(self: ^Buffer, start: int) -> int {
	return buffer_group_end(self, start, cluster_group)
}

// The end of the grapheme starting at `start`.
@(private)
buffer_next_grapheme :: proc(self: ^Buffer, start: int) -> int {
	return buffer_group_end(self, start, grapheme_group)
}

// The glyph (or position) at `i`; nil when `i` is outside `items`. Borrowed:
// valid as long as `items`.
@(private = "file")
glyphs_at :: #force_inline proc "contextless" (items: []$T, i: int) -> ^T {
	if i < 0 || i >= len(items) {
		return nil
	}
	return &items[i]
}

// `items[start:end]`; false when it reaches outside `items`. Borrowed: valid as
// long as `items`.
@(private = "file")
glyphs_range :: #force_inline proc "contextless" (items: []$T, start: int, end: int) -> (glyphs: []T, ok: bool) {
	if start < 0 || start > end || end > len(items) {
		return nil, false
	}
	return items[start:end], true
}

// The cluster of the glyph at `i`; false when `i` is outside `infos`.
@(private = "file")
cluster_at :: #force_inline proc "contextless" (infos: []Glyph_Info, i: int) -> (cluster: u32, ok: bool) {
	info := glyphs_at(infos, i)
	if info == nil {
		return 0, false
	}
	return info.cluster, true
}

// The least cluster of `infos[start:end]`; false when the range is empty or
// reaches outside `infos`.
@(private = "file")
min_cluster :: proc "contextless" (infos: []Glyph_Info, start: int, end: int) -> (cluster: u32, ok: bool) {
	glyphs := glyphs_range(infos, start, end) or_return
	if len(glyphs) == 0 {
		return 0, false
	}
	cluster = glyphs[0].cluster
	for info in glyphs[1:] {
		cluster = min(cluster, info.cluster)
	}
	return cluster, true
}
