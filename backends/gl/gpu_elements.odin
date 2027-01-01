package mln_backends_gl

// The bytes of storage buffers' elements and of uniform buffers, and which of them GL has.

import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"

// A storage buffer's bytes. OpenGL ES 3.0 has no storage buffers, so a draw binds the element
// at its global index as a uniform block, or with plain uniforms sets them to it. The element
// size and the stride are those of the block that reads the buffer, so the GL buffer is made
// by the first draw that binds it.
@(private)
Elements :: struct {
	// The GL buffer, made by the first draw that binds the elements; 0 before.
	object:       u32, // Owned, deleted with `delete_buffer`.
	data:         [dynamic]u8, // Owned.
	// The bytes of `data` written since its upload, which the next one uploads.
	dirty:        support.Range(int),
	// The element size, and the bytes between elements, that the GL buffer holds the elements
	// for; 0 before the first upload.
	element_size: int,
	stride:       int,
	// The bytes that the GL buffer holds.
	capacity:     int,
	// Grows by one each time `data` changes.
	version:      u64,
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
	self.version += 1
	return true
}

// The range from the first of the two's starts to the last of their ends, where neither is
// empty.
@(private = "file")
range_join :: proc(a, b: support.Range(int)) -> support.Range(int) {
	return b if support.range_is_empty(a) else {min(a.start, b.start), max(a.end, b.end)}
}

// The GL buffer that holds the elements, of `element_size` bytes, `stride` bytes apart,
// uploaded where they changed. `gl`'s context is current. `spaced` is scratch for the elements
// spaced out, where `stride` is larger than an element, which grows to the largest upload.
@(private)
elements_upload :: proc(
	self: ^Elements,
	gl: ^Gl,
	state: ^State,
	spaced: ^[dynamic]u8,
	element_size, stride: int,
) -> (
	object: u32,
	err: mln_gfx.Gpu_Error,
) {
	same_layout := self.element_size == element_size && self.stride == stride
	if self.object != 0 && same_layout && support.range_is_empty(self.dirty) {
		return self.object, nil
	}
	count := len(self.data) / element_size
	if max(count, 1) > int(max(i32)) / stride {
		return 0, mln_gfx.Gpu_Error_Unsupported(
			fmt.tprintf("a GL buffer of %d elements of %d bytes", count, element_size),
		)
	}
	size := max(count, 1) * stride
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
	// The written elements, at the stride.
	offset, bytes := range.start, self.data[range.start:range.end]
	if stride != element_size {
		first := range.start / element_size
		last := min(support.next_multiple_of(range.end, element_size), whole) / element_size
		length := (last - first) * stride
		if len(spaced) < length {
			resize(spaced, length)
		}
		// The bytes between elements are never read.
		for index in first ..< last {
			copy(spaced[(index - first) * stride:], self.data[index * element_size:][:element_size])
		}
		offset, bytes = first * stride, spaced[:length]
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
	self.element_size, self.stride = element_size, stride
	return self.object, nil
}

// The key of a storage buffer's `Elements`.
@(private)
Elements_Id :: distinct mln_gfx.Buffer_Id

// A uniform buffer that GL has none for: draws set plain uniforms to `Buffer.contents`.
@(private)
Uniform_Contents :: struct {}

// What a buffer is to GL: a GL buffer, a storage buffer's elements in `Gl_Gpu.elements`, which
// draws upload, or a uniform buffer's contents.
@(private)
Buffer_Object :: union #no_nil {
	u32,
	Elements_Id,
	Uniform_Contents,
}

@(private)
Buffer :: struct {
	object:    Buffer_Object, // Owned, deleted with `delete_buffer`.
	usage:     mln_gfx.Buffer_Usage,
	size:      u64,
	// Whether a GL buffer has its storage, which its first write makes, so that one of all
	// its bytes makes and fills it in one call.
	allocated: bool,
	// A uniform buffer's bytes that GL holds, of `uploaded`, so that a write of the bytes it
	// holds already skips the upload.
	contents:  [dynamic]u8, // Owned.
	// The bytes of `contents` that were uploaded, empty for another buffer.
	uploaded:  support.Range(int),
	// Grows by one each time `contents` changes.
	version:   u64,
}

// Frees the bytes, not the GL buffer.
@(private)
buffer_destroy :: proc(self: ^Buffer) {
	delete(self.contents)
	self^ = {}
}

// Makes the storage of a GL buffer that a draw reads before any write, whose bytes are
// undefined. Leaves the buffer bound to its target, an index buffer in the vertex array bound.
@(private)
buffer_allocate :: proc(self: ^Buffer, gl: ^Gl, state: ^State) {
	object, is_buffer := self.object.(u32)
	if self.allocated || !is_buffer {
		return
	}
	self.allocated = true
	target := buffer_target(self.usage)
	gl.BindBuffer(target, object)
	gl.BufferData(target, int(self.size), nil, GL_DYNAMIC_DRAW)
	if self.usage == .Uniform {
		state_forget_uniform_buffer(state, object)
	}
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
	self.version += 1
	return true
}
