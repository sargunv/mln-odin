package mln_third_party_mlt_core

import "core:slice"

// Serialize an unknown layer record directly to the encoder data section.
//
// Writes the complete `[varint(size)][tag][value]` record - the bytes are
// already in wire format so no `hdr`/`meta` split is needed.
//
// Takes ownership of `enc`, which it frees when it fails. Returns `enc`; free
// it with `encoder_destroy`.
encoded_unknown_write_to :: proc(self: ^Encoded_Unknown, enc: Encoder) -> (out: Encoder, err: Mlt_Error) {
	enc := enc
	defer if err != nil {
		encoder_destroy(&enc)
	}
	size := encoded_unknown_size(self) or_return
	data := &enc.data
	dynamic_write_varint(data, size)
	append(data, self.tag)
	append(data, ..self.value[:])
	return enc, nil
}

// The record's length after its size varint: the tag byte and the value.
@(private = "file")
encoded_unknown_size :: proc(self: ^Encoded_Unknown) -> (size: u32, err: Mlt_Error) {
	buffer_len := try_from_int(u32(len(self.value)), len(self.value) <= int(max(u32))) or_return
	return checked_sum2(buffer_len, 1)
}

// Copies the layer's bytes. Returns memory from `allocator`; free it with
// `encoded_unknown_destroy`.
@(require_results)
encoded_unknown_from_unknown :: proc(u: Unknown, allocator := context.allocator) -> Encoded_Unknown {
	return {tag = u.tag, value = slice.clone_to_dynamic(u.value, allocator)}
}
