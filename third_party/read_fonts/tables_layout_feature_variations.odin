package mln_third_party_read_fonts

// Lookup variations (ISO/IEC 14496-22:2026, 6.2.11).

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Lookup variations, sorted by feature index. `ok` is false in version 1.0,
// which has none; an empty array is a present one.
feature_variations_lookup_variation_records :: proc(
	self: ^Feature_Variations,
) -> (
	records: []Lookup_Variation_Record,
	ok: bool,
) {
	if !font_types.major_minor_compatible_tuple2(feature_variations_version(self), 1, 1) {
		return nil, false
	}
	data := feature_variations_offset_data(self)
	if u64(feature_variations_feature_variation_record_count(self)) * 8 >
	   u64(usize_saturating_sub(len(data.bytes), 8)) {
		return nil, false
	}
	// A present, empty version-1.1 array is distinct from an absent field.
	raw_count := feature_variations_lookup_variation_record_count(self) or_return
	if u64(raw_count) > u64(max(int)) {
		return nil, false
	}
	count := int(raw_count)
	start := feature_variations_lookup_variation_record_count_byte_range(self).end
	len_bytes, mul_overflow := intrinsics.overflow_mul(count, size_of(Lookup_Variation_Record))
	if mul_overflow {
		return nil, false
	}
	end, add_overflow := intrinsics.overflow_add(start, len_bytes)
	if add_overflow {
		return nil, false
	}
	value, err := font_data_read_array(data, Lookup_Variation_Record, Range(int){start, end})
	return value, err == nil
}

// Returns the table's lookup variations, or `ok = false` if it has none.
//
// Only version 1.1 and later tables carry lookup variations, so for
// other tables this is a version check. Records that are not strictly
// sorted by feature index are ignored as a whole.
feature_variations_lookup_variations :: proc(self: ^Feature_Variations) -> (value: Lookup_Variations, ok: bool) {
	records := feature_variations_lookup_variation_records(self) or_return
	if len(records) == 0 {
		return
	}
	for i in 1 ..< len(records) {
		if lookup_variation_record_feature_index(records[i - 1]) >= lookup_variation_record_feature_index(records[i]) {
			return
		}
	}
	return {data = feature_variations_offset_data(self), records = records}, true
}

// The lookup variations of a `Feature_Variations` table, which change the
// lookups of a feature depending on the location in design space.
Lookup_Variations :: struct {
	data:    Font_Data,
	records: []Lookup_Variation_Record, // Borrowed: valid until the font data is freed.
}

// Applies the lookup variations of a feature at a location.
//
// `lookups` holds the feature's lookup indices. They are replaced,
// unless the variations only add to them, by the lookups of each
// condition record whose condition holds at `coords`. Format 2
// conditions resolve their deltas through `delta`; see
// `condition_evaluate`.
//
// The added lookups may be unsorted and repeat ones already present.
// All conditions of the feature share one evaluation budget.
//
// Returns `false`, leaving `lookups` unchanged, if the feature has no
// lookup variations.
//
// See `condition_evaluate` for `delta`; of its error only whether there is one is used.
lookup_variations_apply :: proc(
	self: ^Lookup_Variations,
	feature_index: u16,
	coords: []font_types.F2_Dot14,
	lookups: ^[dynamic]u16,
	delta: proc(index: u32, data: ^$D) -> (delta: f64, err: Error),
	data: ^D,
) -> bool {
	table := lookup_variations_feature_lookups(self, feature_index) or_return
	if .Add_Default_Lookups not_in feature_lookups_flags(&table) {
		clear(lookups)
	}
	evaluator := evaluator_make(coords, delta, data)
	lists := Lookup_Lists {
		data = feature_lookups_offset_data(&table),
	}
	defer lookup_lists_destroy(&lists)
	for record in feature_lookups_lookup_condition_records(&table) {
		holds, err := evaluator_evaluate_record(&evaluator, feature_lookups_offset_data(&table), record)
		// A condition whose delta fails does not hold.
		if err == .None && holds {
			lookup_lists_extend(&lists, record, lookups)
		}
	}
	return true
}

// Adds the lookups of every condition record of a feature, as if each
// condition held: the lookups the feature can use anywhere in design
// space.
//
// Returns `false` if the feature has no lookup variations.
lookup_variations_add_all :: proc(self: ^Lookup_Variations, feature_index: u16, lookups: ^[dynamic]u16) -> bool {
	table := lookup_variations_feature_lookups(self, feature_index) or_return
	lists := Lookup_Lists {
		data = feature_lookups_offset_data(&table),
	}
	defer lookup_lists_destroy(&lists)
	for record in feature_lookups_lookup_condition_records(&table) {
		lookup_lists_extend(&lists, record, lookups)
	}
	return true
}

// The conditional lookups of a feature, if it has readable ones. Borrowed:
// valid until the font data is freed.
lookup_variations_feature_lookups :: proc(
	self: ^Lookup_Variations,
	feature_index: u16,
) -> (
	value: Feature_Lookups,
	ok: bool,
) {
	index := support.binary_search_by(
		self.records,
		feature_index,
		proc(record: Lookup_Variation_Record, key: u16) -> slice.Ordering {
			return slice.cmp(lookup_variation_record_feature_index(record), key)
		},
	) or_return
	record := self.records[index]
	if u32(lookup_variation_record_feature_lookups_offset(record)) == 0 {
		return {}, false
	}
	table, err := lookup_variation_record_feature_lookups(record, self.data)
	if err != nil {
		return {}, false
	}
	// Checked before the records are read, whose range the generated
	// code computes without checking for overflow.
	raw_count := feature_lookups_lookup_condition_count(&table)
	if u64(raw_count) > u64(max(int)) {
		return {}, false
	}
	count := int(raw_count)
	records_len, mul_overflow := intrinsics.overflow_mul(count, size_of(Lookup_Condition_Record))
	if mul_overflow {
		return {}, false
	}
	records_end, add_overflow := intrinsics.overflow_add(
		records_len,
		feature_lookups_lookup_condition_count_byte_range(&table).end,
	)
	if add_overflow {
		return {}, false
	}
	if feature_lookups_version(&table).major == 1 && records_end <= len(feature_lookups_offset_data(&table).bytes) {
		return table, true
	}
	return {}, false
}

// The lookup index lists of a FeatureLookups table, each added at most once.
//
// Condition records can share a list, so adding each one per record would
// let a small table produce an arbitrarily long result.
@(private = "file")
Lookup_Lists :: struct {
	data:  Font_Data,
	// Owned: freed by `lookup_lists_destroy`.
	added: map[u32]struct{},
}

@(private = "file")
lookup_lists_destroy :: proc(self: ^Lookup_Lists) {
	delete(self.added)
	self^ = {}
}

// Appends the lookups of a condition record, skipping a missing,
// truncated or already added list.
@(private = "file")
lookup_lists_extend :: proc(self: ^Lookup_Lists, record: Lookup_Condition_Record, lookups: ^[dynamic]u16) {
	offset := u32(lookup_condition_record_lookup_index_list_offset(record))
	if offset == 0 || offset in self.added {
		return
	}
	self.added[offset] = {}
	list, err := lookup_condition_record_lookup_index_list(record, self.data)
	if err != nil {
		return
	}
	indices := lookup_index_list_lookup_indices(&list)
	if len(indices) != int(lookup_index_list_lookup_index_count(&list)) {
		return
	}
	for index in indices {
		append(lookups, font_types.big_endian_get(index))
	}
}
