package mln_third_party_skrifa

// Copy-on-write buffer for CVT and storage area.

import "core:fmt"
import "core:strings"

// Backing store for the CVT and storage area.
//
// The CVT and storage area are initialized in the control value program
// with values that are relevant to a particular size and hinting
// configuration. However, some fonts contain code in glyph programs
// that write to these buffers. Any modifications made in a glyph program
// should not affect future glyphs and thus should not persist beyond
// execution of that program. To solve this problem, a copy of the buffer
// is made on the first write in a glyph program and all changes are
// discarded on completion.
//
// For more context, see <https://gitlab.freedesktop.org/freetype/freetype/-/merge_requests/23>
//
// # Implementation notes
//
// The current implementation defers the copy but not the allocation. This
// is to support the guarantee of no heap allocation when operating on user
// provided memory. Investigation of hinted Noto fonts suggests that writing
// to CVT/Storage in glyph programs is common for ttfautohinted fonts so the
// speculative allocation is likely worthwhile.
@(private)
Overlay_Slice :: struct {
	data:         []i32, // Borrowed: valid until the program ends.
	writable:     []i32, // Borrowed: valid until the program ends.
	// True if we've initialized the mutable slice
	use_writable: bool,
}

// Creates a new copy-on-write slice with the given buffers.
//
// The `data` buffer is expected to contain the initial data and the content
// of `data_mut` is ignored unless `overlay_slice_set` is called in which case a
// copy will be made from `data` to `data_mut` and the mutable buffer will be
// used for all further access.
//
// Returns `Overlay_Slice_Size_Mismatch_Error` if `len(data) != len(data_mut)`.
@(private)
overlay_slice_make :: proc(
	data: []i32,
	data_mut: []i32,
) -> (
	slice_: Overlay_Slice,
	err: Maybe(Overlay_Slice_Size_Mismatch_Error),
) {
	if len(data) != len(data_mut) {
		return {}, Overlay_Slice_Size_Mismatch_Error{len(data), len(data_mut)}
	}
	return {data = data, writable = data_mut}, nil
}

// Creates a new copy-on-write slice with the given mutable buffer.
//
// This avoids an extra copy and allocation in contexts where the data is
// already assumed to be mutable (i.e. when executing `fpgm` and `prep`
// programs).
@(private)
overlay_slice_make_writable :: proc(data_mut: []i32) -> Overlay_Slice {
	return {use_writable = true, writable = data_mut}
}

// Returns the value at the given index; `ok` is false when the index is out of
// bounds.
//
// If mutable data has been initialized, reads from that buffer. Otherwise
// reads from the immutable buffer.
@(private)
overlay_slice_get :: proc(self: ^Overlay_Slice, index: int) -> (value: i32, ok: bool) {
	data := self.writable if self.use_writable else self.data
	if index < 0 || index >= len(data) {
		return 0, false
	}
	return data[index], true
}

// Writes a value to the given index; returns false when the index is out of
// bounds.
//
// If the mutable buffer hasn't been initialized, first performs a full
// buffer copy.
@(private)
overlay_slice_set :: proc(self: ^Overlay_Slice, index: int, value: i32) -> bool {
	// Copy from immutable to mutable buffer if we haven't already
	if !self.use_writable {
		copy(self.writable, self.data)
		self.use_writable = true
	}
	if index < 0 || index >= len(self.writable) {
		return false
	}
	self.writable[index] = value
	return true
}

@(private)
overlay_slice_len :: proc(self: ^Overlay_Slice) -> int {
	return len(self.writable if self.use_writable else self.data)
}

// Error returned when the sizes of the immutable and mutable buffers
// mismatch when constructing a `Overlay_Slice`.
@(private)
Overlay_Slice_Size_Mismatch_Error :: struct {
	data_len:     int,
	writable_len: int,
}

// Writes the error's message.
@(private)
overlay_slice_size_mismatch_error_format :: proc(b: ^strings.Builder, err: Overlay_Slice_Size_Mismatch_Error) {
	fmt.sbprintf(
		b,
		"size mismatch for immutable and mutable buffers: data.len() = %d, data_mut.len() = %d",
		err.data_len,
		err.writable_len,
	)
}
