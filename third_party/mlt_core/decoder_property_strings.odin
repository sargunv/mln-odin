package mln_third_party_mlt_core

import "base:intrinsics"
import "core:strings"

import "mln:support"

// The code of a null value in `parsed_strings_dictionary`.
PARSED_STRINGS_NULL_CODE :: u32(max(u32))

// A column storing each value, one length per present feature.
//
// Takes ownership of `presence`, and of `corpus` when `corpus_owned`, from
// `allocator`; both are freed on failure. Returns memory from `allocator`; free
// it with `parsed_strings_destroy`.
@(private)
parsed_strings_plain :: proc(
	name: string,
	corpus: string,
	corpus_owned: bool,
	lengths: []u32,
	presence: Maybe(Bit_Slice),
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Strings,
	err: Mlt_Error,
) {
	presence := presence
	bits, _ := &presence.? // Nil when every feature has a value.
	defer if err != nil && bits != nil {
		bit_slice_destroy(bits)
	}
	table := string_table_decode(corpus, corpus_owned, lengths, bits, dec, allocator) or_return
	return Parsed_Strings{name = name, table = table, rows = String_Rows_Each{presence}}, nil
}

// A dictionary-coded column, so that a few entries repeated over many values are never copied out.
//
// Takes ownership of `codes`, and of `dictionary` when `dictionary_owned`, from
// `allocator`; both are freed on failure. Returns memory from `allocator`; free
// it with `parsed_strings_destroy`.
@(private)
parsed_strings_coded :: proc(
	name: string,
	dictionary: string,
	dictionary_owned: bool,
	lengths: []u32,
	codes: [dynamic]u32,
	presence: ^Bit_Slice,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Strings,
	err: Mlt_Error,
) {
	table, table_err := string_table_decode(dictionary, dictionary_owned, lengths, nil, dec, allocator)
	if table_err != nil {
		delete(codes)
		return {}, table_err
	}
	rows, rows_err := string_table_row_codes(&table, codes, presence, dec, allocator)
	if rows_err != nil {
		string_table_destroy(&table)
		return {}, rows_err
	}
	return Parsed_Strings{name = name, table = table, rows = String_Rows_Coded(rows)}, nil
}

@(require_results)
parsed_strings_feature_count :: proc(self: ^Parsed_Strings) -> int {
	switch &rows in self.rows {
	case String_Rows_Each:
		return string_table_len(&self.table)
	case String_Rows_Coded:
		return len(rows)
	}
	return 0
}

// Whether each feature has a value.
//
// Returns memory from `allocator`; free it with `delete(list, allocator)`.
@(require_results)
parsed_strings_presence_bools :: proc(self: ^Parsed_Strings, allocator := context.allocator) -> []bool {
	out := make([]bool, parsed_strings_feature_count(self), allocator)
	switch &rows in self.rows {
	case String_Rows_Each:
		presence, sparse := &rows.presence.?
		for &present, i in out {
			present = !sparse || (bit_slice_get(presence, i) or_else false)
		}
	case String_Rows_Coded:
		for code, i in rows {
			out[i] = code != PARSED_STRINGS_NULL_CODE
		}
	}
	return out
}

// The value of feature `idx`, or `ok = false` for a null or past the end.
//
// Borrowed: valid until the column is destroyed (and, for a column that
// borrows the tile, until the tile bytes are freed).
@(require_results)
parsed_strings_get :: proc(self: ^Parsed_Strings, idx: u32) -> (value: string, ok: bool) {
	idx := int(idx)
	switch &rows in self.rows {
	case String_Rows_Each:
		if presence, sparse := &rows.presence.?; sparse {
			if !(bit_slice_get(presence, idx) or_else false) {
				return "", false
			}
		}
		return string_table_get(&self.table, idx)
	case String_Rows_Coded:
		if idx >= len(rows) || rows[idx] == PARSED_STRINGS_NULL_CODE {
			return "", false
		}
		return string_table_get(&self.table, int(rows[idx]))
	}
	return "", false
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
	rows, coded := &self.rows.(String_Rows_Coded)
	if !coded {
		return {}, nil, false
	}
	return Parsed_Strings_Dictionary_Iter{table = &self.table}, rows[:], true
}

// The entries of a dictionary-coded column (`parsed_strings_dictionary`), in
// code order. Borrowed: valid while its column is unchanged.
Parsed_Strings_Dictionary_Iter :: struct {
	table: ^String_Table,
	// The next entry to yield.
	index: int,
}

// The next entry, or `ok = false` at the end.
parsed_strings_dictionary_next :: proc(it: ^Parsed_Strings_Dictionary_Iter) -> (entry: string, ok: bool) {
	entry = string_table_get(it.table, it.index) or_return
	it.index += 1
	return entry, true
}

// How many entries are left.
@(require_results)
parsed_strings_dictionary_len :: proc(it: ^Parsed_Strings_Dictionary_Iter) -> int {
	return string_table_len(it.table) - it.index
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

// The strings every child names its values in, back to back.
//
// Borrowed: valid until the column is destroyed (and, for a column that
// borrows the tile, until the tile bytes are freed).
@(require_results)
parsed_shared_dict_corpus :: proc(self: ^Parsed_Shared_Dict) -> string {
	return self.table.corpus
}

// The bytes a copy of every child's values takes, an entry counted once per feature naming it.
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
	return len(self.codes)
}

// Feature `i`'s value, or `ok = false` for a null or past the end.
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
	if i < 0 || i >= len(self.codes) || self.codes[i] == PARSED_STRINGS_NULL_CODE {
		return "", false
	}
	return string_table_get(&shared_dict.table, int(self.codes[i]))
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

// The data and the decoded lengths. The caller checks that the data is UTF-8,
// once it has reassembled the entries.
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
// bytes, but for an FSST or front-coded column, whose rebuilt corpus the column owns.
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
	case Raw_Strings_Encoding_Plain:
		data, lengths := raw_plain_data_decode_bytes(encoding.plain_data, dec, allocator) or_return
		defer delete(lengths)
		corpus, owned := rebuild_dictionary(encoding.blob, data, false, &lengths, dec, allocator) or_return
		// The column keeps the presence bits.
		bits := presence_bits
		presence = nil
		return parsed_strings_plain(self.name, corpus, owned, lengths[:], bits, dec, allocator)
	case Raw_Strings_Encoding_Dictionary:
		data, lengths := raw_plain_data_decode_bytes(encoding.plain_data, dec, allocator) or_return
		defer delete(lengths)
		offsets := raw_stream_decode_ints(u32, encoding.offsets, dec, allocator) or_return
		dictionary, owned, rebuild_err := rebuild_dictionary(encoding.dict, data, false, &lengths, dec, allocator)
		if rebuild_err != nil {
			delete(offsets)
			return {}, rebuild_err
		}
		return parsed_strings_coded(self.name, dictionary, owned, lengths[:], offsets, presence, dec, allocator)
	case Raw_Fsst_Data:
		data, lengths := raw_fsst_data_decode(encoding, dec, allocator) or_return
		defer delete(lengths)
		// The column keeps the presence bits.
		bits := presence_bits
		presence = nil
		return parsed_strings_plain(self.name, data, true, lengths[:], bits, dec, allocator)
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
		if encoding.dict == .Plain {
			if utf8_err, ok := support.utf8_validate(data[:]); !ok {
				delete(data)
				delete(offsets)
				return {}, Mlt_Error_From_Utf8(utf8_err)
			}
			dictionary = string(data[:])
		} else {
			rebuilt, _, rebuild_err := rebuild_dictionary(encoding.dict, data[:], true, &lengths, dec, allocator)
			if rebuild_err != nil {
				delete(offsets)
				return {}, rebuild_err
			}
			dictionary = rebuilt
		}
		return parsed_strings_coded(self.name, dictionary, true, lengths[:], offsets, presence, dec, allocator)
	}
	return
}

// Turn a dictionary blob into its entries back to back with one length each, whatever its layout.
//
// A `.Plain` blob is its entries, so they are `data` itself, and `lengths` stays as it is.
// A `.Front_Coded` one holds only suffixes, which are not valid UTF-8 on their own: its entries
// are built, charged to `dec`, and `lengths` is replaced with theirs.
//
// Takes ownership of `data` when `data_owned`, from `allocator`; it is freed on failure.
// Returns memory from `allocator` when `entries_owned`; otherwise `entries` borrows `data`.
@(private)
rebuild_dictionary :: proc(
	dict: Dict_Layout,
	data: []u8,
	data_owned: bool,
	lengths: ^[dynamic]u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	entries: string,
	entries_owned: bool,
	err: Mlt_Error,
) {
	defer if data_owned && (err != nil || dict != .Plain) {
		delete(data, allocator)
	}
	switch dict {
	case .Plain:
		if utf8_err, ok := support.utf8_validate(data); !ok {
			return "", false, Mlt_Error_Utf8(utf8_err)
		}
		return string(data), data_owned, nil
	case .Front_Coded:
		corpus, entry_lengths := front_decode(lengths[:], data, dec, allocator) or_return
		delete(lengths^)
		lengths^ = entry_lengths
		return string(corpus[:]), true, nil
	}
	return "", false, nil
}

// Decode a shared-dictionary column into its decoded form.
//
// Takes ownership of `self` (its children array is freed). The corpus
// borrows the tile bytes, but for an FSST or front-coded dictionary, whose
// rebuilt corpus the result owns. Returns memory from `allocator`; free it with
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
	table: String_Table
	switch encoding in self.encoding {
	case Raw_Plain_Data:
		blob, lengths := raw_plain_data_decode_bytes(encoding, dec, allocator) or_return
		defer delete(lengths)
		entries, owned := rebuild_dictionary(self.dict, blob, false, &lengths, dec, allocator) or_return
		table = string_table_decode(entries, owned, lengths[:], nil, dec, allocator) or_return
	case Raw_Fsst_Data:
		blob, lengths := raw_fsst_data_decode_bytes(encoding, dec, allocator) or_return
		defer delete(lengths)
		entries, _ := rebuild_dictionary(self.dict, blob[:], true, &lengths, dec, allocator) or_return
		table = string_table_decode(entries, true, lengths[:], nil, dec, allocator) or_return
	}

	parsed = Parsed_Shared_Dict {
		prefix = self.name,
		table  = table,
		items  = make([dynamic]Parsed_Shared_Dict_Item, 0, len(self.children), allocator),
	}
	defer if err != nil {
		parsed_shared_dict_destroy(&parsed)
	}
	for child in self.children {
		offsets := raw_stream_decode_ints(u32, child.data, dec, allocator) or_return
		presence_bits, presence_err := raw_presence_decode_bits(child.presence, dec, allocator)
		if presence_err != nil {
			delete(offsets)
			return parsed, presence_err
		}
		presence, _ := &presence_bits.?
		defer if presence != nil {
			bit_slice_destroy(presence)
		}
		codes := string_table_row_codes(&parsed.table, offsets, presence, dec, allocator) or_return
		append(&parsed.items, Parsed_Shared_Dict_Item{suffix = child.name, codes = codes})
	}

	// Corpus size is only known after decompression; charge after.
	bytes := maybe_or_overflow(u32(len(table.corpus)), len(table.corpus) <= int(max(u32))) or_return
	for &item in parsed.items {
		size := len(item.codes) * size_of(u32)
		n := maybe_or_overflow(u32(size), size <= int(max(u32))) or_return
		sum, overflow := intrinsics.overflow_add(bytes, n)
		bytes = maybe_or_overflow(sum, !overflow) or_return
	}
	decoder_consume(dec, bytes) or_return
	return parsed, nil
}

// `total + size`, saturating.
@(private = "file")
saturating_add_bytes :: proc(total, size: int) -> int {
	sum, overflow := intrinsics.overflow_add(total, size)
	return max(int) if overflow else sum
}
