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

import "base:runtime"
import "core:slice"
import "mln:support"

// A payload as a message is read with it. Free it with `payload_destroy`.
Payload :: union #no_nil {
	[dynamic]u8, // Owned.
	// Bytes that the writer shares: another thread reads them without a copy.
	^Shared_Bytes, // Strong.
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
	}
	return {}
}

// Whether both are of the same variant, with the same bytes.
@(require_results)
payload_equal :: proc(a, b: ^Payload) -> bool {
	switch &x in a {
	case [dynamic]u8:
		y := b.([dynamic]u8) or_return
		return slice.equal(x[:], y[:])
	case ^Shared_Bytes:
		y := b.(^Shared_Bytes) or_return
		return slice.equal(x.bytes[:], y.bytes[:])
	}
	return false
}

@(require_results)
payload_len :: proc(p: ^Payload) -> int {
	switch &bytes_ in p {
	case [dynamic]u8:
		return len(bytes_)
	case ^Shared_Bytes:
		return len(bytes_.bytes)
	}
	return 0
}

// The bytes: shared bytes copied (into memory from `allocator`) unless this
// held the last reference, whose vector is taken as it is. Takes ownership
// of `p`.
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
	}
	return nil
}

// The bytes, shared: owned bytes move behind a new reference count, from
// `allocator`. Takes ownership of `p`.
@(require_results)
payload_into_shared :: proc(p: Payload, allocator := context.allocator) -> ^Shared_Bytes {
	switch bytes_ in p {
	case ^Shared_Bytes:
		return bytes_
	case [dynamic]u8:
		return shared_bytes_create(bytes_, allocator)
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

// Writes an array: 0 and the bytes in the message, or 1 and the index of
// the payload it moved to.
@(private = "file")
write :: proc(bytes_: []u8, w: ^Writer) {
	if len(bytes_) >= PAYLOAD_MIN {
		if payloads, ok := context_part(w.context_, Payloads); ok {
			write_index(payloads, slice.clone_to_dynamic(bytes_, payloads.allocator), w)
			return
		}
	}
	write_inline(bytes_, w)
}

// Writes a shared array as `write` does, sharing it with the payload
// rather than copying it.
@(private = "file")
write_shared :: proc(bytes_: ^Shared_Bytes, w: ^Writer) {
	if len(bytes_.bytes) >= PAYLOAD_MIN {
		if payloads, ok := context_part(w.context_, Payloads); ok {
			write_index(payloads, support.arc_clone(bytes_), w)
			return
		}
	}
	write_inline(bytes_.bytes[:], w)
}

// Reads what `write` wrote. Bytes in the message are copied into memory
// from `context.allocator`.
@(private = "file")
read_payload :: proc(r: ^Reader) -> (payload: Payload, ok: bool) {
	switch reader_byte(r) or_return {
	case 0:
		len_ := reader_length(r) or_return
		taken := reader_take(r, len_) or_return
		return slice.clone_to_dynamic(taken), true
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

// For a `[dynamic]u8`: `wire:"with=mln_wire.bytes"`.
bytes_write :: proc(self: ^[dynamic]u8, w: ^Writer) {
	write(self[:], w)
}

// Reads into memory from `context.allocator`.
bytes_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == [dynamic]u8 {
	payload := read_payload(r) or_return
	return payload_into_bytes(payload), true
}

// For a `^Shared_Bytes`: `wire:"with=mln_wire.shared_bytes"`.
shared_bytes_write :: proc(self: ^^Shared_Bytes, w: ^Writer) {
	write_shared(self^, w)
}

// Returns a strong reference, from `context.allocator` when the bytes are new.
shared_bytes_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == ^Shared_Bytes {
	payload := read_payload(r) or_return
	return payload_into_shared(payload), true
}

// For an array kept as the payload it travels as, `wire:"with=mln_wire.raw"`.
// Writes what `bytes_write` or `shared_bytes_write` writes for its variant.
raw_write :: proc(self: ^Payload, w: ^Writer) {
	switch &bytes_ in self {
	case [dynamic]u8:
		write(bytes_[:], w)
	case ^Shared_Bytes:
		write_shared(bytes_, w)
	}
}

raw_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == Payload {
	return read_payload(r)
}

// For a `[dynamic]` of plain values, without pointers or padding: as their
// bytes (`wire:"with=mln_wire.pod"`).
pod_write :: proc(self: ^[dynamic]$T, w: ^Writer) {
	write(slice.to_bytes(self[:]), w)
}

// Reads into memory from `context.allocator`.
pod_read :: proc($D: typeid/[dynamic]$T, r: ^Reader) -> (value: D, ok: bool) {
	payload := pod_read_payload(T, r) or_return
	bytes_ := payload_into_bytes(payload)
	defer delete(bytes_)
	// Copied, as the bytes that arrived may not have `T`'s alignment.
	value = make(D, len(bytes_) / size_of(T))
	copy(slice.to_bytes(value[:]), bytes_[:])
	return value, true
}

// The values' bytes as they arrived, a whole number of `T`s.
pod_read_payload :: proc($T: typeid, r: ^Reader) -> (payload: Payload, ok: bool) {
	payload = read_payload(r) or_return
	if payload_len(&payload) % size_of(T) != 0 {
		payload_destroy(&payload)
		reader_fail(r, "bytes that are not a whole number of values")
		return
	}
	return payload, true
}
