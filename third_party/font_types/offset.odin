package mln_third_party_font_types

// An offset of a given width for which NULL (zero) is a valid value.
//
// `T` is `Offset16`, `Offset24` or `Offset32`.
Nullable :: struct($T: typeid) {
	offset: T,
}

// impl(Scalar)
nullable_from_raw :: #force_inline proc($N: typeid/Nullable($T), raw: [size_of(T)]u8) -> N {
	return N{scalar_from_raw(T, raw)}
}

// impl(Scalar)
nullable_to_raw :: #force_inline proc(self: Nullable($T)) -> [size_of(T)]u8 {
	return scalar_to_raw(self.offset)
}

nullable_is_null :: #force_inline proc(self: Nullable($T)) -> bool {
	return offset_to_u32(self.offset) == 0
}

nullable_equal_u32 :: #force_inline proc(self: Nullable($T), other: u32) -> bool {
	return offset_to_u32(self.offset) == other
}

@(private = "file")
offset_to_u32 :: proc {
	offset16_to_u32,
	offset24_to_u32,
	offset32_to_u32,
}

// A 16-bit offset to a table.
//
// Specific offset fields may or may not permit NULL values; however we
// assume that errors are possible, and expect the caller to handle
// the null case.
Offset16 :: distinct u16

offset16_to_u32 :: #force_inline proc(self: Offset16) -> u32 {
	return u32(self)
}

// impl(Scalar)
offset16_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Offset16 {
	return Offset16(transmute(u16be)raw)
}

// impl(Scalar)
offset16_to_raw :: #force_inline proc(self: Offset16) -> [2]u8 {
	return transmute([2]u8)u16be(self)
}

// A 24-bit offset to a table.
//
// Specific offset fields may or may not permit NULL values; however we
// assume that errors are possible, and expect the caller to handle
// the null case.
Offset24 :: distinct Uint24

offset24_to_u32 :: #force_inline proc(self: Offset24) -> u32 {
	return uint24_to_u32(Uint24(self))
}

// impl(Scalar)
offset24_from_raw :: #force_inline proc($T: typeid, raw: [3]u8) -> T where T == Offset24 {
	return Offset24(uint24_from_be_bytes(raw))
}

// impl(Scalar)
offset24_to_raw :: #force_inline proc(self: Offset24) -> [3]u8 {
	return Uint24(self).be
}

// A 32-bit offset to a table.
//
// Specific offset fields may or may not permit NULL values; however we
// assume that errors are possible, and expect the caller to handle
// the null case.
Offset32 :: distinct u32

offset32_to_u32 :: #force_inline proc(self: Offset32) -> u32 {
	return u32(self)
}

// impl(Scalar)
offset32_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == Offset32 {
	return Offset32(transmute(u32be)raw)
}

// impl(Scalar)
offset32_to_raw :: #force_inline proc(self: Offset32) -> [4]u8 {
	return transmute([4]u8)u32be(self)
}
