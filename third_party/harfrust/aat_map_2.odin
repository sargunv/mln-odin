package mln_third_party_harfrust

// Mapping OpenType features to AAT ones and compiling them into the flags of
// each cluster range. The types are in aat_map.odin.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// An empty map whose memory will come from `allocator`. Free it with
// `aat_map_destroy`.
@(private)
aat_map_default :: proc(allocator := context.allocator) -> Aat_Map {
	return Aat_Map{allocator = allocator, chain_flags = make([dynamic][dynamic]Range_Flags, allocator)}
}

// Returns memory from `allocator`; free it with `aat_map_builder_destroy`.
@(private)
aat_map_builder_default :: proc(allocator := context.allocator) -> Aat_Map_Builder {
	return Aat_Map_Builder {
		allocator = allocator,
		range_first = int(FEATURE_GLOBAL_START),
		range_last = int(FEATURE_GLOBAL_END),
		current_features = make([dynamic]Aat_Map_Feature_Info, allocator),
		features = make([dynamic]Feature_Range, allocator),
	}
}

// The builder keeps its own copy of `language`, which may be nil. Returns
// memory from `allocator`; free it with `aat_map_builder_destroy`.
@(private)
aat_map_builder_make :: proc(language: ^Language, allocator := context.allocator) -> Aat_Map_Builder {
	self := aat_map_builder_default(allocator)
	if language != nil {
		self.language = language_clone(language^, allocator)
	}
	return self
}

// Adds what a feature selects in the font's `feat` table. Returns false when
// the font has no `feat` table, when AAT has no such feature, and, with nothing
// added, for an `aalt` feature whose value is above 65535.
@(private)
aat_map_builder_add_feature :: proc(self: ^Aat_Map_Builder, aat: ^Aat_Data, feature: ^Feature) -> (ok: bool) {
	feat := (&aat.tables.feat.?) or_return

	if feature.tag == {'a', 'a', 'l', 't'} {
		alternates, exposed := read_fonts.feat_find(feat, u16(FEATURE_TYPE_CHARACTER_ALTERNATIVES))
		exposes_feature := exposed && read_fonts.feature_name_n_settings(alternates) != 0

		if !exposes_feature {
			return true
		}

		setting := support.try_int_cast(u16, feature.value) or_return
		append(
			&self.features,
			Feature_Range {
				start = feature.start,
				end = feature.end,
				info = Aat_Map_Feature_Info {
					kind = u16(FEATURE_TYPE_CHARACTER_ALTERNATIVES),
					setting = setting,
					is_exclusive = true,
				},
			},
		)
	}

	mappings := feature_mappings[:]
	idx := support.binary_search_by(
		mappings,
		feature.tag,
		proc(map_: Feature_Mapping, tag: font_types.Tag) -> slice.Ordering {
			return font_types.tag_cmp(map_.ot_feature_tag, tag)
		},
	) or_return
	mapping := mappings[idx]

	feature_name, found := read_fonts.feat_find(feat, u16(mapping.aat_feature_type))

	if !found || read_fonts.feature_name_n_settings(feature_name) == 0 {
		// Special case: `compile_flags` will fall back to the deprecated version of
		// small-caps if necessary, so we need to check for that possibility.
		// https://github.com/harfbuzz/harfbuzz/issues/2307
		if mapping.aat_feature_type == FEATURE_TYPE_LOWER_CASE &&
		   mapping.selector_to_enable == FEATURE_SELECTOR_LOWER_CASE_SMALL_CAPS {
			feature_name, found = read_fonts.feat_find(feat, u16(FEATURE_TYPE_LETTER_CASE))
		}
	}

	if found && read_fonts.feature_name_n_settings(feature_name) != 0 {
		setting := u16(mapping.selector_to_enable if feature.value != 0 else mapping.selector_to_disable)

		append(
			&self.features,
			Feature_Range {
				start = feature.start,
				end = feature.end,
				info = Aat_Map_Feature_Info {
					kind = u16(mapping.aat_feature_type),
					setting = setting,
					is_exclusive = read_fonts.feature_name_is_exclusive(feature_name),
				},
			},
		)
	}

	return true
}

// Appends each chain's flags per cluster range to `m`.
@(private)
aat_map_builder_compile :: proc(self: ^Aat_Map_Builder, aat: ^Aat_Data, m: ^Aat_Map) {
	// Compute active features per range, and compile each.
	feature_events := make([dynamic]Feature_Event, context.temp_allocator)
	for feature in self.features {
		if feature.start == feature.end {
			continue
		}

		append(
			&feature_events,
			Feature_Event{index = int(feature.start), start = true, seq = len(feature_events), feature = feature.info},
		)

		append(
			&feature_events,
			Feature_Event{index = int(feature.end), start = false, seq = len(feature_events), feature = feature.info},
		)
	}

	sort_unstable_by(feature_events[:], feature_event_cmp)

	// Add a strategic final event.
	append(&feature_events, Feature_Event{index = int(max(u32)), start = false, seq = len(feature_events)})

	// Scan events and save features for each range.
	active_features := make([dynamic]Aat_Map_Feature_Info, context.temp_allocator)
	last_index := 0

	for event in feature_events {
		if event.index != last_index {
			// Save a snapshot of active features and the range.
			// Sort features and merge duplicates.
			clear(&self.current_features)
			append(&self.current_features, ..active_features[:])
			self.range_first = last_index
			self.range_last = event.index - 1 // `index` is not 0, as `last_index` starts there

			if len(self.current_features) > 0 {
				slice.sort_by_cmp(self.current_features[:], aat_map_feature_info_cmp)
				j := 0
				for i in 1 ..< len(self.current_features) {
					// Nonexclusive feature selectors come in even/odd pairs to turn a setting on/off
					// respectively, so we mask out the low-order bit when checking for "duplicates"
					// (selectors referring to the same feature setting) here.
					non_exclusive :=
						!self.current_features[i].is_exclusive &&
						(self.current_features[i].setting &~ 1) != (self.current_features[j].setting &~ 1)

					if self.current_features[i].kind != self.current_features[j].kind || non_exclusive {
						j += 1
						self.current_features[j] = self.current_features[i]
					}
				}
				resize(&self.current_features, j + 1)
			}

			compile_flags(aat, self, m)
			last_index = event.index
		}

		if event.start {
			append(&active_features, event.feature)
		} else if index, found := slice.linear_search(active_features[:], event.feature); found {
			ordered_remove(&active_features, index)
		}
	}

	for chain_flags in m.chain_flags {
		if len(chain_flags) > 0 {
			chain_flags[len(chain_flags) - 1].cluster_last = FEATURE_GLOBAL_END
		}
	}
}

// Orders by kind, then by setting unless `a` is exclusive. The two settings of
// an on/off pair compare equal.
@(private)
aat_map_feature_info_cmp :: proc(a, b: Aat_Map_Feature_Info) -> slice.Ordering {
	if a.kind != b.kind {
		return slice.cmp(a.kind, b.kind)
	}
	if !a.is_exclusive && (a.setting &~ 1) != (b.setting &~ 1) {
		return slice.cmp(a.setting, b.setting)
	}
	return .Equal
}

// Orders by index, ends before starts, then by the order of addition.
@(private = "file")
feature_event_cmp :: proc(a, b: Feature_Event) -> slice.Ordering {
	if a.index != b.index {
		return slice.cmp(a.index, b.index)
	}
	if a.start != b.start {
		return slice.cmp(u8(a.start), u8(b.start))
	}
	return slice.cmp(a.seq, b.seq)
}
