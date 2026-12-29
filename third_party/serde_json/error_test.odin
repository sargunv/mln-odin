#+test
#+private file
package mln_third_party_serde_json

import "core:testing"

import "mln:support/testkit"

@(test)
port__error__syntax_errors_carry_their_position :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := from_str("{\n  \"a\": trx\n}")
	testing.expect_value(t, error_text(err), "expected ident at line 2 column 10")
	testing.expect_value(t, error_line(err), 2)
	testing.expect_value(t, error_column(err), 10)
	testing.expect(t, error_is_syntax(err) && !error_is_eof(err) && !error_is_data(err) && !error_is_io(err))
	_, err = from_str("[1,")
	testing.expect(t, error_is_eof(err))
	testing.expect_value(t, error_text(err), "EOF while parsing a value at line 1 column 3")
	testing.expect_value(t, error_line(nil), 0)
	testing.expect_value(t, error_text(nil), "")
}

@(test)
port__error__custom_messages_are_data_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := error_custom("source must have tiles")
	testing.expect(t, error_is_data(err))
	testing.expect_value(t, error_text(err), "source must have tiles")
	testing.expect_value(t, error_line(err), 0)

	// A message that ends in a position takes it.
	err = error_custom("invalid type: null, expected f64 at line 3 column 7")
	testing.expect_value(t, error_line(err), 3)
	testing.expect_value(t, error_column(err), 7)
	testing.expect_value(t, error_text(err), "invalid type: null, expected f64 at line 3 column 7")
	err = error_custom("at line 3 column x")
	testing.expect_value(t, error_line(err), 0)
	testing.expect_value(t, error_text(err), "at line 3 column x")
	err = error_custom("bad at line  column 2")
	testing.expect_value(t, error_line(err), 0)
}

@(test)
port__error__de_error_messages_are_serdes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, error_text(error_missing_field("type")), "missing field `type`")
	testing.expect_value(t, error_text(error_duplicate_field("id")), "duplicate field `id`")
	testing.expect_value(t, error_text(error_unknown_field("x", {})), "unknown field `x`, there are no fields")
	testing.expect_value(t, error_text(error_unknown_field("x", {"a"})), "unknown field `x`, expected `a`")
	testing.expect_value(t, error_text(error_unknown_field("x", {"a", "b"})), "unknown field `x`, expected `a` or `b`")
	testing.expect_value(
		t,
		error_text(error_unknown_variant("Q", {"A", "B", "C"})),
		"unknown variant `Q`, expected one of `A`, `B`, `C`",
	)
	testing.expect_value(t, error_text(error_unknown_variant("Q", {})), "unknown variant `Q`, there are no variants")
	testing.expect_value(
		t,
		error_text(error_invalid_length(2, "an array of 3")),
		"invalid length 2, expected an array of 3",
	)
	testing.expect_value(
		t,
		error_text(error_invalid_value(Unexpected_Str("x"), "a color")),
		"invalid value: string \"x\", expected a color",
	)
	testing.expect_value(
		t,
		error_text(error_invalid_type(Unexpected_Other("thing"), "u8")),
		"invalid type: thing, expected u8",
	)
	testing.expect_value(
		t,
		error_text(error_invalid_type(f64(0h7FF0000000000000), "x")),
		"invalid type: floating point `inf`, expected x",
	)
	testing.expect_value(
		t,
		error_text(error_invalid_type(rune('é'), "x")),
		"invalid type: character `é`, expected x",
	)
	testing.expect(t, error_is_data(error_missing_field("type")))
}

@(test)
port__error__the_text_is_what_error_format_writes :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := from_str("[1,")
	testing.expect_value(t, error_text(err), "EOF while parsing a value at line 1 column 3")
	testing.expect_value(t, error_text(nil), "")
}
