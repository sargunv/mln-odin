package mln_third_party_image_webp

import "core:math/bits"

// Canonical Huffman codes, read through a table of the first ten bits and, for
// longer codes, a tree of the bits after them.

@(private = "file")
MAX_CODE_LENGTH :: 15
@(private = "file")
MAX_TABLE_BITS :: 10

// A code of an image. Its table and tree are in the image's `Huffman_Tables`.
@(private)
Huffman_Code :: struct {
	is_single:  bool, // Its only symbol is `symbol`, which takes no bits.
	symbol:     u16,
	table_mask: u32, // The table has one more entry than this.
	table:      int, // Where the table starts in `Huffman_Tables.entries`.
}

// The tables and trees of the codes of one image.
@(private)
Huffman_Tables :: struct {
	// By the next bits of the stream: a code's length above bit 16 and its
	// symbol below, or `HUFFMAN_TREE` and the index of the node that the code's
	// remaining bits start from. Never 0 in a complete table.
	entries: [dynamic]u32, // Owned.
	nodes:   [dynamic]Huffman_Node, // Owned.
}

@(private = "file")
HUFFMAN_TREE :: u32(0x8000_0000)

@(private)
Huffman_Node :: struct {
	kind:  enum u8 {
		Empty,
		Leaf,
		Branch,
	},
	// A leaf's symbol, or the index of a branch's first child, whose sibling
	// follows it.
	value: u32,
}

@(private)
huffman_tables_destroy :: proc(self: ^Huffman_Tables) {
	delete(self.entries)
	delete(self.nodes)
	self^ = {}
}

// Builds a code from the length of each symbol's code, 15 at most, 0 for a
// symbol that isn't used. Fails if the lengths don't make a complete code.
@(private)
huffman_code_build :: proc(self: ^Huffman_Tables, code_lengths: []u16) -> (code: Huffman_Code, ok: bool) {
	histogram: [MAX_CODE_LENGTH + 1]u32
	num_symbols := 0
	last_symbol := 0
	max_length := u32(0)
	for length, symbol in code_lengths {
		if length == 0 {
			continue
		}
		if length > MAX_CODE_LENGTH {
			return {}, false
		}
		histogram[length] += 1
		num_symbols += 1
		last_symbol = symbol
		max_length = max(max_length, u32(length))
	}
	if num_symbols == 0 {
		return {}, false
	}
	if num_symbols == 1 {
		return {is_single = true, symbol = u16(last_symbol)}, true
	}

	next_code := u32(0)
	next_codes: [MAX_CODE_LENGTH + 1]u32
	for length in 1 ..= max_length {
		next_codes[length] = next_code
		next_code = (next_code + histogram[length]) << 1
	}
	// Neither more nor fewer codes than there are.
	if next_code != 2 << max_length {
		return {}, false
	}

	table_bits := min(max_length, MAX_TABLE_BITS)
	table_size := 1 << table_bits
	code = {
		table      = len(self.entries),
		table_mask = u32(table_size) - 1,
	}
	resize(&self.entries, code.table + table_size)
	table := self.entries[code.table:]
	for length_, symbol in code_lengths {
		length := u32(length_)
		if length == 0 {
			continue
		}
		symbol_code := next_codes[length]
		next_codes[length] += 1
		// The stream has a code's first bit lowest.
		reversed := bits.reverse_bits(symbol_code) >> (32 - length)

		if length <= table_bits {
			for i := int(reversed); i < table_size; i += 1 << length {
				table[i] = length << 16 | u32(symbol)
			}
			continue
		}

		entry := &table[reversed & code.table_mask]
		if entry^ == 0 {
			entry^ = HUFFMAN_TREE | u32(len(self.nodes))
			append(&self.nodes, Huffman_Node{})
		}
		if entry^ & HUFFMAN_TREE == 0 {
			return {}, false
		}
		index := entry^ &~ HUFFMAN_TREE
		for bits_left := length - table_bits; bits_left > 0; bits_left -= 1 {
			if self.nodes[index].kind == .Empty {
				self.nodes[index] = {.Branch, u32(len(self.nodes))}
				append(&self.nodes, Huffman_Node{}, Huffman_Node{})
			}
			if self.nodes[index].kind != .Branch {
				return {}, false
			}
			index = self.nodes[index].value + (symbol_code >> (bits_left - 1) & 1)
		}
		if self.nodes[index].kind != .Empty {
			return {}, false
		}
		self.nodes[index] = {.Leaf, u32(symbol)}
	}
	return code, true
}

// A code of one bit: `zero` or `one`.
@(private)
huffman_code_build_two :: proc(self: ^Huffman_Tables, zero, one: u16) -> Huffman_Code {
	table := len(self.entries)
	append(&self.entries, 1 << 16 | u32(zero), 1 << 16 | u32(one))
	return {table = table, table_mask = 1}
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
	entry := tables.entries[self.table + int(u32(reader.buffer) & self.table_mask)]
	if entry & HUFFMAN_TREE == 0 {
		return u16(entry), bit_reader_consume(reader, uint(entry >> 16))
	}
	return huffman_read_tree(tables, entry &~ HUFFMAN_TREE, reader)
}

@(private = "file")
huffman_read_tree :: proc(tables: ^Huffman_Tables, start: u32, reader: ^Bit_Reader) -> (symbol: u16, ok: bool) {
	rest := reader.buffer >> MAX_TABLE_BITS
	length := uint(MAX_TABLE_BITS)
	node := tables.nodes[start]
	for node.kind == .Branch {
		node = tables.nodes[node.value + u32(rest & 1)]
		rest >>= 1
		length += 1
	}
	if node.kind != .Leaf {
		return 0, false
	}
	return u16(node.value), bit_reader_consume(reader, length)
}

// The next symbol, unread, and its length, if the table alone has it. Both may
// be wrong where the stream has too few bits left, which reading them finds.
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
	entry := tables.entries[self.table + int(u32(reader.buffer) & self.table_mask)]
	return u16(entry), uint(entry >> 16), entry & HUFFMAN_TREE == 0
}
