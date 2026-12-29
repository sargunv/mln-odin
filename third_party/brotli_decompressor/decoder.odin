package mln_third_party_brotli_decompressor

import "base:runtime"

// Why a decode stopped before the end of its stream.
@(private)
Decode_Error :: enum {
	None,
	Needs_More_Input,
	Needs_More_Output,
	// The stream breaks a rule of the format, or memory for it ran out.
	Corrupt,
}

// The parts of a metablock that have block types of their own.
@(private)
Block_Category :: enum {
	Literal,
	Command,
	Distance,
}

// How one category of a metablock is split into blocks.
@(private)
Block_Split :: struct {
	num_types:     int,
	type_:         int, // the current block's
	previous_type: int, // the type of the block before
	length:        int, // how many symbols the current block has left
	// The codes of the block switches. Without a second type there are none.
	type_table:    [MAX_TABLE_SIZE_258]Huffman_Code,
	length_table:  [MAX_TABLE_SIZE_26]Huffman_Code,
}

// The prefix codes of one alphabet that a metablock has, at most 256.
@(private)
Tree_Group :: struct {
	tables:  [dynamic]Huffman_Code, // one after the other
	offsets: [256]int, // where each table begins in `tables`
}

// The window's distances reach this far less than its size.
@(private)
WINDOW_GAP :: 16

// The first ring buffer's size, and its size for a stream that is one
// metablock.
@(private)
MIN_RING_SIZE :: 1024
@(private)
MIN_LAST_RING_SIZE :: 32

// The largest window of a stream without the large window extension.
@(private)
MAX_REGULAR_RING_SIZE :: 1 << 24

// A word of the dictionary that begins before the ring buffer's end is written
// whole, past the end.
@(private)
RING_SLACK :: MAX_TRANSFORMED_LENGTH

@(private)
CONTEXTS_PER_LITERAL_TYPE :: 64
@(private)
CONTEXTS_PER_DISTANCE_TYPE :: 4

@(private)
Decoder :: struct {
	allocator:            runtime.Allocator,
	reader:               Bit_Reader,
	output:               []u8, // Borrowed: valid until the decode ends.
	written:              int, // how many decoded bytes `output` has

	// The last bytes decoded, a power of two of them that grows up to the
	// window's size. Decoded bytes go to `output` only when the ring buffer is
	// full or the decode ends, so an error leaves out those since then.
	ring:                 []u8, // Owned. `ring_size` and `RING_SLACK` bytes, or none yet.
	ring_size:            int,
	pos:                  int, // where in `ring` the next byte goes
	wrapped:              int, // how many bytes were decoded when `ring` last began anew
	window_size:          int,
	is_large_window:      bool, // see `read_window_size`

	// The current metablock's.
	is_last:              bool,
	// How many of its bytes are left to decode. A command counts all of its
	// bytes when it begins, so a negative number is a command that is too long.
	remaining:            int,
	blocks:               [Block_Category]Block_Split,
	distance_postfix:     uint, // the format's NPOSTFIX
	num_direct_distances: int, // NDIRECT
	context_modes:        [256]Context_Mode, // by literal block type
	// The indices of the literal and distance codes, by block type and context.
	literal_contexts:     [256 * CONTEXTS_PER_LITERAL_TYPE]u8,
	distance_contexts:    [256 * CONTEXTS_PER_DISTANCE_TYPE]u8,
	trees:                [Block_Category]Tree_Group, // Owned: their tables.

	// The last four distances. The last one is before `last_distance`, modulo 4.
	distances:            [4]int,
	last_distance:        int,
}

// Decodes as `brotli_decompress_stream` does, with the decoder of this package
// on every system.
brotli_decompress_stream_portable :: proc(
	input: []u8,
	output: []u8,
	allocator := context.allocator,
) -> (
	result: Brotli_Result,
	total_out: int,
) {
	decoder, alloc_err := new(Decoder, allocator)
	if alloc_err != nil {
		return .Result_Failure, 0
	}
	decoder.allocator = allocator
	decoder.reader.input = input
	decoder.output = output
	decoder.distances = {16, 15, 11, 4}
	for &group in decoder.trees {
		group.tables.allocator = allocator
	}
	defer {
		delete(decoder.ring, allocator)
		for &group in decoder.trees {
			delete(group.tables)
		}
		free(decoder, allocator)
	}

	err := decode_stream(decoder)
	if err == .Needs_More_Input && decoder.ring != nil && write_output(decoder) == .Corrupt {
		err = .Corrupt
	}
	switch err {
	case .None:
		result = .Result_Success
	case .Needs_More_Input:
		result = .Needs_More_Input
	case .Needs_More_Output:
		result = .Needs_More_Output
	case .Corrupt:
		result = .Result_Failure
	}
	return result, decoder.written
}

@(private = "file")
decode_stream :: proc(self: ^Decoder) -> (err: Decode_Error) {
	reader := &self.reader
	self.window_size, self.is_large_window = read_window_size(reader) or_return
	for !self.is_last {
		self.remaining = 0
		is_uncompressed, is_metadata := read_metablock_header(self) or_return
		if is_uncompressed || is_metadata {
			bit_reader_align(reader) or_return
		}
		switch {
		case is_metadata:
			skipped := min(self.remaining, len(reader.input) - reader.next)
			reader.next += skipped
			self.remaining -= skipped
			if self.remaining > 0 {
				return .Needs_More_Input
			}
		case self.remaining == 0:
		case is_uncompressed:
			ring_reserve(self, is_uncompressed = true) or_return
			copy_uncompressed(self) or_return
		case:
			read_block_splits(self) or_return
			read_contexts_and_trees(self) or_return
			ring_reserve(self, is_uncompressed = false) or_return
			decode_commands(self) or_return
		}
		if self.remaining < 0 {
			return .Corrupt
		}
	}
	bit_reader_align(reader) or_return
	return write_output(self) if self.ring != nil else nil
}

// Reads the window's size. A size that RFC 7932 reserves marks the format's
// large window extension, whose streams have windows up to 1 GiB and more
// distance symbols.
@(private = "file")
read_window_size :: proc(reader: ^Bit_Reader) -> (size: int, is_large: bool, err: Decode_Error) {
	if !(bit_reader_flag(reader) or_return) {
		return 1 << 16, false, nil
	}
	if n := bit_reader_read(reader, 3) or_return; n != 0 {
		return 1 << uint(17 + n), false, nil
	}
	switch n := bit_reader_read(reader, 3) or_return; n {
	case 0:
		return 1 << 17, false, nil
	case 1:
		is_reserved := bit_reader_flag(reader) or_return
		if is_reserved {
			return 0, true, .Corrupt
		}
		bits := bit_reader_read(reader, 6) or_return
		if bits < 10 || bits > 30 {
			return 0, true, .Corrupt
		}
		return 1 << uint(bits), true, nil
	case:
		return 1 << uint(8 + n), false, nil
	}
}

// Reads a metablock's header up to its flags and sets `is_last` and
// `remaining`.
@(private = "file")
read_metablock_header :: proc(self: ^Decoder) -> (is_uncompressed, is_metadata: bool, err: Decode_Error) {
	reader := &self.reader
	self.is_last = bit_reader_flag(reader) or_return
	if self.is_last {
		is_empty := bit_reader_flag(reader) or_return
		if is_empty {
			return
		}
	}

	// The length is in 4 to 6 digits of 4 bits, or that of metadata in up to 3
	// of 8 bits. More digits than the length needs are an error.
	digit_bits := uint(4)
	min_digits := 4
	num_digits := (bit_reader_read(reader, 2) or_return) + min_digits
	if num_digits == 7 {
		is_metadata = true
		is_reserved := bit_reader_flag(reader) or_return
		if is_reserved {
			return false, true, .Corrupt
		}
		digit_bits = 8
		min_digits = 1
		num_digits = bit_reader_read(reader, 2) or_return
		if num_digits == 0 {
			return
		}
	}
	length := 0
	for i in 0 ..< num_digits {
		digit := bit_reader_read(reader, digit_bits) or_return
		if digit == 0 && i + 1 == num_digits && num_digits > min_digits {
			return false, is_metadata, .Corrupt
		}
		length |= digit << (uint(i) * digit_bits)
	}
	if !self.is_last && !is_metadata {
		is_uncompressed = bit_reader_flag(reader) or_return
	}
	self.remaining = length + 1
	return
}

// Reads a number from 1 to 256.
@(private = "file")
read_count :: proc(reader: ^Bit_Reader) -> (count: int, err: Decode_Error) {
	if !(bit_reader_flag(reader) or_return) {
		return 1, nil
	}
	bits := uint(bit_reader_read(reader, 3) or_return)
	return 1 << bits + (bit_reader_read(reader, bits) or_return) + 1, nil
}

// Reads how each category splits into blocks, and the first blocks' lengths.
@(private = "file")
read_block_splits :: proc(self: ^Decoder) -> (err: Decode_Error) {
	reader := &self.reader
	for &blocks in self.blocks {
		blocks.type_ = 0
		blocks.previous_type = 1
		// The one block of a category with one type never ends. A metablock may
		// have more commands than bytes, as some words of the dictionary are
		// empty.
		blocks.length = max(int)
		blocks.num_types = read_count(reader) or_return
		if blocks.num_types > 1 {
			read_huffman_code(reader, blocks.num_types + 2, blocks.num_types + 2, blocks.type_table[:]) or_return
			read_huffman_code(
				reader,
				NUM_BLOCK_LENGTH_SYMBOLS,
				NUM_BLOCK_LENGTH_SYMBOLS,
				blocks.length_table[:],
			) or_return
			blocks.length = read_block_length(reader, blocks.length_table[:]) or_return
		}
	}
	return nil
}

@(private = "file")
read_block_length :: proc(reader: ^Bit_Reader, table: []Huffman_Code) -> (length: int, err: Decode_Error) {
	range := block_length_ranges[bit_reader_symbol(reader, table) or_return]
	return int(range.offset) + (bit_reader_read(reader, uint(range.extra_bits)) or_return), nil
}

// Begins the category's next block, whose type and length the stream has.
@(private = "file")
switch_block :: proc(blocks: ^Block_Split, reader: ^Bit_Reader) -> (err: Decode_Error) {
	// 0 is the type of the block before, 1 the type after the current one, and
	// others are the type itself plus 2.
	type := bit_reader_symbol(reader, blocks.type_table[:]) or_return
	switch type {
	case 0:
		type = blocks.previous_type
	case 1:
		type = blocks.type_ + 1
	case:
		type -= 2
	}
	if type >= blocks.num_types {
		type -= blocks.num_types
	}
	blocks.length = read_block_length(reader, blocks.length_table[:]) or_return
	blocks.previous_type = blocks.type_
	blocks.type_ = type
	return nil
}

@(private = "file")
read_contexts_and_trees :: proc(self: ^Decoder) -> (err: Decode_Error) {
	reader := &self.reader
	self.distance_postfix = uint(bit_reader_read(reader, 2) or_return)
	self.num_direct_distances = (bit_reader_read(reader, 4) or_return) << self.distance_postfix

	num_literal_types := self.blocks[.Literal].num_types
	for &mode in self.context_modes[:num_literal_types] {
		mode = Context_Mode(bit_reader_read(reader, 2) or_return)
	}
	literal_contexts := self.literal_contexts[:num_literal_types * CONTEXTS_PER_LITERAL_TYPE]
	num_literal_trees := read_context_map(reader, literal_contexts) or_return
	distance_contexts := self.distance_contexts[:self.blocks[.Distance].num_types * CONTEXTS_PER_DISTANCE_TYPE]
	num_distance_trees := read_context_map(reader, distance_contexts) or_return

	read_tree_group(&self.trees[.Literal], reader, num_literal_trees, 256, 256) or_return
	read_tree_group(
		&self.trees[.Command],
		reader,
		self.blocks[.Command].num_types,
		NUM_INSERT_AND_COPY_SYMBOLS,
		NUM_INSERT_AND_COPY_SYMBOLS,
	) or_return
	// A distance has symbols for each number of extra bits, both halves of its
	// range and each postfix.
	max_extra_bits := 62 if self.is_large_window else 24
	alphabet_size :=
		NUM_SHORT_DISTANCE_CODES + self.num_direct_distances + max_extra_bits << (self.distance_postfix + 1)
	max_symbols := alphabet_size
	if self.is_large_window {
		max_symbols = max_distance_symbols(self.num_direct_distances, self.distance_postfix)
	}
	read_tree_group(&self.trees[.Distance], reader, num_distance_trees, alphabet_size, max_symbols) or_return
	return nil
}

// Returns how many distance symbols a large window's stream may use: those whose
// distances are all below 2 GiB.
@(private = "file")
max_distance_symbols :: proc(num_direct_distances: int, postfix: uint) -> int {
	@(static, rodata)
	bounds := [4]int{0, 4, 12, 28}
	@(static, rodata)
	differences := [4]int{73, 126, 228, 424}
	bound, difference, num_postfixes := bounds[postfix], differences[postfix], 1 << postfix
	switch {
	case num_direct_distances < bound:
		return num_direct_distances + difference + num_postfixes
	case num_direct_distances > bound + num_postfixes:
		return num_direct_distances + difference
	}
	return bound + difference + num_postfixes
}

@(private = "file")
read_tree_group :: proc(
	self: ^Tree_Group,
	reader: ^Bit_Reader,
	num_trees: int,
	alphabet_size: int,
	max_symbols: int,
) -> (
	err: Decode_Error,
) {
	clear(&self.tables)
	for &offset in self.offsets[:num_trees] {
		offset = len(self.tables)
		if resize(&self.tables, offset + max_table_size(max_symbols)) != nil {
			return .Corrupt
		}
		size := read_huffman_code(reader, alphabet_size, max_symbols, self.tables[offset:]) or_return
		resize(&self.tables, offset + size)
	}
	return nil
}

@(private = "file")
tree_group_table :: #force_inline proc(self: ^Tree_Group, tree: u8) -> []Huffman_Code {
	return self.tables[self.offsets[tree]:]
}

// Reads which prefix code each context uses into `context_map`, and returns how
// many codes there are.
@(private = "file")
read_context_map :: proc(reader: ^Bit_Reader, context_map: []u8) -> (num_trees: int, err: Decode_Error) {
	num_trees = read_count(reader) or_return
	if num_trees == 1 {
		for &tree in context_map {
			tree = 0
		}
		return
	}

	// The symbols from 1 to `max_run_bits` are runs of zeros.
	max_run_bits := 0
	if prefix := bit_reader_peek(reader, 5) or_return; prefix & 1 == 1 {
		max_run_bits = prefix >> 1 + 1
		bit_reader_drop(reader, 5)
	} else {
		bit_reader_drop(reader, 1)
	}
	table: [MAX_TABLE_SIZE_272]Huffman_Code
	num_symbols := num_trees + max_run_bits
	read_huffman_code(reader, num_symbols, num_symbols, table[:]) or_return
	for i := 0; i < len(context_map); {
		symbol := bit_reader_symbol(reader, table[:]) or_return
		if symbol == 0 || symbol > max_run_bits {
			context_map[i] = u8(max(symbol - max_run_bits, 0))
			i += 1
			continue
		}
		run := 1 << uint(symbol) + (bit_reader_read(reader, uint(symbol)) or_return)
		if run > len(context_map) - i {
			return 0, .Corrupt
		}
		for &tree in context_map[i:][:run] {
			tree = 0
		}
		i += run
	}

	if bit_reader_flag(reader) or_return {
		// Each entry is an index into the list of codes, which moves to the
		// front of the list.
		trees: [256]u8
		for &tree, i in trees {
			tree = u8(i)
		}
		for &entry in context_map {
			tree := trees[entry]
			copy(trees[1:], trees[:entry])
			trees[0] = tree
			entry = tree
		}
	}
	return
}

// Makes the ring buffer large enough for the metablock that begins, keeping
// what it has: the smallest power of two that holds all that is decoded then,
// and at most the window. A stream that goes on past a quarter of the window is
// long, so its ring buffer grows to the window rather than to half of it first.
@(private = "file")
ring_reserve :: proc(self: ^Decoder, is_uncompressed: bool) -> (err: Decode_Error) {
	if self.ring_size == self.window_size {
		return nil
	}
	min_size := self.ring_size
	if self.ring == nil {
		is_last := self.is_last
		if is_uncompressed {
			// Encoders end such a stream with an empty metablock.
			next := self.reader.next + self.remaining
			if next < len(self.reader.input) && self.reader.input[next] & 3 == 3 {
				is_last = true
			}
		}
		min_size = MIN_LAST_RING_SIZE if is_last else MIN_RING_SIZE
	}
	min_size = max(min_size, self.pos + self.remaining)
	size := self.window_size
	for size >> 1 >= min_size {
		size >>= 1
	}
	if self.ring != nil && !self.is_last && size >= self.window_size >> 1 {
		size = self.window_size
	}
	if size == self.ring_size {
		return nil
	}
	if size > MAX_REGULAR_RING_SIZE && self.pos >= len(self.output) {
		// A few bytes of input can fill a large window with a gigabyte that the
		// output has no room for.
		write_output(self) or_return
		return .Needs_More_Output
	}

	// The two bytes before the first one count as zeros, which these are.
	ring, alloc_err := make([]u8, size + RING_SLACK, self.allocator)
	if alloc_err != nil {
		return .Corrupt
	}
	copy(ring, self.ring[:self.pos])
	delete(self.ring, self.allocator)
	self.ring = ring
	self.ring_size = size
	return nil
}

// Writes the bytes that are decoded and not written yet, as many as fit.
@(private = "file")
write_output :: proc(self: ^Decoder) -> (err: Decode_Error) {
	if self.remaining < 0 {
		return .Corrupt
	}
	decoded := self.ring[self.written - self.wrapped:min(self.pos, self.ring_size)]
	written := copy(self.output[self.written:], decoded)
	self.written += written
	return .Needs_More_Output if written < len(decoded) else nil
}

// Writes the ring buffer, which is full, and begins it anew. One that is
// smaller than the window has all of the metablock then, and stays as it is
// until `ring_reserve` makes it larger.
@(private = "file")
ring_flush :: proc(self: ^Decoder) -> (err: Decode_Error) {
	err = write_output(self)
	if self.ring_size < self.window_size {
		return nil if err == .Needs_More_Output else err
	}
	if err != nil {
		return err
	}
	self.pos -= self.ring_size
	self.wrapped += self.ring_size
	copy(self.ring, self.ring[self.ring_size:][:self.pos])
	return nil
}

@(private = "file")
copy_uncompressed :: proc(self: ^Decoder) -> (err: Decode_Error) {
	reader := &self.reader
	for self.remaining > 0 {
		size := min(self.remaining, self.ring_size - self.pos)
		copied := copy(self.ring[self.pos:][:size], reader.input[reader.next:])
		reader.next += copied
		self.pos += copied
		self.remaining -= copied
		if self.pos == self.window_size {
			ring_flush(self) or_return
		} else if copied < size {
			return .Needs_More_Input
		}
	}
	return nil
}

// Decodes the metablock's commands: each inserts literals, then copies bytes
// that are already decoded or a word of the dictionary.
@(private = "file")
decode_commands :: proc(self: ^Decoder) -> (err: Decode_Error) {
	commands := &self.blocks[.Command]
	command_table := tree_group_table(&self.trees[.Command], 0)
	for self.remaining > 0 {
		if commands.length == 0 {
			switch_block(commands, &self.reader) or_return
			command_table = tree_group_table(&self.trees[.Command], u8(commands.type_))
		}
		commands.length -= 1
		symbol := bit_reader_symbol(&self.reader, command_table) or_return
		cell := insert_and_copy_cells[symbol >> 6]
		insert := insert_length_ranges[int(cell[0]) + symbol >> 3 & 7]
		insert_length := int(insert.offset) + (bit_reader_read(&self.reader, uint(insert.extra_bits)) or_return)
		copy_ := copy_length_ranges[int(cell[1]) + symbol & 7]
		copy_length := int(copy_.offset) + (bit_reader_read(&self.reader, uint(copy_.extra_bits)) or_return)

		self.remaining -= insert_length
		decode_literals(self, insert_length) or_return
		if self.remaining <= 0 {
			break
		}

		distance, is_last_distance := self.distances[(self.last_distance - 1) & 3], true
		if symbol >= NUM_LAST_DISTANCE_SYMBOLS {
			distance, is_last_distance = read_distance(self, copy_length) or_return
		}
		if max_distance := min(self.wrapped + self.pos, self.window_size - WINDOW_GAP); distance > max_distance {
			word, transform, found := dictionary_lookup(copy_length, distance - max_distance - 1)
			if !found {
				return .Corrupt
			}
			size := word_transform(self.ring[self.pos:], word, transform)
			self.pos += size
			self.remaining -= size
			if self.pos >= self.ring_size {
				ring_flush(self) or_return
			}
			continue
		}
		if !is_last_distance {
			self.distances[self.last_distance & 3] = distance
			self.last_distance += 1
		}
		self.remaining -= copy_length
		copy_decoded(self, distance, copy_length) or_return
	}
	return nil
}

@(private = "file")
decode_literals :: proc(self: ^Decoder, count: int) -> (err: Decode_Error) {
	blocks := &self.blocks[.Literal]
	reader := self.reader
	defer self.reader = reader
	for count := count; count > 0; {
		if blocks.length == 0 {
			switch_block(blocks, &reader) or_return
		}
		size := min(count, blocks.length, self.ring_size - self.pos)
		if size <= 0 {
			// The metablock is longer than it says.
			return .Corrupt
		}
		count -= size
		blocks.length -= size

		lookup := &context_lookup[self.context_modes[blocks.type_]]
		contexts := self.literal_contexts[blocks.type_ * CONTEXTS_PER_LITERAL_TYPE:][:CONTEXTS_PER_LITERAL_TYPE]
		p1 := self.ring[(self.pos - 1) & (self.ring_size - 1)]
		p2 := self.ring[(self.pos - 2) & (self.ring_size - 1)]
		for &literal in self.ring[self.pos:][:size] {
			table := tree_group_table(&self.trees[.Literal], contexts[(lookup[0][p1] | lookup[1][p2]) & 63])
			symbol := bit_reader_symbol(&reader, table) or_return
			p2 = p1
			p1 = u8(symbol)
			literal = p1
			self.pos += 1
		}
		if self.pos == self.ring_size {
			ring_flush(self) or_return
		}
	}
	return nil
}

// Reads the distance of a copy of `copy_length` bytes. `is_last` is whether it
// is the last distance again, which the four last ones then don't take in.
@(private = "file")
read_distance :: proc(self: ^Decoder, copy_length: int) -> (distance: int, is_last: bool, err: Decode_Error) {
	reader := &self.reader
	blocks := &self.blocks[.Distance]
	if blocks.length == 0 {
		switch_block(blocks, reader) or_return
	}
	blocks.length -= 1
	tree := self.distance_contexts[blocks.type_ * CONTEXTS_PER_DISTANCE_TYPE + min(copy_length - 2, 3)]
	symbol := bit_reader_symbol(reader, tree_group_table(&self.trees[.Distance], tree)) or_return

	if symbol < NUM_SHORT_DISTANCE_CODES {
		short := short_distances[symbol]
		distance = self.distances[(self.last_distance - short.back) & 3] + short.delta
		if distance <= 0 {
			return 0, false, .Corrupt
		}
		return distance, symbol == 0, nil
	}
	symbol -= NUM_SHORT_DISTANCE_CODES
	if symbol < self.num_direct_distances {
		return symbol + 1, false, nil
	}
	symbol -= self.num_direct_distances
	postfix := symbol & (1 << self.distance_postfix - 1)
	half := symbol >> self.distance_postfix
	extra_bits := uint(half >> 1 + 1)
	extra := bit_reader_read(reader, extra_bits) or_return
	offset := (2 + half & 1) << extra_bits - 4
	return (offset + extra) << self.distance_postfix + postfix + self.num_direct_distances + 1, false, nil
}

// Copies `length` bytes from `distance` before the ring buffer's position to
// there. The bytes may overlap: what is copied is then copied again.
@(private = "file")
copy_decoded :: proc(self: ^Decoder, distance, length: int) -> (err: Decode_Error) {
	// A copy that overlaps repeats its first `distance` bytes, so it can go on
	// from any multiple of them back that the ring buffer still has.
	back := distance
	for length := length; length > 0; {
		from := (self.pos - back) & (self.ring_size - 1)
		size := min(length, self.ring_size - max(self.pos, from))
		if from < self.pos {
			size = min(size, back)
		}
		if size <= 0 {
			// The metablock is longer than it says.
			return .Corrupt
		}
		copy(self.ring[self.pos:][:size], self.ring[from:][:size])
		self.pos += size
		length -= size
		if self.pos == self.ring_size {
			ring_flush(self) or_return
		}
		if size == back && 2 * back <= self.ring_size {
			back *= 2
		}
	}
	return nil
}
