package mln_third_party_mlt_core

import "base:intrinsics"
import "core:mem"

import "mln:support"

// A corpus and where each of its strings ends, every end checked to fall on a character boundary.
@(private)
String_Table :: struct {
	// Borrows the tile bytes unless `corpus_owned` is set, when `allocator`
	// owns it.
	corpus:       string,
	corpus_owned: bool,
	ends:         [dynamic]u32,
	allocator:    mem.Allocator,
}

// Frees what the table owns.
@(private)
string_table_destroy :: proc(self: ^String_Table) {
	if self.corpus_owned {
		delete(self.corpus, self.allocator)
	}
	delete(self.ends)
	self^ = {}
}

@(private, require_results)
string_table_len :: #force_inline proc(self: ^String_Table) -> int {
	return len(self.ends)
}

// The string of `entry`, or `ok = false` past the last entry.
//
// Borrowed: a view of the corpus.
@(private, require_results)
string_table_get :: #force_inline proc(self: ^String_Table, entry: int) -> (value: string, ok: bool) {
	if entry < 0 || entry >= len(self.ends) {
		return "", false
	}
	start := self.ends[entry - 1] if entry > 0 else 0
	return self.corpus[start:self.ends[entry]], true
}

// One entry per length in `lengths`, each end checked against `corpus`.
//
// With `presence`, a row whose bit is unset takes no length and gets an empty entry.
//
// Takes ownership of `corpus` when `corpus_owned`, from `allocator`; it is
// freed on failure. Returns memory from `allocator`; free it with
// `string_table_destroy`.
@(private)
string_table_decode :: proc(
	corpus: string,
	corpus_owned: bool,
	lengths: []u32,
	presence: ^Bit_Slice,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	table: String_Table,
	err: Mlt_Error,
) {
	table = String_Table {
		corpus       = corpus,
		corpus_owned = corpus_owned,
		allocator    = allocator,
	}
	defer if err != nil {
		string_table_destroy(&table)
	}
	table.ends = decoder_alloc(u32, dec, presence.len if presence != nil else len(lengths), allocator) or_return
	end := u32(0)
	if presence == nil {
		for len_, i in lengths {
			end = next_end(corpus, i, end, len_) or_return
			append(&table.ends, end)
		}
		return table, nil
	}
	next := 0
	for i in 0 ..< presence.len {
		if bit_slice_get(presence, i) or_else false {
			if next >= len(lengths) {
				return table, presence_mismatch(presence, len(lengths))
			}
			end = next_end(corpus, i, end, lengths[next]) or_return
			next += 1
		}
		append(&table.ends, end)
	}
	if next < len(lengths) {
		return table, presence_mismatch(presence, len(lengths))
	}
	return table, nil
}

// The end of entry `index`, `len_` bytes after `end`, rejected past `corpus` or inside one of its characters.
@(private = "file")
next_end :: #force_inline proc(corpus: string, index: int, end: u32, len_: u32) -> (next: u32, err: Mlt_Error) {
	sum, overflow := intrinsics.overflow_add(end, len_)
	next = maybe_or_overflow(sum, !overflow) or_return
	if support.is_char_boundary(corpus, int(next)) {
		return next, nil
	}
	if int(next) > len(corpus) {
		return 0, Mlt_Error_String_Past_Corpus{index, next, len(corpus)}
	}
	return 0, Mlt_Error_String_Splits_Char{index, next}
}

// One code per row, each checked against this table, and `PARSED_STRINGS_NULL_CODE` where `presence` is unset.
//
// Takes ownership of `codes`, which is freed on failure. Free the rows with
// `delete`.
@(private)
string_table_row_codes :: proc(
	self: ^String_Table,
	codes: [dynamic]u32,
	presence: ^Bit_Slice,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	rows: [dynamic]u32,
	err: Mlt_Error,
) {
	entries := string_table_len(self)
	if presence == nil {
		for code in codes {
			if int(code) >= entries {
				delete(codes)
				return nil, Mlt_Error_Dict_Index_Out_Of_Bounds{code, entries}
			}
		}
		return codes, nil
	}
	defer delete(codes)
	rows = decoder_alloc(u32, dec, presence.len, allocator) or_return
	defer if err != nil {
		delete(rows)
		rows = nil
	}
	next := 0
	for i in 0 ..< presence.len {
		if !(bit_slice_get(presence, i) or_else false) {
			append(&rows, PARSED_STRINGS_NULL_CODE)
			continue
		}
		if next >= len(codes) {
			return rows, presence_mismatch(presence, len(codes))
		}
		code := codes[next]
		next += 1
		if int(code) >= entries {
			return rows, Mlt_Error_Dict_Index_Out_Of_Bounds{code, entries}
		}
		append(&rows, code)
	}
	if next < len(codes) {
		return rows, presence_mismatch(presence, len(codes))
	}
	return rows, nil
}

// The error of a column whose presence does not mark as many rows as it has values.
@(private = "file")
presence_mismatch :: proc(presence: ^Bit_Slice, values: int) -> Mlt_Error {
	return Mlt_Error_Presence_Value_Count_Mismatch{bit_slice_count_ones(presence, presence.len), values}
}
