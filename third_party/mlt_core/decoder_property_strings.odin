package mln_third_party_mlt_core

import "base:intrinsics"
import "core:strings"

import "mln:support"

// The code of a null value in `parsed_strings_dictionary`.
PARSED_STRINGS_NULL_CODE :: u32(max(u32))

// A string column from its per-feature ends (see `Parsed_Strings.lengths`)
// and the bytes they index.
//
// Takes ownership of `lengths`. `data` is borrowed unless `data_owned` is set,
// when `allocator` owns it and the column frees it. Free the column with
// `parsed_strings_destroy`.
@(require_results)
parsed_strings_make :: proc(
	name: string,
	lengths: [dynamic]i32,
	data: string,
	data_owned := false,
	allocator := context.allocator,
) -> Parsed_Strings {
	return Parsed_Strings{name = name, lengths = lengths, data = data, data_owned = data_owned, allocator = allocator}
}

@(require_results)
parsed_strings_feature_count :: proc(self: ^Parsed_Strings) -> int {
	if codes, ok := self.codes.?; ok {
		return len(codes)
	}
	return len(self.lengths)
}

// Whether each feature has a value.
//
// Returns memory from `allocator`; free it with `delete(list, allocator)`.
@(require_results)
parsed_strings_presence_bools :: proc(self: ^Parsed_Strings, allocator := context.allocator) -> []bool {
	if codes, ok := self.codes.?; ok {
		out := make([]bool, len(codes), allocator)
		for code, i in codes {
			out[i] = code != PARSED_STRINGS_NULL_CODE
		}
		return out
	}
	out := make([]bool, len(self.lengths), allocator)
	for end, i in self.lengths {
		out[i] = end >= 0
	}
	return out
}

// The value of feature `idx`, or `ok = false` for a null or past the end.
//
// Borrowed: valid until the column is destroyed (and, for a column that
// borrows the tile, until the tile bytes are freed).
@(require_results)
parsed_strings_get :: proc(self: ^Parsed_Strings, idx: u32) -> (value: string, ok: bool) {
	if codes, has_codes := self.codes.?; has_codes {
		i := int(idx)
		if i >= len(codes) {
			return "", false
		}
		return parsed_strings_entry(self, codes[i])
	}
	return parsed_strings_entry(self, idx)
}

// A dictionary-coded column as its entries and the entry each value names, or
// `PARSED_STRINGS_NULL_CODE` for a null; `ok = false` for a column that stores each value.
//
// Read the entries with `parsed_strings_dictionary_next`; each is a view of the
// column. Borrowed: valid while the column is unchanged.
@(require_results)
parsed_strings_dictionary :: proc(
	self: ^Parsed_Strings,
) -> (
	entries: Parsed_Strings_Dictionary_Iter,
	codes: []u32,
	ok: bool,
) {
	c := self.codes.? or_return
	return Parsed_Strings_Dictionary_Iter{strings = self, end = len(self.lengths)}, c[:], true
}

// The entries of a dictionary-coded column (`parsed_strings_dictionary`), in
// code order. Borrowed: valid while its column is unchanged.
Parsed_Strings_Dictionary_Iter :: struct {
	strings: ^Parsed_Strings,
	// The next entry to yield.
	index:   int,
	end:     int,
}

// The next entry (empty for an entry that is null or outside the data), or
// `ok = false` at the end.
parsed_strings_dictionary_next :: proc(it: ^Parsed_Strings_Dictionary_Iter) -> (entry: string, ok: bool) {
	if it.index >= it.end {
		return "", false
	}
	i := it.index
	it.index += 1
	if i <= int(max(u32)) {
		if value, present := parsed_strings_entry(it.strings, u32(i)); present {
			return value, true
		}
	}
	return "", true
}

// How many entries are left.
@(require_results)
parsed_strings_dictionary_len :: proc(it: ^Parsed_Strings_Dictionary_Iter) -> int {
	return it.end - it.index
}

// The string `lengths` and `data` hold at `idx`, or `ok = false` for a null.
@(private = "file")
parsed_strings_entry :: proc(self: ^Parsed_Strings, idx: u32) -> (value: string, ok: bool) {
	i := int(idx)

	if i >= len(self.lengths) {
		return "", false
	}
	end_raw := self.lengths[i]
	if end_raw < 0 {
		return "", false
	}
	end := int(decode_end(end_raw))

	start := 0
	if i >= 1 {
		start = int(decode_end(self.lengths[i - 1]))
	}

	return str_get(self.data, start, end)
}

// Every present value, copied.
//
// Returns memory from `allocator`; free each string and the slice with `delete` and it.
@(require_results)
parsed_strings_dense_values :: proc(self: ^Parsed_Strings, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	it := parsed_strings_values(self)
	for value in parsed_strings_values_next(&it) {
		if v, ok := value.?; ok {
			append(&out, strings.clone(v, allocator))
		}
	}
	return out[:]
}

// Every value, nil for a null, copied.
//
// Returns memory from `allocator`; free each string and the slice with `delete` and it.
@(require_results)
parsed_strings_materialize :: proc(self: ^Parsed_Strings, allocator := context.allocator) -> []Maybe(string) {
	out := make([dynamic]Maybe(string), allocator)
	it := parsed_strings_values(self)
	for value in parsed_strings_values_next(&it) {
		if v, ok := value.?; ok {
			append(&out, strings.clone(v, allocator))
		} else {
			append(&out, nil)
		}
	}
	return out[:]
}

// Each value in turn, nil for a null.
//
// Borrowed: valid while the column is unchanged.
@(private, require_results)
parsed_strings_values :: proc(self: ^Parsed_Strings) -> Parsed_Strings_Values_Iter {
	count := parsed_strings_feature_count(self)
	return Parsed_Strings_Values_Iter{strings = self, end = u32(min(count, int(max(u32))))}
}

// The cursor `parsed_strings_values` returns.
@(private)
Parsed_Strings_Values_Iter :: struct {
	strings: ^Parsed_Strings,
	index:   u32,
	end:     u32,
}

// The next value (nil for a null), or `ok = false` at the end.
@(private)
parsed_strings_values_next :: proc(it: ^Parsed_Strings_Values_Iter) -> (value: Maybe(string), ok: bool) {
	if it.index >= it.end {
		return nil, false
	}
	i := it.index
	it.index += 1
	if v, present := parsed_strings_get(it.strings, i); present {
		return v, true
	}
	return nil, true
}

// The bytes a copy of every value takes, a dictionary entry counted once per feature naming it.
@(private = "file")
parsed_strings_copy_bytes :: proc(self: ^Parsed_Strings) -> int {
	total := 0
	it := parsed_strings_values(self)
	for value in parsed_strings_values_next(&it) {
		if v, ok := value.?; ok {
			total = saturating_add_bytes(total, len(v))
		}
	}
	return total
}

// Charge `dec` for a copy of every string property value, before copying them out.
// A dictionary code is a few bits naming a whole entry, so the copies can far outgrow the decoded layer.
parsed_layer01_charge_string_copies :: proc(self: ^Parsed_Layer01, dec: ^Decoder) -> Mlt_Error {
	bytes := 0
	for &property in self.properties {
		#partial switch &p in property {
		case Parsed_Strings:
			bytes = saturating_add_bytes(bytes, parsed_strings_copy_bytes(&p))
		case Parsed_Shared_Dict:
			bytes = saturating_add_bytes(bytes, parsed_shared_dict_copy_bytes(&p))
		}
	}
	return decoder_consume_copies(dec, bytes)
}

// The same name and the same values, whether coded or not.
@(require_results)
parsed_strings_equal :: proc(a, b: ^Parsed_Strings) -> bool {
	if a.name != b.name {
		return false
	}
	ia := parsed_strings_values(a)
	ib := parsed_strings_values(b)
	for {
		va, more_a := parsed_strings_values_next(&ia)
		vb, more_b := parsed_strings_values_next(&ib)
		if more_a != more_b {
			return false
		}
		if !more_a {
			return true
		}
		if va != vb {
			return false
		}
	}
}

// The byte span `start ..< end` into a dictionary or a shared dictionary's
// corpus.
Dict_Span :: struct {
	start: u32,
	end:   u32,
}

#assert(size_of(Dict_Span) == 8)
// `resolve_dict_spans` charges this size per feature.
#assert(size_of(Maybe(Dict_Span)) == 12)

// The span a range names, or `ok = false` for `DICT_RANGE_NULL` (any negative end).
@(private, require_results)
decode_shared_dict_range :: proc(range: Dict_Range) -> (span: Dict_Span, ok: bool) {
	if range.start >= 0 && range.end >= 0 {
		return Dict_Span{u32(range.start), u32(range.end)}, true
	}
	return {}, false
}

// The span of each entry of a dictionary whose entries are `lengths` long,
// back to back.
//
// Returns memory from `allocator`; free it with `delete`.
@(private)
shared_dict_spans :: proc(
	lengths: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	spans: [dynamic]Dict_Span,
	err: Mlt_Error,
) {
	spans = decoder_alloc(Dict_Span, dec, len(lengths), allocator) or_return
	offset := u32(0)
	for len_ in lengths {
		start := offset
		offset = intrinsics.saturating_add(offset, len_)
		append(&spans, Dict_Span{start, offset})
	}
	return spans, nil
}

// The span each feature names, nil for a null: `offsets` holds an entry of
// `dict_spans` per present feature (`presence` nil: every feature).
//
// Returns memory from `allocator`; free it with `delete`.
@(private)
resolve_dict_spans :: proc(
	offsets: []u32,
	presence: ^Bit_Slice,
	dict_spans: []Dict_Span,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	resolved: [dynamic]Maybe(Dict_Span),
	err: Mlt_Error,
) {
	present_count := presence.len if presence != nil else len(offsets)
	resolved = decoder_alloc(Maybe(Dict_Span), dec, present_count, allocator) or_return
	defer if err != nil {
		delete(resolved)
		resolved = nil
	}
	next := 0

	if presence != nil {
		fail :: proc(presence: ^Bit_Slice, offsets: []u32) -> Mlt_Error {
			return Mlt_Error_Presence_Value_Count_Mismatch{bit_slice_count_ones(presence, presence.len), len(offsets)}
		}
		for i in 0 ..< presence.len {
			present, _ := bit_slice_get(presence, i)
			if !present {
				append(&resolved, nil)
				continue
			}
			if next >= len(offsets) {
				return resolved, fail(presence, offsets)
			}
			idx := offsets[next]
			next += 1
			if int(idx) >= len(dict_spans) {
				return resolved, Mlt_Error_Dict_Index_Out_Of_Bounds{idx, len(dict_spans)}
			}
			append(&resolved, dict_spans[idx])
		}

		if next < len(offsets) {
			return resolved, fail(presence, offsets)
		}
	} else {
		for idx in offsets {
			if int(idx) >= len(dict_spans) {
				return resolved, Mlt_Error_Dict_Index_Out_Of_Bounds{idx, len(dict_spans)}
			}
			append(&resolved, dict_spans[idx])
		}
	}

	return resolved, nil
}

// The text of `span` in `dict_data`, which must be in bounds and valid UTF-8.
//
// Borrowed: a view of `dict_data`.
@(private = "file")
dict_span_str :: proc(dict_data: string, span: Dict_Span) -> (value: string, err: Mlt_Error) {
	start := int(span.start)
	end := int(span.end)
	// A slice of valid UTF-8 is valid itself wherever both ends fall on character boundaries.
	if v, ok := str_get(dict_data, start, end); ok {
		return v, nil
	}
	bytes := transmute([]u8)dict_data
	if start > end || end > len(bytes) {
		len_ := intrinsics.saturating_sub(span.end, span.start)
		return "", Mlt_Error_Buffer_Underflow{len_, max(len(bytes) - start, 0)}
	}
	sub := bytes[start:end]
	if utf8_err, ok := support.utf8_validate(sub); !ok {
		return "", Mlt_Error_Utf8(utf8_err)
	}
	return string(sub), nil
}

// The corpus text `span` covers, or `ok = false` when it is out of bounds or
// splits a character.
//
// Borrowed: a view of the corpus.
@(require_results)
parsed_shared_dict_get :: proc(self: ^Parsed_Shared_Dict, span: Dict_Span) -> (value: string, ok: bool) {
	return str_get(self.data, int(span.start), int(span.end))
}

// The bytes a copy of every child's values takes, a corpus span counted once per feature naming it.
@(private = "file")
parsed_shared_dict_copy_bytes :: proc(self: ^Parsed_Shared_Dict) -> int {
	total := 0
	for &item in self.items {
		for i in 0 ..< parsed_shared_dict_item_feature_count(&item) {
			if v, ok := parsed_shared_dict_item_get(&item, self, i); ok {
				total = saturating_add_bytes(total, len(v))
			}
		}
	}
	return total
}

// Number of features this child spans, present or not.
@(require_results)
parsed_shared_dict_item_feature_count :: proc(self: ^Parsed_Shared_Dict_Item) -> int {
	return len(self.ranges)
}

// Feature `i`'s value, or `ok = false` for a null, past the end, or a span
// the corpus does not hold.
//
// Borrowed: a view of `shared_dict`'s corpus.
@(require_results)
parsed_shared_dict_item_get :: proc(
	self: ^Parsed_Shared_Dict_Item,
	shared_dict: ^Parsed_Shared_Dict,
	i: int,
) -> (
	value: string,
	ok: bool,
) {
	if i < 0 || i >= len(self.ranges) {
		return "", false
	}
	span := decode_shared_dict_range(self.ranges[i]) or_return
	return parsed_shared_dict_get(shared_dict, span)
}

// Plain string data from its lengths and data streams, checking their types.
raw_plain_data_make :: proc(lengths: Raw_Stream, data: Raw_Stream) -> (plain: Raw_Plain_Data, err: Mlt_Error) {
	if l, ok := lengths.meta.stream_type.(Length_Type); !ok || (l != .Var_Binary && l != .Dictionary) {
		return {}, Mlt_Error_Unexpected_Stream_Type2{lengths.meta.stream_type, "StreamType::Length(LengthType::VarBinary | LengthType::Dictionary)", "lengths"}
	}
	// The newline is part of the message.
	if d, ok := data.meta.stream_type.(Dictionary_Type); !ok || (d != .None && d != .Single && d != .Shared) {
		return {}, Mlt_Error_Unexpected_Stream_Type2{data.meta.stream_type, "StreamType::Data(DictionaryType::None | DictionaryType::Single |\nDictionaryType::Shared)", "data"}
	}
	return Raw_Plain_Data{lengths = lengths, data = data}, nil
}

// The data as UTF-8 and the decoded lengths.
//
// `data` is a view of the tile bytes; `lengths` comes from `allocator`, free
// it with `delete`.
raw_plain_data_decode :: proc(
	self: Raw_Plain_Data,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	data: string,
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	bytes: []u8
	bytes, lengths = raw_plain_data_decode_bytes(self, dec, allocator) or_return
	if utf8_err, ok := support.utf8_validate(bytes); !ok {
		delete(lengths)
		return "", nil, Mlt_Error_Utf8(utf8_err)
	}
	return string(bytes), lengths, nil
}

// As `raw_plain_data_decode`, for a blob that is only valid UTF-8 once its caller reassembles it.
//
// `data` is a view of the tile bytes; `lengths` comes from `allocator`, free
// it with `delete`.
raw_plain_data_decode_bytes :: proc(
	self: Raw_Plain_Data,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	data: []u8,
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	lengths = raw_stream_decode_ints(u32, self.lengths, dec, allocator) or_return
	return self.data.data, lengths, nil
}

// FSST data from its four streams, checking their types.
raw_fsst_data_make :: proc(
	symbol_lengths: Raw_Stream,
	symbol_table: Raw_Stream,
	lengths: Raw_Stream,
	corpus: Raw_Stream,
) -> (
	fsst_: Raw_Fsst_Data,
	err: Mlt_Error,
) {
	if l, ok := symbol_lengths.meta.stream_type.(Length_Type); !ok || l != .Symbol {
		return {}, Mlt_Error_Unexpected_Stream_Type2{symbol_lengths.meta.stream_type, "StreamType::Length(LengthType::Symbol)", "symbol_lengths"}
	}
	if d, ok := symbol_table.meta.stream_type.(Dictionary_Type); !ok || d != .Fsst {
		return {}, Mlt_Error_Unexpected_Stream_Type2{symbol_table.meta.stream_type, "StreamType::Data(DictionaryType::Fsst)", "symbol_table"}
	}
	if l, ok := lengths.meta.stream_type.(Length_Type); !ok || l != .Dictionary {
		return {}, Mlt_Error_Unexpected_Stream_Type2{lengths.meta.stream_type, "StreamType::Length(LengthType::Dictionary)", "lengths"}
	}
	if d, ok := corpus.meta.stream_type.(Dictionary_Type); !ok || (d != .Single && d != .Shared) {
		return {}, Mlt_Error_Unexpected_Stream_Type2{corpus.meta.stream_type, "StreamType::Data(DictionaryType::Single | DictionaryType::Shared)", "corpus"}
	}
	return Raw_Fsst_Data {
			symbol_lengths = symbol_lengths,
			symbol_table = symbol_table,
			lengths = lengths,
			corpus = corpus,
		},
		nil
}

// The decompressed corpus and the values' lengths (`decode_fsst`).
//
// Returns memory from `allocator`; free both with `delete`.
raw_fsst_data_decode :: proc(
	self: Raw_Fsst_Data,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	corpus: string,
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	return decode_fsst(self, dec, allocator)
}

// As `raw_fsst_data_decode`, for a corpus that is only valid UTF-8 once its caller reassembles it.
//
// Returns memory from `allocator`; free both with `delete`.
raw_fsst_data_decode_bytes :: proc(
	self: Raw_Fsst_Data,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	corpus: [dynamic]u8,
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	return decode_fsst_bytes(self, dec, allocator)
}

raw_strings_encoding_dictionary :: proc(
	plain_data: Raw_Plain_Data,
	offsets: Raw_Stream,
	dict: Dict_Layout,
) -> (
	encoding: Raw_Strings_Encoding,
	err: Mlt_Error,
) {
	if o, ok := offsets.meta.stream_type.(Offset_Type); !ok || o != .String {
		return {}, Mlt_Error_Unexpected_Stream_Type2{offsets.meta.stream_type, "StreamType::Offset(OffsetType::String)", "offsets"}
	}
	return Raw_Strings_Encoding_Dictionary{plain_data = plain_data, offsets = offsets, dict = dict}, nil
}

raw_strings_encoding_fsst_dictionary :: proc(
	fsst_data: Raw_Fsst_Data,
	offsets: Raw_Stream,
	dict: Dict_Layout,
) -> (
	encoding: Raw_Strings_Encoding,
	err: Mlt_Error,
) {
	if o, ok := offsets.meta.stream_type.(Offset_Type); !ok || o != .String {
		return {}, Mlt_Error_Unexpected_Stream_Type2{offsets.meta.stream_type, "StreamType::Offset(OffsetType::String)", "offsets"}
	}
	return Raw_Strings_Encoding_Fsst_Dictionary{fsst_data = fsst_data, offsets = offsets, dict = dict}, nil
}

// Decode string property from its encoded column.
//
// Takes ownership of `self`, which owns nothing. The values borrow the tile
// bytes, but for an FSST column, whose decompressed corpus the column owns.
// Returns memory from `allocator`; free it with `parsed_strings_destroy`.
raw_strings_decode :: proc(
	self: Raw_Strings,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Strings,
	err: Mlt_Error,
) {
	presence_bits := raw_presence_decode_bits(self.presence, dec, allocator) or_return
	presence, _ := &presence_bits.? // Nil without a presence stream.
	defer if presence != nil {
		bit_slice_destroy(presence)
	}

	switch encoding in self.encoding {
	case Raw_Plain_Data:
		data, lengths := raw_plain_data_decode(encoding, dec, allocator) or_return
		defer delete(lengths)
		return Parsed_Strings {
				name = self.name,
				lengths = to_absolute_lengths(lengths[:], presence, dec, allocator) or_return,
				data = data,
				allocator = allocator,
			},
			nil
	case Raw_Strings_Encoding_Dictionary:
		data, lengths := raw_plain_data_decode_bytes(encoding.plain_data, dec, allocator) or_return
		defer delete(lengths)
		offsets := raw_stream_decode_ints(u32, encoding.offsets, dec, allocator) or_return
		dictionary, dict_lengths, rebuild_err := rebuild_dictionary(encoding.dict, lengths[:], data, dec)
		if rebuild_err != nil {
			delete(offsets)
			return {}, rebuild_err
		}
		return decode_dictionary_strings(self.name, dict_lengths, offsets, presence, dictionary, false, dec, allocator)
	case Raw_Fsst_Data:
		data, dict_lens := raw_fsst_data_decode(encoding, dec, allocator) or_return
		defer delete(dict_lens)
		absolute, absolute_err := to_absolute_lengths(dict_lens[:], presence, dec, allocator)
		if absolute_err != nil {
			delete(data, allocator)
			return {}, absolute_err
		}
		return Parsed_Strings {
				name = self.name,
				lengths = absolute,
				data = data,
				data_owned = true,
				allocator = allocator,
			},
			nil
	case Raw_Strings_Encoding_Fsst_Dictionary:
		data, lengths := raw_fsst_data_decode_bytes(encoding.fsst_data, dec, allocator) or_return
		defer delete(lengths)
		offsets, offsets_err := raw_stream_decode_ints(u32, encoding.offsets, dec, allocator)
		if offsets_err != nil {
			delete(data)
			return {}, offsets_err
		}
		// A plain dictionary is the decompressed corpus itself, so it is kept, not copied.
		dictionary: string
		dict_lengths: []u32
		if encoding.dict == .Plain {
			if utf8_err, ok := support.utf8_validate(data[:]); !ok {
				delete(data)
				delete(offsets)
				return {}, Mlt_Error_From_Utf8(utf8_err)
			}
			dictionary, dict_lengths = string(data[:]), lengths[:]
		} else {
			defer delete(data)
			rebuilt, rebuilt_lengths, rebuild_err := rebuild_dictionary(encoding.dict, lengths[:], data[:], dec)
			if rebuild_err != nil {
				delete(offsets)
				return {}, rebuild_err
			}
			dictionary, dict_lengths = strings.clone(rebuilt, allocator), rebuilt_lengths
		}
		return decode_dictionary_strings(self.name, dict_lengths, offsets, presence, dictionary, true, dec, allocator)
	}
	return
}

// Each feature's end in the values' bytes, from the present values' lengths
// (see `Parsed_Strings.lengths`).
//
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
to_absolute_lengths :: proc(
	lengths: []u32,
	presence: ^Bit_Slice,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	absolute: [dynamic]i32,
	err: Mlt_Error,
) {
	capacity := presence.len if presence != nil else len(lengths)
	absolute = decoder_alloc(i32, dec, capacity, allocator) or_return
	defer if err != nil {
		delete(absolute)
		absolute = nil
	}
	next := 0
	end := i32(0)
	if presence != nil {
		for i in 0 ..< presence.len {
			present, _ := bit_slice_get(presence, i)
			if present {
				if next >= len(lengths) {
					return absolute, Mlt_Error_Presence_Value_Count_Mismatch{presence.len, len(lengths)}
				}
				len_ := lengths[next]
				next += 1
				end = checked_absolute_end(end, len_) or_return
				append(&absolute, end)
			} else {
				append(&absolute, encode_null_end(end))
			}
		}
		if next < len(lengths) {
			return absolute, Mlt_Error_Presence_Value_Count_Mismatch {
				bit_slice_count_ones(presence, presence.len),
				len(lengths),
			}
		}
	} else {
		for len_ in lengths {
			end = checked_absolute_end(end, len_) or_return
			append(&absolute, end)
		}
	}
	return absolute, nil
}

// Turn a dictionary blob into its entries back to back with one length each, whatever its layout.
//
// The one layout, `Plain`, has the blob itself as its entries, so `dec` is
// never charged.
//
// Borrowed: `entries` is a view of `data`, `entry_lengths` of `lengths`.
@(private)
rebuild_dictionary :: proc(
	dict: Dict_Layout,
	lengths: []u32,
	data: []u8,
	dec: ^Decoder,
) -> (
	entries: string,
	entry_lengths: []u32,
	err: Mlt_Error,
) {
	switch dict {
	case .Plain:
		if utf8_err, ok := support.utf8_validate(data); !ok {
			return "", nil, Mlt_Error_Utf8(utf8_err)
		}
		return string(data), lengths, nil
	}
	return "", nil, nil
}

// A dictionary-coded column as its dictionary and one code per value, so that a few entries
// repeated over many values are never copied out.
//
// Takes ownership of `offsets`, and of `dict_data` when `dict_data_owned`, from
// `allocator`; both are freed on failure. Returns memory from `allocator`; free
// it with `parsed_strings_destroy`.
@(private)
decode_dictionary_strings :: proc(
	name: string,
	dict_lengths: []u32,
	offsets: [dynamic]u32,
	presence: ^Bit_Slice,
	dict_data: string,
	dict_data_owned: bool,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Strings,
	err: Mlt_Error,
) {
	codes_taken := false
	defer if !codes_taken {
		delete(offsets)
	}
	defer if err != nil && dict_data_owned {
		delete(dict_data, allocator)
	}

	lengths := decoder_alloc(i32, dec, len(dict_lengths), allocator) or_return
	defer if err != nil {
		delete(lengths)
	}
	end := i32(0)
	for len_ in dict_lengths {
		start := end
		end = checked_absolute_end(end, len_) or_return
		dict_span_str(dict_data, Dict_Span{unsigned_abs_i32(start), unsigned_abs_i32(end)}) or_return
		append(&lengths, end)
	}
	entries := u32(min(len(dict_lengths), int(max(u32))))
	entry :: proc(idx: u32, entries: u32, dict_len: int) -> (u32, Mlt_Error) {
		if idx < entries {
			return idx, nil
		}
		return 0, Mlt_Error_Dict_Index_Out_Of_Bounds{idx, dict_len}
	}
	codes: [dynamic]u32
	if presence != nil {
		fail :: proc(presence: ^Bit_Slice, offsets: []u32) -> Mlt_Error {
			return Mlt_Error_Presence_Value_Count_Mismatch{bit_slice_count_ones(presence, presence.len), len(offsets)}
		}
		codes = decoder_alloc(u32, dec, presence.len, allocator) or_return
		defer if err != nil {
			delete(codes)
		}
		next := 0
		for i in 0 ..< presence.len {
			present, _ := bit_slice_get(presence, i)
			if present {
				if next >= len(offsets) {
					return {}, fail(presence, offsets[:])
				}
				idx := offsets[next]
				next += 1
				append(&codes, entry(idx, entries, len(dict_lengths)) or_return)
			} else {
				append(&codes, PARSED_STRINGS_NULL_CODE)
			}
		}
		if next < len(offsets) {
			return {}, fail(presence, offsets[:])
		}
	} else {
		for idx in offsets {
			entry(idx, entries, len(dict_lengths)) or_return
		}
		codes = offsets
		codes_taken = true
	}
	return Parsed_Strings {
			name = name,
			lengths = lengths,
			data = dict_data,
			data_owned = dict_data_owned,
			codes = codes,
			allocator = allocator,
		},
		nil
}

// The end a null leaves behind: `-end - 1`, so the next value still finds its start.
@(private)
encode_null_end :: proc(end: i32) -> i32 {
	return -end - 1
}

@(private = "file")
decode_end :: proc(end: i32) -> u32 {
	if end >= 0 {
		return u32(end)
	}
	return u32(-i64(end) - 1)
}

// The end after a value of `byte_len` bytes that starts at `current_end`.
@(private)
checked_string_end :: proc(current_end: i32, byte_len: int) -> (end: i32, err: Mlt_Error) {
	len_u32 := try_from_int(u32(byte_len), byte_len >= 0 && byte_len <= int(max(u32))) or_return
	return checked_absolute_end(current_end, len_u32)
}

// `current_end + delta`, or an error when it does not fit an `i32`.
@(private)
checked_absolute_end :: proc(current_end: i32, delta: u32) -> (end: i32, err: Mlt_Error) {
	delta_i32 := try_from_int(i32(delta), delta <= u32(max(i32))) or_return
	sum, overflow := intrinsics.overflow_add(current_end, delta_i32)
	return maybe_or_overflow(sum, !overflow)
}

// Decode a shared-dictionary column into its decoded form.
//
// Takes ownership of `self` (its children array is freed). The corpus
// borrows the tile bytes, but for an FSST dictionary, whose decompressed
// corpus the result owns. Returns memory from `allocator`; free it with
// `parsed_shared_dict_destroy`.
raw_shared_dict_decode :: proc(
	self: Raw_Shared_Dict,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Shared_Dict,
	err: Mlt_Error,
) {
	defer delete(self.children)
	data: string
	data_owned := false
	dict_spans: [dynamic]Dict_Span
	switch encoding in self.encoding {
	case Raw_Plain_Data:
		blob, lengths := raw_plain_data_decode_bytes(encoding, dec, allocator) or_return
		defer delete(lengths)
		entries, entry_lengths := rebuild_dictionary(self.dict, lengths[:], blob, dec) or_return
		dict_spans = shared_dict_spans(entry_lengths, dec, allocator) or_return
		data = entries
	case Raw_Fsst_Data:
		blob, lengths := raw_fsst_data_decode_bytes(encoding, dec, allocator) or_return
		defer delete(lengths)
		defer if err != nil {
			delete(blob)
		}
		// `entries` views the decompressed corpus, which the result keeps.
		entries, entry_lengths := rebuild_dictionary(self.dict, lengths[:], blob[:], dec) or_return
		dict_spans = shared_dict_spans(entry_lengths, dec, allocator) or_return
		data, data_owned = entries, true
	}
	defer delete(dict_spans)

	parsed = Parsed_Shared_Dict {
		prefix     = self.name,
		data       = data,
		data_owned = data_owned,
		items      = make([dynamic]Parsed_Shared_Dict_Item, 0, len(self.children), allocator),
		allocator  = allocator,
	}
	defer if err != nil {
		parsed_shared_dict_destroy(&parsed)
	}
	for child in self.children {
		offsets := raw_stream_decode_ints(u32, child.data, dec, allocator) or_return
		defer delete(offsets)
		presence_bits := raw_presence_decode_bits(child.presence, dec, allocator) or_return
		presence, _ := &presence_bits.?
		defer if presence != nil {
			bit_slice_destroy(presence)
		}
		resolved := resolve_dict_spans(offsets[:], presence, dict_spans[:], dec, allocator) or_return
		defer delete(resolved)
		ranges := make([dynamic]Dict_Range, 0, len(resolved), allocator)
		defer if err != nil {
			delete(ranges)
		}
		for span in resolved {
			range := DICT_RANGE_NULL
			if s, ok := span.?; ok {
				range = encode_shared_dict_range(s.start, s.end) or_return
			}
			append(&ranges, range)
		}
		append(&parsed.items, Parsed_Shared_Dict_Item{suffix = child.name, ranges = ranges})
	}

	// Corpus size is only known after decompression; charge after.
	bytes := maybe_or_overflow(u32(len(parsed.data)), len(parsed.data) <= int(max(u32))) or_return
	for &item in parsed.items {
		size := len(item.ranges) * size_of(Dict_Range)
		n := maybe_or_overflow(u32(size), size <= int(max(u32))) or_return
		sum, overflow := intrinsics.overflow_add(bytes, n)
		bytes = maybe_or_overflow(sum, !overflow) or_return
	}
	decoder_consume(dec, bytes) or_return
	return parsed, nil
}

// The range a span is stored as, or an error when an end does not fit an `i32`.
@(private)
encode_shared_dict_range :: proc(start: u32, end: u32) -> (range: Dict_Range, err: Mlt_Error) {
	start_i32 := try_from_int(i32(start), start <= u32(max(i32))) or_return
	end_i32 := try_from_int(i32(end), end <= u32(max(i32))) or_return
	return Dict_Range{start = start_i32, end = end_i32}, nil
}

// The text between two byte offsets, or `ok = false` unless `start <= end <=
// len(s)` and both fall on character boundaries.
@(private = "file")
str_get :: proc(s: string, start, end: int) -> (value: string, ok: bool) {
	if start < 0 || start > end || end > len(s) {
		return "", false
	}
	if !support.is_char_boundary(s, start) || !support.is_char_boundary(s, end) {
		return "", false
	}
	return s[start:end], true
}

// The magnitude of `x`, also of `min(i32)`.
@(private = "file")
unsigned_abs_i32 :: proc(x: i32) -> u32 {
	return u32(abs(i64(x)))
}

// `total + size`, saturating.
@(private = "file")
saturating_add_bytes :: proc(total, size: int) -> int {
	sum, overflow := intrinsics.overflow_add(total, size)
	return max(int) if overflow else sum
}
