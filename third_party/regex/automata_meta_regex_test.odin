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
