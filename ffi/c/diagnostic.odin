package mln_ffi_c

import "core:strings"
import "mln:support"

// The `mln_diagnostic` out-parameter that functions write their failure
// message to.

// Writes `message` to `diagnostic`, NUL-terminated, within the `size` it
// declares: truncated at a UTF-8 character boundary when it doesn't fit, and
// nothing when `diagnostic` is null or has no room for a message.
//
// `diagnostic` is null, or points to `size` writable bytes that start with an
// initialized `size` field.
@(private)
write :: proc(diagnostic: ^mln_diagnostic, message: string) {
	if diagnostic == nil {
		return
	}
	offset := int(offset_of(mln_diagnostic, message))
	size := int(diagnostic.size)
	if size <= offset {
		return
	}
	capacity := min(size - offset, MLN_DIAGNOSTIC_MESSAGE_CAPACITY)
	length := min(len(message), capacity - 1)
	for !support.is_char_boundary(message, length) {
		length -= 1
	}
	copy(diagnostic.message[:length], message[:length])
	diagnostic.message[length] = 0
}

// The failure of a function this library doesn't implement yet: "<function> is
// not implemented". Its generated stub returns it (`unsupported(#procedure)`),
// and `finish` writes it to the diagnostic.
@(private, require_results)
unsupported :: proc(function: string) -> Error {
	return error_make(.Unsupported, strings.concatenate({function, " is not implemented"}, context.temp_allocator))
}
