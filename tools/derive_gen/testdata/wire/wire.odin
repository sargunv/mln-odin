// A stand-in for mln_wire, derive_gen's fixture: the names that generated code calls
// (derive_gen's API_NAMES), with crates/core/wire's encoding, enough to round-trip values.
package mln_wire

import "core:mem"
import "core:strings"

Writer :: struct {
	bytes: [dynamic]u8, // Owned.
}

Reader :: struct {
	bytes: []u8,
	error: string,
}

writer_destroy :: proc(w: ^Writer) {
	delete(w.bytes)
}

writer_push :: proc(w: ^Writer, byte: u8) {
	append(&w.bytes, byte)
}

write_varint :: proc(w: ^Writer, value: u64) {
	value := value
	for value >= 0x80 {
		writer_push(w, u8(value) | 0x80)
		value >>= 7
	}
	writer_push(w, u8(value))
}

write_tag :: proc(w: ^Writer, tag: u32) {
	write_varint(w, u64(tag))
}

reader_fail :: proc(r: ^Reader, message: string) {
	if r.error == "" {
		r.error = message
	}
}

reader_fail_tag :: proc(r: ^Reader) {
	reader_fail(r, "unknown variant")
}

reader_byte :: proc(r: ^Reader) -> (byte: u8, ok: bool) {
	if len(r.bytes) == 0 {
		reader_fail(r, "unexpected end of input")
		return
	}
	byte = r.bytes[0]
	r.bytes = r.bytes[1:]
	return byte, true
}

reader_varint :: proc(r: ^Reader) -> (value: u64, ok: bool) {
	for shift: u64 = 0; shift < 64; shift += 7 {
		byte := reader_byte(r) or_return
		if shift == 63 && byte > 1 {
			reader_fail(r, "varint too long")
			return
		}
		value |= u64(byte & 0x7f) << shift
		if byte & 0x80 == 0 {
			return value, true
		}
	}
	reader_fail(r, "varint too long")
	return
}

reader_tag :: proc(r: ^Reader) -> (tag: u32, ok: bool) {
	value := reader_varint(r) or_return
	if value > u64(max(u32)) {
		reader_fail_tag(r)
		return
	}
	return u32(value), true
}

reader_length :: proc(r: ^Reader) -> (n: int, ok: bool) {
	value := reader_varint(r) or_return
	if value > u64(len(r.bytes)) {
		reader_fail(r, "length too large")
		return
	}
	return int(value), true
}

reader_take :: proc(r: ^Reader, n: int) -> (taken: []u8, ok: bool) {
	if n > len(r.bytes) {
		reader_fail(r, "unexpected end of input")
		return
	}
	taken = r.bytes[:n]
	r.bytes = r.bytes[n:]
	return taken, true
}

// impl(Wire)
bool_write :: proc(self: ^bool, w: ^Writer) {
	writer_push(w, u8(self^))
}

// impl(Wire)
bool_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == bool {
	switch reader_byte(r) or_return {
	case 0:
		return false, true
	case 1:
		return true, true
	}
	reader_fail(r, "invalid bool")
	return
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
u32_write :: proc(self: ^u32, w: ^Writer) {
	write_varint(w, u64(self^))
}

// impl(Wire)
u32_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == u32 {
	v := reader_varint(r) or_return
	if v > u64(max(u32)) {
		reader_fail(r, "integer out of range")
		return
	}
	return u32(v), true
}

// Rust `usize`.
// impl(Wire)
int_write :: proc(self: ^int, w: ^Writer) {
	write_varint(w, u64(self^))
}

// impl(Wire)
int_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == int {
	v := reader_varint(r) or_return
	if v > u64(max(int)) {
		reader_fail(r, "integer out of range")
		return
	}
	return int(v), true
}

// impl(Wire)
i16_write :: proc(self: ^i16, w: ^Writer) {
	v := i64(self^)
	write_varint(w, u64((v << 1) ~ (v >> 63)))
}

// impl(Wire)
i16_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == i16 {
	v := reader_varint(r) or_return
	decoded := i64(v >> 1) ~ -i64(v & 1)
	if decoded < i64(min(i16)) || decoded > i64(max(i16)) {
		reader_fail(r, "integer out of range")
		return
	}
	return i16(decoded), true
}

// impl(Wire)
f32_write :: proc(self: ^f32, w: ^Writer) {
	bytes := transmute([4]u8)self^
	append(&w.bytes, ..bytes[:])
}

// impl(Wire)
f32_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == f32 {
	bytes := reader_take(r, 4) or_return
	return transmute(f32)[4]u8{bytes[0], bytes[1], bytes[2], bytes[3]}, true
}

// impl(Wire)
string_write :: proc(self: ^string, w: ^Writer) {
	write_varint(w, u64(len(self^)))
	append(&w.bytes, ..transmute([]u8)self^)
}

// Reads an owned copy.
// impl(Wire)
string_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == string {
	n := reader_length(r) or_return
	bytes := reader_take(r, n) or_return
	return strings.clone(string(bytes)), true
}

// Rust `#[wire(with = "pod")]`: a vector of plain values as its length and its bytes.
pod_write :: proc(self: ^[dynamic]$E, w: ^Writer) {
	write_varint(w, u64(len(self^)))
	append(&w.bytes, ..mem.slice_to_bytes(self[:]))
}

pod_read :: proc($T: typeid/[dynamic]$E, r: ^Reader) -> (value: T, ok: bool) {
	n := reader_varint(r) or_return
	if n > u64(len(r.bytes) / size_of(E)) {
		reader_fail(r, "length too large")
		return
	}
	bytes := reader_take(r, int(n) * size_of(E)) or_return
	value = make(T, int(n))
	copy(mem.slice_to_bytes(value[:]), bytes)
	return value, true
}
