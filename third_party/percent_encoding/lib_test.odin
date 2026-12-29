#+test
#+private file
package mln_third_party_percent_encoding

import "core:testing"

import "mln:support/testkit"

@(test)
port__tests__percent_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	s, owned, ok := percent_decode_decode_utf8(
		percent_decode(transmute([]u8)string("foo%20bar%3f")),
		context.allocator,
	)
	defer if owned {
		delete(s)
	}
	testing.expect(t, ok)
	testing.expect_value(t, s, "foo bar?")
}

@(test)
port__tests__percent_decode_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	s, owned, ok := percent_decode_decode_utf8(percent_decode_str("foo%20bar%3f"), context.allocator)
	defer if owned {
		delete(s)
	}
	testing.expect(t, ok)
	testing.expect_value(t, s, "foo bar?")
}

@(test)
port__tests__percent_decode_collect :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoded := percent_decode(transmute([]u8)string("foo%20bar%3f"))
	collected := make([dynamic]u8)
	defer delete(collected)
	for b in percent_decode_next(&decoded) {
		append(&collected, b)
	}
	testing.expect_value(t, string(collected[:]), "foo bar?")
}

@(test)
port__tests__percent_decode_cow :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		decoded := percent_decode(transmute([]u8)string("foo%20bar%3f"))
		bytes, owned := percent_decode_bytes(decoded, context.allocator)
		defer if owned {
			delete(bytes)
		}
		testing.expect_value(t, string(bytes), "foo bar?")
	}

	{
		decoded := percent_decode(transmute([]u8)string("foo bar?"))
		bytes, owned := percent_decode_bytes(decoded, context.allocator)
		defer if owned {
			delete(bytes)
		}
		testing.expect_value(t, string(bytes), "foo bar?")
	}
}

@(test)
port__tests__percent_decode_invalid_utf8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Invalid UTF-8 sequence
	s, owned, ok := percent_decode_decode_utf8(
		percent_decode(transmute([]u8)string("%00%9F%92%96")),
		context.allocator,
	)
	defer if owned {
		delete(s)
	}
	testing.expect(t, !ok)
}
