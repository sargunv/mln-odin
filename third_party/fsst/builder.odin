package mln_third_party_fsst

// Functions and types used for building a `Compressor` from a corpus of text.
//
// This is Algorithm 3 of the FSST Paper
// (https://www.vldb.org/pvldb/vol13/p2649-boncz.pdf).

import "base:intrinsics"
import "base:runtime"
import "core:container/priority_queue"
import "core:slice"

// Bitmap that only works for values up to 512
@(private)
Codes_Bitmap :: struct {
	codes: [8]u64,
}

#assert(size_of(Codes_Bitmap) == 64)

// Set the indicated bit. Must be between 0 and `FSST_CODE_MASK`.
@(private)
codes_bitmap_set :: proc(self: ^Codes_Bitmap, index: int) {
	assert(index <= int(FSST_CODE_MASK), "code cannot exceed 511")

	map_ := index >> 6
	self.codes[map_] |= 1 << (uint(index) % 64)
}

// Check if `index` is present in the bitmap
@(private)
codes_bitmap_is_set :: proc(self: ^Codes_Bitmap, index: int) -> bool {
	assert(index <= int(FSST_CODE_MASK), "code cannot exceed 511")

	map_ := index >> 6
	return self.codes[map_] & (1 << (uint(index) % 64)) != 0
}

// Get all codes set in this bitmap
@(private)
codes_bitmap_codes :: proc(self: ^Codes_Bitmap) -> Codes_Iterator {
	return {inner = self, block = self.codes[0]}
}

// Clear the bitmap of all entries.
@(private)
codes_bitmap_clear :: proc(self: ^Codes_Bitmap) {
	self.codes = {}
}

@(private)
Codes_Iterator :: struct {
	inner:     ^Codes_Bitmap, // Borrowed: valid until the bitmap changes.
	index:     int,
	block:     u64,
	reference: int,
}

@(private)
codes_iterator_next :: proc(self: ^Codes_Iterator) -> (code: u16, ok: bool) {
	// If current is zero, advance to next non-zero block
	for self.block == 0 {
		self.index += 1
		if self.index >= 8 {
			return 0, false
		}
		self.block = self.inner.codes[self.index]
		self.reference = self.index * 64
	}

	// Find the next set bit in the current block.
	position := int(intrinsics.count_trailing_zeros(self.block))
	next_code := self.reference + position

	if next_code >= 511 {
		return 0, false
	}

	// The next iteration will calculate with reference to the returned code + 1
	self.reference = next_code + 1
	self.block = 0 if position == 63 else self.block >> (1 + uint(position))

	return u16(next_code), true
}

@(private = "file")
Counter :: struct {
	// Frequency count for each code.
	counts1:     [dynamic]int, // Owned.

	// Frequency count for each code-pair.
	counts2:     [dynamic]int, // Owned.

	// Bitmap index for codes that appear in counts1
	code1_index: Codes_Bitmap,

	// Bitmap index of pairs that have been set: the codes of
	// `pair_index[code1]` are all those that follow `code1`.
	pair_index:  [dynamic]Codes_Bitmap, // Owned.
	allocator:   runtime.Allocator,
}

@(private = "file")
COUNTS1_SIZE :: int(FSST_CODE_MASK + 1)

// One extra row at the end lets the first iteration write into the counters
// without a branch.
@(private = "file")
COUNTS2_SIZE :: COUNTS1_SIZE * COUNTS1_SIZE

// Returns memory from `allocator`; free with `counter_destroy`.
@(private = "file")
counter_make :: proc(allocator := context.allocator) -> Counter {
	// All accesses to the counts go through the bitmaps, so no count is read
	// before it is written.
	return {
		counts1 = make([dynamic]int, COUNTS1_SIZE, allocator),
		counts2 = make([dynamic]int, COUNTS2_SIZE, allocator),
		pair_index = make([dynamic]Codes_Bitmap, COUNTS1_SIZE, allocator),
		allocator = allocator,
	}
}

@(private = "file")
counter_record_count1 :: proc(self: ^Counter, code1: u16) {
	// If not set, we want to start at one.
	base := self.counts1[code1] if codes_bitmap_is_set(&self.code1_index, int(code1)) else 0

	self.counts1[code1] = base + 1
	codes_bitmap_set(&self.code1_index, int(code1))
}

@(private = "file")
counter_record_count2 :: proc(self: ^Counter, code1: u16, code2: u16) {
	assert(code1 == FSST_CODE_MASK || codes_bitmap_is_set(&self.code1_index, int(code1)))
	assert(codes_bitmap_is_set(&self.code1_index, int(code2)))

	idx := int(code1) * COUNTS1_SIZE + int(code2)
	if codes_bitmap_is_set(&self.pair_index[code1], int(code2)) {
		self.counts2[idx] += 1
	} else {
		self.counts2[idx] = 1
	}
	codes_bitmap_set(&self.pair_index[code1], int(code2))
}

@(private = "file")
counter_count1 :: proc(self: ^Counter, code1: u16) -> int {
	assert(codes_bitmap_is_set(&self.code1_index, int(code1)))

	return self.counts1[code1]
}

@(private = "file")
counter_count2 :: proc(self: ^Counter, code1: u16, code2: u16) -> int {
	assert(codes_bitmap_is_set(&self.code1_index, int(code1)))
	assert(codes_bitmap_is_set(&self.code1_index, int(code2)))
	assert(codes_bitmap_is_set(&self.pair_index[code1], int(code2)))

	return self.counts2[int(code1) * COUNTS1_SIZE + int(code2)]
}

// Returns an ordered iterator over the codes that were recorded with
// `counter_record_count1`.
@(private = "file")
counter_first_codes :: proc(self: ^Counter) -> Codes_Iterator {
	return codes_bitmap_codes(&self.code1_index)
}

// Returns an iterator over the codes that have been observed
// to follow `code1`.
//
// This is the set of all values `code2` where there was
// previously a call to `counter_record_count2(code1, code2)`.
@(private = "file")
counter_second_codes :: proc(self: ^Counter, code1: u16) -> Codes_Iterator {
	return codes_bitmap_codes(&self.pair_index[code1])
}

// Clear the counters.
// Note that this just touches the bitmaps and sets them all to invalid.
@(private = "file")
counter_clear :: proc(self: ^Counter) {
	codes_bitmap_clear(&self.code1_index)
	for &index in self.pair_index {
		codes_bitmap_clear(&index)
	}
}

// Frees the counts.
@(private = "file")
counter_destroy :: proc(self: ^Counter) {
	delete(self.counts1)
	delete(self.counts2)
	delete(self.pair_index)
	self^ = {}
}

// Entrypoint for building a new `Compressor`.
//
// Free with `compressor_builder_destroy`, unless `compressor_builder_build`
// took it.
@(private)
Compressor_Builder :: struct {
	// Table mapping codes to symbols.
	//
	// The entries 0-255 are setup in some other way here
	symbols:        [dynamic]Symbol, // Owned.

	// The number of entries in the symbol table that have been populated, not counting
	// the escape values.
	n_symbols:      u8,

	// Counts for number of symbols of each length.
	//
	// `len_histogram[len-1]` = count of the symbols of length `len`.
	len_histogram:  [8]u8,

	// Inverted index mapping 1-byte symbols to codes.
	//
	// This is only used for building, not used by the final `Compressor`.
	codes_one_byte: [dynamic]Code, // Owned.

	// Inverted index mapping 2-byte symbols to codes
	codes_two_byte: [dynamic]Code, // Owned.

	// Lossy perfect hash table for looking up codes to symbols that are 3 bytes or more
	lossy_pht:      Lossy_PHT, // Owned.
	allocator:      runtime.Allocator,
}

// Create a new builder.
//
// Returns memory from `allocator`; free with `compressor_builder_destroy`.
@(private)
compressor_builder_make :: proc(allocator := context.allocator) -> Compressor_Builder {
	table := Compressor_Builder {
		symbols        = make([dynamic]Symbol, 511, allocator),
		codes_two_byte = make([dynamic]Code, 0, 65_536, allocator),
		codes_one_byte = make([dynamic]Code, 0, 512, allocator),
		lossy_pht      = lossy_pht_make(allocator),
		allocator      = allocator,
	}

	// Populate the escape byte entries.
	for byte in 0 ..= 255 {
		table.symbols[byte] = symbol_from_u8(u8(byte))
	}

	// Fill codes_one_byte with pseudocodes for each byte.
	for byte in 0 ..= 255 {
		// Push pseudocode for single-byte escape.
		append(&table.codes_one_byte, code_for_escape(u8(byte)))
	}

	// Fill codes_two_byte with pseudocode of first byte.
	//
	// The pseudocode only depends on the low byte of the index, so the 65,536
	// entries are 256 copies of the 256-entry `codes_one_byte` row we just
	// built.
	for _ in 0 ..< 256 {
		append(&table.codes_two_byte, ..table.codes_one_byte[:])
	}

	return table
}

// Attempt to insert a new symbol at the end of the table.
//
// Returns true if the symbol was inserted successfully, or false if it
// conflicted with an existing symbol. Also false, inserting nothing, when the
// table is already full, or `len_` is not the symbol's length.
@(private)
compressor_builder_insert :: proc(self: ^Compressor_Builder, symbol: Symbol, len_: int) -> bool {
	if self.n_symbols >= 255 {
		return false
	}
	if len_ != symbol_len(symbol) {
		return false
	}

	switch len_ {
	case 1:
		// byteCodes
		self.codes_one_byte[u8(symbol)] = code_for_symbol_building(self.n_symbols, 1)
	case 2:
		// shortCodes
		self.codes_two_byte[u16(symbol)] = code_for_symbol_building(self.n_symbols, 2)
	case:
		// Symbols of 3 or more bytes go into the hash table
		if !lossy_pht_insert(&self.lossy_pht, symbol, len_, self.n_symbols) {
			return false
		}
	}

	// Increment length histogram.
	self.len_histogram[len_ - 1] += 1

	// Insert successfully stored symbol at end of the symbol table
	// Note the rescaling from range [0-254] -> [256, 510].
	self.symbols[256 + int(self.n_symbols)] = symbol
	self.n_symbols += 1
	return true
}

// Clear all set items from the compressor.
//
// This is considerably faster than building a new Compressor from scratch for each
// iteration of the `train` loop.
@(private = "file")
compressor_builder_clear :: proc(self: ^Compressor_Builder) {
	// Eliminate every observed code from the table.
	for code in 0 ..< (256 + int(self.n_symbols)) {
		symbol := self.symbols[code]
		switch symbol_len(symbol) {
		case 1:
			// Reset the entry from the codes_one_byte array.
			self.codes_one_byte[u8(symbol)] = code_for_escape(u8(symbol))
		case 2:
			// Reset the entry from the codes_two_byte array.
			self.codes_two_byte[u16(symbol)] = code_for_escape(u8(symbol))
		case:
			// Clear the hashtable entry
			lossy_pht_remove(&self.lossy_pht, symbol)
		}
	}

	// Reset len histogram
	self.len_histogram = {}
	self.n_symbols = 0
}

// Finalizing the table is done once building is complete to prepare for
// efficient compression.
//
// When we finalize the table, the following modifications are made in-place:
//
// - The codes are renumbered so that all symbols are ordered by length (order
//   23456781). During this process, the two byte symbols are separated into a
//   byte_lim and a suffix_lim, so we know that we don't need to check the
//   suffix limitations instead.
// - The 1-byte symbols index is merged into the 2-byte symbols index to allow
//   for use of only a single index in front of the hash table.
//
// Returns the `suffix_lim`, which is the index of the two-byte code before
// where we know there are no longer suffixes in the symbol table, and the
// length of each symbol.
@(private = "file")
compressor_builder_finalize :: proc(self: ^Compressor_Builder) -> (suffix_lim: u8, symbol_lengths: [255]u8) {
	// Create a cumulative sum of each of the elements of the input line numbers.
	// Do a map that includes the previously seen value as well.
	// Regroup symbols based on their lengths.
	// Space at the end of the symbol table reserved for the one-byte codes.
	byte_lim := self.n_symbols - self.len_histogram[0]

	// Start code for each length.
	// Length 1: at the end of symbol table.
	// Length 2: starts at 0. Split into before/after suffixLim.
	codes_by_length: [8]u8
	codes_by_length[0] = byte_lim

	// codes for lengths 3..=8 start where the previous ones end.
	for i in 1 ..< 7 {
		codes_by_length[i + 1] = codes_by_length[i] + self.len_histogram[i]
	}

	// no_suffix_code is the lowest code for a symbol that does not have a longer 3+ byte
	// suffix in the table.
	// This value starts at 0 and extends up.
	no_suffix_code: u8 = 0

	// The codes that do not have a suffix begin just before the range of the 3-byte codes.
	has_suffix_code := codes_by_length[2]

	// Assign each symbol a new code ordered by lengths, in the order
	// 2(no suffix) | 2 (suffix) | 3 | 4 | 5 | 6 | 7 | 8 | 1
	new_codes: [FSST_CODE_BASE]u8

	// A slot of `codes_two_byte` and the new code that claims it.
	Two_Byte_Slot :: struct {
		slot: u16,
		code: u8,
	}

	// The `codes_two_byte` slots claimed by a two-byte symbol, recorded in
	// old-code (i.e. insertion) order. Replaying them in that order below lets
	// the last write win in the case where the same two-byte symbol was
	// inserted more than once.
	two_byte_slots: [FSST_CODE_BASE]Two_Byte_Slot
	n_two_byte_slots := 0

	for i in 0 ..< int(self.n_symbols) {
		symbol := self.symbols[256 + i]
		len_ := symbol_len(symbol)
		if len_ == 2 {
			has_suffix := false
			for other, k in self.symbols[FSST_CODE_BASE:] {
				if i != k && u16(symbol) == u16(other) {
					has_suffix = true
					break
				}
			}

			if has_suffix {
				// Symbols that have a longer suffix are inserted at the end of the 2-byte range
				has_suffix_code -= 1
				new_codes[i] = has_suffix_code
			} else {
				// Symbols that do not have a longer suffix are inserted at the start of
				// the 2-byte range.
				new_codes[i] = no_suffix_code
				no_suffix_code += 1
			}

			two_byte_slots[n_two_byte_slots] = Two_Byte_Slot{u16(symbol), new_codes[i]}
			n_two_byte_slots += 1
		} else {
			// Assign new code based on the next code available for the given length symbol
			new_codes[i] = codes_by_length[len_ - 1]
			codes_by_length[len_ - 1] += 1
		}

		// Write the symbol into the front half of the symbol table.
		// We are reusing the space that was previously occupied by escapes.
		self.symbols[new_codes[i]] = symbol
	}

	// Truncate the symbol table to only include the "true" symbols.
	resize(&self.symbols, int(FSST_CODE_BASE) - 1)

	// Rewrite the codes_one_byte table to point at the new code values.
	// Replace pseudocodes with escapes.
	for &code in self.codes_one_byte {
		if code_extended_code(code) >= FSST_CODE_BASE {
			code = code_for_symbol(new_codes[u8(code)], 1)
		} else {
			// After finalize: codes_one_byte contains the unused value
			code = CODE_UNUSED
		}
	}

	// Rewrite the codes_two_byte table to point at the new code values. Replace
	// pseudocodes with escapes.
	//
	// A slot holds a symbol code if and only if some two-byte symbol was
	// inserted with that slot as its bytes; every other slot falls back to the
	// one-byte code for its low byte. Rather than visiting all 65,536 slots,
	// bulk-copy the (already rewritten) `codes_one_byte` row 256 times and then
	// patch the at most 255 symbol slots.
	clear(&self.codes_two_byte)
	for _ in 0 ..< 256 {
		append(&self.codes_two_byte, ..self.codes_one_byte[:])
	}
	for pair in two_byte_slots[:n_two_byte_slots] {
		self.codes_two_byte[pair.slot] = code_for_symbol(pair.code, 2)
	}

	// Reset values in the hash table as well.
	lossy_pht_renumber(&self.lossy_pht, new_codes[:])

	// Pre-compute the lengths
	for symbol, i in self.symbols {
		symbol_lengths[i] = u8(symbol_len(symbol))
	}

	return has_suffix_code, symbol_lengths
}

// Build into the final hash table.
//
// Takes ownership of `builder`. Returns memory from the builder's allocator;
// free with `compressor_destroy`.
@(private)
compressor_builder_build :: proc(builder: Compressor_Builder) -> Compressor {
	builder := builder
	// finalize the symbol table by inserting the codes_twobyte values into
	// the relevant parts of the `codes_onebyte` set.

	has_suffix_code, lengths := compressor_builder_finalize(&builder)

	compressor := Compressor {
		lengths         = lengths,
		n_symbols       = builder.n_symbols,
		has_suffix_code = has_suffix_code,
		codes_two_byte  = builder.codes_two_byte,
		lossy_pht       = builder.lossy_pht,
		allocator       = builder.allocator,
	}
	// `compressor_builder_finalize` left 255 symbols.
	copy(compressor.symbols[:], builder.symbols[:])

	builder.codes_two_byte = nil
	builder.lossy_pht = {}
	compressor_builder_destroy(&builder)
	return compressor
}

// Frees the builder's tables.
@(private)
compressor_builder_destroy :: proc(self: ^Compressor_Builder) {
	delete(self.symbols)
	delete(self.codes_one_byte)
	delete(self.codes_two_byte)
	lossy_pht_destroy(&self.lossy_pht)
	self^ = {}
}

// The number of generations used for training. This is taken from the FSST paper
// (https://www.vldb.org/pvldb/vol13/p2649-boncz.pdf).
@(private = "file")
GENERATIONS :: [5]int{8, 38, 68, 98, 128}

@(private = "file")
FSST_SAMPLETARGET :: 1 << 14
@(private = "file")
FSST_SAMPLELINE :: 512

// Create a sample from a set of strings in the input: a list of subranges of
// the input strings `str_in`.
//
// Returns memory from `allocator` (the slices borrow `str_in`'s strings); free
// it with `delete(list, allocator)`.
@(private = "file")
make_sample :: proc(str_in: [][]u8, tot_size: int, allocator := context.allocator) -> [][]u8 {
	if tot_size < FSST_SAMPLETARGET {
		return slice.clone(str_in, allocator)
	}

	sample := make([dynamic][]u8, allocator)
	sample_rnd := fsst_hash(4637947)
	sample_size := 0

	for sample_size < FSST_SAMPLETARGET {
		sample_rnd = fsst_hash(sample_rnd)
		line_nr := int(sample_rnd % u64(len(str_in)))

		// Find the first non-empty chunk starting at line_nr, wrapping around if
		// necessary.
		line: []u8
		for i in 0 ..< len(str_in) {
			line = str_in[(line_nr + i) % len(str_in)]
			if len(line) != 0 {
				break
			}
		}
		if len(line) == 0 {
			break
		}

		chunks := 1 + ((len(line) - 1) / FSST_SAMPLELINE)
		sample_rnd = fsst_hash(sample_rnd)
		chunk := FSST_SAMPLELINE * int(sample_rnd % u64(chunks))

		len_ := min(FSST_SAMPLELINE, len(line) - chunk)

		append(&sample, line[chunk:chunk + len_])
		sample_size += len_
	}

	return sample[:]
}

// Hash function used in various components of the library.
@(private)
fsst_hash :: proc(value: u64) -> u64 {
	return (value * 2971215073) ~ (value >> 15)
}

// Build and train a `Compressor` from a sample corpus of text.
//
// This function implements the generational algorithm described in the FSST paper
// (https://www.vldb.org/pvldb/vol13/p2649-boncz.pdf) Section 4.3. Starting with an empty
// symbol table, it iteratively compresses the corpus, then attempts to merge symbols when
// doing so would yield better compression than leaving them unmerged. The resulting table
// will have at most 255 symbols (the 256th symbol is reserved for the escape code).
//
// Returns memory from `allocator`; free with `compressor_destroy`.
compressor_train :: proc(values: [][]u8, allocator := context.allocator) -> Compressor {
	builder := compressor_builder_make(allocator)

	if len(values) == 0 {
		return compressor_builder_build(builder)
	}

	counters := counter_make(allocator)
	defer counter_destroy(&counters)
	// The greatest candidate pops first.
	pqueue: priority_queue.Priority_Queue(Candidate)
	_ = priority_queue.init(&pqueue, candidate_greater, priority_queue.default_swap_proc(Candidate), 65_536, allocator)
	defer priority_queue.destroy(&pqueue)

	tot_size := 0
	for s in values {
		tot_size += len(s)
	}
	sampled := tot_size >= FSST_SAMPLETARGET
	sample := make_sample(values, tot_size, allocator)
	defer delete(sample, allocator)
	for sample_frac in GENERATIONS {
		for line, i in sample {
			if sample_frac < 128 && int(fsst_hash(u64(i)) & 127) > sample_frac {
				continue
			}

			compressor_builder_compress_count(&builder, line, &counters)
		}

		// Clear the heap before we use it again
		priority_queue.clear(&pqueue)
		prune := sample_frac >= 128 && !sampled
		compressor_builder_optimize(&builder, &counters, sample_frac, &pqueue, prune)
		counter_clear(&counters)
	}

	return compressor_builder_build(builder)
}

// Find the longest symbol using the hash table and the codes_one_byte and codes_two_byte indexes.
@(private = "file")
compressor_builder_find_longest_symbol :: proc(self: ^Compressor_Builder, word: u64) -> Code {
	// Probe the hash table first to see if we have a long match
	entry := lossy_pht_lookup(&self.lossy_pht, word)
	ignored_bits := entry.ignored_bits

	// If the entry is valid, return the code
	if !table_entry_is_unused(entry) && compare_masked(word, u64(entry.symbol), ignored_bits) {
		return entry.code
	}

	// Try and match first two bytes
	twobyte := self.codes_two_byte[u16(word)]
	if code_extended_code(twobyte) >= FSST_CODE_BASE {
		return twobyte
	}

	// Fall back to single-byte match
	return self.codes_one_byte[u8(word)]
}

// Compress the text using the current symbol table. Count the code occurrences
// and code-pair occurrences.
//
// NOTE: this is largely an unfortunate amount of copy-paste from
// `compressor_compress_into`, just to make sure we can do all the counting in a
// single pass.
@(private = "file")
compressor_builder_compress_count :: proc(self: ^Compressor_Builder, sample: []u8, counter: ^Counter) {
	if len(sample) == 0 {
		return
	}

	in_ptr := 0

	// `end` will point just after the end of the `plaintext` slice.
	in_end := len(sample)
	in_end_sub8 := in_end - 8

	prev_code: u16 = FSST_CODE_MASK

	for in_ptr < in_end_sub8 {
		// In bounds by the loop condition.
		word := intrinsics.unaligned_load((^u64)(raw_data(sample[in_ptr:][:8])))
		code := compressor_builder_find_longest_symbol(self, word)
		code_u16 := code_extended_code(code)

		// Record the single and pair counts
		counter_record_count1(counter, code_u16)
		counter_record_count2(counter, prev_code, code_u16)

		// Also record the count for just extending by a single byte, but only if
		// the symbol is not itself a single byte.
		if code_len(code) > 1 {
			code_first_byte := u16(u8(self.symbols[code_u16]))
			counter_record_count1(counter, code_first_byte)
			counter_record_count2(counter, prev_code, code_first_byte)
		}

		// The bound is checked in the loop condition before any access is made.
		in_ptr += int(code_len(code))

		prev_code = code_u16
	}

	remaining_bytes := in_end - in_ptr
	if remaining_bytes <= 0 {
		return
	}

	// Load the last `remaining_byte`s of data into a final world. We then replicate the loop above,
	// but shift data out of this word rather than advancing an input pointer and potentially reading
	// unowned memory
	bytes: [8]u8
	// It is safe to read up to remaining_bytes from in_ptr, and remaining_bytes
	// will be <= 8 bytes.
	copy(bytes[:], sample[in_ptr:])
	last_word := u64(transmute(u64le)bytes)

	for remaining_bytes > 0 {
		code := compressor_builder_find_longest_symbol(self, last_word)
		code_u16 := code_extended_code(code)

		// Record the single and pair counts
		counter_record_count1(counter, code_u16)
		counter_record_count2(counter, prev_code, code_u16)

		// Also record the count for just extending by a single byte, but only if
		// the symbol is not itself a single byte.
		if code_len(code) > 1 {
			code_first_byte := u16(u8(self.symbols[code_u16]))
			counter_record_count1(counter, code_first_byte)
			counter_record_count2(counter, prev_code, code_first_byte)
		}

		// Advance our last_word "input pointer" by shifting off the covered values.
		advance := int(code_len(code))
		remaining_bytes -= advance
		last_word = advance_8byte_word(last_word, advance)

		prev_code = code_u16
	}
}

// Using a set of counters and the existing set of symbols, build a new
// set of symbols/codes that optimizes the gain over the distribution in `counter`.
@(private = "file")
compressor_builder_optimize :: proc(
	self: ^Compressor_Builder,
	counters: ^Counter,
	sample_frac: int,
	pqueue: ^priority_queue.Priority_Queue(Candidate),
	prune: bool,
) {
	// Deduplicate candidates by symbol content, combining gains when the same
	// symbol is encountered via different codes. The heap's total order makes
	// the map's iteration order irrelevant.
	candidates := make(map[Symbol]int, 256, self.allocator)
	defer delete(candidates)

	first_codes := counter_first_codes(counters)
	for code1 in codes_iterator_next(&first_codes) {
		symbol1 := self.symbols[code1]
		symbol1_len := symbol_len(symbol1)
		count := counter_count1(counters, code1)

		// From the c++ impl:
		// "improves both compression speed (less candidates), but also quality!!"
		// When pruning (final pass, exact counts), lower the threshold to 1
		// so the pruning check can decide based on cost/benefit.
		min_count := 1 if prune else 5 * sample_frac / 128
		if count < min_count {
			continue
		}

		gain := count * symbol1_len
		// Boost the gain of single-byte symbols, which helps to reduce
		// exception counts.
		if symbol1_len == 1 {
			gain *= 8
		}

		// Add or combine gain for this symbol
		candidates[symbol1] += gain

		// Skip merges on last round, or when symbol cannot be extended.
		if sample_frac >= 128 || symbol1_len == 8 {
			continue
		}

		second_codes := counter_second_codes(counters, code1)
		for code2 in codes_iterator_next(&second_codes) {
			symbol2 := self.symbols[code2]

			// If merging would yield a symbol of length greater than 8, skip.
			if symbol1_len + symbol_len(symbol2) > 8 {
				continue
			}
			new_symbol := symbol_concat(symbol1, symbol2) or_continue // the lengths were checked above
			merged_gain := counter_count2(counters, code1, code2) * symbol_len(new_symbol)

			// Add or combine gain for this merged symbol
			candidates[new_symbol] += merged_gain
		}
	}

	// Transfer deduplicated candidates to the priority queue
	for symbol, gain in candidates {
		priority_queue.push(pqueue, Candidate{symbol = symbol, gain = gain})
	}

	// clear self in advance of inserting the symbols.
	compressor_builder_clear(self)

	// Pop the 255 best symbols.
	n_symbols := 0
	for priority_queue.len(pqueue^) != 0 && n_symbols < 255 {
		candidate := priority_queue.pop(pqueue)
		if prune {
			symbol_len_ := symbol_len(candidate.symbol)
			// undo the 8x single-byte boost
			saves := candidate.gain / 8 if symbol_len_ == 1 else candidate.gain
			if saves <= symbol_len_ + 1 {
				continue
			}
		}
		if compressor_builder_insert(self, candidate.symbol, symbol_len(candidate.symbol)) {
			n_symbols += 1
		}
	}
}

// A candidate for inclusion in a symbol table.
//
// This is really only useful for the `optimize` step of training.
@(private)
Candidate :: struct {
	gain:   int,
	symbol: Symbol,
}

@(private)
candidate_cmp :: proc(self: Candidate, other: Candidate) -> slice.Ordering {
	// The content tie-breaker makes training deterministic regardless of the
	// map's iteration order.
	if order := slice.cmp(self.gain, other.gain); order != .Equal {
		return order
	}
	if order := slice.cmp(symbol_len(self.symbol), symbol_len(other.symbol)); order != .Equal {
		return order
	}
	return slice.cmp(u64(self.symbol), u64(other.symbol))
}

// The `less` of a `priority_queue.Priority_Queue` that pops the greatest
// candidate first.
@(private)
candidate_greater :: proc(a, b: Candidate) -> bool {
	return candidate_cmp(a, b) == .Greater
}
