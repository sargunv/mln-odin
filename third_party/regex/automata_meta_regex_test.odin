#+test
#+private file
package mln_third_party_regex

import "core:strings"
import "core:testing"

import "mln:support/testkit"

// A pattern that ends in a literal finds an overlapping candidate once.
@(test)
port__meta__regex__tests__regression_suffix_literal_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := META_BUILDER_DEFAULT
	re, err := meta_builder_build(&b, "[a-zA-Z]+ing")
	defer meta_regex_destroy(&re)
	if err != nil {
		text := strings.builder_make(context.temp_allocator)
		meta_error_build_error_format(&text, err)
		testing.fail_now(t, strings.to_string(text))
	}
	count := 0
	it := meta_regex_find_iter(&re, input_make("tingling"))
	for _ in find_matches_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 1)
}

// More slots than the regex has, on a short haystack and a long one.
@(test)
port__meta__suite__too_many_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := META_BUILDER_DEFAULT
	re, err := meta_builder_build(&b, `\A(.*?)z`)
	defer meta_regex_destroy(&re)
	testing.expect(t, err == nil)
	for length in ([]int{3, 400_000}) {
		haystack := strings.concatenate(
			{strings.repeat("y", length, context.temp_allocator), "z"},
			context.temp_allocator,
		)
		slots: [32]Non_Max_Usize
		input := input_make(haystack)
		testing.expect_value(t, meta_regex_search_slots(&re, &input, slots[:]), Maybe(Pattern_ID)(Pattern_ID(0)))
		expected := [4]Non_Max_Usize {
			non_max_usize_make(0),
			non_max_usize_make(length + 1),
			non_max_usize_make(0),
			non_max_usize_make(length),
		}
		for slot, i in slots {
			testing.expect_value(t, slot, expected[i] if i < len(expected) else 0)
		}
	}
}
