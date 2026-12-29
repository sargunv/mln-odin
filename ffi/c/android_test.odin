#+test
#+private file
package mln_ffi_c

import "core:testing"
import "mln:support/testkit"

@(test)
android__init_tests__android_initialization_needs_its_arguments_and_android :: proc(t: ^testing.T) {
	testkit.begin(t)
	byte_: u8
	sentinel := rawptr(&byte_)
	for arguments in ([?][2]rawptr{{nil, sentinel}, {sentinel, nil}}) {
		out := diagnostic()
		defer free(out)
		testing.expect_value(t, _export_mln_android_init(arguments[0], arguments[1], out), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, message(out), "jni_env and context must not be null")
	}
	out := diagnostic()
	defer free(out)
	// No platform but Android reads the pointers.
	testing.expect_value(t, _export_mln_android_init(sentinel, sentinel, out), mln_status.UNSUPPORTED)
	testing.expect_value(t, message(out), "Android initialization is not supported")
}
