// Package mln_wire is a compact binary encoding for the values that cross
// between the map's side and its tile workers (`mln_engine`'s
// worker_worker_codec.odin), and between a plugin and its host
// (`mln_ffi_plugin_abi`).
//
// A value writes itself to a `Writer`'s bytes and reads itself from a `Reader`
// over a slice. The encoding is postcard's: unsigned integers as LEB128
// varints, signed ones zigzagged first, floats as their little-endian bytes, a
// sequence as its length and its items, a `Maybe` as a byte 0 or 1 and its
// value, a struct as its fields in order and a union as its variant's index and
// then the variant's fields.
//
// A type crosses through the pair
//
//	x_write :: proc(self: ^X, w: ^Writer)
//	x_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool)
//
// which the marker `// derive(Wire)` on a struct or a union generates
// (tools/derive_gen). A pair written by hand is marked `// impl(Wire)`, which
// adds it to the groups `wire_write` and `wire_read`. A read that returns
// `ok = false` has recorded why in the reader (`reader_fail`) and freed what it
// read: what it returns is not a value. What a value read owns is from
// `context.allocator`.
//
// A value that needs more than its bytes to cross, such as the registry
// that a name resolves against, gets it from the `Context` that the
// writer or reader was made with.
//
// Fields opt in to how some values cross (`wire:"with=.."`):
//
// - payload.odin: large byte arrays (pixels, vertices, indices) travel beside
//   a message rather than in it, so that a host can transfer them.
// - shared.odin: a reference-counted value that several messages refer to (a
//   layer, an expression, an image) travels once per pair of sides and then
//   by key.
// - sorted.odin: maps and sets in key order, so that a value always
//   encodes to the same bytes.
//
// The first two only change how a value is written when the message is
// written with their tables in its context; otherwise the value is written
// in full, in the message.
package mln_wire

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:time"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// What values need beyond their bytes to cross, each part found by its type:
// the tables of the values that crossed before, the registry that names resolve
// against. Borrowed: whoever makes a writer or a reader keeps the parts in a
// variable that outlives it,
//
//	parts := [?]any{payloads, registry^}
//	r := Reader{bytes = bytes, context_ = parts[:]}
Context :: []any

// The first part of `cx` that is a `T`. Not ok: it has none.
context_part :: proc(cx: Context, $T: typeid) -> (part: ^T, ok: bool) {
	for p in cx {
		if p.id == T {
			return (^T)(p.data), true
		}
	}
	return
}

// Where values are written: bytes, the first value that couldn't be, and
// the context they are written in. The zero value writes with
// `context.allocator`. Free it with `writer_destroy` unless `writer_finish`
// took it.
Writer :: struct {
	bytes:     [dynamic]u8, // Owned.
	error:     Maybe(string), // Owned.
	context_:  Context, // Borrowed: valid until the writer is finished.
	allocator: runtime.Allocator,
}

// The allocator the writer's error comes from: the zero value's is
// `context.allocator`.
@(private = "file")
writer_allocator :: proc(w: ^Writer) -> runtime.Allocator {
	return w.allocator if w.allocator.procedure != nil else context.allocator
}

writer_destroy :: proc(w: ^Writer) {
	allocator := writer_allocator(w)
	delete(w.bytes)
	if error, ok := w.error.?; ok {
		delete(error, allocator)
	}
	w^ = {}
}

@(require_results)
writer_make :: proc(allocator := context.allocator) -> Writer {
	return {bytes = make([dynamic]u8, allocator), allocator = allocator}
}

// A writer that appends to `bytes_`. Takes ownership of `bytes_`, and writes
// with its allocator.
@(require_results)
writer_from_bytes :: proc(bytes_: [dynamic]u8) -> Writer {
	return {bytes = bytes_, allocator = bytes_.allocator}
}

writer_push :: proc(w: ^Writer, byte_: u8) {
	append(&w.bytes, byte_)
}

writer_extend_from_slice :: proc(w: ^Writer, bytes_: []u8) {
	append(&w.bytes, ..bytes_)
}

// Records that a value can't be written; the first such error is what
// `writer_finish` returns. Takes ownership of `error`, which comes from the
// writer's `allocator`.
writer_fail :: proc(w: ^Writer, error: string) {
	if w.error == nil {
		w.error = error
	} else {
		delete(error, writer_allocator(w))
	}
}

// The bytes written, or why a value couldn't be (`err` non-nil, and no
// bytes). Takes ownership of `w`; the result is from its allocator.
writer_finish :: proc(w: Writer) -> (bytes_: [dynamic]u8, err: Maybe(string)) {
	if error, ok := w.error.?; ok {
		delete(w.bytes)
		return nil, error
	}
	return w.bytes, nil
}

// Why a value couldn't be read: one of the readers' static messages. The
// empty string is no error.
Error :: distinct string

error_format :: proc(b: ^strings.Builder, err: Error) {
	strings.write_string(b, string(err))
}

// Reads values from the start of a slice, in a context, and keeps why one
// couldn't be.
Reader :: struct {
	bytes:    []u8, // Borrowed: valid until the read ends. The bytes not read yet.
	error:    Maybe(string), // a static message
	context_: Context, // Borrowed: valid until the read ends.
}

@(private = "file")
END :: "unexpected end of input"

// Records why a value can't be read (a static message); the read then
// returns `ok = false`.
reader_fail :: proc(r: ^Reader, message: string) {
	if r.error == nil {
		r.error = message
	}
}

// Why a read returned `ok = false`.
@(require_results)
reader_error :: proc(r: ^Reader) -> Error {
	return Error(r.error.? or_else "malformed")
}

reader_byte :: proc(r: ^Reader) -> (byte_: u8, ok: bool) {
	if len(r.bytes) == 0 {
		reader_fail(r, END)
		return
	}
	byte_ = r.bytes[0]
	r.bytes = r.bytes[1:]
	return byte_, true
}

// The next `n` bytes, borrowed from the input.
reader_take :: proc(r: ^Reader, n: int) -> (taken: []u8, ok: bool) {
	if n < 0 || n > len(r.bytes) {
		reader_fail(r, END)
		return
	}
	taken = r.bytes[:n]
	r.bytes = r.bytes[n:]
	return taken, true
}

@(private = "file")
reader_array :: proc(r: ^Reader, $N: int) -> (bytes_: [N]u8, ok: bool) {
	if len(r.bytes) < N {
		reader_fail(r, END)
		return
	}
	copy(bytes_[:], r.bytes[:N])
	r.bytes = r.bytes[N:]
	return bytes_, true
}

reader_varint :: proc(r: ^Reader) -> (value: u64, ok: bool) {
	for shift: u64 = 0; shift < 64; shift += 7 {
		byte_ := reader_byte(r) or_return
		// The tenth byte holds the one bit left of a `u64`.
		if shift == 63 && byte_ > 1 {
			reader_fail(r, "varint too long")
			return
		}
		value |= u64(byte_ & 0x7f) << shift
		if byte_ & 0x80 == 0 {
			return value, true
		}
	}
	reader_fail(r, "varint too long")
	return
}

// An enum's variant index.
reader_tag :: proc(r: ^Reader) -> (tag: u32, ok: bool) {
	value := reader_varint(r) or_return
	if value > u64(max(u32)) {
		reader_fail_tag(r)
		return
	}
	return u32(value), true
}

// Records an enum variant index the enum doesn't have; the read then
// returns `ok = false`.
reader_fail_tag :: proc(r: ^Reader) {
	reader_fail(r, "unknown variant")
}

// A sequence's length. Every item of a sequence takes at least a byte
// of the message, so a length past the bytes left is malformed, and a
// read of the items is bounded by the input.
reader_length :: proc(r: ^Reader) -> (len_: int, ok: bool) {
	value := reader_varint(r) or_return
	if value > u64(max(int)) || int(value) > len(r.bytes) {
		reader_fail(r, "length too large")
		return
	}
	return int(value), true
}

// The length of a sequence of `T`s (`reader_length`). A sequence of
// zero-sized items, which write no bytes, doesn't compile, so that
// every sequence that can be written can be read back.
reader_length_of :: proc(r: ^Reader, $T: typeid) -> (len_: int, ok: bool) where size_of(T) > 0 {
	return reader_length(r)
}

write_varint :: proc(w: ^Writer, value: u64) {
	value := value
	for value >= 0x80 {
		writer_push(w, u8(value & 0xff) | 0x80)
		value >>= 7
	}
	writer_push(w, u8(value))
}

// Writes an enum's variant index.
write_tag :: proc(w: ^Writer, tag: u32) {
	if tag < 0x80 {
		writer_push(w, u8(tag))
	} else {
		write_varint(w, u64(tag))
	}
}

@(private = "file")
write_len :: proc(w: ^Writer, len_: int) {
	write_varint(w, u64(len_))
}

// `value` encoded, or why it can't be. The bytes or the error are from
// `allocator`.
to_bytes :: proc(value: ^$T, allocator := context.allocator) -> (bytes_: []u8, err: Maybe(string)) {
	w := writer_make(allocator)
	wire_write(value, &w)
	written, failure := writer_finish(w)
	return written[:], failure
}

// `value` encoded in `context_`, or why it can't be. The bytes or the error
// are from `allocator`.
to_bytes_in :: proc(
	value: ^$T,
	context_: Context,
	allocator := context.allocator,
) -> (
	bytes_: []u8,
	err: Maybe(string),
) {
	w := writer_make(allocator)
	w.context_ = context_
	wire_write(value, &w)
	written, failure := writer_finish(w)
	return written[:], failure
}

// The value that fills `bytes_`. What it owns is from `context.allocator`;
// free it whatever `err` is (`from_slice_in`).
from_slice :: proc($T: typeid, bytes_: []u8) -> (value: T, err: Error) {
	return from_slice_in(T, bytes_, nil)
}

// The value that fills `bytes_`, read in `context_`. What it owns is
// from `context.allocator`. On an error the value is zero, but for
// "bytes after the end", where it is the value read: free `value` whatever
// `err` is.
from_slice_in :: proc($T: typeid, bytes_: []u8, context_: Context) -> (value: T, err: Error) {
	r := Reader {
		bytes    = bytes_,
		context_ = context_,
	}
	read, ok := wire_read(T, &r)
	if !ok {
		// A read that fails has freed what it read: `read` is not a value.
		return {}, reader_error(&r)
	}
	if len(r.bytes) != 0 {
		return read, "bytes after the end"
	}
	return read, ""
}

// impl(Wire)
u8_write :: proc(self: ^u8, w: ^Writer) {
	writer_push(w, self^)
}

// impl(Wire)
u8_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == u8 {
	return reader_byte(r)
}

// impl(Wire)
i8_write :: proc(self: ^i8, w: ^Writer) {
	writer_push(w, u8(self^))
}

// impl(Wire)
i8_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == i8 {
	byte_ := reader_byte(r) or_return
	return i8(byte_), true
}

// impl(Wire)
bool_write :: proc(self: ^bool, w: ^Writer) {
	writer_push(w, 1 if self^ else 0)
}

// impl(Wire)
bool_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == bool {
	switch reader_byte(r) or_return {
	case 0:
		return false, true
	case 1:
		return true, true
	case:
		reader_fail(r, "invalid bool")
		return
	}
}

// Reads a varint that must be in `T`'s range.
@(private = "file")
read_unsigned :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) {
	raw := reader_varint(r) or_return
	if raw > u64(max(T)) {
		reader_fail(r, "integer out of range")
		return
	}
	return T(raw), true
}

// Writes a zigzagged varint.
@(private = "file")
write_signed :: proc(w: ^Writer, value: i64) {
	write_varint(w, u64((value << 1) ~ (value >> 63)))
}

// Reads a zigzagged varint that must be in `T`'s range.
@(private = "file")
read_signed :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) {
	raw := reader_varint(r) or_return
	decoded := i64(raw >> 1) ~ -i64(raw & 1)
	if decoded < i64(min(T)) || decoded > i64(max(T)) {
		reader_fail(r, "integer out of range")
		return
	}
	return T(decoded), true
}

// impl(Wire)
u16_write :: proc(self: ^u16, w: ^Writer) {
	write_varint(w, u64(self^))
}

// impl(Wire)
u16_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == u16 {
	return read_unsigned(T, r)
}

// impl(Wire)
u32_write :: proc(self: ^u32, w: ^Writer) {
	write_varint(w, u64(self^))
}

// impl(Wire)
u32_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == u32 {
	return read_unsigned(T, r)
}

// impl(Wire)
u64_write :: proc(self: ^u64, w: ^Writer) {
	write_varint(w, self^)
}

// impl(Wire)
u64_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == u64 {
	return reader_varint(r)
}

// Unsigned: a negative `int` writes as a varint that `int_read` refuses. A
// field that may be negative needs a proc pair of its own.
// impl(Wire)
int_write :: proc(self: ^int, w: ^Writer) {
	write_varint(w, u64(self^))
}

// impl(Wire)
int_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == int {
	return read_unsigned(T, r)
}

// impl(Wire)
i16_write :: proc(self: ^i16, w: ^Writer) {
	write_signed(w, i64(self^))
}

// impl(Wire)
i16_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == i16 {
	return read_signed(T, r)
}

// impl(Wire)
i32_write :: proc(self: ^i32, w: ^Writer) {
	write_signed(w, i64(self^))
}

// impl(Wire)
i32_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == i32 {
	return read_signed(T, r)
}

// impl(Wire)
i64_write :: proc(self: ^i64, w: ^Writer) {
	write_signed(w, i64(self^))
}

// impl(Wire)
i64_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == i64 {
	return read_signed(T, r)
}

// For an integer whose zero stands for something else, such as no value: as
// the integer, whose zero `non_zero_read` refuses. A field opts in with
// `wire:"with=mln_wire.non_zero"`.
non_zero_write :: proc(self: ^$T, w: ^Writer) where T == u8 || T == u16 || T == u32 || T == u64 || T == int {
	wire_write(self, w)
}

// Reads what `non_zero_write` wrote; zero is an error.
non_zero_read :: proc(
	$T: typeid,
	r: ^Reader,
) -> (
	value: T,
	ok: bool,
) where T == u8 ||
	T == u16 ||
	T == u32 ||
	T == u64 ||
	T == int {
	value = wire_read(T, r) or_return
	if value == 0 {
		reader_fail(r, "zero for a non-zero integer")
		return 0, false
	}
	return value, true
}

// impl(Wire)
f32_write :: proc(self: ^f32, w: ^Writer) {
	#assert(size_of(f32le) == size_of([4]u8))
	bytes_ := transmute([4]u8)f32le(self^)
	writer_extend_from_slice(w, bytes_[:])
}

// impl(Wire)
f32_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == f32 {
	#assert(size_of(f32le) == size_of([4]u8))
	bytes_ := reader_array(r, 4) or_return
	return f32(transmute(f32le)bytes_), true
}

// impl(Wire)
f64_write :: proc(self: ^f64, w: ^Writer) {
	#assert(size_of(f64le) == size_of([8]u8))
	bytes_ := transmute([8]u8)f64le(self^)
	writer_extend_from_slice(w, bytes_[:])
}

// impl(Wire)
f64_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == f64 {
	#assert(size_of(f64le) == size_of([8]u8))
	bytes_ := reader_array(r, 8) or_return
	return f64(transmute(f64le)bytes_), true
}

// impl(Wire)
rune_write :: proc(self: ^rune, w: ^Writer) {
	write_varint(w, u64(u32(self^)))
}

// impl(Wire)
rune_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == rune {
	value_ := reader_varint(r) or_return
	// A code point, not a surrogate.
	if value_ > 0x10ffff || (value_ >= 0xd800 && value_ <= 0xdfff) {
		reader_fail(r, "invalid char")
		return
	}
	return rune(value_), true
}

// Writes nothing.
// impl(Wire)
empty_write :: proc(self: ^struct{}, w: ^Writer) {}

// impl(Wire)
empty_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == struct {} {
	return {}, true
}

write_str :: proc(w: ^Writer, value: string) {
	write_len(w, len(value))
	writer_extend_from_slice(w, transmute([]u8)value)
}

// Reads a string, borrowed from the input.
read_str :: proc(r: ^Reader) -> (value: string, ok: bool) {
	len_ := reader_length(r) or_return
	bytes_ := reader_take(r, len_) or_return
	if _, valid := support.utf8_validate(bytes_); !valid {
		reader_fail(r, "invalid UTF-8")
		return
	}
	return string(bytes_), true
}

// impl(Wire)
string_write :: proc(self: ^string, w: ^Writer) {
	write_str(w, self^)
}

// Reads an owned copy, from `context.allocator`.
// impl(Wire)
string_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == string {
	text := read_str(r) or_return
	return strings.clone(text), true
}

// Frees what a value that a read made owns, from `context.allocator`, and
// leaves the zero value: for a value that nobody takes, as a later part of its
// message is malformed or replaces it. It knows the types that this package
// reads; a type of another package is left alone, and that package frees it.
read_destroy :: proc(item: ^$T) {
	when T == string {
		delete(item^)
		item^ = ""
	} else when intrinsics.type_is_dynamic_array(T) || intrinsics.type_is_slice(T) {
		for &nested in item {
			read_destroy(&nested)
		}
		delete(item^)
		item^ = nil
	} else when intrinsics.type_is_array(T) {
		for &nested in item {
			read_destroy(&nested)
		}
	} else when intrinsics.type_is_map(T) {
		for key, &value in item {
			key := key
			read_destroy(&key)
			read_destroy(&value)
		}
		delete(item^)
		item^ = nil
	} else when intrinsics.type_is_specialization_of(T, Maybe) {
		if payload, ok := item.?; ok {
			read_destroy(&payload)
		}
		item^ = nil
	} else when intrinsics.type_is_specialization_of(T, Tuple1) {
		read_destroy(&item.a)
	} else when intrinsics.type_is_specialization_of(T, Tuple2) {
		read_destroy(&item.a)
		read_destroy(&item.b)
	} else when intrinsics.type_is_specialization_of(T, Tuple3) {
		read_destroy(&item.a)
		read_destroy(&item.b)
		read_destroy(&item.c)
	} else when intrinsics.type_is_specialization_of(T, Tuple4) {
		read_destroy(&item.a)
		read_destroy(&item.b)
		read_destroy(&item.c)
		read_destroy(&item.d)
	} else when intrinsics.type_is_specialization_of(T, geo_types.Line_String) {
		geo_types.line_string_destroy(item)
	} else when intrinsics.type_is_specialization_of(T, geo_types.Polygon) {
		geo_types.polygon_destroy(item)
	} else when intrinsics.type_is_specialization_of(T, geo_types.Geometry) {
		geo_types.geometry_destroy(item)
	}
}

// Adds an entry that a read made to the map it fills. A key that repeats keeps
// the map's key, and its value replaces the one before, which is freed. Takes
// ownership of `key` and `item`.
@(private)
read_insert :: proc(self: ^map[$K]$V, key: K, item: V) {
	key := key
	if key in self {
		read_destroy(&self[key])
		self[key] = item
		read_destroy(&key)
		return
	}
	self[key] = item
}

// Writes a sequence's length and its items.
write_seq :: proc(w: ^Writer, items: []$T) {
	write_len(w, len(items))
	for &item in items {
		wire_write(&item, w)
	}
}

// Reads a sequence's length and its items, into memory from
// `context.allocator`.
read_seq :: proc($T: typeid, r: ^Reader) -> (items: [dynamic]T, ok: bool) {
	len_ := reader_length_of(r, T) or_return
	items = make([dynamic]T, 0, len_)
	for _ in 0 ..< len_ {
		item, item_ok := wire_read(T, r)
		if !item_ok {
			read_destroy(&items)
			return nil, false
		}
		append(&items, item)
	}
	return items, true
}

// impl(Wire)
dynamic_write :: proc(self: ^[dynamic]$T, w: ^Writer) {
	write_seq(w, self[:])
}

// impl(Wire)
dynamic_read :: proc($T: typeid/[dynamic]$E, r: ^Reader) -> (value: T, ok: bool) {
	return read_seq(E, r)
}

// impl(Wire)
slice_write :: proc(self: ^[]$T, w: ^Writer) {
	write_seq(w, self^)
}

// impl(Wire)
slice_read :: proc($T: typeid/[]$E, r: ^Reader) -> (value: T, ok: bool) {
	items := read_seq(E, r) or_return
	return items[:], true
}

// 0, or 1 and the value.
// impl(Wire)
maybe_write :: proc(self: ^Maybe($T), w: ^Writer) {
	if item, ok := &self^.?; ok {
		writer_push(w, 1)
		wire_write(item, w)
	} else {
		writer_push(w, 0)
	}
}

// impl(Wire)
maybe_read :: proc($M: typeid/Maybe($T), r: ^Reader) -> (value: M, ok: bool) {
	switch reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		item := wire_read(T, r) or_return
		return item, true
	case:
		reader_fail(r, "invalid option")
		return
	}
}

// The items, without a length.
// impl(Wire)
array_write :: proc(self: ^[$N]$T, w: ^Writer) {
	for &item in self^ {
		wire_write(&item, w)
	}
}

// impl(Wire)
array_read :: proc($A: typeid/[$N]$T, r: ^Reader) -> (value: A, ok: bool) {
	for &item in value {
		read, read_ok := wire_read(T, r)
		if !read_ok {
			read_destroy(&value)
			return
		}
		item = read
	}
	return value, true
}

// Values that cross one after the other, for generic code. A struct with
// `derive(Wire)` names its fields.
Tuple1 :: struct($A: typeid) {
	a: A,
}

Tuple2 :: struct($A, $B: typeid) {
	a: A,
	b: B,
}

Tuple3 :: struct($A, $B, $C: typeid) {
	a: A,
	b: B,
	c: C,
}

Tuple4 :: struct($A, $B, $C, $D: typeid) {
	a: A,
	b: B,
	c: C,
	d: D,
}

// impl(Wire)
tuple1_write :: proc(self: ^Tuple1($A), w: ^Writer) {
	wire_write(&self.a, w)
}

// impl(Wire)
tuple1_read :: proc($T: typeid/Tuple1($A), r: ^Reader) -> (value: T, ok: bool) {
	value.a = wire_read(A, r) or_return
	return value, true
}

// impl(Wire)
tuple2_write :: proc(self: ^Tuple2($A, $B), w: ^Writer) {
	wire_write(&self.a, w)
	wire_write(&self.b, w)
}

// impl(Wire)
tuple2_read :: proc($T: typeid/Tuple2($A, $B), r: ^Reader) -> (value: T, ok: bool) {
	read: {
		value.a = wire_read(A, r) or_break read
		value.b = wire_read(B, r) or_break read
		return value, true
	}
	read_destroy(&value)
	return
}

// impl(Wire)
tuple3_write :: proc(self: ^Tuple3($A, $B, $C), w: ^Writer) {
	wire_write(&self.a, w)
	wire_write(&self.b, w)
	wire_write(&self.c, w)
}

// impl(Wire)
tuple3_read :: proc($T: typeid/Tuple3($A, $B, $C), r: ^Reader) -> (value: T, ok: bool) {
	read: {
		value.a = wire_read(A, r) or_break read
		value.b = wire_read(B, r) or_break read
		value.c = wire_read(C, r) or_break read
		return value, true
	}
	read_destroy(&value)
	return
}

// impl(Wire)
tuple4_write :: proc(self: ^Tuple4($A, $B, $C, $D), w: ^Writer) {
	wire_write(&self.a, w)
	wire_write(&self.b, w)
	wire_write(&self.c, w)
	wire_write(&self.d, w)
}

// impl(Wire)
tuple4_read :: proc($T: typeid/Tuple4($A, $B, $C, $D), r: ^Reader) -> (value: T, ok: bool) {
	read: {
		value.a = wire_read(A, r) or_break read
		value.b = wire_read(B, r) or_break read
		value.c = wire_read(C, r) or_break read
		value.d = wire_read(D, r) or_break read
		return value, true
	}
	read_destroy(&value)
	return
}

// The length, then each key and value; a set (`map[T]struct{}`) writes only
// keys. Keys that Odin orders are written in key order; others in the map's
// iteration order, which differs between maps of the same entries.
// impl(Wire)
map_write :: proc(self: ^map[$K]$V, w: ^Writer) {
	write_len(w, len(self))
	when intrinsics.type_is_ordered(K) {
		Entry :: struct {
			key:   K,
			value: ^V,
		}
		entries := make([dynamic]Entry, 0, len(self), context.temp_allocator)
		for key, &value in self {
			append(&entries, Entry{key, &value})
		}
		// Keys are unique, so an unstable sort has one result.
		support.sort_unstable_by(entries[:], proc(a, b: Entry) -> bool {return a.key < b.key})
		for &entry in entries {
			wire_write(&entry.key, w)
			when V != struct {} {
				wire_write(entry.value, w)
			}
		}
	} else {
		for key, &value in self {
			key := key
			wire_write(&key, w)
			when V != struct {} {
				wire_write(&value, w)
			}
		}
	}
}

// Reads what `map_write` wrote, into a map from `context.allocator`.
// impl(Wire)
map_read :: proc($M: typeid/map[$K]$V, r: ^Reader) -> (value: M, ok: bool) {
	when V == struct {} {
		len_ := reader_length_of(r, K) or_return
	} else {
		len_ := reader_length_of(r, Tuple2(K, V)) or_return
	}
	value = make(M, len_)
	for _ in 0 ..< len_ {
		key, key_ok := wire_read(K, r)
		if !key_ok {
			read_destroy(&value)
			return nil, false
		}
		when V == struct {} {
			read_insert(&value, key, {})
		} else {
			item, item_ok := wire_read(V, r)
			if !item_ok {
				read_destroy(&key)
				read_destroy(&value)
				return nil, false
			}
			read_insert(&value, key, item)
		}
	}
	return value, true
}

// The whole seconds, then the nanoseconds under a second.
// impl(Wire)
duration_write :: proc(self: ^time.Duration, w: ^Writer) {
	// A negative duration writes as zero.
	nanoseconds := max(i64(self^), 0)
	write_varint(w, u64(nanoseconds / i64(time.Second)))
	write_varint(w, u64(nanoseconds % i64(time.Second)))
}

// impl(Wire)
duration_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == time.Duration {
	secs := u64_read(u64, r) or_return
	nanos := u32_read(u32, r) or_return
	if nanos >= 1_000_000_000 {
		reader_fail(r, "invalid duration")
		return
	}
	// Past `time.Duration`'s range, the longest one.
	if secs > u64(max(i64) / i64(time.Second)) {
		return max(time.Duration), true
	}
	total, overflow := intrinsics.overflow_add(i64(secs) * i64(time.Second), i64(nanos))
	if overflow {
		return max(time.Duration), true
	}
	return time.Duration(total), true
}

// `geo_types`' geometries, field by field. What a read geometry owns is from
// `context.allocator`.

// impl(Wire)
point_write :: proc(self: ^geo_types.Point($T), w: ^Writer) {
	array_write(&self.coord, w)
}

// impl(Wire)
point_read :: proc($P: typeid/geo_types.Point($T), r: ^Reader) -> (value: P, ok: bool) {
	coord := array_read([2]T, r) or_return
	return {coord = coord}, true
}

// impl(Wire)
line_string_write :: proc(self: ^geo_types.Line_String($T), w: ^Writer) {
	dynamic_write(&self.coords, w)
}

// impl(Wire)
line_string_read :: proc($L: typeid/geo_types.Line_String($T), r: ^Reader) -> (value: L, ok: bool) {
	coords := dynamic_read([dynamic][2]T, r) or_return
	return {coords = coords}, true
}

// impl(Wire)
polygon_write :: proc(self: ^geo_types.Polygon($T), w: ^Writer) {
	line_string_write(&self.exterior, w)
	write_seq(w, self.interiors[:])
}

// impl(Wire)
polygon_read :: proc($P: typeid/geo_types.Polygon($T), r: ^Reader) -> (value: P, ok: bool) {
	exterior := line_string_read(geo_types.Line_String(T), r) or_return
	interiors, interiors_ok := dynamic_read([dynamic]geo_types.Line_String(T), r)
	if !interiors_ok {
		geo_types.line_string_destroy(&exterior)
		return
	}
	return geo_types.polygon_make(exterior, interiors), true
}

// The variant's index in this order, then its fields.
// impl(Wire)
geometry_write :: proc(self: ^geo_types.Geometry($T), w: ^Writer) {
	switch &geometry in self {
	case geo_types.Point(T):
		write_tag(w, 0)
		point_write(&geometry, w)
	case geo_types.Line(T):
		write_tag(w, 1)
		array_write(&geometry.start, w)
		array_write(&geometry.end, w)
	case geo_types.Line_String(T):
		write_tag(w, 2)
		line_string_write(&geometry, w)
	case geo_types.Polygon(T):
		write_tag(w, 3)
		polygon_write(&geometry, w)
	case geo_types.Multi_Point(T):
		write_tag(w, 4)
		dynamic_write(&geometry.points, w)
	case geo_types.Multi_Line_String(T):
		write_tag(w, 5)
		dynamic_write(&geometry.lines, w)
	case geo_types.Multi_Polygon(T):
		write_tag(w, 6)
		dynamic_write(&geometry.polygons, w)
	case geo_types.Geometry_Collection(T):
		write_tag(w, 7)
		dynamic_write(&geometry.geometries, w)
	case geo_types.Rect(T):
		write_tag(w, 8)
		array_write(&geometry.min, w)
		array_write(&geometry.max, w)
	case geo_types.Triangle(T):
		write_tag(w, 9)
		array_write(&geometry.v1, w)
		array_write(&geometry.v2, w)
		array_write(&geometry.v3, w)
	}
}

// A triangle reads as written: the writer's winding.
// impl(Wire)
geometry_read :: proc($G: typeid/geo_types.Geometry($T), r: ^Reader) -> (value: G, ok: bool) {
	switch reader_tag(r) or_return {
	case 0:
		value = point_read(geo_types.Point(T), r) or_return
	case 1:
		start := array_read([2]T, r) or_return
		end := array_read([2]T, r) or_return
		value = geo_types.Line(T){start, end}
	case 2:
		value = line_string_read(geo_types.Line_String(T), r) or_return
	case 3:
		value = polygon_read(geo_types.Polygon(T), r) or_return
	case 4:
		points := dynamic_read([dynamic]geo_types.Point(T), r) or_return
		value = geo_types.Multi_Point(T) {
			points = points,
		}
	case 5:
		lines := dynamic_read([dynamic]geo_types.Line_String(T), r) or_return
		value = geo_types.Multi_Line_String(T) {
			lines = lines,
		}
	case 6:
		polygons := dynamic_read([dynamic]geo_types.Polygon(T), r) or_return
		value = geo_types.Multi_Polygon(T) {
			polygons = polygons,
		}
	case 7:
		geometries := dynamic_read([dynamic]geo_types.Geometry(T), r) or_return
		value = geo_types.Geometry_Collection(T) {
			geometries = geometries,
		}
	case 8:
		min_ := array_read([2]T, r) or_return
		max_ := array_read([2]T, r) or_return
		value = geo_types.rect_make(min_, max_)
	case 9:
		a := array_read([2]T, r) or_return
		b := array_read([2]T, r) or_return
		c_ := array_read([2]T, r) or_return
		value = geo_types.triangle_unchecked_winding(a, b, c_)
	case:
		reader_fail_tag(r)
		return
	}
	return value, true
}
