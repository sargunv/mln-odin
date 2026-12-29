package mln_third_party_font_types

import "core:fmt"
import "core:strings"

// A legacy 16/16 version encoding
// Packed 32-bit value with major and minor version numbers.
//
// This is a legacy type with an unusual representation. See [the spec][spec] for
// additional details.
//
// [spec]: https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-version-numbers
Version16_Dot16 :: distinct u32

// A type representing a major, minor version pair.
//
// This is not part of [the spec][spec], but versions in the spec are frequently
// represented as a `major_version`, `minor_version` pair. This type encodes
// those as a single type, which is useful for some of the generated code that
// parses out a version.
//
// [spec]: https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-version-numbers
Major_Minor :: struct {
	// The major version number
	major: u16,
	// The minor version number
	minor: u16,
}

// Version 0.5
VERSION16_DOT16_VERSION_0_5 :: Version16_Dot16(0x00005000)
// Version 1.0
VERSION16_DOT16_VERSION_1_0 :: Version16_Dot16(0x00010000)
// Version 1.1
VERSION16_DOT16_VERSION_1_1 :: Version16_Dot16(0x00011000)
// Version 2.0
VERSION16_DOT16_VERSION_2_0 :: Version16_Dot16(0x00020000)
// Version 2.5
VERSION16_DOT16_VERSION_2_5 :: Version16_Dot16(0x00025000)
// Version 3.0
VERSION16_DOT16_VERSION_3_0 :: Version16_Dot16(0x00030000)

// Create a new version with the provided major and minor parts.
//
// The minor version must be in the range 0..=9, and will be clamped to
// that range if it is not.
version16_dot16_make :: proc(major, minor: u16) -> Version16_Dot16 {
	return Version16_Dot16((u32(major) << 16) | (u32(min(minor, 9)) << 12))
}

// Return the separate major & minor version numbers.
version16_dot16_to_major_minor :: proc(self: Version16_Dot16) -> (major, minor: u16) {
	return u16(self >> 16), u16((self & 0xFFFF) >> 12)
}

// The representation of this version as a big-endian byte array.
version16_dot16_to_be_bytes :: #force_inline proc(self: Version16_Dot16) -> [4]u8 {
	return transmute([4]u8)u32be(self)
}

// impl(Scalar)
version16_dot16_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == Version16_Dot16 {
	return Version16_Dot16(transmute(u32be)raw)
}

// impl(Scalar)
version16_dot16_to_raw :: #force_inline proc(self: Version16_Dot16) -> [4]u8 {
	return transmute([4]u8)u32be(self)
}

// Version 1.0
MAJOR_MINOR_VERSION_1_0 :: Major_Minor{1, 0}
// Version 1.1
MAJOR_MINOR_VERSION_1_1 :: Major_Minor{1, 1}
// Version 1.2
MAJOR_MINOR_VERSION_1_2 :: Major_Minor{1, 2}
// Version 1.3
MAJOR_MINOR_VERSION_1_3 :: Major_Minor{1, 3}
// Version 2.0
MAJOR_MINOR_VERSION_2_0 :: Major_Minor{2, 0}

// The representation of this version as a big-endian byte array.
major_minor_to_be_bytes :: #force_inline proc(self: Major_Minor) -> [4]u8 {
	ab := transmute([2]u8)u16be(self.major)
	cd := transmute([2]u8)u16be(self.minor)
	return {ab[0], ab[1], cd[0], cd[1]}
}

// impl(Scalar)
major_minor_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == Major_Minor {
	major := u16(transmute(u16be)[2]u8{raw[0], raw[1]})
	minor := u16(transmute(u16be)[2]u8{raw[2], raw[3]})
	return Major_Minor{major, minor}
}

// impl(Scalar)
major_minor_to_raw :: #force_inline proc(self: Major_Minor) -> [4]u8 {
	return major_minor_to_be_bytes(self)
}

// Return `true` if this version is field-compatible with `other`: the same
// major version, and a minor version at least as great.
version16_dot16_compatible :: proc(self, other: Version16_Dot16) -> bool {
	self_major, self_minor := version16_dot16_to_major_minor(self)
	other_major, other_minor := version16_dot16_to_major_minor(other)
	return self_major == other_major && self_minor >= other_minor
}

// `version16_dot16_compatible` with the version `other_major`.`other_minor`.
version16_dot16_compatible_tuple2 :: proc(self: Version16_Dot16, other_major, other_minor: u16) -> bool {
	return version16_dot16_compatible(self, version16_dot16_make(other_major, other_minor))
}

// Return `true` if this version is field-compatible with `other`: the same
// major version, and a minor version at least as great.
major_minor_compatible :: proc(self, other: Major_Minor) -> bool {
	return self.major == other.major && self.minor >= other.minor
}

// `major_minor_compatible` with the version `other_major`.`other_minor`.
major_minor_compatible_tuple2 :: proc(self: Major_Minor, other_major, other_minor: u16) -> bool {
	return major_minor_compatible(self, {other_major, other_minor})
}

// Return `true` if this version is field-compatible with `other`: at least as
// great.
u16_compatible :: #force_inline proc(self, other: u16) -> bool {
	return self >= other
}

version16_dot16_debug_format :: proc(b: ^strings.Builder, self: Version16_Dot16) {
	fmt.sbprintf(b, "Version16Dot16(%08x)", u32(self))
}

version16_dot16_format :: proc(b: ^strings.Builder, self: Version16_Dot16) {
	major, minor := version16_dot16_to_major_minor(self)
	fmt.sbprintf(b, "%d.%d", major, minor)
}

major_minor_format :: proc(b: ^strings.Builder, self: Major_Minor) {
	fmt.sbprintf(b, "%d.%d", self.major, self.minor)
}
