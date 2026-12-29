#+test
#+private file
package mln_plugin_sdk

import "core:testing"
import "mln:support/testkit"

@(test)
port__error__a_formatted_message_is_fmts :: proc(t: ^testing.T) {
	testkit.begin(t)
	argument := error_invalid_argumentf("%s has %d", "a", 1)
	testing.expect(t, error_equal(argument, error_invalid_argument("a has 1")))
	testing.expect(t, error_equal(error_not_foundf("%s", "b"), error_not_found("b")))
	testing.expect(t, error_equal(error_already_existsf("%s", "b"), error_already_exists("b")))
	testing.expect(t, error_equal(error_nativef("%s", "b"), error_native("b")))
}
