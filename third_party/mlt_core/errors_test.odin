#+test
#+private file
package mln_third_party_mlt_core

import "core:strings"
import "core:testing"

import "mln:support/testkit"

io_error_text :: proc(e: Io_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	io_error_format(&b, e)
	return strings.to_string(b)
}

@(test)
port__errors__tests__an_io_error_comes_back_out_as_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	io := Io_Error{.Not_Found, "gone"}
	back := io_error_from_mlt_error(io)
	testing.expect_value(t, back.kind, Io_Error_Kind.Not_Found)
	testing.expect_value(t, io_error_text(back), "gone")
}

@(test)
port__errors__tests__any_other_error_becomes_an_other_io_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	back := io_error_from_mlt_error(Mlt_Error_Integer_Overflow{})
	testing.expect_value(t, back.kind, Io_Error_Kind.Other)
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, Mlt_Error_Integer_Overflow{})
	testing.expect_value(t, io_error_text(back), strings.to_string(b))
}
