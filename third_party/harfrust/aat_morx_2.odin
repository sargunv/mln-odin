package mln_third_party_harfrust

// Applying `morx` and `mort` tables: the chains' feature flags, the
// state-machine driver, the rearrangement, contextual, ligature,
// noncontextual and insertion subtables, and the subtable caches. The types and
// constants are in aat_morx.odin.
//
// The driver is generic over the two tables and the kinds of subtable, and
// reaches what differs through proc groups, which derive_gen writes from the
// `// impl(..)` markers: `morph_chain_*`, `morph_state_table_*`,
// `driver_context_*`, `contextual_actions_*`, `insertion_payload_*` and
// `ligature_actions_*`.

import "base:intrinsics"
import "core:slice"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// ---- Chains ----

// impl(MorphChain)
@(private)
morx_chain_default_flags :: proc(self: ^read_fonts.Morx_Chain) -> u32 {
	return read_fonts.morx_chain_default_flags(self)
}

// impl(MorphChain)
@(private)
morx_chain_feature_count :: proc(self: ^read_fonts.Morx_Chain) -> int {
	return len(read_fonts.morx_chain_features(self))
}

// impl(MorphChain)
@(private)
morx_chain_for_each_feature :: proc(
	self: ^read_fonts.Morx_Chain,
	f: proc(feature_type: u16, feature_setting: u16, enable_flags: u32, disable_flags: u32, data: ^$D),
	data: ^D,
) {
	for feature in read_fonts.morx_chain_features(self) {
		f(
			read_fonts.morx_feature_feature_type(feature),
			read_fonts.morx_feature_feature_settings(feature),
			read_fonts.morx_feature_enable_flags(feature),
			read_fonts.morx_feature_disable_flags(feature),
			data,
		)
	}
}

// impl(MorphChain)
@(private)
mort_chain_default_flags :: proc(self: ^read_fonts.Mort_Chain) -> u32 {
	return read_fonts.mort_chain_default_flags(self)
}

// impl(MorphChain)
@(private)
mort_chain_feature_count :: proc(self: ^read_fonts.Mort_Chain) -> int {
	return len(read_fonts.mort_chain_features(self))
}

// impl(MorphChain)
@(private)
mort_chain_for_each_feature :: proc(
	self: ^read_fonts.Mort_Chain,
	f: proc(feature_type: u16, feature_setting: u16, enable_flags: u32, disable_flags: u32, data: ^$D),
	data: ^D,
) {
	for feature in read_fonts.mort_chain_features(self) {
		f(
			read_fonts.mort_feature_feature_type(feature),
			read_fonts.mort_feature_feature_settings(feature),
			read_fonts.mort_feature_enable_flags(feature),
			read_fonts.mort_feature_disable_flags(feature),
			data,
		)
	}
}

// Appends to `map_` each chain's flags for the features `builder` holds now.
// Returns false when the font has neither table.
// HB: Chain::compile_flags
@(private)
compile_flags :: proc(aat: ^Aat_Data, builder: ^Aat_Map_Builder, map_: ^Aat_Map) -> (ok: bool) {
	if morx, has_morx := &aat.tables.morx.?; has_morx {
		chains := read_fonts.morx_chains(morx)
		count := 0
		counted := read_fonts.var_len_array_iter(&chains)
		for _ in read_fonts.var_len_array_iter_next(&counted) {
			count += 1
		}
		resize_chain_flags(map_, count)
		i := 0
		it := read_fonts.var_len_array_iter(&chains)
		for chain, err in read_fonts.var_len_array_iter_next(&it) {
			// Charge every chain the iterator yields, even one too malformed to
			// parse, so a run of unparseable chains cannot make map compilation
			// quadratic in the number of ranges without spending any budget.
			budget_spend(&map_.budget, 1, 1)
			chain := chain
			if err == nil {
				compile_chain(&chain, aat, &map_.chain_flags[i], builder, &map_.budget)
			}
			i += 1
		}
	} else {
		mort := (&aat.tables.mort.?) or_return
		chains := read_fonts.mort_chains(mort)
		count := 0
		counted := read_fonts.var_len_array_iter(&chains)
		for _ in read_fonts.var_len_array_iter_next(&counted) {
			count += 1
		}
		resize_chain_flags(map_, count)
		i := 0
		it := read_fonts.var_len_array_iter(&chains)
		for chain, err in read_fonts.var_len_array_iter_next(&it) {
			// Charge every chain the iterator yields, even one too malformed to
			// parse, so a run of unparseable chains cannot make map compilation
			// quadratic in the number of ranges without spending any budget.
			budget_spend(&map_.budget, 1, 1)
			chain := chain
			if err == nil {
				compile_chain(&chain, aat, &map_.chain_flags[i], builder, &map_.budget)
			}
			i += 1
		}
	}

	return true
}

// Whether a feature type and setting were requested.
@(private = "file")
has_feature :: proc(builder: ^Aat_Map_Builder, kind: u16, setting: u16) -> bool {
	_, found := slice.binary_search_by(
		builder.current_features[:],
		[2]u16{kind, setting},
		proc(probe: Aat_Map_Feature_Info, key: [2]u16) -> slice.Ordering {
			if probe.kind != key[0] {
				return slice.cmp(probe.kind, key[0])
			}
			return slice.cmp(probe.setting, key[1])
		},
	)
	return found
}

// Whether a language tag setting matches the requested language.
@(private = "file")
language_matches :: proc(aat: ^Aat_Data, builder: ^Aat_Map_Builder, setting: u16) -> bool {
	if setting == 0 {
		return false
	}
	ltag := (&aat.tables.ltag.?) or_return
	// Index the record array directly: `ltag_tag_indices` slices and validates
	// every preceding string, and this runs once per language-tag feature entry
	// of every chain.
	ranges := read_fonts.ltag_tag_ranges(ltag)
	index := int(setting) - 1
	if index >= len(ranges) {
		return false
	}
	start := int(read_fonts.ft_string_range_offset(ranges[index]))
	end := start + int(read_fonts.ft_string_range_length(ranges[index]))
	bytes := read_fonts.ltag_offset_data(ltag).bytes
	if end > len(bytes) {
		return false
	}
	return language_matches_raw(bytes[start:end], &builder.language.? or_else nil)
}

// Gives `map_` flags for `count` chains, empty ones for those it adds.
@(private = "file")
resize_chain_flags :: proc(map_: ^Aat_Map, count: int) {
	for len(map_.chain_flags) > count {
		delete(pop(&map_.chain_flags))
	}
	for len(map_.chain_flags) < count {
		append(&map_.chain_flags, make([dynamic]Range_Flags, map_.allocator))
	}
}

@(private = "file")
compile_chain :: proc(
	chain: ^$C,
	aat: ^Aat_Data,
	chain_flags: ^[dynamic]Range_Flags,
	builder: ^Aat_Map_Builder,
	budget: ^i64,
) {
	// Charge this chain's feature records; the caller charges the base
	// per-chain cost for every chain it visits and stops compiling further
	// ranges once the map's budget is exhausted.
	budget_spend(budget, 1, i64(morph_chain_feature_count(chain)))

	Env :: struct {
		flags:   u32,
		aat:     ^Aat_Data,
		builder: ^Aat_Map_Builder,
	}
	env := Env{morph_chain_default_flags(chain), aat, builder}
	morph_chain_for_each_feature(
		chain,
		proc(feature_type: u16, feature_setting: u16, enable_flags: u32, disable_flags: u32, env: ^Env) {
			// Check whether this type/setting pair was requested in the map,
			// and if so, apply its flags.
			applies: bool
			if has_feature(env.builder, feature_type, feature_setting) {
				applies = true
			} else if feature_type == u16(FEATURE_TYPE_LETTER_CASE) &&
			   feature_setting == u16(FEATURE_SELECTOR_SMALL_CAPS) {
				// Deprecated. https://github.com/harfbuzz/harfbuzz/issues/1342
				applies = has_feature(
					env.builder,
					u16(FEATURE_TYPE_LOWER_CASE),
					u16(FEATURE_SELECTOR_LOWER_CASE_SMALL_CAPS),
				)
			} else if feature_type == u16(FEATURE_TYPE_LANGUAGE_TAG_TYPE) {
				applies = language_matches(env.aat, env.builder, feature_setting)
			}
			if applies {
				env.flags &= disable_flags
				env.flags |= enable_flags
			}
		},
		&env,
	)

	// Ranges are compiled in order and are contiguous. Extend the last
	// entry instead of starting a new one when this chain does not tell
	// the two ranges apart; the map would otherwise hold one entry per
	// chain per range, a product the font and the caller's features do
	// not bound. Consumers only read flags per cluster, so this is
	// output-equivalent.
	if n := len(chain_flags); n > 0 && chain_flags[n - 1].flags == env.flags {
		chain_flags[n - 1].cluster_last = u32(builder.range_last)
		return
	}
	// Stored ranges cost memory; charge them more than visited ones.
	budget_spend(budget, 16, 1)
	append(
		chain_flags,
		Range_Flags {
			flags = env.flags,
			cluster_first = u32(builder.range_first),
			cluster_last = u32(builder.range_last),
		},
	)
}

// Applies the font's `morx` table, or else its `mort`, to the context's
// buffer. Returns false when the font has neither.
// HB: Chain::apply
@(private)
morx_apply :: proc(c_: ^Aat_Apply_Context, map_: ^Aat_Map) -> (ok: bool) {
	buffer_unsafe_to_concat(c_.buffer, nil, nil)

	aat_apply_context_setup_buffer_glyph_set(c_)

	aat := c_.layout.aat
	cache := aat_data_morx_cache(aat) if aat.tables.morx != nil else aat_data_mort_cache(aat)
	if cache == nil {
		return false
	}
	aat_apply_context_setup_buffer_digest(c_, len(cache.descriptors))
	return apply_table(c_, map_, &cache.safe_to_break, cache.subtables[:], cache.descriptors[:])
}

// Applies every subtable whose chain flags, direction and glyphs match.
@(private)
apply_table :: proc(
	c_: ^Aat_Apply_Context,
	map_: ^Aat_Map,
	safe_to_break: ^Safe_To_Break_Accel,
	subtable_caches: []Morph_Subtable_Cache,
	descriptors: []Morph_Subtable_Descriptor,
) -> (
	ok: bool,
) {
	last_chain_index := max(u32)
	chain_flags: []Range_Flags
	has_chain_flags := false

	for &desc, subtable_idx in descriptors {
		if desc.chain_index != last_chain_index {
			// Chain boundary: restore buffer order, load this chain's flags.
			if c_.buffer_is_reversed {
				aat_apply_context_reverse_buffer(c_)
			}
			last_chain_index = desc.chain_index
			has_chain_flags = int(desc.chain_index) < len(map_.chain_flags)
			chain_flags = map_.chain_flags[desc.chain_index][:] if has_chain_flags else nil
		}
		if !has_chain_flags {
			continue
		}
		c_.range_flags = chain_flags

		if len(chain_flags) == 1 && (desc.sub_feature_flags & chain_flags[0].flags == 0) {
			continue
		}

		coverage := desc.coverage
		is_all_directions := coverage & 0x2000_0000 != 0
		is_vertical := coverage & 0x8000_0000 != 0
		if !is_all_directions && direction_is_vertical(c_.buffer.direction) != is_vertical {
			continue
		}

		subtable_cache := &subtable_caches[subtable_idx]
		c_.subtable_flags = desc.sub_feature_flags
		c_.first_set = &subtable_cache.glyph_set
		c_.first_digest = subtable_cache.glyph_digest
		c_.second_set = &subtable_cache.second_set.? or_else nil
		c_.second_set_gates = c_.second_set != nil
		c_.machine_class_cache = &subtable_cache.class_cache
		c_.start_end_safe_to_break = subtable_cache.start_end_safe_to_break
		c_.safe_to_break = safe_to_break_accel_subtable(safe_to_break, subtable_cache.safe_to_break) or_return

		if !aat_apply_context_buffer_intersects_machine(c_) || !aat_apply_context_buffer_intersects_second(c_) {
			continue
		}

		// Buffer contents is always in logical direction.  Determine if
		// we need to reverse before applying this subtable.  We reverse
		// back after if we did reverse indeed.
		//
		// See the coverage bits table in the `morx` spec for the meaning
		// of is_logical/is_backwards here.
		is_logical := coverage & 0x1000_0000 != 0
		is_backwards := coverage & 0x4000_0000 != 0
		reverse := is_backwards if is_logical else is_backwards != direction_is_backward(c_.buffer.direction)

		if reverse != c_.buffer_is_reversed {
			aat_apply_context_reverse_buffer(c_)
		}

		if parsed, readable := &subtable_cache.kind.?; readable {
			switch &kind in parsed {
			case read_fonts.Morx_Subtable_Kind:
				apply_morx_subtable(&kind, c_)
			case read_fonts.Mort_Subtable_Kind:
				apply_mort_subtable(&kind, c_)
			}
		}

		if !c_.buffer.successful {
			break
		}
	}
	if c_.buffer_is_reversed {
		aat_apply_context_reverse_buffer(c_)
	}

	return true
}

// ---- State tables ----

// The number of classes that can have entries in the machine at the start of
// `data`.
// impl(MorphStateTable)
@(private)
extended_state_table_n_classes :: proc(self: ^read_fonts.Extended_State_Table($T), data: []u8) -> int {
	return extended_class_count(self.n_classes, data)
}

// impl(MorphStateTable)
@(private)
extended_state_table_class :: proc(
	self: ^read_fonts.Extended_State_Table($T),
	glyph_id: font_types.Glyph_Id,
) -> (
	class: u16,
	err: read_fonts.Read_Error,
) {
	return read_fonts.extended_state_table_class(self, glyph_id)
}

// impl(MorphStateTable)
@(private)
extended_state_table_entry :: proc(
	self: ^read_fonts.Extended_State_Table($T),
	state: i32,
	class: u16,
) -> (
	entry: read_fonts.State_Entry(T),
	err: read_fonts.Read_Error,
) {
	return read_fonts.extended_state_table_entry(self, state, class)
}

// Inserts each glyph whose class is in `classes` into `glyphs`, as
// `state_table_collect_glyphs_filtered` does for the other table.
// impl(MorphStateTable)
@(private)
extended_state_table_collect_glyphs_filtered :: proc(
	self: ^read_fonts.Extended_State_Table($T),
	glyphs: ^read_fonts.U32_Set,
	num_glyphs: u32,
	classes: ^read_fonts.U32_Set,
) {
	typed_lookup_collect_glyphs_filtered(&self.class_table, glyphs, num_glyphs, class_in_set, classes)
}

// impl(MorphStateTable)
@(private)
extended_state_table_collect_second_glyphs :: proc(
	self: ^read_fonts.Extended_State_Table($T),
	num_glyphs: u32,
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	allocator := context.allocator,
) -> (
	glyphs: read_fonts.U32_Set,
	ok: bool,
) {
	return collect_second_glyphs(self, num_glyphs, is_actionable, allocator)
}

// impl(MorphStateTable)
@(private)
extended_state_table_build_safe_to_break :: proc(
	self: ^read_fonts.Extended_State_Table($T),
	accel: ^Safe_To_Break_Accel,
	data: []u8,
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	can_advance: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
) -> Safe_To_Break_Subtable {
	return safe_to_break_accel_build_extended(accel, self, data, is_actionable, can_advance)
}

// impl(MorphStateTable)
@(private)
state_table_n_classes :: proc(self: ^read_fonts.State_Table($T), data: []u8) -> int {
	return self.n_classes
}

// impl(MorphStateTable)
@(private)
state_table_class :: proc(
	self: ^read_fonts.State_Table($T),
	glyph_id: font_types.Glyph_Id,
) -> (
	class: u16,
	err: read_fonts.Read_Error,
) {
	raw := u32(glyph_id)
	if raw > u32(max(u16)) {
		return 0, read_fonts.Read_Error_Out_Of_Bounds{}
	}
	legacy := read_fonts.state_table_class(self, font_types.Glyph_Id16(u16(raw))) or_return
	return u16(legacy), nil
}

// impl(MorphStateTable)
@(private)
state_table_entry :: proc(
	self: ^read_fonts.State_Table($T),
	state: i32,
	class: u16,
) -> (
	entry: read_fonts.State_Entry(T),
	err: read_fonts.Read_Error,
) {
	legacy := u8(class) if class <= u16(max(u8)) else read_fonts.CLASS_OUT_OF_BOUNDS
	return read_fonts.state_table_entry(self, state, legacy)
}

// impl(MorphStateTable)
@(private)
state_table_collect_glyphs_filtered :: proc(
	self: ^read_fonts.State_Table($T),
	glyphs: ^read_fonts.U32_Set,
	num_glyphs: u32,
	classes: ^read_fonts.U32_Set,
) {
	first_glyph, mapped := self.class_first_glyph, self.class_array
	for class, i in mapped {
		glyph := intrinsics.saturating_add(u32(first_glyph), u32(i))
		if glyph < num_glyphs && read_fonts.u32_set_contains(classes, u32(class)) {
			read_fonts.u32_set_insert(glyphs, glyph)
		}
	}
}

// Never `ok`: `collect_second_glyphs` can't follow a legacy machine's negative
// states.
// impl(MorphStateTable)
@(private)
state_table_collect_second_glyphs :: proc(
	self: ^read_fonts.State_Table($T),
	num_glyphs: u32,
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	allocator := context.allocator,
) -> (
	glyphs: read_fonts.U32_Set,
	ok: bool,
) {
	return {}, false
}

// impl(MorphStateTable)
@(private)
state_table_build_safe_to_break :: proc(
	self: ^read_fonts.State_Table($T),
	accel: ^Safe_To_Break_Accel,
	data: []u8,
	is_actionable: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
	can_advance: proc(entry: ^read_fonts.State_Entry(T)) -> bool,
) -> Safe_To_Break_Subtable {
	return safe_to_break_accel_build_legacy(accel, self, is_actionable, can_advance)
}

@(private = "file")
get_morph_class :: proc(machine: ^$M, glyph_id: font_types.Glyph_Id, cache: ^Class_Cache) -> u16 {
	if class, ok := cache_get(cache, u32(glyph_id)); ok {
		return u16(class)
	}
	class, err := morph_state_table_class(machine, glyph_id)
	if err != nil {
		class = u16(read_fonts.CLASS_OUT_OF_BOUNDS)
	}
	cache_set(cache, u32(glyph_id), u32(class))
	return class
}

// Adds to `glyphs` those that can take the machine at the start of `data` out
// of its start state. `Ctx` is the subtable's driver context type.
@(private)
collect_initial_glyphs :: proc($Ctx: typeid, machine: ^$M, data: []u8, glyphs: ^read_fonts.U32_Set, num_glyphs: u32) {
	classes := read_fonts.u32_set_empty(context.temp_allocator)
	defer read_fonts.u32_set_destroy(&classes)

	// Classes are u16 values, so columns past 0x10000 are unreachable.
	for i in 0 ..< morph_state_table_n_classes(machine, data) {
		if entry, err := morph_state_table_entry(machine, START_OF_TEXT, u16(i)); err == nil {
			if entry.new_state == START_OF_TEXT &&
			   !driver_context_is_action_initiable(Ctx, &entry) &&
			   !driver_context_is_actionable(Ctx, &entry) {
				continue
			}
			read_fonts.u32_set_insert(&classes, u32(i))
		}
	}

	// And glyphs in those classes.

	if read_fonts.u32_set_contains(&classes, u32(read_fonts.CLASS_DELETED_GLYPH)) {
		read_fonts.u32_set_insert(glyphs, DELETED_GLYPH)
	}

	morph_state_table_collect_glyphs_filtered(machine, glyphs, num_glyphs, &classes)
}

// A bit for each of the first 64 states: set when the end of the text
// triggers no action in it.
@(private)
morph_collect_start_end_safe_to_break :: proc($Ctx: typeid, machine: ^$M) -> u64 {
	result := u64(0)
	for state in 0 ..< i32(64) {
		entry, err := morph_state_table_entry(machine, state, u16(read_fonts.CLASS_END_OF_TEXT))
		if err != nil || !driver_context_is_actionable(Ctx, &entry) {
			result |= 1 << uint(state)
		}
	}
	return result
}

// ---- The state-machine driver ----

// The index of the range that holds `cluster`, given the range of
// the previous glyph. The ranges are sorted and contiguous; the first starts
// at zero and the last ends at `FEATURE_GLOBAL_END`.
@(private)
range_for_cluster :: #force_inline proc(range_flags: []Range_Flags, range: int, cluster: u32) -> int {
	// Monotone clusters stay in the range or move to a neighbour. Clusters
	// need not be monotone, though (non-monotone cluster levels, or caller
	// supplied cluster values): search for a far range, don't walk to it.
	range := range
	for _ in 0 ..< 4 {
		if cluster < range_flags[range].cluster_first {
			range -= 1
		} else if cluster > range_flags[range].cluster_last {
			range += 1
		} else {
			return range
		}
	}
	low, high := 0, len(range_flags)
	for low < high {
		middle := (low + high) / 2
		if range_flags[middle].cluster_last < cluster {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

// Runs `machine` over the buffer; `c_` is the subtable's driver context.
// Returns false when an index fell outside the buffer.
@(private)
drive :: proc(machine: ^$M, c_: ^$Ctx, ac: ^Aat_Apply_Context) -> (ok: bool) {
	if !driver_context_in_place(Ctx) {
		buffer_clear_output(ac.buffer)
	}

	state := START_OF_TEXT
	range_flags := ac.range_flags.? or_else nil
	// If there's only one range, we already checked the flag.
	last_range: Maybe(int) = 0 if len(range_flags) > 1 else nil
	// Condition 3 below, precomputed for the start-of-text state: no
	// end-of-text action can fire if we stop while in the start state.
	start_state_safe_to_break_eot := (ac.start_end_safe_to_break & (1 << uint(START_OF_TEXT))) != 0
	ac.buffer.idx = 0
	drive: for {
		// `apply_noncontextual` has a copy of this block. Keep them in sync.
		if last, has_last := &last_range.?; has_last {
			range := last^
			if ac.buffer.idx < ac.buffer.len {
				cur := buffer_cur(ac.buffer, 0)
				if cur == nil {
					return false
				}
				range = range_for_cluster(range_flags, range, cur.cluster)
				last^ = range
			}

			if range_flags[range].flags & ac.subtable_flags == 0 {
				if ac.buffer.idx == ac.buffer.len || !ac.buffer.successful {
					break drive
				}

				state = START_OF_TEXT

				buffer_next_glyph(ac.buffer)
				continue drive
			}
		}

		class := u16(read_fonts.CLASS_END_OF_TEXT)
		if ac.buffer.idx < ac.buffer.len {
			cur := buffer_cur(ac.buffer, 0)
			if cur == nil {
				return false
			}
			class = get_morph_class(machine, glyph_info_as_glyph(cur), ac.machine_class_cache)
		}

		entry, entry_err := morph_state_table_entry(machine, state, class)
		if entry_err != nil {
			break drive
		}

		next_state := entry.new_state

		// Fast path for when transitioning from start-state to start-state with
		// no action and advancing. Do so as long as the class remains the same.
		// This is common with runs of non-actionable glyphs.
		if last_range == nil &&
		   state == START_OF_TEXT &&
		   next_state == START_OF_TEXT &&
		   start_state_safe_to_break_eot &&
		   !driver_context_is_actionable(Ctx, &entry) &&
		   driver_context_can_advance(Ctx, &entry) {
			old_class := class
			for {
				_ = driver_context_transition(c_, &entry, ac)
				if ac.buffer.idx >= ac.buffer.len || !ac.buffer.successful {
					break drive
				}
				buffer_next_glyph(ac.buffer)

				new_class := u16(read_fonts.CLASS_END_OF_TEXT)
				if ac.buffer.idx < ac.buffer.len {
					cur := buffer_cur(ac.buffer, 0)
					if cur == nil {
						return false
					}
					new_class = get_morph_class(machine, glyph_info_as_glyph(cur), ac.machine_class_cache)
				}
				if new_class != old_class {
					break
				}
			}
			if ac.buffer.idx >= ac.buffer.len || !ac.buffer.successful {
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
			end_entry, end_err := morph_state_table_entry(machine, state, u16(read_fonts.CLASS_END_OF_TEXT))
			end_of_text_safe = end_err != nil || !driver_context_is_actionable(Ctx, &end_entry)
		} else if state < 64 {
			end_of_text_safe = ac.start_end_safe_to_break & (u64(1) << uint(state)) != 0
		} else {
			end_of_text_safe = safe_to_break_eot_safe_high(&ac.safe_to_break, state)
		}

		// 1; 2a, 2b, then 2c, 2c', 2c"; 3.
		is_safe_to_break :=
			!driver_context_is_actionable(Ctx, &entry) &&
			(state == START_OF_TEXT ||
					(!driver_context_can_advance(Ctx, &entry) && next_state == START_OF_TEXT) ||
					safe_to_break_wouldbe_matches(
						&ac.safe_to_break,
						class,
						next_state,
						driver_context_can_advance(Ctx, &entry),
					)) &&
			end_of_text_safe

		if !is_safe_to_break && buffer_backtrack_len(ac.buffer) > 0 && ac.buffer.idx < ac.buffer.len {
			buffer_unsafe_to_break_from_outbuffer(ac.buffer, buffer_backtrack_len(ac.buffer) - 1, ac.buffer.idx + 1)
		}

		_ = driver_context_transition(c_, &entry, ac)

		state = next_state

		if ac.buffer.idx >= ac.buffer.len || !ac.buffer.successful {
			break drive
		}

		if !advance_state_machine(ac.buffer, driver_context_can_advance(Ctx, &entry)) {
			break drive
		}
	}

	if !driver_context_in_place(Ctx) {
		buffer_sync(ac.buffer)
	}
	return true
}

@(private = "file")
apply_morx_subtable :: proc(kind: ^read_fonts.Morx_Subtable_Kind, ac: ^Aat_Apply_Context) {
	switch &table in kind {
	case read_fonts.Extended_State_Table(read_fonts.No_Payload):
		c_: Rearrangement_Ctx
		if !drive(&table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Morx_Contextual_Subtable:
		c_ := Contextual_Ctx(read_fonts.Morx_Contextual_Subtable) {
			table = table,
		}
		if !drive(&table.state_table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Morx_Ligature_Subtable:
		c_ := Ligature_Ctx(read_fonts.Morx_Ligature_Subtable) {
			table = table,
		}
		if !drive(&table.state_table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Lookup_U16:
		if !apply_noncontextual(&table, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Morx_Insertion_Subtable:
		c_ := Insertion_Ctx {
			glyphs = table.glyphs,
		}
		if !drive(&table.state_table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	}
}

@(private = "file")
apply_mort_subtable :: proc(kind: ^read_fonts.Mort_Subtable_Kind, ac: ^Aat_Apply_Context) {
	switch &table in kind {
	case read_fonts.State_Table(read_fonts.No_Payload):
		c_: Rearrangement_Ctx
		if !drive(&table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Mort_Contextual_Subtable:
		c_ := Contextual_Ctx(read_fonts.Mort_Contextual_Subtable) {
			table = table,
		}
		if !drive(&table.state_table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Mort_Ligature_Subtable:
		c_ := Ligature_Ctx(read_fonts.Mort_Ligature_Subtable) {
			table = table,
		}
		if !drive(&table.state_table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Lookup_U16:
		if !apply_noncontextual(&table, ac) {
			buffer_index_failed(ac.buffer)
		}
	case read_fonts.Mort_Insertion_Subtable:
		c_ := Insertion_Ctx {
			glyphs = table.glyphs,
		}
		if !drive(&table.state_table, &c_, ac) {
			buffer_index_failed(ac.buffer)
		}
	}
}

@(private = "file")
apply_noncontextual :: proc(lookup: ^read_fonts.Lookup_U16, ac: ^Aat_Apply_Context) -> (ok: bool) {
	range_flags := ac.range_flags.? or_else nil
	// If there's only one range, we already checked the flag.
	last_range: Maybe(int) = 0 if len(range_flags) > 1 else nil

	count := ac.buffer.len
	for i in 0 ..< count {
		// `drive` has a copy of this block. Keep them in sync.
		if last, has_last := &last_range.?; has_last {
			if i >= len(ac.buffer.info) {
				return false
			}
			range := range_for_cluster(range_flags, last^, ac.buffer.info[i].cluster)
			last^ = range

			if range_flags[range].flags & ac.subtable_flags == 0 {
				continue
			}
		}

		if i >= len(ac.buffer.info) {
			continue
		}
		glyph := glyph_info_as_gid16(&ac.buffer.info[i]) or_continue
		replacement := read_fonts.typed_lookup_value(lookup, u16(glyph)) or_continue
		if !aat_apply_context_replace_glyph_inplace(ac, i, u32(replacement)) {
			buffer_index_failed(ac.buffer)
		}
	}
	return true
}

// ---- Rearrangement ----

// The verbs' moves: two nibbles, for start-side and end-side. Values of
// 0,1,2 mean move that many to the other side. Value of 3 means move 2 and
// flip them.
@(private = "file", rodata)
rearrangement_map := [16]u8 {
	0x00, // 0  no change
	0x10, // 1  Ax => xA
	0x01, // 2  xD => Dx
	0x11, // 3  AxD => DxA
	0x20, // 4  ABx => xAB
	0x30, // 5  ABx => xBA
	0x02, // 6  xCD => CDx
	0x03, // 7  xCD => DCx
	0x12, // 8  AxCD => CDxA
	0x13, // 9  AxCD => DCxA
	0x21, // 10 ABxD => DxAB
	0x31, // 11 ABxD => DxBA
	0x22, // 12 ABxCD => CDxAB
	0x32, // 13 ABxCD => CDxBA
	0x23, // 14 ABxCD => DCxAB
	0x33, // 15 ABxCD => DCxBA
}

// Moves the glyphs of the marked run as the verb of `flags` says. Returns false
// when the run falls outside the buffer.
@(private = "file")
rearrangement_ctx_perform_action :: #force_no_inline proc(
	self: ^Rearrangement_Ctx,
	flags: u16,
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	buffer := ac.buffer
	m := rearrangement_map[flags & REARRANGEMENT_CTX_VERB]
	l := int(min(2, m >> 4))
	r := int(min(2, m & 0x0F))
	reverse_l := 3 == (m >> 4)
	reverse_r := 3 == (m & 0x0F)

	if (self.end - self.start >= l + r) && (self.end - self.start <= MAX_CONTEXT_LENGTH) {
		buffer_merge_clusters(buffer, self.start, min(buffer.idx + 1, buffer.len))
		buffer_merge_clusters(buffer, self.start, self.end)

		// Swap the first l glyphs with the last r: rotating the run
		// left by l puts the l glyphs at the end, then rotating the
		// rest right by r brings the r glyphs to the front.
		if self.end > len(buffer.info) {
			return false
		}
		run := buffer.info[self.start:self.end]
		slice.rotate_left(run, l)
		slice.rotate_right(run[:len(run) - l], r)

		if reverse_l {
			slice.reverse(run[len(run) - 2:])
		}

		if reverse_r {
			slice.reverse(run[:2])
		}
	}
	return true
}

// impl(DriverContext)
@(private)
rearrangement_ctx_in_place :: proc($C: typeid) -> bool where C == Rearrangement_Ctx {
	return true
}

// impl(DriverContext)
@(private)
rearrangement_ctx_can_advance :: proc(
	$C: typeid,
	entry: ^read_fonts.State_Entry(read_fonts.No_Payload),
) -> bool where C ==
	Rearrangement_Ctx {
	return entry.flags & REARRANGEMENT_CTX_DONT_ADVANCE == 0
}

// impl(DriverContext)
@(private)
rearrangement_ctx_is_action_initiable :: proc(
	$C: typeid,
	entry: ^read_fonts.State_Entry(read_fonts.No_Payload),
) -> bool where C ==
	Rearrangement_Ctx {
	return entry.flags & REARRANGEMENT_CTX_MARK_FIRST != 0
}

// impl(DriverContext)
@(private)
rearrangement_ctx_is_actionable :: proc(
	$C: typeid,
	entry: ^read_fonts.State_Entry(read_fonts.No_Payload),
) -> bool where C ==
	Rearrangement_Ctx {
	return entry.flags & REARRANGEMENT_CTX_VERB != 0
}

// impl(DriverContext)
@(private)
rearrangement_ctx_transition :: #force_inline proc(
	self: ^Rearrangement_Ctx,
	entry: ^read_fonts.State_Entry(read_fonts.No_Payload),
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	buffer := ac.buffer
	flags := entry.flags

	if flags & REARRANGEMENT_CTX_MARK_FIRST != 0 {
		self.start = buffer.idx
	}

	if flags & REARRANGEMENT_CTX_MARK_LAST != 0 {
		self.end = min(buffer.idx + 1, buffer.len)
	}

	if flags & REARRANGEMENT_CTX_VERB != 0 && self.start < self.end {
		return rearrangement_ctx_perform_action(self, flags, ac)
	}

	return true
}

// ---- Contextual ----

// impl(ContextualActions)
@(private)
morx_contextual_subtable_mark_action :: proc(
	$T: typeid,
	payload: read_fonts.Morx_Contextual_Entry_Data,
) -> bool where T ==
	read_fonts.Morx_Contextual_Subtable {
	return font_types.big_endian_get(payload.mark_index) != 0xFFFF
}

// impl(ContextualActions)
@(private)
morx_contextual_subtable_current_action :: proc(
	$T: typeid,
	payload: read_fonts.Morx_Contextual_Entry_Data,
) -> bool where T ==
	read_fonts.Morx_Contextual_Subtable {
	return font_types.big_endian_get(payload.current_index) != 0xFFFF
}

// impl(ContextualActions)
@(private)
morx_contextual_subtable_mark_replacement :: proc(
	self: ^read_fonts.Morx_Contextual_Subtable,
	payload: read_fonts.Morx_Contextual_Entry_Data,
	glyph: font_types.Glyph_Id16,
) -> (
	replacement: font_types.Glyph_Id16,
	ok: bool,
) {
	lookup := read_fonts.morx_contextual_subtable_lookup(
		self,
		int(font_types.big_endian_get(payload.mark_index)),
	) or_return
	value, err := read_fonts.typed_lookup_value(&lookup, u16(glyph))
	return font_types.Glyph_Id16(value), err == nil
}

// impl(ContextualActions)
@(private)
morx_contextual_subtable_current_replacement :: proc(
	self: ^read_fonts.Morx_Contextual_Subtable,
	payload: read_fonts.Morx_Contextual_Entry_Data,
	glyph: font_types.Glyph_Id16,
) -> (
	replacement: font_types.Glyph_Id16,
	ok: bool,
) {
	lookup := read_fonts.morx_contextual_subtable_lookup(
		self,
		int(font_types.big_endian_get(payload.current_index)),
	) or_return
	value, err := read_fonts.typed_lookup_value(&lookup, u16(glyph))
	return font_types.Glyph_Id16(value), err == nil
}

// impl(ContextualActions)
@(private)
mort_contextual_subtable_mark_action :: proc(
	$T: typeid,
	payload: read_fonts.Mort_Contextual_Entry_Data,
) -> bool where T ==
	read_fonts.Mort_Contextual_Subtable {
	return font_types.big_endian_get(payload.mark_offset) != 0
}

// impl(ContextualActions)
@(private)
mort_contextual_subtable_current_action :: proc(
	$T: typeid,
	payload: read_fonts.Mort_Contextual_Entry_Data,
) -> bool where T ==
	read_fonts.Mort_Contextual_Subtable {
	return font_types.big_endian_get(payload.current_offset) != 0
}

// impl(ContextualActions)
@(private)
mort_contextual_subtable_mark_replacement :: proc(
	self: ^read_fonts.Mort_Contextual_Subtable,
	payload: read_fonts.Mort_Contextual_Entry_Data,
	glyph: font_types.Glyph_Id16,
) -> (
	replacement: font_types.Glyph_Id16,
	ok: bool,
) {
	value, err := read_fonts.mort_contextual_subtable_substitution(
		self,
		font_types.big_endian_get(payload.mark_offset),
		glyph,
	)
	return value, err == nil && value != font_types.GLYPH_ID16_NOTDEF
}

// impl(ContextualActions)
@(private)
mort_contextual_subtable_current_replacement :: proc(
	self: ^read_fonts.Mort_Contextual_Subtable,
	payload: read_fonts.Mort_Contextual_Entry_Data,
	glyph: font_types.Glyph_Id16,
) -> (
	replacement: font_types.Glyph_Id16,
	ok: bool,
) {
	value, err := read_fonts.mort_contextual_subtable_substitution(
		self,
		font_types.big_endian_get(payload.current_offset),
		glyph,
	)
	return value, err == nil && value != font_types.GLYPH_ID16_NOTDEF
}

// ---- Contextual driver context ----

// Replaces the marked and the current glyph as `entry` says.
@(private = "file")
contextual_ctx_perform_action :: #force_no_inline proc(
	self: ^Contextual_Ctx($T),
	entry: ^read_fonts.State_Entry($P),
	ac: ^Aat_Apply_Context,
) {
	replacement: font_types.Glyph_Id16
	replaces := false

	if contextual_actions_mark_action(T, entry.payload) && self.mark < len(ac.buffer.info) {
		if gid, fits := glyph_info_as_gid16(&ac.buffer.info[self.mark]); fits {
			replacement, replaces = contextual_actions_mark_replacement(&self.table, entry.payload, gid)
		}
	}

	if replaces {
		end := min(ac.buffer.idx + 1, ac.buffer.len)
		// buffer_unsafe_to_break visits every glyph from the mark to here
		// (it gives up past 255), and an entry that doesn't advance can
		// ask for that walk again on the same glyph. Charge the walk to
		// the budget like buffer_move_to and buffer_merge_clusters charge
		// their ranges.
		walk := end - self.mark
		if walk >= 0 && walk <= 255 {
			ac.buffer.max_ops -= i32(walk)
		}
		buffer_unsafe_to_break(ac.buffer, self.mark, end)
		if !aat_apply_context_replace_glyph_inplace(ac, self.mark, u32(replacement)) {
			buffer_index_failed(ac.buffer)
		}
	}

	replaces = false
	idx := min(ac.buffer.idx, ac.buffer.len - 1)
	if contextual_actions_current_action(T, entry.payload) && idx >= 0 && idx < len(ac.buffer.info) {
		if gid, fits := glyph_info_as_gid16(&ac.buffer.info[idx]); fits {
			replacement, replaces = contextual_actions_current_replacement(&self.table, entry.payload, gid)
		}
	}

	if replaces && !aat_apply_context_replace_glyph_inplace(ac, idx, u32(replacement)) {
		buffer_index_failed(ac.buffer)
	}
}

// impl(DriverContext)
@(private)
contextual_ctx_in_place :: proc($C: typeid/Contextual_Ctx($T)) -> bool {
	return true
}

// impl(DriverContext)
@(private)
contextual_ctx_can_advance :: proc($C: typeid/Contextual_Ctx($T), entry: ^read_fonts.State_Entry($P)) -> bool {
	return entry.flags & CONTEXTUAL_CTX_DONT_ADVANCE == 0
}

// impl(DriverContext)
@(private)
contextual_ctx_is_action_initiable :: proc($C: typeid/Contextual_Ctx($T), entry: ^read_fonts.State_Entry($P)) -> bool {
	return entry.flags & CONTEXTUAL_CTX_SET_MARK != 0
}

// impl(DriverContext)
@(private)
contextual_ctx_is_actionable :: proc($C: typeid/Contextual_Ctx($T), entry: ^read_fonts.State_Entry($P)) -> bool {
	return contextual_actions_mark_action(T, entry.payload) || contextual_actions_current_action(T, entry.payload)
}

// impl(DriverContext)
@(private)
contextual_ctx_transition :: #force_inline proc(
	self: ^Contextual_Ctx($T),
	entry: ^read_fonts.State_Entry($P),
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	// Looks like CoreText applies neither mark nor current substitution for
	// end-of-text if mark was not explicitly set.
	if ac.buffer.idx == ac.buffer.len && !self.mark_set {
		return true
	}

	if contextual_ctx_is_actionable(Contextual_Ctx(T), entry) {
		contextual_ctx_perform_action(self, entry, ac)
	}

	if entry.flags & CONTEXTUAL_CTX_SET_MARK != 0 {
		self.mark_set = true
		self.mark = ac.buffer.idx
	}

	return true
}

// ---- Insertion ----

// impl(InsertionPayload)
@(private)
morx_insertion_entry_data_current_insert_index :: proc(self: read_fonts.Morx_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.current_insert_index)
}

// impl(InsertionPayload)
@(private)
morx_insertion_entry_data_marked_insert_index :: proc(self: read_fonts.Morx_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.marked_insert_index)
}

// impl(InsertionPayload)
@(private)
mort_insertion_entry_data_current_insert_index :: proc(self: read_fonts.Mort_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.current_insert_index)
}

// impl(InsertionPayload)
@(private)
mort_insertion_entry_data_marked_insert_index :: proc(self: read_fonts.Mort_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.marked_insert_index)
}

// ---- Insertion driver context ----

// impl(DriverContext)
@(private)
insertion_ctx_in_place :: proc($C: typeid) -> bool where C == Insertion_Ctx {
	return false
}

// impl(DriverContext)
@(private)
insertion_ctx_can_advance :: proc($C: typeid, entry: ^read_fonts.State_Entry($P)) -> bool where C == Insertion_Ctx {
	return entry.flags & INSERTION_CTX_DONT_ADVANCE == 0
}

// impl(DriverContext)
@(private)
insertion_ctx_is_action_initiable :: proc(
	$C: typeid,
	entry: ^read_fonts.State_Entry($P),
) -> bool where C ==
	Insertion_Ctx {
	return entry.flags & INSERTION_CTX_SET_MARK != 0
}

// impl(DriverContext)
@(private)
insertion_ctx_is_actionable :: proc($C: typeid, entry: ^read_fonts.State_Entry($P)) -> bool where C == Insertion_Ctx {
	return(
		(entry.flags & (INSERTION_CTX_CURRENT_INSERT_COUNT | INSERTION_CTX_MARKED_INSERT_COUNT) != 0) &&
		(insertion_payload_current_insert_index(entry.payload) != 0xFFFF ||
				insertion_payload_marked_insert_index(entry.payload) != 0xFFFF) \
	)
}

// Inserts the glyphs `entry` asks for at the mark and at the current glyph.
// Returns false when an index fell outside the font's glyph list.
@(private = "file")
insertion_ctx_perform_action :: #force_no_inline proc(
	self: ^Insertion_Ctx,
	entry: ^read_fonts.State_Entry($P),
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	flags := entry.flags
	mark_loc := ac.buffer.out_len

	if insertion_payload_marked_insert_index(entry.payload) != 0xFFFF {
		count := flags & INSERTION_CTX_MARKED_INSERT_COUNT
		ac.buffer.max_ops -= i32(count)
		if ac.buffer.max_ops <= 0 {
			return true
		}

		start := insertion_payload_marked_insert_index(entry.payload)
		before := flags & INSERTION_CTX_MARKED_INSERT_BEFORE != 0

		end := ac.buffer.out_len
		if !buffer_move_to(ac.buffer, int(self.mark)) {
			return true
		}

		if ac.buffer.idx < ac.buffer.len && !before {
			buffer_copy_glyph(ac.buffer)
		}

		// TODO We ignore KashidaLike setting.
		for i in 0 ..< count {
			index := int(start) + int(i)
			if index >= len(self.glyphs) {
				return false
			}
			glyph := font_types.big_endian_get(self.glyphs[index])
			if !aat_apply_context_output_glyph(ac, u32(glyph)) {
				buffer_index_failed(ac.buffer)
			}
		}

		if ac.buffer.idx < ac.buffer.len && !before {
			buffer_skip_glyph(ac.buffer)
		}

		if !buffer_move_to(ac.buffer, end + int(count)) {
			return true
		}

		buffer_unsafe_to_break_from_outbuffer(ac.buffer, int(self.mark), min(ac.buffer.idx + 1, ac.buffer.len))
	}

	if flags & INSERTION_CTX_SET_MARK != 0 {
		self.mark = u32(mark_loc)
	}

	if insertion_payload_current_insert_index(entry.payload) != 0xFFFF {
		count := (flags & INSERTION_CTX_CURRENT_INSERT_COUNT) >> 5
		ac.buffer.max_ops -= i32(count)
		if ac.buffer.max_ops < 0 {
			return true
		}

		start := insertion_payload_current_insert_index(entry.payload)
		before := flags & INSERTION_CTX_CURRENT_INSERT_BEFORE != 0
		end := ac.buffer.out_len

		if ac.buffer.idx < ac.buffer.len && !before {
			buffer_copy_glyph(ac.buffer)
		}

		// TODO We ignore KashidaLike setting.
		for i in 0 ..< count {
			index := int(start) + int(i)
			if index >= len(self.glyphs) {
				return false
			}
			glyph := font_types.big_endian_get(self.glyphs[index])
			if !aat_apply_context_output_glyph(ac, u32(glyph)) {
				buffer_index_failed(ac.buffer)
			}
		}

		if ac.buffer.idx < ac.buffer.len && !before {
			buffer_skip_glyph(ac.buffer)
		}

		// Humm. Not sure where to move to. There's this wording under
		// DontAdvance flag:
		//
		// "If set, don't update the glyph index before going to the new state.
		// This does not mean that the glyph pointed to is the same one as
		// before. If you've made insertions immediately downstream of the
		// current glyph, the next glyph processed would in fact be the first
		// one inserted."
		//
		// This suggests that if DontAdvance is NOT set, we should move to
		// end+count. If it *was*, then move to end, such that newly inserted
		// glyphs are now visible.
		//
		// https://github.com/harfbuzz/harfbuzz/issues/1224#issuecomment-427691417
		buffer_move_to(ac.buffer, end if flags & INSERTION_CTX_DONT_ADVANCE != 0 else end + int(count))
	}

	return true
}

// impl(DriverContext)
@(private)
insertion_ctx_transition :: #force_inline proc(
	self: ^Insertion_Ctx,
	entry: ^read_fonts.State_Entry($P),
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	if insertion_payload_marked_insert_index(entry.payload) != 0xFFFF ||
	   insertion_payload_current_insert_index(entry.payload) != 0xFFFF {
		return insertion_ctx_perform_action(self, entry, ac)
	}
	if entry.flags & INSERTION_CTX_SET_MARK != 0 {
		self.mark = u32(ac.buffer.out_len)
	}
	return true
}

// ---- Ligature ----

// impl(LigatureActions)
@(private)
morx_ligature_subtable_action_start :: proc(
	$T: typeid,
	entry: ^read_fonts.State_Entry(font_types.Big_Endian(u16)),
) -> (
	index: int,
	ok: bool,
) where T ==
	read_fonts.Morx_Ligature_Subtable {
	if entry.flags & 0x2000 != 0 {
		return int(font_types.big_endian_get(entry.payload)), true
	}
	return 0, false
}

// impl(LigatureActions)
@(private)
morx_ligature_subtable_action :: proc(
	self: ^read_fonts.Morx_Ligature_Subtable,
	index: int,
) -> (
	action: u32,
	ok: bool,
) {
	if index >= len(self.ligature_actions) {
		return 0, false
	}
	return font_types.big_endian_get(self.ligature_actions[index]), true
}

// impl(LigatureActions)
@(private)
morx_ligature_subtable_next_action :: proc(
	$T: typeid,
	index: int,
) -> int where T ==
	read_fonts.Morx_Ligature_Subtable {
	return index + 1
}

// impl(LigatureActions)
@(private)
morx_ligature_subtable_component :: proc(
	self: ^read_fonts.Morx_Ligature_Subtable,
	glyph: u32,
	offset: i32,
) -> (
	component: u16,
	ok: bool,
) {
	index := int(i64(glyph) + i64(offset))
	if index < 0 || index >= len(self.components) {
		return 0, false
	}
	return font_types.big_endian_get(self.components[index]), true
}

// impl(LigatureActions)
@(private)
morx_ligature_subtable_ligature :: proc(
	self: ^read_fonts.Morx_Ligature_Subtable,
	index: u32,
) -> (
	ligature: font_types.Glyph_Id16,
	ok: bool,
) {
	if int(index) >= len(self.ligatures) {
		return {}, false
	}
	return font_types.big_endian_get(self.ligatures[index]), true
}

// impl(LigatureActions)
@(private)
mort_ligature_subtable_action_start :: proc(
	$T: typeid,
	entry: ^read_fonts.State_Entry(read_fonts.No_Payload),
) -> (
	index: int,
	ok: bool,
) where T ==
	read_fonts.Mort_Ligature_Subtable {
	offset := entry.flags & 0x3FFF
	return int(offset), offset != 0
}

// impl(LigatureActions)
@(private)
mort_ligature_subtable_action :: proc(
	self: ^read_fonts.Mort_Ligature_Subtable,
	index: int,
) -> (
	action: u32,
	ok: bool,
) {
	value, err := read_fonts.mort_ligature_subtable_ligature_action(self, index)
	return value, err == nil
}

// impl(LigatureActions)
@(private)
mort_ligature_subtable_next_action :: proc(
	$T: typeid,
	index: int,
) -> int where T ==
	read_fonts.Mort_Ligature_Subtable {
	return index + size_of(u32)
}

// impl(LigatureActions)
@(private)
mort_ligature_subtable_component :: proc(
	self: ^read_fonts.Mort_Ligature_Subtable,
	glyph: u32,
	offset: i32,
) -> (
	component: u16,
	ok: bool,
) {
	if glyph > u32(max(i32)) {
		return 0, false
	}
	word_offset, overflow := intrinsics.overflow_add(i32(glyph), offset)
	if overflow {
		return 0, false
	}
	value, err := read_fonts.mort_ligature_subtable_component(self, word_offset)
	return value, err == nil
}

// impl(LigatureActions)
@(private)
mort_ligature_subtable_ligature :: proc(
	self: ^read_fonts.Mort_Ligature_Subtable,
	index: u32,
) -> (
	ligature: font_types.Glyph_Id16,
	ok: bool,
) {
	value, err := read_fonts.mort_ligature_subtable_ligature(self, int(index))
	return value, err == nil
}

// ---- Ligature driver context ----

// Runs the ligature actions from `ligature_actions_index` over the pushed
// components. Returns false when an index fell outside the buffer.
@(private = "file")
ligature_ctx_perform_action :: #force_no_inline proc(
	self: ^Ligature_Ctx($T),
	ligature_actions_index: int,
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	ligature_actions_index := ligature_actions_index
	end := ac.buffer.out_len

	if self.match_length == 0 {
		return true
	}

	if ac.buffer.idx >= ac.buffer.len {
		return true // TODO: Work on previous instead?
	}

	cursor := self.match_length

	ligature_idx := u32(0)
	for {
		if cursor == 0 {
			// Stack underflow. Clear the stack.
			self.match_length = 0
			break
		}

		cursor -= 1
		if !buffer_move_to(ac.buffer, self.match_positions[cursor % LIGATURE_MAX_MATCHES]) {
			return true
		}

		// A failure in this loop breaks out of it instead of returning,
		// because we must call buffer_move_to(end) in the end.
		action := ligature_actions_action(&self.table, ligature_actions_index) or_break

		uoffset := action & LIGATURE_CTX_LIG_ACTION_OFFSET
		if uoffset & 0x2000_0000 != 0 {
			uoffset |= 0xC000_0000 // Sign-extend.
		}

		offset := i32(uoffset)
		cur := buffer_cur(ac.buffer, 0)
		if cur == nil {
			return false
		}
		component := ligature_actions_component(&self.table, cur.glyph_id, offset) or_break
		next_ligature_idx, overflow := intrinsics.overflow_add(ligature_idx, u32(component))
		if overflow {
			break
		}
		ligature_idx = next_ligature_idx

		if (action & (LIGATURE_CTX_LIG_ACTION_STORE | LIGATURE_CTX_LIG_ACTION_LAST)) != 0 {
			lig := ligature_actions_ligature(&self.table, ligature_idx) or_break

			if !aat_apply_context_replace_glyph(ac, u32(lig)) {
				buffer_index_failed(ac.buffer)
			}

			lig_end := self.match_positions[(self.match_length - 1) % LIGATURE_MAX_MATCHES] + 1
			// Now go and delete all subsequent components.
			for self.match_length - 1 > cursor {
				self.match_length -= 1
				if !buffer_move_to(ac.buffer, self.match_positions[self.match_length % LIGATURE_MAX_MATCHES]) {
					return true
				}
				if !aat_apply_context_delete_glyph(ac) {
					buffer_index_failed(ac.buffer)
				}
			}

			if !buffer_move_to(ac.buffer, lig_end) {
				return true
			}
			buffer_merge_out_clusters(
				ac.buffer,
				self.match_positions[cursor % LIGATURE_MAX_MATCHES],
				ac.buffer.out_len,
			)
		}

		ligature_actions_index = ligature_actions_next_action(T, ligature_actions_index)

		if action & LIGATURE_CTX_LIG_ACTION_LAST != 0 {
			break
		}
	}

	buffer_move_to(ac.buffer, end)

	return true
}

// impl(DriverContext)
@(private)
ligature_ctx_in_place :: proc($C: typeid/Ligature_Ctx($T)) -> bool {
	return false
}

// impl(DriverContext)
@(private)
ligature_ctx_can_advance :: proc($C: typeid/Ligature_Ctx($T), entry: ^read_fonts.State_Entry($P)) -> bool {
	return entry.flags & LIGATURE_CTX_DONT_ADVANCE == 0
}

// impl(DriverContext)
@(private)
ligature_ctx_is_action_initiable :: proc($C: typeid/Ligature_Ctx($T), entry: ^read_fonts.State_Entry($P)) -> bool {
	return entry.flags & LIGATURE_CTX_SET_COMPONENT != 0
}

// impl(DriverContext)
@(private)
ligature_ctx_is_actionable :: proc($C: typeid/Ligature_Ctx($T), entry: ^read_fonts.State_Entry($P)) -> bool {
	_, starts := ligature_actions_action_start(T, entry)
	return starts
}

// impl(DriverContext)
@(private)
ligature_ctx_transition :: #force_inline proc(
	self: ^Ligature_Ctx($T),
	entry: ^read_fonts.State_Entry($P),
	ac: ^Aat_Apply_Context,
) -> (
	ok: bool,
) {
	if entry.flags & LIGATURE_CTX_SET_COMPONENT != 0 {
		// Never mark same index twice, in case DONT_ADVANCE was used...
		if self.match_length != 0 &&
		   self.match_positions[(self.match_length - 1) % LIGATURE_MAX_MATCHES] == ac.buffer.out_len {
			self.match_length -= 1
		}

		self.match_positions[self.match_length % LIGATURE_MAX_MATCHES] = ac.buffer.out_len
		self.match_length += 1
	}

	if ligature_actions_index, starts := ligature_actions_action_start(T, entry); starts {
		return ligature_ctx_perform_action(self, ligature_actions_index, ac)
	}
	return true
}

// ---- The subtable cache ----

// `Ctx` is the subtable's driver context type; `data` its bytes. `second_set`
// is memory from `allocator`; free it with `u32_set_destroy`.
@(private = "file")
accelerate_state_machine :: proc(
	$Ctx: typeid,
	machine: ^$M,
	data: []u8,
	num_glyphs: u32,
	safe_to_break: ^Safe_To_Break_Accel,
	glyph_set: ^read_fonts.U32_Set,
	allocator := context.allocator,
) -> (
	start_end_safe_to_break: u64,
	safe_to_break_subtable: Safe_To_Break_Subtable,
	second_set: Maybe(read_fonts.U32_Set),
) {
	// The entries' payload type: `M` is one of the two state tables.
	P :: intrinsics.type_polymorphic_record_parameter_value(M, 0)
	is_actionable :: proc(entry: ^read_fonts.State_Entry(P)) -> bool {return driver_context_is_actionable(Ctx, entry)}
	start_end_safe_to_break = morph_collect_start_end_safe_to_break(Ctx, machine)
	safe_to_break_subtable = morph_state_table_build_safe_to_break(
		machine,
		safe_to_break,
		data,
		is_actionable,
		proc(entry: ^read_fonts.State_Entry(P)) -> bool {return driver_context_can_advance(Ctx, entry)},
	)
	collect_initial_glyphs(Ctx, machine, data, glyph_set, num_glyphs)
	if glyphs, ok := morph_state_table_collect_second_glyphs(machine, num_glyphs, is_actionable, allocator); ok {
		second_set = glyphs
	}
	return
}

@(private)
morph_subtable_cache_descriptor_morx :: proc(
	chain_index: int,
	subtable: ^read_fonts.Morx_Subtable,
) -> Morph_Subtable_Descriptor {
	return Morph_Subtable_Descriptor {
		chain_index = u32(chain_index),
		coverage = read_fonts.morx_subtable_coverage(subtable),
		sub_feature_flags = read_fonts.morx_subtable_sub_feature_flags(subtable),
	}
}

@(private)
morph_subtable_cache_descriptor_mort :: proc(
	chain_index: int,
	subtable: ^read_fonts.Mort_Subtable,
) -> Morph_Subtable_Descriptor {
	return Morph_Subtable_Descriptor {
		chain_index       = u32(chain_index),
		// Normalize legacy coverage flags to the `morx` bit positions
		// consumed by the shared application loop.
		coverage          = u32(read_fonts.mort_subtable_coverage(subtable)) << 16,
		sub_feature_flags = read_fonts.mort_subtable_sub_feature_flags(subtable),
	}
}

// Returns memory from `allocator`; free it with
// `morph_subtable_cache_destroy`. The safe-to-break data goes to the table's
// `safe_to_break`.
@(private)
morph_subtable_cache_make_morx :: proc(
	subtable: ^read_fonts.Morx_Subtable,
	num_glyphs: u32,
	safe_to_break: ^Safe_To_Break_Accel,
	allocator := context.allocator,
) -> Morph_Subtable_Cache {
	start_end_safe_to_break := u64(0)
	safe_to_break_subtable := safe_to_break_accel_empty_subtable(safe_to_break)
	glyph_set := read_fonts.u32_set_empty(allocator)
	second_set: Maybe(read_fonts.U32_Set)
	parsed: Maybe(Morph_Subtable_Kind)
	if kind, err := read_fonts.morx_subtable_kind(subtable); err == nil {
		switch &table in kind {
		case read_fonts.Extended_State_Table(read_fonts.No_Payload):
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Rearrangement_Ctx,
				&table,
				read_fonts.morx_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		case read_fonts.Morx_Contextual_Subtable:
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Contextual_Ctx(read_fonts.Morx_Contextual_Subtable),
				&table.state_table,
				read_fonts.morx_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		case read_fonts.Morx_Ligature_Subtable:
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Ligature_Ctx(read_fonts.Morx_Ligature_Subtable),
				&table.state_table,
				read_fonts.morx_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		case read_fonts.Lookup_U16:
			typed_lookup_collect_glyphs(&table, &glyph_set, num_glyphs)
		case read_fonts.Morx_Insertion_Subtable:
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Insertion_Ctx,
				&table.state_table,
				read_fonts.morx_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		}
		parsed = Morph_Subtable_Kind(kind)
	}
	return Morph_Subtable_Cache {
		start_end_safe_to_break = start_end_safe_to_break,
		safe_to_break = safe_to_break_subtable,
		glyph_digest = set_digest(&glyph_set),
		glyph_set = glyph_set,
		second_set = second_set,
		class_cache = cache_make(16, 8, 256, u16),
		kind = parsed,
	}
}

// Returns memory from `allocator`; free it with
// `morph_subtable_cache_destroy`. The safe-to-break data goes to the table's
// `safe_to_break`.
@(private)
morph_subtable_cache_make_mort :: proc(
	subtable: ^read_fonts.Mort_Subtable,
	num_glyphs: u32,
	safe_to_break: ^Safe_To_Break_Accel,
	allocator := context.allocator,
) -> Morph_Subtable_Cache {
	start_end_safe_to_break := u64(0)
	safe_to_break_subtable := safe_to_break_accel_empty_subtable(safe_to_break)
	glyph_set := read_fonts.u32_set_empty(allocator)
	second_set: Maybe(read_fonts.U32_Set)
	parsed: Maybe(Morph_Subtable_Kind)
	if kind, err := read_fonts.mort_subtable_kind(subtable); err == nil {
		switch &table in kind {
		case read_fonts.State_Table(read_fonts.No_Payload):
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Rearrangement_Ctx,
				&table,
				read_fonts.mort_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		case read_fonts.Mort_Contextual_Subtable:
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Contextual_Ctx(read_fonts.Mort_Contextual_Subtable),
				&table.state_table,
				read_fonts.mort_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		case read_fonts.Mort_Ligature_Subtable:
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Ligature_Ctx(read_fonts.Mort_Ligature_Subtable),
				&table.state_table,
				read_fonts.mort_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		case read_fonts.Lookup_U16:
			typed_lookup_collect_glyphs(&table, &glyph_set, num_glyphs)
		case read_fonts.Mort_Insertion_Subtable:
			start_end_safe_to_break, safe_to_break_subtable, second_set = accelerate_state_machine(
				Insertion_Ctx,
				&table.state_table,
				read_fonts.mort_subtable_data(subtable),
				num_glyphs,
				safe_to_break,
				&glyph_set,
				allocator,
			)
		}
		parsed = Morph_Subtable_Kind(kind)
	}
	return Morph_Subtable_Cache {
		start_end_safe_to_break = start_end_safe_to_break,
		safe_to_break = safe_to_break_subtable,
		glyph_digest = set_digest(&glyph_set),
		glyph_set = glyph_set,
		second_set = second_set,
		class_cache = cache_make(16, 8, 256, u16),
		kind = parsed,
	}
}

// The bytes this entry keeps for the life of the font. Its glyph set
// and safe-to-break data can be far larger than the subtable.
@(private)
morph_subtable_cache_retained_bytes :: proc(self: ^Morph_Subtable_Cache) -> int {
	bytes := size_of(Morph_Subtable_Cache)
	bytes += set_heap_bytes(&self.glyph_set)
	if second_set, ok := &self.second_set.?; ok {
		bytes += set_heap_bytes(second_set)
	}
	bytes += safe_to_break_subtable_accel_bytes(self.safe_to_break)
	return bytes
}
