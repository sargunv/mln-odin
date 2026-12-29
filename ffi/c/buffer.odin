package mln_ffi_c

import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"

// Bytes and text across the C boundary: `mln_buffer_view` inputs, text that
// the library lends to callbacks, caller-sized output buffers, and arrays
// whose item size the library reports.

// The bytes that a caller's view names. Borrowed: valid while the caller's
// are. `name` names the view in diagnostics.
//
// `view.data` is null or points to `view.size` bytes that stay readable and
// unchanged for as long as the result is used.
@(private)
bytes_ :: proc(view: mln_buffer_view, name: string) -> (value: []u8, err: Error) {
	if view.size == 0 {
		return {}, nil
	}
	if view.data == nil {
		return nil, error_invalid_argumentf("%s is null with a nonzero size", name)
	}
	return slice.from_ptr((^u8)(view.data), int(view.size)), nil
}

// The UTF-8 text that a caller's view names, which has no NUL: text ends at
// its size, so a NUL inside it is a caller's mistake, and the C strings that
// some of it becomes, such as paths, would end there.
//
// `view` is as `bytes_` takes it.
@(private)
buffer_text :: proc(view: mln_buffer_view, name: string) -> (text: string, err: Error) {
	bytes := bytes_(view, name) or_return
	if slice.contains(bytes, 0) {
		return "", error_invalid_argumentf("%s must not contain embedded NUL", name)
	}
	if utf8_err, valid := support.utf8_validate(bytes); !valid {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "%s is not valid UTF-8: ", name)
		support.utf8_error_format(&b, utf8_err)
		return "", error_invalid_argument(strings.to_string(b))
	}
	return string(bytes), nil
}

// Text that the library lends to a callback: its view ends before a NUL
// terminator, which C callers may rely on, and an empty one still points at
// that terminator rather than null.
//
// The zero value owns nothing and is an empty text. A view points into the heap
// buffer, so it stays valid when the text moves.
@(private)
Lent_Text :: distinct [dynamic]u8 // Owned.

// Copies `text`. Returns memory from `allocator`; free it with
// `lent_text_destroy`.
@(private, require_results)
lent_text_make :: proc(text: string, allocator := context.allocator) -> Lent_Text {
	bytes := make([dynamic]u8, 0, len(text) + 1, allocator)
	append(&bytes, text)
	append(&bytes, 0)
	return Lent_Text(bytes)
}

// The view, valid while `self` is.
@(private, require_results)
lent_text_view :: proc(self: ^Lent_Text) -> mln_buffer_view {
	if len(self) == 0 {
		return empty_text_view
	}
	return mln_buffer_view{data = raw_data(self^), size = uint(len(self) - 1)}
}

// What the view of empty text points at.
@(private = "file", rodata)
terminator: u8 = 0

// The view of empty text, which points at a static terminator and so
// needs no `Lent_Text` to keep it valid. Not written after start.
@(private)
empty_text_view := mln_buffer_view {
	data = &terminator,
}

// Returns memory from `allocator`; free it with `lent_text_destroy`.
@(private, require_results)
lent_text_clone :: proc(self: ^Lent_Text, allocator := context.allocator) -> Lent_Text {
	return Lent_Text(slice.clone_to_dynamic(self[:], allocator))
}

// Whether both have the same bytes, terminator included.
@(private, require_results)
lent_text_equal :: proc(a, b: ^Lent_Text) -> bool {
	return slice.equal(a[:], b[:])
}

@(private)
lent_text_destroy :: proc(self: ^Lent_Text) {
	delete(self^)
	self^ = nil
}

// Writes `text` and a NUL to a caller's buffer of `capacity` bytes when it has
// room for both, and its length without the NUL to `out_length` always, so a
// caller with too small a buffer learns the size to retry with. `out_name` and
// `length_name` name the two in diagnostics.
//
// `out` is null or points to `capacity` writable bytes, and `out_length` is
// null or points to a writable `uint`.
@(private, require_results)
write_text :: proc(
	text: string,
	out: ^u8,
	capacity: uint,
	out_length: ^uint,
	out_name: string,
	length_name: string,
) -> Error {
	if out_length == nil {
		return error_invalid_argumentf("%s must not be null", length_name)
	}
	if out == nil && capacity != 0 {
		return error_invalid_argumentf("%s is null with a nonzero capacity", out_name)
	}
	out_length^ = uint(len(text))
	if capacity > uint(len(text)) {
		target := slice.from_ptr(out, len(text) + 1)
		copy(target, text)
		target[len(text)] = 0
	}
	return nil
}

// An array that the library lends, with the stride that `MLN_STRIDED_AT`
// steps by: the item size of this library, which a caller compiled against
// older headers may know as smaller. Empty, it is null with a zero stride.
@(private)
Strided :: struct {
	items:  rawptr, // Borrowed: valid while the array is.
	count:  int,
	stride: u32,
}

@(private, require_results)
strided_make :: proc(items: []$T) -> Strided {
	if len(items) == 0 {
		return {}
	}
	return Strided{items = raw_data(items), count = len(items), stride = size_of(T)}
}

// `item` alone, in temp memory.
@(private, require_results)
strided_temp :: proc(item: $T) -> Strided {
	return Strided{items = new_clone(item, context.temp_allocator), count = 1, stride = size_of(T)}
}
