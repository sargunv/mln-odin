#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

Token :: struct {
	name, value: string,
}

// A lookup that knows `tokens`, and gives any other an empty value.
among :: proc(token: string, tokens: []Token) -> (value: string, ok: bool) {
	for known in tokens {
		if token == known.name {
			return known.value, true
		}
	}
	return "", true
}

// Each `{token}` becomes its value, or stays when it has none.
@(test)
storage__token__tests__tokens_become_their_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	testing.expect_value(t, replace_tokens("literal", among, []Token{{"name", "14th St NW"}}), "literal")
	testing.expect_value(t, replace_tokens("{name}", among, []Token{{"name", "14th St NW"}}), "14th St NW")
	testing.expect_value(t, replace_tokens("{name}", among, []Token{{"text", "14th St NW"}}), "")
	testing.expect_value(t, replace_tokens("{num}", among, []Token{{"num", "1400"}}), "1400")
	testing.expect_value(t, replace_tokens("{num} m", among, []Token{{"num", "500"}}), "500 m")
	fields := []Token{{"a", "3"}, {"b", "Fine"}, {"c", "Fields"}}
	testing.expect_value(t, replace_tokens("{a} {b} {c}", among, fields), "3 Fine Fields")
	testing.expect_value(t, replace_tokens("{notset} but still", among, []Token{}), " but still")
	testing.expect_value(
		t,
		replace_tokens("{dashed-property}", among, []Token{{"dashed-property", "dashed"}}),
		"dashed",
	)
	testing.expect_value(
		t,
		replace_tokens("{colon:property}", among, []Token{{"colon:property", "colonized"}}),
		"colonized",
	)
	testing.expect_value(t, replace_tokens("{HØYDE} m", among, []Token{{"HØYDE", "150"}}), "150 m")
	none :: proc(token: string, _: []Token) -> (value: string, ok: bool) {return "", false}
	testing.expect_value(t, replace_tokens("{unknown}", none, []Token{}), "{unknown}")
}

// A brace that no token closes, and what follows it, stays as it is.
@(test)
port__storage__token__unclosed_braces_stay :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	known := []Token{{"b", "x"}}
	testing.expect_value(t, replace_tokens("{a{b}", among, known), "{ax")
	testing.expect_value(t, replace_tokens("{b}{a", among, known), "x{a")
	testing.expect_value(t, replace_tokens("a}b{", among, known), "a}b{")
	testing.expect_value(t, replace_tokens("{{b}}", among, known), "{x}")
	testing.expect_value(t, replace_tokens("{}", among, known), "")
	testing.expect_value(t, replace_tokens("", among, known), "")
}
