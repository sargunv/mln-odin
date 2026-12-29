#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// Free with `present_values_destroy`.
sparse :: proc(pattern: []bool) -> Present_Values(u8) {
	bytes := make([]u8, (len(pattern) + 7) / 8)
	values := make([dynamic]u8)
	for present, idx in pattern {
		if present {
			bytes[idx >> 3] |= u8(1) << uint(idx & 7)
			append(&values, u8(idx))
		}
	}
	bits := Bit_Slice {
		bytes     = bytes,
		len       = len(pattern),
		owned     = true,
		allocator = context.allocator,
	}
	return present_values_with_bits(bits, values)
}

// In temp memory.
expected :: proc(pattern: []bool) -> []Maybe(u8) {
	out := make([dynamic]Maybe(u8), context.temp_allocator)
	for p, idx in pattern {
		append(&out, Maybe(u8)(u8(idx)) if p else nil)
	}
	return out[:]
}

iter_of :: proc(values: ^Present_Values(u8)) -> Presence_Opt_Iter(u8) {
	return present_values_iter_optional(values)
}

// What the iterator yields from the back, in temp memory.
collect_rev :: proc(iter: ^Presence_Opt_Iter(u8)) -> []Maybe(u8) {
	out := make([dynamic]Maybe(u8), context.temp_allocator)
	for value in presence_opt_iter_next_back(iter) {
		append(&out, value)
	}
	return out[:]
}

get_maybe :: proc(presence: ^Present_Values(u8), idx: int) -> Maybe(u8) {
	if value, ok := present_values_get(presence, idx); ok {
		return value
	}
	return nil
}

iter_optional_runs_backwards :: proc(t: ^testing.T, pattern: []bool) {
	presence := sparse(pattern)
	defer present_values_destroy(&presence)
	want := expected(pattern)

	iter := present_values_iter_optional(&presence)
	got := collect(&iter)
	testing.expectf(t, maybe_slices_equal(got, want), "%v != %v", got, want)
	assert_size_hint_exact(t, want, iter_of, &presence)

	back_iter := present_values_iter_optional(&presence)
	back := collect_rev(&back_iter)
	slice.reverse(back)
	testing.expectf(t, maybe_slices_equal(back, want), "%v != %v", back, want)
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards(t, {})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_2_single_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards(t, {true})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_3_single_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards(t, {false})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_4_alternating :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards(t, {true, false, true, false, true})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_5_leading_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards(t, {false, false, true, true, false, true, false})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_6_all_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	pattern := [9]bool {
		0 ..< 9 = true,
	}
	iter_optional_runs_backwards(t, pattern[:])
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_7_all_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	pattern := [9]bool {
		0 ..< 9 = false,
	}
	iter_optional_runs_backwards(t, pattern[:])
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards__case_8_spans_two_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards(t, {true, false, true, true, false, false, true, false, true, true, false})
}

iter_optional_runs_backwards_all_present :: proc(t: ^testing.T, values: []u8) {
	presence := Present_Values(u8) {
		values = slice.clone_to_dynamic(values),
	}
	defer present_values_destroy(&presence)
	want := make([dynamic]Maybe(u8), context.temp_allocator)
	for v in values {
		append(&want, v)
	}

	iter := present_values_iter_optional(&presence)
	got := collect(&iter)
	testing.expectf(t, maybe_slices_equal(got, want[:]), "%v != %v", got, want[:])
	assert_size_hint_exact(t, want[:], iter_of, &presence)

	back_iter := present_values_iter_optional(&presence)
	back := collect_rev(&back_iter)
	slice.reverse(back)
	testing.expectf(t, maybe_slices_equal(back, want[:]), "%v != %v", back, want[:])
	last_iter := present_values_iter_optional(&presence)
	last, ok := presence_opt_iter_next_back(&last_iter)
	if len(want) == 0 {
		testing.expect(t, !ok)
	} else {
		testing.expect(t, ok)
		testing.expect_value(t, last, want[len(want) - 1])
	}
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards_all_present__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards_all_present(t, {})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards_all_present__case_2_single :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards_all_present(t, {10})
}

@(test)
port__utils__presence__tests__iter_optional_runs_backwards_all_present__case_3_many :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_runs_backwards_all_present(t, {10, 20, 30, 40})
}

get_matches_iter_optional :: proc(t: ^testing.T, pattern: []bool) {
	dense := make([dynamic]u8, context.temp_allocator)
	for value in expected(pattern) {
		if v, ok := value.?; ok {
			append(&dense, v)
		}
	}
	all_present := make([dynamic]Maybe(u8), context.temp_allocator)
	for v in dense {
		append(&all_present, v)
	}
	cases := [2]struct {
		presence: Present_Values(u8),
		want:     []Maybe(u8),
	} {
		{sparse(pattern), expected(pattern)},
		{Present_Values(u8){values = slice.clone_to_dynamic(dense[:])}, all_present[:]},
	}
	for &c in cases {
		presence := &c.presence
		defer present_values_destroy(presence)
		want := c.want
		testing.expect_value(t, present_values_feature_count(presence), len(want))
		testing.expect(t, slice.equal(presence.values[:], dense[:]))
		materialized := present_values_materialize(presence)
		testing.expectf(t, maybe_slices_equal(materialized, want), "%v != %v", materialized, want)
		delete(materialized, context.allocator)
		for value, idx in want {
			testing.expect_value(t, get_maybe(presence, idx), value)
			_, is_some := value.?
			testing.expect_value(t, present_values_is_present(presence, idx), is_some)
		}
		testing.expect_value(t, get_maybe(presence, len(want)), nil)
		testing.expect(t, !present_values_is_present(presence, len(want)))
	}
}

@(test)
port__utils__presence__tests__get_matches_iter_optional__case_1_sparse :: proc(t: ^testing.T) {
	testkit.begin(t)
	get_matches_iter_optional(t, {true, false, true, false, true})
}

@(test)
port__utils__presence__tests__get_matches_iter_optional__case_2_all_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	get_matches_iter_optional(t, {false, false})
}

iter_optional_meets_in_the_middle :: proc(t: ^testing.T, pattern: []bool) {
	presence := sparse(pattern)
	defer present_values_destroy(&presence)
	want := expected(pattern)

	iter := present_values_iter_optional(&presence)
	front := make([dynamic]Maybe(u8), context.temp_allocator)
	back := make([dynamic]Maybe(u8), context.temp_allocator)
	for presence_opt_iter_len(&iter) > 0 {
		testing.expect_value(t, presence_opt_iter_len(&iter), len(want) - len(front) - len(back))
		if v, ok := presence_opt_iter_next(&iter); ok {
			append(&front, v)
		}
		if v, ok := presence_opt_iter_next_back(&iter); ok {
			append(&back, v)
		}
	}
	slice.reverse(back[:])
	append(&front, ..back[:])

	testing.expectf(t, maybe_slices_equal(front[:], want), "%v != %v", front[:], want)
	_, front_ok := presence_opt_iter_next(&iter)
	testing.expect(t, !front_ok)
	_, back_ok := presence_opt_iter_next_back(&iter)
	testing.expect(t, !back_ok)
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_meets_in_the_middle(t, {})
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_2_single_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_meets_in_the_middle(t, {true})
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_3_single_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_meets_in_the_middle(t, {false})
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_4_alternating :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_meets_in_the_middle(t, {true, false, true, false, true})
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_5_all_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	pattern := [8]bool {
		0 ..< 8 = true,
	}
	iter_optional_meets_in_the_middle(t, pattern[:])
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_6_all_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	pattern := [8]bool {
		0 ..< 8 = false,
	}
	iter_optional_meets_in_the_middle(t, pattern[:])
}

@(test)
port__utils__presence__tests__iter_optional_meets_in_the_middle__case_7_spans_two_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	iter_optional_meets_in_the_middle(t, {true, false, true, true, false, false, true, false, true, true, false})
}
