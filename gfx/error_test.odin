#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support/testkit"

@(test)
port__error__a_formatted_message_is_fmts :: proc(t: ^testing.T) {
	testkit.begin(t)
	unsupported := error_unsupportedf("%s has %d", "a", 1)
	testing.expect(t, unsupported.kind == .Unsupported && unsupported.message == "a has 1")
	failed := error_failedf("%s has %d", "a", 1)
	testing.expect(t, failed.kind == .Failed && failed.message == "a has 1")
	not_found := error_not_foundf("%s has %d", "a", 1)
	testing.expect(t, not_found.kind == .Not_Found && not_found.message == "a has 1")
}
