#+test
package mln_ffi_c

import "base:intrinsics"
import "core:fmt"
import "core:testing"
import "mln:support/testkit"

// Disposes of `handle`, a handle of any header type or a `u64`, through
// `mln_handle_dispose()`, which must succeed.
@(private)
tests_dispose :: proc(handle: $H, loc := #caller_location) where intrinsics.type_core_type(H) == u64 {
	status_ := _export_mln_handle_dispose(u64(handle), nil)
	fmt.assertf(status_ == .OK, "mln_handle_dispose(%#x): %v", u64(handle), status_, loc = loc)
}

// What `mln_library_get_capabilities()` reports, which must succeed.
@(private, require_results)
library_capabilities :: proc(loc := #caller_location) -> mln_library_capabilities {
	capabilities_ := sized(mln_library_capabilities)
	status_ := _export_mln_library_get_capabilities(&capabilities_, nil)
	fmt.assertf(status_ == .OK, "mln_library_get_capabilities(): %v", status_, loc = loc)
	return capabilities_
}

@(test)
base__tests__each_platform_has_one_open_gl_provider :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := mln_open_gl_context_provider_flags{.EGL} when BACKEND_GL else mln_open_gl_context_provider_flags{}
	testing.expect_value(t, library_capabilities().open_gl_context_providers, expected)
}

@(test)
base__tests__disposal_accepts_the_null_handle_and_rejects_what_is_no_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		handle:   u64,
		expected: mln_status,
	}
	cases := [?]Case {
		{NULL, .OK},
		{0xFF00_0000_0000_0001, .INVALID_ARGUMENT},
		// A kind of handle that the library never issued.
		{u64(Handle_Kind.Style_Expression) << 56 | 0xF_FFFF_FFFF, .INVALID_ARGUMENT},
	}
	for case_ in cases {
		status_ := _export_mln_handle_dispose(case_.handle, nil)
		testing.expectf(t, status_ == case_.expected, "%#x: %v", case_.handle, status_)
	}
}

@(test)
base__tests__a_disposed_handle_can_be_disposed_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := "1"
	text := mln_buffer_view {
		data = raw_data(json_),
		size = uint(len(json_)),
	}
	expression := mln_style_expression(NULL)
	status_ := _export_mln_style_expression_create(text, nil, &expression, nil)
	testing.expect_value(t, status_, mln_status.OK)
	tests_dispose(expression)
	tests_dispose(expression)
}
