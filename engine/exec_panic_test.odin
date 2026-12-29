#+test
#+private file
package mln_engine

import "core:testing"

import "mln:support/testkit"

@(test)
exec__panic__tests__returns_the_result_of_work_that_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	value, err := catch(proc() -> int {return 7})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, value, 7)
}
