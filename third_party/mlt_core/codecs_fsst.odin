package mln_third_party_mlt_core

import "mln:support"

// Decoding. The compressor is in codecs_fsst_2.odin.

// The corpus byte announcing that the next byte is a literal.
@(private = "file")
ESCAPE_MARKER :: u8(0xFF)

// Decode an FSST-compressed byte sequence into the original bytes and value lengths,
// charging `dec` for the output.
//
// Takes a `Raw_Fsst_Data` which provides the 4 streams needed for FSST decoding:
// - `symbol_lengths`: per-symbol byte lengths (decoded as u32 values)
// - `symbol_table`: concatenated raw symbol bytes (read as raw bytes)
// - `lengths`: original string byte lengths (decoded as u32 values)
// - `corpus`: the FSST-encoded payload (read as raw bytes)
//
// The encoding uses two special cases:
// - Byte `0xFF` (255): the next byte is a literal - output it verbatim.
// - Any other byte `idx < len(symbol_lengths)`: expand the symbol at that index.
//
// Returns the decompressed text and the values' lengths, both from `allocator`;
// free them with `delete`.
decode_fsst :: proc(
	raw: Raw_Fsst_Data,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	corpus: string,
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	bytes: [dynamic]u8
	bytes, lengths = decode_fsst_bytes(raw, dec, allocator) or_return
	if utf8_err, ok := support.utf8_validate(bytes[:]); !ok {
		delete(bytes)
		delete(lengths)
		return "", nil, Mlt_Error_From_Utf8(utf8_err)
	}
	return string(bytes[:]), lengths, nil
}

// As `decode_fsst`, for a corpus that is only valid UTF-8 once its caller reassembles it.
//
// Returns memory from `allocator`; free both with `delete`.
decode_fsst_bytes :: proc(
	raw: Raw_Fsst_Data,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	corpus: [dynamic]u8,
	lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	sym_lens := raw_stream_decode_ints(u32, raw.symbol_lengths, dec, allocator) or_return
	defer delete(sym_lens)
	table := symbol_table_make(sym_lens[:], raw.symbol_table.data) or_return
	output := symbol_table_expand(&table, raw.corpus.data, allocator) or_return
	defer if err != nil {
		delete(output)
	}

	decoder_consume_items(u8, dec, len(output)) or_return
	lengths = raw_stream_decode_ints(u32, raw.lengths, dec, allocator) or_return
	return output, lengths, nil
}

// Symbols are at most this long, so each one expands with a single fixed-width copy.
@(private = "file")
MAX_SYMBOL_LEN :: 8

// Each symbol padded to `MAX_SYMBOL_LEN` bytes beside its real length, indexed by its code.
@(private = "file")
Symbol_Table :: struct {
	words: [256][MAX_SYMBOL_LEN]u8,
	lens:  [256]u8,
	count: int,
}

@(private = "file")
symbol_table_make :: proc(sym_lens: []u32, symbols: []u8) -> (table: Symbol_Table, err: Mlt_Error) {
	if len(sym_lens) > int(ESCAPE_MARKER) {
		return {}, Mlt_Error_Malformed_Fsst("the symbol table holds more than 255 symbols")
	}
	table.count = len(sym_lens)
	rest := symbols
	for len_u32, index in sym_lens {
		len_ := int(len_u32)
		if len_ > len(rest) {
			return {}, Mlt_Error_Malformed_Fsst("symbol lengths overrun the symbol table")
		}
		symbol, tail := rest[:len_], rest[len_:]
		if len_ > MAX_SYMBOL_LEN {
			return {}, Mlt_Error_Malformed_Fsst("a symbol is longer than eight bytes")
		}
		copy(table.words[index][:len_], symbol)
		// infallible: checked against MAX_SYMBOL_LEN above
		table.lens[index] = u8(len_)
		rest = tail
	}
	return table, nil
}

// Expand a corpus of codes back into the bytes they stand for.
//
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
symbol_table_expand :: proc(
	self: ^Symbol_Table,
	corpus: []u8,
	allocator := context.allocator,
) -> (
	output: [dynamic]u8,
	err: Mlt_Error,
) {
	// Every symbol is written as a full word, so the buffer keeps a word of slack past the output.
	output = make([dynamic]u8, len(corpus) * 2 + MAX_SYMBOL_LEN, allocator)
	defer if err != nil {
		delete(output)
		output = nil
	}
	len_ := 0
	i := 0
	for i < len(corpus) {
		code := corpus[i]
		i += 1
		if len(output) - len_ < MAX_SYMBOL_LEN {
			resize(&output, len(output) * 2)
		}
		if code == ESCAPE_MARKER {
			if i >= len(corpus) {
				return output, Mlt_Error_Malformed_Fsst("corpus ends on an escape marker")
			}
			escaped := corpus[i]
			i += 1
			output[len_] = escaped
			len_ += 1
		} else {
			code := int(code)
			if code >= self.count {
				return output, Mlt_Error_Malformed_Fsst("corpus references a symbol the symbol table does not have")
			}
			copy(output[len_:len_ + MAX_SYMBOL_LEN], self.words[code][:])
			len_ += int(self.lens[code])
		}
	}
	resize(&output, len_)
	return output, nil
}
