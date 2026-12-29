#+test
#+private file
package mln_sys_sqlite3

import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__error__formats_the_extended_code_and_its_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, .CONSTRAINT_UNIQUE)
	testing.expect_value(t, strings.to_string(b), "Error code 2067: constraint failed")
}

@(test)
port__error__an_extended_code_names_its_primary_code :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, primary(.READONLY_DBMOVED), Result.READONLY)
	testing.expect_value(t, primary(.ABORT_ROLLBACK), Result.ABORT)
	testing.expect_value(t, primary(.BUSY_RECOVERY), Result.BUSY)
	testing.expect_value(t, primary(.LOCKED_SHAREDCACHE), Result.LOCKED)
	testing.expect_value(t, primary(.IOERR_READ), Result.IOERR)
	testing.expect_value(t, primary(.CANTOPEN), Result.CANTOPEN)
}
