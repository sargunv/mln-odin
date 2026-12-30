package mln_third_party_harfrust

// Building and reading the map from features to lookups. The map's types and
// constants are ot_map.odin's.

import "base:intrinsics"
import "core:container/small_array"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// By tag alone.
@(private)
feature_map_cmp :: proc(a, b: Feature_Map) -> slice.Ordering {
	return font_types.tag_cmp(a.tag, b.tag)
}

// The map's entry of a feature; nil when the map does not have the feature. Borrowed: valid until the map is destroyed.
@(private = "file")
ot_map_find :: proc(self: ^Ot_Map, feature_tag: font_types.Tag) -> ^Feature_Map {
	index, found := support.binary_search_by(
		self.features[:],
		feature_tag,
		proc(f: Feature_Map, tag: font_types.Tag) -> slice.Ordering {return font_types.tag_cmp(f.tag, tag)},
	)
	return &self.features[index] if found else nil
}

// The mask and shift of a feature, or zeros when the plan has no bits for it.
@(private)
ot_map_get_mask :: proc(self: ^Ot_Map, feature_tag: font_types.Tag) -> (mask: Mask, shift: u32) {
	feature := ot_map_find(self, feature_tag)
	if feature == nil {
		return 0, 0
	}
	return feature.mask, feature.shift
}

// The mask that gives a feature the value 1, or 0 when the plan does not have
// the feature.
@(private)
ot_map_get_1_mask :: proc(self: ^Ot_Map, feature_tag: font_types.Tag) -> Mask {
	feature := ot_map_find(self, feature_tag)
	return feature.one_mask if feature != nil else 0
}

// Whether a feature of the plan applies to all characters.
@(private)
ot_map_is_global :: proc(self: ^Ot_Map, feature_tag: font_types.Tag) -> bool {
	feature := ot_map_find(self, feature_tag)
	return feature != nil && feature.is_global
}

@(private)
ot_map_needs_fallback :: proc(self: ^Ot_Map, feature_tag: font_types.Tag) -> bool {
	feature := ot_map_find(self, feature_tag)
	return feature != nil && feature.needs_fallback
}

@(private)
ot_map_get_feature_index :: proc(
	self: ^Ot_Map,
	table_index: Layout_Table_Kind,
	feature_tag: font_types.Tag,
) -> (
	index: u16,
	ok: bool,
) {
	feature := ot_map_find(self, feature_tag)
	if feature == nil {
		return 0, false
	}
	return feature.index[table_index].?
}

@(private)
ot_map_get_feature_stage :: proc(
	self: ^Ot_Map,
	table_index: Layout_Table_Kind,
	feature_tag: font_types.Tag,
) -> (
	stage: int,
	ok: bool,
) {
	feature := ot_map_find(self, feature_tag)
	if feature == nil {
		return 0, false
	}
	return feature.stage[table_index], true
}

// Borrowed: valid until the map is destroyed.
@(private)
ot_map_stages :: #force_inline proc(self: ^Ot_Map, table_index: Layout_Table_Kind) -> []Stage_Map {
	return self.stages[table_index][:]
}

// Borrowed: valid until the map is destroyed.
@(private)
ot_map_lookup :: #force_inline proc(self: ^Ot_Map, table_index: Layout_Table_Kind, index: int) -> ^Lookup_Map {
	return &self.lookups[table_index][index] // the caller passes an index of `ot_map_stage_lookup_range`
}

// Borrowed: valid until the map is destroyed.
@(private)
ot_map_stage_lookups :: proc(self: ^Ot_Map, table_index: Layout_Table_Kind, stage: int) -> []Lookup_Map {
	range := ot_map_stage_lookup_range(self, table_index, stage)
	return self.lookups[table_index][range.start:range.end]
}

@(private)
ot_map_stage_lookup_range :: proc(self: ^Ot_Map, table_index: Layout_Table_Kind, stage: int) -> support.Range(int) {
	stages := self.stages[table_index][:]
	lookups := self.lookups[table_index][:]
	start := stages[stage - 1].last_lookup if stage > 0 else 0 // `stage` is at most the number of stages
	end := stages[stage].last_lookup if stage < len(stages) else len(lookups)
	return {start, end}
}

// Selects the script and language system of each layout table. `language` is
// borrowed for the call; nil when the text has none. Returns memory from
// `allocator`; free it with `ot_map_builder_destroy`.
@(private)
ot_map_builder_make :: proc(
	layout: Layout_Data,
	script: Maybe(Script),
	language: ^Language,
	allocator := context.allocator,
) -> Ot_Map_Builder {
	// Fetch script/language indices for GSUB/GPOS.  We need these later to skip
	// features not available in either table and not waste precious bits for them.
	script_tags, lang_tags := script_tags_for_language(script, language)

	builder := Ot_Map_Builder {
		allocator = allocator,
		layout = layout,
		feature_infos = make([dynamic]Ot_Map_Feature_Info, allocator),
		stages = {.Gsub = make([dynamic]Stage_Info, allocator), .Gpos = make([dynamic]Stage_Info, allocator)},
	}

	it := ot_data_layout_tables(layout.ot)
	for table_index, table in ot_data_layout_tables_next(&it) {
		table := table
		found, script_index, tag := layout_table_select_script(&table, small_array.slice(&script_tags)) or_continue
		builder.chosen_script[table_index] = tag
		builder.found_script[table_index] = found
		builder.script_index[table_index] = script_index

		if lang, ok := layout_table_select_script_language(&table, script_index, small_array.slice(&lang_tags)); ok {
			builder.lang_index[table_index] = lang
		}
	}

	return builder
}

// Whether a layout table has the feature under the chosen script and language.
@(private)
ot_map_builder_has_feature :: proc(self: ^Ot_Map_Builder, tag: font_types.Tag) -> bool {
	it := ot_data_layout_tables(self.layout.ot)
	for table_index, table in ot_data_layout_tables_next(&it) {
		table := table
		script_index := self.script_index[table_index].? or_continue
		if _, ok := layout_table_find_language_feature(&table, script_index, self.lang_index[table_index], tag); ok {
			return true
		}
	}

	return false
}

@(private)
ot_map_builder_add_feature :: proc(self: ^Ot_Map_Builder, tag: font_types.Tag, flags: Map_Feature_Flags, value: u32) {
	if tag_is_null(tag) {
		return
	}
	append(
		&self.feature_infos,
		Ot_Map_Feature_Info {
			tag = tag,
			seq = len(self.feature_infos),
			max_value = value,
			flags = flags,
			default_value = value if .Global in flags else 0,
			stage = self.current_stage,
		},
	)
}

@(private)
ot_map_builder_enable_feature :: proc(
	self: ^Ot_Map_Builder,
	tag: font_types.Tag,
	flags: Map_Feature_Flags,
	value: u32,
) {
	ot_map_builder_add_feature(self, tag, flags | {.Global}, value)
}

@(private)
ot_map_builder_disable_feature :: proc(self: ^Ot_Map_Builder, tag: font_types.Tag) {
	ot_map_builder_add_feature(self, tag, {.Global}, 0)
}

// Ends the current GSUB stage; `pause` (nil for none) runs after its lookups.
@(private)
ot_map_builder_add_gsub_pause :: proc(self: ^Ot_Map_Builder, pause: Pause_Fn) {
	ot_map_builder_add_pause(self, .Gsub, pause)
}

// Ends the current GPOS stage; `pause` (nil for none) runs after its lookups.
@(private)
ot_map_builder_add_gpos_pause :: proc(self: ^Ot_Map_Builder, pause: Pause_Fn) {
	ot_map_builder_add_pause(self, .Gpos, pause)
}

@(private = "file")
ot_map_builder_add_pause :: proc(self: ^Ot_Map_Builder, table_index: Layout_Table_Kind, pause: Pause_Fn) {
	append(&self.stages[table_index], Stage_Info{index = self.current_stage[table_index], pause_func = pause})

	self.current_stage[table_index] += 1
}

// Returns memory from `allocator`; free it with `ot_map_destroy`. The builder
// keeps its own memory.
@(private)
ot_map_builder_compile :: proc(self: ^Ot_Map_Builder, allocator := context.allocator) -> Ot_Map {
	// We default to applying required feature in stage 0.  If the required
	// feature has a tag that is known to the shaper, we apply required feature
	// in the stage for that tag.
	required_index: [Layout_Table_Kind]Maybe(u16)
	required_tag: [Layout_Table_Kind]Maybe(font_types.Tag)

	it := ot_data_layout_tables(self.layout.ot)
	for table_index, table in ot_data_layout_tables_next(&it) {
		table := table
		script := self.script_index[table_index].? or_continue
		lang := self.lang_index[table_index]
		index, tag := layout_table_get_required_language_feature(&table, script, lang) or_continue
		required_index[table_index] = index
		required_tag[table_index] = tag
	}

	features, required_stage, global_mask := ot_map_builder_collect_feature_maps(self, required_tag, allocator)

	ot_map_builder_add_gsub_pause(self, nil)
	ot_map_builder_add_gpos_pause(self, nil)

	lookups, stages := ot_map_builder_collect_lookup_stages(
		self,
		features[:],
		required_index,
		required_stage,
		allocator,
	)

	lookup_coords: Maybe([]font_types.F2_Dot14)
	if self.layout.ot.has_lookup_variations {
		lookup_coords = slice.clone(self.layout.ot.coords, allocator)
	}

	return Ot_Map {
		allocator = allocator,
		found_script = self.found_script,
		chosen_script = self.chosen_script,
		global_mask = global_mask,
		features = features,
		lookups = lookups,
		stages = stages,
		feature_variations = self.layout.ot.feature_variations,
		lookup_coords = lookup_coords,
	}
}

// Returns `features` from `allocator`.
@(private = "file")
ot_map_builder_collect_feature_maps :: proc(
	self: ^Ot_Map_Builder,
	required_tag: [Layout_Table_Kind]Maybe(font_types.Tag),
	allocator := context.allocator,
) -> (
	features: [dynamic]Feature_Map,
	required_stage: [Layout_Table_Kind]int,
	global_mask: Mask,
) {
	features = make([dynamic]Feature_Map, allocator)
	global_mask = GLOBAL_BIT_MASK
	next_bit := u32(card(GLYPH_FLAGS_ALL)) + 1

	// Sort features and merge duplicates.
	ot_map_builder_dedup_feature_infos(self)

	language_features := ot_map_builder_find_language_features(self, context.temp_allocator)

	for info, info_index in self.feature_infos {
		uses_global_bit := .Global in info.flags && info.max_value == 1
		bits_needed: u32
		if !uses_global_bit {
			// Limit bits per feature.
			num_bits := 8 * u32(size_of(u32)) - intrinsics.count_leading_zeros(info.max_value)
			bits_needed = min(OT_MAP_MAX_BITS, num_bits)
		}

		if info.max_value == 0 || next_bit + bits_needed > GLOBAL_BIT_SHIFT {
			// Feature disabled, or not enough bits.
			continue
		}

		found := false
		feature_index: [Layout_Table_Kind]Maybe(u16)

		it := ot_data_layout_tables(self.layout.ot)
		for table_index in ot_data_layout_tables_next(&it) {
			if required_tag[table_index] == info.tag {
				required_stage[table_index] = info.stage[table_index]
			}

			feature_index[table_index] = language_features[info_index][table_index].? or_continue
			found = true
		}

		if !found && .Global_Search in info.flags {
			// hb_ot_layout_table_find_feature
			tables := ot_data_layout_tables(self.layout.ot)
			for table_index, table in ot_data_layout_tables_next(&tables) {
				table := table
				feature_index[table_index] = layout_table_feature_index(&table, info.tag) or_continue
				found = true
			}
		}

		if !found && .Has_Fallback not_in info.flags {
			continue
		}

		shift: u32
		mask: Mask
		if uses_global_bit {
			shift, mask = GLOBAL_BIT_SHIFT, GLOBAL_BIT_MASK
		} else {
			shift = next_bit
			mask = (Mask(1) << (next_bit + bits_needed)) - (Mask(1) << next_bit)
			next_bit += bits_needed
			global_mask |= (info.default_value << shift) & mask
		}

		append(
			&features,
			Feature_Map {
				tag = info.tag,
				index = feature_index,
				stage = info.stage,
				shift = shift,
				mask = mask,
				one_mask = (Mask(1) << shift) & mask,
				needs_fallback = !found,
				is_global = .Global in info.flags,
				auto_zwnj = .Manual_ZWNJ not_in info.flags,
				auto_zwj = .Manual_ZWJ not_in info.flags,
				random = .Random in info.flags,
				per_syllable = .Per_Syllable in info.flags,
			},
		)
	}

	if self.is_simple {
		sort_unstable_by(features[:], feature_map_cmp)
	}

	return features, required_stage, global_mask
}

// Finds every feature info in the chosen language system of each table,
// as `layout_table_find_language_feature` would one by one. The result, from
// `allocator`, has an entry for each of `feature_infos`.
//
// A language system can list 65535 feature indices and the caller can
// request any number of features, so rather than searching the list
// once per feature, this walks it once per table and looks each listed
// tag up among the requested ones.
@(private = "file")
ot_map_builder_find_language_features :: proc(
	self: ^Ot_Map_Builder,
	allocator := context.allocator,
) -> [][Layout_Table_Kind]Maybe(u16) {
	Requested :: struct {
		tag:   font_types.Tag,
		index: int,
	}
	// The infos are only sorted by tag when `is_simple` is unset.
	tags := make([]Requested, len(self.feature_infos), context.temp_allocator)
	for info, i in self.feature_infos {
		tags[i] = {info.tag, i}
	}
	sort_unstable_by(tags, proc(a, b: Requested) -> slice.Ordering {
		if c := font_types.tag_cmp(a.tag, b.tag); c != .Equal {
			return c
		}
		return slice.cmp(a.index, b.index)
	})

	indices := make([][Layout_Table_Kind]Maybe(u16), len(self.feature_infos), allocator)
	it := ot_data_layout_tables(self.layout.ot)
	for table_index, table in ot_data_layout_tables_next(&it) {
		table := table
		script := self.script_index[table_index].? or_continue
		features := layout_table_language_features(&table, script, self.lang_index[table_index])
		for index, tag in language_features_next(&features) {
			start, _ := slice.binary_search_by(
			tags,
			tag,
			proc(r: Requested, tag: font_types.Tag) -> slice.Ordering {
				// The first request of the tag: none compares equal.
				return .Less if font_types.tag_cmp(r.tag, tag) == .Less else .Greater
			},
			)
			for requested in tags[start:] {
				if requested.tag != tag {
					break
				}
				// Like the search, keep the first index listed with the tag.
				found := &indices[requested.index][table_index]
				if found^ == nil {
					found^ = index
				}
			}
		}
	}
	return indices
}

@(private = "file")
ot_map_builder_dedup_feature_infos :: proc(self: ^Ot_Map_Builder) {
	feature_infos := self.feature_infos[:]
	if len(feature_infos) == 0 {
		return
	}

	if !self.is_simple {
		sort_unstable_by(feature_infos, ot_map_feature_info_cmp)
	}

	last := 0
	for info in feature_infos[1:] {
		kept := &feature_infos[last]
		if info.tag != kept.tag {
			last += 1
			feature_infos[last] = info
			continue
		}

		if .Global in info.flags {
			kept.flags |= {.Global}
			kept.max_value = info.max_value
			kept.default_value = info.default_value
		} else {
			kept.flags -= {.Global}
			kept.max_value = max(kept.max_value, info.max_value)
			// Inherit default_value from `kept`.
		}
		kept.flags |= info.flags & {.Has_Fallback}
		kept.stage[.Gsub] = min(kept.stage[.Gsub], info.stage[.Gsub])
		kept.stage[.Gpos] = min(kept.stage[.Gpos], info.stage[.Gpos])
	}

	resize(&self.feature_infos, last + 1)
}

// Returns both results from `allocator`.
@(private = "file")
ot_map_builder_collect_lookup_stages :: proc(
	self: ^Ot_Map_Builder,
	map_features: []Feature_Map,
	required_feature_index: [Layout_Table_Kind]Maybe(u16),
	required_feature_stage: [Layout_Table_Kind]int,
	allocator := context.allocator,
) -> (
	lookups: [Layout_Table_Kind][dynamic]Lookup_Map,
	stages: [Layout_Table_Kind][dynamic]Stage_Map,
) {
	for table_index in Layout_Table_Kind {
		lookups[table_index] = make([dynamic]Lookup_Map, allocator)
		stages[table_index] = make([dynamic]Stage_Map, allocator)
		// Collect lookup indices for features.
		stage_index := 0

		variation_index := self.layout.ot.feature_variations[table_index]
		variations: read_fonts.Lookup_Variations
		lookup_variations: ^read_fonts.Lookup_Variations // points at `variations`
		lookup_count: u16
		if table, ok := ot_data_layout_table(self.layout.ot, table_index); ok {
			lookup_count = layout_table_lookup_count(&table)
			if self.layout.ot.has_lookup_variations {
				if variations, ok = layout_table_lookup_variations(&table); ok {
					lookup_variations = &variations
				}
			}
		}

		collector := lookup_collector_make(&lookups[table_index], lookup_count, context.temp_allocator)

		for stage in 0 ..< self.current_stage[table_index] {
			if feature_index, ok := required_feature_index[table_index].?;
			   ok && required_feature_stage[table_index] == stage {
				ot_map_builder_add_lookups(
					self,
					&collector,
					table_index,
					feature_index,
					variation_index,
					lookup_variations,
					GLOBAL_BIT_MASK,
					auto_zwnj = true,
					auto_zwj = true,
					random = false,
					per_syllable = false,
				)
			}

			for feature in map_features {
				if feature.stage[table_index] != stage {
					continue
				}
				ot_map_builder_add_lookups(
					self,
					&collector,
					table_index,
					feature.index[table_index].? or_continue,
					variation_index,
					lookup_variations,
					feature.mask,
					feature.auto_zwnj,
					feature.auto_zwj,
					feature.random,
					feature.per_syllable,
				)
			}

			// Sort lookups; duplicates were merged as they were added.
			last_lookup := lookup_collector_finish_stage(&collector)

			if stage_index < len(self.stages[table_index]) {
				info := self.stages[table_index][stage_index]
				if info.index == stage {
					append(&stages[table_index], Stage_Map{last_lookup = last_lookup, pause_func = info.pause_func})

					stage_index += 1
				}
			}
		}
	}

	return lookups, stages
}

// `merged` comes from `allocator`.
@(private = "file")
lookup_collector_make :: proc(
	lookups: ^[dynamic]Lookup_Map,
	lookup_count: u16,
	allocator := context.allocator,
) -> Lookup_Collector {
	merged := make([]Merged_Lookup, int(lookup_count), allocator)
	for &lookup in merged {
		lookup.position = -1
	}
	return {lookups = lookups, merged = merged}
}

// Adds a reference to a lookup from the current stage; one to a lookup
// the table does not have is ignored.
@(private = "file")
lookup_collector_add :: proc(self: ^Lookup_Collector, lookup: Lookup_Map) {
	if int(lookup.index) >= len(self.merged) {
		return
	}
	merged := &self.merged[lookup.index]
	if merged.position < self.stage_start {
		merged^ = {
			position  = len(self.lookups),
			mask      = lookup.mask,
			auto_zwnj = lookup.auto_zwnj,
			auto_zwj  = lookup.auto_zwj,
		}
		append(self.lookups, lookup)
		return
	}
	// Keep the reference that sorts first, as sorting the stage
	// and merging adjacent duplicates would.
	if first := &self.lookups[merged.position]; lookup_map_cmp(lookup, first^) == .Less {
		first^ = lookup
	}
	merged.mask |= lookup.mask
	merged.auto_zwnj &= lookup.auto_zwnj
	merged.auto_zwj &= lookup.auto_zwj
}

// Gives the lookups of the current stage their merged masks and flags,
// sorts them, and returns where the next stage starts.
@(private = "file")
lookup_collector_finish_stage :: proc(self: ^Lookup_Collector) -> int {
	stage := self.lookups[self.stage_start:]
	for &lookup in stage {
		merged := self.merged[lookup.index]
		lookup.mask = merged.mask
		lookup.auto_zwnj = merged.auto_zwnj
		lookup.auto_zwj = merged.auto_zwj
	}
	sort_unstable_by(stage, lookup_map_cmp)
	self.stage_start = len(self.lookups)
	return self.stage_start
}

// Adds the lookups of a feature to `lookups`. `lookup_variations` is nil for a
// font without them; `ok` is false when the font has no such table or feature.
@(private = "file")
ot_map_builder_add_lookups :: proc(
	self: ^Ot_Map_Builder,
	lookups: ^Lookup_Collector,
	table_index: Layout_Table_Kind,
	feature_index: u16,
	variation_index: Maybe(u32),
	lookup_variations: ^read_fonts.Lookup_Variations,
	mask: Mask,
	auto_zwnj: bool,
	auto_zwj: bool,
	random: bool,
	per_syllable: bool,
) -> (
	ok: bool,
) {
	table := ot_data_layout_table(self.layout.ot, table_index) or_return

	feature: read_fonts.Layout_Feature
	substituted := false
	if index, has_variation := variation_index.?; has_variation {
		feature, substituted = layout_table_feature_substitution(&table, index, feature_index)
	}
	if !substituted {
		feature = layout_table_feature(&table, feature_index) or_return
	}

	lookup := Lookup_Map {
		auto_zwnj    = auto_zwnj,
		auto_zwj     = auto_zwj,
		random       = random,
		mask         = mask,
		per_syllable = per_syllable,
	}
	indices := read_fonts.layout_feature_lookup_list_indices(&feature)
	// Condition records may name overlapping lookup index lists, so what
	// they add is not bounded by the table's size. Lookup variations that
	// could add more indices than there are lookup index values are
	// ignored, as nothing a feature can use needs that many.
	if lookup_variations == nil ||
	   lookup_variations_len(lookup_variations, feature_index) > MAX_LOOKUP_VARIATION_INDICES {
		for index in indices {
			lookup.index = font_types.big_endian_get(index)
			lookup_collector_add(lookups, lookup)
		}
		return true
	}
	// The feature's lookups at this location: they replace or extend
	// those of the feature, or of the alternate selected above.
	resolved := make([dynamic]u16, 0, len(indices), context.temp_allocator)
	for index in indices {
		append(&resolved, font_types.big_endian_get(index))
	}
	ot := self.layout.ot
	deltas := read_fonts.store_deltas(ot.var_store, ot.coords)
	read_fonts.lookup_variations_apply(
		lookup_variations,
		feature_index,
		ot.coords,
		&resolved,
		read_fonts.store_deltas_call,
		&deltas,
	)
	for index in resolved {
		lookup.index = index
		lookup_collector_add(lookups, lookup)
	}

	return true
}
