package mln_third_party_image_webp

import "base:intrinsics"

// Canonical Huffman codes, read through a table of the first ten bits and, for
// longer codes, tables of the bits after them.

@(private = "file")
MAX_CODE_LENGTH :: 15
@(private = "file")
MAX_TABLE_BITS :: 10

// A code of an image. Its tables are in the image's `Huffman_Tables`.
@(private)
Huffman_Code :: struct {
	is_single:  bool, // Its only symbol is `symbol`, which takes no bits.
	symbol:     u16,
	table_mask: u32, // The primary table has one more entry than this.
	primary:    int, // Where the table starts in `Huffman_Tables.primary`.
	secondary:  int, // Where the code's tables start in `Huffman_Tables.secondary`.
}

// The tables of the codes of one image.
@(private)
Huffman_Tables :: struct {
	// By the next bits of the stream: a code's length above bit 12 and its
	// symbol below. A length past `MAX_TABLE_BITS` is that of the longest code
	// that starts with these bits, and what is below is then where the table of
	// the bits after them starts, from the code's `secondary` on.
	primary:   [dynamic]u16, // Owned.
	// A code's symbol above bit 4 and its length below.
	secondary: [dynamic]u16, // Owned.
}

// Both what is below a primary entry's length and a symbol fit in this.
@(private = "file")
ENTRY_MASK :: 0xfff

@(private)
huffman_tables_destroy :: proc(self: ^Huffman_Tables) {
	delete(self.primary)
	delete(self.secondary)
	self^ = {}
}

// The next code of a length in canonical order, both with their first bit
// lowest, as the stream has them. `mask` has that many bits. The code of ones,
// the last, is its own next.
@(private = "file")
next_code :: #force_inline proc(code, mask: u32) -> u32 {
	if code == mask {
		return code
	}
	bit := u32(1) << (31 - intrinsics.count_leading_zeros(code ~ mask))
	return code & (bit - 1) | bit
}

// Builds a code from the length of each symbol's code, 15 at most, 0 for a
// symbol that isn't used. Fails if the lengths don't make a complete code.
@(private)
huffman_code_build :: proc(self: ^Huffman_Tables, code_lengths: []u16) -> (code: Huffman_Code, ok: bool) {
	// No code of a WebP image has more symbols than this: 280 for a pixel's green
	// and the lengths, and 2048 for the color cache.
	symbols: [2328]u16
	if len(code_lengths) > len(symbols) {
		return {}, false
	}
	histogram: [MAX_CODE_LENGTH + 1]u32
	last_symbol := 0
	max_length := u32(0)
	for length, symbol in code_lengths {
		if length > MAX_CODE_LENGTH {
			return {}, false
		}
		histogram[length] += 1
		if length != 0 {
			last_symbol = symbol
			max_length = max(max_length, u32(length))
		}
	}
	switch num_symbols := len(code_lengths) - int(histogram[0]); num_symbols {
	case 0:
		return {}, false
	case 1:
		return {is_single = true, symbol = u16(last_symbol)}, true
	}

	// Where each length's symbols start in `symbols`, which has them by length.
	next_index: [MAX_CODE_LENGTH + 2]u32
	code_count := u32(0)
	for length in 1 ..= max_length {
		next_index[length + 1] = next_index[length] + histogram[length]
		code_count = code_count << 1 + histogram[length]
	}
	// Neither more nor fewer codes than there are.
	if code_count != 1 << max_length {
		return {}, false
	}
	for length, symbol in code_lengths {
		if length != 0 {
			symbols[next_index[length]] = u16(symbol)
			next_index[length] += 1
		}
	}

	table_bits := min(max_length, MAX_TABLE_BITS)
	code = {
		table_mask = 1 << table_bits - 1,
		primary    = len(self.primary),
		secondary  = len(self.secondary),
	}
	resize(&self.primary, code.primary + 1 << table_bits)
	primary := self.primary[code.primary:]

	// The table of each length's codes is the first half of the next one's, whose
	// other half repeats it.
	symbol_code := u32(0)
	rest := symbols[:]
	for length in 1 ..= table_bits {
		size := u32(1) << length
		for symbol in rest[:histogram[length]] {
			primary[symbol_code] = u16(length << 12) | symbol
			symbol_code = next_code(symbol_code, size - 1)
		}
		rest = rest[histogram[length]:]
		if length < table_bits {
			copy(primary[size:][:size], primary[:size])
		}
	}

	prefix := max(u32)
	start := 0
	for length in table_bits + 1 ..= max_length {
		for symbol in rest[:histogram[length]] {
			if symbol_code & code.table_mask != prefix {
				prefix = symbol_code & code.table_mask
				start = len(self.secondary)
				resize(&self.secondary, start + 1 << (length - table_bits))
				primary[prefix] = u16(length << 12) | u16(start - code.secondary)
			}
			self.secondary[start + int(symbol_code >> table_bits)] = symbol << 4 | u16(length)
			symbol_code = next_code(symbol_code, 1 << length - 1)
		}
		rest = rest[histogram[length]:]
		// Longer codes with the same first bits double their table.
		if length < max_length && symbol_code & code.table_mask == prefix {
			size := len(self.secondary) - start
			resize(&self.secondary, start + 2 * size)
			copy(self.secondary[start + size:], self.secondary[start:][:size])
			primary[prefix] = u16((length + 1) << 12) | u16(start - code.secondary)
		}
	}
	return code, len(self.secondary) - code.secondary <= ENTRY_MASK + 1
}

// A code of one bit: `zero` or `one`.
@(private)
huffman_code_build_two :: proc(self: ^Huffman_Tables, zero, one: u16) -> Huffman_Code {
	primary := len(self.primary)
	append(&self.primary, 1 << 12 | zero, 1 << 12 | one)
	return {primary = primary, table_mask = 1}
}

// Reads a symbol. Call `bit_reader_fill` before it, or the bits may run out
// before the stream does.
@(private)
huffman_code_read :: #force_inline proc(
	self: Huffman_Code,
	tables: ^Huffman_Tables,
	reader: ^Bit_Reader,
) -> (
	symbol: u16,
	ok: bool,
) {
	if self.is_single {
		return self.symbol, true
	}
	entry := tables.primary[self.primary + int(u32(reader.buffer) & self.table_mask)]
	if length := uint(entry >> 12); length <= MAX_TABLE_BITS {
		return entry & ENTRY_MASK, bit_reader_consume(reader, length)
	}
	return huffman_read_secondary(tables.secondary[self.secondary:], entry, reader)
}

@(private = "file")
huffman_read_secondary :: proc(secondary: []u16, primary_entry: u16, reader: ^Bit_Reader) -> (symbol: u16, ok: bool) {
	mask := u32(1) << (primary_entry >> 12 - MAX_TABLE_BITS) - 1
	entry := secondary[int(primary_entry & ENTRY_MASK) + int(u32(reader.buffer >> MAX_TABLE_BITS) & mask)]
	return entry >> 4, bit_reader_consume(reader, uint(entry & 0xf))
}

// The next symbol, unread, and its length, if the primary table alone has it.
// Both may be wrong where the stream has too few bits left, which reading them
// finds.
@(private)
huffman_code_peek :: #force_inline proc(
	self: Huffman_Code,
	tables: ^Huffman_Tables,
	reader: ^Bit_Reader,
) -> (
	symbol: u16,
	length: uint,
	ok: bool,
) {
	if self.is_single {
		return self.symbol, 0, true
	}
	entry := tables.primary[self.primary + int(u32(reader.buffer) & self.table_mask)]
	length = uint(entry >> 12)
	return entry & ENTRY_MASK, length, length <= MAX_TABLE_BITS
}
