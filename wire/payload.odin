package mln_wire

// Byte arrays that travel beside a message.
//
// In a message written with `Payloads` in its context, an array of at
// least `PAYLOAD_MIN` bytes is not written into the message: it is moved to
// the payloads, and the message refers to it by index. Reading the message
// with its payloads in the context gives them back to the arrays that refer
// to them, as they are. Fields opt in with `wire:"with=.."`: `bytes`
// for a `[dynamic]u8`, `shared_bytes` for a `^Shared_Bytes` and `pod` for a
// `[dynamic]` of plain values (vertices, indices). Without payloads in the
// context the arrays are written in the message.
//
// A `^Shared_Bytes` travels as itself, which an instance on another thread of this
// process reads without a copy. In a browser the payloads go to another module, so each
// array is copied out of the module's memory once, into the JavaScript array that is
// transferred (`Host_Bytes`), and the other module reads them as the arrays they arrived
// in. Each field copies its array into the module's memory, but for `pod_read_values`
// and `raw_read`, whose callers can keep it where it is. A decoded image can travel as an
// `ImageBitmap` (`bitmap_write`), which only payloads carry.

import "base:runtime"
import "core:slice"
import "mln:support"

// A payload as a message is read with it. Free it with `payload_destroy`.
Payload :: union #no_nil {
	[dynamic]u8, // Owned.
	// Bytes that the writer shares: another thread reads them without a copy.
	^Shared_Bytes, // Strong.
	// A JavaScript array, outside the module's memory.
	Host_Bytes, // Owned.
	// A decoded image, outside the module's memory.
	^Host_Bitmap, // Strong.
}

// A byte vector behind a reference count, such as an encoded tile or image.
// Crosses threads: nobody changes the bytes while the vector is shared.
Shared_Bytes :: struct {
	using arc: support.Arc,
	bytes:     [dynamic]u8, // Owned.
}

// Takes ownership of `bytes_`. Returns memory from `allocator` with one strong
// reference; release it with `support.arc_release`.
@(require_results)
shared_bytes_create :: proc(bytes_: [dynamic]u8, allocator := context.allocator) -> ^Shared_Bytes {
	return support.arc_create(Shared_Bytes{bytes = bytes_}, shared_bytes_destroy, allocator)
}

@(private = "file")
shared_bytes_destroy :: proc(self: ^Shared_Bytes) {
	delete(self.bytes)
}

payload_destroy :: proc(p: ^Payload) {
	switch &bytes_ in p {
	case [dynamic]u8:
		delete(bytes_)
	case ^Shared_Bytes:
		support.arc_release(bytes_)
	case Host_Bytes:
		host_bytes_destroy(&bytes_)
	case ^Host_Bitmap:
		support.arc_release(bytes_)
	}
	p^ = {}
}

// Copies the bytes, or shares the shared ones again. Returns memory from
// `allocator`; free it with `payload_destroy`.
@(require_results)
payload_clone :: proc(p: ^Payload, allocator := context.allocator) -> Payload {
	switch &bytes_ in p {
	case [dynamic]u8:
		return slice.clone_to_dynamic(bytes_[:], allocator)
	case ^Shared_Bytes:
		return support.arc_clone(bytes_)
	case Host_Bytes:
		return host_bytes_clone(&bytes_)
	case ^Host_Bitmap:
		return support.arc_clone(bytes_)
	}
	return {}
}

// Whether both are of the same variant, with the same bytes, or the same bitmap.
@(require_results)
payload_equal :: proc(a, b: ^Payload) -> bool {
	switch &x in a {
	case [dynamic]u8:
		y := b.([dynamic]u8) or_return
		return slice.equal(x[:], y[:])
	case ^Shared_Bytes:
		y := b.(^Shared_Bytes) or_return
		return slice.equal(x.bytes[:], y.bytes[:])
	case Host_Bytes:
		y := (&b.(Host_Bytes)) or_return
		return host_bytes_equal(&x, y)
	case ^Host_Bitmap:
		y := b.(^Host_Bitmap) or_return
		return x == y
	}
	return false
}

// The number of bytes: for a bitmap, of its RGBA8 texels.
@(require_results)
payload_len :: proc(p: ^Payload) -> int {
	switch &bytes_ in p {
	case [dynamic]u8:
		return len(bytes_)
	case ^Shared_Bytes:
		return len(bytes_.bytes)
	case Host_Bytes:
		return bytes_.len
	case ^Host_Bitmap:
		return 4 * int(bytes_.width) * int(bytes_.height)
	}
	return 0
}

// The bytes in memory: a JavaScript array's, copied, and shared bytes copied (into
// memory from `allocator`) unless this held the last reference, whose vector is taken as
// it is. A bitmap has none. Takes ownership of `p`.
@(require_results)
payload_into_bytes :: proc(p: Payload, allocator := context.allocator) -> [dynamic]u8 {
	switch bytes_ in p {
	case [dynamic]u8:
		return bytes_
	case ^Shared_Bytes:
		if unwrapped, unique := support.arc_try_take(bytes_); unique {
			return unwrapped.bytes
		}
		copied_ := slice.clone_to_dynamic(bytes_.bytes[:], allocator)
		support.arc_release(bytes_)
		return copied_
	case Host_Bytes:
		array := bytes_
		copied_ := host_bytes_to_list(&array, u8, allocator)
		host_bytes_destroy(&array)
		return copied_
	case ^Host_Bitmap:
		support.arc_release(bytes_)
		return make([dynamic]u8, allocator)
	}
	return nil
}

// The bytes in memory, shared: owned bytes, or a copy of a JavaScript array's, move
// behind a new reference count, from `allocator`. A bitmap has none. Takes ownership of `p`.
@(require_results)
payload_into_shared :: proc(p: Payload, allocator := context.allocator) -> ^Shared_Bytes {
	switch bytes_ in p {
	case ^Shared_Bytes:
		return bytes_
	case [dynamic]u8:
		return shared_bytes_create(bytes_, allocator)
	case Host_Bytes, ^Host_Bitmap:
		return shared_bytes_create(payload_into_bytes(p, allocator), allocator)
	}
	return nil
}

// The smallest array that travels as a payload.
@(private)
PAYLOAD_MIN :: 4096

// The payloads of one message, as a part of the context it is written or
// read in: those written so far, or those not read yet. Free it with
// `payloads_destroy`.
Payloads :: struct {
	slots:     [dynamic]Maybe(Payload), // Owned.
	allocator: runtime.Allocator,
}

// Frees every payload not taken.
payloads_destroy :: proc(p: ^Payloads) {
	for &slot in p.slots {
		if payload, ok := &slot.?; ok {
			payload_destroy(payload)
		}
	}
	delete(p.slots)
	p^ = {}
}

// The payloads of a message to write.
@(require_results)
payloads_make :: proc(allocator := context.allocator) -> Payloads {
	return {slots = make([dynamic]Maybe(Payload), allocator), allocator = allocator}
}

// The payloads written. Takes ownership of `p`; the result is from its
// allocator.
@(require_results)
payloads_into_list :: proc(p: Payloads) -> [dynamic]Payload {
	payloads := make([dynamic]Payload, 0, len(p.slots), p.allocator)
	for slot in p.slots {
		if payload, ok := slot.?; ok {
			append(&payloads, payload)
		}
	}
	delete(p.slots)
	return payloads
}

// The payloads of a message to read. Takes ownership of `payloads`; the
// result's list is from `allocator`.
@(require_results)
payloads_from_dynamic :: proc(payloads: [dynamic]Payload, allocator := context.allocator) -> Payloads {
	slots := make([dynamic]Maybe(Payload), 0, len(payloads), allocator)
	for payload in payloads {
		append(&slots, payload)
	}
	delete(payloads)
	return {slots = slots, allocator = allocator}
}

// Moves `payload` to `payloads` and writes 1 and its index. Takes ownership of
// `payload`.
@(private = "file")
write_index :: proc(payloads: ^Payloads, payload: Payload, w: ^Writer) {
	append(&payloads.slots, payload)
	writer_push(w, 1)
	write_varint(w, u64(len(payloads.slots) - 1))
}

// Writes 0 and `bytes_` in the message.
@(private = "file")
write_inline :: proc(bytes_: []u8, w: ^Writer) {
	writer_push(w, 0)
	write_varint(w, u64(len(bytes_)))
	writer_extend_from_slice(w, bytes_)
}

// The payload of a copy of `bytes_`, in a browser in the array that is transferred.
// Returns memory from `allocator`.
@(private = "file", require_results)
copied_payload :: proc(bytes_: []u8, allocator := context.allocator) -> Payload {
	when ODIN_OS == .JS {
		return host_bytes_from_slice(bytes_)
	} else {
		return slice.clone_to_dynamic(bytes_, allocator)
	}
}

// Writes an array: 0 and the bytes in the message, or 1 and the index of
// the payload it moved to.
@(private = "file")
write :: proc(bytes_: []u8, w: ^Writer) {
	if len(bytes_) >= PAYLOAD_MIN {
		if payloads, ok := context_part(w.context_, Payloads); ok {
			write_index(payloads, copied_payload(bytes_, payloads.allocator), w)
			return
		}
	}
	write_inline(bytes_, w)
}

// Writes a shared array as `write` does, sharing it with the payload
// rather than copying it, but in a browser.
@(private = "file")
write_shared :: proc(bytes_: ^Shared_Bytes, w: ^Writer) {
	if len(bytes_.bytes) >= PAYLOAD_MIN {
		if payloads, ok := context_part(w.context_, Payloads); ok {
			when ODIN_OS == .JS {
				write_index(payloads, copied_payload(bytes_.bytes[:]), w)
			} else {
				write_index(payloads, support.arc_clone(bytes_), w)
			}
			return
		}
	}
	write_inline(bytes_.bytes[:], w)
}

// An array as it arrived. Bytes in the message can be copied straight to their
// destination.
@(private = "file")
Array :: union #no_nil {
	[]u8, // Borrowed: valid while the message lives.
	Payload, // Owned.
}

// Reads what `write` wrote.
@(private = "file")
read_array :: proc(r: ^Reader) -> (array: Array, ok: bool) {
	switch reader_byte(r) or_return {
	case 0:
		len_ := reader_length(r) or_return
		return reader_take(r, len_) or_return, true
	case 1:
		index := reader_varint(r) or_return
		if payloads, found := context_part(r.context_, Payloads); found && index < u64(len(payloads.slots)) {
			if taken, left := payloads.slots[index].?; left {
				payloads.slots[index] = nil
				return taken, true
			}
		}
		reader_fail(r, "a payload the message doesn't have")
		return
	case:
		reader_fail_tag(r)
		return
	}
}

// Reads what `write` wrote. Bytes in the message are copied into memory
// from `context.allocator`.
@(private = "file")
read_payload :: proc(r: ^Reader) -> (payload: Payload, ok: bool) {
	switch array in read_array(r) or_return {
	case []u8:
		return slice.clone_to_dynamic(array), true
	case Payload:
		return array, true
	}
	return
}

// Reads an array's bytes: not a bitmap.
@(private = "file")
read_bytes :: proc(r: ^Reader) -> (payload: Payload, ok: bool) {
	payload = read_payload(r) or_return
	if _, is_bitmap := payload.(^Host_Bitmap); is_bitmap {
		payload_destroy(&payload)
		reader_fail(r, "an image where bytes belong")
		return
	}
	return payload, true
}

// For a `[dynamic]u8`: `wire:"with=mln_wire.bytes"`.
bytes_write :: proc(self: ^[dynamic]u8, w: ^Writer) {
	write(self[:], w)
}

// Reads into memory from `context.allocator`.
bytes_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == [dynamic]u8 {
	payload := read_bytes(r) or_return
	return payload_into_bytes(payload), true
}

// For a `^Shared_Bytes`: `wire:"with=mln_wire.shared_bytes"`.
shared_bytes_write :: proc(self: ^^Shared_Bytes, w: ^Writer) {
	write_shared(self^, w)
}

// Returns a strong reference, from `context.allocator` when the bytes are new.
shared_bytes_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == ^Shared_Bytes {
	payload := read_bytes(r) or_return
	return payload_into_shared(payload), true
}

// For an array kept as the payload it travels as, `wire:"with=mln_wire.raw"`.
// Writes what `bytes_write` or `shared_bytes_write` writes for its variant. A JavaScript
// array travels as another reference to it.
raw_write :: proc(self: ^Payload, w: ^Writer) {
	switch &bytes_ in self {
	case [dynamic]u8:
		write(bytes_[:], w)
	case ^Shared_Bytes:
		write_shared(bytes_, w)
	case Host_Bytes:
		if bytes_.len >= PAYLOAD_MIN {
			if payloads, ok := context_part(w.context_, Payloads); ok {
				write_index(payloads, host_bytes_clone(&bytes_), w)
				return
			}
		}
		write_inline(host_bytes_to_list(&bytes_, u8, context.temp_allocator)[:], w)
	case ^Host_Bitmap:
		writer_fail(w, "an image where bytes belong")
	}
}

raw_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == Payload {
	return read_bytes(r)
}

// Writes a decoded image in an `ImageBitmap`, which only travels as a payload: without
// payloads in the context it can't be written.
bitmap_write :: proc(self: ^Host_Bitmap, w: ^Writer) {
	if payloads, ok := context_part(w.context_, Payloads); ok {
		write_index(payloads, support.arc_clone(self), w)
	} else {
		writer_fail(w, "an image bitmap without payloads to travel in")
	}
}

// Reads what `bitmap_write` wrote. Returns a strong reference.
bitmap_read :: proc(r: ^Reader) -> (bitmap: ^Host_Bitmap, ok: bool) {
	payload := read_payload(r) or_return
	if bitmap, ok = payload.(^Host_Bitmap); !ok {
		payload_destroy(&payload)
		reader_fail(r, "bytes where an image bitmap belongs")
	}
	return
}

// For a `[dynamic]` of plain values, without pointers or padding: as their
// bytes (`wire:"with=mln_wire.pod"`).
pod_write :: proc(self: ^[dynamic]$T, w: ^Writer) {
	write(slice.to_bytes(self[:]), w)
}

// Reads into memory from `context.allocator`.
pod_read :: proc($D: typeid/[dynamic]$T, r: ^Reader) -> (value: D, ok: bool) {
	read := pod_read_values(T, r) or_return
	switch &values in read {
	case [dynamic]T:
		return values, true
	case Host_Bytes:
		defer host_bytes_destroy(&values)
		return host_bytes_to_list(&values, T), true
	}
	return
}

// Plain values, in memory or in the JavaScript array they arrived in.
Pod_Values :: union($T: typeid) #no_nil {
	[dynamic]T, // Owned.
	Host_Bytes, // Owned.
}

// Reads what `pod_write` wrote: a copy in memory from `context.allocator`, or
// the JavaScript array, left where it is.
pod_read_values :: proc($T: typeid, r: ^Reader) -> (values: Pod_Values(T), ok: bool) where size_of(T) > 0 {
	whole :: proc(r: ^Reader, len_: int) -> bool {
		if len_ % size_of(T) != 0 {
			reader_fail(r, "bytes that are not a whole number of values")
			return false
		}
		return true
	}
	array := read_array(r) or_return
	bytes_: []u8
	switch &source in array {
	case []u8:
		bytes_ = source
	case Payload:
		switch &payload in source {
		case [dynamic]u8:
			bytes_ = payload[:]
		case ^Shared_Bytes:
			bytes_ = payload.bytes[:]
		case Host_Bytes:
			if !whole(r, payload.len) {
				host_bytes_destroy(&payload)
				return
			}
			return payload, true
		case ^Host_Bitmap:
			payload_destroy(&source)
			reader_fail(r, "an image where bytes belong")
			return
		}
	}
	defer if payload, is_external := &array.(Payload); is_external {
		payload_destroy(payload)
	}
	whole(r, len(bytes_)) or_return
	// Copied, as the bytes that arrived may not have `T`'s alignment.
	copied := make([dynamic]T, len(bytes_) / size_of(T))
	copy(slice.to_bytes(copied[:]), bytes_)
	return copied, true
}
