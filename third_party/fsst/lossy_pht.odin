package mln_third_party_fsst

import "base:runtime"

// Size of the perfect hash table.
//
// NOTE: this differs from the paper, which recommends a 64KB total
// table size. The paper does not account for the fact that most
// vendors split the L1 cache into 32KB of instruction and 32KB of data.
@(private)
HASH_TABLE_SIZE :: 1 << 11

// A single entry in the Lossy Perfect Hash Table (`Lossy_PHT`), after the
// `Symbol` class of Algorithm 4 of the FSST paper
// (https://www.vldb.org/pvldb/vol13/p2649-boncz.pdf).
@(private)
Table_Entry :: struct #align (8) {
	// Symbol, piece of a string, 8 bytes or fewer.
	symbol:       Symbol,

	// Code and associated metadata for the symbol
	code:         Code,

	// Number of ignored bits in `symbol`.
	//
	// This is equivalent to `64 - 8 * code.len()` but is pre-computed to save a few instructions in
	// the compression loop.
	ignored_bits: u16,
}

#assert(size_of(Table_Entry) == 16)

@(private)
table_entry_is_unused :: proc(self: ^Table_Entry) -> bool {
	return self.code == CODE_UNUSED
}

// Lossy Perfect Hash Table implementation for compression.
//
// This implements the "Lossy Perfect Hash Table" described in Section 5 of the
// paper.
//
// It is so-called because `lossy_pht_insert` may fail for a symbol, if another
// symbol is already occupying the slot.
//
// If insertions are made from highest-gain to lowest and from longest-symbol to
// shortest, then we can say that any failed insert is not a big loss, because
// its slot is being held by a higher-gain symbol. This holds, as the builder
// inserts in the pop-order of a max heap.
@(private)
Lossy_PHT :: struct {
	// Hash table slots. Used for strings that are 3 bytes or more.
	slots:     [dynamic]Table_Entry, // Owned.
	allocator: runtime.Allocator,
}

// Construct a new empty lossy perfect hash table
//
// Returns memory from `allocator`; free with `lossy_pht_destroy`.
@(private)
lossy_pht_make :: proc(allocator := context.allocator) -> Lossy_PHT {
	slots := make([dynamic]Table_Entry, HASH_TABLE_SIZE, allocator)
	for &slot in slots {
		slot = {
			code         = CODE_UNUSED,
			ignored_bits = 64,
		}
	}

	return {slots = slots, allocator = allocator}
}

// Try and insert the (symbol, code) pair into the table.
//
// If there is a collision, we keep the current thing and reject the write:
// returns whether the symbol was inserted.
@(private)
lossy_pht_insert :: proc(self: ^Lossy_PHT, symbol: Symbol, len_: int, code: u8) -> bool {
	prefix_3bytes := u64(symbol) & 0xFF_FF_FF
	slot := int(fsst_hash(prefix_3bytes) & (HASH_TABLE_SIZE - 1))
	entry := &self.slots[slot]
	if !table_entry_is_unused(entry) {
		return false
	}
	entry.symbol = symbol
	entry.code = code_for_symbol_building(code, len_)
	entry.ignored_bits = u16(64 - 8 * symbol_len(symbol))
	return true
}

// Given a new code mapping, rewrite the codes into the new code range.
@(private)
lossy_pht_renumber :: proc(self: ^Lossy_PHT, new_codes: []u8) {
	for &slot in self.slots {
		if slot.code != CODE_UNUSED {
			slot.code = code_for_symbol(new_codes[u8(slot.code)], int(code_len(slot.code)))
		}
	}
}

// Remove the symbol from the hashtable, if it exists.
@(private)
lossy_pht_remove :: proc(self: ^Lossy_PHT, symbol: Symbol) {
	prefix_3bytes := u64(symbol) & 0xFF_FF_FF
	slot := int(fsst_hash(prefix_3bytes) & (HASH_TABLE_SIZE - 1))
	self.slots[slot].code = CODE_UNUSED
}

// Borrowed: valid until `self` changes or is destroyed.
@(private)
lossy_pht_lookup :: proc(self: ^Lossy_PHT, word: u64) -> ^Table_Entry {
	prefix_3bytes := word & 0xFF_FF_FF
	slot := int(fsst_hash(prefix_3bytes) & (HASH_TABLE_SIZE - 1))

	// The slot is guaranteed to between [0, HASH_TABLE_SIZE).
	return &self.slots[slot]
}

// Frees the slots.
@(private)
lossy_pht_destroy :: proc(self: ^Lossy_PHT) {
	delete(self.slots)
	self^ = {}
}
