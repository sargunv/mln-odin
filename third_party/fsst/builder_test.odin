#+test
#+private file
package mln_third_party_fsst

import "core:container/priority_queue"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__builder__test__test_candidate_heap_order_is_insertion_order_independent :: proc(t: ^testing.T) {
	testkit.begin(t)
	candidates := [4]Candidate {
		{gain = 10, symbol = symbol_from_slice({'a', 'a', 0, 0, 0, 0, 0, 0})},
		{gain = 10, symbol = symbol_from_slice({'b', 'b', 0, 0, 0, 0, 0, 0})},
		{gain = 10, symbol = symbol_from_slice({'c', 'c', 0, 0, 0, 0, 0, 0})},
		{gain = 10, symbol = symbol_from_slice({'d', 'd', 0, 0, 0, 0, 0, 0})},
	}
	insertion_orders := [4][4]int{{0, 1, 2, 3}, {1, 2, 3, 0}, {2, 3, 0, 1}, {3, 2, 1, 0}}

	pop_sequences: [4][dynamic]Symbol
	for order, n in insertion_orders {
		heap: priority_queue.Priority_Queue(Candidate)
		_ = priority_queue.init(&heap, candidate_greater, priority_queue.default_swap_proc(Candidate))
		defer priority_queue.destroy(&heap)
		for index in order {
			priority_queue.push(&heap, candidates[index])
		}
		pop_sequences[n] = make([dynamic]Symbol, context.temp_allocator)
		for priority_queue.len(heap) != 0 {
			candidate := priority_queue.pop(&heap)
			append(&pop_sequences[n], candidate.symbol)
		}
	}

	for &sequence in pop_sequences[1:] {
		testing.expect(t, slice.equal(sequence[:], pop_sequences[0][:]))
	}
}

@(test)
port__builder__test__test_builder :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Train a Compressor on the toy string
	text := transmute([]u8)string("hello hello hello hello hello")

	// count of 5 is the cutoff for including a symbol in the table.
	table := compressor_train({text, text, text, text, text})
	defer compressor_destroy(&table)

	// Use the table to compress a string, see the values
	compressed := compressor_compress(&table, text)

	// Ensure that the compressed string has no escape bytes
	all_codes := true
	for b in compressed {
		if b == ESCAPE_CODE {
			all_codes = false
		}
	}
	testing.expect(t, all_codes)
	delete(compressed)

	// Ensure that we can compress a string with no values seen at training time, with escape bytes
	compressed = compressor_compress(&table, transmute([]u8)string("xyz123"))
	defer delete(compressed)
	expected := []u8 {
		ESCAPE_CODE,
		'x',
		ESCAPE_CODE,
		'y',
		ESCAPE_CODE,
		'z',
		ESCAPE_CODE,
		'1',
		ESCAPE_CODE,
		'2',
		ESCAPE_CODE,
		'3',
	}
	testing.expect(t, slice.equal(compressed[:], expected))
}

@(test)
port__builder__test__test_bitmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	collect :: proc(m: ^Codes_Bitmap) -> []u16 {
		codes := make([dynamic]u16, context.temp_allocator)
		it := codes_bitmap_codes(m)
		for code in codes_iterator_next(&it) {
			append(&codes, code)
		}
		return codes[:]
	}

	m := Codes_Bitmap{}
	codes_bitmap_set(&m, 10)
	codes_bitmap_set(&m, 100)
	codes_bitmap_set(&m, 500)

	codes := collect(&m)
	testing.expect(t, slice.equal(codes, []u16{10, 100, 500}))

	// empty case
	m = Codes_Bitmap{}
	testing.expect(t, len(collect(&m)) == 0)

	// edge case: first bit in each block is set
	m = Codes_Bitmap{}
	for i in 0 ..< 8 {
		codes_bitmap_set(&m, 64 * i)
	}
	expected := make([dynamic]u16, context.temp_allocator)
	for i in u16(0) ..< 8 {
		append(&expected, 64 * i)
	}
	testing.expect(t, slice.equal(collect(&m)[:], expected[:]))

	// Full bitmap case. There are only 512 values, so test them all
	m = Codes_Bitmap{}
	for i in 0 ..< 512 {
		codes_bitmap_set(&m, i)
	}
	clear(&expected)
	for i in u16(0) ..< 511 {
		append(&expected, i)
	}
	testing.expect(t, slice.equal(collect(&m)[:], expected[:]))
}

// A code past the bitmap fails an `assert`, which ends the process, so the test
// reruns itself in a child process that sets bit 512 and checks that the child
// died with that message.
@(test)
port__builder__test__test_bitmap_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		m := Codes_Bitmap{}
		codes_bitmap_set(&m, 512)
		return
	}
	if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic") {
		return
	}
	run, ok := testkit.child_run(t, {"port__builder__test__test_bitmap_invalid"})
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
	testing.expectf(t, strings.contains(run.output, "code cannot exceed"), "the child printed:\n%s", run.output)
}

@(test)
port__builder__test__test_no_duplicate_symbols :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Train on data that is likely to produce duplicate 1-byte and 2-byte candidates.
	text := transmute([]u8)string("aababcabcdabcde")
	corpus := make([dynamic][]u8, context.temp_allocator)
	for _ in 0 ..< 100 {
		append(&corpus, text)
	}
	compressor := compressor_train(corpus[:])
	defer compressor_destroy(&compressor)

	symbols := compressor_symbol_table(&compressor)[0:int(compressor.n_symbols)]
	lengths := compressor_symbol_lengths(&compressor)[0:int(compressor.n_symbols)]

	// Collect all 1-byte symbols and check for duplicates.
	one_byte := make([dynamic]u8, context.temp_allocator)
	for sym, i in symbols {
		if lengths[i] == 1 {
			append(&one_byte, u8(sym))
		}
	}
	one_byte_sorted := slice.clone(one_byte[:], context.temp_allocator)
	slice.sort(one_byte_sorted)
	one_byte_sorted = slice.unique(one_byte_sorted)
	testing.expectf(t, len(one_byte) == len(one_byte_sorted), "duplicate 1-byte symbols found")

	// Collect all 2-byte symbols and check for duplicates.
	two_byte := make([dynamic]u16, context.temp_allocator)
	for sym, i in symbols {
		if lengths[i] == 2 {
			append(&two_byte, u16(sym))
		}
	}
	two_byte_sorted := slice.clone(two_byte[:], context.temp_allocator)
	slice.sort(two_byte_sorted)
	two_byte_sorted = slice.unique(two_byte_sorted)
	testing.expectf(t, len(two_byte) == len(two_byte_sorted), "duplicate 2-byte symbols found")
}
