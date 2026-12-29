#+test
#+private file
package mln_ffi_c

import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
error__tests__each_kind_maps_to_its_status :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		kind:     mln_style.Error_Kind,
		expected: mln_status,
	}
	kinds := [?]Case {
		{.Invalid_Argument, .INVALID_ARGUMENT},
		{.Invalid_State, .INVALID_STATE},
		{.Unsupported, .UNSUPPORTED},
		{.Failed, .NATIVE_ERROR},
		{.Cancelled, .CANCELLED},
		{.Busy, .BUSY},
		{.Target_Lost, .TARGET_LOST},
		{.Not_Found, .NOT_FOUND},
		{.Already_Exists, .ALREADY_EXISTS},
	}
	for c in kinds {
		testing.expect_value(t, status(c.kind), c.expected)
		testing.expect_value(t, error_status(error_make(c.kind, "message")), c.expected)
	}
	testing.expect_value(t, error_status(error_wrong_thread("message")), mln_status.WRONG_THREAD)
}

@(test)
error__tests__a_core_error_keeps_its_kind_and_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	error := error_from_error(mln_style.error_not_found("no layer"))
	testing.expect_value(t, error_status(error), mln_status.NOT_FOUND)
	testing.expect_value(t, error.message, "no layer")
	error = error_from_error(mln_gfx.error_unsupported("no Vulkan"))
	testing.expect_value(t, error_status(error), mln_status.UNSUPPORTED)
	testing.expect_value(t, error.message, "no Vulkan")
}

// A clone has its own kind and message, which stay when the error goes.
@(test)
port__error__a_clone_outlives_its_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	error := error_make(.Busy, "text")
	clone := error_clone(error)
	defer error_destroy(&clone)
	testing.expect(t, clone != error, "a clone has its own memory")
	testing.expect(t, error_equal(clone, error))
	testing.expect(t, !error_equal(clone, error_make(.Busy, "other")))
	testing.expect(t, !error_equal(clone, error_wrong_thread("text")))
	testing.expect(t, !error_equal(clone, nil))
	testing.expect(t, error_equal(nil, nil))

	none := error_clone(nil)
	testing.expect(t, none == nil)
	error_destroy(&none)
	error_destroy(&clone)
	testing.expect(t, clone == nil)

	testing.expect(t, error_from_error(mln_style.Error(nil)) == nil)
	testing.expect(t, error_from_error(mln_gfx.Error(nil)) == nil)
}

@(test)
port__error__a_formatted_message_is_fmts :: proc(t: ^testing.T) {
	testkit.begin(t)
	argument := error_invalid_argumentf("%s has %d", "a", 1)
	testing.expect(t, error_status(argument) == .INVALID_ARGUMENT && argument.message == "a has 1")
	failed := error_failedf("%s has %d", "a", 1)
	testing.expect(t, error_status(failed) == .NATIVE_ERROR && failed.message == "a has 1")
}
