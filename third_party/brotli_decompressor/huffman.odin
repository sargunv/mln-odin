package mln_third_party_brotli_decompressor

// The longest prefix code in a stream, in bits.
@(private)
MAX_CODE_LENGTH :: 15

// How many bits the first lookup in a prefix code's table takes.
@(private)
ROOT_BITS :: 8

// The most symbols a code has: the insert-and-copy lengths'.
@(private)
MAX_SYMBOLS :: NUM_INSERT_AND_COPY_SYMBOLS

// The largest tables, with their second levels, of the alphabets of block types
// (258 symbols), block lengths (26) and context maps (272), whose code lengths
// are at most `MAX_CODE_LENGTH`.
@(private)
MAX_TABLE_SIZE_258 :: 632
@(private)
MAX_TABLE_SIZE_26 :: 396
@(private)
MAX_TABLE_SIZE_272 :: 646

// An entry of a prefix code's table. The table's first 256 entries are indexed
// by the next 8 bits of the stream. Where `bits` is over 8, the code is longer,
// and the next `bits` - 8 bits after those index a second-level table, `value`
// entries after this one, whose entries count their bits from there.
@(private)
Huffman_Code :: struct {
	value: u16, // the symbol, or the offset of the second-level table
	bits:  u8, // the code's length, or `ROOT_BITS` and the second level's width
}

// An upper bound of the size of the table that `huffman_table_build` makes for
// `num_symbols` symbols: 256 entries, and at most 4 + 7 + 15 + 31 + 63 more
// than there are symbols in the second level.
@(private)
max_table_size :: proc(num_symbols: int) -> int {
	return num_symbols + 376
}

// Builds the table for the canonical prefix code with the lengths
// `code_lengths`, 0 for a symbol that has none, and returns its size. A lone
// symbol gets a code of no bits.
//
// The lengths must be at most `MAX_CODE_LENGTH`, and describe a complete code
// or a lone symbol. Codes that are longer than `root_bits` need a `table` of
// `max_table_size`.
@(private)
huffman_table_build :: proc(table: []Huffman_Code, root_bits: uint, code_lengths: []u8) -> (size: int) {
	count: [MAX_CODE_LENGTH + 1]int
	for length in code_lengths {
		count[length] += 1
	}
	// Symbols in the order of their codes: by length, then by value.
	sorted: [MAX_SYMBOLS]u16
	next: [MAX_CODE_LENGTH + 2]int
	for length in 1 ..= MAX_CODE_LENGTH {
		next[length + 1] = next[length] + count[length]
	}
	for length, symbol in code_lengths {
		if length != 0 {
			sorted[next[length]] = u16(symbol)
			next[length] += 1
		}
	}

	root_size := 1 << root_bits
	if next[MAX_CODE_LENGTH] == 1 {
		for &entry in table[:root_size] {
			entry = {
				value = sorted[0],
			}
		}
		return root_size
	}

	key := 0 // the current code, its first bit lowest
	rank := 0
	for length in 1 ..= root_bits {
		for _ in 0 ..< count[length] {
			huffman_table_fill(table[key:root_size], length, {sorted[rank], u8(length)})
			rank += 1
			key = next_key(key, length)
		}
	}

	size = root_size
	second: []Huffman_Code
	root := -1 // the root entry of `second`
	for length in root_bits + 1 ..= MAX_CODE_LENGTH {
		for count[length] > 0 {
			if key & (root_size - 1) != root {
				root = key & (root_size - 1)
				width := second_level_bits(count, length, root_bits)
				table[root] = {u16(size - root), u8(root_bits + width)}
				second = table[size:][:1 << width]
				size += len(second)
			}
			huffman_table_fill(second[key >> root_bits:], length - root_bits, {sorted[rank], u8(length - root_bits)})
			count[length] -= 1
			rank += 1
			key = next_key(key, length)
		}
	}
	return size
}

// Stores `code`, whose length is `length`, in each entry of `table` whose index
// begins with it.
@(private = "file")
huffman_table_fill :: proc(table: []Huffman_Code, length: uint, code: Huffman_Code) {
	for i := 0; i < len(table); i += 1 << length {
		table[i] = code
	}
}

// Returns the code after `key`, of `length` bits: one more, counted from the
// last bit, which is the highest.
@(private = "file")
next_key :: proc(key: int, length: uint) -> int {
	step := 1 << (length - 1)
	for key & step != 0 {
		step >>= 1
	}
	return key & (step - 1) + step if step != 0 else 0
}

// Returns the width of the second-level table that begins with a code of
// `length` bits, when `count` has how many codes of each length are left.
@(private = "file")
second_level_bits :: proc(count: [MAX_CODE_LENGTH + 1]int, length, root_bits: uint) -> uint {
	length := length
	left := 1 << (length - root_bits)
	for length < MAX_CODE_LENGTH {
		left -= count[length]
		if left <= 0 {
			break
		}
		length += 1
		left <<= 1
	}
	return length - root_bits
}

// Reads the next symbol, whose code `table`, of 256 entries at least, has.
@(private)
bit_reader_symbol :: #force_inline proc(self: ^Bit_Reader, table: []Huffman_Code) -> (symbol: int, err: Decode_Error) {
	if self.count < MAX_CODE_LENGTH {
		bit_reader_refill(self)
	}
	// Past the input's end the bits are zeros, whose code is then longer than
	// the bits that are left.
	index := int(self.bits & (1 << ROOT_BITS - 1))
	code := table[index]
	length := uint(code.bits)
	if length > ROOT_BITS {
		index += int(code.value) + int(self.bits & (1 << (length & 63) - 1) >> ROOT_BITS)
		code = table[index]
		length = ROOT_BITS + uint(code.bits)
	}
	if length > self.count {
		return 0, .Needs_More_Input
	}
	bit_reader_drop(self, length)
	return int(code.value), nil
}

// The code lengths of the code that codes the code lengths, in the order that
// the stream has them.
@(private = "file", rodata)
code_length_order := [18]u8{1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15}

// The static code of those lengths, indexed by the next 4 bits.
@(private = "file", rodata)
code_length_code := [16]Huffman_Code {
	{0, 2},
	{4, 2},
	{3, 2},
	{2, 3},
	{0, 2},
	{4, 2},
	{3, 2},
	{1, 4},
	{0, 2},
	{4, 2},
	{3, 2},
	{2, 3},
	{0, 2},
	{4, 2},
	{3, 2},
	{5, 4},
}

// Reads a prefix code over `alphabet_size` symbols, of which only the first
// `max_symbols` may be used, and builds its table in `table`, of
// `max_table_size(max_symbols)` entries. Returns the table's size.
@(private)
read_huffman_code :: proc(
	reader: ^Bit_Reader,
	alphabet_size: int,
	max_symbols: int,
	table: []Huffman_Code,
) -> (
	size: int,
	err: Decode_Error,
) {
	code_lengths: [MAX_SYMBOLS]u8
	// 1 marks a simple code; else it is how many of `code_length_order` are
	// left out.
	kind := bit_reader_read(reader, 2) or_return
	if kind == 1 {
		read_simple_code_lengths(reader, alphabet_size, code_lengths[:max_symbols]) or_return
	} else {
		read_complex_code_lengths(reader, kind, code_lengths[:max_symbols]) or_return
	}
	return huffman_table_build(table, ROOT_BITS, code_lengths[:max_symbols]), nil
}

// Reads a code of one to four symbols, which are listed.
@(private = "file")
read_simple_code_lengths :: proc(reader: ^Bit_Reader, alphabet_size: int, code_lengths: []u8) -> (err: Decode_Error) {
	symbol_bits := uint(0)
	for (alphabet_size - 1) >> symbol_bits != 0 {
		symbol_bits += 1
	}
	symbols: [4]int
	count := (bit_reader_read(reader, 2) or_return) + 1
	for &symbol in symbols[:count] {
		symbol = bit_reader_read(reader, symbol_bits) or_return
		if symbol >= len(code_lengths) {
			return .Corrupt
		}
	}
	for symbol, i in symbols[:count] {
		for other in symbols[i + 1:count] {
			if symbol == other {
				return .Corrupt
			}
		}
	}
	lengths: [4]u8
	switch count {
	case 1:
		lengths = {
			0 = 1,
		}
	case 2:
		lengths = {
			0 = 1,
			1 = 1,
		}
	case 3:
		lengths = {
			0 = 1,
			1 = 2,
			2 = 2,
		}
	case 4:
		is_skewed := bit_reader_flag(reader) or_return
		lengths = {1, 2, 3, 3} if is_skewed else {2, 2, 2, 2}
	}
	for symbol, i in symbols[:count] {
		code_lengths[symbol] = lengths[i]
	}
	return nil
}

// Reads a code whose code lengths are run-length encoded and coded by a prefix
// code of their own. `skipped` is how many lengths of that one the stream
// leaves out.
@(private = "file")
read_complex_code_lengths :: proc(reader: ^Bit_Reader, skipped: int, code_lengths: []u8) -> (err: Decode_Error) {
	REPEAT_PREVIOUS :: 16
	REPEAT_ZERO :: 17
	LENGTH_ROOT_BITS :: 5

	table: [1 << LENGTH_ROOT_BITS]Huffman_Code
	{
		lengths: [len(code_length_order)]u8
		// What is left of the code space, in units of the longest code. It is
		// negative when there are more codes than fit.
		space := 32
		num_codes := 0
		for symbol in code_length_order[skipped:] {
			if reader.count < 4 {
				bit_reader_refill(reader)
			}
			code := code_length_code[reader.bits & 0xf]
			if uint(code.bits) > reader.count {
				return .Needs_More_Input
			}
			bit_reader_drop(reader, uint(code.bits))
			lengths[symbol] = u8(code.value)
			if code.value != 0 {
				space -= 32 >> code.value
				num_codes += 1
				if space <= 0 {
					break
				}
			}
		}
		if num_codes != 1 && space != 0 {
			return .Corrupt
		}
		huffman_table_build(table[:], LENGTH_ROOT_BITS, lengths[:])
	}

	symbol := 0
	space := 1 << MAX_CODE_LENGTH
	previous := u8(8) // the last length that wasn't 0
	repeated: u8 // the length of the last run
	run := 0 // that run's length so far, 0 when no run is open
	for symbol < len(code_lengths) && space != 0 {
		if reader.count < LENGTH_ROOT_BITS + 3 {
			bit_reader_refill(reader)
		}
		code := table[reader.bits & (1 << LENGTH_ROOT_BITS - 1)]
		if code.value < REPEAT_PREVIOUS {
			if uint(code.bits) > reader.count {
				return .Needs_More_Input
			}
			bit_reader_drop(reader, uint(code.bits))
			length := u8(code.value)
			code_lengths[symbol] = length
			symbol += 1
			run = 0
			if length != 0 {
				previous = length
				space -= 1 << (MAX_CODE_LENGTH - length)
			}
			continue
		}

		extra_bits := uint(2 if code.value == REPEAT_PREVIOUS else 3)
		if uint(code.bits) + extra_bits > reader.count {
			return .Needs_More_Input
		}
		bit_reader_drop(reader, uint(code.bits))
		extra := bit_reader_read(reader, extra_bits) or_return
		length := previous if code.value == REPEAT_PREVIOUS else 0
		if length != repeated {
			run = 0
			repeated = length
		}
		// A repeat right after one of the same length extends its count, as a
		// digit extends a number.
		old_run := run
		if run > 0 {
			run = (run - 2) << extra_bits
		}
		run += extra + 3
		added := run - old_run
		if added > len(code_lengths) - symbol {
			return .Corrupt
		}
		if length != 0 {
			for &slot in code_lengths[symbol:][:added] {
				slot = length
			}
			space -= added << (MAX_CODE_LENGTH - length)
		}
		symbol += added
	}
	return .Corrupt if space != 0 else nil
}
