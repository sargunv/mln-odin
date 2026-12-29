package mln_third_party_mlt_core

// String columns: staging them (`Staged_Strings`) and writing them as the
// plain, dictionary or FSST layouts of the v1 wire.

import "base:intrinsics"
import "core:strings"
import fsst "mln:third_party/fsst"

// Minimum total raw byte size of a column before attempting FSST compression.
@(private = "file")
FSST_OVERHEAD_THRESHOLD :: 2_048
// Maximum number of strings sampled for the FSST viability probe.
@(private = "file")
FSST_SAMPLE_STRINGS :: 256

// Train an FSST compressor and return it when compression is likely to save space.
//
// Returns nil when the column is empty, too small for FSST overhead to pay off,
// or when trial compression shows no benefit.
//
// Training always uses all values so the symbol table sees the full distribution.
// The viability probe (trial compression) is limited to `FSST_SAMPLE_STRINGS` to
// bound cost.
//
// Returns memory from `allocator`; free it with `fsst.compressor_destroy`.
@(private, require_results)
fsst_try_train :: proc(strings_: []string, allocator := context.allocator) -> Maybe(fsst.Compressor) {
	if len(strings_) == 0 {
		return nil
	}
	total_plain_size := 0
	for s in strings_ {
		total_plain_size += len(s)
	}
	if total_plain_size < FSST_OVERHEAD_THRESHOLD {
		return nil
	}
	byte_slices := make([][]u8, len(strings_), context.temp_allocator)
	for s, i in strings_ {
		byte_slices[i] = transmute([]u8)s
	}
	compressor := fsst.compressor_train(byte_slices, allocator)
	symbols := fsst.compressor_symbol_table(&compressor)
	symbol_lengths := fsst.compressor_symbol_lengths(&compressor)
	symbol_overhead := 0
	for l in symbol_lengths[:min(len(symbols), len(symbol_lengths))] {
		symbol_overhead += int(l)
	}
	sample := strings_[:min(len(strings_), FSST_SAMPLE_STRINGS)]
	plain_size := 0
	for s in sample {
		plain_size += len(s)
	}
	compressed_size := 0
	for s in sample {
		compressed := fsst.compressor_compress(&compressor, transmute([]u8)s, context.temp_allocator)
		compressed_size += len(compressed)
	}
	if symbol_overhead + compressed_size < plain_size {
		return compressor
	}
	fsst.compressor_destroy(&compressor)
	return nil
}

// FSST compressor for a column corpus, trained and cached under `key` on first use.
// Returns nil if FSST is disabled (`allow_fsst`) or not worthwhile for `corpus`.
// The single gate for FSST in the auto path; explicit encodings bypass it.
//
// The compressor is the encoder's: valid until the next call adds to its
// cache or the encoder is destroyed.
@(private)
encoder_fsst_compressor :: proc(self: ^Encoder, key: string, corpus: []string) -> ^fsst.Compressor {
	if !self.cfg.allow_fsst {
		return nil
	}
	if key not_in self.fsst_cache {
		self.fsst_cache[strings.clone(key, self.allocator)] = fsst_try_train(corpus, self.allocator)
	}
	entry := &self.fsst_cache[key]
	compressor, _ := &entry.?
	return compressor
}

// The captures of the string column's encoding candidates.
@(private = "file")
Str_Col_Env :: struct {
	non_null:       []string,
	unique:         []string,
	offset_indices: []u32,
	presence:       ^Staged_Strings,
	name:           string,
	codecs:         ^Codecs,
	raw:            ^Fsst_Raw_Data,
}

// Encode a string column, following the same explicit-or-auto pattern as numeric columns.
//
// If `encoder_override_str_enc` returns a value, only that type is encoded.
// Otherwise Plain, Dict, and (when viable) FSST variants are competed via the
// alternatives machinery.
//
// `presence` is nil for a column without nulls.
@(private)
codecs_write_str_col :: proc(
	self: ^Codecs,
	v: ^Staged_Strings,
	presence: ^Staged_Strings,
	enc: ^Encoder,
) -> Mlt_Error {
	non_null := staged_strings_dense_values(v)
	defer delete(non_null, context.allocator)
	name := v.name
	if str_enc, ok := encoder_override_str_enc(enc, name); ok {
		switch str_enc {
		case .Plain:
			return write_str_plain(non_null, presence, name, enc, self)
		case .Dict, .Front_Dict:
			return write_str_dict(non_null, presence, name, enc, self)
		case .Fsst:
			return write_str_fsst(non_null, presence, name, enc, self)
		case .Fsst_Dict, .Fsst_Front_Dict:
			return write_str_fsst_dict(non_null, presence, name, enc, self)
		}
		return nil
	}
	// Dedup once; reused by Dict and FSST+Dict alternatives.
	unique, offset_indices := dedup_strings(non_null) or_return
	defer delete(unique)
	defer delete(offset_indices)

	// nil disables FSST, so only Plain and Dict compete.
	compressor := encoder_fsst_compressor(enc, name, unique[:])

	// Compute before the competition writes to `enc`; `Fsst_Raw_Data` is owned, so it outlives the cache entry.
	plain_fsst, dict_fsst: Maybe(Fsst_Raw_Data)
	if compressor != nil {
		plain_fsst = compress_fsst_with(non_null, compressor)
		dict_fsst = compress_fsst_with(unique[:], compressor)
	}
	defer {
		if raw, ok := &plain_fsst.?; ok {
			fsst_raw_data_destroy(raw)
		}
		if raw, ok := &dict_fsst.?; ok {
			fsst_raw_data_destroy(raw)
		}
	}

	env := Str_Col_Env {
		non_null       = non_null,
		unique         = unique[:],
		offset_indices = offset_indices[:],
		presence       = presence,
		name           = name,
		codecs         = self,
	}
	alt := encoder_try_alternatives(enc)
	alt_session_with(&alt, proc(enc: ^Encoder, e: ^Str_Col_Env) -> Mlt_Error {
			return write_str_plain(e.non_null, e.presence, e.name, enc, e.codecs)
		}, &env) or_return
	alt_session_with(&alt, proc(enc: ^Encoder, e: ^Str_Col_Env) -> Mlt_Error {
			return write_str_dict_raw(e.unique, e.offset_indices, e.presence, e.name, enc, e.codecs)
		}, &env) or_return

	if raw, ok := &plain_fsst.?; ok {
		env.raw = raw
		alt_session_with(&alt, proc(enc: ^Encoder, e: ^Str_Col_Env) -> Mlt_Error {
				return write_str_fsst_raw(e.raw, len(e.non_null), e.presence, e.name, enc, e.codecs)
			}, &env) or_return
	}
	if raw, ok := &dict_fsst.?; ok {
		env.raw = raw
		alt_session_with(&alt, proc(enc: ^Encoder, e: ^Str_Col_Env) -> Mlt_Error {
				return write_str_fsst_dict_raw(e.raw, e.offset_indices, e.presence, e.name, enc, e.codecs)
			}, &env) or_return
	}
	return nil
}

// Encode with plain (`Var_Binary` lengths) layout.
//
// Stream count varint is written first, then presence, then the lengths stream
// (via `codecs_write_int_stream` which handles the explicit/auto dispatch internally),
// then the raw string bytes as a plain unencoded data stream.
@(private = "file")
write_str_plain :: proc(
	non_null: []string,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	lengths := strings_to_lengths(non_null) or_return
	defer delete(lengths)
	dynamic_write_varint(&enc.data, u32(2) + (1 if presence != nil else 0))
	write_presence_stream(presence, enc, codecs) or_return
	ctx := stream_ctx_prop(Length_Type.Var_Binary, name)
	codecs_write_int_stream(codecs, lengths[:], &ctx, enc) or_return
	return write_raw_str_data(non_null, .None, enc)
}

// Encode with dictionary (deduped corpus + offset indices) layout.
@(private = "file")
write_str_dict :: proc(
	non_null: []string,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	unique, offset_indices := dedup_strings(non_null) or_return
	defer delete(unique)
	defer delete(offset_indices)
	return write_str_dict_raw(unique[:], offset_indices[:], presence, name, enc, codecs)
}

// Write pre-deduped dictionary data.
@(private = "file")
write_str_dict_raw :: proc(
	unique: []string,
	offset_indices: []u32,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	lengths := strings_to_lengths(unique) or_return
	defer delete(lengths)
	dynamic_write_varint(&enc.data, u32(3) + (1 if presence != nil else 0))
	write_presence_stream(presence, enc, codecs) or_return
	ctx := stream_ctx_prop(Length_Type.Dictionary, name)
	codecs_write_int_stream(codecs, lengths[:], &ctx, enc) or_return
	ctx = stream_ctx_prop(Offset_Type.String, name)
	codecs_write_int_stream(codecs, offset_indices, &ctx, enc) or_return
	return write_raw_str_data(unique, .Single, enc)
}

// Encode with FSST compression, training a fresh compressor.
//
// Used by the explicit-encoder path.
@(private = "file")
write_str_fsst :: proc(
	non_null: []string,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	raw := compress_fsst(non_null)
	defer fsst_raw_data_destroy(&raw)
	return write_str_fsst_raw(&raw, len(non_null), presence, name, enc, codecs)
}

// Shared FSST write logic.
@(private = "file")
write_str_fsst_raw :: proc(
	raw: ^Fsst_Raw_Data,
	count: int,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	n := try_from_int(u32(count), count >= 0 && count <= int(max(u32))) or_return
	offsets := make([dynamic]u32, 0, int(n))
	defer delete(offsets)
	for i in 0 ..< n {
		append(&offsets, i)
	}
	dynamic_write_varint(&enc.data, u32(5) + (1 if presence != nil else 0))
	write_presence_stream(presence, enc, codecs) or_return
	write_fsst_data(raw, .Single, name, enc, codecs) or_return
	ctx := stream_ctx_prop(Offset_Type.String, name)
	return codecs_write_int_stream(codecs, offsets[:], &ctx, enc)
}

// Encode with FSST + dictionary layout, training a fresh compressor.
//
// Used by the explicit-encoder path.
@(private = "file")
write_str_fsst_dict :: proc(
	non_null: []string,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	unique, offset_indices := dedup_strings(non_null) or_return
	defer delete(unique)
	defer delete(offset_indices)
	raw := compress_fsst(unique[:])
	defer fsst_raw_data_destroy(&raw)
	return write_str_fsst_dict_raw(&raw, offset_indices[:], presence, name, enc, codecs)
}

// Shared FSST+dict write logic.
@(private = "file")
write_str_fsst_dict_raw :: proc(
	raw: ^Fsst_Raw_Data,
	offset_indices: []u32,
	presence: ^Staged_Strings,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	dynamic_write_varint(&enc.data, u32(5) + (1 if presence != nil else 0))
	write_presence_stream(presence, enc, codecs) or_return
	write_fsst_data(raw, .Single, name, enc, codecs) or_return
	ctx := stream_ctx_prop(Offset_Type.String, name)
	return codecs_write_int_stream(codecs, offset_indices, &ctx, enc)
}

@(private = "file")
write_presence_stream :: proc(presence: ^Staged_Strings, enc: ^Encoder, codecs: ^Codecs) -> Mlt_Error {
	if presence == nil {
		return nil
	}
	bools := make([dynamic]bool, 0, len(presence.lengths))
	defer delete(bools)
	it := staged_strings_presence_bools(presence)
	for b in staged_strings_presence_bools_next(&it) {
		append(&bools, b)
	}
	return codecs_write_presence_stream(codecs, bools[:], enc)
}

// Write 4 FSST sub-streams directly to `enc.data`.
//
// The two integer sub-streams (`symbol_lengths`, `value_lengths`) use `codecs_write_int_stream`
// so explicit encoder overrides are honored and all candidates are competed automatically.
// The two raw-byte sub-streams (`symbol_table`, `corpus`) are written without integer encoding.
//
// Stream order: `symbol_lengths`, `symbol_table`, `value_lengths`, `corpus`.
write_fsst_data :: proc(
	raw: ^Fsst_Raw_Data,
	dict_type: Dictionary_Type,
	name: string,
	enc: ^Encoder,
	codecs: ^Codecs,
) -> Mlt_Error {
	ctx := stream_ctx_prop(Length_Type.Symbol, name)
	codecs_write_int_stream(codecs, raw.blob.symbol_lengths[:], &ctx, enc) or_return
	meta := stream_meta_make_none(Dictionary_Type.Fsst, .Int, len(raw.blob.symbol_lengths)) or_return
	write_stream_payload(enc, meta, false, raw.blob.symbol_bytes[:]) or_return
	ctx = stream_ctx_prop(Length_Type.Dictionary, name)
	codecs_write_int_stream(codecs, raw.value_lengths[:], &ctx, enc) or_return
	meta = stream_meta_make_none(dict_type, .Int, len(raw.value_lengths)) or_return
	return write_stream_payload(enc, meta, false, raw.blob.corpus[:])
}

// Write raw string bytes as an unencoded data stream directly to `enc.data`.
write_raw_str_data :: proc(strings_: []string, dict_type: Dictionary_Type, enc: ^Encoder) -> Mlt_Error {
	total_len := 0
	for s in strings_ {
		total_len += len(s)
	}
	meta := stream_meta_make_none(dict_type, .Int, len(strings_)) or_return
	byte_length := try_from_int(u32(total_len), total_len <= int(max(u32))) or_return
	write_stream_meta(&meta, &enc.data, false, byte_length) or_return
	data := &enc.data
	reserve(data, len(data) + total_len)
	for s in strings_ {
		append(data, s)
	}
	return nil
}

// Stages a string column where every row has a value (no nulls).
//
// `name` is the column key (e.g. shared-dict suffix or top-level property name).
//
// Copies `name` and the values, and returns an error for more than `max(i32)`
// bytes of them. Returns memory from `allocator`; free it with
// `staged_strings_destroy`.
@(require_results)
staged_strings_from_strings :: proc(
	name: string,
	values: []string,
	allocator := context.allocator,
) -> (
	staged: Staged_Strings,
	err: Mlt_Error,
) {
	lengths := make([dynamic]i32, 0, len(values), allocator)
	data := strings.builder_make(allocator)
	defer if err != nil {
		delete(lengths)
		strings.builder_destroy(&data)
	}
	end: i32
	for value in values {
		end = checked_string_end(end, len(value)) or_return
		append(&lengths, end)
		strings.write_string(&data, value)
	}
	return Staged_Strings{name = strings.clone(name, allocator), lengths = lengths, data = strings.to_string(data)},
		nil
}

// Stages a string column with optional values (nulls encoded in the length stream).
//
// `name` is the column key (e.g. shared-dict suffix or top-level property name).
//
// Copies `name` and the values, and returns an error for more than `max(i32)`
// bytes of them. Returns memory from `allocator`; free it with
// `staged_strings_destroy`.
@(require_results)
staged_strings_from_optional :: proc(
	name: string,
	values: []Maybe(string),
	allocator := context.allocator,
) -> (
	staged: Staged_Strings,
	err: Mlt_Error,
) {
	lengths := make([dynamic]i32, 0, len(values), allocator)
	data := strings.builder_make(allocator)
	defer if err != nil {
		delete(lengths)
		strings.builder_destroy(&data)
	}
	end: i32
	for opt_value in values {
		value, ok := opt_value.?
		if !ok {
			append(&lengths, -end - 1)
			continue
		}
		end = checked_string_end(end, len(value)) or_return
		append(&lengths, end)
		strings.write_string(&data, value)
	}
	return Staged_Strings{name = strings.clone(name, allocator), lengths = lengths, data = strings.to_string(data)},
		nil
}

// The end after a value of `byte_len` bytes that starts at `current_end`, or an
// error when it does not fit an `i32`.
@(private = "file")
checked_string_end :: proc(current_end: i32, byte_len: int) -> (end: i32, err: Mlt_Error) {
	len_i32 := try_from_int(i32(byte_len), byte_len <= int(max(i32))) or_return
	sum, overflow := intrinsics.overflow_add(current_end, len_i32)
	return maybe_or_overflow(sum, !overflow)
}

// Whether each feature has a value. Borrows the column.
Staged_Strings_Presence_Bools_Iter :: struct {
	lengths: []i32,
	index:   int,
}

@(require_results)
staged_strings_presence_bools :: proc(self: ^Staged_Strings) -> Staged_Strings_Presence_Bools_Iter {
	return Staged_Strings_Presence_Bools_Iter{lengths = self.lengths[:]}
}

staged_strings_presence_bools_next :: proc(it: ^Staged_Strings_Presence_Bools_Iter) -> (present: bool, ok: bool) {
	if it.index >= len(it.lengths) {
		return false, false
	}
	end := it.lengths[it.index]
	it.index += 1
	return end >= 0, true
}

// The values of the features that have one, in order. The strings borrow
// the column; the slice is from `allocator`, free it with
// `delete(list, allocator)`.
@(require_results)
staged_strings_dense_values :: proc(self: ^Staged_Strings, allocator := context.allocator) -> []string {
	count := 0
	for end in self.lengths {
		if end >= 0 {
			count += 1
		}
	}
	values := make([dynamic]string, 0, count, allocator)
	start := u32(0)
	for end in self.lengths {
		if end >= 0 {
			append(&values, self.data[start:end])
			start = u32(end)
		} else {
			start = u32(~end)
		}
	}
	return values[:]
}
