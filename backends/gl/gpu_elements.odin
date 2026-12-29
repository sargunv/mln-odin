#+build !js
package mln_backends_gl

// The windows of storage buffers' elements, and which of a uniform buffer's bytes GL has.

import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"

// A storage buffer's bytes. OpenGL ES 3.0 has no storage buffers, so a draw binds a window of
// the elements around the one at its global index as a uniform block of an array of them
// (`Element_Array`), which the shader indexes. The element size and the windows are those of
// the block that reads the buffer, so the GL buffer is made by the first draw that reads it.
@(private)
Elements :: struct {
	// The GL buffer, made by the first draw that reads the elements; 0 before.
	object:       u32, // Owned, deleted with `delete_buffer`.
	data:         [dynamic]u8, // Owned.
	// The bytes of `data` written since its upload, which the next one uploads.
	dirty:        support.Range(int),
	// The element size and the windows that the GL buffer holds the elements for; 0 before the
	// first upload.
	element_size: int,
	windows:      Element_Array,
	// The bytes that the GL buffer holds.
	capacity:     int,
}

// Frees the bytes, not the GL buffer.
@(private)
elements_destroy :: proc(self: ^Elements) {
	delete(self.data)
	self^ = {}
}

// Writes `data` at `offset`: false where the bytes there are `data` already.
@(private)
elements_write :: proc(self: ^Elements, offset: int, data: []u8) -> bool {
	end := offset + len(data)
	if string(self.data[offset:end]) == string(data) {
		return false
	}
	copy(self.data[offset:end], data)
	self.dirty = range_join(self.dirty, {offset, end})
	return true
}

// The range from the first of the two's starts to the last of their ends, where neither is
// empty.
@(private = "file")
range_join :: proc(a, b: support.Range(int)) -> support.Range(int) {
	return b if support.range_is_empty(a) else {min(a.start, b.start), max(a.end, b.end)}
}

// The GL buffer that holds the elements, of `element_size` bytes, in `windows`, uploaded where
// they changed. `gl`'s context is current. `spaced` is scratch for the elements spaced out,
// where the windows space them, which grows to the largest upload.
@(private)
elements_upload :: proc(
	self: ^Elements,
	gl: ^Gl,
	state: ^State,
	spaced: ^[dynamic]u8,
	element_size: int,
	windows: Element_Array,
) -> (
	object: u32,
	err: mln_gfx.Gpu_Error,
) {
	same_layout := self.element_size == element_size && self.windows == windows
	if self.object != 0 && same_layout && support.range_is_empty(self.dirty) {
		return self.object, nil
	}
	count := len(self.data) / element_size
	size, fits := element_array_buffer_size(windows, count)
	if !fits || size > int(max(i32)) {
		return 0, mln_gfx.Gpu_Error_Unsupported(
			fmt.tprintf("a GL buffer of %d elements of %d bytes", count, element_size),
		)
	}
	allocate := self.object == 0 || self.capacity < size
	// Bytes past the last whole element are no element's. New storage starts undefined on
	// OpenGL ES, and writes of the bytes `data` holds already mark nothing, so new storage and
	// a new layout take every element; otherwise only the bytes written since the last upload
	// change.
	whole := count * element_size
	range := support.Range(int){0, whole}
	if !allocate && same_layout {
		range = {min(self.dirty.start, whole), min(self.dirty.end, whole)}
	}
	if self.object == 0 {
		self.object = gl_generate(gl.GenBuffers)
		if self.object == 0 {
			return 0, mln_gfx.Gpu_Error_Invalid("OpenGL made no buffer")
		}
	}
	// The written elements, at the windows' stride.
	offset, bytes := range.start, self.data[range.start:range.end]
	if windows.stride != element_size {
		first := range.start / element_size
		last := min(support.next_multiple_of(range.end, element_size), whole) / element_size
		length := (last - first) * windows.stride
		if len(spaced) < length {
			resize(spaced, length)
		}
		// The bytes between elements are never read.
		for index in first ..< last {
			copy(spaced[(index - first) * windows.stride:], self.data[index * element_size:][:element_size])
		}
		offset, bytes = first * windows.stride, spaced[:length]
	}
	gl.BindBuffer(GL_UNIFORM_BUFFER, self.object)
	if allocate {
		state_forget_uniform_buffer(state, self.object)
		gl.BufferData(GL_UNIFORM_BUFFER, size, nil, GL_DYNAMIC_DRAW)
		self.capacity = size
	}
	if len(bytes) > 0 {
		gl.BufferSubData(GL_UNIFORM_BUFFER, offset, len(bytes), raw_data(bytes))
	}
	self.dirty = {}
	self.element_size, self.windows = element_size, windows
	return self.object, nil
}

// The key of a storage buffer's `Elements`.
@(private)
Elements_Id :: distinct mln_gfx.Buffer_Id

// What a buffer is to GL: a GL buffer, or a storage buffer's elements in `Gl_Gpu.elements`,
// which draws upload.
@(private)
Buffer_Object :: union #no_nil {
	u32,
	Elements_Id,
}

@(private)
Buffer :: struct {
	object:   Buffer_Object, // Owned, deleted with `delete_buffer`.
	usage:    mln_gfx.Buffer_Usage,
	size:     u64,
	// A uniform buffer's bytes that GL holds, of `uploaded`, so that a write of the bytes it
	// holds already skips the upload.
	contents: [dynamic]u8, // Owned.
	// The bytes of `contents` that were uploaded, empty for another buffer.
	uploaded: support.Range(int),
}

// Frees the bytes, not the GL buffer.
@(private)
buffer_destroy :: proc(self: ^Buffer) {
	delete(self.contents)
	self^ = {}
}

// Notes that `data` is to be written at `offset` of a uniform buffer: false where GL holds
// those bytes there already.
@(private)
buffer_write_uniform :: proc(self: ^Buffer, offset: int, data: []u8) -> bool {
	end := offset + len(data)
	uploaded := self.uploaded
	if uploaded.start <= offset && end <= uploaded.end && string(self.contents[offset:end]) == string(data) {
		return false
	}
	copy(self.contents[offset:end], data)
	// The bytes known stay one range: the write's, joined to those it touches.
	if end < uploaded.start || uploaded.end < offset {
		uploaded = {}
	}
	self.uploaded = range_join(uploaded, {offset, end})
	return true
}
