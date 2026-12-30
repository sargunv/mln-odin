#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

expect_triangles :: proc(t: ^testing.T, symbols, cycles, expected: []u32, loc := #caller_location) {
	d := decoder_default()
	defer decoder_destroy(&d)
	triangles, err := decode_trees(symbols, cycles, &d)
	defer delete(triangles)
	testing.expectf(t, err == nil, "%s", error_text(err), loc = loc)
	testing.expectf(t, slice.equal(triangles[:], expected), "%v", triangles, loc = loc)
}

@(test)
port__codecs__tri__tests__fan_with_a_hole_bridge_decodes :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_triangles(t, {2, 2, 1, 0, 0}, {0, 1, 2, 3, 5, 4, 6, 7, 8}, {0, 1, 2, 0, 2, 3, 0, 3, 4, 4, 3, 5, 6, 7, 8})
}

@(test)
port__codecs__tri__tests__spec_example_decodes :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_triangles(
		t,
		{0, 2, 1, 1, 2, 1, 0, 0},
		{0, 2, 1, 3, 6, 8, 7, 6, 3, 5, 4, 9, 11, 10},
		{0, 2, 1, 3, 6, 8, 3, 8, 4, 4, 8, 5, 5, 8, 7, 5, 7, 3, 3, 7, 6, 9, 11, 10},
	)
}

@(test)
port__codecs__tri__tests__no_symbols_decode_to_no_triangles :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_triangles(t, {}, {}, {})
}

@(test)
port__codecs__tri__tests__a_comb_of_100_two_child_triangles_outgrows_the_starting_stacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	symbols: [201]u32
	for &symbol in symbols[:100] {
		symbol = 3
	}
	cycles: [203]u32
	for &vertex, i in cycles {
		vertex = u32(i)
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	triangles, err := decode_trees(symbols[:], cycles[:], &d)
	defer delete(triangles)
	testing.expectf(t, err == nil, "%s", error_text(err))
	testing.expect_value(t, len(triangles), 201 * 3)
}

@(test)
port__codecs__tri__tests__decoding_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_trees({0}, {0, 1, 2}, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%s", error_text(err))
}

@(test)
port__codecs__tri__tests__every_input_of_up_to_6_symbols_decodes_three_indices_per_symbol_or_errs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	inputs := 1
	for symbol_count in 0 ..= 6 {
		for digits in 0 ..< inputs {
			symbols: [6]u32
			rest := digits
			for i in 0 ..< symbol_count {
				symbols[i] = u32(rest % 5)
				rest /= 5
			}
			cycles := [11]u32{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
			for cycle_count in 0 ..< symbol_count + 5 {
				d := decoder_default()
				defer decoder_destroy(&d)
				triangles, err := decode_trees(symbols[:symbol_count], cycles[:cycle_count], &d)
				if err != nil {
					continue
				}
				testing.expect_value(t, len(triangles), symbol_count * 3)
				delete(triangles)
			}
		}
		inputs *= 5
	}
}

@(test)
port__codecs__tri__tests__malformed_trees_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_malformed :: proc(t: ^testing.T, name: string, symbols, cycles: []u32, reason: string) {
		d := decoder_default()
		defer decoder_destroy(&d)
		_, err := decode_trees(symbols, cycles, &d)
		e, ok := err.(Mlt_Error_Malformed_Triangles)
		testing.expectf(t, ok && string(e) == reason, "%s: %s", name, error_text(err))
	}
	expect_malformed(t, "symbol above 3", {4}, {0, 1, 2}, "symbol above 3")
	expect_malformed(t, "symbols end inside a tree", {1}, {0, 1, 2, 3}, "symbols end inside a tree")
	expect_malformed(t, "cycles end before the root edge", {0}, {0}, "cycles end inside a tree")
	expect_malformed(t, "cycles end inside a tree", {0}, {0, 1}, "cycles end inside a tree")
	expect_malformed(t, "cycles too long", {0}, {0, 1, 2, 3}, "cycles hold more entries than the trees take")
	expect_malformed(t, "cycles without symbols", {}, {0, 1, 2}, "cycles hold more entries than the trees take")
}
