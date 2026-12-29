#+build darwin
#+test
#+private file
package mln_sys_darwin

import CF "core:sys/darwin/CoreFoundation"
import "core:testing"
import "mln:support/testkit"

@(test)
port__dispatch__the_main_queue_is_the_main_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	main_queue := dispatch_get_main_queue()
	testing.expect(t, main_queue != nil)
	testing.expect_value(t, string(CF.dispatch_queue_get_label(main_queue)), "com.apple.main-thread")
	testing.expect(t, main_queue == dispatch_get_main_queue())
}
