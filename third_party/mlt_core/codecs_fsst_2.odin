package mln_third_party_mlt_core

import fsst "mln:third_party/fsst"

// An FSST symbol table and the corpus it compresses.
//
// Free with `fsst_blob_destroy`.
@(private)
Fsst_Blob :: struct {
	// Per-symbol byte lengths (`Length(Symbol)` stream).
	symbol_lengths: [dynamic]u32, // Owned.
	// Concatenated raw symbol bytes (`Data(Fsst)` stream).
	symbol_bytes:   [dynamic]u8, // Owned.
	// FSST-compressed corpus bytes (`Data(dict_type)` stream).
	corpus:         [dynamic]u8, // Owned.
}

// Frees the three buffers.
@(private)
fsst_blob_destroy :: proc(self: ^Fsst_Blob) {
	delete(self.symbol_lengths)
	delete(self.symbol_bytes)
	delete(self.corpus)
	self^ = {}
}

// What FSST compression gives, before any encoding.
//
// Pass to the string encoder's `write_fsst_data` helper to write these
// streams directly to an `Encoder`.
//
// Free with `fsst_raw_data_destroy`.
@(private)
Fsst_Raw_Data :: struct {
	// symbol table and the compressed corpus.
	blob:          Fsst_Blob, // Owned.
	// Per-value byte lengths of the compressed corpus (to be written as `Length(Dictionary)` stream).
	value_lengths: [dynamic]u32, // Owned.
}

// Frees the blob and the lengths.
@(private)
fsst_raw_data_destroy :: proc(self: ^Fsst_Raw_Data) {
	fsst_blob_destroy(&self.blob)
	delete(self.value_lengths)
	self^ = {}
}

// A compressor's symbol table as the two streams that carry it: per-symbol lengths and their bytes.
//
// Returns memory from `allocator`; free both with `delete`.
@(private = "file")
symbol_table_parts :: proc(
	compressor: ^fsst.Compressor,
	allocator := context.allocator,
) -> (
	symbol_lengths: [dynamic]u32,
	symbol_bytes: [dynamic]u8,
) {
	symbols := fsst.compressor_symbol_table(compressor)
	symbol_bytes = make([dynamic]u8, allocator)
	for sym in symbols {
		bytes := transmute([8]u8)u64le(u64(sym))
		append(&symbol_bytes, ..bytes[:fsst.symbol_len(sym)])
	}
	lengths := fsst.compressor_symbol_lengths(compressor)
	symbol_lengths = make([dynamic]u32, 0, len(symbols), allocator)
	for l in lengths[:min(len(symbols), len(lengths))] {
		append(&symbol_lengths, u32(l))
	}
	return symbol_lengths, symbol_bytes
}

// Shared FSST compression kernel: train a compressor on `values` and compress the corpus.
//
// The caller writes the four buffers with the integer encoders it chooses.
//
// Stream order when written:
// 1. Symbol lengths (`Length(Symbol)`)
// 2. Symbol table data (`Data(Fsst)`)
// 3. Value lengths (`Length(Dictionary)`)
// 4. Compressed corpus (`Data(dict_type)` - supplied by the caller at write time)
//
// Java's compressor may give other bytes for the same text; each decodes the
// other's.
//
// Returns memory from `allocator`; free with `fsst_raw_data_destroy`.
@(private)
compress_fsst :: proc(values: []string, allocator := context.allocator) -> Fsst_Raw_Data {
	byte_slices := make([][]u8, len(values), allocator)
	defer delete(byte_slices, allocator)
	for s, i in values {
		byte_slices[i] = transmute([]u8)s
	}
	compressor := fsst.compressor_train(byte_slices, allocator)
	defer fsst.compressor_destroy(&compressor)
	return compress_fsst_with(values, &compressor, allocator)
}

// Like `compress_fsst` but reuses an already-trained `fsst.Compressor`.
//
// Returns memory from `allocator`; free with `fsst_raw_data_destroy`.
@(private)
compress_fsst_with :: proc(
	values: []string,
	compressor: ^fsst.Compressor,
	allocator := context.allocator,
) -> Fsst_Raw_Data {
	symbol_lengths, symbol_bytes := symbol_table_parts(compressor, allocator)

	value_lengths := make([dynamic]u32, 0, len(values), allocator)
	for s in values {
		append(&value_lengths, u32(min(len(s), int(max(u32)))))
	}

	// Compress all strings as one concatenated buffer.
	// This allows FSST symbol matches across string boundaries.
	// For example: `"sdfAAAA" + "AAAAyxc"` may now compress more `A`s.
	// The decoder decompresses the full corpus and splits by original (uncompressed) value lengths.
	concatenated := make([dynamic]u8, allocator)
	defer delete(concatenated)
	for s in values {
		append(&concatenated, s)
	}
	corpus := fsst.compressor_compress(compressor, concatenated[:], allocator)

	return Fsst_Raw_Data {
		blob = Fsst_Blob{symbol_lengths = symbol_lengths, symbol_bytes = symbol_bytes, corpus = corpus},
		value_lengths = value_lengths,
	}
}
