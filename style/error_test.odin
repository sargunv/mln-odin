#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
port__error__an_error_clones_compares_and_crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := error_unsupported("no")
	testing.expect_value(t, err.kind, Error_Kind.Unsupported)
	clone := error_clone(err)
	testing.expect(t, clone != err && error_equal(clone, err))
	testing.expect(t, !error_equal(err, error_failed("no")) && !error_equal(err, error_unsupported("yes")))
	testing.expect(t, !error_equal(err, nil) && error_equal(nil, nil) && error_clone(nil) == nil)
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, clone)
	testing.expect_value(t, strings.to_string(b), "no")
	// The oracle's hash of the same error.
	h := support.hasher_make()
	error_hash(clone, &h)
	testing.expect_value(t, support.hasher_finish(&h), 0x5912b8bb6b1181ff)

	w := mln_wire.writer_make()
	defer mln_wire.writer_destroy(&w)
	error_write(&clone, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	read, ok := error_read(Error, &r)
	testing.expect(t, ok && error_equal(read, err))
	error_destroy(&read)
	error_destroy(&clone)
	error_destroy(&clone)
	testing.expect(t, clone == nil && read == nil)
	r = {
		bytes = w.bytes[:len(w.bytes) - 1],
	}
	_, ok = error_read(Error, &r)
	testing.expect(t, !ok)
}

@(test)
port__error__each_constructor_has_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	errors := [Error_Kind]Error {
		.Invalid_Argument = error_invalid_argument("m"),
		.Invalid_State    = error_invalid_state("m"),
		.Unsupported      = error_unsupported("m"),
		.Failed           = error_failed("m"),
		.Cancelled        = error_cancelled("m"),
		.Busy             = error_busy("m"),
		.Target_Lost      = error_target_lost("m"),
		.Not_Found        = error_not_found("m"),
		.Already_Exists   = error_already_exists("m"),
	}
	for err, kind in errors {
		testing.expect(t, err.kind == kind && err.message == "m")
	}
	b := strings.builder_make(context.temp_allocator)
	parse_enum_error_format(&b, .None)
	testing.expect_value(t, strings.to_string(b), "")
	parse_enum_error_format(&b, .Invalid)
	testing.expect_value(t, strings.to_string(b), "unknown enumeration value")
}

@(test)
port__error__a_formatted_message_is_fmts :: proc(t: ^testing.T) {
	testkit.begin(t)
	errors := [?]Error {
		error_invalid_argumentf("%s has %d", "a", 1),
		error_invalid_statef("%s has %d", "a", 1),
		error_unsupportedf("%s has %d", "a", 1),
		error_failedf("%s has %d", "a", 1),
		error_not_foundf("%s has %d", "a", 1),
		error_already_existsf("%s has %d", "a", 1),
	}
	kinds := [?]Error_Kind{.Invalid_Argument, .Invalid_State, .Unsupported, .Failed, .Not_Found, .Already_Exists}
	for err, i in errors {
		testing.expect(t, err.kind == kinds[i] && err.message == "a has 1")
	}
}
