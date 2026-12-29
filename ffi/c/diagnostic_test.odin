#+test
package mln_ffi_c

import "core:testing"
import "mln:support"
import "mln:support/testkit"

// A diagnostic of the full size, with a message to overwrite. Returns memory
// from `allocator`; free it with `free`.
@(private, require_results)
diagnostic :: proc(allocator := context.allocator) -> ^mln_diagnostic {
	diagnostic_ := new(mln_diagnostic, allocator)
	diagnostic_.size = size_of(mln_diagnostic)
	diagnostic_.message[0] = 'x'
	return diagnostic_
}

// The message of `diagnostic_`, borrowed from it.
@(private, require_results)
message :: proc(diagnostic_: ^mln_diagnostic) -> string {
	// `message` holds a NUL within its capacity.
	text := string(cstring(&diagnostic_.message[0]))
	_, ok := support.utf8_validate(transmute([]u8)text)
	return text if ok else "not UTF-8"
}

// What `write` promises of a small or cut-off diagnostic, which the C ABI suite
// checks from C too.
@(test)
port__diagnostic__a_message_is_cut_at_a_character :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	offset := u32(offset_of(mln_diagnostic, message))

	// Room for four bytes and the NUL: "aé" is three, and "é" doesn't fit
	// whole after it.
	out.size = offset + 5
	out.message[5] = 'y'
	write(out, "aéé")
	testing.expect_value(t, message(out), "aé")
	testing.expect_value(t, out.message[5], 'y')

	// Room for the NUL only, then for nothing.
	out.size = offset + 1
	write(out, "text")
	testing.expect_value(t, message(out), "")
	out.message[0] = 'x'
	out.size = offset
	write(out, "text")
	testing.expect_value(t, out.message[0], 'x')

	write(nil, "text")
}
