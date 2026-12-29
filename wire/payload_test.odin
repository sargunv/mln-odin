#+test
#+private file
package mln_wire

import "core:slice"
import "core:testing"
import "mln:support/testkit"

// derive(Wire)
@(private = "package")
Message :: struct {
	small:  [dynamic]u8 `wire:"with=bytes"`, // Owned.
	large:  [dynamic]u8 `wire:"with=bytes"`, // Owned.
	values: [dynamic][2]u16 `wire:"with=pod"`, // Owned.
}

@(private = "package")
message_destroy :: proc(m: ^Message) {
	delete(m.small)
	delete(m.large)
	delete(m.values)
	m^ = {}
}

@(private = "package")
message_equal :: proc(a, b: ^Message) -> bool {
	return(
		slice.equal(a.small[:], b.small[:]) &&
		slice.equal(a.large[:], b.large[:]) &&
		slice.equal(a.values[:], b.values[:]) \
	)
}

message :: proc() -> Message {
	m := Message {
		small  = slice.clone_to_dynamic([]u8{1, 2, 3}),
		large  = make([dynamic]u8, PAYLOAD_MIN),
		values = make([dynamic][2]u16, PAYLOAD_MIN),
	}
	for &b in m.large {
		b = 7
	}
	for &v in m.values {
		v = {1, 2}
	}
	return m
}

// With payloads in the context, the large arrays travel beside the
// message; without, everything is in it.
@(test)
payload__tests__large_arrays_travel_beside_the_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	written := payloads_make()
	m := message()
	written_parts := [?]any{written}
	bytes_, err := to_bytes_in(&m, written_parts[:])
	defer delete(bytes_, context.allocator)
	message_destroy(&m)
	testing.expect(t, err == nil)
	payloads := payloads_into_list(written)
	testing.expect_value(t, len(payloads), 2)
	testing.expect(t, len(bytes_) < 32)
	to_read := payloads_from_dynamic(payloads)
	defer payloads_destroy(&to_read)
	to_read_parts := [?]any{to_read}
	decoded, decode_err := from_slice_in(Message, bytes_, to_read_parts[:])
	defer message_destroy(&decoded)
	testing.expect_value(t, decode_err, Error(""))
	expected := message()
	defer message_destroy(&expected)
	testing.expect(t, message_equal(&decoded, &expected))

	inline_message := message()
	inline, inline_err := to_bytes(&inline_message)
	defer delete(inline, context.allocator)
	message_destroy(&inline_message)
	testing.expect(t, inline_err == nil)
	testing.expect(t, len(inline) > 5 * PAYLOAD_MIN)
	read, read_err := from_slice(Message, inline)
	defer message_destroy(&read)
	testing.expect_value(t, read_err, Error(""))
	testing.expect(t, message_equal(&read, &expected))
}

@(test)
payload__tests__plain_values_require_whole_elements :: proc(t: ^testing.T) {
	testkit.begin(t)
	inline := Reader {
		bytes = {0, 3, 1, 2, 3},
	}
	_, ok := pod_read([dynamic]u16, &inline)
	testing.expect(t, !ok)

	list := make([dynamic]Payload)
	append(&list, slice.clone_to_dynamic([]u8{1, 2, 3}))
	payloads := payloads_from_dynamic(list)
	defer payloads_destroy(&payloads)
	parts := [?]any{payloads}
	external := Reader {
		bytes    = {1, 0},
		context_ = parts[:],
	}
	_, ok = pod_read([dynamic]u16, &external)
	testing.expect(t, !ok)
}

// A message that refers to a payload it doesn't have is malformed.
@(test)
payload__tests__missing_payloads_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	written := payloads_make()
	defer payloads_destroy(&written)
	m := message()
	defer message_destroy(&m)
	written_parts := [?]any{written}
	bytes_, err := to_bytes_in(&m, written_parts[:])
	defer delete(bytes_, context.allocator)
	testing.expect(t, err == nil)
	empty := payloads_make()
	defer payloads_destroy(&empty)
	empty_parts := [?]any{empty}
	decoded, decode_err := from_slice_in(Message, bytes_, empty_parts[:])
	defer message_destroy(&decoded)
	testing.expect(t, decode_err != "")
}
