package mln_ffi_plugin_abi

// Pooled buffers and reply buffers that keep the hot calls between hosts and
// plugins from allocating.

import "mln:support"

@(private)
MAX_RETAINED_SCRATCH :: 64 * 1024
@(private)
INLINE_REPLY_CAP :: 96

// How many buffers the pool keeps. A host call has up to four in use at once:
// its request, the host's reply and payload, and the guest's copy of the
// payload.
@(private)
SCRATCH_POOL_SIZE :: 4

// The calling thread's pooled buffers, on `support.heap_allocator()`. Whatever
// fills one calls `scratch_pool_register` first, which has them freed when the
// thread ends.
@(private = "file", thread_local)
scratch_pool: [SCRATCH_POOL_SIZE][dynamic]u8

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

// Frees the calling thread's pooled buffers and clears its registration.
@(private = "file")
scratch_release_pool :: proc(data: rawptr) {
	for &slot in scratch_pool {
		delete(slot)
		slot = {}
	}
	scratch_pool_registered = false
}

// A buffer of the calling thread's pool. Its memory is from
// `support.heap_allocator()`.
Scratch_Buf :: distinct [dynamic]u8

// Takes an empty buffer from the calling thread's pool, or a new one when all
// of the pool's are in use. Return it with `scratch_buf_destroy`.
@(require_results)
scratch_buf_take :: proc() -> Scratch_Buf {
	for &slot in scratch_pool {
		if cap(slot) != 0 {
			buf := Scratch_Buf(slot)
			slot = {}
			clear(&buf)
			return buf
		}
	}
	// Allocates when it is first written.
	return make(Scratch_Buf, support.heap_allocator())
}

// Returns the buffer to the calling thread's pool, or frees it when the pool
// is full or the buffer takes more than `MAX_RETAINED_SCRATCH` bytes.
scratch_buf_destroy :: proc(self: ^Scratch_Buf) {
	buf := ([dynamic]u8)(self^)
	self^ = {}
	if cap(buf) == 0 {
		return
	}
	if cap(buf) <= MAX_RETAINED_SCRATCH {
		for &slot in scratch_pool {
			if cap(slot) == 0 {
				scratch_pool_register()
				slot = buf
				return
			}
		}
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
