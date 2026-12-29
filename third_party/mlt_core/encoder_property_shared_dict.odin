package mln_third_party_mlt_core

// Optimizer that groups string columns into shared dictionaries using `MinHash`
// similarity, then hands off to per-column auto-encoders.
//
// Its hash maps and sets are lookup-only or sorted before their contents
// reach any output: `cluster_by_similarity` sorts its groups, and the
// `seen`, `dict_index` and union sets are only probed.

import "base:intrinsics"
import "core:hash/xxhash"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"
import fsst "mln:third_party/fsst"

// Number of `MinHash` permutations. 128 gives ~9 % error on Jaccard estimates.
@(private = "file")
MINHASH_PERMUTATIONS :: 128

// String columns whose estimated Jaccard similarity exceeds this threshold are
// grouped into a single shared dictionary.
@(private = "file")
MINHASH_SIMILARITY_THRESHOLD :: f64(0.075)

// Groups whose sum of per-column unique-corpus bytes exceeds this are validated via `group_is_beneficial`.
// Smaller groups are kept unconditionally.
@(private = "file")
VALIDATE_CORPUS_THRESHOLD :: 100_000

// Minimum dedup ratio (`1 - union/sum_individual`) for a validated group to be retained.
@(private = "file")
MIN_DEDUP_RATIO :: f64(0.05)

// Borrows the source's names and values.
@(private = "file")
String_Profile :: struct {
	col_idx:        int,
	name:           string,
	// Distinct values in first-seen order, for `group_is_beneficial`.
	unique_values:  [dynamic]string,
	// `MinHash` over exact string values.
	exact_hashes:   [dynamic]u64,
	// `MinHash` over byte trigrams (empty when all strings are shorter than 3 bytes).
	trigram_hashes: [dynamic]u64,
}

@(private = "file")
string_profile_destroy :: proc(self: ^String_Profile) {
	delete(self.unique_values)
	delete(self.exact_hashes)
	delete(self.trigram_hashes)
	self^ = {}
}

// Compute which string columns of `source` can be merged into a shared dict.
//
// The roles come from `allocator`, as the ones they replace in `properties` do.
@(private)
group_string_properties :: proc(source: ^$S, properties: []Property_Stats, allocator := context.allocator) {
	trigrams := make([dynamic]u32)
	defer delete(trigrams)
	profiles := make([dynamic]String_Profile)
	defer {
		support.destroy_list(&profiles, string_profile_destroy)
	}
	for kind, col_idx in layer_source_property_kinds(source) {
		if kind != .Str {
			continue
		}
		name := layer_source_property_name(source, col_idx)
		seen := make(map[string]struct{})
		defer delete(seen)
		vals := make([dynamic]string)
		for f in 0 ..< layer_source_feature_count(source) {
			value := layer_source_property(source, f, col_idx) or_continue
			s := value.(string) or_continue
			if s not_in seen {
				seen[s] = {}
				append(&vals, s)
			}
		}
		if len(vals) == 0 {
			delete(vals)
			continue
		}
		exact_inputs := make([]u64, len(vals))
		defer delete(exact_inputs)
		for s, i in vals {
			// core:hash/xxhash asserts a non-nil input, which an empty
			// string need not have; hash empty strings from a non-nil empty slice.
			@(static, rodata)
			empty := [1]u8{}
			input := transmute([]u8)s if len(s) > 0 else empty[:0]
			exact_inputs[i] = xxhash.XXH3_64_default(input)
		}
		exact_hashes := min_hashes(exact_inputs)
		clear(&trigrams)
		for s in vals {
			w := transmute([]u8)s
			for i in 0 ..< max(len(w) - 2, 0) {
				append(&trigrams, u32(w[i]) << 16 | u32(w[i + 1]) << 8 | u32(w[i + 2]))
			}
		}
		support.sort_unstable(trigrams[:])
		resize(&trigrams, len(slice.unique(trigrams[:])))
		trigram_inputs := make([]u64, len(trigrams))
		defer delete(trigram_inputs)
		for t, i in trigrams {
			trigram_inputs[i] = mix64(u64(t))
		}
		trigram_hashes := min_hashes(trigram_inputs)
		append(
			&profiles,
			String_Profile {
				col_idx = col_idx,
				name = name,
				unique_values = vals,
				exact_hashes = exact_hashes,
				trigram_hashes = trigram_hashes,
			},
		)
	}

	groups := cluster_by_similarity(profiles[:])
	defer {
		for g in groups {
			delete(g, context.allocator)
		}
		delete(groups, context.allocator)
	}
	for group in groups {
		for p in group {
			_, all_null := properties[profiles[p].col_idx].presence.(Presence_All_Null)
			assert(!all_null)
		}
		owner_col := profiles[group[0]].col_idx
		property_typed_stats_set_shared_dict(
			&properties[owner_col].stats,
			Shared_Dict_Role(common_prefix_name(profiles[:], group, allocator)),
			allocator,
		)
		for p in group[1:] {
			property_typed_stats_set_shared_dict(
				&properties[profiles[p].col_idx].stats,
				Shared_Dict_Role(owner_col),
				allocator,
			)
		}
	}
}

// `SplitMix64`'s finalizer, whose products wrap.
@(private = "file")
mix64 :: #force_inline proc(x: u64) -> u64 {
	x := x
	x = (x ~ (x >> 30)) * 0xbf58_476d_1ce4_e5b9
	x = (x ~ (x >> 27)) * 0x94d0_49bb_1331_11eb
	return x ~ (x >> 31)
}

// `MinHash` signature of pre-hashed elements via double hashing, empty when there are none.
//
// Returns memory from `context.allocator`; free it with `delete`.
@(private = "file")
min_hashes :: proc(hashes: []u64) -> [dynamic]u64 {
	if len(hashes) == 0 {
		return {}
	}
	mins: [MINHASH_PERMUTATIONS]u64 = max(u64)
	for h in hashes {
		h1 := mix64(h)
		h2 := mix64(h1) | 1
		v := h1
		for &m in mins {
			m = min(m, v)
			v = v + h2
		}
	}
	return slice.clone_to_dynamic(mins[:])
}

// Estimate Jaccard similarity from two `MinHash` signature vectors.
@(private = "file")
minhash_similarity :: proc(a: []u64, b: []u64) -> f64 {
	if len(a) == 0 || len(b) == 0 {
		return 0.0
	}
	matches := 0
	for i in 0 ..< min(len(a), len(b)) {
		if a[i] == b[i] {
			matches += 1
		}
	}
	return f64(matches) / f64(len(a))
}

// Whether a shared-dictionary group has enough cross-column value dedup to justify combining.
// Groups below `VALIDATE_CORPUS_THRESHOLD` are always kept; larger ones need `MIN_DEDUP_RATIO` savings.
@(private = "file")
group_is_beneficial :: proc(profiles: []String_Profile, group: []int) -> bool {
	sum_individual := 0
	for p in group {
		for s in profiles[p].unique_values {
			sum_individual += len(s)
		}
	}

	if sum_individual <= VALIDATE_CORPUS_THRESHOLD {
		return true
	}

	all_values := make(map[string]struct{})
	defer delete(all_values)
	for p in group {
		for s in profiles[p].unique_values {
			all_values[s] = {}
		}
	}
	union_bytes := 0
	for s in all_values {
		union_bytes += len(s)
	}

	dedup_savings := max(sum_individual - union_bytes, 0)
	return f64(dedup_savings) / f64(sum_individual) >= MIN_DEDUP_RATIO
}

// The groups, each the indexes into `profiles` of its members. Returns memory
// from `context.allocator`; free each group and the slice with `delete` and it.
@(private = "file")
cluster_by_similarity :: proc(profiles: []String_Profile) -> [][]int {
	if len(profiles) == 0 {
		return nil
	}
	n := len(profiles)
	uf := quick_union_uf_make(n)
	defer quick_union_uf_destroy(&uf)

	for i in 0 ..< n {
		for j in (i + 1) ..< n {
			exact := minhash_similarity(profiles[i].exact_hashes[:], profiles[j].exact_hashes[:])
			tri := minhash_similarity(profiles[i].trigram_hashes[:], profiles[j].trigram_hashes[:])
			if support.max_num(exact, tri) > MINHASH_SIMILARITY_THRESHOLD {
				quick_union_uf_union(&uf, i, j)
			}
		}
	}

	// The map's iteration order is undone by the sorts below.
	groups_map := make(map[int][dynamic]int)
	defer delete(groups_map)
	for i in 0 ..< n {
		root := quick_union_uf_find(&uf, i)
		if root not_in groups_map {
			groups_map[root] = make([dynamic]int)
		}
		append(&groups_map[root], i)
	}

	groups := make([dynamic][]int)
	for _, v in groups_map {
		if len(v) >= 2 && group_is_beneficial(profiles, v[:]) {
			// The profiles are in column order, so their indexes order as their
			// columns do.
			support.sort_unstable(v[:])
			append(&groups, v[:])
		} else {
			delete(v)
		}
	}

	// By the column of each group's first member.
	support.sort_unstable_by_key(groups[:], proc(g: []int) -> int {
		return g[0]
	})
	return groups[:]
}

// A common prefix of the names of the group's columns.
//
// Counts the common leading characters, then cuts the first name at the char
// boundary at or below that count taken as a byte offset. Returns memory from
// `allocator`.
@(private = "file")
common_prefix_name :: proc(profiles: []String_Profile, group: []int, allocator := context.allocator) -> string {
	assert(len(group) != 0)
	first := profiles[group[0]].name
	prefix_len := len(first)
	for p in group[1:] {
		new_len := 0
		a, b := first, profiles[p].name
		for len(a) > 0 && len(b) > 0 {
			ra, sa := utf8.decode_rune_in_string(a)
			rb, sb := utf8.decode_rune_in_string(b)
			if ra != rb {
				break
			}
			new_len += 1
			a = a[sa:]
			b = b[sb:]
		}
		prefix_len = min(prefix_len, new_len)
		if prefix_len == 0 {
			return strings.clone("", allocator)
		}
	}
	return strings.clone(first[:floor_char_boundary(first, prefix_len)], allocator)
}

// The last character boundary of `s` at or before `index`.
@(private = "file")
floor_char_boundary :: proc(s: string, index: int) -> int {
	if index >= len(s) {
		return len(s)
	}
	i := index
	for i > 0 && (s[i] & 0xC0) == 0x80 {
		i -= 1
	}
	return i
}

// The corpus bytes `span` covers, or false when they are not a whole substring
// of it. Borrowed: valid until the column is freed.
@(require_results)
staged_shared_dict_get :: proc(self: ^Staged_Shared_Dict, span: Dict_Span) -> (s: string, ok: bool) {
	corpus := self.data
	start, end := int(span.start), int(span.end)
	if start > end || end > len(corpus) {
		return "", false
	}
	if !support.is_char_boundary(corpus, start) || !support.is_char_boundary(corpus, end) {
		return "", false
	}
	return corpus[start:end], true
}

// Every distinct span the items' present values cover, sorted. Returns memory
// from `allocator`; free it with `delete(list, allocator)`.
@(require_results)
collect_staged_shared_dict_spans :: proc(
	items: []Staged_Shared_Dict_Item,
	allocator := context.allocator,
) -> []Dict_Span {
	spans := make([dynamic]Dict_Span, allocator)
	for &item in items {
		it := staged_shared_dict_item_dense_spans(&item)
		for span in staged_shared_dict_item_dense_spans_next(&it) {
			append(&spans, span)
		}
	}
	support.sort_unstable_by(spans[:], proc(a, b: Dict_Span) -> bool {
		return a.start < b.start || (a.start == b.start && a.end < b.end)
	})
	return slice.unique(spans[:])
}

// Only tests call it.
when ODIN_TEST {
	@(private)
	staged_shared_dict_item_set_presence :: proc(self: ^Staged_Shared_Dict_Item, value: bool) {
		self.has_presence = value
	}
}

// Whether each feature has a value. Borrows the item.
Staged_Shared_Dict_Item_Presence_Bools_Iter :: struct {
	ranges: []Dict_Range,
	index:  int,
}

@(require_results)
staged_shared_dict_item_presence_bools :: proc(
	self: ^Staged_Shared_Dict_Item,
) -> Staged_Shared_Dict_Item_Presence_Bools_Iter {
	return Staged_Shared_Dict_Item_Presence_Bools_Iter{ranges = self.ranges[:]}
}

staged_shared_dict_item_presence_bools_next :: proc(
	it: ^Staged_Shared_Dict_Item_Presence_Bools_Iter,
) -> (
	present: bool,
	ok: bool,
) {
	if it.index >= len(it.ranges) {
		return false, false
	}
	range := it.ranges[it.index]
	it.index += 1
	_, present = decode_shared_dict_range(range)
	return present, true
}

// The spans of the features that have a value, in order. Borrows the item.
Staged_Shared_Dict_Item_Dense_Spans_Iter :: struct {
	ranges: []Dict_Range,
	index:  int,
}

@(require_results)
staged_shared_dict_item_dense_spans :: proc(
	self: ^Staged_Shared_Dict_Item,
) -> Staged_Shared_Dict_Item_Dense_Spans_Iter {
	return Staged_Shared_Dict_Item_Dense_Spans_Iter{ranges = self.ranges[:]}
}

staged_shared_dict_item_dense_spans_next :: proc(
	it: ^Staged_Shared_Dict_Item_Dense_Spans_Iter,
) -> (
	span: Dict_Span,
	ok: bool,
) {
	for it.index < len(it.ranges) {
		range := it.ranges[it.index]
		it.index += 1
		if s, present := decode_shared_dict_range(range); present {
			return s, true
		}
	}
	return {}, false
}

@(require_results)
staged_shared_dict_feature_count :: proc(self: ^Staged_Shared_Dict) -> int {
	if len(self.items) == 0 {
		return 0
	}
	return len(self.items[0].ranges)
}

// One column of `staged_shared_dict_make`. Borrowed: valid until the call
// returns.
Staged_Shared_Dict_Column :: struct {
	suffix:   string,
	// One value per feature, nil for a feature without one.
	values:   []Maybe(string),
	presence: Presence,
}

// Build a shared-dictionary column directly from raw per-column string data.
//
// A column's `values` hold one optional string per feature.  All unique
// non-null strings across every column are deduplicated into a shared byte
// corpus; per-feature byte-range offsets into that corpus are recorded in each
// shared-dictionary item.
//
// Copies `prefix`, the suffixes and the values. Returns memory from
// `allocator`; free it with `staged_shared_dict_destroy`.
@(require_results)
staged_shared_dict_make :: proc(
	prefix: string,
	columns: []Staged_Shared_Dict_Column,
	allocator := context.allocator,
) -> (
	dict: Staged_Shared_Dict,
	err: Mlt_Error,
) {
	// Its keys borrow `columns`.
	dict_index := make(map[string]Dict_Span)
	defer delete(dict_index)
	data := strings.builder_make(allocator)
	items := make([dynamic]Staged_Shared_Dict_Item, 0, len(columns), allocator)
	defer if err != nil {
		strings.builder_destroy(&data)
		support.destroy_list(&items, staged_shared_dict_item_destroy, allocator)
	}

	for &column in columns {
		ranges := make([dynamic]Dict_Range, 0, len(column.values), allocator)
		defer if err != nil {
			delete(ranges)
		}
		for opt_val in column.values {
			s, ok := opt_val.?
			if !ok {
				append(&ranges, DICT_RANGE_NULL)
				continue
			}
			span, found := dict_index[s]
			if !found {
				data_len := strings.builder_len(data)
				start := maybe_or_overflow(u32(data_len), data_len <= int(max(u32))) or_return
				s_len := maybe_or_overflow(u32(len(s)), len(s) <= int(max(u32))) or_return
				sum, overflow := intrinsics.overflow_add(start, s_len)
				span = {start, maybe_or_overflow(sum, !overflow) or_return}
				strings.write_string(&data, s)
				dict_index[s] = span
			}
			append(&ranges, encode_shared_dict_range(span.start, span.end) or_return)
		}
		_, all_present := column.presence.(Presence_All_Present)
		append(
			&items,
			Staged_Shared_Dict_Item {
				suffix = strings.clone(column.suffix, allocator),
				ranges = ranges,
				has_presence = !all_present,
			},
		)
	}

	return Staged_Shared_Dict {
			prefix = strings.clone(prefix, allocator),
			data = strings.to_string(data),
			items = items,
		},
		nil
}

// Encode a shared-dictionary property and write it to `enc`.
//
// When `encoder_override_str_enc` returns nil, auto-selects the corpus encoding (FSST if viable, else plain)
// and uses automatic offset encoders.
// When it returns an encoding, uses the caller-specified encoding and `encoder_override_int_enc` for offsets.
//
// The caller (staging) is responsible for not creating empty `Staged_Shared_Dict` instances.
@(private)
codecs_write_shared_dict :: proc(self: ^Codecs, shared_dict: ^Staged_Shared_Dict, enc: ^Encoder) -> Mlt_Error {
	dict_spans := collect_staged_shared_dict_spans(shared_dict.items[:])
	defer delete(dict_spans, context.allocator)
	dict := make([dynamic]string, 0, len(dict_spans))
	defer delete(dict)
	for span in dict_spans {
		s, ok := staged_shared_dict_get(shared_dict, span)
		if !ok {
			return Mlt_Error_Dict_Index_Out_Of_Bounds{span.start, len(dict_spans)}
		}
		append(&dict, s)
	}
	dict_index := make(map[Dict_Span]u32)
	defer delete(dict_index)
	for span, i in dict_spans {
		dict_index[span] = u32(i)
	}

	// Decide corpus encoding upfront to determine the stream count for the varint header.
	// FSST uses 4 streams; plain uses 2.
	fsst_raw: Maybe(Fsst_Raw_Data)
	defer if raw, ok := &fsst_raw.?; ok {
		fsst_raw_data_destroy(raw)
	}
	if str_enc, ok := encoder_override_str_enc(enc, shared_dict.prefix); ok {
		switch str_enc {
		case .Fsst, .Fsst_Dict, .Fsst_Front_Dict:
			byte_slices := make([][]u8, len(dict), context.temp_allocator)
			for s, i in dict {
				byte_slices[i] = transmute([]u8)s
			}
			compressor := fsst.compressor_train(byte_slices)
			defer fsst.compressor_destroy(&compressor)
			fsst_raw = compress_fsst_with(dict[:], &compressor)
		case .Plain, .Dict, .Front_Dict:
		}
	} else {
		// The cache key includes the suffix.
		// Otherwise two groups could share a prefix (e.g. "name:" for Arabic vs Cyrillic scripts).
		// Grouping happens once and item order is deterministic, so the first suffix is a stable key.
		first_suffix := shared_dict.items[0].suffix if len(shared_dict.items) > 0 else ""
		key := strings.concatenate({shared_dict.prefix, first_suffix}, context.temp_allocator)
		// `encoder_fsst_compressor` honors `allow_fsst` and caches across sort trials.
		if c := encoder_fsst_compressor(enc, key, dict[:]); c != nil {
			fsst_raw = compress_fsst_with(dict[:], c)
		}
	}
	dict_stream_count := u32(4) if fsst_raw != nil else 2

	children_count := try_from_int(u32(len(shared_dict.items)), len(shared_dict.items) <= int(max(u32))) or_return
	optional := 0
	for p in shared_dict.items {
		if p.has_presence {
			optional += 1
		}
	}
	optional_count := try_from_int(u32(optional), optional <= int(max(u32))) or_return
	stream_len := checked_sum3(dict_stream_count, children_count, optional_count) or_return

	// Write stream data: total count, corpus streams, then per-child streams.
	dynamic_write_varint(&enc.data, stream_len)
	if raw, ok := &fsst_raw.?; ok {
		write_fsst_data(raw, .Single, shared_dict.prefix, enc, self) or_return
	} else {
		lengths := strings_to_lengths(dict[:]) or_return
		defer delete(lengths)
		ctx := stream_ctx_prop(Length_Type.Dictionary, shared_dict.prefix)
		codecs_write_int_stream(self, lengths[:], &ctx, enc) or_return
		write_raw_str_data(dict[:], .Shared, enc) or_return
	}

	encoder_write_column_header(enc, .Shared_Dict, shared_dict.prefix) or_return
	dynamic_write_varint(&enc.meta, children_count)

	for &item in shared_dict.items {
		if item.has_presence {
			dynamic_write_varint(&enc.data, u32(2))
			encoder_write_column_type(enc, .Opt_Str) or_return
			bools := make([dynamic]bool, 0, len(item.ranges))
			defer delete(bools)
			it := staged_shared_dict_item_presence_bools(&item)
			for b in staged_shared_dict_item_presence_bools_next(&it) {
				append(&bools, b)
			}
			codecs_write_presence_stream(self, bools[:], enc) or_return
		} else {
			dynamic_write_varint(&enc.data, u32(1))
			encoder_write_column_type(enc, .Str) or_return
		}
		encoder_write_column_name(enc, item.suffix) or_return

		offsets := make([dynamic]u32)
		defer delete(offsets)
		it := staged_shared_dict_item_dense_spans(&item)
		for span in staged_shared_dict_item_dense_spans_next(&it) {
			offset, found := dict_index[span]
			if !found {
				return Mlt_Error_Dict_Index_Out_Of_Bounds{span.start, len(dict_spans)}
			}
			append(&offsets, offset)
		}
		ctx := stream_ctx_prop2(Offset_Type.String, shared_dict.prefix, item.suffix)
		codecs_write_int_stream(self, offsets[:], &ctx, enc) or_return
	}

	return nil
}
