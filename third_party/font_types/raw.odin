package mln_third_party_font_types

// Types for working with raw big-endian bytes.
//
// A scalar is a type with two procs, `<type>_from_raw($T, raw) -> T` and
// `<type>_to_raw(value) -> raw`, whose `raw` is the `[size_of(T)]u8` of its
// big-endian bytes. The proc groups `scalar_from_raw` and `scalar_to_raw`
// (font_types_traits_generated.odin) hold those of all scalars.

import "base:intrinsics"
// Used only in generic bodies, which a library check does not type-check.
@(require) import "core:fmt"
@(require) import "core:slice"
@(require) import "core:strings"

// Attempt to read a scalar from a slice.
//
// This will always succeed if `len(slice_) == size_of(T)`, and
// will always return `ok = false` otherwise.
scalar_read :: proc($T: typeid, slice_: []u8) -> (value: T, ok: bool) {
	raw := raw_from_slice(size_of(T), slice_) or_return
	return scalar_from_raw(T, raw), true
}

// The bytes of `slice_`, if there are exactly `N`.
@(private)
raw_from_slice :: #force_inline proc($N: int, slice_: []u8) -> (raw: [N]u8, ok: bool) {
	if len(slice_) != N {
		return
	}
	copy(raw[:], slice_)
	return raw, true
}

// A wrapper around raw big-endian bytes for some type.
Big_Endian :: struct($T: typeid) {
	raw: [size_of(T)]u8,
}

// Attempt to construct a new raw value from this slice.
//
// This will fail if `len(slice_) != size_of(T)`.
big_endian_from_slice :: proc($T: typeid, slice_: []u8) -> (value: Big_Endian(T), ok: bool) {
	raw := raw_from_slice(size_of(T), slice_) or_return
	return {raw}, true
}

// Convert this raw type to its native representation.
big_endian_get :: #force_inline proc(be: Big_Endian($T)) -> T {
	return scalar_from_raw(T, be.raw)
}

// Set the value, overwriting the bytes.
big_endian_set :: #force_inline proc(be: ^Big_Endian($T), value: T) {
	be.raw = scalar_to_raw(value)
}

// The big-endian bytes of `value`.
big_endian_from :: #force_inline proc(value: $T) -> Big_Endian(T) {
	return {scalar_to_raw(value)}
}

// `T`'s default, encoded. Only `Name_Id` and `Tag` have a default other than
// their zero value.
big_endian_default :: proc($T: typeid) -> Big_Endian(T) {
	when T == Name_Id {
		return big_endian_from(NAME_ID_DEFAULT)
	} else when T == Tag {
		return big_endian_from(TAG_DEFAULT)
	} else {
		zero: T
		return big_endian_from(zero)
	}
}

big_endian_equal :: proc(be: Big_Endian($T), other: T) -> bool {
	return big_endian_get(be) == other
}

// The order of the values. That of an unsigned value, a `Tag`, a `Major_Minor`,
// a 24-bit identifier or an offset is the order of its big-endian bytes.
big_endian_cmp :: proc(a, b: Big_Endian($T)) -> slice.Ordering {
	when intrinsics.type_is_integer(T) {
		return slice.cmp(big_endian_get(a), big_endian_get(b))
	} else when T == Int24 {
		return int24_cmp(big_endian_get(a), big_endian_get(b))
	} else {
		for i in 0 ..< len(a.raw) {
			if a.raw[i] != b.raw[i] {
				return .Less if a.raw[i] < b.raw[i] else .Greater
			}
		}
		return .Equal
	}
}

// impl(Scalar)
u8_from_raw :: #force_inline proc($T: typeid, raw: [1]u8) -> T where T == u8 {
	return raw[0]
}

// impl(Scalar)
u8_to_raw :: #force_inline proc(value: u8) -> [1]u8 {
	return {value}
}

// impl(Scalar)
i8_from_raw :: #force_inline proc($T: typeid, raw: [1]u8) -> T where T == i8 {
	return i8(raw[0])
}

// impl(Scalar)
i8_to_raw :: #force_inline proc(value: i8) -> [1]u8 {
	return {u8(value)}
}

// impl(Scalar)
u16_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == u16 {
	return u16(transmute(u16be)raw)
}

// impl(Scalar)
u16_to_raw :: #force_inline proc(value: u16) -> [2]u8 {
	return transmute([2]u8)u16be(value)
}

// impl(Scalar)
i16_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == i16 {
	return i16(transmute(i16be)raw)
}

// impl(Scalar)
i16_to_raw :: #force_inline proc(value: i16) -> [2]u8 {
	return transmute([2]u8)i16be(value)
}

// impl(Scalar)
u32_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == u32 {
	return u32(transmute(u32be)raw)
}

// impl(Scalar)
u32_to_raw :: #force_inline proc(value: u32) -> [4]u8 {
	return transmute([4]u8)u32be(value)
}

// impl(Scalar)
i32_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == i32 {
	return i32(transmute(i32be)raw)
}

// impl(Scalar)
i32_to_raw :: #force_inline proc(value: i32) -> [4]u8 {
	return transmute([4]u8)i32be(value)
}

// impl(Scalar)
i64_from_raw :: #force_inline proc($T: typeid, raw: [8]u8) -> T where T == i64 {
	return i64(transmute(i64be)raw)
}

// impl(Scalar)
i64_to_raw :: #force_inline proc(value: i64) -> [8]u8 {
	return transmute([8]u8)i64be(value)
}

// impl(Scalar)
uint24_from_raw :: #force_inline proc($T: typeid, raw: [3]u8) -> T where T == Uint24 {
	return uint24_from_be_bytes(raw)
}

// impl(Scalar)
uint24_to_raw :: #force_inline proc(value: Uint24) -> [3]u8 {
	return value.be
}

// impl(Scalar)
int24_from_raw :: #force_inline proc($T: typeid, raw: [3]u8) -> T where T == Int24 {
	return int24_from_be_bytes(raw)
}

// impl(Scalar)
int24_to_raw :: #force_inline proc(value: Int24) -> [3]u8 {
	return value.be
}

// Writes the value as its type's `_debug_format` does.
big_endian_debug_format :: proc(b: ^strings.Builder, be: Big_Endian($T)) {
	value := big_endian_get(be)
	when T == F2_Dot14 {
		f2_dot14_debug_format(b, value)
	} else when T == F4_Dot12 {
		f4_dot12_debug_format(b, value)
	} else when T == F6_Dot10 {
		f6_dot10_debug_format(b, value)
	} else when T == Fixed {
		fixed_debug_format(b, value)
	} else when T == Tag {
		tag_debug_format(b, value)
	} else when T == Name_Id {
		name_id_debug_format(b, value)
	} else when T == Version16_Dot16 {
		version16_dot16_debug_format(b, value)
	} else {
		fmt.sbprint(b, value)
	}
}

// Writes the value as its type's `_format` does.
big_endian_format :: proc(b: ^strings.Builder, be: Big_Endian($T)) {
	value := big_endian_get(be)
	when T == F2_Dot14 {
		f2_dot14_format(b, value)
	} else when T == F4_Dot12 {
		f4_dot12_format(b, value)
	} else when T == F6_Dot10 {
		f6_dot10_format(b, value)
	} else when T == Fixed {
		fixed_format(b, value)
	} else when T == F_Word {
		f_word_format(b, value)
	} else when T == Uf_Word {
		uf_word_format(b, value)
	} else when T == Glyph_Id16 {
		glyph_id16_format(b, value)
	} else when T == Glyph_Id24 {
		glyph_id24_format(b, value)
	} else when T == Int24 {
		int24_format(b, value)
	} else when T == Uint24 {
		uint24_format(b, value)
	} else when T == Name_Id {
		name_id_format(b, value)
	} else when T == Tag {
		tag_format(b, value)
	} else when T == Version16_Dot16 {
		version16_dot16_format(b, value)
	} else when T == Major_Minor {
		major_minor_format(b, value)
	} else {
		fmt.sbprint(b, value)
	}
}
