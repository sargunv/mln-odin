// The protocol between a plugin host (`ffi/c`) and the plugins it loads
// (`ffi/plugin_c`), in one process or across the memories of two Wasm modules:
// nothing in a message points into the sender's memory.
//
// A call has an opcode (`Host_Op`, `Guest_Op`), a request and a payload of bulk
// bytes. Requests and replies are plain structs of the C header
// `maplibre_plugin_abi.h` (`*_Pod`), messages in the binary form of `mln_wire`
// (`encode_wire`, `decode_wire`), or, for descriptors that a plugin registers
// once, JSON (`encode_json`, `decode_json`). `raw_generated.odin` mirrors the
// header itself.
//
// This package knows nothing of the engine: it never imports `mln_engine`,
// `mln_style`, `mln_gfx`, `mln_c` or `mln_plugin`.
package mln_ffi_plugin_abi

import "base:intrinsics"
import "base:runtime"
import "core:strings"

import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Plugin ABI epoch (`MLN_PLUGIN_ABI_VERSION` in `maplibre_plugin_abi.h`). It
// stays at zero until ABI compatibility across releases is guaranteed.
ABI_VERSION :: u32(0)

// `MLN_PLUGIN_DEFAULT_SYMBOL` from `maplibre_plugin_abi.h`.
DEFAULT_SYMBOL :: "mln_plugin_entry"

// `MLN_PLUGIN_TILE_EXTENT` from `maplibre_plugin_abi.h`.
TILE_EXTENT :: i32(8192)

// `MLN_PLUGIN_WASM_BUFFER_ALIGN` from `maplibre_plugin_abi.h`.
WASM_BUFFER_ALIGN :: 8

// Why a message couldn't be written or read; nil is success. The text of
// `Abi_Error_Wire_Encode` and `Abi_Error_Json` is in temp memory; keep it with
// `abi_error_clone`. The other texts are static.
Abi_Error :: union {
	Abi_Error_Wire_Encode,
	Abi_Error_Wire_Decode,
	Abi_Error_Json,
	Abi_Error_Invalid_Pod_Length,
	Abi_Error_Invalid_Payload_Stride,
	Abi_Error_Invalid_Value,
}

Abi_Error_Wire_Encode :: distinct string
// A static string.
Abi_Error_Wire_Decode :: distinct string
Abi_Error_Json :: distinct string
Abi_Error_Invalid_Pod_Length :: struct {
	expected: int,
	actual:   int,
}
Abi_Error_Invalid_Payload_Stride :: struct {
	stride: int,
	actual: int,
}
// A static string.
Abi_Error_Invalid_Value :: distinct string

// `err` with a text that lives in temp memory copied into `allocator`. Free it
// with `abi_error_destroy` and the same allocator.
abi_error_clone :: proc(err: Abi_Error, allocator := context.allocator) -> Abi_Error {
	#partial switch e in err {
	case Abi_Error_Wire_Encode:
		return Abi_Error_Wire_Encode(strings.clone(string(e), allocator))
	case Abi_Error_Json:
		return Abi_Error_Json(strings.clone(string(e), allocator))
	}
	return err
}

// Frees an error made by `abi_error_clone` with `allocator`.
abi_error_destroy :: proc(err: ^Abi_Error, allocator := context.allocator) {
	#partial switch e in err {
	case Abi_Error_Wire_Encode:
		delete(string(e), allocator)
	case Abi_Error_Json:
		delete(string(e), allocator)
	}
	err^ = nil
}

abi_error_equal :: proc(a, b: Abi_Error) -> bool {
	return a == b
}

abi_error_format :: proc(b: ^strings.Builder, err: Abi_Error) {
	switch e in err {
	case Abi_Error_Wire_Encode:
		strings.write_string(b, "wire encode failed: ")
		strings.write_string(b, string(e))
	case Abi_Error_Wire_Decode:
		strings.write_string(b, "wire decode failed: ")
		strings.write_string(b, string(e))
	case Abi_Error_Json:
		strings.write_string(b, "JSON codec failed: ")
		strings.write_string(b, string(e))
	case Abi_Error_Invalid_Pod_Length:
		strings.write_string(b, "invalid POD buffer length: expected at least ")
		strings.write_int(b, e.expected)
		strings.write_string(b, ", got ")
		strings.write_int(b, e.actual)
	case Abi_Error_Invalid_Payload_Stride:
		strings.write_string(b, "invalid payload length ")
		strings.write_int(b, e.actual)
		strings.write_string(b, ": not a multiple of stride ")
		strings.write_int(b, e.stride)
	case Abi_Error_Invalid_Value:
		strings.write_string(b, "invalid ABI value: ")
		strings.write_string(b, string(e))
	}
}

// `message` as an error: moves it from `allocator` into temp memory.
@(private)
wire_encode_error :: proc(message: string, allocator: runtime.Allocator) -> Abi_Error {
	text := strings.clone(message, context.temp_allocator)
	delete(message, allocator)
	return Abi_Error_Wire_Encode(text)
}

@(private = "file")
json_error :: proc(err: serde_json.Error) -> Abi_Error {
	if err == nil {
		return nil
	}
	return Abi_Error_Json(serde_json.error_text(err))
}

// Writes a message with this package's `wire_write`. An array or a `Maybe` of
// this package's types (a whole message is one for a few opcodes) is written
// here, since `mln_wire` can write only those of its own types.
@(private)
wire_value_write :: proc(value: ^$T, w: ^mln_wire.Writer) {
	when intrinsics.type_is_dynamic_array(T) {
		mln_wire.write_varint(w, u64(len(value)))
		for &item in value {
			wire_value_write(&item, w)
		}
	} else when intrinsics.type_is_union(T) {
		when intrinsics.type_union_variant_count(T) == 1 {
			if item, ok := &value.?; ok {
				mln_wire.writer_push(w, 1)
				wire_value_write(item, w)
			} else {
				mln_wire.writer_push(w, 0)
			}
		} else {
			wire_write(value, w)
		}
	} else {
		wire_write(value, w)
	}
}

// Reads what `wire_value_write` wrote. When it fails, `value` is zero, but an
// array holds the items read before that: free `value` whatever `ok` is.
@(private)
wire_value_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	when intrinsics.type_is_dynamic_array(T) {
		E :: intrinsics.type_elem_type(T)
		len_ := mln_wire.reader_length_of(r, E) or_return
		value = make(T, 0, len_)
		for _ in 0 ..< len_ {
			item, item_ok := wire_value_read(E, r)
			// A failed item is appended too: it may own what it read.
			append(&value, item)
			if !item_ok {
				return value, false
			}
		}
		return value, true
	} else when intrinsics.type_is_union(T) {
		when intrinsics.type_union_variant_count(T) == 1 {
			switch mln_wire.reader_byte(r) or_return {
			case 0:
				return nil, true
			case 1:
				return wire_value_read(intrinsics.type_variant_type_of(T, 0), r)
			case:
				mln_wire.reader_fail(r, "invalid option")
				return nil, false
			}
		} else {
			return wire_message_read(T, r)
		}
	} else {
		return wire_message_read(T, r)
	}
}

// This package's `wire_read`, but with a zero value when it fails: a failed
// read has freed what it read, and what it returned must not be used.
@(private = "file")
wire_message_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	return wire_read(T, r) or_return, true
}

// Encodes a message to bytes. The bytes are from `allocator`; the error text
// lives in temp memory.
encode_wire :: proc(value: ^$T, allocator := context.allocator) -> (bytes_: [dynamic]u8, err: Abi_Error) {
	// Not `mln_wire.to_bytes`, which doesn't know this package's types.
	w := mln_wire.writer_make(allocator)
	wire_value_write(value, &w)
	written, error := mln_wire.writer_finish(w)
	if message, failed := error.?; failed {
		return nil, wire_encode_error(message, allocator)
	}
	return written, nil
}

// Encodes a message into `out`, clearing any previous contents while retaining
// its heap capacity for reuse across calls. Writes with `out`'s allocator; the
// error text lives in temp memory.
encode_wire_into :: proc(value: ^$T, out: ^[dynamic]u8) -> (err: Abi_Error) {
	writer := take_writer(out)
	wire_value_write(value, &writer)
	return finish_into(writer, out)
}

// Decodes a message from bytes. What the value owns is from `allocator`; free
// it whatever `err` is.
decode_wire :: proc($T: typeid, bytes_: []u8, allocator := context.allocator) -> (value: T, err: Abi_Error) {
	context.allocator = allocator
	// Not `mln_wire.from_slice`, which doesn't know this package's types.
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read, read_ok := wire_value_read(T, &r)
	if !read_ok {
		return read, wire_decode_error(&r)
	}
	if len(r.bytes) != 0 {
		return read, Abi_Error_Wire_Decode("bytes after the end")
	}
	return read, nil
}

// Encodes a descriptor to JSON. The bytes are from `allocator`; the error text
// lives in temp memory.
encode_json :: proc(value: ^$T, allocator := context.allocator) -> (bytes_: [dynamic]u8, err: Abi_Error) {
	b := strings.builder_make(allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	descriptor_to_json(value, &s)
	return b.buf, nil
}

// Decodes a descriptor from JSON. What the value owns is from `allocator`; free
// it whatever `err` is. The error text lives in temp memory.
decode_json :: proc($T: typeid, bytes_: []u8, allocator := context.allocator) -> (value: T, err: Abi_Error) {
	d := serde_json.deserializer_from_str(string(bytes_), context.temp_allocator)
	defer serde_json.deserializer_destroy(&d)
	read, read_err := descriptor_from_json(T, &d, allocator)
	if read_err == nil {
		read_err = serde_json.deserializer_end(&d)
	}
	return read, json_error(read_err)
}

// `decode_json`, but empty input is the zero value.
decode_json_or_default :: proc(
	$T: typeid,
	bytes_: []u8,
	allocator := context.allocator,
) -> (
	value: T,
	err: Abi_Error,
) {
	if len(bytes_) == 0 {
		return {}, nil
	}
	return decode_json(T, bytes_, allocator)
}
