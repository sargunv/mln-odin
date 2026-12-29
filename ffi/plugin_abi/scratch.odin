package mln_ffi_plugin_abi

// Pooled buffers and reply buffers that keep the hot calls between hosts and
// plugins from allocating.

import "mln:support"

@(private)
MAX_RETAINED_SCRATCH :: 64 * 1024
@(private)
INLINE_REPLY_CAP :: 96

// The calling thread's pooled buffers, on `support.heap_allocator()`: the
// primary one and the secondary one. Whatever fills one calls
// `scratch_pool_register` first, which has them freed when the thread ends.
@(private = "file", thread_local)
scratch_a: [dynamic]u8
@(private = "file", thread_local)
scratch_b: [dynamic]u8

// Whether this thread's pool is registered to be freed when the thread ends;
// `scratch_release_pool` clears it.
@(private = "file", thread_local)
scratch_pool_registered: bool

// Registers `scratch_release_pool` for the calling thread, unless it is.
@(private = "file")
scratch_pool_register :: proc() {
	if scratch_pool_registered {
		return
	}
	scratch_pool_registered = true
	support.thread_destructor_register({run = scratch_release_pool})
}

// Takes the buffer out of `slot`, leaving an empty one.
@(private = "file")
scratch_slot_take :: proc(slot: ^[dynamic]u8) -> [dynamic]u8 {
	buf := slot^
	slot^ = {}
	return buf
}

// Frees the calling thread's pooled buffers and clears its registration.
@(private = "file")
scratch_release_pool :: proc(data: rawptr) {
	delete(scratch_a)
	scratch_a = {}
	delete(scratch_b)
	scratch_b = {}
	scratch_pool_registered = false
}

// A buffer of the calling thread's pool. Its memory is from
// `support.heap_allocator()`.
Scratch_Buf :: distinct [dynamic]u8

// Takes an empty buffer from the calling thread's pool, or a new one when
// nested calls hold the pool's two. Return it with `scratch_buf_destroy`.
@(require_results)
scratch_buf_take :: proc() -> Scratch_Buf {
	scratch_pool_register()
	buf := scratch_slot_take(&scratch_a)
	if cap(buf) == 0 {
		buf = scratch_slot_take(&scratch_b)
	}
	if cap(buf) == 0 {
		// Allocates when it is first written.
		buf = make([dynamic]u8, support.heap_allocator())
	}
	clear(&buf)
	return Scratch_Buf(buf)
}

// Returns the buffer to the calling thread's pool, keeping the two largest
// buffers of at most `MAX_RETAINED_SCRATCH` bytes and freeing the rest.
scratch_buf_destroy :: proc(self: ^Scratch_Buf) {
	buf := scratch_slot_take((^[dynamic]u8)(self))
	if cap(buf) == 0 || cap(buf) > MAX_RETAINED_SCRATCH {
		delete(buf)
		return
	}
	clear(&buf)
	scratch_pool_register()
	if cap(buf) >= cap(scratch_a) {
		buf, scratch_a = scratch_a, buf
	}
	if cap(buf) >= cap(scratch_b) {
		buf, scratch_b = scratch_b, buf
	}
	delete(buf)
}

// The bytes of a reply: in place when they are few, else in a pooled buffer.
// Free it with `reply_bytes_destroy`.
Reply_Bytes :: union #no_nil {
	Reply_Bytes_Empty,
	Reply_Bytes_Inline,
	Scratch_Buf,
	[dynamic]u8, // Owned.
}

Reply_Bytes_Empty :: struct {}

Reply_Bytes_Inline :: struct {
	buf: [INLINE_REPLY_CAP]u8,
	len: u8,
}

reply_bytes_destroy :: proc(self: ^Reply_Bytes) {
	switch &v in self {
	case Reply_Bytes_Empty, Reply_Bytes_Inline:
	case Scratch_Buf:
		scratch_buf_destroy(&v)
	case [dynamic]u8:
		delete(v)
	}
	self^ = Reply_Bytes_Empty{}
}

// A copy of `bytes_`: in place up to `INLINE_REPLY_CAP` bytes, else in a
// `Scratch_Buf`. Free it with `reply_bytes_destroy`.
@(require_results)
reply_bytes_from_slice_inline :: proc(bytes_: []u8) -> Reply_Bytes {
	if len(bytes_) == 0 {
		return Reply_Bytes_Empty{}
	}
	if len(bytes_) <= INLINE_REPLY_CAP {
		inline := Reply_Bytes_Inline {
			len = u8(len(bytes_)),
		}
		copy(inline.buf[:], bytes_)
		return inline
	}
	scratch := scratch_buf_take()
	append(&scratch, ..bytes_)
	return scratch
}

// Borrowed: valid until `self` changes or is destroyed.
@(require_results)
reply_bytes_as_slice :: proc(self: ^Reply_Bytes) -> []u8 {
	switch &v in self {
	case Reply_Bytes_Empty:
		return nil
	case Reply_Bytes_Inline:
		return v.buf[:v.len]
	case Scratch_Buf:
		return v[:]
	case [dynamic]u8:
		return v[:]
	}
	return nil
}
